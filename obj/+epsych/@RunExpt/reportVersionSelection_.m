function reportVersionSelection_(self)
% reportVersionSelection_(self)
% Say so when the EPsych this window runs is not the version chosen for the
% next MATLAB start (epsych.VersionManager).
%
% Expected for the rest of the MATLAB session after a choice made with "At Next
% MATLAB Start", which takes effect only then. Otherwise it means the choice was
% not followed -- startup.m names a root (epsych_startup('C:\...')), or does
% not call epsych_startup at all -- and the operator is about to run code they
% did not choose. Either way the session's data records the code that actually
% ran (EPsychInfo.meta), so this is a notice, never a refusal.
%
% Never throws: it is called while the window is being built.
arguments
    self
end

try
    info = epsych.VersionManager.running();
    sel  = epsych.VersionManager.selection();
catch ME
    vprintf(2, 1, ME);
    return
end

if isempty(sel)
    if ~info.IsManaged, return, end
    msg = sprintf(['Running EPsych "%s"; the checkout it was chosen from (%s) is ' ...
        'what the next MATLAB start runs.'], info.Ref, info.Home);
else
    % A choice made in another checkout on this machine is that checkout's.
    if ~localSame(sel.Home, info.Home), return, end
    if localSame(sel.Folder, info.Root), return, end
    if info.IsManaged
        running = sprintf('EPsych "%s"', info.Ref);
    else
        running = sprintf('this checkout (%s)', info.Root);
    end
    msg = sprintf('Running %s; EPsych "%s" is chosen for the next MATLAB start.', ...
        running, sel.Ref);
end

vprintf(1, '%s', msg);
self.setStatus(msg, ['To run it now, choose it again in View > EPsych Version... and ' ...
    'press Switch Now, or restart MATLAB.']);
end

% -------------------------------------------------------------------------
function tf = localSame(a, b)
a = char(a);
b = char(b);
if ispc
    a = strrep(a, '/', filesep);
    b = strrep(b, '/', filesep);
end
a = regexprep(a, '[\\/]+$', '');
b = regexprep(b, '[\\/]+$', '');
if ispc, tf = strcmpi(a, b); else, tf = strcmp(a, b); end
end
