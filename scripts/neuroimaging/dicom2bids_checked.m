function dicom2bids_checked(sourceFolderName, dcm2niix, ...
    niftiFolder, bidsFolder, rawFolder, xyInventory)
%DICOM2BIDS_CHECKED Convert imaging and task events for one participant.
%
% All source scan containers are merged into one BIDS session. Source scan
% identity is retained internally for rescan selection and fieldmap linkage.

sourceFolderName = char(string(sourceFolderName));
isXY = nargin == 6;
if isXY
    subjectPrefix = xyInventory.subjectPrefix;
    psychDir = xyInventory.psych;
    [series, scanGroups] = inspectXYSeries(xyInventory.series);
else
    subjectParts = regexpi(sourceFolderName, ...
        '^THU[_-](\d{8})[_-](\d{3,4})(?:[_-].*)?$', 'tokens', 'once');
    assert(~isempty(subjectParts), 'Unexpected subject folder name: %s', sourceFolderName);
    subjectPrefix = sprintf('sub-THU%s%04d', subjectParts{1}, str2double(subjectParts{2}));
    subjectRawDir = fullfile(rawFolder, sourceFolderName);
    dicomRoot = fullfile(subjectRawDir, 'MRIdata');
    psychDir = fullfile(subjectRawDir, 'PSYCH');
    assert(isfolder(dicomRoot), 'Missing MRIdata folder: %s', dicomRoot);
    scanGroups = discoverScanGroups(dicomRoot);
    assert(~isempty(scanGroups), ...
        'No scan container with recognized sequence folders under %s', dicomRoot);
    series = inspectSeries(scanGroups);
    [series, fmapPairs] = selectSeries(series, scanGroups, subjectPrefix);
    series = assignBidsDestinations(series, subjectPrefix);
    validateUniqueDestinations(series);
end
bidsSubjectDir = fullfile(bidsFolder, subjectPrefix);

niftiSubjectDir = fullfile(niftiFolder, subjectPrefix);
assert(~isfolder(niftiSubjectDir), ...
    'NIfTI subject output already exists: %s', niftiSubjectDir);
assert(~isfolder(bidsSubjectDir), ...
    'BIDS subject output already exists: %s', bidsSubjectDir);

mkdir(niftiSubjectDir);

if isXY
    % Rank BOLD rescans by actual volumes, including slice and multiframe exports.
    for index = reshape(find(strcmp({series.kind}, 'bold')), 1, [])
        try
            series(index) = convertXYSeries(series(index), dcm2niix, niftiSubjectDir);
            series(index).volumeCount = niftiVolumeCount(series(index).convertedImage);
        catch exception
            series(index).note = exception.message;
            warning('DICOM2BIDS:BoldConversionFailed', '%s %s: %s', ...
                subjectPrefix, series(index).uid, exception.message);
        end
    end
    [series, fmapPairs] = selectSeries(series, scanGroups, subjectPrefix);
    for index = reshape(find([series.selected]), 1, [])
        record = series(index);
        if ~isempty(record.instanceGaps) && ismember(record.kind, {'dwi_main','bold'})
            warning('DICOM2BIDS:MosaicInstanceGap', ...
                '%s selected %s (UID %s) missing interior InstanceNumber(s): %s', ...
                subjectPrefix, record.name, record.uid, record.instanceGaps);
        end
    end
    series = assignBidsDestinations(series, subjectPrefix);
    validateUniqueDestinations(series);
end
selectedIndices = find([series.selected]);
for index = reshape(selectedIndices, 1, [])
    if isXY
        if isempty(series(index).convertedImage)
            if strcmp(series(index).kind, 'fmap')
                try
                    series(index) = convertXYSeries(series(index), dcm2niix, niftiSubjectDir);
                catch exception
                    warning('DICOM2BIDS:FieldmapConversionFailed', '%s: %s', ...
                        series(index).uid, exception.message);
                    series(index).selected = false;
                    series(index).note = exception.message;
                end
            else
                series(index) = convertXYSeries(series(index), dcm2niix, niftiSubjectDir);
            end
        end
        continue;
    end
    conversionDir = fullfile(niftiSubjectDir, ...
        sprintf('scan_%03d', series(index).scanIndex), series(index).name);
    try
        [imagePath, jsonPath, bvecPath, bvalPath] = convertOneSeries( ...
            dcm2niix, series(index).path, conversionDir);
    catch exception
        warning('DICOM2BIDS:SeriesConversionFailed', ...
            '%s skipped series %s after conversion failure: %s', ...
            subjectPrefix, series(index).path, exception.message);
        series(index).selected = false;
        continue;
    end
    series(index).convertedImage = imagePath;
    series(index).convertedJson = jsonPath;
    series(index).convertedBvec = bvecPath;
    series(index).convertedBval = bvalPath;

    if strcmp(series(index).kind, 'bold')
        convertedVolumes = niftiVolumeCount(imagePath);
        if convertedVolumes ~= series(index).fileCount
            warning('DICOM2BIDS:BoldVolumeMismatch', ...
                ['BOLD volume mismatch for %s: %d DICOM files but %d NIfTI ', ...
                 'volumes; continuing with the converted NIfTI.'], ...
                series(index).path, series(index).fileCount, convertedVolumes);
        end
    end
end

[series, fmapPairs] = dropFailedFieldmapPairs(series, fmapPairs, subjectPrefix);
if isXY
    for pair = reshape(fmapPairs, 1, [])
        try
            validateConvertedFieldmapPairs(series, pair);
        catch exception
            warning('DICOM2BIDS:InvalidFieldmap', '%s run %d: %s', ...
                subjectPrefix, pair.run, exception.message);
            [series([pair.apSeriesIndex, pair.paSeriesIndex]).selected] = deal(false);
            [series([pair.apSeriesIndex, pair.paSeriesIndex]).note] = deal(exception.message);
        end
    end
    [series, fmapPairs] = dropFailedFieldmapPairs(series, fmapPairs, subjectPrefix);
else
    validateBoldFieldmapAssignments(series, fmapPairs, subjectPrefix);
    validateConvertedFieldmapPairs(series, fmapPairs);
end

