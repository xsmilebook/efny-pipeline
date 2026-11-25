"""Run the XY entry point on small synthetic slice-based DICOM rescans."""

import argparse
import csv
import json
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

import nibabel as nib
from pydicom import dcmread
from pydicom.dataset import FileDataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, MRImageStorage, generate_uid


def write_series(folder, study, number, protocol, volumes, time, normalized=False, private_tag=None):
    """Create two spatial slices per volume in a directory shared by all UIDs."""
    uid = generate_uid()
    meta = FileMetaDataset()
    meta.MediaStorageSOPClassUID = MRImageStorage
    meta.TransferSyntaxUID = ExplicitVRLittleEndian
    ds = FileDataset(None, {}, file_meta=meta, preamble=bytes(128))
    ds.SOPClassUID = MRImageStorage
    ds.StudyInstanceUID, ds.SeriesInstanceUID = study, uid
    ds.SeriesNumber, ds.Modality, ds.SeriesDescription = number, "MR", protocol
    ds.ImageType = ["ORIGINAL", "PRIMARY", "M"] + (["NORM"] if normalized else [])
    if private_tag:
        ds.add_new((0x0029, 0x0010), "LO", "SIEMENS CSA HEADER")
        ds.add_new((0x0029, 0x1010), "OB", private_tag)
    ds.PatientName, ds.PatientID = "Synthetic", "1"
    ds.StudyDate = ds.AcquisitionDate = "20250101"
    ds.StudyTime, ds.AcquisitionTime = "090000", time
    ds.Rows = ds.Columns = 8
    ds.PixelSpacing = [2, 2]
    ds.SliceThickness = 2
    ds.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]
    ds.RepetitionTime = 2000
    ds.EchoTime = 30
    ds.BitsAllocated = ds.BitsStored = 16
    ds.HighBit, ds.PixelRepresentation, ds.SamplesPerPixel = 15, 0, 1
    ds.PhotometricInterpretation = "MONOCHROME2"
    for i in range(2 * volumes):
        instance = generate_uid()
        meta.MediaStorageSOPInstanceUID = ds.SOPInstanceUID = instance
        ds.InstanceNumber = i + 1
        ds.AcquisitionNumber = ds.TemporalPositionIdentifier = i // 2 + 1
        ds.ImagePositionPatient = [0, 0, 2 * (i % 2)]
        ds.PixelData = (i + 1).to_bytes(2, "little") * 64
        ds.save_as(folder / f"{instance}.dcm", enforce_file_format=True)
    return uid


