"""Report XY fieldmap exceptions and same-study alternatives without changing BIDS."""

import argparse
import csv
import json
from collections import defaultdict
from itertools import pairwise, product
from pathlib import Path

import nibabel as nib
import numpy as np
from nibabel.nicom.csareader import get_csa_header
from pydicom import dcmread
from pydicom.errors import InvalidDicomError


TARGETS = ("rest_1", "rest_2", "rest_3", "sst", "nback", "switch", "dwi_main")


def source_direction(header):
    """Read the signed Siemens phase-encoding vector in patient RAS coordinates."""
    axes = np.asarray(header.ImageOrientationPatient, dtype=float).reshape(2, 3)
    axis = axes[{"ROW": 0, "COL": 1}[header.InPlanePhaseEncodingDirection]]
    positive, = get_csa_header(header)["tags"]["PhaseEncodingDirectionPositive"]["items"]
    assert positive in (0, 1)
    return axis * [-1, -1, 1] * (1 if positive else -1)


def opposite(first, second):
    """Allow round-off and small angulation differences (about 2.6 degrees)."""
    return np.dot(first, second) <= -0.999


def audit_record(subject, manifest):
    """Compare published pairs and find alternatives to affected retained targets.

    Retain the production completeness preference. Alternatives are review
    candidates: their eligibility does not establish registration or image quality.
    """
    with manifest.open(encoding="utf-8-sig", newline="") as stream:
        rows = list(csv.DictReader(stream, delimiter="\t"))
    candidates = defaultdict(list)
    fields = defaultdict(list)
    published = defaultdict(list)
    result = dict.fromkeys(TARGETS, "not acquired")
    alternatives = []
    for row in rows:
        kind = row["kind"]
        if kind not in {"bold", "fmap", "dwi_main", "dwi_b0"}:
            continue
        try:
            header = dcmread(row["path"], stop_before_pixels=True)
        except InvalidDicomError:
            # The source inventory also accepts preambleless MR instances.
            header = dcmread(row["path"], stop_before_pixels=True, force=True)
        assert row["uid"] == header.SeriesInstanceUID and row["study"] == header.StudyInstanceUID
        item = dict(study=row["study"], scan=row["scanIndex"], num=int(row["seriesNumber"]),
                    size=int(row["fileCount"]), kept=row["selected"] == "1",
                    direction=source_direction(header), te=float(header.EchoTime),
                    tr=float(header.RepetitionTime), uneven=row["unevenSlices"] == "1",
                    marked=row["taskMarkedFmap"], label=row["direction"], encoding=row["encoding"])
        key = row["logicalKey"] if kind == "bold" else kind
        if kind == "bold":
            item["size"] = float(row["volumeCount"])
        if item["kept"]:
            image = subject / row["bidsImageRelative"].replace("\\", "/")
            sidecar = json.loads(image.with_suffix("").with_suffix(".json").read_text())
            pe = sidecar["PhaseEncodingDirection"]
            nii = nib.load(image)
            item["shape"], item["affine"] = nii.shape[:3], nii.affine
            axis = nii.affine[:3, "ijk".index(pe[0])]
            out_vector = axis / np.linalg.norm(axis) * (-1 if pe.endswith("-") else 1)
            assert np.dot(item["direction"], out_vector) >= 0.999, f"Source/output PE mismatch: {image}"
            item["pe"] = pe
            item["source"] = sidecar.get("B0FieldSource")
            if kind in {"fmap", "dwi_b0"}:
                published[sidecar["B0FieldIdentifier"]].append(item)
        candidates[key].append(item)
        if kind == "fmap":
            fields[item["study"]].append(item)

    for key in TARGETS:
        selected = [a for a in candidates[key] if a["kept"]]
        if not selected:
            if candidates[key]:
                result[key] = "not published"
            continue
        target, = selected
        pair = published.get(target["source"], [])
        if key == "dwi_main" and pair:
            pair = [target, *pair]
        if not pair:
            result[key] = "no pair"
        else:
            a, b = pair
            opposing = opposite(a["direction"], b["direction"])
            result[key] = "opposing" if opposing else " / ".join(x["pe"] for x in pair)
            if a["shape"] != b["shape"]:
                result[key] += "; different grid dimensions"
            else:
                # Flag a grid discrepancy for review, not automatic exclusion.
                corners = list(product(*[(0, size - 1) for size in a["shape"]]))
                delta = (nib.affines.apply_affine(a["affine"], corners)
                         - nib.affines.apply_affine(b["affine"], corners))
                displacement = np.linalg.norm(delta, axis=1).max()
                if displacement > 0.1:
                    result[key] += f"; grid {displacement:.2f} mm"
            if opposing:
                continue

        for scan in candidates[key]:
            if scan["size"] != target["size"]:
                continue
            prefix = f"{key} Study {scan['scan']} #{scan['num']}"
            if key == "dwi_main":
                b0 = [v for v in candidates["dwi_b0"] if v["study"] == scan["study"]]
                for v in b0:
                    if (v["size"] == max(z["size"] for z in b0)
                            and all(v["encoding"] == z["encoding"] and v["size"] >= z["size"]
                                    for z in candidates["dwi_b0"] if z["kept"])
                            and opposite(scan["direction"], v["direction"])):
                        alternatives.append(f"{prefix} + b0 #{v['num']}")
                continue
            group = sorted(fields[scan["study"]], key=lambda v: v["num"])
            for a, b in pairwise(group):
                # Only flag consecutive scanner series; never assemble a pair
                # across an intervening rescan or import a later fieldmap.
                if not (a["num"] + 1 == b["num"] < scan["num"] and a["marked"] == b["marked"]
                        and a["label"] != b["label"] and not (a["uneven"] or b["uneven"])
                        and a["size"] == b["size"] == max(v["size"] for v in group)
                        and a["te"] == b["te"] and a["tr"] == b["tr"]
                        and opposite(a["direction"], b["direction"])):
                    continue
                alternatives.append(f"{prefix} + fmap #{a['num']}/#{b['num']}")
    return {"subject": subject.name, **result, "alternatives": " | ".join(alternatives)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dataset_root", type=Path)
    parser.add_argument("output_tsv", type=Path)
    args = parser.parse_args()
    audited = []
    subjects = sorted((args.dataset_root / "BIDS").glob("sub-XY*"))
    sources = {p.name for p in (args.dataset_root / "conversion_work").glob("sub-XY*")}
    assert subjects and {s.name for s in subjects} == sources, "BIDS and source manifests differ."
    for subject in subjects:
        manifest = args.dataset_root / "conversion_work" / subject.name / "series.tsv"
        row = audit_record(subject, manifest)
        if any(row[key] not in {"opposing", "not acquired"} for key in TARGETS):
            audited.append(row)
    with args.output_tsv.open("x", encoding="utf-8-sig", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=["subject", *TARGETS, "alternatives"], delimiter="\t")
        writer.writeheader()
        writer.writerows(audited)


if __name__ == "__main__":
    main()