selectedIndices = find([series.selected]);
for index = reshape(selectedIndices, 1, [])
    metadata = jsondecode(fileread(series(index).convertedJson));

    switch series(index).kind
        case 'bold'
            metadata.TaskName = series(index).taskName;
            identifiers = fmapIdentifiersForBold(fmapPairs, index);
            metadata = setOrRemoveField(metadata, 'B0FieldSource', identifiers);

        case 'fmap'
            pairIndex = find([fmapPairs.run] == series(index).fmapRun, 1);
            metadata.B0FieldIdentifier = fmapPairs(pairIndex).identifier;
            intendedFor = boldTargetsForPair( ...
                series, fmapPairs(pairIndex), subjectPrefix);
            metadata = setOrRemoveField(metadata, 'IntendedFor', intendedFor);

        case 'dwi_b0'
            dwiIndex = find(strcmp({series.kind}, 'dwi_main') & ...
                [series.selected], 1);
            metadata.B0FieldIdentifier = 'dwi_fmap';
            intendedFor = {};
            if ~isempty(dwiIndex)
                intendedFor = {bidsUri(subjectPrefix, ...
                    series(dwiIndex).bidsImageRelative)};
            end
            metadata = setOrRemoveField(metadata, 'IntendedFor', intendedFor);

        case 'dwi_main'
            b0Exists = any(strcmp({series.kind}, 'dwi_b0') & [series.selected]);
            if b0Exists
                metadata.B0FieldSource = 'dwi_fmap';
            else
                metadata = setOrRemoveField(metadata, 'B0FieldSource', {});
            end
    end

    destinationImage = fullfile(bidsSubjectDir, ...
        series(index).bidsImageRelative);
    destinationJson = replaceNiftiExtension(destinationImage, '.json');
    copyNoOverwrite(series(index).convertedImage, destinationImage);
    writeJson(metadata, destinationJson);

    if strcmp(series(index).kind, 'dwi_main')
        assert(isfile(series(index).convertedBvec) && ...
            isfile(series(index).convertedBval), ...
            'Missing bvec/bval for main DWI series: %s', series(index).path);
        copyNoOverwrite(series(index).convertedBvec, ...
            replaceNiftiExtension(destinationImage, '.bvec'));
        copyNoOverwrite(series(index).convertedBval, ...
            replaceNiftiExtension(destinationImage, '.bval'));
    end
end

keptTasks = unique(string({series(strcmp({series.kind}, 'bold') & ...
    [series.selected]).taskName}));
keptTasks(keptTasks == "rest") = [];
eventSources = writeEvents(psychDir, bidsSubjectDir, subjectPrefix, keptTasks, isXY);
if isXY
    assert(any([series.selected]), 'No supported image retained for %s.', subjectPrefix);
    for index = reshape(find(strcmp({series.kind}, 'bold') & [series.selected]), 1, [])
        if isempty(fmapIdentifiersForBold(fmapPairs, index))
            series(index).note = 'No eligible fieldmap';
            warning('DICOM2BIDS:MissingFieldmap', '%s %s (%s) has no eligible fieldmap.', ...
                subjectPrefix, series(index).logicalKey, series(index).uid);
        end
    end
    report = struct2table(rmfield(series, {'files','convertedImage','convertedJson', ...
        'convertedBvec','convertedBval'}), 'AsArray', true);
    report.over180 = strcmp(report.taskName, 'rest') & report.volumeCount > 180;
    writetable(report, fullfile(niftiSubjectDir, 'series.tsv'), ...
        'FileType', 'text', 'Delimiter', '\t');
    writetable(eventSources, fullfile(niftiSubjectDir, 'events_sources.tsv'), ...
        'FileType', 'text', 'Delimiter', '\t');
end
end


function scanGroups = discoverScanGroups(dicomRoot)
%DISCOVERSCANGROUPS Find folders that directly contain recognized series.

template = struct('path', '', 'relativePath', '', 'sequenceDirs', []);
scanGroups = repmat(template, 0, 1);
scanGroups = walkForScanGroups(dicomRoot, dicomRoot, scanGroups);

[~, order] = sort(lower(string({scanGroups.relativePath})));
scanGroups = scanGroups(order);
end


function scanGroups = walkForScanGroups(currentPath, dicomRoot, scanGroups)
entries = dir(currentPath);
entries = entries([entries.isdir]);
entries(ismember({entries.name}, {'.', '..'})) = [];

[~, order] = sort(lower(string({entries.name})));
entries = entries(order);
isSequence = arrayfun(@(entry) isSequenceFolderName(entry.name), entries);

if any(isSequence)
    relativePath = erase(currentPath, [dicomRoot, filesep]);
    if isempty(relativePath)
        relativePath = '.';
    end
    record.path = currentPath;
    record.relativePath = relativePath;
    record.sequenceDirs = entries(isSequence);
    scanGroups(end + 1, 1) = record;
end

for index = reshape(find(~isSequence), 1, [])
    childPath = fullfile(entries(index).folder, entries(index).name);
    scanGroups = walkForScanGroups(childPath, dicomRoot, scanGroups);
end
end


function tf = isSequenceFolderName(name)
tf = ~isempty(regexpi(name, ...
    '^(EP2D_|LOCALIZER|PHOENIXZIPREPORT|SMS.*_(BOLD|DIFF)_|T1_|T2_)', ...
    'once'));
end


function series = inspectSeries(scanGroups)
%INSPECTSERIES Read one DICOM header and count files for every source series.

series = repmat(seriesTemplate(), 0, 1);

for scanIndex = 1:numel(scanGroups)
    sequenceDirs = scanGroups(scanIndex).sequenceDirs;
    for sequenceIndex = 1:numel(sequenceDirs)
        sequencePath = fullfile(sequenceDirs(sequenceIndex).folder, ...
            sequenceDirs(sequenceIndex).name);

        record = seriesTemplate();
        record.scanIndex = scanIndex;
        record.name = sequenceDirs(sequenceIndex).name;
        record.path = sequencePath;
        record = classifySeries(record);
        if strcmp(record.kind, 'ignore') || ...
                strcmp(record.kind, 'dwi_derived')
            continue;
        end

        dicomFiles = listDicomFiles(sequencePath);
        assert(~isempty(dicomFiles), ...
            'Recognized series folder has no DICOM files: %s', sequencePath);
        header = dicominfo(dicomFiles{1});

        record.fileCount = numel(dicomFiles);
        record.seriesNumber = getSeriesNumber(header, record.name);
        record.acquisitionKey = getAcquisitionKey(header, record.seriesNumber);
        if strcmp(record.kind, 't1')
            record.prescanNormalized = hasPrescanNormalize(header);
        end
        series(end + 1, 1) = record; %#ok<AGROW>
    end
end
end


function record = seriesTemplate()
record = struct( ...
    'scanIndex', 0, ...
    'name', '', ...
    'path', '', ...
    'fileCount', 0, ...
    'seriesNumber', NaN, ...
    'acquisitionKey', NaN, ...
    'kind', 'ignore', ...
    'logicalKey', '', ...
    'taskName', '', ...
    'restRun', NaN, ...
    'direction', '', ...
    'taskMarkedFmap', false, ...
    'prescanNormalized', false, ...
    'selected', false, ...
    'fmapRun', NaN, ...
    'bidsImageRelative', '', ...
    'convertedImage', '', ...
    'convertedJson', '', ...
    'convertedBvec', '', ...
    'convertedBval', '');
end


