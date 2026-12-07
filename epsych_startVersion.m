function [handled, subdirs, note] = epsych_startVersion(homeRoot, showsplash)
% [handled, subdirs, note] = epsych_startVersion(homeRoot, showsplash)
% Hand EPsych startup over to the version chosen in RunExpt, if there is one.
%
% Called by epsych_startup when it is started the way a rig starts it (no
% arguments, from startup.m or the prompt). The choice is preference
% EPsych/RunVersion, written by epsych.VersionManager; it names a separate
% checkout of the chosen version. When the choice belongs to HOMEROOT and that
% checkout exists, this removes HOMEROOT from the MATLAB path and runs the
% chosen version's OWN epsych_startup -- so its path setup, logging and
% submodule checks are the version's, not this checkout's.
%
% A separate file from epsych_startup on purpose: inside epsych_startup.m the
% name "epsych_startup" means that file itself, so it could not call another
% checkout's copy by name.
%
% If the chosen version fails to start, whatever it loaded is unloaded again
% and this checkout starts instead; a class of the version that cannot be
% unloaded is named, with an instruction to restart MATLAB. Afterwards MATLAB
% is back in the folder it stood in, unless that folder is inside this
% checkout and was not merely run()'s doing (see the end of the function).
%
% Inputs:
%   homeRoot   - canonical root of the checkout epsych_startup was called in.
%   showsplash - passed on to the chosen version's epsych_startup.
%
% Returns:
%   handled - true when the chosen version started; epsych_startup then stops.
%   subdirs - what the chosen version's epsych_startup returned.
%   note    - why nothing was handed over when that is worth saying, for
%             epsych_startup to log once its logger exists; '' otherwise.
%
% Messages go through fprintf here, not vprintf: no logger is configured yet
% at this point, and it is the chosen version that will configure one.
%
% See also: epsych_startup, epsych.VersionManager, gui.VersionSelector

handled = false;
subdirs = '';
note = '';

try
    if ~ispref('EPsych', 'RunVersion'), return; end
    sel = getpref('EPsych', 'RunVersion');
catch
    return
end

[folder, label, status] = readChoice(sel, homeRoot);
switch status
    case 'invalid'
        note = 'Preference EPsych/RunVersion is not a version choice, so it was ignored.';
        return
    case 'other'
        % Chosen in a different checkout of EPsych on this machine: not ours
        % to follow, and not ours to change either.
        return
end
if samePath(folder, homeRoot), return; end

if ~isfile(fullfile(folder, 'epsych_startup.m'))
    note = sprintf(['The EPsych version chosen to run, "%s", was not found at %s, ' ...
        'so %s was started instead. Choose a version again in RunExpt under ' ...
        'View > EPsych Version....'], label, folder, homeRoot);
    fprintf(2, '\n%s\n', note);
    return
end

fprintf('\nStarting EPsych version "%s" from %s\n', label, folder);

% Asked before anything moves: whether MATLAB's run() is executing this
% checkout's epsych_startup.m (startup.m's run('<home>/epsych_startup.m')).
byRun = startedByRun(pwd, homeRoot);

% Off the path first, so the chosen version finds nothing to evict: nothing of
% this checkout has been loaded yet, and its eviction warning would only alarm.
removeTree(homeRoot);
addpath(folder);

% The current folder outranks the path. Started from startup.m through run(),
% MATLAB stands in this checkout while it runs, and "epsych_startup" would
% then name this checkout's file again -- so stand in the version's folder for
% the call.
previous = cd(folder);

try
    subdirs = epsych_startup(folder, showsplash);
    handled = true;
catch ME
    % What the version loaded before it failed -- its logger singleton, the
    % stimgen log bridge -- would otherwise keep the VERSION's class
    % definitions while this checkout runs: unload it while its folders are
    % still on the path to attribute it, then take them off. epsych_startup
    % then carries on with this checkout.
    % Guarded: this runs during MATLAB startup, and a failure to tidy up must
    % not stop this checkout from starting.
    held = {};
    try
        held = unloadVersion(folder);
        removeTree(folder);
    catch
    end
    if isempty(held)
        note = sprintf('EPsych version "%s" failed to start (%s), so %s was started instead.', ...
            label, ME.message, homeRoot);
    else
        note = sprintf(['EPsych version "%s" failed to start (%s), so %s was started ' ...
            'instead -- but these classes of "%s" were still in use and could not be ' ...
            'unloaded: %s. Restart MATLAB before running a session, or it may run a ' ...
            'mixture of the two versions.'], ...
            label, ME.message, homeRoot, label, strjoin(held(1:min(10, end)), ', '));
    end
    fprintf(2, '\n%s\n', note);
end

% Go back to the folder MATLAB stood in -- unless the version started and that
% folder is this checkout or inside it: the current folder outranks the path,
% so this checkout's root-level files would then shadow the version's.
%
% Under run() that folder is ALWAYS this checkout, because run() cd's into the
% script's folder before running it; staying in the version's folder would
% then leave MATLAB there for good, and relative saves (and RunExpt's DataPath
% fallback to cd) would land inside the copy -- after which
% epsych.VersionManager refuses to remove it as not clean. run() changes back
% to the folder it started from only if the script left the current folder
% where run() put it, so going back here hands that decision to run(), which
% knows the operator's folder; nothing else on the stack does. (When that
% folder was itself inside this checkout, run() returns there, as it would
% have without a hand-off.)
if ~handled || byRun || ~isUnder(previous, homeRoot)
    cd(previous);
end

end

