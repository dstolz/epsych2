function epsych_switchVersion(folder, options)
% epsych_switchVersion(folder)
% epsych_switchVersion(folder, Label = 'EPsych "v2.7.0"', PreviousChoice = sel)
% Switch this MATLAB to another EPsych tree without restarting MATLAB, and
% reopen RunExpt on it.
%
% gui.VersionSelector calls this for "Switch Now", after the choice has been
% recorded for the next MATLAB start (epsych.VersionManager.select). It
%   1. closes every figure window, each through its own close request so a
%      window holding unsaved work can ask or refuse, then RunExpt itself,
%      which releases the hardware;
%   2. clears the MATLAB workspace and every class definition, and checks
%      that no class of the running tree is left in memory;
%   3. takes the running tree off the path and runs FOLDER's own
%      epsych_startup, as a MATLAB start would;
%   4. opens RunExpt from FOLDER.
%
% Step 2 is what makes this safe. MATLAB keeps a class definition for as long
% as an instance of it exists, and a class still in memory when the path
% changes keeps its OLD definition: the session would run a mixture of two
% versions and record the new one's commit for it. So if anything of the
% running tree is still loaded after the clear, the path is not touched: the
% running tree is started again, RunExpt reopens on it, and the operator is
% told to restart MATLAB. The choice stays recorded, so that restart runs the
% chosen version.
%
% If FOLDER's epsych_startup fails, the running tree is restored, and so is
% the choice recorded before (PREVIOUSCHOICE), so a version that cannot start
% is not left chosen for the next MATLAB start either.
%
% The work runs from a one-shot timer unless Schedule = false: called from a
% window's callback, the caller's own objects are still on the stack, and
% they are exactly the instances that would keep their classes loaded.
%
% Inputs:
%   folder - root of the EPsych tree to run (a version copy, or the home
%            checkout to go back to it).
% Options:
%   Label          - how the tree is named in messages, e.g.
%                    'EPsych "v2.7.0"' or 'this checkout'; FOLDER when empty.
%   PreviousChoice - preference EPsych/RunVersion as it was before this
%                    choice was recorded; [] for none.
%   Schedule       - true (default): return at once and switch from a timer.
%
% Throws, changing nothing, when FOLDER is not an EPsych checkout, is the tree
% already running, or a session is running. Failures after that point are
% reported in a dialog, since the caller has returned by then.
%
% A plain root-level function on purpose, like epsych_startVersion: once the
% classes are cleared nothing in a package may be called until a tree is on
% the path again, so the orchestration cannot be a class method. For the same
% reason it reaches the preference by its literal name, which is part of the
% cross-version contract (documentation/epsych/epsych_VersionManager.md).
%
% See also: epsych.VersionManager, gui.VersionSelector, epsych_startVersion

arguments
    folder {mustBeTextScalar, mustBeNonzeroLengthText}
    options.Label {mustBeTextScalar} = ''
    options.PreviousChoice = []
    options.Schedule (1,1) logical = true
end

folder = normalisePath(folder);
label = char(options.Label);
if isempty(label), label = folder; end
oldRoot = checkRequest(folder, label);

if options.Schedule
    previous = options.PreviousChoice;
    t = timer('Name', 'EPsychVersionSwitch', ...
        'StartDelay', 0.25, ...
        'ExecutionMode', 'singleShot', ...
        'TimerFcn', @(~, ~) runFromTimer(folder, label, previous), ...
        'StopFcn', @(src, ~) delete(src));
    start(t);
    return
end

switchNow(folder, oldRoot, label, options.PreviousChoice);
end

% =========================================================================
function oldRoot = checkRequest(folder, label)
% The refusals, made before anything is closed. Asked again when the timer
% fires, since a session could have started in between.
if ~isfile(fullfile(folder, 'epsych_startup.m'))
    error('epsych:switchVersion:NotACheckout', 'There is no EPsych checkout at %s.', folder);
end
oldRoot = normalisePath(EPsychInfo.root);
if samePath(folder, oldRoot)
    error('epsych:switchVersion:AlreadyRunning', '%s is already running.', label);
end
if gui.SessionBrowser.sessionIsRunning([])
    error('epsych:switchVersion:SessionRunning', ...
        'The EPsych version cannot change while a session is running. Stop the session first.');
end
end

% -------------------------------------------------------------------------
function runFromTimer(folder, label, previous)
try
    oldRoot = checkRequest(folder, label);
    switchNow(folder, oldRoot, label, previous);
