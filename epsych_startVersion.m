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

if ~isstruct(sel) || ~isscalar(sel) || ~isfield(sel, 'Folder') || ~isfield(sel, 'Home')
    note = 'Preference EPsych/RunVersion is not a version choice, so it was ignored.';
    return
end

folder = char(sel.Folder);
home   = char(sel.Home);
label  = folder;
if isfield(sel, 'Ref') && ~isempty(sel.Ref), label = char(sel.Ref); end

% Chosen in a different checkout of EPsych on this machine: not ours to follow.
if ~samePath(home, homeRoot), return; end
if samePath(folder, homeRoot), return; end

if ~isfile(fullfile(folder, 'epsych_startup.m'))
    note = sprintf(['The EPsych version chosen to run, "%s", was not found at %s, ' ...
        'so %s was started instead. Choose a version again in RunExpt under ' ...
        'View > EPsych Version....'], label, folder, homeRoot);
    fprintf(2, '\n%s\n', note);
    return
end

fprintf('\nStarting EPsych version "%s" from %s\n', label, folder);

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
    % epsych_startup carries on with this checkout, and its own path setup
    % evicts whatever the failed version had added.
    note = sprintf('EPsych version "%s" failed to start (%s), so %s was started instead.', ...
        label, ME.message, homeRoot);
    fprintf(2, '\n%s\n', note);
end

% Go back to the folder MATLAB stood in -- unless the version started and that
% folder is this checkout or inside it: the current folder outranks the path,
% so this checkout's root-level files would then shadow the version's.
if ~handled || ~isUnder(previous, homeRoot)
    cd(previous);
end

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
