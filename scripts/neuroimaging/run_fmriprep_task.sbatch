#!/usr/bin/env bash
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=6
#SBATCH -p q_fat_c
#SBATCH --qos=high_c

set -euo pipefail
cd "${SLURM_SUBMIT_DIR:-$(dirname "$(realpath "$0")")/../..}"
dataset="${1:?Dataset required}"
subject="${2:?Subject required}"
config="${3:-configs/neuroimaging_stc.json}"
project_root="${4:-$PWD}"

# Array indices refer to the frozen submission list, not a mutable prepare inventory.
if [[ "$subject" == --array ]]; then
    mapfile -t array_subjects < "${5:?Array subjects file required}"
    subject="${array_subjects[SLURM_ARRAY_TASK_ID]}"
fi

# Read shared paths and configured values; the scientific workflow is explicit below.
shell_values=$(uv run --offline --no-sync efny-imaging shell-config \
    --scope task --stage fmriprep --dataset "$dataset" --subject "$subject" \
    --config "$config" --project-root "$project_root")
eval "$shell_values"

# Task-fMRI primary analysis always retains slice-timing correction.
(( ${#FMRIPREP_IGNORE[@]} == 0 ))

command=(
    singularity run --cleanenv
    -B "${BIDS_DIR}:/BIDS:ro"
    -B "${OUTPUT_DIR}:/output:rw"
    -B "${BIDS_FILTER}:/bids_filter.json:ro"
    -B "${WORK_DIR}:/wd:rw"
    -B "${TEMP_DIR}:/tmp:rw"
    -B "${FS_LICENSE}:/fs_license/license.txt:ro"
    -B "${FREESURFER_DIR}:/freesurfer:rw"
    -B "${TEMPLATEFLOW}:/templateflow:ro"
    "$IMAGE"
    /BIDS /output participant
    --participant-label "${subject#sub-}"
    --bids-filter-file /bids_filter.json
    --fs-subjects-dir /freesurfer
    --fs-license-file /fs_license/license.txt
    --output-spaces "${FMRIPREP_OUTPUT_SPACES[@]}"
    --cifti-output 91k
    --nprocs 6
    --omp-nthreads 6
    --return-all-components
    --random-seed "$FMRIPREP_RANDOM_SEED"
    --output-layout bids
    --notrack
    --skip-bids-validation
    --stop-on-first-crash
    -w /wd
)

if [[ "${5:-}" == --dry-run ]]; then
    printf '%q ' "${command[@]}"
    printf '\n'
    exit 0
fi

# Keep subject-named processing logs for the existing completion checker.
if [[ "${2}" == --array ]]; then
    exec > "${LOG_DIR}/${subject}_${SLURM_JOB_ID}.out" 2> "${LOG_DIR}/${subject}_${SLURM_JOB_ID}.err"
fi

uv sync --check --offline --frozen --python 3.11 --python-platform x86_64-manylinux_2_17
module load "$SINGULARITY_MODULE"

mkdir -p "${LOG_DIR}/locks"
lock="${LOG_DIR}/locks/${subject}.lock"
mkdir "$lock"
trap 'rmdir "$lock"' EXIT
if [[ "$dataset" == XY ]]; then
    shared_dir="$(dirname "$LOG_DIR")/reconstruction_locks"
    mkdir -p "$shared_dir"
    shared_lock="$shared_dir/${subject}.lock"
    mkdir "$shared_lock"
    trap 'rmdir "$shared_lock" "$lock"' EXIT
fi
uv run --offline --no-sync efny-imaging start-container \
    --scope task --stage fmriprep --dataset "$dataset" --subject "$subject" \
    --config "$config" --project-root "$project_root"
mkdir -p "$OUTPUT_DIR" "$WORK_DIR" "$TEMP_DIR" "$FREESURFER_DIR"

# Preserve the reference compute-node proxy inside the clean container environment.
proxy_url="http://10.11.100.5:3128"
export http_proxy="$proxy_url" HTTP_PROXY="$proxy_url"
export https_proxy="$proxy_url" HTTPS_PROXY="$proxy_url"
export ftp_proxy="$proxy_url" FTP_PROXY="$proxy_url"
export all_proxy="$proxy_url" ALL_PROXY="$proxy_url"
export SINGULARITYENV_http_proxy="$proxy_url" SINGULARITYENV_HTTP_PROXY="$proxy_url"
export SINGULARITYENV_https_proxy="$proxy_url" SINGULARITYENV_HTTPS_PROXY="$proxy_url"
export SINGULARITYENV_ftp_proxy="$proxy_url" SINGULARITYENV_FTP_PROXY="$proxy_url"
export SINGULARITYENV_all_proxy="$proxy_url" SINGULARITYENV_ALL_PROXY="$proxy_url"
export SINGULARITYENV_TEMPLATEFLOW_HOME=/templateflow SINGULARITYENV_SUBJECTS_DIR=/freesurfer
export SINGULARITYENV_TMPDIR=/tmp
# Version startup imports TemplateFlow, so it needs the same mounts as processing.
tool_version=$("${command[@]}" --version)

printf '%q ' "${command[@]}"
printf '\n'
"${command[@]}"
uv run --offline --no-sync efny-imaging finish-container \
    --scope task --stage fmriprep --dataset "$dataset" --subject "$subject" \
    --config "$config" --project-root "$project_root" --tool-version "$tool_version" \
    --container-command "${command[@]}"