catch ME
    msg = sprintf('EPsych was not switched to %s: %s', label, ME.message);
    fprintf(2, '%s\n', msg);
    tell(msg, 'error');
end
end

% -------------------------------------------------------------------------
function switchNow(folder, oldRoot, label, previousChoice)
here = pwd;
vprintf(1, 'Switching this MATLAB session from %s to %s (%s)', oldRoot, label, folder);

% --- 1. windows ---
stillOpen = closeWindows();
if ~isempty(stillOpen)
    msg = sprintf(['EPsych was not switched to %s, because these windows did not close:\n' ...
        '  %s\n\nClose them, then choose the version again (View > EPsych Version...). ' ...
        'It is still chosen for the next MATLAB start.'], ...
        label, strjoin(stillOpen, sprintf('\n  ')));
    vprintf(0, 1, '%s', msg);
    tell(msg, 'warning');
    return
end
closeRunExpt();

% --- 2. unload the running tree, and check that it really went ---
% No EPsych function may be called from here until a tree is started again:
% vprintf included, since its logger was just cleared with everything else.
held = unloadClasses(oldRoot);
if ~isempty(held)
    startTree(oldRoot);
    settleFolder(here, oldRoot, folder);
    msg = sprintf(['EPsych could not switch to %s in this MATLAB session: these classes ' ...
        'of the running version were still in use and could not be unloaded:\n  %s\n\n' ...
        'The running version was started again, unchanged. Restart MATLAB to run %s; ' ...
        'it is chosen for the next start.'], ...
        label, strjoin(held(1:min(10, end)), sprintf('\n  ')), label);
    vprintf(0, 1, '%s', msg);
    reopenRunExpt();
    tell(msg, 'warning');
    return
end

% --- 3. the chosen tree ---
removeTree(oldRoot);
newCommit = '';
try
    cd(folder);   % the current folder outranks the path: "epsych_startup" is FOLDER's
    epsych_startup(folder, false);
    info = epsych.VersionManager.running();
    if ~samePath(info.Root, folder)
        error('epsych:switchVersion:WrongTree', ...
            'after starting it, MATLAB runs %s instead.', info.Root);
    end
    newCommit = info.Commit;
catch ME
    restoreAfterFailure(folder, oldRoot, here, label, previousChoice, ME);
    return
end
settleFolder(here, folder, oldRoot);

% --- 4. RunExpt ---
short = newCommit(1:min(7, end));
if ~isempty(short), short = [' (' short ')']; end
vprintf(1, 'EPsych switched in this MATLAB session: now running %s%s from %s', ...
    label, short, folder);
rx = reopenRunExpt();
if ~isempty(rx)
    try
        rx.setStatus(sprintf('Switched without restarting MATLAB: now running %s%s.', ...
            label, short), 'It is also what the next MATLAB start runs.');
    catch ME
        vprintf(2, 1, ME);
    end
end
end

% -------------------------------------------------------------------------
function restoreAfterFailure(folder, oldRoot, here, label, previousChoice, ME)
% FOLDER's startup failed part way. Unload what it loaded before the path
% goes back, for the same reason the running tree was unloaded.
fprintf(2, '%s failed to start: %s\n', capitalise(label), ME.message);
held = unloadClasses(folder);
removeTree(folder);
restoreChoice(previousChoice);
if ~isempty(held)
    msg = sprintf(['%s failed to start (%s), and part of it could not be ' ...
        'unloaded again. Restart MATLAB before running a session.'], capitalise(label), ME.message);
    fprintf(2, '%s\n', msg);
    tell(msg, 'error');
    return
end
startTree(oldRoot);
settleFolder(here, oldRoot, folder);
msg = sprintf(['%s failed to start, so the version that was running has been ' ...
    'started again, and the choice for the next MATLAB start is back to what it was.' ...
    '\n\n%s'], capitalise(label), ME.message);
vprintf(0, 1, '%s', msg);
reopenRunExpt();
tell(msg, 'error');
end

% =========================================================================
function stillOpen = closeWindows()
% Close every figure except RunExpt's through its own close request, so a
% window with unsaved work (the Protocol Designer) can ask, or refuse.
% Returns the names of those still open afterwards.
figs = findall(groot, 'Type', 'figure');
for k = 1:numel(figs)
    if ~isvalid(figs(k)) || strcmp(figs(k).Tag, 'RunExpt'), continue; end
    try
        close(figs(k));
    catch ME
        vprintf(1, 1, ME);
    end
