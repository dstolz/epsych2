classdef VersionManager
    % epsych.VersionManager
    % Choose the EPsych version -- a release tag, a branch, or a commit -- that
    % the next MATLAB start runs, each from a checkout of its own.
    %
    % A chosen version is never checked out over this checkout. It gets its own
    % folder, a detached "git worktree" of this repository beside it
    % (<checkout>-versions/<ref>_<commit12>, or preference
    % EPsych/VersionsFolder), with its submodules checked out as worktrees of
    % this checkout's own submodule repositories at the commits the version
    % pins -- so no network is needed for anything already fetched, and the
    % stimulus and logging code are the version's own, not this checkout's.
    %
    % The choice takes effect at the NEXT MATLAB START, never mid-session:
    % MATLAB keeps class definitions in memory, so a session that changed trees
    % under itself would run a mixture of both. It is recorded in preference
    % EPsych/RunVersion, and this checkout's epsych_startup, called with no
    % arguments the way startup.m calls it, hands over to the chosen version's
    % own epsych_startup (see epsych_startVersion).
    %
    % ONE CHOICE PER CHECKOUT. Preferences are per MATLAB release, not per
    % checkout, so two EPsych checkouts on one machine share that preference.
    % Its top-level fields are the choice made most recently, by whichever
    % checkout made it (its Home); the choices of the other checkouts ride
    % along in its Others field. Every operation here reads and changes only
    % the record of the checkout it is asked about, so one checkout choosing
    % or clearing never discards another's choice.
    %
    % THE FLOOR. Only a commit that contains this file can be chosen
    % (FLOOR_FILE), optionally raised further by MINIMUM_COMMIT. That is what
    % guarantees a way back: every version that can be chosen has this same
    % chooser in its own RunExpt, and the same hand-off in its own
    % epsych_startup. A version from before the floor would strand the rig on
    % it. The floor is a file, not a commit hash, so it survives a squash or
    % rebase merge of the commit that introduced it.
    %
    % WHAT STAYS WITH THIS CHECKOUT ("home"). Lab data that used to be found
    % relative to the code -- the crash-recovery DATA folder, a paradigm's
    % phase library, the .error_logs folder -- follows the checkout the
    % version was chosen from (EPsychInfo.homeRoot), so switching versions
    % does not scatter a rig's files across copies. The link is a small record
    % (INFO_FILE) in the version worktree's git administrative folder, written
    % when the copy is made, so it never appears as a file in the copy and is
    % deleted with it.
    %
    % CROSS-VERSION CONTRACT. An older version reads what a newer one wrote and
    % the reverse, so these must not change incompatibly; fields may be ADDED:
    %   - preference EPsych/RunVersion: a struct with char fields Folder and
    %     Home (required), Ref and Commit; absent = run the home checkout.
    %     Optional field Others: a cell array of further structs of that same
    %     shape, one per OTHER home checkout (never nested, never one whose
    %     Home is the top-level Home)
    %   - <worktree gitdir>/epsych-version.json with fields Ref, Commit, Home
    %   - epsych_startup(rootdir, showsplash) stays callable, and a call with
    %     an explicit rootdir never hands over
    %
    % Every method here runs git synchronously on the MATLAB thread, which is
    % the thread the trial loop's timer uses: gui.VersionSelector refuses while
    % a session runs, and a script should do the same.
    %
    % Methods (static; the class cannot be constructed):
    %   running            - which version this MATLAB is running, and its home
    %   home               - the home checkout of the running version
    %   homeOf(root)       - the home checkout of any EPsych tree
    %   selection(home)    - this checkout's choice in EPsych/RunVersion, or []
    %   select(ref)        - check out ref (if needed) and choose it
    %   clearSelection(home) - run the home checkout at the next start
    %   resolve(ref)       - commit a tag, branch or commit names, and the
    %                        name it was found under
    %   isSelectable(c)    - whether commits are at or after the floor
    %   relation(a,b)      - "same", "older", "newer" or "diverged"
    %   listTags           - release tags, newest first, with availability
    %   installed          - versions already checked out for this home
    %   folderFor(ref,c)   - where select would put a version
    %   prepare(ref)       - check a version out without choosing it
    %   remove(folder)     - delete an installed copy that holds nothing extra
    %   fetch              - fetch tags and branches from the remote
    %   gitAvailable       - whether git can be run at all
    %
    % Example:
    %   epsych.VersionManager.select("v2.7.0")   % then restart MATLAB
    %   epsych.VersionManager.clearSelection()   % back to this checkout
    %
    % Documentation: documentation/epsych/epsych_VersionManager.md
    % See also: gui.VersionSelector, epsych_startVersion, EPsychInfo.homeRoot

    properties (Constant)
        % A commit is selectable only if its tree holds this file.
        FLOOR_FILE = 'obj/+epsych/@VersionManager/VersionManager.m'

        % Raise the floor further: a full commit hash every selectable version
        % must descend from. Empty = the floor is FLOOR_FILE alone.
        MINIMUM_COMMIT = ''

        PREF_GROUP  = 'EPsych'
        PREF_NAME   = 'RunVersion'
        FOLDER_PREF = 'VersionsFolder'

        % Written into the version worktree's git administrative folder.
        INFO_FILE = 'epsych-version.json'

        FORMAT_VERSION = 1
    end

    methods (Access = private)
        function obj = VersionManager()
        end
    end

    % ===================================================================
    methods (Static)

        function info = running()
            % info = epsych.VersionManager.running()
            % Which EPsych tree this MATLAB is running, and the checkout it
            % belongs to.
            %
            % Returns a struct:
            %   Root      - folder of the running tree (EPsychInfo.root)
            %   Commit    - its commit, '' when git metadata is unavailable
            %   IsManaged - true for a version made by this class
            %   Ref       - the tag/branch/commit it was chosen as ('' if not managed)
            %   Home      - the checkout it was chosen from (Root if not managed)
            root = EPsychInfo.root;
            info = struct('Root', root, 'Commit', '', 'IsManaged', false, ...
                'Ref', '', 'Home', root);

            E = EPsychInfo;
            c = E.chksum;
            if ischar(c), info.Commit = c; end

            rec = epsych.VersionManager.readInfo_(root);
            if ~isempty(rec)
                info.IsManaged = true;
                info.Ref = rec.Ref;
                if isfolder(rec.Home), info.Home = rec.Home; end
            end
        end

        function h = home()
            % h = epsych.VersionManager.home()
            % The home checkout of the running tree.
            info = epsych.VersionManager.running();
            h = info.Home;
        end

        function h = homeOf(root)
            % h = epsych.VersionManager.homeOf(root)
            % The checkout an EPsych tree was chosen from: its recorded home
            % for a version made by this class, otherwise ROOT itself.
            %
            % Never throws and never logs: epsych_startup calls it before the
            % logger is configured, and a data path must not fail over this.
            h = char(root);
            try
                rec = epsych.VersionManager.readInfo_(h);
                if ~isempty(rec) && ~isempty(rec.Home) && isfolder(rec.Home)
                    h = rec.Home;
                end
            catch
            end
        end

        function sel = selection(homeDir)
            % sel = epsych.VersionManager.selection()
            % sel = epsych.VersionManager.selection(homeDir)
            % The version HOMEDIR (default: the running tree's home) chose for
            % the next start (preference EPsych/RunVersion), or [] when that
            % checkout itself will run. A choice another checkout made is
            % that checkout's, and never returned here.
            %
            % Returns a struct with char fields Folder, Home, Ref, Commit.
            arguments
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            sel = [];
            recs = epsych.VersionManager.choices_();
            k = epsych.VersionManager.choiceOf_(recs, homeDir);
            if isempty(k), return; end
            s = recs{k(1)};
            sel = struct( ...
                'Folder', localText(s, 'Folder'), ...
                'Home',   localText(s, 'Home'), ...
                'Ref',    localText(s, 'Ref'), ...
                'Commit', localText(s, 'Commit'));
        end

        function sel = select(ref, options)
            % sel = epsych.VersionManager.select(ref)
            % sel = epsych.VersionManager.select(ref, Commit = c)
            % Check out REF beside the home checkout, if it is not already,
            % and choose it for the next MATLAB start.
            %
            % Parameters:
            %   ref - tag, branch or commit; also the label the choice is
            %         shown and recorded by
            % Options:
            %   Commit - the commit to use, already resolved; a branch moves,
            %            so a caller that has shown the operator a commit
            %            passes it rather than resolving the name again
            %
            % Returns this checkout's record as written to EPsych/RunVersion
            % (without Others). Ref is the name the commit was found under:
            % "origin/<ref>" when resolve took the fetched branch.
            % The choices other checkouts on this machine made are kept.
            % Throws when REF is unknown, below the floor, or cannot be
            % checked out; nothing is chosen then.
            arguments
                ref {mustBeTextScalar, mustBeNonzeroLengthText}
                options.Commit {mustBeTextScalar} = ''
            end

            homeDir = epsych.VersionManager.home();
            ref = strtrim(char(ref));
            commit = char(options.Commit);
            if isempty(commit)
                [commit, ref] = epsych.VersionManager.resolve(ref, homeDir);
            end
            [folder, commit] = epsych.VersionManager.prepare(ref, ...
                Home = homeDir, Commit = commit);

            % A copy reused at the same commit keeps the label it was made
            % under, and running() -- RunExpt's title -- reads that label.
            epsych.VersionManager.relabel_(folder, ref);

            sel = struct( ...
                'Folder', folder, ...
                'Home',   homeDir, ...
                'Ref',    ref, ...
                'Commit', commit, ...
                'SelectedOn', char(datetime('now', 'Format', 'yyyy-MM-dd HH:mm:ss')), ...
                'FormatVersion', epsych.VersionManager.FORMAT_VERSION);

            % This checkout's record goes on top, where a hand-off that reads
            % only the top level finds the choice made last; every other
            % checkout's record is carried along unchanged.
            recs = epsych.VersionManager.choices_();
            mine = epsych.VersionManager.choiceOf_(recs, homeDir);
            recs(mine) = [];
            epsych.VersionManager.writeChoices_([{sel}, recs]);

            vprintf(1, 'EPsych version "%s" (%s) chosen for the next MATLAB start: %s', ...
                sel.Ref, commit(1:min(12, end)), folder);
        end

        function clearSelection(homeDir)
            % epsych.VersionManager.clearSelection()
            % epsych.VersionManager.clearSelection(homeDir)
            % Run HOMEDIR (default: the running tree's home) itself at the
            % next MATLAB start. Only that checkout's choice is removed; one
            % another checkout made stays.
            arguments
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            G = epsych.VersionManager.PREF_GROUP;
            N = epsych.VersionManager.PREF_NAME;
            recs = epsych.VersionManager.choices_();
            if isempty(recs)
                % Not a choice anyone could follow, so nobody's to keep.
                if ispref(G, N), rmpref(G, N); end
                return
            end
            mine = epsych.VersionManager.choiceOf_(recs, homeDir);
            if isempty(mine), return; end
            recs(mine) = [];
            epsych.VersionManager.writeChoices_(recs);
            vprintf(1, 'EPsych version choice cleared: %s runs at the next MATLAB start.', char(homeDir));
        end

        function [commit, name] = resolve(ref, homeDir)
            % commit = epsych.VersionManager.resolve(ref)
            % [commit, name] = epsych.VersionManager.resolve(ref, homeDir)
            % The full commit hash a tag, branch or (abbreviated) commit names.
            % A branch that exists only on the remote is found as origin/<ref>.
            % A local branch that is merely BEHIND origin/<ref> gives way to
            % it: Fetch Versions moves origin/<ref> but never the local branch,
            % so the local one would be a stale commit under the branch's
            % name. A local branch that is ahead or has diverged is kept --
            % it holds commits the remote does not.
            %
            % NAME is what the commit was found under, the label to show and
            % record: "origin/<ref>" when the remote branch was used, else REF.
            %
            % Throws epsych:VersionManager:UnknownRef.
            arguments
                ref {mustBeTextScalar, mustBeNonzeroLengthText}
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end

            ref = strtrim(char(ref));
            epsych.VersionManager.assertRef_(ref);
            name = ref;

            [s, out] = epsych.VersionManager.git_(homeDir, ...
                ['rev-parse --verify --quiet "' ref '^{commit}"']);
            if s == 0 && epsych.VersionManager.isHash_(out)
                [commit, name] = epsych.VersionManager.preferFetchedBranch_(ref, out, homeDir);
                return
            end

            [s, out] = epsych.VersionManager.git_(homeDir, ...
                ['rev-parse --verify --quiet "origin/' ref '^{commit}"']);
            if s == 0 && epsych.VersionManager.isHash_(out)
                commit = out;
                name = ['origin/' ref];
                return
            end

            error('epsych:VersionManager:UnknownRef', ...
                ['No tag, branch or commit named "%s" was found in %s. If it was ' ...
                 'published recently, fetch first.'], ref, char(homeDir));
        end

        function [tf, why] = isSelectable(commits, homeDir)
            % [tf, why] = epsych.VersionManager.isSelectable(commits)
            % [tf, why] = epsych.VersionManager.isSelectable(commits, homeDir)
            % Whether each commit is at or after the floor (see the class help).
            %
            % Parameters:
            %   commits - full commit hashes (char, string, or cellstr)
            % Returns:
            %   tf  - (1,n) logical
            %   why - (1,n) cellstr; '' where tf is true
            arguments
                commits
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end

            commits = cellstr(commits);
            n = numel(commits);
            tf = false(1, n);
            why = repmat({''}, 1, n);
            if n == 0, return; end

            % One process for every commit: git cat-file reads the questions
            % from a file, so a long tag list costs one spawn, not one each.
            tmp = [tempname '.txt'];
            epsych.VersionManager.assertShellSafe_(tmp);
            fid = fopen(tmp, 'w');
            assert(fid >= 3, 'epsych:VersionManager:TempFile', ...
                'Could not write a temporary file: %s', tmp);
            for k = 1:n
                fprintf(fid, '%s:%s\n', commits{k}, epsych.VersionManager.FLOOR_FILE);
            end
            fclose(fid);
            removeTmp = onCleanup(@() localDelete(tmp));

            [s, out] = epsych.VersionManager.git_(homeDir, ...
                ['cat-file --batch-check < "' tmp '"']);
            lines = localLines(out);
            if s ~= 0 || numel(lines) ~= n
                error('epsych:VersionManager:GitFailed', ...
                    'git could not check which versions are available:\n%s', out);
            end

            for k = 1:n
                if endsWith(lines{k}, ' missing') || ~contains(lines{k}, ' blob ')
                    why{k} = ['Predates the version selector: started there, EPsych ' ...
                        'would have no way back to a later version.'];
                else
                    tf(k) = true;
                end
            end

            floorCommit = epsych.VersionManager.MINIMUM_COMMIT;
            if isempty(floorCommit), return; end
            for k = find(tf)
                s = epsych.VersionManager.git_(homeDir, ...
                    ['merge-base --is-ancestor ' floorCommit ' ' commits{k}]);
                if s ~= 0
                    tf(k) = false;
                    if s == 1
                        why{k} = sprintf('Older than the minimum version this build allows (%s).', ...
                            floorCommit(1:min(12, end)));
                    else
                        why{k} = sprintf('The minimum version (%s) is not in this repository; fetch first.', ...
                            floorCommit(1:min(12, end)));
                    end
                end
            end
        end

        function r = relation(a, b, homeDir)
            % r = epsych.VersionManager.relation(a, b)
            % How commit A stands to commit B: "same", "older" (A is an
            % ancestor of B), "newer" (B is an ancestor of A), "diverged", or
            % "unknown" when either is empty or git cannot tell.
            arguments
                a {mustBeTextScalar}
                b {mustBeTextScalar}
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            a = char(a); b = char(b);
            if ~epsych.VersionManager.isHash_(a) || ~epsych.VersionManager.isHash_(b)
                r = "unknown";
                return
            end
            if strcmpi(a, b), r = "same"; return; end
            s1 = epsych.VersionManager.git_(homeDir, ['merge-base --is-ancestor ' a ' ' b]);
            if s1 == 0, r = "older"; return; end
            s2 = epsych.VersionManager.git_(homeDir, ['merge-base --is-ancestor ' b ' ' a]);
            if s2 == 0, r = "newer"; return; end
            if s1 == 1 && s2 == 1
                r = "diverged";
            else
                r = "unknown";
            end
        end

        function T = listTags(homeDir)
            % T = epsych.VersionManager.listTags()
            % T = epsych.VersionManager.listTags(homeDir)
            % Every tag in the repository, newest first.
            %
            % Returns a (1,n) struct array: Name, Commit, Date ('yyyy-mm-dd'),
            % Selectable, Reason (why not, '' when selectable).
            arguments
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end

            T = struct('Name', {}, 'Commit', {}, 'Date', {}, 'Selectable', {}, 'Reason', {});

            % Built by concatenation, not sprintf: the format is full of '%'.
            % %(*objectname) is the commit an annotated tag points at, empty
            % for a lightweight tag, whose own objectname is the commit.
            fmt = '%(refname)%09%(objectname)%09%(*objectname)%09%(creatordate:short)';
            [s, out] = epsych.VersionManager.git_(homeDir, ...
                ['for-each-ref refs/tags --sort=-creatordate "--format=' fmt '"']);
            if s ~= 0
                error('epsych:VersionManager:GitFailed', 'git could not list the tags:\n%s', out);
            end

            lines = localLines(out);
            for k = 1:numel(lines)
                f = strsplit(lines{k}, sprintf('\t'), 'CollapseDelimiters', false);
                if numel(f) < 4 || ~startsWith(f{1}, 'refs/tags/'), continue; end
                commit = f{3};
                if isempty(commit), commit = f{2}; end
                if ~epsych.VersionManager.isHash_(commit), continue; end
                T(end+1) = struct('Name', f{1}(numel('refs/tags/')+1:end), ...
                    'Commit', commit, 'Date', f{4}, 'Selectable', false, 'Reason', '');
            end

            % Output that parsed to nothing means the format did not reach git
            % intact (the shell rewrote a '%'), not that there are no tags;
            % an empty list would say the wrong thing.
            if isempty(T) && ~isempty(lines)
                error('epsych:VersionManager:GitFailed', ...
                    'The tag list git returned could not be read:\n%s', ...
                    strjoin(lines(1:min(3, end)), newline));
            end
            if isempty(T), return; end
            [ok, why] = epsych.VersionManager.isSelectable({T.Commit}, homeDir);
            for k = 1:numel(T)
                T(k).Selectable = ok(k);
                T(k).Reason = why{k};
            end
        end

        function V = installed(homeDir)
            % V = epsych.VersionManager.installed()
            % V = epsych.VersionManager.installed(homeDir)
            % The versions already checked out for this home checkout.
            %
            % Returns a (1,n) struct array: Folder, Ref, Commit, Created.
            arguments
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            homeDir = char(homeDir);

            V = struct('Folder', {}, 'Ref', {}, 'Commit', {}, 'Created', {});

            [s, out] = epsych.VersionManager.git_(homeDir, 'worktree list --porcelain');
            if s ~= 0
                error('epsych:VersionManager:GitFailed', 'git could not list the worktrees:\n%s', out);
            end

            folder = '';
            head = '';
            lines = [localLines(out), {''}];   % a blank line ends the last block
            for k = 1:numel(lines)
                L = lines{k};
                if startsWith(L, 'worktree ')
                    folder = L(numel('worktree ')+1:end);
                    if ispc, folder = strrep(folder, '/', filesep); end
                elseif startsWith(L, 'HEAD ')
                    head = L(numel('HEAD ')+1:end);
                elseif isempty(L) && ~isempty(folder)
                    if ~epsych.VersionManager.samePath_(folder, homeDir) && isfolder(folder)
                        rec = epsych.VersionManager.readInfo_(folder);
                        if ~isempty(rec) && epsych.VersionManager.samePath_(rec.Home, homeDir)
                            V(end+1) = struct('Folder', folder, 'Ref', rec.Ref, ...
                                'Commit', head, 'Created', rec.Created);
                        end
                    end
                    folder = '';
                    head = '';
                end
            end
        end

        function folder = folderFor(ref, commit, homeDir, options)
            % folder = epsych.VersionManager.folderFor(ref, commit)
            % folder = epsych.VersionManager.folderFor(ref, commit, homeDir, Parent = p)
            % Where select/prepare puts a version that is not installed yet:
            % <versions folder>/<ref>_<first 12 of commit>, or just the
            % abbreviated commit when REF is itself a commit. PARENT replaces
            % the versions folder.
            arguments
                ref {mustBeTextScalar}
                commit {mustBeTextScalar}
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
                options.Parent {mustBeTextScalar} = ''
            end
            ref = strtrim(char(ref));
            commit = char(commit);
            short = commit(1:min(12, end));

            if ~isempty(regexp(ref, '^[0-9a-fA-F]{4,64}$', 'once')) && startsWith(commit, lower(ref))
                name = short;
            else
                label = regexprep(ref, '[^A-Za-z0-9._-]+', '-');
                label = label(1:min(40, end));
                name = [label '_' short];
            end
            parent = char(options.Parent);
            if isempty(parent)
                parent = epsych.VersionManager.versionsFolder(homeDir);
            elseif ~localIsAbsolute(parent) || epsych.VersionManager.isUnder_(parent, homeDir)
                % git would resolve a relative path against the checkout.
                error('epsych:VersionManager:BadParent', ...
                    'A version folder must be an absolute path outside %s: %s', char(homeDir), parent);
            end
            folder = fullfile(parent, name);
        end

        function f = versionsFolder(homeDir)
            % f = epsych.VersionManager.versionsFolder()
            % The folder version checkouts go in: preference
            % EPsych/VersionsFolder, else "<home>-versions" beside the home
            % checkout. Never inside the home checkout, whose path setup and
            % searches would otherwise find a second copy of every file.
            arguments
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            homeDir = char(homeDir);
            while ~isempty(homeDir) && any(homeDir(end) == '\/')
                homeDir(end) = [];
            end

            f = '';
            G = epsych.VersionManager.PREF_GROUP;
            P = epsych.VersionManager.FOLDER_PREF;
            if ispref(G, P), f = strtrim(char(getpref(G, P))); end
            if isempty(f), f = [homeDir '-versions']; end

            if ~localIsAbsolute(f)
                error('epsych:VersionManager:RelativeFolder', ...
                    'The versions folder must be an absolute path: %s', f);
            end
            if epsych.VersionManager.isUnder_(f, homeDir)
                error('epsych:VersionManager:FolderInsideCheckout', ...
                    'The versions folder may not be inside the checkout (%s): %s', homeDir, f);
            end
        end

        function [folder, commit] = prepare(ref, options)
            % [folder, commit] = epsych.VersionManager.prepare(ref)
            % [folder, commit] = epsych.VersionManager.prepare(ref, Home = h, Commit = c, Parent = p)
            % Check REF out beside the home checkout without choosing it. An
            % installed copy at the same commit is reused once it is checked
            % to be whole: a missing submodule checkout is put back, and a copy
            % missing its own files is refused (epsych:VersionManager:
            % IncompleteCopy) rather than run half-empty. PARENT puts a new
            % copy somewhere other than the versions folder (a test's temp
            % folder, without repointing the rig's preference).
            %
            % Throws when REF is unknown or below the floor, when a submodule
            % is not initialized in the home checkout, or when git fails; a
            % copy that was started is then removed again.
            arguments
                ref {mustBeTextScalar, mustBeNonzeroLengthText}
                options.Home {mustBeTextScalar} = ''
                options.Commit {mustBeTextScalar} = ''
                options.Parent {mustBeTextScalar} = ''
            end

            homeDir = char(options.Home);
            if isempty(homeDir), homeDir = epsych.VersionManager.home(); end
            ref = strtrim(char(ref));
            epsych.VersionManager.assertRef_(ref);

            commit = char(options.Commit);
            if isempty(commit)
                commit = epsych.VersionManager.resolve(ref, homeDir);
            else
                % A commit handed in is checked, not trusted: it goes on the
                % git command line and into the preference.
                epsych.VersionManager.assertRef_(commit);
                [s, out] = epsych.VersionManager.git_(homeDir, ...
                    ['rev-parse --verify --quiet "' commit '^{commit}"']);
                if s ~= 0 || ~epsych.VersionManager.isHash_(out)
                    error('epsych:VersionManager:UnknownRef', ...
                        'Commit %s is not in %s.', commit, homeDir);
                end
                commit = out;
            end

            [ok, why] = epsych.VersionManager.isSelectable(commit, homeDir);
            if ~ok
                error('epsych:VersionManager:BelowFloor', '"%s" cannot be chosen. %s', ref, why{1});
            end

            have = epsych.VersionManager.installed(homeDir);
            hit = find(strcmpi({have.Commit}, commit), 1);
            if ~isempty(hit)
                folder = have(hit).Folder;
                epsych.VersionManager.ensureComplete_(homeDir, folder);
                vprintf(2, 'EPsych version %s is already checked out: %s', commit(1:12), folder);
                return
            end

            folder = epsych.VersionManager.folderFor(ref, commit, homeDir, Parent = options.Parent);
            if isfolder(folder) || isfile(folder)
                error('epsych:VersionManager:FolderExists', ...
                    ['%s already exists but is not a version of this checkout. Move it ' ...
                     'or remove it, then try again.'], folder);
            end
            parent = fileparts(folder);
            if ~isfolder(parent), mkdir(parent); end

            % A copy deleted by hand stays registered with git, which then
            % refuses to check anything out at that path again ("missing but
            % already registered worktree"). Prune drops only records whose
            % folder is gone, so no existing copy is touched.
            epsych.VersionManager.prune_(homeDir);

            vprintf(1, 'Checking out EPsych "%s" (%s) into %s', ref, commit(1:12), folder);
            [s, out] = epsych.VersionManager.git_(homeDir, ...
                ['worktree add --detach "' folder '" ' commit]);
            if s ~= 0
                error('epsych:VersionManager:GitFailed', ...
                    'git could not check out %s:\n%s', ref, out);
            end

            try
                epsych.VersionManager.writeInfo_(folder, struct( ...
                    'Ref', ref, ...
                    'Commit', commit, ...
                    'Home', homeDir, ...
                    'Created', char(datetime('now', 'Format', 'yyyy-MM-dd HH:mm:ss')), ...
                    'FormatVersion', epsych.VersionManager.FORMAT_VERSION));
                epsych.VersionManager.populateSubmodules_(homeDir, folder);

                assert(isfile(fullfile(folder, 'epsych_startup.m')) && ...
                    isfile(fullfile(folder, strrep(epsych.VersionManager.FLOOR_FILE, '/', filesep))), ...
                    'epsych:VersionManager:Incomplete', ...
                    'The checkout at %s is incomplete.', folder);

                % Report the folder spelled as git lists it (it may resolve a
                % symlink or a short name), so the choice recorded now matches
                % the listing every later comparison reads.
                have = epsych.VersionManager.installed(homeDir);
                hit = find(strcmpi({have.Commit}, commit), 1);
                if ~isempty(hit), folder = have(hit).Folder; end
            catch ME
                % Everything in the folder was put there a moment ago by this
                % call, so forcing the removal cannot discard anyone's work.
                try
                    epsych.VersionManager.removeTree_(homeDir, folder, true);
                catch ME2
                    vprintf(0, 1, 'An incomplete EPsych checkout was left at %s: %s', ...
                        folder, ME2.message);
                end
                rethrow(ME)
            end
        end

        function remove(folder, homeDir)
            % epsych.VersionManager.remove(folder)
            % epsych.VersionManager.remove(folder, homeDir)
            % Delete an installed version's copy.
            %
            % Refused for the version that is running, the one chosen for the
            % next start, and any copy holding a file git does not track --
            % INCLUDING files git ignores, such as logs or a phase saved into
            % the copy: "git worktree remove" deletes ignored files without
            % asking, so they are looked for first. Never forced.
            arguments
                folder {mustBeTextScalar, mustBeNonzeroLengthText}
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            folder = char(folder);
            homeDir = char(homeDir);

            rec = epsych.VersionManager.readInfo_(folder);
            if isempty(rec) || ~epsych.VersionManager.samePath_(rec.Home, homeDir)
                error('epsych:VersionManager:NotAVersion', ...
                    '%s is not an EPsych version made from %s.', folder, homeDir);
            end

            info = epsych.VersionManager.running();
            if epsych.VersionManager.samePath_(info.Root, folder)
                error('epsych:VersionManager:Running', ...
                    'This MATLAB is running %s. Start another version first.', folder);
            end

            sel = epsych.VersionManager.selection(homeDir);
            if ~isempty(sel) && epsych.VersionManager.samePath_(sel.Folder, folder)
                error('epsych:VersionManager:Selected', ...
                    '%s is chosen for the next start. Choose another version first.', folder);
            end

            extra = epsych.VersionManager.extraFiles_(folder);
            if ~isempty(extra)
                shown = extra(1:min(10, end));
                if numel(extra) > numel(shown)
                    shown{end+1} = sprintf('... and %d more', numel(extra) - numel(shown));
                end
                error('epsych:VersionManager:NotClean', ...
                    ['%s holds files that are not part of the version, so it was not ' ...
                     'removed. Move or delete them first:\n  %s'], ...
                    folder, strjoin(shown, sprintf('\n  ')));
            end

            epsych.VersionManager.removeTree_(homeDir, folder, false);
            vprintf(1, 'Removed EPsych version "%s" from %s', rec.Ref, folder);
        end

        function out = fetch(homeDir)
            % out = epsych.VersionManager.fetch()
            % out = epsych.VersionManager.fetch(homeDir)
            % Fetch tags and branches from the remote. Changes no working tree.
            % Never waits for credentials: prompts are turned off for the call.
            arguments
                homeDir {mustBeTextScalar} = epsych.VersionManager.home()
            end
            [s, out] = epsych.VersionManager.gitNoPrompt_(homeDir, 'fetch --tags');
            if s ~= 0
                error('epsych:VersionManager:FetchFailed', 'git fetch failed:\n%s', out);
            end
            vprintf(1, 'Fetched EPsych versions into %s', char(homeDir));
        end

        function c = headOf(folder)
            % c = epsych.VersionManager.headOf(folder)
            % The commit a checkout has checked out, '' when git cannot say.
            [s, out] = epsych.VersionManager.git_(folder, 'rev-parse HEAD');
            c = '';
            if s == 0 && epsych.VersionManager.isHash_(out), c = out; end
        end

        function [tf, why] = gitAvailable()
            % [tf, why] = epsych.VersionManager.gitAvailable()
            % Whether a git executable can be run. Asked once per MATLAB session.
            persistent cached
            if isempty(cached)
                [s, out] = system('git --version');
                cached = s == 0 && startsWith(strtrim(out), 'git version');
            end
            tf = cached;
            why = '';
            if ~tf
                why = ['git could not be run from MATLAB. Install git and make sure it ' ...
                    'is on the system PATH, then restart MATLAB.'];
            end
        end

    end

    % ===================================================================
    methods (Static, Access = private)

        function recs = choices_()
            % Every checkout's choice in preference EPsych/RunVersion, as
            % stored (fields a newer version added survive): the top-level
            % record first, then each of its Others, as a (1,n) cell array of
            % scalar structs without Others. {} when there is no choice.
            recs = {};
            G = epsych.VersionManager.PREF_GROUP;
            N = epsych.VersionManager.PREF_NAME;
            if ~ispref(G, N), return; end
            v = getpref(G, N);
            if ~localIsChoice(v), return; end

            others = {};
            % isfield deliberately (see localText): Others is optional, absent
            % whenever only one checkout has chosen.
            if isfield(v, 'Others')
                others = v.Others;
                v = rmfield(v, 'Others');
            end
            recs = {v};
            if isstruct(others), others = num2cell(others); end
            if ~iscell(others), return; end
            for k = 1:numel(others)
                r = others{k};
                if ~localIsChoice(r), continue; end
                if isfield(r, 'Others'), r = rmfield(r, 'Others'); end
                recs{end+1} = r;
            end
        end

        function k = choiceOf_(recs, homeDir)
            % Indices into RECS (choices_) of the records HOMEDIR made.
            k = [];
            for i = 1:numel(recs)
                if epsych.VersionManager.samePath_(localText(recs{i}, 'Home'), homeDir)
                    k(end+1) = i;
                end
            end
        end

        function writeChoices_(recs)
            % Store RECS (choices_) as preference EPsych/RunVersion: the
            % first is the top level, the rest its Others; none = no pref.
            G = epsych.VersionManager.PREF_GROUP;
            N = epsych.VersionManager.PREF_NAME;
            if isempty(recs)
                if ispref(G, N), rmpref(G, N); end
                return
            end
            v = recs{1};
            if numel(recs) > 1
                v.Others = reshape(recs(2:end), 1, []);
            end
            setpref(G, N, v);
        end

        function [commit, name] = preferFetchedBranch_(ref, commit, homeDir)
            % COMMIT is what git resolved REF to. When that is the local
            % branch REF and origin/REF has moved on from it, the fetched
            % commit is the one REF means now; see resolve.
            name = ref;
            [s, local] = epsych.VersionManager.git_(homeDir, ...
                ['rev-parse --verify --quiet "refs/heads/' ref '^{commit}"']);
            if s ~= 0 || ~strcmpi(local, commit), return; end
            % git prefers a tag to a branch of the same name: then the tag
            % is what was resolved, and a tag does not move.
            s = epsych.VersionManager.git_(homeDir, ...
                ['rev-parse --verify --quiet "refs/tags/' ref '"']);
            if s == 0, return; end
            [s, remote] = epsych.VersionManager.git_(homeDir, ...
                ['rev-parse --verify --quiet "refs/remotes/origin/' ref '^{commit}"']);
            if s ~= 0 || ~epsych.VersionManager.isHash_(remote) || strcmpi(remote, commit)
                return
            end

            s = epsych.VersionManager.git_(homeDir, ...
                ['merge-base --is-ancestor ' commit ' ' remote]);
            if s == 0
                vprintf(1, ['Branch "%s" in %s is behind origin/%s; using origin/%s (%s), ' ...
                    'the latest fetched.'], ref, char(homeDir), ref, ref, remote(1:12));
                commit = remote;
                name = ['origin/' ref];
            else
                vprintf(1, ['Branch "%s" in %s holds commits origin/%s does not; using the ' ...
                    'local branch (%s).'], ref, char(homeDir), ref, commit(1:12));
            end
        end

        function prune_(repo)
            % Forget worktrees whose folder no longer exists, so their paths
            % can be checked out again. Never touches an existing worktree.
            [s, out] = epsych.VersionManager.git_(repo, 'worktree prune');
            if s ~= 0
                vprintf(2, 'git worktree prune failed in %s: %s', char(repo), out);
            end
        end

        function ensureComplete_(homeRepo, folder)
            % Before a copy is reused: its own files must be there, and every
            % submodule checked out. A copy whose removal stopped part way has
            % lost its submodules (removed first) but nothing else, and those
            % are put back. Missing files of the copy itself are refused: they
            % may be an edit, and the copy is not this call's to overwrite.
            need = {'epsych_startup.m', epsych.VersionManager.FLOOR_FILE};
            missing = need(~cellfun(@(f) isfile(fullfile(folder, strrep(f, '/', filesep))), need));
            if ~isempty(missing)
                error('epsych:VersionManager:IncompleteCopy', ...
                    ['The copy of this version at %s is missing %s, so it cannot be used. ' ...
                     'Delete that folder, then choose the version again to check it out ' ...
                     'afresh.'], folder, strjoin(missing, ', '));
            end

            gaps = epsych.VersionManager.unpopulated_(folder);
            if isempty(gaps), return; end
            vprintf(1, 'Restoring the submodules of the copy at %s: %s', folder, strjoin(gaps, ', '));
            try
                epsych.VersionManager.populateSubmodules_(homeRepo, folder);
                gaps = epsych.VersionManager.unpopulated_(folder);
                if ~isempty(gaps)
                    error('epsych:VersionManager:IncompleteCopy', ...
                        '%s still not checked out', strjoin(gaps, ', '));
                end
            catch ME
                error('epsych:VersionManager:IncompleteCopy', ...
                    ['The copy of this version at %s is missing its submodules, and they ' ...
                     'could not be restored (%s). Delete that folder, then choose the ' ...
                     'version again to check it out afresh.'], folder, ME.message);
            end
        end

        function gaps = unpopulated_(folder)
            % Submodules of FOLDER (and of theirs) with no checkout, by path.
            gaps = {};
            [s, out] = epsych.VersionManager.git_(folder, 'submodule status');
            if s ~= 0
                error('epsych:VersionManager:GitFailed', ...
                    'git could not list the submodules of %s:\n%s', folder, out);
            end
            lines = localLines(out);
            for k = 1:numel(lines)
                tok = regexp(lines{k}, '^[ +\-U]?([0-9a-f]{40,64})\s+(\S+)', 'tokens', 'once');
                if isempty(tok), continue; end
                target = fullfile(folder, strrep(tok{2}, '/', filesep));
                if exist(fullfile(target, '.git'), 'file') == 0
                    gaps{end+1} = tok{2};
                elseif isfile(fullfile(target, '.gitmodules'))
                    sub = epsych.VersionManager.unpopulated_(target);
                    if ~isempty(sub)
                        gaps = [gaps, strcat([tok{2} '/'], sub)];
                    end
                end
            end
        end

        function relabel_(folder, ref)
            % Make FOLDER's record carry REF, the name it was last chosen
            % under. Cosmetic -- what running() and RunExpt's title show -- so
            % it never fails a choice.
            try
                s = epsych.VersionManager.readInfoRaw_(folder);
                if isempty(s) || strcmp(localText(s, 'Ref'), ref), return; end
                s.Ref = ref;
                epsych.VersionManager.writeInfo_(folder, s);
            catch ME
                vprintf(2, 'The label of the EPsych copy at %s was not updated: %s', folder, ME.message);
            end
        end

        function [status, out] = git_(folder, args)
            % Run git in FOLDER and return its exit status and trimmed output.
            % ARGS are trusted text built by this class; FOLDER is checked.
            folder = char(folder);
            epsych.VersionManager.assertShellSafe_(folder);
            [status, out] = system(['git -C "' folder '" ' char(args) ' 2>&1']);
            out = strtrim(out);
            vprintf(3, 'git -C "%s" %s -> %d', folder, char(args), status);
        end

        function [status, out] = gitNoPrompt_(folder, args)
            % git_ with credential prompts off, for a call that may go to the
            % network: a prompt nobody can answer would hang MATLAB.
            names = {'GIT_TERMINAL_PROMPT', 'GCM_INTERACTIVE'};
            values = {'0', 'never'};
            old = cell(size(names));
            had = false(size(names));
            for k = 1:numel(names)
                had(k) = isenv(names{k});
                old{k} = getenv(names{k});
                setenv(names{k}, values{k});
            end
            restore = onCleanup(@() localRestoreEnv(names, old, had));
            [status, out] = epsych.VersionManager.git_(folder, args);
        end

        function populateSubmodules_(homeRepo, worktreeDir)
            % Check out every submodule of WORKTREEDIR at the commit it pins,
            % as a worktree of the matching submodule repository in HOMEREPO.
            % Recursive, for a submodule that has submodules of its own. One
            % already checked out is left as it is (only descended into), so
            % this also repairs a copy that lost some of its submodules.
            [s, out] = epsych.VersionManager.git_(worktreeDir, 'submodule status');
            if s ~= 0
                error('epsych:VersionManager:GitFailed', ...
                    'git could not list the submodules of %s:\n%s', worktreeDir, out);
            end

            lines = localLines(out);
            for k = 1:numel(lines)
                tok = regexp(lines{k}, '^[ +\-U]?([0-9a-f]{40,64})\s+(\S+)', 'tokens', 'once');
                if isempty(tok), continue; end
                sha = tok{1};
                relPath = strrep(tok{2}, '/', filesep);

                homeSub = fullfile(homeRepo, relPath);
                if exist(fullfile(homeSub, '.git'), 'file') == 0
                    error('epsych:VersionManager:SubmoduleMissing', ...
                        ['Submodule %s is not checked out in %s, so a version cannot ' ...
                         'be made from it. Run there:\n    git submodule update --init --recursive'], ...
                        tok{2}, homeRepo);
                end

                target = fullfile(worktreeDir, relPath);
                if exist(fullfile(target, '.git'), 'file') ~= 0
                    if isfile(fullfile(target, '.gitmodules'))
                        epsych.VersionManager.populateSubmodules_(homeSub, target);
                    end
                    continue
                end

                s = epsych.VersionManager.git_(homeSub, ['cat-file -e "' sha '^{commit}"']);
                if s ~= 0
                    vprintf(1, 'Fetching %s to get commit %s', tok{2}, sha(1:12));
                    [~, fout] = epsych.VersionManager.gitNoPrompt_(homeSub, 'fetch');
                    s = epsych.VersionManager.git_(homeSub, ['cat-file -e "' sha '^{commit}"']);
                    if s ~= 0
                        error('epsych:VersionManager:SubmoduleCommitMissing', ...
                            'Commit %s of submodule %s could not be found or fetched:\n%s', ...
                            sha, tok{2}, fout);
                    end
                end

                % The same stale registration as in prepare: a copy deleted by
                % hand leaves its submodule checkouts registered here too.
                epsych.VersionManager.prune_(homeSub);
                [s, wout] = epsych.VersionManager.git_(homeSub, ...
                    ['worktree add --detach "' target '" ' sha]);
                if s ~= 0
                    error('epsych:VersionManager:GitFailed', ...
                        'git could not check out submodule %s:\n%s', tok{2}, wout);
                end

                if isfile(fullfile(target, '.gitmodules'))
                    epsych.VersionManager.populateSubmodules_(homeSub, target);
                end
            end
        end

        function removeTree_(homeRepo, folder, force)
            % Remove a worktree made by prepare: submodule worktrees first,
            % since git refuses to remove a worktree that contains populated
            % submodules, then the version itself.
            forceArg = '';
            if force, forceArg = '--force '; end

            [s, out] = epsych.VersionManager.git_(folder, 'submodule status');
            if s == 0
                lines = localLines(out);
                for k = 1:numel(lines)
                    tok = regexp(lines{k}, '^[ +\-U]?([0-9a-f]{40,64})\s+(\S+)', 'tokens', 'once');
                    if isempty(tok), continue; end
                    relPath = strrep(tok{2}, '/', filesep);
                    target = fullfile(folder, relPath);
                    if ~isfile(fullfile(target, '.git')), continue; end   % not populated

                    homeSub = fullfile(homeRepo, relPath);
                    if isfile(fullfile(target, '.gitmodules'))
                        epsych.VersionManager.removeTree_(homeSub, target, force);
                    else
                        [s2, out2] = epsych.VersionManager.git_(homeSub, ...
                            ['worktree remove ' forceArg '"' target '"']);
                        if s2 ~= 0
                            error('epsych:VersionManager:GitFailed', ...
                                'git could not remove submodule %s of %s:\n%s', tok{2}, folder, out2);
                        end
                    end
                    % An unpopulated submodule is an empty folder; a missing
                    % one reads as a deleted file, and git then refuses to
                    % remove the version as modified.
                    if ~isfolder(target), mkdir(target); end
                end
            end

            [s, out] = epsych.VersionManager.git_(homeRepo, ...
                ['worktree remove ' forceArg '"' folder '"']);
            if s ~= 0
                error('epsych:VersionManager:GitFailed', ...
                    'git could not remove %s:\n%s', folder, out);
            end
        end

        function list = extraFiles_(folder)
            % Everything in FOLDER (and its submodules) that is not exactly
            % the checked-out version: modified, untracked, or ignored.
            list = {};
            [s, out] = epsych.VersionManager.git_(folder, ...
                'status --porcelain --ignored --untracked-files=all');
            if s ~= 0
                error('epsych:VersionManager:GitFailed', ...
                    'git could not check %s for extra files:\n%s', folder, out);
            end
            list = localLines(out);

            [s, out] = epsych.VersionManager.git_(folder, 'submodule status');
            if s ~= 0, return; end
            lines = localLines(out);
            for k = 1:numel(lines)
                tok = regexp(lines{k}, '^[ +\-U]?([0-9a-f]{40,64})\s+(\S+)', 'tokens', 'once');
                if isempty(tok), continue; end
                target = fullfile(folder, strrep(tok{2}, '/', filesep));
                if ~isfile(fullfile(target, '.git')), continue; end
                sub = epsych.VersionManager.extraFiles_(target);
                if ~isempty(sub)
                    list = [list, strcat(tok{2}, {': '}, sub)];
                end
            end
        end

        function rec = readInfo_(folder)
            % The record prepare wrote into FOLDER's git administrative
            % folder, or [] when FOLDER is not a version made by this class.
            rec = [];
            s = epsych.VersionManager.readInfoRaw_(folder);
            if isempty(s), return; end
            rec = struct( ...
                'Ref',     localText(s, 'Ref'), ...
                'Commit',  localText(s, 'Commit'), ...
                'Home',    localText(s, 'Home'), ...
                'Created', localText(s, 'Created'));
        end

        function s = readInfoRaw_(folder)
            % FOLDER's record as decoded, every field kept, or [] when there
            % is none or it is not a record.
            s = [];
            gitdir = EPsychInfo.gitDir(folder);
            if isempty(gitdir), return; end
            f = fullfile(gitdir, epsych.VersionManager.INFO_FILE);
            if ~isfile(f), return; end
            try
                fid = fopen(f, 'r', 'n', 'UTF-8');
                if fid < 3, return; end
                txt = fread(fid, [1 Inf], '*char');
                fclose(fid);
                d = jsondecode(txt);
            catch
                return
            end
            % isfield, deliberately: another EPsych version may have written
            % the file, so which fields it has is the question.
            if isstruct(d) && isscalar(d) && isfield(d, 'Home'), s = d; end
        end

        function writeInfo_(folder, rec)
            gitdir = EPsychInfo.gitDir(folder);
            if isempty(gitdir)
                error('epsych:VersionManager:NoGitDir', ...
                    'The new checkout at %s has no git folder.', folder);
            end
            f = fullfile(gitdir, epsych.VersionManager.INFO_FILE);
            % Written beside it and moved into place: relabel_ rewrites the
            % record of a copy in use, and a record lost part way would leave
            % that copy belonging to no checkout.
            tmp = [f '.tmp'];
            % UTF-8 both ways, or a home path with a non-ASCII character
            % would not survive the round trip on a Windows code page.
            fid = fopen(tmp, 'w', 'n', 'UTF-8');
            if fid < 3
                error('epsych:VersionManager:InfoFile', 'Could not write %s', tmp);
            end
            try
                fprintf(fid, '%s', jsonencode(rec, 'PrettyPrint', true));
                fclose(fid);
            catch ME
                if any(fopen('all') == fid), fclose(fid); end
                localDelete(tmp);
                rethrow(ME)
            end
            [ok, msg] = movefile(tmp, f, 'f');
            if ~ok
                localDelete(tmp);
                error('epsych:VersionManager:InfoFile', 'Could not write %s: %s', f, msg);
            end
        end

        function assertRef_(ref)
            % A ref goes on a command line, so only a conservative alphabet is
            % accepted: no leading '-' (an option), no '..' (a range), and
            % nothing a shell would interpret.
            ok = ~isempty(regexp(ref, '^[A-Za-z0-9][A-Za-z0-9._/-]{0,199}$', 'once')) && ...
                ~contains(ref, '..') && ~endsWith(ref, '/') && ~endsWith(ref, '.lock');
            if ~ok
                error('epsych:VersionManager:BadRef', ...
                    ['"%s" is not a tag, branch or commit name this window accepts (letters, ' ...
                     'digits, and . _ / -).'], ref);
            end
        end

        function assertShellSafe_(p)
            % Paths are double-quoted on the command line; these characters
            % would still be interpreted inside the quotes by cmd.exe or sh.
            bad = ['"' '`' '$' '%' char(10) char(13)];
            if any(ismember(char(p), bad))
                error('epsych:VersionManager:UnsafePath', ...
                    'This path contains a character git cannot be given safely here: %s', char(p));
            end
        end

        function tf = isHash_(s)
            tf = ~isempty(regexp(char(s), '^[0-9a-f]{40}([0-9a-f]{24})?$', 'once'));
        end

        function tf = samePath_(a, b)
            a = localNormalise(a);
            b = localNormalise(b);
            if ispc, tf = strcmpi(a, b); else, tf = strcmp(a, b); end
        end

        function tf = isUnder_(p, root)
            % True when P is ROOT or inside it (separator-anchored, so a
            % sibling "<root>-versions" is not inside "<root>").
            p = [localNormalise(p) filesep];
            root = [localNormalise(root) filesep];
            if ispc
                tf = strncmpi(p, root, numel(root));
            else
                tf = strncmp(p, root, numel(root));
            end
        end

    end
end

% =======================================================================
function t = localText(s, name)
% A char field of a decoded struct, '' when absent or not text. isfield is a
% deliberate exception to the toolbox rule: these structs (the preference, the
% version record) may have been written by another EPsych version, so whether
% a field exists is the question being asked, not a defensive check.
t = '';
if isfield(s, name)
    v = s.(name);
    if ischar(v) || (isstring(v) && isscalar(v))
        t = char(v);
    end
end
end

function tf = localIsChoice(v)
% Whether V is one checkout's version choice as preference EPsych/RunVersion
% holds it. isfield deliberately, as in localText: written by any version.
tf = isstruct(v) && isscalar(v) && isfield(v, 'Folder') && isfield(v, 'Home');
end

function lines = localLines(out)
% Non-empty lines of command output, as a (1,n) cellstr.
if isempty(out)
    lines = cell(1, 0);
    return
end
lines = cellstr(splitlines(string(out)))';
lines = lines(~cellfun(@isempty, lines));
end

function p = localNormalise(p)
p = char(p);
if ispc, p = strrep(p, '/', filesep); end
while numel(p) > 1 && p(end) == filesep
    p(end) = [];
end
end

function tf = localIsAbsolute(p)
if ispc
    tf = ~isempty(regexp(p, '^([A-Za-z]:[\\/]|\\\\)', 'once'));
else
    tf = startsWith(p, '/');
end
end

function localDelete(f)
if isfile(f)
    delete(f);
end
end

function localRestoreEnv(names, old, had)
for k = 1:numel(names)
    if had(k)
        setenv(names{k}, old{k});
    else
        unsetenv(names{k});
    end
end
end