% -------------------------------------------------------------------------
function [folder, label, status] = readChoice(sel, homeRoot)
% Read preference EPsych/RunVersion as whichever EPsych version wrote it.
% STATUS is 'ours' (FOLDER and LABEL are this checkout's choice), 'other'
% (only choices made in other checkouts) or 'invalid'.
%
% One checkout's choice is a struct with text fields Folder and Home (and
% Ref); the choices of other checkouts sharing the preference ride along in
% an optional Others field, a cell array of structs of the same shape. This
% checkout's choice is the first record whose Home is HOMEROOT, wherever it
% sits; a record that does not parse is skipped.
%
% The fields are read inside try rather than tested with isfield -- a
% deliberate exception to the toolbox convention: the value may come from an
% older or newer EPsych, and a value this version cannot read must be ignored,
% never thrown from MATLAB startup. Fields this version does not know are
% ignored.
folder = '';
label = '';
status = 'invalid';
if ~isstruct(sel) || isempty(sel), return; end

recs = num2cell(reshape(sel, 1, []));
for k = 1:numel(sel)
    try
        others = sel(k).Others;
    catch
        continue   % no Others: a one-checkout choice
    end
    if isstruct(others), others = num2cell(others); end
    if iscell(others), recs = [recs, reshape(others, 1, [])]; end
end

for k = 1:numel(recs)
    r = recs{k};
    if ~isstruct(r) || ~isscalar(r), continue; end
    try
        f = r.Folder;
        h = r.Home;
    catch
        continue
    end
    if ~isText(f) || ~isText(h) || isempty(char(f)), continue; end
    status = 'other';
    if ~samePath(char(h), homeRoot), continue; end

    folder = char(f);
    label = folder;
    try
        ref = r.Ref;
        if isText(ref) && ~isempty(char(ref)), label = char(ref); end
    catch
        % No Ref: name the version by its folder.
    end
    status = 'ours';
    return
end
end

function tf = isText(x)
tf = (ischar(x) && (isrow(x) || isempty(x))) || (isstring(x) && isscalar(x) && ~ismissing(x));
end

% -------------------------------------------------------------------------
function tf = startedByRun(current, homeRoot)
% True when MATLAB's own run() is executing this checkout's epsych_startup.m:
% run() is on the stack and has put MATLAB in this checkout's root, which is
% where it puts it to run a script that lives there. (A script of this
% checkout calling run() never gets here: epsych_startup does not hand over
% to code inside the checkout.)
tf = false;
if ~samePath(current, homeRoot), return; end
st = dbstack('-completenames');
for k = 1:numel(st)
    if strcmp(st(k).name, 'run') && isUnder(st(k).file, matlabroot)
        tf = true;
        return
    end
end
end

% -------------------------------------------------------------------------
function held = unloadVersion(folder)
% Clear every class definition, then name the classes of the version at
% FOLDER still in memory (an instance survived somewhere). Must run while
% FOLDER is still on the path, which is how "which" attributes a loaded class
% to it. The same check epsych_switchVersion makes; local rather than shared,
% because the copy at FOLDER, not this checkout, is on the path when it runs,
% and a version older than a shared file would not have it.
%
% The version's logging package counts as the version's even when it lives
% outside FOLDER (preference EPsych/GranaryPath, or a sibling folder: see
% setup_granary in epsych_startup). Found before the clear.
roots = {folder};
g = granaryRoot();
if ~isempty(g) && ~isUnder(g, folder), roots{end+1} = g; end

ws = warning('off', 'all');   % "clear classes" warns for every class it keeps
clearClassDefinitions();
warning(ws);

[~, ~, loaded] = inmem;
held = {};
for k = 1:numel(loaded)
    w = which(loaded{k});
    if any(cellfun(@(r) isUnder(w, r), roots))
        held{end+1} = loaded{k};
    end
end
end

function clearClassDefinitions()
% "clear classes" clears class definitions and functions MATLAB-wide, but
% variables only in the workspace it runs in -- this one, which holds none.
% So this runs during MATLAB startup without touching the base workspace:
% startup.m's own variables (it runs in the base workspace, and so does a
% bare epsych_startup typed at the prompt) survive the failed hand-off. A
% base variable that does hold an instance of the version keeps its class
% loaded, and is then reported as held rather than destroyed. Persistent
% variables everywhere are cleared, as by any "clear classes".
clear classes
end

function g = granaryRoot()
% Folder holding the +granary package that answers now; '' when none.
g = '';
w = which('granary.printf');
k = strfind(w, [filesep '+granary' filesep]);
if ~isempty(k), g = w(1:k(1)-1); end
end

% -------------------------------------------------------------------------
function p = normalisePath(p)
p = char(p);
if ispc, p = strrep(p, '/', filesep); end
while numel(p) > 1 && p(end) == filesep
    p(end) = [];
end
end

function tf = samePath(a, b)
a = normalisePath(a);
b = normalisePath(b);
if ispc, tf = strcmpi(a, b); else, tf = strcmp(a, b); end
end

function tf = isUnder(p, root)
% True when P is ROOT or inside it (separator-anchored, so a sibling
% "<root>-versions" folder is not inside "<root>").
prefix = [normalisePath(root) filesep];
if ispc
    tf = strncmpi([normalisePath(p) filesep], prefix, numel(prefix));
else
    tf = strncmp([normalisePath(p) filesep], prefix, numel(prefix));
end
end

function removeTree(root)
% Remove ROOT and every path entry below it.
entries = strsplit(path, pathsep);
entries = entries(~cellfun(@isempty, entries));
under = cellfun(@(e) isUnder(e, root), entries);
if ~any(under), return; end
ws = warning('off', 'MATLAB:rmpath:DirNotFound');
rmpath(strjoin(entries(under), pathsep));
warning(ws);
end