function [series, scans] = inspectXYSeries(rows)
%INSPECTXYSERIES Map UID-grouped DICOM headers onto the shared THU protocols.
assert(~isempty(rows), 'No MR DICOM series found in the XY source record.');
[studies, ~, studyIndex] = unique(string({rows.study}), 'sorted');
scans = struct('relativePath', cellstr(studies));
template = seriesTemplate();
template.uid = '';
template.study = '';
template.studyTime = NaN;
template.encoding = '';
template.protocolField = '';
template.files = {};
template.volumeCount = NaN;
template.note = '';
template.unevenSlices = false;
template.instanceGaps = '';
series = repmat(template, 0, 1);
for index = 1:numel(rows)
    row = rows(index);
    record = template;
    record.uid = row.uid;
    record.study = row.study;
    record.scanIndex = studyIndex(index);
    record.seriesNumber = row.number;
    record.name = sprintf('%s_%d', row.protocol, row.number);
    record.protocolField = row.protocolField;
    record.files = cellstr(string(row.files));
    record.path = record.files{1};
    record = classifySeries(record);
    if ismember(record.kind, {'ignore','dwi_derived'})
        continue;
    end
    record.fileCount = numel(record.files);
    record.encoding = row.encoding;
    record.instanceGaps = row.instanceGaps;
    record.unevenSlices = row.unevenSlices;
    if row.unevenSlices
        record.note = 'Unequal repetitions across fieldmap slice positions';
    end
    if ~isempty(row.acquisition)
        record.acquisitionKey = row.acquisition;
    end
    if ~isempty(row.studyTime)
        record.studyTime = row.studyTime;
    end
    if strcmp(record.kind, 't1')
        record.prescanNormalized = hasPrescanNormalize(dicominfo(record.path), true);
        if ~record.prescanNormalized && ~row.original
            continue;
        end
    end
    series(end + 1, 1) = record; %#ok<AGROW>
end
assert(~isempty(series), 'No recognized XY imaging protocols.');
end


function record = convertXYSeries(record, dcm2niix, workDir)
%CONVERTXYSERIES Isolate unique SOPs even when source folders mix series.
source = tempname;
mkdir(source);
cleanup = onCleanup(@() removeTemporaryDcmSource(source, false)); %#ok<NASGU>
for index = 1:numel(record.files)
    [ok, msg] = copyfile(record.files{index}, fullfile(source, sprintf('%06d.dcm', index)));
    assert(ok, 'Cannot stage %s: %s', record.files{index}, msg);
end
destination = fullfile(workDir, record.uid);
[record.convertedImage, record.convertedJson, record.convertedBvec, record.convertedBval] = ...
    convertOneSeries(dcm2niix, source, destination);
end


function record = classifySeries(record)
name = upper(record.name);

restToken = regexp(name, ...
    '^SMS.*_BOLD_REST([0-9]{1,2})_[0-9]+$', 'tokens', 'once');
taskToken = regexp(name, ...
    '^SMS.*_BOLD_(SST|NBACK|SWITCH)_[0-9]+$', 'tokens', 'once');

if ~isempty(restToken)
    record.kind = 'bold';
    record.restRun = str2double(restToken{1});
    record.logicalKey = sprintf('rest_%d', record.restRun);
    record.taskName = 'rest';
elseif ~isempty(taskToken)
    record.kind = 'bold';
    record.taskName = lower(taskToken{1});
    record.logicalKey = record.taskName;
elseif ~isempty(regexp(name, '^EP2D_.*SE_2MM.*_[0-9]+$', 'once'))
    record.kind = 'fmap';
    record.taskMarkedFmap = contains(name, '_TASK');
    if contains(name, '_AP')
        record.direction = 'AP';
    elseif contains(name, '_PA')
        record.direction = 'PA';
    else
        error('Cannot determine fieldmap direction: %s', record.path);
    end
elseif ~isempty(regexp(name, ...
        '^SMS.*_DIFF_CMR130_B0_AP_[0-9]+$', 'once'))
    record.kind = 'dwi_b0';
elseif ~isempty(regexp(name, ...
        '^SMS.*_DIFF_CMR130_PA_[0-9]+$', 'once'))
    record.kind = 'dwi_main';
elseif contains(name, '_DIFF_') && any(contains(name, ...
        {'_ADC_', '_FA_', '_COLFA_', '_TENSOR_', '_TRACEW_'}))
    record.kind = 'dwi_derived';
elseif ~isempty(regexp(name, '^T1_MPRAGE.*_[0-9]+$', 'once'))
    record.kind = 't1';
elseif ~isempty(regexp(name, '^T2_SPC.*_[0-9]+$', 'once'))
    record.kind = 't2';
end
end


function [series, fmapPairs] = selectSeries(series, scanGroups, subjectPrefix)
%SELECTSERIES Resolve BOLD/T1 duplicates and complete fieldmap pairs.

series = selectBoldSeries(series, subjectPrefix);
series = selectT1Series(series, subjectPrefix);
series = selectLongestLatestSeries(series, 't2', subjectPrefix);
series = selectDwiSeries(series, subjectPrefix);
[series, fmapPairs] = selectFieldmapPairs(series, scanGroups, subjectPrefix);
end


function series = selectBoldSeries(series, subjectPrefix)
boldIndices = find(strcmp({series.kind}, 'bold'));
logicalKeys = unique(string({series(boldIndices).logicalKey}), 'stable');

for key = reshape(logicalKeys, 1, [])
    indices = boldIndices(strcmp({series(boldIndices).logicalKey}, key));
    isRest = startsWith(key, 'rest_');

    if isfield(series, 'volumeCount')
        indices = indices(isfinite([series(indices).volumeCount]));
        if isempty(indices)
            continue;
        end
        counts = [series(indices).volumeCount];
        if isRest && any(counts == 180)
            candidateIndices = indices(counts == 180);
        else
            candidateIndices = indices(counts == max(counts));
        end
    elseif isRest
        complete = [series(indices).fileCount] == 180;
        if any(complete)
            candidateIndices = indices(complete);
        else
            warning('DICOM2BIDS:IncompleteRest', ...
                ['%s has no 180-volume candidate for %s; retaining the ', ...
                 'latest available run.'], subjectPrefix, key);
            candidateIndices = indices;
        end
    else
        maximumFrames = max([series(indices).fileCount]);
        complete = [series(indices).fileCount] == maximumFrames;
        candidateIndices = indices(complete);
    end

    chosen = chooseLatestSeries(series, candidateIndices, ...
        sprintf('%s %s', subjectPrefix, key));
    series(chosen).selected = true;
    if isRest && isfield(series, 'volumeCount')
        for longIndex = reshape(indices(counts > 180), 1, [])
            warning('DICOM2BIDS:LongRest', '%s %s UID %s: %d volumes, selected=%d.', ...
                subjectPrefix, key, series(longIndex).uid, series(longIndex).volumeCount, ...
                longIndex == chosen);
        end
    end
end
end


function series = selectT1Series(series, subjectPrefix)
t1Indices = find(strcmp({series.kind}, 't1'));
if isempty(t1Indices)
    return;
end

normalized = t1Indices([series(t1Indices).prescanNormalized]);
if isempty(normalized) && isfield(series, 'uid')
    normalized = t1Indices;
    warning('DICOM2BIDS:OriginalMPRAGE', '%s uses original MPRAGE (no NORM).', subjectPrefix);
end
assert(~isempty(normalized), ...
    '%s has T1 MPRAGE data but no Prescan Normalize reconstruction.', ...
    subjectPrefix);
series = selectLongestLatestSeries( ...
    series, 't1', subjectPrefix, normalized);
end


function series = selectLongestLatestSeries(series, kind, subjectPrefix, indices)
%SELECTLONGESTLATESTSERIES Prefer file count, then acquisition time.