end
drawnow;

stillOpen = {};
figs = findall(groot, 'Type', 'figure');
for k = 1:numel(figs)
    if ~isvalid(figs(k)) || strcmp(figs(k).Tag, 'RunExpt'), continue; end
    name = char(figs(k).Name);
    if isempty(name), name = char(figs(k).Tag); end
    if isempty(name), name = '(untitled window)'; end
    stillOpen{end+1} = name;
end
end

% -------------------------------------------------------------------------
function closeRunExpt()
% Delete rather than close: the operator has already confirmed, and deleting
% runs RunExpt's close sequence without its question, releasing the hardware.
% A local function so the handle is gone when it returns -- a deleted handle
% held in a variable still counts as an instance of its class.
figs = findall(groot, 'Type', 'figure', 'Tag', 'RunExpt');
for k = 1:numel(figs)
    rx = figs(k).UserData;
    try
        if isa(rx, 'epsych.RunExpt') && isvalid(rx), delete(rx); end
    catch ME
        vprintf(0, 1, ME);
    end
    if isvalid(figs(k)), delete(figs(k)); end
end
end

% -------------------------------------------------------------------------
function held = unloadClasses(root)
% Clear the workspace and every class definition, then name the classes of
% the tree at ROOT that are still in memory (an instance survived somewhere).
% Must run while ROOT is still on the path, which is how "which" attributes a
% loaded class to it.
%
% The tree's logging package counts as the tree's even when it lives outside
% ROOT -- preference EPsych/GranaryPath, or a sibling folder (setup_granary in
% epsych_startup) -- or a surviving logger would cross the switch unnoticed.
% Its folder is found BEFORE the clear, while the package still answers.
roots = {root};
g = granaryRoot();
if ~isempty(g) && ~isUnder(g, root), roots{end+1} = g; end

ws = warning('off', 'all');   % "clear classes" warns for every class it keeps
evalin('base', 'clear classes');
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

% -------------------------------------------------------------------------
function g = granaryRoot()
% Folder holding the +granary package that answers now; '' when none.
% "which" only: nothing in a package may be called around the clear.
g = '';
w = which('granary.printf');
k = strfind(w, [filesep '+granary' filesep]);
if ~isempty(k), g = w(1:k(1)-1); end
end

% -------------------------------------------------------------------------
function startTree(root)
% Start the tree at ROOT, standing in it so "epsych_startup" is its own.
% A named root never hands over to a chosen version.
cd(root);
epsych_startup(root, false);
end

% -------------------------------------------------------------------------
function settleFolder(previous, activeRoot, otherRoot)
% Go back to the folder the operator was in -- unless it is inside the tree
% that is not running: the current folder outranks the path, so its
% root-level files would shadow the running tree's.
if isUnder(previous, otherRoot) || ~isfolder(previous)
    cd(activeRoot);
else
    cd(previous);
end
end

% -------------------------------------------------------------------------
function rx = reopenRunExpt()
rx = [];
try
    rx = epsych.RunExpt;
catch ME
    vprintf(0, 1, ME);
end
end

% -------------------------------------------------------------------------
function restoreChoice(previous)
try
    if isempty(previous)
        if ispref('EPsych', 'RunVersion'), rmpref('EPsych', 'RunVersion'); end
    else
        setpref('EPsych', 'RunVersion', previous);
    end
catch ME
    fprintf(2, 'The choice for the next MATLAB start could not be restored: %s\n', ME.message);
end
end

% -------------------------------------------------------------------------
function tell(msg, icon)
% Show MSG on the RunExpt window when there is one, else in a dialog.
dlgTitle = 'EPsych Version';
f = findall(groot, 'Type', 'figure', 'Tag', 'RunExpt');
if ~isempty(f) && isvalid(f(1))
    uialert(f(1), msg, dlgTitle, 'Icon', icon);
elseif strcmp(icon, 'error')
    errordlg(msg, dlgTitle);
else
    warndlg(msg, dlgTitle);
end
end

% =========================================================================
function s = capitalise(s)
% 'this checkout' starts a sentence as 'This checkout'.
if ~isempty(s), s(1) = upper(s(1)); end
end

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
p = normalisePath(p);
root = normalisePath(root);
if isempty(p) || isempty(root), tf = false; return; end
if samePath(p, root), tf = true; return; end
prefix = [root filesep];
if ispc
    tf = strncmpi(p, prefix, numel(prefix));
else
    tf = strncmp(p, prefix, numel(prefix));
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
