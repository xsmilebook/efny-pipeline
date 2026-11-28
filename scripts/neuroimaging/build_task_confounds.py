#!/usr/bin/env python3
"""Generate XCP-D task confounds from Brain Project PsychoPy CSV files.

Dependencies: numpy pandas nibabel nilearn.
See docs/task_background_fc.md for usage. Raw inputs are never modified.
"""

import argparse
import json
import re
from collections import defaultdict
from datetime import datetime
from pathlib import Path

import nibabel as nib
import nilearn
import numpy as np
import pandas as pd
from nilearn.glm.first_level import make_first_level_design_matrix


VERSION = "1.4.0+efny.1"
TASKS = ("nback", "switch", "sst", "rest")
EMPTY = {"", "none", "nan", "n/a"}


def numeric(df, column):
    """Treat missing columns, empty values, and 'None' as NaN, not valid trials."""
    return pd.to_numeric(df.get(column, pd.Series(index=df.index, dtype=float)), errors="coerce")


def identify_log(path):
    """Read the site, acquisition date and subject number from the log directory."""
    tasks = {name.lower() for name in re.findall(r"_(nback|switch|sst)(?=_|\.)", path.name, re.I)}
    if len(tasks) != 1:
        return None
    subject = next((match for parent in path.parents
                    if (match := re.fullmatch(r"sub-(THU|XY)(\d{8})(\d{4,})", parent.name, re.I))), None)
    if subject is not None:
        site, date, number = subject.groups()
        return f"sub-{site.upper()}{date}{number}", tasks.pop(), int(number)
    # Retain compatibility with legacy subject folders, never filename IDs.
    subject = next((match for parent in path.parents
                    if (match := re.fullmatch(r"(THU|XY)[_-](\d{8})[_-](\d+)(?:[_-].*)?", parent.name, re.I))), None)
    if subject is None:
        return None
    site, date, number = subject.groups()
    return f"sub-{site.upper()}{date}{int(number):04d}", tasks.pop(), int(number)


