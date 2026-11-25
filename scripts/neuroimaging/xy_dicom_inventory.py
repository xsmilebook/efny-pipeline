"""Index a Xiangya acquisition by DICOM UIDs for the MATLAB BIDS converter."""

import json
import re
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

from pydicom import dcmread
from pydicom.errors import InvalidDicomError
from pydicom.uid import EnhancedMRImageStorage, MRImageStorage


TAGS = (
    "SOPClassUID SOPInstanceUID StudyInstanceUID SeriesInstanceUID SeriesNumber "
    "SeriesDescription ProtocolName ImageType AcquisitionDate AcquisitionTime "
    "AcquisitionDateTime SeriesDate SeriesTime StudyDate StudyTime NumberOfFrames ImagePositionPatient InstanceNumber"
).split()


def timestamp(date, time):
    """Return a sortable scanner-local timestamp, preserving fractional seconds."""
    if not date or not time:
        return None
    # Offsets in AcquisitionDateTime describe the same local scanner clock.
    seconds, _, fraction = re.split(r"[+-]", time, maxsplit=1)[0].partition(".")
    stamp = date + seconds.ljust(6, "0") + fraction.ljust(6, "0")
    return datetime.strptime(stamp, "%Y%m%d%H%M%S%f").replace(tzinfo=timezone.utc).timestamp()


def inventory(root):
    """Collect unique MR SOPs across all MRI containers in one raw record."""
    series = {}
    owners = {}
    study_times = {}
    slice_repetitions = {}
    mosaic_numbers = {}
    unidentified_files = []
    psych_dirs = []
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root)
        if path.is_dir():
            if path.name.lower() == "psych":
                psych_dirs.append(str(path))
            continue
        parents = {name.lower() for name in relative.parts[:-1]}
        if not parents.intersection({"mridata", "mri_data", "dicom"}):
            continue
        if path.suffix.lower() not in {"", ".ima", ".dcm"} or path.name.upper() == "DICOMDIR":
            continue
        try:
            ds = dcmread(path, specific_tags=TAGS, stop_before_pixels=True)
        except InvalidDicomError:
            if path.suffix:
                raise
            # Extensionless scanner exports may omit the Part 10 preamble.
            ds = dcmread(path, specific_tags=TAGS, stop_before_pixels=True, force=True)
        sop_class = ds.get("SOPClassUID")
        if not sop_class and (path.name.isdecimal() or path.suffix.lower() in {".dcm", ".ima"}):
            # A damaged numeric export can look like an empty dataset under force=True.
            unidentified_files.append(str(relative))
        if sop_class not in {MRImageStorage, EnhancedMRImageStorage}:
            continue
        uid = str(ds.SeriesInstanceUID)
        study = str(ds.StudyInstanceUID)
        sop = str(ds.SOPInstanceUID)
        if sop in owners:
            if owners[sop] != (study, uid):
                raise ValueError(f"SOP {sop} occurs in conflicting series or studies")
            continue
        owners[sop] = (study, uid)
        description = str(ds.get("SeriesDescription", "")).strip()
        protocol = description or str(ds.get("ProtocolName", "")).strip()
        image_type = ds.get("ImageType", [])
        encoding = ("multiframe" if int(ds.get("NumberOfFrames", 1)) > 1 else
                    "mosaic" if "MOSAIC" in image_type else "single")
        header_time = timestamp(ds.get("StudyDate"), ds.get("StudyTime"))
        folder_times = [timestamp(*m.groups()) for name in relative.parts[:-1]
                        if (m := re.search(r"_(\d{8})_(\d{6})$", name))]
        key = folder_times[-1] if folder_times else header_time
        if folder_times and header_time is not None and int(key) != int(header_time):
            raise ValueError(f"Conflicting folder and DICOM study times for {study}")
        if key is not None:
            times = study_times.setdefault(study, set())
            times.add(int(key))
            if len(times) > 1:
                raise ValueError(f"Conflicting study times for {study}")
        acq = str(ds.get("AcquisitionDateTime", ""))
        acq_time = timestamp(acq[:8], acq[8:]) if acq else timestamp(
            ds.get("AcquisitionDate"), ds.get("AcquisitionTime"))
        if acq_time is None:
            acq_time = timestamp(ds.get("SeriesDate"), ds.get("SeriesTime"))
        if uid not in series:
            series[uid] = dict(study=study, uid=uid, number=int(ds.SeriesNumber),
                               protocol=protocol, protocolField="SeriesDescription" if description else "ProtocolName",
                               encoding=encoding, original="ORIGINAL" in image_type,
                               acquisition=None, files=[])
        item = series[uid]
        if (item["study"], item["encoding"]) != (study, encoding):
            raise ValueError(f"Inconsistent study or encoding within series {uid}")
        if acq_time is not None and (item["acquisition"] is None or acq_time < item["acquisition"]):
            item["acquisition"] = acq_time
        item["files"].append(str(path))
        if encoding == "mosaic" and ds.get("InstanceNumber") is not None:
            mosaic_numbers.setdefault(uid, []).append(int(ds.InstanceNumber))
        if encoding == "single" and re.match(r"EP2D_.*SE_2MM", protocol, re.I):
            position = ds.get("ImagePositionPatient")
            if position is not None:
                repetitions = slice_repetitions.setdefault(uid, Counter())
                repetitions[tuple(round(float(x), 4) for x in position)] += 1
    for item in series.values():
        item["studyTime"] = next(iter(study_times.get(item["study"], ())), None)
        counts = slice_repetitions.get(item["uid"], {})
        item["unevenSlices"] = len(set(counts.values())) > 1
        numbers = mosaic_numbers.get(item["uid"], [])
        item["instanceGaps"] = ""
        if numbers and len(numbers) == len(item["files"]):
            ordered = sorted(set(numbers))
            item["instanceGaps"] = ", ".join(
                str(a + 1) if b == a + 2 else f"{a + 1}-{b - 1}"
                for a, b in zip(ordered, ordered[1:]) if b > a + 1
            )
    if len(psych_dirs) > 1:
        raise ValueError(f"Multiple PSYCH directories in {root}")
    return dict(series=list(series.values()), psych=next(iter(psych_dirs), ""),
                unidentifiedFiles=unidentified_files)


if __name__ == "__main__":
    source, destination = map(Path, sys.argv[1:])
    destination.write_text(json.dumps(inventory(source)), encoding="utf-8")