if nargin < 4
    indices = find(strcmp({series.kind}, kind));
end
if isempty(indices)
    return;
end

if isfield(series, 'encoding')
    assert(isscalar(unique(string({series(indices).encoding}))), ...
        'Incomparable DICOM encodings for %s %s.', subjectPrefix, kind);
end
maximumFiles = max([series(indices).fileCount]);
longest = indices([series(indices).fileCount] == maximumFiles);
chosen = chooseLatestSeries(series, longest, ...
    sprintf('%s %s', subjectPrefix, kind));
series(chosen).selected = true;
end


function series = selectDwiSeries(series, subjectPrefix)
mainMask = strcmp({series.kind}, 'dwi_main');
b0Mask = strcmp({series.kind}, 'dwi_b0');

if ~any(mainMask)
    assert(~any(b0Mask), ...
        '%s has a DWI B0 AP series but no main DWI.', subjectPrefix);
    return;
end

series = selectLongestLatestSeries(series, 'dwi_main', subjectPrefix);
mainIndex = find(mainMask & [series.selected], 1);

sameScanMask = b0Mask & ...
    [series.scanIndex] == series(mainIndex).scanIndex;
assert(any(sameScanMask), ...
    '%s selected main DWI has no DWI B0 AP series in the same scan: %s', ...
    subjectPrefix, series(mainIndex).path);
series = selectLongestLatestSeries( ...
    series, 'dwi_b0', subjectPrefix, find(sameScanMask));
end


function [series, pairs] = selectFieldmapPairs(series, scanGroups, subjectPrefix)
pairTemplate = struct('scanIndex', 0, 'apSeriesIndex', 0, ...
    'paSeriesIndex', 0, 'acquisitionKey', NaN, 'run', 0, ...
    'identifier', '', 'boldSeriesIndices', []);
pairs = repmat(pairTemplate, 0, 1);

for scanIndex = 1:numel(scanGroups)
    indices = find(strcmp({series.kind}, 'fmap') & ...
        [series.scanIndex] == scanIndex);
    if isempty(indices)
        continue;
    end

    taskMarked = [series(indices).taskMarkedFmap];
    if isfield(series, 'encoding') && ~isscalar(unique(string({series(indices).encoding})))
        warning('DICOM2BIDS:FieldmapEncoding', '%s omitted incomparable fieldmaps in study %s.', ...
            subjectPrefix, scanGroups(scanIndex).relativePath);
        continue;
    end
    maximumFiles = max([series(indices).fileCount]);
    [regularPairs, regularComplete] = completeFieldmapPairs( ...
        series, indices(~taskMarked), scanIndex, maximumFiles, pairTemplate);
    [taskPairs, taskComplete] = completeFieldmapPairs( ...
        series, indices(taskMarked), scanIndex, maximumFiles, pairTemplate);

    if regularComplete && taskComplete
        scanPairs = [regularPairs; taskPairs];
    elseif regularComplete
        scanPairs = regularPairs;
        if any(taskMarked)
            warning('DICOM2BIDS:IncompleteTaskFieldmap', ...
                ['%s ignored incomplete _TASK fieldmaps and retained the ', ...
                 'regular fieldmap for sequence-based BOLD assignment: %s'], ...
                subjectPrefix, scanGroups(scanIndex).relativePath);
        end
    elseif taskComplete
        scanPairs = taskPairs;
        if any(~taskMarked)
            warning('DICOM2BIDS:IncompleteRegularFieldmap', ...
                ['%s ignored incomplete regular fieldmaps and retained the ', ...
                 '_TASK fieldmap for sequence-based BOLD assignment: %s'], ...
                subjectPrefix, scanGroups(scanIndex).relativePath);
        end
    else
        warning('DICOM2BIDS:NoCompleteFieldmap', ...
            ['%s has no balanced complete AP/PA fieldmap pair; fieldmaps ', ...
             'will be omitted: %s'], ...
            subjectPrefix, scanGroups(scanIndex).relativePath);
        continue;
    end
    pairs = [pairs; scanPairs]; %#ok<AGROW>
end

