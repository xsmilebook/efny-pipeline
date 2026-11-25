function dicom2bids_XY(records, rawFolder, workFolder, bidsFolder, dcm2niix, workerCount)
%DICOM2BIDS_XY Convert named Xiangya records, or "all", to dated BIDS subjects.
% Work products are private series/event provenance. Raw DICOMs are read only.
arguments
    records string
    rawFolder (1,1) string = "E:\brain-project\neuro-data\xiangya\raw"
    workFolder (1,1) string = "E:\brain-project\neuro-data\xiangya\conversion_work"
    bidsFolder (1,1) string = "E:\brain-project\neuro-data\xiangya\BIDS"
    dcm2niix (1,1) string = "D:\software\MRIcroGL_windows\MRIcroGL\Resources\dcm2niix.exe"
    workerCount (1,1) double {mustBeInteger, mustBePositive} = 4
end
roots = [rawFolder, workFolder, bidsFolder];
for index = 1:3
    roots(index) = string(java.io.File(char(roots(index))).getCanonicalPath());
end
if ispc
    roots = lower(roots);
end
for index = 1:3
    others = roots(setdiff(1:3, index));
    assert(~any(startsWith(others + filesep, roots(index) + filesep)), ...
        'Raw, work, and BIDS roots must be separate trees.');
end
entries = dir(fullfile(rawFolder, 'XY_*'));
names = string({entries([entries.isdir]).name});
pattern = '^XY_(\d{8})_(0?\d{3})_[^_]+$';
labels = strings(size(names));
for index = 1:numel(names)
    parts = regexp(names(index), pattern, 'tokens', 'once');
    assert(~isempty(parts), 'Unexpected XY source folder: %s', names(index));
    labels(index) = sprintf('sub-XY%s%04d', parts(1), str2double(parts(2)));
end
assert(numel(unique(labels)) == numel(labels), 'Multiple raw folders map to one BIDS label.');
if isequal(records, "all")
    records = names;
end
[known, positions] = ismember(records(:), names);
assert(~isempty(records) && all(known), 'Unknown or empty XY input list.');
assert(numel(unique(positions)) == numel(records), 'Duplicate XY record in the batch.');
subjects = labels(positions);
assert(isfile(dcm2niix), 'Missing dcm2niix: %s', dcm2niix);
if ~isfolder(workFolder), mkdir(workFolder); end
if ~isfolder(bidsFolder), mkdir(bidsFolder); end
toolDir = fileparts(mfilename('fullpath'));
repo = fileparts(fileparts(toolDir));
if ispc
    python = fullfile(repo, '.venv', 'Scripts', 'python.exe');
else
    python = fullfile(repo, '.venv', 'bin', 'python');
end
assert(isfile(python), 'Prepare the project environment with uv sync --locked.');
if isscalar(records)
    convertRecord(records, subjects, rawFolder, workFolder, bidsFolder, dcm2niix, python, toolDir);
    return;
end
workers = min(workerCount, numel(records));
if workers > 1
    pool = gcp('nocreate');
    if isempty(pool)
        pool = parpool('Processes', workers);
    end
    assert(isa(pool, 'parallel.ProcessPool'), 'Use a process pool for XY DICOM conversion.');
    workers = min(workers, pool.NumWorkers);
else
    workers = 0; % A zero parfor limit runs the batch on the MATLAB client.
end
fprintf('Converting %d XY records, up to %d at a time.\n', numel(records), max(1, workers));
failures = strings(numel(records), 1);
parfor (index = 1:numel(records), workers)
    record = records(index);
    try
        convertRecord(record, subjects(index), rawFolder, workFolder, bidsFolder, dcm2niix, python, toolDir);
    catch exception
        failures(index) = record + ": " + string(exception.message);
        warning('DICOM2BIDS:SubjectFailed', '%s failed: %s', record, exception.message);
    end
end
failures = failures(failures ~= "");
assert(isempty(failures), 'Failed XY records:\n%s', strjoin(failures, newline));
end


function convertRecord(record, subject, rawRoot, workRoot, bidsRoot, converter, python, toolDir)
%CONVERTRECORD Publish one complete subject and keep its private provenance.
audit = fullfile(workRoot, subject);
bids = fullfile(bidsRoot, subject);
lock = java.io.File(char(fullfile(workRoot, "." + subject + ".lock")));
assert(lock.mkdir(), 'XY conversion is already reserved for %s.', subject);
unlock = onCleanup(@() lock.delete()); %#ok<NASGU>
assert(~isfolder(audit) && ~isfolder(bids), 'Output already exists for %s.', subject);
work = tempname(char(workRoot));
staging = tempname(char(bidsRoot));
mkdir(work);
cleanWork = onCleanup(@() rmdir(work, 's')); %#ok<NASGU>
mkdir(staging);
cleanStaging = onCleanup(@() rmdir(staging, 's')); %#ok<NASGU>
indexPath = fullfile(work, 'inventory.json');
cmd = sprintf('"%s" "%s" "%s" "%s"', python, fullfile(toolDir, 'xy_dicom_inventory.py'), ...
    fullfile(rawRoot, record), indexPath);
[code, msg] = system(cmd);
assert(code == 0, 'DICOM inventory failed for %s: %s', subject, msg);
inventory = jsondecode(fileread(indexPath));
inventory.subjectPrefix = char(subject);
unidentified = string(inventory.unidentifiedFiles(:));
if ~isempty(unidentified)
    warning('DICOM2BIDS:UnidentifiedSource', ...
        '%s has %d candidate files without a readable SOP Class UID:\n%s', ...
        subject, numel(unidentified), strjoin(unidentified, newline));
end
dicom2bids_checked(record, char(converter), work, staging, char(rawRoot), inventory);

provenance = fullfile(work, 'audit');
mkdir(provenance);
copyfile(fullfile(work, subject, '*.tsv'), provenance);
if ~isempty(unidentified)
    writetable(table(unidentified, 'VariableNames', {'sourceRelativePath'}), ...
        fullfile(provenance, 'unidentified_dicom.tsv'), 'FileType', 'text', 'Delimiter', '\t');
end
description = fullfile(bidsRoot, 'dataset_description.json');
if ~isfile(description)
    draft = fullfile(staging, 'dataset_description.json');
    writelines('{"Name":"Xiangya MRI","BIDSVersion":"1.9.0","DatasetType":"raw"}', draft);
    % A simultaneous conversion can initialize the same dataset first.
    try
        publishNew(draft, description);
    catch exception
        if ~isfile(description)
            rethrow(exception);
        end
    end
end
publishNew(provenance, audit);
try
    publishNew(fullfile(staging, subject), bids);
catch exception
    publishNew(audit, provenance);
    rethrow(exception);
end
fprintf('Published %s\n', bids);
end


function publishNew(source, destination)
%PUBLISHNEW Rename within one filesystem without replacing another result.
java.nio.file.Files.move(java.io.File(char(source)).toPath(), ...
    java.io.File(char(destination)).toPath(), javaArray('java.nio.file.CopyOption', 0));
end
