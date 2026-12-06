function smoke_test_version_manager()
% smoke_test_version_manager()
% epsych.VersionManager over this repository: the floor, a real checkout of
% HEAD (with its submodules) into a temporary folder, the link back to this
% checkout, the listing, removal refusing a copy that holds an IGNORED file,
% the startup hand-off's guards -- including that a script inside this
% checkout never hands over to a chosen version -- and Switch Now's refusals.
%
% Needs git on the PATH, this checkout's submodules initialized, HEAD
% committed with epsych.VersionManager in it (a commit without it is below the
% floor by definition), and history back to a commit without it (not a
% depth-1 clone, whose only commit is its own root). What it cannot prove from inside one MATLAB is the
% positive hand-off -- a fresh MATLAB starting the chosen version -- and a
% Switch Now that goes ahead (it closes every window and clears the
% workspace, this test's included), which are checked by hand: see
% documentation/epsych/epsych_VersionManager.md.
%
% The version copies go in a temporary folder passed as Parent, never through
% preference EPsych/VersionsFolder. EPsych/RunVersion is set only for the few
% statements that need it and put back straight after, since a MATLAB that
% dies mid-test runs no onCleanup and would be left choosing a temp copy.
%
%   matlab -batch "run('C:\src\epsych2\tmp\smoke_test_version_manager.m')"
%
% See also: epsych.VersionManager, gui.VersionSelector, epsych_startVersion,
%           epsych_switchVersion

here = fileparts(mfilename('fullpath'));
REPO = fileparts(here);
run(fullfile(REPO, 'epsych_startup.m'));
REPO = EPsychInfo.root;   % canonical spelling, as the class reports it

fprintf('\n=== epsych.VersionManager Smoke Test ===\n\n');

VM = 'epsych.VersionManager';
G = 'EPsych';
savedChoice = localGetPref(G, 'RunVersion');
restoreChoice = onCleanup(@() localSetPref(G, 'RunVersion', savedChoice));

scratch = fullfile(tempdir, sprintf('epsych_version_smoke_%d', feature('getpid')));
if isfolder(scratch), rmdir(scratch, 's'); end
mkdir(scratch);
% The spelling git will report back: no 8.3 short names, no symlinked /var.
scratch = char(java.io.File(scratch).getCanonicalPath());
cleanScratch = onCleanup(@() localCleanup(REPO, scratch));

failures = {};
folder = '';
head = '';
rootCommit = '';

% ===== A. the running tree ===============================================
try
    assert(epsych.VersionManager.gitAvailable(), 'git is not available');
    info = epsych.VersionManager.running();
    assert(localSame(info.Root, REPO), 'running().Root is "%s"', info.Root);
    assert(~info.IsManaged, 'this checkout reports itself as a chosen version');
    assert(localSame(info.Home, REPO), 'running().Home is "%s"', info.Home);
    assert(localSame(epsych.VersionManager.homeOf(REPO), REPO), 'homeOf(REPO) is not REPO');
    assert(localSame(EPsychInfo.homeRoot, REPO), 'EPsychInfo.homeRoot is not REPO');
    fprintf('PASS: A. running tree is this checkout\n');
catch ME
    failures{end+1} = sprintf('A. running tree: %s', ME.message);
    fprintf('FAIL: A. %s\n', ME.message);
end

% ===== B. resolve, floor, relation =======================================
try
    head = epsych.VersionManager.headOf(REPO);
    assert(~isempty(head), 'HEAD could not be read');
    assert(strcmp(epsych.VersionManager.resolve('HEAD', REPO), head), 'resolve(HEAD) ~= HEAD');

    [s, out] = system(sprintf('git -C "%s" rev-list --max-parents=0 HEAD', REPO));
    assert(s == 0, 'rev-list failed: %s', out);
    lines = splitlines(strtrim(out));
    rootCommit = char(lines{end});

    [tf, why] = epsych.VersionManager.isSelectable({head, rootCommit}, REPO);
    assert(tf(1), 'HEAD is below the floor (is VersionManager committed?): %s', why{1});
    assert(~tf(2) && ~isempty(why{2}), 'the root commit was accepted above the floor');

    assert(epsych.VersionManager.relation(head, head, REPO) == "same", 'relation same');
    assert(epsych.VersionManager.relation(rootCommit, head, REPO) == "older", 'relation older');
    assert(epsych.VersionManager.relation(head, rootCommit, REPO) == "newer", 'relation newer');

    localExpectError(@() epsych.VersionManager.resolve('--upload-pack=x', REPO), ...
        'epsych:VersionManager:BadRef');
    localExpectError(@() epsych.VersionManager.resolve('a..b', REPO), ...
        'epsych:VersionManager:BadRef');
    localExpectError(@() epsych.VersionManager.resolve('no-such-ref-zz9', REPO), ...
        'epsych:VersionManager:UnknownRef');
    localExpectError(@() epsych.VersionManager.prepare(rootCommit, Home = REPO, Parent = scratch), ...
        'epsych:VersionManager:BelowFloor');

    T = epsych.VersionManager.listTags(REPO);
    assert(isstruct(T), 'listTags did not return a struct');
    fprintf('PASS: B. resolve, floor and relation (%d tag(s) listed)\n', numel(T));
catch ME
    failures{end+1} = sprintf('B. resolve/floor: %s', ME.message);
    fprintf('FAIL: B. %s\n', ME.message);
end

% ===== C. naming and the versions folder =================================
try
    c40 = repmat('a', 1, 40);
    f = epsych.VersionManager.folderFor('v2.6.4', c40, REPO, Parent = scratch);
    assert(endsWith(f, [filesep 'v2.6.4_aaaaaaaaaaaa']), 'folderFor(tag) gave "%s"', f);
    f = epsych.VersionManager.folderFor('abc1234', ['abc1234' repmat('0', 1, 33)], REPO, Parent = scratch);
    assert(endsWith(f, 'abc123400000'), 'folderFor(commit) gave "%s"', f);
    localExpectError(@() epsych.VersionManager.folderFor('x', c40, REPO, ...
        Parent = fullfile(REPO, 'zz')), 'epsych:VersionManager:BadParent');
    vf = epsych.VersionManager.versionsFolder(REPO);
    assert(~startsWith(lower([vf filesep]), lower([REPO filesep])), ...
        'the default versions folder is inside the checkout: %s', vf);
    fprintf('PASS: C. folder naming\n');
catch ME
    failures{end+1} = sprintf('C. naming: %s', ME.message);
    fprintf('FAIL: C. %s\n', ME.message);
end

% ===== D. a real checkout, with submodules ===============================
try
    assert(~isempty(head), 'needs B');
    [folder, commit] = epsych.VersionManager.prepare('HEAD', Home = REPO, Parent = scratch);
    assert(strcmp(commit, head), 'prepared %s, expected %s', commit, head);
    assert(isfolder(folder) && localUnder(folder, scratch), 'the copy is not under the scratch folder: %s', folder);
    assert(isfile(fullfile(folder, 'epsych_startup.m')), 'the copy has no epsych_startup.m');
    assert(localSame(epsych.VersionManager.homeOf(folder), REPO), 'homeOf(copy) is not REPO');

    for sub = {'obj/stimgen', 'obj/granary'}
        p = fullfile(folder, strrep(sub{1}, '/', filesep));
        assert(isfile(fullfile(p, '.git')), '%s was not checked out in the copy', sub{1});
        [s, pinned] = system(sprintf('git -C "%s" rev-parse HEAD:%s', REPO, sub{1}));
        assert(s == 0, 'could not read the pinned commit of %s', sub{1});
        assert(strcmp(epsych.VersionManager.headOf(p), strtrim(pinned)), ...
            '%s in the copy is not at the commit HEAD pins', sub{1});
    end

    V = epsych.VersionManager.installed(REPO);
    hit = arrayfun(@(v) localSame(v.Folder, folder), V);
    assert(nnz(hit) == 1, 'installed() does not list the copy exactly once');
    assert(strcmp(V(hit).Commit, head), 'installed() reports the wrong commit');

    again = epsych.VersionManager.prepare('HEAD', Home = REPO, Parent = scratch);
    assert(localSame(again, folder), 'a second prepare made another copy: %s', again);
    fprintf('PASS: D. checkout of HEAD with submodules at %s\n', folder);
catch ME
    failures{end+1} = sprintf('D. checkout: %s', ME.message);
    fprintf('FAIL: D. %s\n', ME.message);
end

% ===== E. removal refuses a copy holding an ignored file ================
try
    assert(~isempty(folder) && isfolder(folder), 'needs D');
    logDir = fullfile(folder, '.error_logs');
    if ~isfolder(logDir), mkdir(logDir); end
    stray = fullfile(logDir, 'error_log_smoke_test.txt');   % matched by .error_logs/.gitignore
    fid = fopen(stray, 'w'); fprintf(fid, 'keep me'); fclose(fid);

    localExpectError(@() epsych.VersionManager.remove(folder, REPO), 'epsych:VersionManager:NotClean');
    assert(isfile(stray), 'a refused removal still deleted the ignored file');
    assert(isfolder(folder), 'a refused removal still deleted the copy');
    delete(stray);
    fprintf('PASS: E. an ignored file blocks removal and survives\n');
catch ME
    failures{end+1} = sprintf('E. removal guard: %s', ME.message);
    fprintf('FAIL: E. %s\n', ME.message);
end

% ===== F. the choice, and the hand-off's guards ==========================
try
    assert(~isempty(folder) && isfolder(folder), 'needs D');
    choice = struct('Folder', folder, 'Home', REPO, 'Ref', 'HEAD', 'Commit', head);

    setpref(G, 'RunVersion', choice);
    try
        sel = epsych.VersionManager.selection();
        assert(~isempty(sel) && localSame(sel.Folder, folder), 'selection() did not read the choice');
        localExpectError(@() epsych.VersionManager.remove(folder, REPO), 'epsych:VersionManager:Selected');

        % A script inside this checkout must get this checkout, never the
        % chosen version: run() makes it a bare call.
        evalc('run(fullfile(REPO, ''epsych_startup.m''))');
        assert(localSame(EPsychInfo.root, REPO), 'a script inside the checkout was handed over');
        assert(~localOnPath(folder), 'the chosen copy is on the path after a script''s startup');
    catch inner
        localSetPref(G, 'RunVersion', savedChoice);
        rethrow(inner)
    end
    localSetPref(G, 'RunVersion', savedChoice);

    % The hand-off's refusals, which change nothing on the path.
    setpref(G, 'RunVersion', struct('Folder', folder, 'Home', fullfile(scratch, 'elsewhere'), 'Ref', 'x', 'Commit', head));
    [h1, ~, n1] = epsych_startVersion(REPO, false);
    setpref(G, 'RunVersion', struct('Folder', fullfile(scratch, 'gone'), 'Home', REPO, 'Ref', 'x', 'Commit', head));
    [h2, ~, n2] = epsych_startVersion(REPO, false);
    setpref(G, 'RunVersion', 'not a struct');
    [h3, ~, n3] = epsych_startVersion(REPO, false);
    localSetPref(G, 'RunVersion', savedChoice);

    assert(~h1 && isempty(n1), 'a choice made in another checkout was followed');
    assert(~h2 && ~isempty(n2), 'a missing copy was not reported');
    assert(~h3 && ~isempty(n3), 'a malformed choice was not reported');
    assert(localSame(EPsychInfo.root, REPO) && localOnPath(REPO), 'a refused hand-off changed the path');

    epsych.VersionManager.clearSelection();
    assert(isempty(epsych.VersionManager.selection()), 'clearSelection left a choice');
    localSetPref(G, 'RunVersion', savedChoice);
    fprintf('PASS: F. the choice and the hand-off guards\n');
catch ME
    localSetPref(G, 'RunVersion', savedChoice);
    failures{end+1} = sprintf('F. choice/hand-off: %s', ME.message);
    fprintf('FAIL: F. %s\n', ME.message);
end

% ===== G. removal of a clean copy ========================================
try
    assert(~isempty(folder) && isfolder(folder), 'needs D');
    epsych.VersionManager.remove(folder, REPO);
    assert(~isfolder(folder), 'the copy is still on disk');
    V = epsych.VersionManager.installed(REPO);
    assert(~any(arrayfun(@(v) localSame(v.Folder, folder), V)), 'installed() still lists the copy');
    [~, out] = system(sprintf('git -C "%s" worktree list', fullfile(REPO, 'obj', 'stimgen')));
    assert(~contains(out, folder), 'the stimgen worktree of the copy was left registered');
    fprintf('PASS: G. a clean copy is removed with its submodules\n');
catch ME
    failures{end+1} = sprintf('G. removal: %s', ME.message);
    fprintf('FAIL: G. %s\n', ME.message);
end

% ===== H. Switch Now's refusals ==========================================
% Only the refusals: a switch that went ahead would close every window and
% clear the workspace, this test's included. Each refusal throws before the
% timer that would do the switch is created, which is checked too -- and a
% timer that was created anyway is stopped before it can fire.
try
    notACheckout = fullfile(scratch, 'not-a-checkout');
    mkdir(notACheckout);
    localExpectError(@() epsych_switchVersion(notACheckout), 'epsych:switchVersion:NotACheckout');
    localNoSwitchTimer();
    localExpectError(@() epsych_switchVersion(REPO), 'epsych:switchVersion:AlreadyRunning');
    localNoSwitchTimer();
    fprintf('PASS: H. Switch Now refuses a non-checkout and the running tree\n');
catch ME
    localNoSwitchTimer();
    failures{end+1} = sprintf('H. switch refusals: %s', ME.message);
    fprintf('FAIL: H. %s\n', ME.message);
end

fprintf('\n');
if isempty(failures)
    fprintf('All epsych.VersionManager checks passed.\n');
else
    fprintf('%d check group(s) failed:\n', numel(failures));
    fprintf('  %s\n', failures{:});
    error('smoke_test_version_manager:Failed', '%d check group(s) failed.', numel(failures));
end
end

% =========================================================================
function localExpectError(fcn, id)
try
    fcn();
catch ME
    assert(strcmp(ME.identifier, id), 'expected error %s, got %s: %s', id, ME.identifier, ME.message);
    return
end
error('smoke_test_version_manager:NoError', 'expected error %s, got none', id);
end

function localNoSwitchTimer()
% A switch timer left behind would close every window and clear the
% workspace in 0.25 s: stop it first, then fail.
t = timerfindall('Name', 'EPsychVersionSwitch');
if isempty(t), return; end
stop(t);
delete(t);
error('smoke_test_version_manager:SwitchScheduled', ...
    'epsych_switchVersion scheduled a switch it should have refused');
end

function v = localGetPref(group, name)
v = [];
if ispref(group, name), v = {getpref(group, name)}; end
end

function localSetPref(group, name, v)
% v is {} / [] for "absent", else {value}.
if isempty(v)
    if ispref(group, name), rmpref(group, name); end
else
    setpref(group, name, v{1});
end
end

function localCleanup(repo, scratch)
% Best effort: remove any copy left under SCRATCH properly, so this checkout
% and its submodules are not left with worktrees registered in a temp folder.
try
    V = epsych.VersionManager.installed(repo);
    for k = 1:numel(V)
        if localUnder(V(k).Folder, scratch)
            try
                epsych.VersionManager.remove(V(k).Folder, repo);
            catch ME
                fprintf('cleanup: %s\n', ME.message);
            end
        end
    end
catch ME
    fprintf('cleanup: %s\n', ME.message);
end
if isfolder(scratch)
    try
        rmdir(scratch, 's');
    catch
    end
end
system(sprintf('git -C "%s" worktree prune', repo));
system(sprintf('git -C "%s" worktree prune', fullfile(repo, 'obj', 'stimgen')));
system(sprintf('git -C "%s" worktree prune', fullfile(repo, 'obj', 'granary')));
end

function tf = localSame(a, b)
a = regexprep(char(a), '[\\/]+$', '');
b = regexprep(char(b), '[\\/]+$', '');
if ispc
    tf = strcmpi(strrep(a, '/', '\'), strrep(b, '/', '\'));
else
    tf = strcmp(a, b);
end
end

function tf = localUnder(p, root)
p = [regexprep(char(p), '[\\/]+$', '') filesep];
root = [regexprep(char(root), '[\\/]+$', '') filesep];
if ispc, tf = strncmpi(p, root, numel(root)); else, tf = strncmp(p, root, numel(root)); end
end

function tf = localOnPath(folder)
entries = strsplit(path, pathsep);
tf = any(cellfun(@(e) localSame(e, folder), entries));
end
