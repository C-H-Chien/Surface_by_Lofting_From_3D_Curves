close all;

addpath(fullfile(pwd, 'util'));
addpath(fullfile(pwd, 'util', 'plyread'));

% Standalone script: same outputs as Occlusion_2D.m, minus the grid
% 1) runs on EVERY .ply surface in tmp/surfaces_after_curvature_filter
% 2) Figure 1: GT .obj, lofted surface .ply and the two curves of the pair (3D)
% 3) Figure 2: camera view -- GT 2D edge points of curve 1 / curve 2 in VIEW_ID
% 4) Figure 3: linear interpolation between those two 2D curves in VIEW_ID
% No grid lines, no grid-cell highlighting, no gray GT 2D edge overlay.
% Figures are only drawn when PARAMS.SHOW_FIGURES == 1; the per-surface
% classification results are collected in the `results` table either way.

% ---- what to run ----
PARAMS.PLY_DIR  = fullfile(pwd, 'tmp', 'surfaces_after_curvature_filter');
PARAMS.PLY_NAME = 'loftsurf_14_21_normal.ply';   % '' = run ALL .ply in PLY_DIR; otherwise only this one, e.g. 'loftsurf_8_17_reverse.ply'
                        % (.ply extension optional; a cell array of names or a wildcard such as 'loftsurf_8_17_*' also works)
PARAMS.GT_FILE  = fullfile(pwd, 'data', 'ABC-NEF', '00000146', ...
    '00000146_1d9ece3a9c8348a5a11e7153_trimesh_000.obj');
PARAMS.VIEW_ID  = 'all';   % 0-based view id for the 2D edge visualization: a single id, a vector (e.g. [3 10 20]),
                            % or 'all' for every view (0..n_views-1, 0-49 here)
PARAMS.CORRESP_JSON = fullfile(pwd, 'tools', 'GT_edge_corresp_ABC_NEF', 'GT_3D_2D_assoc_0146.json');
PARAMS.GRID_CELL_SIZE = 5;  % pixels; only used to look up the lit points, the grid is not drawn (0 = no lit points)
PARAMS.INTERP_STEPS = 10;   % number of in-between curves between curve 1 and curve 2
PARAMS.LOFT_DIVD = 30;      % divd passed to util/loft_surface.m by loft.m (must match loft.m): number of loft point pairs
PARAMS.SHOW_SURFACE = 1;   % 1 = also draw the lofted .ply surface
PARAMS.SHOW_FIGURES = 1;   % 1 = draw the figures (off for now: one set per surface)
PARAMS.RESULTS_FILE = fullfile(pwd, 'tmp', 'cross_rotation_results.mat');
PARAMS.NO_GT_DIR = fullfile(pwd, 'tmp', 'surfaces_no_gt_curve');   % surfaces with a curve that has no GT curve are MOVED here (out of PLY_DIR) and never sent to Occlusion_2D_filter.m   % per-(view, surface) results, read by Occlusion_2D_filter.m ('' = do not save)
PARAMS.Linear_Interpolaiton_visualization = 1;   % 1 = extra figure like Linear_Interpolaiton_visualization.m (covered grid cells, grid, curves 1/2, other edges, GT 2D edge overlay)
PARAMS.DISPLAY_FIGURES = 1;   % 0 = no figures at all (overrides the two toggles above), 1 = use the toggles above as set
if PARAMS.DISPLAY_FIGURES == 0
    PARAMS.SHOW_FIGURES = 0;
    PARAMS.Linear_Interpolaiton_visualization = 0;
end


% ---- curves (same source proximity_paring.m uses) ----
inputCurves = load(fullfile(pwd, 'tmp', 'preProcessedCurves.mat')).preProcessedCurves.points;

% ======================================================================
% GT 2D edge points of the camera view (shared by all surfaces)
% (lookup built by tools/GT_edge_corresp_construction.py)
% ======================================================================
corr = jsondecode(fileread(PARAMS.CORRESP_JSON));
gtCurveId = corr.curve_id(:);
gtPts = corr.points;                         % GT 3D samples (row = 1-based point_index)
if isfield(corr, 'z_flipped') && corr.z_flipped
    gtPts(:, 3) = -gtPts(:, 3);              % JSON stores z negated relative to the pipeline curves
end
% pipeline curve k -> GT curve_id, matched by 3D geometry (NOT k-1: the GT keeps
% only the sharp CAD curves and renumbers them); NaN = no GT counterpart
pipe2gt = pipeline_to_gt_curve_ids(inputCurves, corr);
if (ischar(PARAMS.VIEW_ID) || isstring(PARAMS.VIEW_ID)) && strcmpi(PARAMS.VIEW_ID, 'all')
    viewIds = 0:corr.n_views - 1;
else
    viewIds = PARAMS.VIEW_ID(:)';
end
if any(viewIds < 0 | viewIds >= corr.n_views)
    error('VIEW_ID out of range (0..%d).', corr.n_views - 1);
end
assocViews = arrayfun(@(a) a.view, corr.associations);

imgSize = 800;

% ---- all surfaces ----
if isempty(PARAMS.PLY_NAME)
    plyFiles = dir(fullfile(PARAMS.PLY_DIR, '*.ply'));
else
    names = cellstr(PARAMS.PLY_NAME);
    plyFiles = [];
    for n = 1:numel(names)
        nm = names{n};
        if ~endsWith(nm, '.ply')
            nm = [nm '.ply']; %#ok<AGROW>
        end
        found = dir(fullfile(PARAMS.PLY_DIR, nm));
        if isempty(found)
            warning('No .ply matching "%s" in %s.', nm, PARAMS.PLY_DIR);
        end
        plyFiles = [plyFiles; found]; %#ok<AGROW>
    end
