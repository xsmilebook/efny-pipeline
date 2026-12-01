# efny-pipeline

## 本地与集群开发

目录约定见 [ARCHITECTURE.md](ARCHITECTURE.md)，协作规则见 [AGENTS.md](AGENTS.md)，
运行环境与 Slurm 约定见[集群使用说明](docs/cluster_usage.md)。

代码与文档通过 Git 交换：切换开发端前提交并推送，另一端检查工作区和分支后拉取。
Windows 与 Linux 各自建立仓库根目录 `.venv`，已有依赖清单与锁文件纳入 Git。
数据和结果由各端独立管理，当前不配置镜像、双向同步或自动传输；运行前确认当前端的输入可用。

现有 MATLAB 批量入口仍使用 Windows 绝对路径，DICOM 转换入口固定使用 4 个 worker。
集群运行前需针对实际路径、Linux 版 `dcm2niix` 和 Slurm CPU 配额调整入口并进行小规模验证；
上述 MATLAB 转换入口尚未验证计算节点运行。批量转换和并行任务应提交 Slurm。
Python 依赖由 `pyproject.toml`、`uv.lock` 管理；原序列目录清单脚本仍仅使用标准库。

正式运行需记录代码 commit、工作区状态、命令、输入范围与位置、输出位置、软件版本和作业编号。
下文事件替换的传输说明仅适用于明确要求执行的单次替换，不表示本项目已建立数据同步。

## BIDS 静息态／任务态预处理、头动与功能连接

完整方法、路径与分阶段提交命令见[静息态影像流程](docs/neuroimaging_preprocessing.md)。
主配置为 [configs/neuroimaging_stc.json](configs/neuroimaging_stc.json)，默认集群项目根目录为
`/ibmgpfs/cuizaixu_lab/xuhaoshu/projects/efny-pipeline`，THU 的只读 BIDS 输入为
`/ibmgpfs/cuizaixu_lab/liyang/BrainProject25/Tsinghua_data/BIDS_new`。
XY 保留独立配置，`bids_dir` 当前为空，填写后才能运行。

2026-10-21 起，静息态与任务态主分析统一启用 slice timing correction（STC），
主配置的 `fmriprep.ignore=[]`，不添加 `--ignore slicetiming`。
静息态沿用 `data/interim/neuroimaging/fmriprep/THU/rest/`；
任务态独立写入 `data/interim/neuroimaging/fmriprep/THU/task/`。
历史 [configs/neuroimaging.json](configs/neuroimaging.json) 保留 no-STC 设置，
供尚在运行的作业完成使用，不作为新主分析的默认配置。
no-STC 已运行和已完成的数据、缓存均保留。

