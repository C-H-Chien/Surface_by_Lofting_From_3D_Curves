function [curves, gtIds, keptIdx, droppedIdx] = assocication_curves_only(scene, saveFile)
%ASSOCIATION_CURVES_ONLY Keep only the input curves that exist in the GT 3D-2D association file.
%
% The pipeline's input curves (data/<dataset>/curve_graph_*.mat) and the GT
% association file (tools/GT_edge_corresp_ABC_NEF/GT_3D_2D_assoc_XXXX.json) do
% not necessarily hold the same curves: the GT file may be built from the sharp
% CAD curves only. A curve that is not in the GT file has no 2D edge points in
% any view, so no surface lofted from it can be validated. This function drops
% such curves up front, so the pipeline only ever works with GT curves.
%
% Each input curve is matched to a GT curve_id by 3D geometry
% (util/pipeline_to_gt_curve_ids.m: nearest GT samples, mean distance <= 0.02).
% Curves with no match are dropped; the kept curves stay in their original order.
%
%   [curves, gtIds, keptIdx, droppedIdx] = assocication_curves_only()
%   [curves, gtIds, keptIdx, droppedIdx] = assocication_curves_only(scene, saveFile)
%
%   scene     object id, e.g. "00000146" (default: dataset.scene in config.yaml)
%   saveFile  output .mat (default: tmp/assocication_curves_only.mat); '' = do not save
%
%   curves     1 x K cell of N x 3 curves (same format as complete_curve_graph)
%   gtIds      K x 1 0-based GT curve_id of each kept curve
%   keptIdx    K x 1 index of each kept curve in the original curve graph
%   droppedIdx indices of the original curves with no GT curve
%
% The saved .mat holds `complete_curve_graph` (the kept curves, same variable
% name as the curve-graph files), `gt_curve_id`, `kept_idx`, `dropped_idx`,
% `source_curve_graph` and `gt_json`.

root = fileparts(mfilename('fullpath'));
addpath(fullfile(root, 'util'));
addpath(fullfile(root, 'tools', 'projection'));   % +yaml package

cfg = yaml.loadFile(fullfile(root, 'config.yaml'));
dataset = string(cfg.dataset.name);
curve_graph_file = string(cfg.dataset.curve_graph_file);
if nargin < 1 || isempty(scene)
    scene = string(cfg.dataset.scene);
else
    curve_graph_file = "auto";   % a scene was given: find that scene's curve graph, not the config's file
end
scene = string(scene);
if nargin < 2
    saveFile = fullfile(root, 'tmp', 'assocication_curves_only.mat');
end

% ---- input curve graph (same lookup as preProcess_3D_Curves_main.m) ----
if strcmpi(strtrim(curve_graph_file), "auto")
    files = dir(fullfile(root, 'data', dataset, "curve_graph_*" + scene + ".mat"));
    if isempty(files)
        error('assocication_curves_only:noCurveGraph', 'No curve_graph_*%s.mat in %s', scene, fullfile(root, 'data', dataset));
    end
    curve_graph_file = string(files(1).name);
end
curveGraphPath = fullfile(root, 'data', dataset, curve_graph_file);
inputCurves = load(curveGraphPath).complete_curve_graph;

% ---- GT association file of the same scene ----
gtJson = fullfile(root, 'tools', 'GT_edge_corresp_ABC_NEF', ...
    "GT_3D_2D_assoc_" + extractAfter(scene, strlength(scene) - 4) + ".json");
if ~isfile(gtJson)
    error('correct_curves:noGT', 'GT association file not found: %s', gtJson);
end
corr = jsondecode(fileread(gtJson));

% ---- match every input curve to a GT curve ----
[allGtIds, meanDist] = pipeline_to_gt_curve_ids(inputCurves, corr);
keep = ~isnan(allGtIds);
keptIdx = find(keep);
droppedIdx = find(~keep);
curves = reshape(inputCurves(keep), 1, []);
gtIds = allGtIds(keep);

% ---- report ----
fprintf('correct_curves: scene %s\n', scene);
fprintf('  curve graph : %s (%d curves)\n', curveGraphPath, numel(inputCurves));
fprintf('  GT file     : %s (%d GT curves)\n', gtJson, corr.n_curves);
fprintf('  kept %d / %d curves\n', numel(keptIdx), numel(inputCurves));
for k = droppedIdx(:)'
    fprintf('  DROPPED curve %d: no GT curve (mean distance to nearest GT samples %.4f > 0.02)\n', k, meanDist(k));
end
[u, ~, j] = unique(gtIds);
dup = u(accumarray(j, 1) > 1);
for g = dup(:)'
    fprintf('  NOTE: GT curve %d is matched by input curves %s\n', g, mat2str(keptIdx(gtIds == g)'));
end
missingGt = setdiff(0:corr.n_curves - 1, gtIds);
if ~isempty(missingGt)
    fprintf('  NOTE: GT curves with no input curve: %s\n', mat2str(missingGt));
end

% ---- save ----
if ~isempty(saveFile)
    complete_curve_graph = curves; %#ok<NASGU>
    gt_curve_id = gtIds; %#ok<NASGU>
    kept_idx = keptIdx; %#ok<NASGU>
    dropped_idx = droppedIdx; %#ok<NASGU>
    source_curve_graph = curveGraphPath; %#ok<NASGU>
    gt_json = gtJson; %#ok<NASGU>
    if ~exist(fileparts(saveFile), 'dir')
        mkdir(fileparts(saveFile));
    end
    save(saveFile, 'complete_curve_graph', 'gt_curve_id', 'kept_idx', 'dropped_idx', ...
        'source_curve_graph', 'gt_json');
    fprintf('  saved %s\n', saveFile);
end
end