def check_conversion(converter):
    """Verify actual volume ranking, UID deduplication, and dated T1 outputs."""
    scripts = Path(__file__).resolve().parents[1] / "scripts" / "neuroimaging"
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        raw, work, bids = (root / name for name in ("raw", "work", "BIDS"))
        first = raw / "XY_20250101_007_TEST" / "DICOM"
        second = raw / "XY_20250102_007_TEST" / "MRIdata"
        first.mkdir(parents=True)
        second.mkdir(parents=True)
        study = generate_uid()
        t1 = "t1_mprage_sag"
        norm = write_series(first, study, 2, t1, 1, "091000", normalized=True)
        private_norm = write_series(first, study, 1, t1, 1, "090000", private_tag=b"NormalizeAlgo:PreScan")
        plain = write_series(first, study, 3, t1, 1, "093000", private_tag=b"NormalizeAlgo:None PreScan")
        original = write_series(second, generate_uid(), 2, t1, 1, "091000")
        sample = next(second.glob("*.dcm"))
        shutil.copyfile(sample, second / "duplicate.dcm")
        (second / "50927712").write_bytes(bytes(256))
        # Probe the inventory independently of dcm2niix's mosaic unpacking.
        probe = root / "probe" / "DICOM"
        probe.mkdir(parents=True)
        for instance in (122, 126):
            image = dcmread(sample)
            image.ImageType.append("MOSAIC")
            image.InstanceNumber = instance
            image.file_meta.MediaStorageSOPInstanceUID = image.SOPInstanceUID = generate_uid()
            image.save_as(probe / str(instance), enforce_file_format=True)
        report = root / "probe.json"
        subprocess.run([sys.executable, scripts / "xy_dicom_inventory.py", probe.parent, report], check=True)
        assert json.loads(report.read_text())["series"][0]["instanceGaps"] == "123-125"
        rest = "sms4_bold_rest"
        exact = write_series(first, study, 4, rest + "1", 180, "092000")
        long = write_series(first, study, 5, rest + "1", 181, "093000")
        write_series(first, study, 6, rest + "2", 2, "095000")
        latest = write_series(first, study, 7, rest + "2", 3, "094000")
        write_series(first, study, 8, rest + "2", 3, "093000")
        write_series(first, study, 9, "sms4_bold_nback", 3, "100000")
        psych = first.parent / "PSYCH"
        psych.mkdir()
        (psych / "test_nback_run.csv").write_text(
            "MRI_Signal_s.started,MRI_Signal_s.rt,Trial_fix.started,key_resp.stopped,"
            "key_resp.corr,Trial_loop_list\n10,2,13,14,0,0back\n,,15,17,0,2back\n",
            encoding="utf-8",
        )
        for day in ("03", "04"):
            folder = raw / f"XY_202501{day}_007_TEST" / "DICOM"
            folder.mkdir(parents=True)
            write_series(folder, generate_uid(), 2, t1, 1, "091000")

        args = ", ".join("'" + str(p).replace("'", "''") + "'" for p in (raw, work, bids, converter))
        command = (f"addpath('{scripts.as_posix()}'); dicom2bids_XY('all', {args}); "
                   "pool=gcp('nocreate'); assert(pool.NumWorkers == 4);")
        subprocess.run(["matlab", "-batch", command], check=True)
        assert json.loads((bids / "dataset_description.json").read_text())["DatasetType"] == "raw"
        for day in ("01", "02", "03", "04"):
            label = f"sub-XY202501{day}0007"
            assert (bids / label / "anat" / f"{label}_T1w.nii.gz").is_file()
            assert (work / label / "series.tsv").is_file()
        for date, expected in [("20250101", norm), ("20250102", original)]:
            label = f"sub-XY{date}0007"
            with (work / label / "series.tsv").open(encoding="utf-8-sig", newline="") as stream:
                rows = {r["uid"]: r for r in csv.DictReader(stream, delimiter="\t")}
            assert rows[expected]["selected"] == "1" and rows[expected]["fileCount"] == "2"
            if date == "20250102":
                with (work / label / "unidentified_dicom.tsv").open(encoding="utf-8-sig") as stream:
                    unknown, = csv.DictReader(stream, delimiter="\t")
                assert Path(unknown["sourceRelativePath"]) == Path("MRIdata/50927712")
            assert nib.load(bids / label / "anat" / f"{label}_T1w.nii.gz").shape == (8, 8, 2)
            if date == "20250101":
                event_path = bids / label / "func" / f"{label}_task-nback_events.tsv"
                with event_path.open(encoding="utf-8-sig", newline="") as stream:
                    events = list(csv.DictReader(stream, delimiter="\t"))
                assert [(r["onset"], r["duration"], r["trial_type"], r["response_time"], r["value"])
                        for r in events] == [("1", "1", "0back", "n/a", "0"), ("3", "2", "2back", "n/a", "0")]
                assert rows[private_norm]["prescanNormalized"] == "1"
                assert rows[plain]["prescanNormalized"] == "0"
                assert rows[long]["over180"] == "1" and rows[long]["selected"] == "0"
                assert rows[exact]["selected"] == rows[latest]["selected"] == "1"
                for run, volumes in [(1, 180), (2, 3)]:
                    stem = bids / label / "func" / f"{label}_task-rest_run-{run}_bold"
                    assert nib.load(str(stem) + ".nii.gz").shape[-1] == volumes
                    assert "B0FieldSource" not in json.loads(stem.with_suffix(".json").read_text())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dcm2niix", type=Path)
    check_conversion(parser.parse_args().dcm2niix.resolve())
