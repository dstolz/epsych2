function OpenVersionSelector(self)
% OpenVersionSelector(self)
% Open the window that chooses the EPsych version the next MATLAB start runs.
%
% Between sessions only: checking a version out, and even listing what is
% available, runs git on the MATLAB thread -- the thread the trial loop's timer
% runs on -- so it would hold up trial dispatch for as long as git takes. The
% window itself refuses as well, so a script cannot get around this one.
%
% RunExpt keeps no handle: the window anchors itself to its figure.
%
% See also: gui.VersionSelector, epsych.VersionManager,
%   documentation/epsych/epsych_VersionManager.md
arguments
    self
end

if self.STATE >= PRGMSTATE.RUNNING
    uialert(self.H.figure1, ...
        ['The EPsych version can be changed only between sessions: it runs git on ' ...
         'the thread the trial loop uses. Stop the session first.'], ...
        'EPsych Version', 'Icon', 'info');
    return
end

% The window is not modal and can outlive an always-on-top main figure, which
% would otherwise cover it.
self.AlwaysOnTop(false);

try
    gui.VersionSelector(RunExpt = self);
catch ME
    vprintf(0, 1, ME);
    uialert(self.H.figure1, ...
        sprintf('The EPsych version window could not be opened:\n\n%s', ME.message), ...
        'EPsych Version', 'Icon', 'error');
end
