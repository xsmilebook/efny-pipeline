#!/usr/bin/env bash
#SBATCH --job-name=xy_fmriprep_submit
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
#SBATCH -p q_fat_c
#SBATCH --qos=high_c

set -euo pipefail
cd "$SLURM_SUBMIT_DIR"
export OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 OMP_NUM_THREADS=1
uv run --offline --no-sync python - <<'PY'
"""Freeze acquired XY runs and submit paired rest/task arrays for the November cohort."""
from collections import Counter
from pathlib import Path
import fcntl
import os
import subprocess

from imaging.config import load_config, module_path
from imaging.pipeline import input_scans, prepare, submit
from imaging.rest import write_csv

path = Path("configs/neuroimaging_stc.json").resolve()
rest = load_config(path, "XY", scope="rest")
task = load_config(path, "XY", scope="task")
assert path.parent.parent == Path(rest["project_root"])
root = Path(rest["bids_dir"])
rest_logs = module_path(rest, "fmriprep", "logs")
task_logs = module_path(task, "fmriprep", "logs")
for logs in (rest_logs, task_logs):
    logs.mkdir(parents=True, exist_ok=True)

# A partially submitted batch must be resumed from its existing receipt.
lock = (rest_logs / "batch_submission.lock").open("a")
fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
for logs in (rest_logs, task_logs):
    assert not list(logs.glob("array_subjects_*.txt")), f"Review the existing array before retrying: {logs}"
    assert not list((logs / "completed").glob("*.json")), f"Existing preprocessing results: {logs}"

subjects = sorted(p.name for p in root.glob("sub-XY*") if p.is_dir())
tasks = task["task_fmri"]["tasks"]
coverage = []
for subject in subjects:
    counts = Counter()
    for bold in (root / subject / "func").glob("*_bold.nii*"):
        entities = dict(part.split("-", 1) for part in bold.name.split("_")[:-1])
        assert "sub-" + entities["sub"] == subject and entities["task"] in ["rest", *tasks], bold
        counts[entities["task"]] += 1
    coverage.append(dict(subject=subject, **{name: counts[name] for name in ["rest", *tasks]}))

task_subjects = [row["subject"] for row in coverage if any(row[name] for name in tasks)]
assert len(subjects) == 134 and len(task_subjects) == 132, "XY cohort changed; review the BIDS inventory"
assert all(row["rest"] == 3 for row in coverage)
assert {name: sum(r[name] for r in coverage) for name in tasks} == {"sst": 132, "nback": 132, "switch": 130}
assert set(subjects) - set(task_subjects) == {"sub-XY202405300148", "sub-XY202411140202"}

selected = task_logs / "subjects_with_task_bold.txt"
selected.write_text("\n".join(task_subjects) + "\n", encoding="utf-8")
prepare(rest, None)
prepare(task, selected)
rest_scans, task_scans = input_scans(rest), input_scans(task)
observed = Counter((s["subject"], s.get("task", "rest")) for s in rest_scans + task_scans)
assert all(observed[row["subject"], name] == row[name] for row in coverage for name in ["rest", *tasks])
write_csv(module_path(task, "fmriprep", "tables") / "acquired_runs.csv", coverage)
print("Controller", os.environ["SLURM_JOB_ID"], "commit",
      subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
      "git status", subprocess.check_output(["git", "status", "--porcelain", "-uno"], text=True).strip() or "clean",
      "BIDS", root, flush=True)
parent = submit(rest, "fmriprep", path, rest_scans, None, False)
submit(task, "fmriprep", path, task_scans, selected, False, rest_receipt=parent)
PY