if ~isempty(pairs)
    sortMatrix = [[pairs.acquisitionKey]', ...
        [series([pairs.apSeriesIndex]).seriesNumber]'];
    [~, order] = sortrows(sortMatrix, [1, 2]);
    pairs = pairs(order);
end

for run = 1:numel(pairs)
    pairs(run).run = run;
    pairs(run).identifier = sprintf('func_fmap_run_%d', run);
    selected = [pairs(run).apSeriesIndex, pairs(run).paSeriesIndex];
    for index = selected
        series(index).selected = true;
        series(index).fmapRun = run;
    end
end
pairs = assignBoldToFieldmapPairs(series, pairs, subjectPrefix);
end


function [pairs, isComplete] = completeFieldmapPairs( ...
    series, indices, scanIndex, requiredFileCount, pairTemplate)
%COMPLETEFIELDMAPPAIRS Retain balanced AP/PA pairs at the largest file count.

pairs = repmat(pairTemplate, 0, 1);
isComplete = false;
if isempty(indices)
    return;
end

completeIndices = indices([series(indices).fileCount] == requiredFileCount);
if isfield(series, 'unevenSlices')
    completeIndices = completeIndices(~[series(completeIndices).unevenSlices]);
end
apIndices = completeIndices(strcmp({series(completeIndices).direction}, 'AP'));
paIndices = completeIndices(strcmp({series(completeIndices).direction}, 'PA'));
if isempty(apIndices) || numel(apIndices) ~= numel(paIndices)
    return;
end
if isfield(series, 'uid') && (numel(unique([series(apIndices).seriesNumber])) < numel(apIndices) || ...
        numel(unique([series(paIndices).seriesNumber])) < numel(paIndices))
    return;
end

[~, apOrder] = sort([series(apIndices).seriesNumber]);
[~, paOrder] = sort([series(paIndices).seriesNumber]);
apIndices = apIndices(apOrder);
paIndices = paIndices(paOrder);
for pairIndex = 1:numel(apIndices)
    pair = pairTemplate;
    pair.scanIndex = scanIndex;
    pair.apSeriesIndex = apIndices(pairIndex);
    pair.paSeriesIndex = paIndices(pairIndex);
    pair.acquisitionKey = min( ...
        series(pair.apSeriesIndex).acquisitionKey, ...
        series(pair.paSeriesIndex).acquisitionKey);
    pairs(end + 1, 1) = pair; %#ok<AGROW>
end
isComplete = true;
end


function chosen = chooseLatestSeries(series, indices, description)
if isscalar(indices)
    chosen = indices;
    return;
end

if isfield(series, 'studyTime')
    % Use scan time before study time; series numbers only order one study.
    times = [series(indices).acquisitionKey];
    if all(isfinite(times))
        indices = indices(times == max(times));
    end
    if numel(unique([series(indices).scanIndex])) > 1
        times = [series(indices).studyTime];
        assert(all(isfinite(times)), 'Missing study time for %s.', description);
        indices = indices(times == max(times));
        assert(isscalar(unique([series(indices).scanIndex])), ...
            'Cannot order different studies for %s.', description);
    end
    times = [series(indices).acquisitionKey];
    if all(isfinite(times))
        indices = indices(times == max(times));
    end
    numbers = [series(indices).seriesNumber];
    chosen = indices(numbers == max(numbers));
    assert(isscalar(chosen), 'Cannot determine the latest series for %s.', description);
    return;
end
sortMatrix = [[series(indices).acquisitionKey]', ...
    [series(indices).seriesNumber]'];
[sortedValues, order] = sortrows(sortMatrix, [1, 2]);
if isequal(sortedValues(end, :), sortedValues(end - 1, :))
    error('Cannot determine the latest series for %s.', description);
end
chosen = indices(order(end));
end


function series = assignBidsDestinations(series, subjectPrefix)
for index = reshape(find([series.selected]), 1, [])
    switch series(index).kind
        case 'bold'
            if strcmp(series(index).taskName, 'rest')
                stem = sprintf('%s_task-rest_run-%d_bold', ...
                    subjectPrefix, series(index).restRun);
            else
                stem = sprintf('%s_task-%s_bold', ...
                    subjectPrefix, series(index).taskName);
            end
            series(index).bidsImageRelative = fullfile('func', [stem, '.nii.gz']);

        case 'fmap'
            stem = sprintf('%s_dir-%s_run-%d_epi', subjectPrefix, ...
                series(index).direction, series(index).fmapRun);
            series(index).bidsImageRelative = fullfile('fmap', [stem, '.nii.gz']);

        case 'dwi_main'
            series(index).bidsImageRelative = fullfile('dwi', ...
                [subjectPrefix, '_dir-PA_dwi.nii.gz']);

        case 'dwi_b0'
            series(index).bidsImageRelative = fullfile('fmap', ...
                [subjectPrefix, '_acq-dwi_dir-AP_epi.nii.gz']);

        case 't1'
            series(index).bidsImageRelative = fullfile('anat', ...
                [subjectPrefix, '_T1w.nii.gz']);

        case 't2'
            series(index).bidsImageRelative = fullfile('anat', ...
                [subjectPrefix, '_T2w.nii.gz']);
    end
end

end


function validateUniqueDestinations(series)
selected = series([series.selected]);
destinations = lower(string({selected.bidsImageRelative}));
assert(numel(destinations) == numel(unique(destinations)), ...
    'Multiple selected source series map to the same BIDS destination.');
end


function pairs = assignBoldToFieldmapPairs(series, pairs, subjectPrefix)
%ASSIGNBOLDTOFIELDMAPPAIRS Use the nearest preceding pair in each scan.

boldIndices = find(strcmp({series.kind}, 'bold') & [series.selected]);
for boldIndex = reshape(boldIndices, 1, [])
    sameScan = find([pairs.scanIndex] == series(boldIndex).scanIndex);
    pairSeriesNumbers = arrayfun(@(pairIndex) max([ ...
        series(pairs(pairIndex).apSeriesIndex).seriesNumber, ...
        series(pairs(pairIndex).paSeriesIndex).seriesNumber]), sameScan);
    preceding = sameScan(pairSeriesNumbers < series(boldIndex).seriesNumber);
    precedingNumbers = pairSeriesNumbers( ...
        pairSeriesNumbers < series(boldIndex).seriesNumber);

    if isfield(series, 'uid') && (isempty(preceding) || ...
            nnz(precedingNumbers == max(precedingNumbers)) ~= 1)
        continue;
    end
    assert(~isempty(preceding), ...
        ['%s BOLD series %s (SeriesNumber %g) has no preceding complete ', ...
         'AP/PA fieldmap pair in the same scan.'], ...
        subjectPrefix, series(boldIndex).path, series(boldIndex).seriesNumber);
    nearestNumber = max(precedingNumbers);
    nearest = preceding(precedingNumbers == nearestNumber);
    assert(isscalar(nearest), ...
        ['%s BOLD series %s (SeriesNumber %g) has multiple preceding ', ...
         'fieldmap pairs ending at SeriesNumber %g.'], ...
        subjectPrefix, series(boldIndex).path, series(boldIndex).seriesNumber, ...
        nearestNumber);
    pairs(nearest).boldSeriesIndices(end + 1) = boldIndex;
end
end


function identifiers = fmapIdentifiersForBold(fmapPairs, boldSeriesIndex)
matchesBold = arrayfun(@(pair) ...
    any(pair.boldSeriesIndices == boldSeriesIndex), fmapPairs);
identifiers = {fmapPairs(matchesBold).identifier};
end


function targets = boldTargetsForPair(series, pair, subjectPrefix)
indices = pair.boldSeriesIndices;
indices = indices([series(indices).selected]);
targets = cell(1, numel(indices));
for item = 1:numel(indices)
    targets{item} = bidsUri(subjectPrefix, ...
        series(indices(item)).bidsImageRelative);
end
end


function [series, pairs] = dropFailedFieldmapPairs(series, pairs, subjectPrefix)
%DROPFAILEDFIELDMAPPAIRS Omit both directions when either conversion failed.

keep = true(size(pairs));
for pairIndex = 1:numel(pairs)
    pairSeries = [pairs(pairIndex).apSeriesIndex, ...
        pairs(pairIndex).paSeriesIndex];
    if ~all([series(pairSeries).selected])
        warning('DICOM2BIDS:IncompleteConvertedFieldmapPair', ...
            '%s omitted fieldmap pair %d because one direction failed.', ...
            subjectPrefix, pairIndex);
        [series(pairSeries).selected] = deal(false);
        keep(pairIndex) = false;
    end
end
pairs = pairs(keep);
end


function validateBoldFieldmapAssignments(series, pairs, subjectPrefix)
%VALIDATEBOLDFIELDMAPASSIGNMENTS Require exactly one retained pair per BOLD.

boldIndices = find(strcmp({series.kind}, 'bold') & [series.selected]);
for boldIndex = reshape(boldIndices, 1, [])
    matches = arrayfun(@(pair) ...
        any(pair.boldSeriesIndices == boldIndex), pairs);
    assert(nnz(matches) == 1, ...
        ['%s BOLD series %s (SeriesNumber %g) is indexed by %d retained ', ...
         'fieldmap pairs; expected exactly one.'], ...
        subjectPrefix, series(boldIndex).path, series(boldIndex).seriesNumber, ...
        nnz(matches));
end
end


function uri = bidsUri(subjectPrefix, relativePath)
relativePath = strrep(relativePath, '\', '/');
uri = ['bids::', subjectPrefix, '/', relativePath];
end


function files = listDicomFiles(folder)
entries = dir(folder);
entries = entries(~[entries.isdir]);
keep = false(size(entries));
for index = 1:numel(entries)
    [~, ~, extension] = fileparts(entries(index).name);
    keep(index) = isempty(extension) || ...
        any(strcmpi(extension, {'.dcm', '.ima'}));
end
entries = entries(keep);
[~, order] = sort(lower(string({entries.name})));
entries = entries(order);
files = fullfile({entries.folder}, {entries.name});
end


function number = getSeriesNumber(header, folderName)
if isfield(header, 'SeriesNumber')
    number = double(header.SeriesNumber);
    return;
end
token = regexp(folderName, '_(\d+)$', 'tokens', 'once');
assert(~isempty(token), 'Cannot determine SeriesNumber for %s', folderName);
number = str2double(token{1});
end


function key = getAcquisitionKey(header, seriesNumber)
dateText = firstMetadataText(header, ...
    {'AcquisitionDate', 'SeriesDate', 'StudyDate'});
timeText = firstMetadataText(header, ...
    {'AcquisitionTime', 'SeriesTime', 'StudyTime'});

dateDigits = regexprep(dateText, '[^0-9]', '');
if numel(dateDigits) >= 8
    dateNumber = str2double(dateDigits(1:8));
else
    dateNumber = 0;
end
timeNumber = str2double(timeText);
if isnan(timeNumber)
    timeNumber = 0;
end
key = dateNumber * 1e6 + timeNumber + seriesNumber * 1e-6;
end


function text = firstMetadataText(header, fieldNames)
text = '';
for index = 1:numel(fieldNames)
    fieldName = fieldNames{index};
    if isfield(header, fieldName)
        text = char(string(header.(fieldName)));
        if ~isempty(text)
            return;
        end
    end
end
end


function tf = hasPrescanNormalize(header, requireExplicitAlgorithm)
imageTypeText = '';
if isfield(header, 'ImageType')
    imageTypeText = upper(valueToText(header.ImageType));
end
imageTypeTokens = regexp(imageTypeText, '[\\,; ]+', 'split');
tf = any(strcmp(imageTypeTokens, 'NORM'));
if tf
    return;
end

privateText = '';
fieldNames = fieldnames(header);
for index = 1:numel(fieldNames)
    fieldName = fieldNames{index};
    if startsWith(fieldName, 'Private_0029') || ...
            contains(upper(fieldName), 'CSA')
        privateText = [privateText, ' ', ...
            valueToText(header.(fieldName))]; %#ok<AGROW>
    end
end
privateText = upper(privateText);
if nargin == 2 && requireExplicitAlgorithm
    tf = ~isempty(regexp(privateText, 'NORMALIZEALGO\s*[:=]\s*PRESCAN(?![A-Z0-9])', 'once'));
    return;
end
tf = contains(privateText, 'NORMALIZEALGO') && ...
    contains(privateText, 'PRESCAN');
end


function text = valueToText(value)
if ischar(value)
    text = value;
elseif isstring(value)
    text = strjoin(cellstr(value(:)), ' ');
elseif iscell(value)
    parts = cellfun(@valueToText, value, 'UniformOutput', false);
    text = strjoin(parts, ' ');
elseif isa(value, 'uint8')
    text = char(value(:)');
else
    text = '';
end
end


function [imagePath, jsonPath, bvecPath, bvalPath] = convertOneSeries( ...
    dcm2niix, sourcePath, conversionDir)
mkdir(conversionDir);

[conversionSource, sourceCleanup] = shortDcm2niixSource(sourcePath); %#ok<ASGLU>
command = sprintf('"%s" -f converted -i y -z y -w 2 -o "%s" "%s"', ...
    dcm2niix, conversionDir, conversionSource);
[status, output] = system(command);
assert(status == 0, 'dcm2niix exit %d for %s:\n%s', ...
    status, sourcePath, output);

jsonFiles = dir(fullfile(conversionDir, '*.json'));
assert(isscalar(jsonFiles), ...
    'Expected one dcm2niix JSON output for %s, found %d.', ...
    sourcePath, numel(jsonFiles));
jsonPath = fullfile(jsonFiles(1).folder, jsonFiles(1).name);
[~, baseName] = fileparts(jsonFiles(1).name);

imagePath = fullfile(conversionDir, [baseName, '.nii.gz']);
assert(isfile(imagePath), 'Missing converted NIfTI: %s', imagePath);
bvecPath = fullfile(conversionDir, [baseName, '.bvec']);
bvalPath = fullfile(conversionDir, [baseName, '.bval']);
end


function [conversionSource, cleanup] = shortDcm2niixSource(sourcePath)
%SHORTDCM2NIIXSOURCE Avoid legacy Windows path limits for DICOM input.

conversionSource = sourcePath;
cleanup = [];
if ~ispc
    return;
end

dicomFiles = listDicomFiles(sourcePath);
windowsMaxPath = 260;
if all(cellfun(@numel, dicomFiles) < windowsMaxPath)
    return;
end

temporaryPath = tempname;
assert(~contains(sourcePath, '"') && ~contains(temporaryPath, '"'), ...
    'DICOM paths containing double quotes are not supported.');
junctionCommand = sprintf('cmd.exe /d /c mklink /J "%s" "%s"', ...
    temporaryPath, sourcePath);
aliasPathsAreShort = true;
for fileIndex = 1:numel(dicomFiles)
    [~, fileName, extension] = fileparts(dicomFiles{fileIndex});
    aliasPathsAreShort = aliasPathsAreShort && numel(fullfile( ...
        temporaryPath, [fileName, extension])) < windowsMaxPath;
end
if aliasPathsAreShort
    [junctionStatus, junctionOutput] = system(junctionCommand);
else
    junctionStatus = 1;
    junctionOutput = ['The temporary junction would still contain a ', ...
        'DICOM path of 260 characters or more.'];
end
if junctionStatus == 0
    conversionSource = temporaryPath;
    cleanup = onCleanup(@() removeTemporaryDcmSource(temporaryPath, true));
    return;
end

mkdir(temporaryPath);
cleanup = onCleanup(@() removeTemporaryDcmSource(temporaryPath, false));
for fileIndex = 1:numel(dicomFiles)
    [~, ~, extension] = fileparts(dicomFiles{fileIndex});
    if isempty(extension)
        extension = '.dcm';
    end
    stagedPath = fullfile(temporaryPath, sprintf( ...
        '%06d%s', fileIndex, lower(extension)));
    [copied, copyMessage] = copyfile(dicomFiles{fileIndex}, stagedPath);
    assert(copied, 'Failed to stage long-path DICOM %s:\n%s', ...
        dicomFiles{fileIndex}, copyMessage);
end

warning('DICOM2BIDS:LongPathCopyFallback', ...
    ['A temporary junction could not be used for %s. The series was ', ...
    'copied to a short local path before conversion. Junction diagnostic:\n%s'], ...
    sourcePath, strtrim(junctionOutput));
conversionSource = temporaryPath;
end


function removeTemporaryDcmSource(temporaryPath, isJunction)
%REMOVETEMPORARYDCMSOURCE Remove one temporary input alias or staged copy.

if isJunction
    command = sprintf('cmd.exe /d /c rmdir "%s"', temporaryPath);
    [status, output] = system(command);
    if status ~= 0
        warning('DICOM2BIDS:TemporaryCleanupFailed', ...
            'Failed to remove temporary DICOM junction %s:\n%s', ...
            temporaryPath, output);
    end
    return;
end

[removed, message] = rmdir(temporaryPath, 's');
if ~removed
    warning('DICOM2BIDS:TemporaryCleanupFailed', ...
        'Failed to remove temporary staged DICOM directory %s:\n%s', ...
        temporaryPath, message);
end
end


function count = niftiVolumeCount(imagePath)
info = niftiinfo(imagePath);
if numel(info.ImageSize) >= 4
    count = info.ImageSize(4);
else
    count = 1;
end
end


function validateConvertedFieldmapPairs(series, fmapPairs)
%VALIDATECONVERTEDFIELDMAPPAIRS Check geometry and report non-opposing PE.

for pairIndex = 1:numel(fmapPairs)
    ap = series(fmapPairs(pairIndex).apSeriesIndex);
    pa = series(fmapPairs(pairIndex).paSeriesIndex);
    apJson = jsondecode(fileread(ap.convertedJson));
    paJson = jsondecode(fileread(pa.convertedJson));

    assert(isfield(apJson, 'PhaseEncodingDirection') && ...
        isfield(paJson, 'PhaseEncodingDirection'), ...
        'Missing PhaseEncodingDirection for fieldmap run %d.', ...
        fmapPairs(pairIndex).run);
    if ~areOppositePhaseEncoding( ...
            apJson.PhaseEncodingDirection, paJson.PhaseEncodingDirection)
        warning('DICOM2BIDS:NonOpposingPhaseEncoding', ...
            ['Fieldmap run %d does not have opposing phase-encoding ', ...
             'directions; continuing with the converted NIfTI and JSON.'], ...
            fmapPairs(pairIndex).run);
    end

    apInfo = niftiinfo(ap.convertedImage);
    paInfo = niftiinfo(pa.convertedImage);
    assert(isequal(apInfo.ImageSize, paInfo.ImageSize), ...
        'AP/PA NIfTI dimensions differ for fieldmap run %d.', ...
        fmapPairs(pairIndex).run);

    for field = {'EchoTime', 'RepetitionTime', 'TotalReadoutTime'}
        fieldName = field{1};
        if isfield(apJson, fieldName) && isfield(paJson, fieldName)
            assert(abs(double(apJson.(fieldName)) - ...
                double(paJson.(fieldName))) < 1e-9, ...
                'AP/PA %s differs for fieldmap run %d.', ...
                fieldName, fmapPairs(pairIndex).run);
        end
    end
end
end


function tf = areOppositePhaseEncoding(first, second)
first = char(string(first));
second = char(string(second));
firstAxis = erase(first, '-');
secondAxis = erase(second, '-');
firstNegative = endsWith(first, '-');
secondNegative = endsWith(second, '-');
tf = strcmp(firstAxis, secondAxis) && xor(firstNegative, secondNegative);
end


function writeJson(metadata, path)
encoded = jsonencode(metadata, 'PrettyPrint', true);
fileId = fopen(path, 'w', 'n', 'UTF-8');
assert(fileId ~= -1, 'Cannot open JSON output: %s', path);
cleanup = onCleanup(@() fclose(fileId));
fprintf(fileId, '%s\n', encoded);
end


function metadata = setOrRemoveField(metadata, fieldName, value)
if isempty(value)
    if isfield(metadata, fieldName)
        metadata = rmfield(metadata, fieldName);
    end
else
    if iscell(value) && isscalar(value)
        metadata.(fieldName) = value{1};
    else
        metadata.(fieldName) = value;
    end
end
end


function destination = replaceNiftiExtension(path, newExtension)
destination = [path(1:end - 7), newExtension];
end


function copyNoOverwrite(source, destination)
parent = fileparts(destination);
if ~isfolder(parent)
    mkdir(parent);
end
[success, message] = copyfile(source, destination);
assert(success, 'Failed to copy %s to %s: %s', source, destination, message);
end


function sources = writeEvents(psychDir, bidsSubjectDir, subjectPrefix, keptTasks, allowMissingResponseTime)
%WRITEEVENTS Convert supported PsychoPy CSV files to BIDS events.
%
% keptTasks lists the task BOLD acquisitions retained for one participant.
% Event onsets are expressed in seconds relative to the recorded MRI trigger.

keptTasks = unique(lower(string(keptTasks)), 'stable');
sources = table(keptTasks(:), strings(numel(keptTasks), 1), false(numel(keptTasks), 1), ...
    'VariableNames', {'task','source','written'});
sources.reason = strings(height(sources), 1);
sources.responseTimeColumnMissing = false(height(sources), 1);
supportedTasks = ["sst", "nback", "switch"];
assert(all(ismember(keptTasks, supportedTasks)), ...
    'Unsupported event task requested for %s: %s', ...
    subjectPrefix, strjoin(cellstr(keptTasks), ', '));

if isempty(keptTasks)
    return;
end
if ~isfolder(psychDir)
    sources.reason(:) = "Missing PSYCH directory";
    warning('%s has task BOLD data but no PSYCH folder.', subjectPrefix);
    return;
end

csvFiles = dir(fullfile(psychDir, '*.csv'));
for task = reshape(keptTasks, 1, [])
    matches = false(size(csvFiles));
    for index = 1:numel(csvFiles)
        matches(index) = strcmp( ...
            classifyPsychTask(csvFiles(index).name), task);
    end
    if ~any(matches)
        sources.reason(sources.task == task) = "No matching CSV";
        warning('%s has no event CSV file for task %s.', subjectPrefix, task);
        continue;
    end

    csvPath = '';
    try
        csvFile = chooseEventCsv( ...
            csvFiles(matches), subjectPrefix, task);
        csvPath = fullfile(csvFile.folder, csvFile.name);
        sources.source(sources.task == task) = string(csvPath);
        [events, rtMissing] = buildEventsTable(csvPath, task, allowMissingResponseTime);
        sources.responseTimeColumnMissing(sources.task == task) = rtMissing;
        events = prepareEventsForBids(events, csvPath);
        outputPath = fullfile(bidsSubjectDir, 'func', ...
            sprintf('%s_task-%s_events.tsv', subjectPrefix, task));
        writetable(events, outputPath, 'FileType', 'text', 'Delimiter', '\t');
        sources.written(sources.task == task) = true;
    catch exception
        sources.reason(sources.task == task) = string(exception.message);
        if isempty(csvPath)
            sourceDescription = strjoin({csvFiles(matches).name}, ' | ');
        else
            sourceDescription = csvPath;
        end
        warning('DICOM2BIDS:EventWriteFailed', ...
            '%s skipped events for task %s from %s: %s', ...
            subjectPrefix, task, sourceDescription, exception.message);
    end
end
end


function task = classifyPsychTask(fileName)
%CLASSIFYPSYCHTASK Identify one underscore-delimited supported task token.

tokens = regexpi(char(string(fileName)), ...
    '(?<=_)(sst|nback|switch)(?=_)', 'tokens');
matchedTasks = string(cellfun(@(token) lower(token{1}), tokens, ...
    'UniformOutput', false));
matchedTasks = unique(matchedTasks, 'stable');

if isscalar(matchedTasks)
    task = matchedTasks;
else
    task = "";
end
end


function csvFile = chooseEventCsv(csvFiles, subjectPrefix, task)
%CHOOSEEVENTCSV Prefer the most data rows, then the latest filename time.

if isscalar(csvFiles)
    csvFile = csvFiles;
    return;
end

rowCounts = zeros(numel(csvFiles), 1);
for index = 1:numel(csvFiles)
    csvPath = fullfile(csvFiles(index).folder, csvFiles(index).name);
    inputTable = readtable(csvPath, 'VariableNamingRule', 'preserve');
    rowCounts(index) = height(inputTable);
end
longest = find(rowCounts == max(rowCounts));
if isscalar(longest)
    csvFile = csvFiles(longest);
    return;
end

timeKeys = nan(numel(longest), 1);
for index = 1:numel(longest)
    timeKeys(index) = eventFileTimeKey(csvFiles(longest(index)).name);
end
assert(all(isfinite(timeKeys)), ...
    ['%s has multiple event CSV files with %d data rows for task %s, ', ...
     'but at least one filename has no recognized timestamp.'], ...
    subjectPrefix, rowCounts(longest(1)), task);

latest = find(timeKeys == max(timeKeys));
assert(isscalar(latest), ...
    ['%s has event CSV files with %d data rows and the same latest ', ...
     'timestamp for task %s.'], ...
    subjectPrefix, rowCounts(longest(1)), task);
csvFile = csvFiles(longest(latest));
end


function key = eventFileTimeKey(fileName)
%EVENTFILETIMEKEY Parse PsychoPy timestamps with optional milliseconds.

token = regexp(fileName, ...
    ['(\d{4}-\d{2}-\d{2})_(\d{2})h(\d{2})\.(\d{2})', ...
     '(?:\.(\d{3}))?'], 'tokens', 'once');
if isempty(token)
    key = NaN;
    return;
end

milliseconds = '000';
if numel(token) == 5 && ~isempty(token{5})
    milliseconds = token{5};
end
timestamp = sprintf('%s %s:%s:%s.%s', ...
    token{1}, token{2}, token{3}, token{4}, milliseconds);
value = datetime(timestamp, 'InputFormat', 'yyyy-MM-dd HH:mm:ss.SSS');
key = posixtime(value);
end


function [events, rtMissing] = buildEventsTable(csvPath, task, allowMissingResponseTime)
%BUILDEVENTSTABLE Convert one PsychoPy task CSV to BIDS event timing.

psych = readtable(csvPath, 'VariableNamingRule', 'preserve');
columns = eventColumnNames(psych, task, csvPath, allowMissingResponseTime);
mriStarted = psych.(columns.mriStarted);
mriRt = psych.(columns.mriRt);
mriStartTime = mriStarted(1) + mriRt(1);
trialFixStarted = psych.(columns.trialFixStarted);
psych(isnan(trialFixStarted), :) = [];
rowCount = height(psych);

events = table('Size', [rowCount, 5], ...
    'VariableTypes', {'double', 'double', 'string', 'double', 'double'}, ...
    'VariableNames', {'onset', 'duration', 'trial_type', ...
    'response_time', 'value'});
trialFixStarted = psych.(columns.trialFixStarted);
events.onset = trialFixStarted - mriStartTime;
events.duration = psych.(columns.keyRespStopped) - trialFixStarted;
rtMissing = isempty(columns.keyRespRt);
if rtMissing
    % PsychoPy may omit the entire participant RT column; preserve trial timing.
    events.response_time = nan(rowCount, 1);
else
    events.response_time = psych.(columns.keyRespRt);
end
events.value = psych.(columns.keyRespCorr);

switch task
    case "sst"
        events.trial_type(:) = "stop";
        events.trial_type(strcmp( ...
            string(psych.(columns.bad)), 'None')) = "go";
    case "nback"
        events.trial_type(:) = "2back";
        events.trial_type(contains( ...
            string(psych.(columns.trialLoopList)), '0back')) = "0back";
    case "switch"
        events.trial_type(:) = "switch";
        events.trial_type(contains( ...
            string(psych.(columns.trialLoopList)), ...
            'nonswitch')) = "nonswitch";
end
end


function events = prepareEventsForBids(events, csvPath)
%PREPAREEVENTSFORBIDS Enforce event invariants and encode missing values.

assert(all(isfinite(events.onset)), ...
    'Non-finite event onset in %s', csvPath);
assert(all((isfinite(events.duration) & events.duration >= 0) | ...
    isnan(events.duration)), ...
    'Invalid event duration in %s', csvPath);
assert(~any(ismissing(events.trial_type)), ...
    'Missing trial_type in %s', csvPath);
assert(all(isfinite(events.response_time) | isnan(events.response_time)), ...
    'Infinite response_time in %s', csvPath);
assert(all(isfinite(events.value) | isnan(events.value)), ...
    'Infinite response value in %s', csvPath);

events.duration = numericToBidsText(events.duration);
events.response_time = numericToBidsText(events.response_time);
events.value = numericToBidsText(events.value);
end


function text = numericToBidsText(values)
%NUMERICTOBIDSTEXT Encode missing numeric values with the BIDS n/a marker.

text = string(compose('%.15g', values));
text(isnan(values)) = "n/a";
end


function columns = eventColumnNames(inputTable, task, csvPath, allowMissingResponseTime)
%EVENTCOLUMNNAMES Resolve the documented PsychoPy columns for one task.

columns = struct( ...
    'mriStarted', eventColumnName(inputTable, ...
        ["MRI_Signal_s.started", "MRI_Signal_s_started"], csvPath), ...
    'mriRt', eventColumnName(inputTable, ...
        ["MRI_Signal_s.rt", "MRI_Signal_s_rt"], csvPath), ...
    'trialFixStarted', eventColumnName(inputTable, ...
        ["Trial_fix.started", "Trial_fix_started"], csvPath), ...
    'keyRespStopped', eventColumnName(inputTable, ...
        ["key_resp.stopped", "key_resp_stopped"], csvPath), ...
    'keyRespRt', eventColumnName(inputTable, ...
        ["key_resp.rt", "key_resp_rt"], csvPath, allowMissingResponseTime), ...
    'keyRespCorr', eventColumnName(inputTable, ...
        ["key_resp.corr", "key_resp_corr"], csvPath), ...
    'bad', '', ...
    'trialLoopList', '');

switch task
    case "sst"
        columns.bad = eventColumnName(inputTable, "bad", csvPath);
    case {"nback", "switch"}
        columns.trialLoopList = eventColumnName( ...
            inputTable, "Trial_loop_list", csvPath);
end
end


function columnName = eventColumnName(inputTable, acceptedNames, csvPath, allowMissing)
%EVENTCOLUMNNAME Match a raw header, rejecting ambiguous aliases.

names = string(inputTable.Properties.VariableNames);
normalized = lower(strtrim(erase(names, char(65279))));
acceptedNames = string(acceptedNames);
acceptedNormalized = lower(strtrim(erase(acceptedNames, char(65279))));
matches = find(ismember(normalized, acceptedNormalized));
if isempty(matches) && nargin == 4 && allowMissing
    columnName = '';
    return;
end
assert(isscalar(matches), ...
    ['Expected exactly one of [%s] in %s; actual PsychoPy headers: ', ...
     '%s'], strjoin(cellstr(acceptedNames), ' | '), csvPath, ...
    strjoin(cellstr(names), ', '));
columnName = char(names(matches));
end