任务态专属入口为 [run_fmriprep_task.sbatch](scripts/neuroimaging/run_fmriprep_task.sbatch)，
明确选择 `sst`、`nback`、`switch`，其余容器分析参数与静息态一致。
使用 `efny-imaging prepare --scope task` 准备输入清单，
再使用 `efny-imaging submit --scope task --stage fmriprep` 提交；被试清单需先审核。
任务态支持不带 `run-*` 的单 run 命名，缺少 STC 元数据时直接报错。
湘雅直接批量提交 rest 与有任务采集的 task，使用[共享 FreeSurfer 的 XY 入口](docs/task_fmri_preprocessing.md#湘雅-rest-与-task-批量执行)。
完整命令、路径及范围说明见[任务态 STC 预处理](docs/task_fmri_preprocessing.md)。

任务协变量生成入口为 `scripts/neuroimaging/build_task_confounds.py`，可读取 THU 和 XY 的原始 PsychoPy 日志及对应 fMRIPrep 时间参考。[依赖和集群运行命令](docs/task_background_fc.md#任务协变量生成)

THU task 已新增 36P＋任务效应联合回归及逐 run background FC 入口，
使用 `--scope task --task <sst|nback|switch>`，下游路径显式使用 `task_background/<task>`。
输入准备、提交和完成审计见[任务态 background FC](docs/task_background_fc.md)，
原始修改方案见 [PLAN.md](PLAN.md)。2026-10-28 协变量已更新至生成器 1.4.0，
现有 1,507/1,522 个 run 的采样参考改为各自 fMRIPrep StartTime。
使用 `submit_task_background.sbatch` 冻结就绪范围并先运行真实试跑；三个任务试跑均通过后，
自动提交剩余被试并安排完成审计。缺失的 15 个 run 单独记录，不生成替代协变量。

静息态入口仅支持 `sub-*/func/*_task-rest_run-*_bold.nii[.gz]`，不支持 `ses-*` 或多回波输入。
默认使用 fMRIPrep 25.2.5、XCP-D 26.0.2／36P／0.01–0.1 Hz 带通且不做逐帧 censoring。
头动按原始 fMRIPrep FD 计算：数据集内 mean FD ≤ Q3 + 1.5 IQR，FD > 0.3 mm 的帧比例 ≤ 25%，
至少 2 个合格 run。合格 run 按编号拼接计算 Pearson r 与 Fisher z，图谱为
4S156Parcels／4S256Parcels／4S456Parcels，包含非皮层节点。

登录节点准备离线 Python 环境后，从集群项目根目录运行：

```bash
uv run --offline --no-sync efny-imaging prepare --dataset THU
uv run --offline --no-sync efny-imaging submit --stage fmriprep --dataset THU --dry-run
uv run --offline --no-sync efny-imaging submit --stage fmriprep --dataset THU
```

待作业完成并核查产物后，按手册继续提交 XCP-D、头动、QC 和 FC。
fMRIPrep 全批成功判断使用参考项目的 `check_fmriprep_success.sh`，由
`scripts/neuroimaging/check_fmriprep_success.sbatch` 仅适配路径和日志命名，再补做时间轴审计。
用户明确授权后的缓存清理及 XCP-D 试跑后提交流程见
[缓存清理与 XCP-D 提交](docs/fmriprep_cleanup_xcpd.md)。
四个作业入口为 `scripts/neuroimaging/run_{fmriprep,xcpd,head_motion,rest_fc}.sbatch`；
全部仅使用 `q_fat_c`。fMRIPrep 默认每被试 6 个 CPU，XCP-D、头动及 FC 默认各 1 个 CPU。
fMRIPrep 沿用参考脚本的 `--nprocs 6 --omp-nthreads 6`；其余与参考项目的差异见
[参数对照与原因](docs/neuroimaging_reference_audit.md)。
`efny-imaging submit --stage fmriprep` 现在一次提交一个被试作业数组，
并发上限由主配置的 `slurm.fmriprep_max_concurrent=72` 控制（`--array=0-N%72`）。
每个数组任务仍为一名被试、6 核，其余任务排队。上限针对本次提交的数组，
多次独立提交或直接逐被试执行 sbatch 不共享该上限。原提交命令无需改变。
2026-10-22 已将正在等待的任务态数组 `15428647` 从 48 并发调整为 72；
更改配置不会自动调整既有数组，实际调度使用 `scontrol update JobId=15428647 ArrayTaskThrottle=72`。
fMRIPrep 通过 `--qos=high_c` 请求调度服务等级，统一配置为 `slurm.fmriprep_qos`；
直接提交主脚本也默认使用该 QoS。分区仍为 `q_fat_c`。
fMRIPrep 跳过 BIDS 验证，运行失败后再检查输入；fMRIPrep 和 XCP-D 均保留参考代理
`http://10.11.100.5:3128`，显式传入容器环境。
容器版本检查使用与正式处理相同的挂载，确保启动时能访问 TemplateFlow 缓存。
fMRIPrep 和 XCP-D 的完整容器命令及分析参数直接列在
[run_fmriprep.sbatch](scripts/neuroimaging/run_fmriprep.sbatch) 和
[run_xcpd.sbatch](scripts/neuroimaging/run_xcpd.sbatch) 中，可逐项检查和修改。
共享配置保留路径与参数值；`src/imaging/` 负责输入清单、提交、结果审计及头动／FC 计算。
XCP-D 的可选图谱挂载参数允许为空，作业脚本兼容集群 Bash 4.2 的严格变量检查。
试跑后的控制入口可按已授权的完整流程依次执行全批 XCP-D 审计、头动、QC、FC 和矩阵审计，
前置步骤失败时停止推进；731 人下游清单及原始 745 人审计的保存方式见
[执行说明](docs/fmriprep_cleanup_xcpd.md)。
主分析头动结果优先查看 `outputs/tables/neuroimaging/head_motion/<dataset>/rest/subject_qc.csv`：
每名被试一行，包含被试 QC 结论及各 run 的帧数、平均 FD、高头动比例和 QC 结论，
不包含文件路径。`run_qc.csv` 用于逐 run 核对及 FC 输入，也不包含路径列。
对当前配置对应的结果运行 `uv run --offline --no-sync efny-imaging export-motion-qc --dataset THU`
即可更新表格形式，不重新计算头动阈值或 FC；默认读取 STC 版本。
具体列名见[影像流程](docs/neuroimaging_preprocessing.md)。
THU 静息态校正头动 confounds 后重算 XCP-D、头动和 FC，使用
[替换与重算入口](docs/thu_rest_confounds_refresh.md)；该入口先核验全部 run，
备份原 confounds 和来源记录，再清理旧 XCP-D 缓存与下游结果，并通过真实试跑衔接全批重算。
THU task 的 25.2.7 头动修复使用仓库中的 `batch_run_recomputemotion.sh` 与
`recompute_motion_25_2_7.sh` task 适配入口；与 rest 的输入和结果隔离，
先 staging 核验再覆盖及重跑，见[本轮记录](docs/sessions/2026-11-01_task_motion_refresh.md)。
需要准备 25.2.7 容器时，使用 `build_fmriprep_motion_image.sbatch` 从官方版本构建并验证；
该镜像仅用于头动重算，主 fMRIPrep 影像配置不随之更换。
节点故障后确认存在损坏缓存时，可按明确失败名单使用
`scripts/neuroimaging/retry_xcpd_clean.sbatch` 清理指定被试并重提，
该入口的删除范围和输入清单要求见上述执行说明。
本地合成数据验证不等于集群容器验证，首次正式批量运行前需先提交少量被试。

## MRI series-folder inventory

`export_series_folders.py` recursively searches below each subject's `MRIdata`. It exports a directory when one or more of its immediate child-folder names match this cohort's sequence conventions: `EP2D_`, `LOCALIZER`, `PHOENIXZIPREPORT`, `SMS*_BOLD_`, `SMS*_DIFF_`, `T1_`, or `T2_`. For each exported directory, it records the path relative to `MRIdata` and only the child folders matching these prefixes. It performs no file inspection, DICOM reading, scan/session inference, or BIDS inference.

This detection is independent of depth, so both `MRIdata/container/sequence` and `MRIdata/wrapper/container/sequence` layouts are supported. A directory containing only unfamiliar sequence names will not be exported until its prefix is added to `SEQUENCE_FOLDER_PATTERN`.

It writes two complementary files:

- `series_folders.jsonl`: primary GPT input; one complete JSON object per subject.
- `series_folders.csv`: one row per sequence folder, for spreadsheet QA.

The output replaces the original subject-folder name with the compact subject ID, but preserves the path below `MRIdata` as `relative_path`. These relative paths may contain scanner-export names and should be reviewed before sharing outside the project.

## Run

```powershell
python .\scripts\neuroimaging\export_series_folders.py "Z:\xuhaoshu\20260909_bp_DICOM"
```

Outputs are written to:

- `outputs/logs/neuroimaging/series_folder_inventory/series_folders.jsonl`
- `outputs/tables/neuroimaging/series_folder_inventory/series_folders.csv`

## Output meaning

Each JSONL subject object contains:

- `subject_id`: compact ID parsed from the source folder, such as `THU_482`.
- `sequence_containers`: directories that directly contain one or more matching sequence folders.
- `relative_path`: the container path relative to the subject's `MRIdata`; `.` means `MRIdata` itself.
- `sequence_folders`: only the literal child-folder names matching the configured prefixes.

The inventory deliberately does not decide whether a folder is raw, derived, repeated, interrupted, or BIDS-compatible.

## Suggested GPT prompt

Upload `series_folders.jsonl` and ask:

> This file lists the sequence-folder names under each subject's scanner Study directory. Summarize which sequences each subject has, group obvious folder-name families such as localizer, fieldmap/reverse-PE, BOLD rest/task, diffusion, T1 and T2, and compare missing, additional, or repeated sequence-folder names. Separate literal observations from hypotheses and do not infer acquisition parameters absent from folder names.

## Checked DICOM to BIDS conversion

`dicom2bids_checked.m` is the one-session conversion entry for one participant.
It discovers scan containers below `MRIdata`, resolves supported BOLD rescans
before conversion, excludes derived DWI folders, pairs complete AP/PA
fieldmaps, and assigns fieldmap runs by acquisition time. It refuses existing
subject output directories instead of overwriting them.

Repeated Prescan Normalize T1, T2, main DWI, and DWI B0 series are resolved by
keeping the series with the most DICOM files and then the latest acquisition
time. A repeated rest run prefers the latest 180-volume candidate. If no
180-volume candidate exists, the latest available run is retained with a
warning. When multiple event CSV files match one retained task, the file with
the most data rows is retained; filename timestamps select the latest file only
when the largest row count is tied. PsychoPy task names are recognized only as
underscore-delimited `_SST_`, `_nback_`, or `_switch_` filename tokens.
Timestamps with or without milliseconds are accepted.

Within one scan container, fieldmaps with the largest DICOM file count are
treated as complete. Regular and `_TASK` AP/PA candidates are paired in
`SeriesNumber` order. Each retained BOLD run is linked to exactly one complete
pair in the same scan: the pair whose larger AP/PA `SeriesNumber` is the
largest value still below the BOLD `SeriesNumber`. For example, fieldmap
series 5/6 precede and are assigned to BOLD series 7, while fieldmap series
10/11 are assigned to BOLD series 12. Conversion stops if any retained BOLD
has no preceding complete pair. Incomplete fieldmaps are omitted with a
warning.
If the retained pair's converted JSON files report non-opposing
`PhaseEncodingDirection` values, the converter emits a
`DICOM2BIDS:NonOpposingPhaseEncoding` warning and continues writing the
generated NIfTI and JSON files to BIDS.

DWI B0 selection is restricted to the source scan containing the retained main
DWI. Conversion stops if that scan has no DWI B0 series. This rule governs the
DWI B0 `IntendedFor` link to DWI and does not change functional fieldmap links
to BOLD.

The converter creates only BIDS modality directories that receive selected
data; it does not emit empty modality directories, selection statistics, or
event-selection console messages.

The source folder name `THU_YYYYMMDD_ID_*` is converted directly to
`sub-THUYYYYMMDDXXXX`; three-digit IDs receive a leading zero, four-digit IDs
are unchanged, and all name text after the numeric ID is excluded.

Auxiliary and unsupported folders are classified by name and skipped before
DICOM inspection. Empty `LOCALIZER*` or `PHOENIXZIPREPORT*` directories do not
stop subject conversion.

Selected series are passed to `dcm2niix` with `-i y`; checks on this cohort
confirmed that it does not exclude the selected Prescan Normalize T1 or DWI B0
series. On Windows, a selected series containing a DICOM path of 260 characters
or more is exposed to `dcm2niix` through a unique short temporary directory
junction. If the source location does not support junctions, the series is
copied to a short local temporary directory with sequential file names. These
temporary inputs are isolated across parallel workers and removed when the
series conversion finishes or raises an error. A conversion failure skips only
that series with a warning. If a converted BOLD NIfTI has a different volume
count from the source DICOM file count, the converter reports a
`DICOM2BIDS:BoldVolumeMismatch` warning and continues with the converted NIfTI.
If one
direction of a functional fieldmap pair fails, both directions of that pair are
omitted; conversion then stops if that removal leaves any retained BOLD without
exactly one fieldmap pair. SST event CSV headers are preserved, and the required `bad` column is
matched case-insensitively after removing surrounding whitespace and a possible
byte order mark. All required PsychoPy component fields are resolved from their
original dotted headers, with the underscore form accepted for older exports.
Before event calculation, the task-specific required columns are checked as one
schema. A failure in event-file selection, schema validation, conversion, or
writing skips only that task's events with a warning and does not fail the
participant's converted imaging data. Missing duration, response-time, and
accuracy values are written as the BIDS `n/a` marker; negative durations and
non-finite values other than missing data are rejected.

The batch entry point uses the project-specific paths and worker count written
at the top of the script. Run it from MATLAB without arguments:

```matlab
addpath('D:\projects\efny-pipeline\scripts\neuroimaging');
run_dicom2bids_checked
```

Subjects run in parallel with errors isolated per subject. A failed subject
emits a warning while the remaining subjects continue.

The complete imaging and PsychoPy event conversion requires only
`dicom2bids_checked.m` and `run_dicom2bids_checked.m`. The runner adds its own
directory to the MATLAB path, so these two files can be copied together to a
different conversion environment after updating the project-specific paths.

The conversion does not use the inventory CSV as input.

### Xiangya DICOM to BIDS

Prepare the repository environment with `uv sync --locked`. The XY entry
requires MATLAB with DICOM/NIfTI support, the repository Python environment
and dcm2niix. In MATLAB, from the repository root:

```matlab
addpath(fullfile(pwd, 'scripts', 'neuroimaging'));
dicom2bids_XY("XY_20250816_283_THY")
```

The default raw, private work and BIDS directories are sibling directories
named `raw`, `conversion_work` and `BIDS` under
`E:\brain-project\neuro-data\xiangya`. The example produces
`BIDS/sub-XY202508160283/`. Pass a string array of raw directory names or
`"all"` for a batch. `dicom2bids_XY("all")` converts up to four records
concurrently using MATLAB Parallel Computing Toolbox and a process pool.
A single record runs directly. The optional sixth argument sets the maximum
worker count: `dicom2bids_XY(records, rawFolder, workFolder, bidsFolder, dcm2niix, workerCount)`.
Use 1 for serial batch execution. An existing process pool with fewer workers
limits concurrency to its size.
For XY, a missing participant RT column produces `n/a` in `response_time`
for every retained trial. The private `events_sources.tsv` flags an absent
column. The scanner-trigger RT is still required to calculate event onsets.
Numeric MRI exports without an identifiable SOP Class UID are listed in
`unidentified_dicom.tsv` in the private subject provenance. The series table
records interior mosaic instance-number gaps. Gaps in retained BOLD and main DWI
series raise a warning.
Existing subject outputs are protected. See the
[XY selection rules and verification](docs/xy_dicom_conversion_audit.md).

To review an existing XY conversion, run the following from the repository
root with a new output filename. The command reads the BIDS images, provenance
tables and original DICOM headers. It produces one row per affected record,
with separate columns for each rest run, task and DWI.

```powershell
uv run --locked python scripts/neuroimaging/audit_xy_fieldmap_pairs.py E:\brain-project\neuro-data\xiangya E:\brain-project\neuro-data\xiangya\xy_fieldmap_review.tsv
```

The review compares signed phase-encoding directions in patient coordinates,
reports within-pair grid displacement above 0.1 mm for inspection, and
lists same-study alternatives for missing or non-opposing pairs. Candidate
substitutions require a decision about rescan selection or fieldmap timing.

## PsychoPy-only BIDS event replacement

`psychopy2bids_checked.m` builds a standalone BIDS events-only dataset for
replacing event files without retransferring imaging data. Call it with the raw
participant root, a dedicated output BIDS root, and the same source-folder list
used by the DICOM conversion:

```matlab
addpath('D:\projects\efny-pipeline\scripts\neuroimaging');
psychopy2bids_checked( ...
    'D:\Raw_trans', ...
    'D:\BIDS_transfer\BIDS_EVENTS', ...
    'D:\BIDS_transfer\raw\sublist.txt');
```

The output root contains the required `dataset_description.json`; each subject
directory contains only `func/*_events.tsv` and matching JSON sidecars. For each
SST, n-back, or switch task, multiple PsychoPy CSV files are resolved by keeping
the file with the most data rows and then the latest filename timestamp when
row counts tie. Existing output event files are overwritten, and the BIDS names
match the full converter so the generated subject directories can replace old
event files in the cluster dataset. When merging the replacement into the
cluster dataset, transfer the `sub-*` directories with overwrite enabled; do
not replace the cluster dataset's root `dataset_description.json` with the
minimal validation metadata from this replacement package.

## Extract selected original PsychoPy CSV files

`scripts/neuroimaging/run_extract_psychopy_csv.m` copies selected original CSV
files without converting events or imaging. Its source root follows
`run_dicom2bids_checked.m` (`D:\Raw_trans`) and its destination is
`Z:\xuhaoshu\PSYCH_tlr`. Edit those two paths for the current environment, then
run the script in MATLAB. It scans direct THU subject folders by default:

```matlab
addpath('D:\projects\efny-pipeline\scripts\neuroimaging');
extract_psychopy_csv('D:\Raw_trans', 'Z:\xuhaoshu\PSYCH_tlr');
```

To limit extraction to the same subject list as the DICOM conversion:

```matlab
extract_psychopy_csv('D:\Raw_trans', 'Z:\xuhaoshu\PSYCH_tlr', ...
    'D:\BIDS_transfer\raw\sublist.txt');
```

The output layout is `<destination>/sub-THU<YYYYMMDD><four-digit number>/PSYCH/
<original filename>.csv`, with at most one file each for SST, n-back, and switch.
For example, source folder `THU_20260728_1006_LWY` becomes `sub-THU202607281006`,
following the BIDS converters' subject naming and omitting name initials.
Original CSV filenames and contents are retained. Subjects with no selected CSV
files receive no output subject folder. Filename
recognition, raw `readtable` row-count priority, and timestamp tie-breaking match
the current BIDS converters. No rows are removed and filenames and CSV contents
are preserved. This extraction uses available behavioral tasks independently of
BOLD retention, as does the PsychoPy-only converter.
Timestamp comparison retains the current implementation's second-level
precision; filenames with milliseconds are accepted, but files differing only
in milliseconds remain tied.

All selections are resolved before copying. Ambiguous ties stop extraction.
Subjects without a PSYCH folder are skipped with a warning and log entries;
missing task CSVs also generate warnings and log entries. If no CSV is selected,
the selection log is still written and zero files are copied.
Existing selected filenames can be copied again, but unexpected CSV filenames in
a destination subject's PSYCH folder cause an error before copying; use a new
destination in that case. Other subjects and non-CSV files are untouched.
`selection_log.json` records source and output subject labels, candidate paths, row counts for multiple candidates,
selected destinations, missing tasks, and MATLAB version. See the
[Chinese extraction guide](docs/psychopy_csv_extraction.md) for boundaries and
validation instructions.

湘雅静息态使用 `recompute_motion_25_2_7.sh --array <staging> <XY/rest> <subjects>`
按冻结名单重算头动，使用 `refresh_thu_rest_confounds.sbatch --xy-rest --source <batch>/corrected --apply` 核验并发布，再提交静息态 XCP-D。批次清单、发布条件和命令见[执行记录](docs/sessions/2026-12-01_xy_rest_motion_xcpd.md)。