def clock_minute(value, offset_seconds=0, psychopy=False):
    """Return the minute modulo 60; optionally advance a PsychoPy clock by t0."""
    pattern = r"(?:^|[ _])\d{1,2}h(\d{2})\.(\d{1,2}(?:\.\d+)?)" if psychopy else (
        r"(?:^|T)\d{1,2}:(\d{2}):(\d{1,2}(?:\.\d+)?)")
    match = re.search(pattern, str(value).strip())
    if match is None:
        return None
    minute, second = int(match.group(1)), float(match.group(2))
    if not 0 <= minute < 60 or not 0 <= second < 60:
        return None
    return int((minute * 60 + second + offset_seconds) // 60) % 60


def psychopy_start_time(value):
    """Parse the full local PsychoPy start time, shared by expStart and filenames."""
    match = re.search(r"(\d{4}-\d{2}-\d{2})[ _](\d{1,2}h\d{2}\.\d{2}(?:\.\d+)?)", str(value))
    if match is None:
        return None
    stamp = " ".join(match.groups())
    pattern = "%Y-%m-%d %Hh%M.%S.%f" if stamp.count(".") == 2 else "%Y-%m-%d %Hh%M.%S"
    try:
        return datetime.strptime(stamp, pattern).isoformat(timespec="microseconds")
    except ValueError:
        return None


def add_event(events, start, stop, trial_type, t0):
    if not np.isfinite(start) or not np.isfinite(stop) or stop <= start:
        raise ValueError(f"Missing/invalid timing for {trial_type}: {start}, {stop}")
    events.append({"onset": float(start - t0), "duration": float(stop - start),
                   "trial_type": trial_type})


def block_events(df, trials, task, t0):
    """Use recorded N-back/Switch block timing; leave fixation as baseline."""
    events = []
    block_ids = numeric(trials, "Task_loop.thisN")
    if block_ids.isna().any():
        raise ValueError("Missing Task_loop.thisN")
    block_types = []
    for _, block in trials.groupby(block_ids, sort=False):
        images = block["Task_img"].astype(str).str.replace("\\", "/", regex=False)
        labels = images.str.rsplit("/", n=1).str[-1].str.replace("_name.png", "", regex=False)
        if labels.nunique() != 1:
            raise ValueError("Inconsistent Task_img within one block")
        label = labels.iloc[0]
        expected = {"0back": 20, "2back": 20} if task == "nback" else {
            "nonswitch1": 32, "nonswitch2": 32, "switch": 80}
        if label not in expected or len(block) != expected[label]:
            raise ValueError(f"Unexpected {label} block: {len(block)} trials")
        add_event(events, numeric(block, "Trial.started").iloc[0],
                  numeric(block, "Trial.stopped").iloc[-1], label, t0)
        block_types.append(label)
    expected_types = ["0back"] * 3 + ["2back"] * 3 if task == "nback" else [
        "nonswitch1", "nonswitch2", "switch"]
    if sorted(block_types) != sorted(expected_types):
        raise ValueError(f"Unexpected block types: {block_types}")
    cues = df.loc[numeric(df, "Task_name.started").notna()]
    if len(cues) != len(block_types):
        raise ValueError("Missing block cue records")
    for _, row in cues.iterrows():
        # Task_name is the approximately five-second cue routine.
        add_event(events, float(row["Task_name.started"]),
                  float(row["Task_name.stopped"]), "cue", t0)
    return events


def sst_protocol(df):
    """Infer the SST protocol from its schema, not subject IDs or observed counts."""
    has_block_loop = any(col.startswith("Block_loop.") or col.startswith("block_intro.")
                         or col == "isStopTrial" for col in df.columns)
    has_trials_loop = any(col.startswith("trials.") for col in df.columns)
    if has_block_loop and has_trials_loop:
        raise ValueError("Conflicting SST outer-loop fields")
    if has_block_loop:
        total, loops, cues, loop_column, fixation = 180, 2, 2, "Block_loop.thisN", "Fixation_2"
    elif has_trials_loop or "Trial_loop_list" in df.columns:
        total, loops, cues, loop_column, fixation = 240, 2, 0, "trials.thisN", "Fixation"
    else:
        total, loops, cues, loop_column, fixation = 120, 1, 0, None, "Fixation"
    return {"SSTVersion": f"{total}-trial", "ExpectedTrials": total, "SSTLoops": loops,
            "SSTTrialsPerLoop": total // loops, "SSTExpectedCues": cues,
            "SSTLoopColumn": loop_column, "SSTFixationRoutine": fixation}


def sst_events(df, trials, t0, protocol=None):
    """Classify SST by bad/key_resp.corr and use the target image display window."""
    protocol = sst_protocol(df) if protocol is None else protocol
    nloops, per_loop = protocol["SSTLoops"], protocol["SSTTrialsPerLoop"]
    loop_column = protocol["SSTLoopColumn"]
    loop_ids = numeric(trials, loop_column) if loop_column else pd.Series(0, index=trials.index)
    if not np.array_equal(loop_ids.to_numpy(), np.repeat(np.arange(nloops), per_loop)):
        raise ValueError(f"SST requires {nloops} complete loop(s), each with {per_loop} trials in order")
    bad = trials["bad"].astype(str).str.strip().str.lower()
    is_stop = ~bad.isin(EMPTY)
    if not bad[is_stop].str.contains("banana", regex=False).all():
        raise ValueError("Unrecognized stop stimulus in column 'bad'")
    for loop in range(nloops):
        block = trials.loc[loop_ids == loop]
        if not np.array_equal(numeric(block, "Trial_loop.thisN").to_numpy(), np.arange(per_loop)):
            raise ValueError(f"SST loop {loop}: invalid/missing Trial_loop.thisN sequence")
        nstop = int(is_stop.loc[block.index].sum())
        if nstop != 30:
            raise ValueError(f"SST loop {loop}: expected 30 stop trials, found {nstop}")
        if loop < nloops - 1:
            last_stop = numeric(block, "Trial.stopped").iloc[-1]
            next_start = numeric(trials.loc[loop_ids == loop + 1], "Trial.started").iloc[0]
            # The final fixation remains optional, but the inter-loop interval must be recorded.
            has_fixation = False
            for routine in (protocol["SSTFixationRoutine"], "Block_fix"):
                fix_starts, fix_stops = numeric(df, f"{routine}.started"), numeric(df, f"{routine}.stopped")
                valid = (np.isfinite(fix_starts) & np.isfinite(fix_stops) & (fix_stops > fix_starts)
                         & (fix_starts >= last_stop - 0.05) & (fix_stops <= next_start + 0.05))
                has_fixation = has_fixation or bool(valid.any())
            if not has_fixation:
                raise ValueError(f"SST loop {loop}: missing/invalid inter-loop fixation")
    correct = numeric(trials, "key_resp.corr")
    if not correct.isin([0, 1]).all():
        raise ValueError("Missing/invalid key_resp.corr")
    events = []
    starts = numeric(trials, "Trial_image_1.started")
    stops = numeric(trials, "Trial_image_1.stopped")
    for index in trials.index:
        if is_stop.loc[index]:
            label = "stop_success" if correct.loc[index] == 1 else "stop_fail"
        else:
            label = "go_correct" if correct.loc[index] == 1 else "go_error"
        add_event(events, starts.loc[index], stops.loc[index], label, t0)
    # Only the 180-trial protocol has cues; the 120- and 240-trial protocols have none.
    cue_starts, cue_stops = numeric(df, "block_intro.started"), numeric(df, "block_intro.stopped")
    routine_starts = numeric(df, "Block_introduction.started")
    routine_stops = numeric(df, "Block_introduction.stopped")
    cues = df.loc[cue_starts.notna() | cue_stops.notna() | routine_starts.notna() | routine_stops.notna()]
    if len(cues) != protocol["SSTExpectedCues"]:
        raise ValueError(f"{protocol['SSTVersion']} SST should contain {protocol['SSTExpectedCues']} block cues")
    if len(cues) and not np.array_equal(numeric(cues, loop_column).to_numpy(), np.arange(nloops)):
        raise ValueError("SST requires one cue for each loop in order")
    cue_sources = []
    for loop, index in enumerate(cues.index):
        cue_start, cue_stop = cue_starts.loc[index], cue_stops.loc[index]
        source = "block_intro"
        if pd.isna(cue_start) or pd.isna(cue_stop):
            # Use a complete routine interval when component timing was not recorded.
            cue_start, cue_stop = routine_starts.loc[index], routine_stops.loc[index]
            source = "Block_introduction"
        add_event(events, cue_start, cue_stop, "cue", t0)
        first_start = numeric(trials.loc[loop_ids == loop], "Trial.started").iloc[0]
        previous_stop = numeric(trials.loc[loop_ids == loop - 1], "Trial.stopped").iloc[-1] if loop else t0
        if cue_start < previous_stop - 0.05 or cue_stop > first_start + 0.05:
            raise ValueError(f"SST loop {loop}: cue must precede its trials")
        cue_sources.append(source)
    protocol["SSTCueTimingSources"] = cue_sources
    protocol["SSTCueRoutineFallbackCount"] = cue_sources.count("Block_introduction")
    return events


def load_log(path, task, subject_number=None):
    df = pd.read_csv(path, encoding="utf-8-sig", keep_default_na=False)
    trials = df.loc[numeric(df, "Trial.started").notna()]
    expected = {"nback": 120, "switch": 144, "sst": None}[task]
    info = {"CSV": str(path), "NTrials": len(trials), "ExpectedTrials": expected,
            "Complete": False, "FinalFixation": False, "Reason": ""}
    try:
        if task == "sst":
            info.update(sst_protocol(df))
            expected = info["ExpectedTrials"]
        if len(trials) != expected:
            raise ValueError(f"Expected {expected} trials, found {len(trials)}")
        starts, stops = numeric(trials, "Trial.started"), numeric(trials, "Trial.stopped")
        if not np.isfinite(stops).all() or not (stops > starts).all():
            raise ValueError("Missing/invalid trial end records")
        if not (np.diff(starts) > 0).all():
            raise ValueError("Non-increasing trial timestamps")
        trigger = (numeric(df, "MRI_Signal_s.started") + numeric(df, "MRI_Signal_s.rt")).dropna()
        if len(trigger) != 1:
            raise ValueError("Expected exactly one MRI_Signal_s trigger")
        t0 = float(trigger.iloc[0])
        if not np.isfinite(t0):
            raise ValueError("Invalid scanner trigger")
        exp_starts = df.get("expStart", pd.Series(dtype=str)).astype(str).str.strip()
        exp_starts = exp_starts.loc[~exp_starts.str.lower().isin(EMPTY)].unique()
        info["PsychoPyStartTime"] = psychopy_start_time(exp_starts[0]) if len(exp_starts) == 1 else None
        info["PsychoPyTriggerMinute"] = clock_minute(
            exp_starts[0], offset_seconds=t0, psychopy=True) if len(exp_starts) == 1 else None
        # The final Block_fix.stopped component may be absent in complete logs.
        final_fix = pd.concat([numeric(df, c) for c in (
            "Fixation.stopped", "Fixation_2.stopped", "Block_fix.stopped")]).max()
        info["FinalFixation"] = bool(final_fix > stops.iloc[-1])
        events = sst_events(df, trials, t0, info) if task == "sst" else block_events(df, trials, task, t0)
        events = pd.DataFrame(events).sort_values("onset", ignore_index=True)
        if (events.onset < -0.05).any():
            raise ValueError("Task event occurs before scanner trigger")
        info.update(Complete=True, T0=t0, TaskEnd=float(stops.iloc[-1] - t0),
                    Reason="ok" if info["FinalFixation"] else "Full trial count; final fixation not recorded")
        return info, events
    except (ValueError, KeyError) as error:
        info["Reason"] = str(error)
        return info, None


def select_log(paths, task, subject_number=None, acquisition_time=None, minute_source="trigger"):
    """Prefer complete logs with final fixation, then select the latest start."""
    parsed = []
    for path in paths:
        try:
            info, events = load_log(path, task, subject_number)
        except (ValueError, OSError, pd.errors.ParserError) as error:
            info, events = {"CSV": str(path), "Complete": False, "Reason": str(error)}, None
        stamp = re.search(r"\d{4}-\d{2}-\d{2}_\d{2}h\d{2}\.\d{2}(?:\.\d+)?", path.name)
        info["FileTime"] = stamp.group(0) if stamp else path.name
        info["StartTime"] = info.get("PsychoPyStartTime") or psychopy_start_time(info["FileTime"])
        info["StartTimeSource"] = (
            "expStart" if info.get("PsychoPyStartTime") else "filename" if info["StartTime"] else None)
        # Retain minute differences for auditing only; they do not select a CSV.
        info["PsychoPyFileMinute"] = clock_minute(info["FileTime"], psychopy=True)
        info["MinuteSource"] = "expStart + t0" if minute_source == "trigger" else "filename"
        info["PsychoPyMinute"] = info.get(
            "PsychoPyTriggerMinute" if minute_source == "trigger" else "PsychoPyFileMinute")
        info["AcquisitionTime"] = acquisition_time
        info["AcquisitionMinute"] = clock_minute(acquisition_time)
        info["MinuteDifference"] = None
        if info["PsychoPyMinute"] is not None and info["AcquisitionMinute"] is not None:
            difference = abs(info["PsychoPyMinute"] - info["AcquisitionMinute"])
            # Ignore hour offsets, including the 59-to-00 minute boundary.
            info["MinuteDifference"] = min(difference, 60 - difference)
        info["Selected"] = False
        parsed.append((info, events))
    complete = [pair for pair in parsed if pair[0]["Complete"]]
    if not complete:
        return None, None, [pair[0] for pair in parsed]
    eligible = [pair for pair in complete if pair[0]["FinalFixation"]] or complete
    latest = eligible
    if len(eligible) > 1:
        if any(pair[0]["StartTime"] is None for pair in eligible):
            for info, _ in parsed:
                info["SelectionError"] = (
                    "Multiple eligible CSVs require valid expStart or filename start timestamps")
            return None, None, [pair[0] for pair in parsed]
        latest_time = max(pair[0]["StartTime"] for pair in eligible)
        latest = [pair for pair in eligible if pair[0]["StartTime"] == latest_time]
    # Equal start times use the filename timestamp, then path, for a stable tie-break.
    chosen = max(latest, key=lambda pair: (psychopy_start_time(pair[0]["FileTime"]) or "", pair[0]["CSV"]))
    chosen[0]["Selected"] = True
    chosen[0]["NCompleteCandidates"] = len(complete)
    chosen[0]["NEligibleCandidates"] = len(eligible)
    chosen[0]["SelectionMethod"] = (
        "latest start time (final fixation preferred)" if len(complete) > 1 else "only complete CSV")
    chosen[0]["StartTimeTied"] = len(latest) > 1
    return chosen[0], chosen[1], [pair[0] for pair in parsed]


def scan_info(bold):
    """Read the NIfTI header without loading the full BOLD array."""
    shape = nib.load(str(bold)).shape
    if len(shape) != 4 or shape[3] < 2:
        raise ValueError(f"Expected a 4D BOLD: {bold}")
    prefix = bold.name.split("_bold.nii")[0]
    metadata = json.loads((bold.parent / f"{prefix}_bold.json").read_text(encoding="utf-8-sig"))
    tr = float(metadata["RepetitionTime"])
    if not np.isfinite(tr) or tr <= 0:
        raise ValueError("Invalid RepetitionTime")
    return shape[3], tr, metadata.get("AcquisitionTime")


def run_entities(path):
    """Identify an acquisition independently of derivative space/resolution/description."""
    keys = {"sub", "ses", "task", "acq", "ce", "rec", "dir", "run", "echo", "part"}
    return {key: value for key, value in re.findall(r"(?:^|_)([a-z]+)-([^_.]+)", path.name)
            if key in keys}


def frame_time_reference(bold, tr, fmriprep_dir=None, manual_offset=None):
    """Read the matching fMRIPrep StartTime; never silently assume zero or half a TR."""
    def validate_offset(value, source):
        try:
            offset = float(value)
        except (TypeError, ValueError) as error:
            raise ValueError(f"Invalid StartTime/frame-time-offset in {source}: {value!r}") from error
        if isinstance(value, bool) or not np.isfinite(offset) or not 0 <= offset < tr:
            raise ValueError(f"StartTime/frame-time-offset must be >= 0 and < TR ({tr} s): {source}")
        return offset

    if manual_offset is not None:
        return {"FrameTimeOffsetSeconds": validate_offset(manual_offset, "--frame-time-offset"),
                "FrameTimeOffsetSource": "--frame-time-offset", "FrameTimeOffsetJSONs": []}
    if fmriprep_dir is None:
        raise ValueError("Specify --fmriprep-dir to read StartTime, or an explicit --frame-time-offset")
    identity = run_entities(bold)
    subject_dir = fmriprep_dir / f"sub-{identity['sub']}"
    # BOLD sidecars contain StartTime in the local examples; mask sidecars may not.
    # Use masks only if no matching preprocessed BOLD sidecar supplies StartTime.
    for pattern in ("*_desc-preproc_bold.json", "*_desc-brain_mask.json"):
        references = []
        for path in sorted(subject_dir.rglob(pattern)):
            if path.parent.name != "func" or run_entities(path) != identity:
                continue
            metadata = json.loads(path.read_text(encoding="utf-8-sig"))
            if "StartTime" not in metadata:
                continue
            offset = validate_offset(metadata["StartTime"], path)
            if "RepetitionTime" in metadata:
                try:
                    metadata_tr = float(metadata["RepetitionTime"])
                except (TypeError, ValueError) as error:
                    raise ValueError(f"Invalid RepetitionTime in {path}") from error
                if not np.isclose(metadata_tr, tr, rtol=0, atol=1e-6):
                    raise ValueError(f"fMRIPrep RepetitionTime differs from BIDS TR ({tr} s): {path}")
            references.append((path, offset))
        if references:
            offset = references[0][1]
            if any(not np.isclose(value, offset, rtol=0, atol=1e-9) for _, value in references):
                details = "; ".join(f"{path}: {value}" for path, value in references)
                raise ValueError(f"Conflicting fMRIPrep StartTime values for {bold.name}: {details}")
            return {"FrameTimeOffsetSeconds": offset, "FrameTimeOffsetSource": "fMRIPrep StartTime",
                    "FrameTimeOffsetJSONs": [str(path) for path, _ in references]}
    raise ValueError(f"No matching fMRIPrep JSON with StartTime for {bold.name} under {subject_dir}")


def make_design(events, nframes, tr, offset):
    """Sample the HRF at volume start + StartTime, keeping scanner-relative events unchanged."""
    if not 0 <= offset < tr:
        raise ValueError("frame-time-offset must be >= 0 and < TR (seconds)")
    if events.onset.max() >= nframes * tr or (events.onset + events.duration).max() > nframes * tr + 0.1:
        raise ValueError("Modeled task events extend beyond BOLD acquisition; check CSV/BOLD pairing")
    design = make_first_level_design_matrix(
        frame_times=np.arange(nframes) * tr + offset, events=events,
        hrf_model="spm", drift_model=None, add_regs=None)
    design = design.drop(columns="constant").add_prefix("task_")
    if not np.isfinite(design.to_numpy()).all() or (design.std() < 1e-10).any():
        raise ValueError("Non-finite/constant task regressor")
    return design


def write_outputs(out_dir, relative_dir, prefix, design, events, provenance):
    folder = out_dir / relative_dir
    folder.mkdir(parents=True, exist_ok=True)
    stem = f"{prefix}_desc-confounds_timeseries"
    design.to_csv(folder / f"{stem}.tsv", sep="\t", index=False, float_format="%.10g")
    descriptions = {
        col: {"Description": "Zero placeholder for rest" if col == "task_rest" else
              "Task effect to REMOVE; SPM canonical HRF, no HRF derivatives or drift terms"}
        for col in design.columns}
    descriptions["TaskDesignProvenance"] = provenance
    (folder / f"{stem}.json").write_text(json.dumps(descriptions, indent=2, ensure_ascii=False), encoding="utf-8")
    events.to_csv(folder / f"{prefix}_events.tsv", sep="\t", index=False, float_format="%.6f")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--psych-dir", type=Path, required=True)
    parser.add_argument("--bids-dir", type=Path, required=True)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--subjects", nargs="+", help="Optional BIDS subject labels, with or without the sub- prefix")
    parser.add_argument("--tasks", nargs="+", choices=TASKS, default=list(TASKS))
    timing = parser.add_mutually_exclusive_group(required=True)
    timing.add_argument("--fmriprep-dir", type=Path,
                        help="fMRIPrep root containing sub-* folders; read each run's JSON StartTime")
    timing.add_argument("--frame-time-offset", type=float,
                        help="Explicit manual sampling offset in seconds, instead of reading fMRIPrep JSON")
    parser.add_argument("--match-time-source", choices=("trigger", "filename"), default="trigger",
                        help="Minute audit only: expStart+t0 (default) or filename; does not affect CSV selection")
    parser.add_argument("--overwrite", action="store_true", help="Replace previously generated files")
    args = parser.parse_args()
    if not args.psych_dir.is_dir() or not args.bids_dir.is_dir():
        parser.error("psych-dir and bids-dir must exist")
    if args.fmriprep_dir is not None and not args.fmriprep_dir.is_dir():
        parser.error("fmriprep-dir must exist and contain sub-* folders")
    # Keep derivatives outside raw BIDS/PSYCH to avoid treating outputs as inputs.
    out = args.out_dir.resolve()
    if any(out == root.resolve() or root.resolve() in out.parents for root in (args.bids_dir, args.psych_dir)):
        parser.error("out-dir must be outside the raw BIDS and PSYCH folders")
    selected = None if not args.subjects else {"sub-" + s.removeprefix("sub-") for s in args.subjects}
    logs = defaultdict(list)
    for path in sorted(args.psych_dir.rglob("*.csv")):
        identity = identify_log(path)
        if identity is not None:
            subject, task, number = identity
            logs[subject, task].append(path)
    runs = []
    for subject_dir in sorted(args.bids_dir.glob("sub-*")):
        if not subject_dir.is_dir() or (selected is not None and subject_dir.name not in selected):
            continue
        for bold in sorted(subject_dir.rglob("*_bold.nii*")):
            match = re.search(r"_task-([^_]+)_", bold.name)
            if bold.is_file() and bold.name.endswith((".nii", ".nii.gz")) and match:
                task = match.group(1).lower()
                if task in args.tasks:
                    runs.append((subject_dir.name, task, bold))
    if not runs:
        parser.error("No matching BIDS BOLD runs")
    counts = defaultdict(int)
    for subject, task, bold in runs:
        counts[subject, task] += 1
        prefix = bold.name.split("_bold.nii")[0]
        target = out / bold.parent.relative_to(args.bids_dir) / f"{prefix}_desc-confounds_timeseries.tsv"
        if target.exists() and not args.overwrite:
            parser.error(f"Output already exists: {target}; use a new out-dir or --overwrite")
    out.mkdir(parents=True, exist_ok=True)
    dataset = {"Name": "Brain Project task confounds", "BIDSVersion": "1.9.0", "DatasetType": "derivative",
               "GeneratedBy": [{"Name": "build_task_confounds.py", "Version": VERSION}]}
    (out / "dataset_description.json").write_text(json.dumps(dataset, indent=2), encoding="utf-8")
    summary, candidates = [], []
    for subject, task, bold in runs:
        record = {"Subject": subject, "Task": task, "BOLD": str(bold), "Status": "error"}
        try:
            nframes, tr, acquisition_time = scan_info(bold)
            record.update(NFrames=nframes, TR=tr, AcquisitionTime=acquisition_time)
            reference = frame_time_reference(bold, tr, args.fmriprep_dir, args.frame_time_offset)
            offset = reference["FrameTimeOffsetSeconds"]
            record.update(reference)
            info = {}
            if task == "rest":
                # A zero column lets rest use the same YAML without removing signal.
                design = pd.DataFrame({"task_rest": np.zeros(nframes)})
                events = pd.DataFrame(columns=["onset", "duration", "trial_type"])
            else:
                if counts[subject, task] > 1:
                    raise ValueError("Multiple BOLD scans for this subject/task: explicit CSV-run pairing is required")
                paths = logs.get((subject, task), [])
                if not paths:
                    raise ValueError("No matching PsychoPy CSV")
                info, events, audit = select_log(paths, task, acquisition_time=acquisition_time,
                                                minute_source=args.match_time_source)
                candidates.extend({"Subject": subject, "Task": task, **item} for item in audit)
                if info is None:
                    message = next((item["SelectionError"] for item in audit if "SelectionError" in item),
                                   "No complete CSV")
                    raise ValueError(f"{message}; see candidate_files.tsv")
                if info["NCompleteCandidates"] > 1 or not info["FinalFixation"]:
                    print(f"WARNING {subject} {task}: {info['Reason']}; "
                          f"{info['NCompleteCandidates']} complete CSV(s); "
                          f"{info['NEligibleCandidates']} after fixation preference; "
                          f"start={info['StartTime']} ({info['StartTimeSource']}); selected {info['CSV']}")
                design = make_design(events, nframes, tr, offset)
                record.update({key: info[key] for key in (
                    "CSV", "NTrials", "FinalFixation", "T0", "MinuteSource", "PsychoPyMinute",
                    "AcquisitionMinute", "MinuteDifference", "StartTime", "StartTimeSource",
                    "NCompleteCandidates", "NEligibleCandidates", "SelectionMethod", "StartTimeTied")})
                record.update({key: value for key, value in info.items() if key.startswith("SST")})
            provenance = {"SourceBOLD": str(bold), "SourceCSV": info.get("CSV"),
                          "ScannerTriggerSeconds": info.get("T0"), "RepetitionTime": tr,
                          **reference, "NFrames": nframes,
                          "NilearnVersion": nilearn.__version__, "DummyVolumesRemovedHere": 0,
                          "LogSelection": {key: info[key] for key in (
                              "MinuteSource", "PsychoPyMinute", "AcquisitionTime", "AcquisitionMinute",
                              "MinuteDifference", "StartTime", "StartTimeSource", "FinalFixation",
                              "NCompleteCandidates", "NEligibleCandidates", "SelectionMethod",
                              "StartTimeTied") if key in info},
                          "SSTTiming": "Trial_image_1.started to Trial_image_1.stopped"}
            if task == "sst":
                provenance["SSTProtocol"] = {key: value for key, value in info.items()
                                             if key.startswith("SST") or key == "ExpectedTrials"}
            prefix = bold.name.split("_bold.nii")[0]
            write_outputs(out, bold.parent.relative_to(args.bids_dir), prefix, design, events, provenance)
            record.update(Status="ok", NRegressors=len(design.columns), Columns=",".join(design.columns))
            print(f"OK {subject} {task}: {nframes} frames, {len(design.columns)} column(s), "
                  f"frame-time-offset={offset:g} s ({reference['FrameTimeOffsetSource']})")
        except (ValueError, KeyError, OSError) as error:
            record["Message"] = str(error)
            print(f"ERROR {subject} {task}: {error}")
        summary.append(record)
    pd.DataFrame(summary).to_csv(out / "processing_summary.tsv", sep="\t", index=False)
    pd.DataFrame(candidates, columns=list(dict.fromkeys(
        ["Subject", "Task", "CSV", "Complete", "Selected", "Reason"] +
        [key for row in candidates for key in row]))).to_csv(out / "candidate_files.tsv", sep="\t", index=False)
    unused = sorted({subject for subject, _ in logs} - {subject for subject, _, _ in runs})
    if unused:
        print("INFO: No selected BIDS scans for PsychoPy subject(s): " + ", ".join(unused))
    failures = sum(row["Status"] == "error" for row in summary)
    print(f"Saved to {out}; {len(summary) - failures}/{len(summary)} runs succeeded")
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