end
if isempty(plyFiles)
    error('No .ply surfaces found in %s (PLY_NAME = "%s")', PARAMS.PLY_DIR, strjoin(cellstr(PARAMS.PLY_NAME), ', '));
end

% ---- filter out surfaces whose curve pair has a curve with NO GT curve ----
% Such a curve (non-sharp CAD curve, e.g. a seam line on a smooth face) has no
% 2D edge points in ANY view (the GT match is view-independent), so the surface
% can never be validated. It is moved out of PLY_DIR into PARAMS.NO_GT_DIR, so
% Occlusion_2D_filter.m (which copies every .ply in PLY_DIR) never sees it.
noGtMask = false(numel(plyFiles), 1);
for s = 1:numel(plyFiles)
    tok = regexp(plyFiles(s).name, '^loftsurf_(\d+)_(\d+)', 'tokens', 'once');
    if isempty(tok), continue; end
    pairId = [str2double(tok{1}), str2double(tok{2})];
    if any(pairId < 1) || any(pairId > numel(inputCurves)), continue; end
    noGtMask(s) = any(isnan(pipe2gt(pairId)));
end
if any(noGtMask)
    if ~exist(PARAMS.NO_GT_DIR, 'dir')
        mkdir(PARAMS.NO_GT_DIR);
    end
    for s = find(noGtMask)'
        tok = regexp(plyFiles(s).name, '^loftsurf_(\d+)_(\d+)', 'tokens', 'once');
        pairId = [str2double(tok{1}), str2double(tok{2})];
        noGtCurves = pairId(isnan(pipe2gt(pairId)));
        fprintf('FILTERED OUT: %s -- curve pair (%d, %d): curve %s has no GT curve (non-sharp CAD curve), so it has no 2D edge points in any view.\n', ...
                plyFiles(s).name, pairId(1), pairId(2), strjoin(string(noGtCurves), ' and '));
        movefile(fullfile(plyFiles(s).folder, plyFiles(s).name), fullfile(PARAMS.NO_GT_DIR, plyFiles(s).name), 'f');
    end
    fprintf('Filtered out %d surface(s) with a no-GT curve (moved to %s): %s\n', nnz(noGtMask), PARAMS.NO_GT_DIR, ...
            strjoin(string({plyFiles(noGtMask).name}), ', '));
    plyFiles = plyFiles(~noGtMask);
end

nSurf = numel(plyFiles);
nView = numel(viewIds);
fprintf('Processing %d surfaces x %d views from %s\n', nSurf, nView, PARAMS.PLY_DIR);

% one row per (view, surface)
nRows = nSurf * nView;
resView = nan(nRows, 1);
resName = strings(nRows, 1);
resCurve1 = nan(nRows, 1);
resCurve2 = nan(nRows, 1);
resNotOnPair = nan(nRows, 1);    % lit points not on curve 1/2
resAutoOutside = nan(nRows, 1);  % excluded by the y-range check (orange)
resGreen = nan(nRows, 1);        % tested with d1..d4
resWithin = nan(nRows, 1);
resArea = nan(nRows, 1);          % area (px^2) of the interpolated region (sum of rung-strip quads)
resOutside = nan(nRows, 1);      % green points classified outside
resStatus = strings(nRows, 1);

% Per-view data, computed once up front (the loops below are surface-outer,
% view-inner, so every view's data is reused for every surface).
viewPtIdx = cell(nView, 1);
viewEdgePts = cell(nView, 1);
viewViewEdges = cell(nView, 1);
for vi = 1:nView
    blk = corr.associations(assocViews == viewIds(vi));
    if isempty(blk.point_index)
        viewPtIdx{vi} = zeros(0, 1);
        viewEdgePts{vi} = zeros(0, 3);
    else
        viewPtIdx{vi} = blk.point_index(:);                  % 1-based GT 3D sample index
        viewEdgePts{vi} = reshape(blk.edge_points, [], 3);   % x, y, theta
    end
    % GT 2D edges of this view, one per unique detected edgel (used only to
    % find the edges inside the covered cells; they are not drawn).
    if isempty(blk.edgel_index)
        viewViewEdges{vi} = zeros(0, 3);
    else
        ve = reshape(blk.edge_points, [], 3);
        [~, ue] = unique(blk.edgel_index(:));
        viewViewEdges{vi} = ve(sort(ue), :);
    end
end

loftPairsFor = '';   % .ply whose loft pairs are currently loaded in loftL1 / loftL2
loftL1 = [];
loftL2 = [];
for s = 1:nSurf
fprintf('\n===== SURFACE [%d/%d] %s: all %d views =====\n', s, nSurf, plyFiles(s).name, nView);
for vi = 1:nView
    PARAMS.VIEW_ID = viewIds(vi);   % the code below reads the current view from here
    ptIdx = viewPtIdx{vi};
    edgePts = viewEdgePts{vi};
    viewEdges = viewViewEdges{vi};
    r = (vi - 1) * nSurf + s;   % row in the results table (same layout as before)
    resView(r) = PARAMS.VIEW_ID;
    plyName = plyFiles(s).name;
    plyPath = fullfile(plyFiles(s).folder, plyName);
    resName(r) = plyName;
    fprintf('\n--- view %d | [%d/%d] %s ---\n', PARAMS.VIEW_ID, s, nSurf, plyName);

    % ---- curve pair ids from the .ply name ----
    tok = regexp(plyName, '^loftsurf_(\d+)_(\d+)', 'tokens', 'once');
    if isempty(tok)
        warning('Cannot parse curve pair ids from "%s" (expected loftsurf_<i>_<j>_*.ply); skipping.', plyName);
        resStatus(r) = "bad name";
        continue;
    end
    pairId = [str2double(tok{1}), str2double(tok{2})];
    resCurve1(r) = pairId(1);
    resCurve2(r) = pairId(2);
    fprintf('Surface %s -> curve pair (%d, %d)\n', plyName, pairId(1), pairId(2));

    if any(pairId < 1) || any(pairId > numel(inputCurves))
        warning('Pair (%d, %d) out of range (%d curves); skipping.', pairId(1), pairId(2), numel(inputCurves));
        resStatus(r) = "pair out of range";
        continue;
    end
    curve1 = inputCurves{pairId(1)};
    curve2 = inputCurves{pairId(2)};

    % GT 2D edge points of the camera view associated with curve 1 / curve 2
    curveSel = {pipe2gt(pairId(1)), pipe2gt(pairId(2))};
    if any(isnan([curveSel{:}]))   % should not happen: such surfaces are filtered out before the loop
        resStatus(r) = "no GT curve";
        continue;
    end
    edgeSets = cell(1, 2);
    for c = 1:2
        mask = gtCurveId(ptIdx) == curveSel{c};
        edgeSets{c} = edgePts(mask, :);
        fprintf('View %d, curve %d (GT id %d): %d 3D samples -> %d 2D edge points (of %d samples)\n', ...
                PARAMS.VIEW_ID, pairId(c), curveSel{c}, nnz(mask), size(edgeSets{c}, 1), nnz(gtCurveId == curveSel{c}));
    end

    e1 = edgeSets{1};
    e2 = edgeSets{2};

    % ======================================================================
    % Figure 3: linear interpolation between curve 1 and curve 2 (2D, this view)
    % The point pairs are the lofted surface's own pairs (read_loft_pairs):
    % the pipeline's util/loft_surface.m (same call as loft.m) builds the mesh
    % rung by rung, each rung = [curve 1 point, in-between points, its curve 2
    % partner], so the first / last vertex of every rung is a pair (already
    % flipped for _reverse surfaces). Each pair's 3D points are mapped to the nearest GT
    % 3D sample on the same curve; a pair is used only if BOTH samples are
    % visible (have a 2D edge point) in this view. Visible points whose
    % partner is hidden are LEFT OUT of the interpolation (drawn bright
    % yellow) -- on either curve, at the ends or in the middle.
    % The paired points are then blended:
    %   P(t) = (1 - t) * curve1(i) + t * curve2(i),  t in [0, 1]
    % ======================================================================
    if ~strcmp(loftPairsFor, plyPath)        % computed once per surface, reused for every view
        tokDir = regexp(plyName, '_(normal|reverse)', 'tokens', 'once');
        if isempty(tokDir)
            warning('No _normal / _reverse in "%s"; assuming _normal.', plyName);
            tokDir = {'normal'};
        end
        [loftL1, loftL2] = read_loft_pairs(curve1, curve2, strcmp(tokDir{1}, 'reverse'), PARAMS.LOFT_DIVD);
        loftPairsFor = plyPath;
    end
    if isempty(loftL1)
        warning('Unexpected loft_surface vertex layout for "%s" (see read_loft_pairs); skipping.', plyName);
        resStatus(r) = "bad loft layout";
        continue;
    end
    [A, B, leftA, leftB] = loft_pairs_2d(loftL1, loftL2, gtPts, gtCurveId, ...
                                          [curveSel{:}], ptIdx, edgePts);
    if size(A, 1) < 2
        warning('Need >= 2 loft pairs with both points visible in view %d (got %d; curve 1: %d, curve 2: %d edge points); skipping interpolation.', ...
                PARAMS.VIEW_ID, size(A, 1), size(e1, 1), size(e2, 1));
        resStatus(r) = "too few edge points";
    else
        leftOut = [leftA; leftB];
        fprintf('Loft pairs (loft_surface): %d point pairs; left out %d curve 1 point(s), %d curve 2 point(s)\n', ...
                size(A, 1), size(leftA, 1), size(leftB, 1));

        litOut = zeros(0, 3);
        litEdges = zeros(0, 3);

        % Cells covered by the interpolated region, then the GT 2D edges inside
        % those cells. The region is sampled densely over every strip (quad)
        % between consecutive rungs -- across the strip AND along it -- so a
        % wide strip (e.g. where left-out points were skipped) leaves no gap.
        % The grid is only used for the lookup -- nothing of it is drawn.
        % Edges that are not on curve 1 or curve 2 are the red "lit" points of
        % Occlusion_2D.m.
        if PARAMS.GRID_CELL_SIZE > 0
            step = PARAMS.GRID_CELL_SIZE / 4;
            nAlong = max(2, ceil(max(sqrt(sum((A - B).^2, 2))) / step) + 1);
            tDense = linspace(0, 1, nAlong);
            nA = size(A, 1);
            stripPts = cell(nA - 1, 1);
            for k = 1:nA - 1
                gap = max(norm(A(k + 1, :) - A(k, :)), norm(B(k + 1, :) - B(k, :)));
                u = linspace(0, 1, max(2, ceil(gap / step) + 1))';
                Ak = (1 - u) * A(k, :) + u * A(k + 1, :);   % along curve 1 within the strip
                Bk = (1 - u) * B(k, :) + u * B(k + 1, :);   % along curve 2 within the strip
                X = Ak(:, 1) * (1 - tDense) + Bk(:, 1) * tDense;
                Y = Ak(:, 2) * (1 - tDense) + Bk(:, 2) * tDense;
                stripPts{k} = [X(:), Y(:)];
            end
            regionPts = vertcat(stripPts{:});
            [regionIds, regionCol, regionRow, gridInfo] = ...
                arbitarary_edge_to_Grid_assocication(regionPts, PARAMS.GRID_CELL_SIZE, imgSize);
            [coveredIds, firstIdx] = unique(regionIds(~isnan(regionIds)));
            validIdx = find(~isnan(regionIds));
            firstIdx = validIdx(firstIdx);
            if ~isempty(viewEdges)
                [~, ~, ~, ~, ~, litEdges] = grid_to_2D_edge_assocication( ...
                    coveredIds, viewEdges, PARAMS.GRID_CELL_SIZE, imgSize, PARAMS.VIEW_ID, false);
                onPair = ismember(litEdges(:, 1:2), [e1(:, 1:2); e2(:, 1:2)], 'rows');
                litOut = litEdges(~onPair, :);
                fprintf('Interpolated region covers %d grid cells; %d GT 2D edge points inside, %d not on curve 1/2\n', ...
                        numel(coveredIds), size(litEdges, 1), size(litOut, 1));
            end
        end

        % ---- grid view (same as Linear_Interpolaiton_visualization.m), toggle: Linear_Interpolaiton_visualization ----
        if PARAMS.Linear_Interpolaiton_visualization == 1 && PARAMS.GRID_CELL_SIZE > 0
            figG = figure('Name', sprintf('Grid view - view %d - curve pair (%d, %d)', PARAMS.VIEW_ID, pairId(1), pairId(2)), ...
                          'NumberTitle', 'off');
            axG = axes(figG);
            hold(axG, 'on');

            % grid cells covered by the interpolated region
            cw = gridInfo.cellSize;
            x0 = regionCol(firstIdx) * cw;
            y0 = regionRow(firstIdx) * cw;
            patch(axG, [x0, x0 + cw, x0 + cw, x0]', [y0, y0, y0 + cw, y0 + cw]', 'w', ...
                  'FaceColor', 'none', 'EdgeColor', [0 0.7 0], 'LineWidth', 1.5, 'HandleVisibility', 'off');

            % thin gray grid every GRID_CELL_SIZE pixels
            gridLines = 0:PARAMS.GRID_CELL_SIZE:imgSize - 1;
            nG = numel(gridLines);
            plot(axG, [gridLines; gridLines], repmat([0; imgSize - 1], 1, nG), '-', ...
                 'Color', [0.75 0.75 0.75], 'LineWidth', 0.5, 'HandleVisibility', 'off');
            plot(axG, repmat([0; imgSize - 1], 1, nG), [gridLines; gridLines], '-', ...
                 'Color', [0.75 0.75 0.75], 'LineWidth', 0.5, 'HandleVisibility', 'off');

            legendG = [];
            if ~isempty(viewEdges)
                hAllG = scatter(axG, viewEdges(:, 1), viewEdges(:, 2), 6, [0.35 0.35 0.35], 'filled', ...
                                'DisplayName', sprintf('GT 2D edges, view %d', PARAMS.VIEW_ID));
                legendG = hAllG;
            end
            if ~isempty(litOut)
                hLitG = scatter(axG, litOut(:, 1), litOut(:, 2), 24, [0.55 0 0.8], 'filled', ...
                                'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                                'DisplayName', sprintf('Other edge points: %d', size(litOut, 1)));
                legendG = [legendG, hLitG];
            end
            % curve 1 = blue, curve 2 = red, drawn on top
            hG1 = scatter(axG, A(:, 1), A(:, 2), 22, [0 0.3 1], 'filled', ...
                          'DisplayName', sprintf('Curve 1 (id %d) edge points', pairId(1)));
            hG2 = scatter(axG, B(:, 1), B(:, 2), 22, [1 0 0], 'filled', ...
                          'DisplayName', sprintf('Curve 2 (id %d) edge points', pairId(2)));
            hGL = scatter(axG, leftOut(:, 1), leftOut(:, 2), 22, [1 1 0], 'filled', ...
                          'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                          'DisplayName', sprintf('Left out (not interpolated): %d', size(leftOut, 1)));
            legendG = [hG1, hG2, hGL, legendG];

            axis(axG, 'equal');
            xlim(axG, [0 imgSize - 1]);
            ylim(axG, [0 imgSize - 1]);
            set(axG, 'YDir', 'reverse');
            title(axG, sprintf('View %d: curve %d (blue) and curve %d (red)', ...
                  PARAMS.VIEW_ID, pairId(1), pairId(2)));
            legend(axG, legendG, 'Location', 'southoutside', 'Orientation', 'horizontal');
            hold(axG, 'off');
        end

        % correspondence rungs (every 5th sample) and in-between curve
        % parameters, used by the figures
        rung = 1:5:size(A, 1);
        tVals = linspace(0, 1, PARAMS.INTERP_STEPS + 2);

        % end-point vectors: curve 2 -> curve 1 at both ends of the interpolation
        % (the first and last rungs). Row 1 = start end, row 2 = finish end.
        endFrom = [B(1, :); B(end, :)];            % on curve 2
        endTo = [A(1, :); A(end, :)];              % on curve 1
        endVec = endTo - endFrom;                  % vector curve 2 -> curve 1
        fprintf('End vectors (curve 2 -> curve 1): start [%.2f %.2f] -> [%.2f %.2f], end [%.2f %.2f] -> [%.2f %.2f]\n', ...
                endFrom(1, :), endTo(1, :), endFrom(2, :), endTo(2, :));

        if PARAMS.SHOW_FIGURES == 1
            fig3 = figure('Name', sprintf('2D interpolation - view %d - curve pair (%d, %d)', PARAMS.VIEW_ID, pairId(1), pairId(2)), ...
                          'NumberTitle', 'off');
            ax3 = axes(fig3);
            hold(ax3, 'on');

            plot(ax3, [A(rung, 1), B(rung, 1)]', [A(rung, 2), B(rung, 2)]', '-', ...
                 'Color', [0.85 0.85 0.85], 'LineWidth', 0.5, 'HandleVisibility', 'off');

            % in-between curves, colored from red (curve 1) to blue (curve 2)
            for k = 2:numel(tVals) - 1
                t = tVals(k);
                P = (1 - t) * A + t * B;
                scatter(ax3, P(:, 1), P(:, 2), 8, (1 - t) * [1 0 0] + t * [0 0.3 1], 'filled', ...
                        'HandleVisibility', 'off');
            end

            h31 = scatter(ax3, A(:, 1), A(:, 2), 22, [1 0 0], 'filled', ...
                          'DisplayName', sprintf('Curve 1 (id %d) edge points', pairId(1)));
            h32 = scatter(ax3, B(:, 1), B(:, 2), 22, [0 0.3 1], 'filled', ...
                          'DisplayName', sprintf('Curve 2 (id %d) edge points', pairId(2)));
            h3L = scatter(ax3, leftOut(:, 1), leftOut(:, 2), 22, [1 1 0], 'filled', ...
                          'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                          'DisplayName', sprintf('Left out (not interpolated): %d', size(leftOut, 1)));
            hLit = scatter(ax3, litOut(:, 1), litOut(:, 2), 24, [0 0.7 0], 'filled', ...
                           'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                           'DisplayName', sprintf('Lit, not on curve 1/2: %d', size(litOut, 1)));
            hVec = quiver(ax3, endFrom(:, 1), endFrom(:, 2), endVec(:, 1), endVec(:, 2), 0, ...
                          'Color', [0.55 0 0.8], 'LineWidth', 2, 'MaxHeadSize', 0.5, ...
                          'DisplayName', 'End-point vectors (curve 2 -> curve 1)');

            axis(ax3, 'equal');
            xlim(ax3, [0 imgSize - 1]);
            ylim(ax3, [0 imgSize - 1]);
            set(ax3, 'YDir', 'reverse');
            set_pixel_axes(ax3, imgSize);
            title(ax3, sprintf('View %d: linear interpolation between curve %d and curve %d (%d steps)', ...
                  PARAMS.VIEW_ID, pairId(1), pairId(2), PARAMS.INTERP_STEPS));
            legend(ax3, [h31, h32, h3L, hLit, hVec], 'Location', 'southoutside', 'Orientation', 'horizontal');
            hold(ax3, 'off');
        end

        % longest of the two end vectors -> [a; b]
        [vLen, longIdx] = max(sqrt(sum(endVec.^2, 2)));
        vec = endVec(longIdx, :)';                 % [a; b]
        a = vec(1);
        b = vec(2);

        % rotation matrix from [a; b]. [a b; -b a] alone is a rotation scaled by
        % |v|, so divide by |v|. R * [a; b] = [|v|; 0] (rotates v onto the +x axis).
        Rot = [a b; -b a] / vLen;
        fprintf('Longest end vector: %s end, [a; b] = [%.4f; %.4f], |v| = %.4f\n', ...
                end_name(longIdx), a, b, vLen);
        fprintf('Rotation matrix = [a b; -b a] / |v|:\n');
        disp(Rot);
        fprintf('R*R'' = I check: %.2e, det(R) = %.4f, R*v = [%.4f; %.4f]\n', ...
                norm(Rot * Rot' - eye(2)), det(Rot), Rot * vec);

        % ==================================================================
        % Figure 4: same as Figure 3 after translating + rotating.
        % Translate so the curve 2 end point of the longest vector sits at the
        % origin, then rotate by Rot: that vector now lies along the +x axis.
        % ==================================================================
        origin = endFrom(longIdx, :);
        % All points of a set are rotated in ONE matrix product:
        %   [new x ... ]   = Rot * [old x ... ]   (2 x N)
        %   [new y ... ]           [old y ... ]
        xform = @(P) rotate_points(Rot, P, origin);
        Ar = xform(A);
        Br = xform(B);
        endFromR = xform(endFrom);
        endToR = xform(endTo);
        endVecR = endToR - endFromR;
        litOutR = zeros(0, 2);
        if ~isempty(litOut)
            litOutR = xform(litOut(:, 1:2));
        end
        leftOutR = zeros(0, 2);
        if ~isempty(leftOut)
            leftOutR = xform(leftOut);
        end

        % yMin / yMax span BOTH curves: the lowest y of any c1 or c2 point and
        % the highest y of any c1 or c2 point. Non c1/c2 points at or beyond
        % these are automatically "outside region" (orange). A remaining point
        % may still lack a c1 or c2 point above/below it (the curves can cover
        % different y ranges); the NaN neighbor then makes the cross-product
        % test classify it as outside. For the remaining points, a thin
        % light-blue dotted horizontal line is drawn at their y.
        yMin = min(min(Ar(:, 2)), min(Br(:, 2)));
        yMax = max(max(Ar(:, 2)), max(Br(:, 2)));
        isOutside = litOutR(:, 2) <= yMin | litOutR(:, 2) >= yMax;
        outsideR = litOutR(isOutside, :);
        remainR = litOutR(~isOutside, :);
        fprintf('Non c1/c2 points: %d outside region (y outside [%.2f, %.2f]), %d remaining\n', ...
                size(outsideR, 1), yMin, yMax, size(remainR, 1));

        % Fixed quad vertices (end points of c1 and c2), used for every green point.
        % The rung with the higher mean y is "above", the other "below".
        if mean([Ar(1, 2), Br(1, 2)]) >= mean([Ar(end, 2), Br(end, 2)])
            iTop = 1;  iBot = size(Ar, 1);
        else
            iTop = size(Ar, 1);  iBot = 1;
        end
        iTopB = iTop * (iTop == 1) + size(Br, 1) * (iTop ~= 1);
        iBotB = iBot * (iBot == 1) + size(Br, 1) * (iBot ~= 1);
        c1Above = Ar(iTop, :);   c1Below = Ar(iBot, :);
        c2Above = Br(iTopB, :);  c2Below = Br(iBotB, :);
        quadV = [c1Above; c1Below; c2Above; c2Below];

        if PARAMS.SHOW_FIGURES == 1
            fig4 = figure('Name', sprintf('2D interpolation, rotated - view %d - curve pair (%d, %d)', PARAMS.VIEW_ID, pairId(1), pairId(2)), ...
                          'NumberTitle', 'off');
            ax4 = axes(fig4);
            hold(ax4, 'on');

            plot(ax4, [Ar(rung, 1), Br(rung, 1)]', [Ar(rung, 2), Br(rung, 2)]', '-', ...
                 'Color', [0.85 0.85 0.85], 'LineWidth', 0.5, 'HandleVisibility', 'off');
            for k = 2:numel(tVals) - 1
                t = tVals(k);
                P = (1 - t) * Ar + t * Br;
                scatter(ax4, P(:, 1), P(:, 2), 8, (1 - t) * [1 0 0] + t * [0 0.3 1], 'filled', ...
                        'HandleVisibility', 'off');
            end
            % yellow highlight under the 4 quad vertices (drawn first = halo)
            hQuad4 = scatter(ax4, quadV(:, 1), quadV(:, 2), 130, [1 0.9 0], 'filled', ...
                             'MarkerEdgeColor', 'k', 'LineWidth', 0.75, ...
                             'DisplayName', 'Quad vertices (c1/c2 end points)');
            h41 = scatter(ax4, Ar(:, 1), Ar(:, 2), 22, [1 0 0], 'filled',...
                          'DisplayName', sprintf('Curve 1 (id %d) edge points', pairId(1)));
            h42 = scatter(ax4, Br(:, 1), Br(:, 2), 22, [0 0.3 1], 'filled', ...
                          'DisplayName', sprintf('Curve 2 (id %d) edge points', pairId(2)));
            h4L = scatter(ax4, leftOutR(:, 1), leftOutR(:, 2), 22, [1 1 0], 'filled', ...
                          'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                          'DisplayName', sprintf('Left out (not interpolated): %d', size(leftOutR, 1)));

            for k = 1:size(remainR, 1)
                yline(ax4, remainR(k, 2), ':', 'Color', [0.55 0.8 1], 'LineWidth', 0.5, ...
                      'HandleVisibility', 'off');
            end
            hLit4 = scatter(ax4, remainR(:, 1), remainR(:, 2), 24, [0 0.7 0], 'filled', ...
                            'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                            'DisplayName', sprintf('Lit, not on curve 1/2: %d', size(remainR, 1)));
            hOut4 = scatter(ax4, outsideR(:, 1), outsideR(:, 2), 24, [1 0.55 0], 'filled', ...
                            'MarkerEdgeColor', 'k', 'LineWidth', 0.5, ...
                            'DisplayName', sprintf('Outside region: %d', size(outsideR, 1)));
            xline(ax4, 0, '-', 'Color', [0.4 0.4 0.4], 'HandleVisibility', 'off');
            yline(ax4, 0, '-', 'Color', [0.4 0.4 0.4], 'HandleVisibility', 'off');

            axis(ax4, 'equal');
            set(ax4, 'YDir', 'normal', 'Box', 'on', 'XGrid', 'off', 'YGrid', 'off');
            xlabel(ax4, 'x (px, rotated)');
            ylabel(ax4, 'y (px, rotated)');
            title(ax4, sprintf('View %d: rotated so the longest end vector (%s end) lies on +x from the origin', ...
                  PARAMS.VIEW_ID, end_name(longIdx)));
            legend(ax4, [h41, h42, h4L, hQuad4, hLit4, hOut4], 'Location', 'southoutside', 'Orientation', 'horizontal');
            hold(ax4, 'off');
        end
        % ==================================================================
        % One figure per remaining green point (the ones with a dotted line):
        % the green point + the FIXED quad vertices: the end points of c1 and
        % c2 (same for every green point), i.e. 5 points total. The start rung
        % (c1 start, c2 start) and the finish rung (c1 end, c2 end) correspond,
        % so the rung with the higher mean y gives "above", the other "below".
        % ==================================================================
        isWithin = false(size(remainR, 1), 1);   % per green point: true = within region
        for k = 1:size(remainR, 1)
            g = remainR(k, :);

            % Cross-product vectors, P = green point. The points are 2D, so they
            % are lifted to z = 0 and each d is a 3-vector [0 0 dz]; the sign of
            % dz says which side of the first edge the green point is on (NaN if a
            % point is missing). Pc = above, P̄c (P with a bar) = below the green
            % point's y, matching the figure labels.
            %   d1 = (Pc2  - Pc1)  x (P - Pc1)
            %   d2 = (Pc1  - P̄c1) x (P - P̄c1)
            %   d3 = (P̄c1 - P̄c2) x (P - P̄c2)
            %   d4 = (P̄c2 - Pc2)  x (P - Pc2)
            d1 = cross_xy(c2Above - c1Above, g - c1Above);
            d2 = cross_xy(c1Above - c1Below, g - c1Below);
            d3 = cross_xy(c1Below - c2Below, g - c2Below);
            d4 = cross_xy(c2Below - c2Above, g - c2Above);

            % Classify the green point: all four d point the same way along z
            % (all into the page or all out of the page) -> within the region;
            % any mismatch -> outside. A zero dz (collinear) or NaN dz (a missing
            % Pc / P̄c point) is not a definite direction, so it counts as a mismatch.
            dz = [d1(3), d2(3), d3(3), d4(3)];
            isWithin(k) = all(dz > 0) || all(dz < 0);
            if isWithin(k)
                if dz(1) > 0, zDir = 'out of the page (+z)'; else, zDir = 'into the page (-z)'; end
                clsLabel = sprintf('WITHIN region (all 4 %s)', zDir);
            else
                clsLabel = 'OUTSIDE region (d1-d4 do not all share one z direction)';
            end
            % fprintf('  -> %s\n', clsLabel);   % silenced: WITHIN/OUTSIDE terminal output
        end

        fprintf('Green points: %d within region, %d outside region (of %d)\n', ...
                nnz(isWithin), nnz(~isWithin), numel(isWithin));
        fprintf('After transform: longest vector [%.4f; %.4f] starts at the origin\n', endVecR(longIdx, :));

        resNotOnPair(r) = size(litOutR, 1);
        resAutoOutside(r) = size(outsideR, 1);
        resGreen(r) = numel(isWithin);
        resWithin(r) = nnz(isWithin);
        resArea(r) = sum_strip_area(A, B);
        resOutside(r) = nnz(~isWithin);
        resStatus(r) = "ok";
    end
end
end

% ---- summary over all surfaces ----
results = table(resView, resName, resCurve1, resCurve2, resNotOnPair, resAutoOutside, ...
                resGreen, resWithin, resOutside, resStatus, resArea, ...
                'VariableNames', {'view', 'surface', 'curve1', 'curve2', 'notOnPair', 'autoOutside', ...
                                  'green', 'within', 'greenOutside', 'status', 'regionArea'});
fprintf('\n===== Summary: %d surfaces x %d views =====\n', nSurf, nView);
disp(results);
fprintf('%d processed, %d skipped; %d green points within region in total\n', ...
        nnz(resStatus == "ok"), nnz(resStatus ~= "ok"), sum(resWithin, 'omitnan'));

% ---- save for Occlusion_2D_filter.m ----
% results columns used there: surface, view, green (points tested), within, status ("ok" = valid view)
if ~isempty(PARAMS.RESULTS_FILE)
    plyDir = PARAMS.PLY_DIR;
    save(PARAMS.RESULTS_FILE, 'results', 'plyDir');
    fprintf('Saved results table to %s\n', PARAMS.RESULTS_FILE);
end

function Q = rotate_points(Rot, P, origin)
%ROTATE_POINTS Translate N x 2 matrix dimension of points so origin is at (0,0), then rotate all
% of them at once: [X; Y] = Rot * [x; y], with x, y stacked as a 2 x N matrix.
XY = [P(:, 1)' - origin(1); P(:, 2)' - origin(2)];   % 2 x N  ([x; y])
Q = (Rot * XY)';                                      % back to N x 2
end

function c = cross_xy(u, v)
%CROSS_XY Cross product of two 2D vectors (1 x 2 each) lifted to z = 0, as a
% 1 x 3 vector [0 0 u_x*v_y - u_y*v_x].
c = cross([u(1:2), 0], [v(1:2), 0]);
end

function [pAbove, pBelow] = nearest_above_below(P, y0)
%NEAREST_ABOVE_BELOW Rows of P (N x 2) closest in y to y0 with y > y0 / y < y0.
% [NaN NaN] if the curve has no point on that side.
pAbove = [NaN NaN];
pBelow = [NaN NaN];
d = P(:, 2) - y0;
iA = find(d > 0);
iB = find(d < 0);
if ~isempty(iA)
    [~, m] = min(d(iA));
    pAbove = P(iA(m), :);
end
if ~isempty(iB)
    [~, m] = max(d(iB));
    pBelow = P(iB(m), :);
end
end

function s = end_name(idx)
%END_NAME Label for row idx of the end-point vectors (1 = start, 2 = finish).
names = {'start', 'finish'};
s = names{idx};
end

function set_pixel_axes(ax, imgSize)
%SET_PIXEL_AXES Labeled x / y pixel axes with ticks (no grid lines).
set(ax, 'Box', 'on', 'XGrid', 'off', 'YGrid', 'off', ...
        'XTick', 0:100:imgSize - 1, 'YTick', 0:100:imgSize - 1);
xlabel(ax, 'x (px)');
ylabel(ax, 'y (px)');
end

function P = order_curve_points(P)
%ORDER_CURVE_POINTS Drop consecutive duplicate points (several 3D samples can
% share one detected 2D edge point), keeping the sample order along the curve.
if size(P, 1) < 2
    return;
end
keep = [true; any(abs(diff(P, 1, 1)) > 1e-9, 2)];
P = P(keep, :);
end

function [L1, L2] = read_loft_pairs(curve1, curve2, isReverse, divd)
%READ_LOFT_PAIRS The point pairs of a lofted surface, from the pipeline's own
% lofting function util/loft_surface.m (called by loft.m with divd = 30).
% loft_surface builds the mesh rung by rung: for each of its divd pairs,
% divd+1 vertices [curve 1 point, divd-1 in-between points, curve 2 partner],
% so of its divd*(divd+1) vertices
%   L1(i, :) = vertex (i-1)*(divd+1) + 1   (loft point i on curve 1)
%   L2(i, :) = vertex i*(divd+1)           (its partner on curve 2; for a
%                                           _reverse surface already flipped)
% (The saved .ply cannot be used for this: writeSurfaceMesh merges duplicate
% vertices -- e.g. curves sharing an end point -- which breaks the rung layout.)
% Returns empty L1 / L2 if the vertex layout is not divd*(divd+1).
V = loft_surface(curve1, curve2, isReverse, divd);
L1 = [];
L2 = [];
if size(V, 1) ~= divd * (divd + 1)
    return;
end
L1 = V(1:divd + 1:end, :);
L2 = V(divd + 1:divd + 1:end, :);
end

function [A, B, leftA, leftB] = loft_pairs_2d(L1, L2, gtPts, gtCurveId, gtIds, ptIdx, edgePts)
%LOFT_PAIRS_2D 2D point pairs of a curve pair in one view, from the loft
% pairs L1(i) <-> L2(i) (3D, from read_loft_pairs).
% Each loft point is mapped to its nearest GT 3D sample on the same curve
% (gtIds = [GT curve id of curve 1, of curve 2]). Pair i is used only if both
% of its GT samples are visible in this view (appear in ptIdx with a 2D edge point).
% A, B (k x 2):   2D points of the used pairs, in loft order (A(j) <-> B(j))
% leftA, leftB:   visible 2D points of curve 1 / 2 that are in no used pair
%                 because their partner is hidden -> left out
[near1, own1, vis1, xy1] = loft_side(L1, gtIds(1), gtPts, gtCurveId, ptIdx, edgePts);
[near2, own2, vis2, xy2] = loft_side(L2, gtIds(2), gtPts, gtCurveId, ptIdx, edgePts);

used = vis1(near1) & vis2(near2);            % per loft pair: both ends visible
i1 = near1(used);
i2 = near2(used);
% several loft points can map to the same GT sample: drop repeated pairs
keep = true(size(i1));
keep(2:end) = diff(i1) ~= 0 | diff(i2) ~= 0;
i1 = i1(keep);
i2 = i2(keep);
A = xy1(i1, :);
B = xy2(i2, :);

% a visible GT sample is left out when it is in no used pair AND the loft
% pair it belongs to (nearest loft point) is not used, i.e. its partner is hidden
out1 = vis1 & ~ismember((1:numel(vis1))', i1) & ~used(own1);
out2 = vis2 & ~ismember((1:numel(vis2))', i2) & ~used(own2);
leftA = xy1(out1, :);
leftB = xy2(out2, :);
end

function [near, own, vis, xy] = loft_side(L, gid, gtPts, gtCurveId, ptIdx, edgePts)
%LOFT_SIDE For one curve: GT samples g of GT curve gid,
%   near(i) = GT sample (index into g) nearest to loft point L(i)
%   own(j)  = loft point nearest to GT sample j
%   vis(j)  = GT sample j has a 2D edge point in this view, xy(j, :) = that point
g = find(gtCurveId == gid);
G = gtPts(g, :);
d2 = sum(L.^2, 2) + sum(G.^2, 2)' - 2 * (L * G');   % nLoft x nGT
[~, near] = min(d2, [], 2);
[~, own] = min(d2, [], 1);
own = own(:);
[vis, loc] = ismember(g, ptIdx);
xy = nan(numel(g), 2);
xy(vis, :) = edgePts(loc(vis), 1:2);
end

function f = arclength_fractions(P)
%ARCLENGTH_FRACTIONS Normalized cumulative arc length (0..1) at each polyline vertex.
s = [0; cumsum(sqrt(sum(diff(P, 1, 1).^2, 2)))];
if s(end) < 1e-12
    f = linspace(0, 1, size(P, 1))';
else
    f = s / s(end);
end
end

function Q = sample_polyline_at(P, f)
%SAMPLE_POLYLINE_AT Points on polyline P at normalized arc-length positions f.
s = [0; cumsum(sqrt(sum(diff(P, 1, 1).^2, 2)))];
if s(end) < 1e-12
    Q = repmat(P(1, :), numel(f), 1);
    return;
end
sq = f(:) * s(end);
Q = [interp1(s, P(:, 1), sq, 'linear'), interp1(s, P(:, 2), sq, 'linear')];
end

function [V, F] = read_obj_mesh(path)
%READ_OBJ_MESH Minimal Wavefront .obj reader (vertices + polygon faces -> triangles).
lines = splitlines(string(fileread(path)));

vLines = extractAfter(lines(startsWith(lines, "v ")), 2);
V = sscanf(strjoin(vLines, newline), '%f', [3 Inf])';

fLines = extractAfter(lines(startsWith(lines, "f ")), 2);
fLines = regexprep(fLines, '/\S*', '');          % drop /vt/vn
isTri = all(cellfun(@(c) numel(strsplit(strtrim(c))) == 3, cellstr(fLines(1:min(end, 50)))));
if isTri
    F = sscanf(strjoin(fLines, newline), '%d', [3 Inf])';
else
    F = zeros(0, 3);
    for i = 1:numel(fLines)
        idx = sscanf(char(fLines(i)), '%d')';
        for k = 2:numel(idx) - 1                  % fan-triangulate
            F(end + 1, :) = [idx(1), idx(k), idx(k + 1)]; %#ok<AGROW>
        end
    end
end
F(F < 0) = F(F < 0) + size(V, 1) + 1;            % negative = relative index
end

function a = sum_strip_area(A, B)
%SUM_STRIP_AREA Area of the region between two paired, ordered polylines A and B (N x 2).
% Sum of the absolute areas of the two triangles of every rung strip, so a
% twisted / self-intersecting strip never cancels itself out.
tri = @(P, Q, R) 0.5 * abs((Q(:,1)-P(:,1)).*(R(:,2)-P(:,2)) - (Q(:,2)-P(:,2)).*(R(:,1)-P(:,1)));
k = 1:size(A, 1) - 1;
a = sum(tri(A(k,:), A(k+1,:), B(k,:)) + tri(A(k+1,:), B(k+1,:), B(k,:)));
end
