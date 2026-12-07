classdef VersionSelector < handle
    % gui.VersionSelector
    % obj = gui.VersionSelector()
    % obj = gui.VersionSelector(RunExpt = rx)
    % Choose the EPsych version -- a release tag, a branch, or a commit -- this
    % rig runs, and switch to it. Opened from RunExpt's View > EPsych
    % Version... and from the Version Info dialog.
    %
    % One row per release tag (newest first), one for this checkout (the
    % default), and one for every other version already checked out. A row
    % that cannot be chosen is greyed: those are versions from before the
    % version selector existed, which would leave the rig no way back (see
    % epsych.VersionManager, "THE FLOOR"). Any other tag, branch or commit can
    % be typed in.
    %
    % Choosing checks the version out into a copy of its own beside this
    % checkout (once; later choices reuse it) and records the choice for every
    % later MATLAB start. "Switch Now" then also switches this MATLAB session
    % (epsych_switchVersion): every window closes, the workspace and class
    % definitions are cleared, and RunExpt reopens on the chosen version --
    % or, if the old version's classes cannot all be unloaded, reopens on the
    % old one and asks for a MATLAB restart, since a session must never run a
    % mixture of two versions. "At Next MATLAB Start" records the choice only.
    % Choosing a version older than the one running asks first, because the
    % files every version shares -- the subject roster above all -- lose
    % fields when an older version saves them.
    %
    % Only between sessions: every action runs git on the MATLAB thread, the
    % thread the trial loop's timer uses. The constructor refuses while
    % epsych.RunExpt is RUNNING or finishing, and so does every action.
    %
    % Properties:
    %   RunExpt - the session window this was opened from, or []
    %   Home    - the checkout versions are made from and listed for
    %   Rows    - one struct per table row (Kind 'home'|'tag'|'installed',
    %             Label, Ref, Commit, Date, Folder, Selectable, Reason)
    %   Figure  - the window
    %
    % Methods:
    %   refresh(obj) - re-read the versions, what is running, and the choice
    %
    % Example:
    %   gui.VersionSelector
    %
    % Documentation: documentation/epsych/epsych_VersionManager.md
    % See also: epsych.VersionManager, epsych.RunExpt.OpenVersionSelector

    properties (SetAccess = private)
        RunExpt = []
        Home (1,:) char = ''
        Rows struct = struct('Kind', {}, 'Label', {}, 'Ref', {}, 'Commit', {}, ...
            'Date', {}, 'Folder', {}, 'Selectable', {}, 'Reason', {})
        Figure = []
    end

    properties (Access = private)
        H (1,1) struct = struct()
        Info_ = []      % epsych.VersionManager.running() at the last refresh
    end

    properties (Constant, Access = private)
        FIGURE_TAG  = 'EPsychVersionSelector'
        APPDATA_KEY = 'gui_VersionSelector'
        TITLE       = 'EPsych Version'
        GREY        = [0.55 0.55 0.55]
    end

    % -------------------------------------------------------------------
    methods

        function obj = VersionSelector(options)
            arguments
                options.RunExpt = []
            end

            if gui.SessionBrowser.sessionIsRunning(options.RunExpt)
                error('gui:VersionSelector:SessionRunning', ...
                    ['The EPsych version can be changed only between sessions: it runs ' ...
                     'git on the thread the trial loop uses.']);
            end

            [ok, why] = epsych.VersionManager.gitAvailable();
            if ~ok
                error('gui:VersionSelector:NoGit', '%s', why);
            end

            % One window. Opening again replaces it, so what it shows is
            % re-read rather than whatever an old window last looked at.
            delete(findall(groot, 'Type', 'figure', 'Tag', gui.VersionSelector.FIGURE_TAG));

            obj.RunExpt = options.RunExpt;
            obj.Home = epsych.VersionManager.home();

            obj.buildUI_();
            try
                obj.refresh();
            catch ME
                delete(obj);
                rethrow(ME)
            end
            obj.Figure.Visible = 'on';
        end

        function delete(obj)
            if ~isempty(obj.Figure) && isvalid(obj.Figure)
                delete(obj.Figure);
            end
        end

        function refresh(obj)
            % refresh(obj)
            % Re-read the versions, what is running, and the choice.
            info = epsych.VersionManager.running();
            sel  = epsych.VersionManager.selection(obj.Home);
            homeCommit = epsych.VersionManager.headOf(obj.Home);
            % A tag list git could not give must not take the rest of the
            % window with it: "This checkout (default)" is the way back.
            try
                tags = epsych.VersionManager.listTags(obj.Home);
            catch ME
                tags = struct([]);
                vprintf(0, 1, ME);
                obj.setStatus_(['Releases could not be listed: ' ME.message]);
            end
            have = epsych.VersionManager.installed(obj.Home);

            % selection() returns only this checkout's choice (another
            % checkout's is that checkout's); it is followed only while its
            % copy exists, otherwise this checkout starts.
            selOurs = ~isempty(sel) && localSame(sel.Home, obj.Home);
            selLive = selOurs && isfile(fullfile(sel.Folder, 'epsych_startup.m'));

            rows = localRow('home', 'This checkout (default)', '', homeCommit, '', obj.Home, true, '');

            claimed = false(1, numel(have));
            for k = 1:numel(tags)
                folder = '';
                i = find(strcmpi({have.Commit}, tags(k).Commit), 1);
                if ~isempty(i)
                    folder = have(i).Folder;
                    claimed(i) = true;
                end
                rows(end+1) = localRow('tag', tags(k).Name, tags(k).Name, tags(k).Commit, ...
                    tags(k).Date, folder, tags(k).Selectable, tags(k).Reason);
            end

            % Copies made from a branch or a commit rather than a tag. Checked
            % against the floor again: MINIMUM_COMMIT may have been raised
            % since the copy was made.
            extra = find(~claimed);
            if ~isempty(extra)
                [ok, why] = epsych.VersionManager.isSelectable({have(extra).Commit}, obj.Home);
                for j = 1:numel(extra)
                    h = have(extra(j));
                    rows(end+1) = localRow('installed', h.Ref, h.Ref, h.Commit, ...
                        localDay(h.Created), h.Folder, ok(j), why{j});
                end
            end

            n = numel(rows);
            C = cell(n, 5);
            isRunning = false(1, n);
            for r = 1:n
                isHome = strcmp(rows(r).Kind, 'home');
                hasCopy = ~isHome && ~isempty(rows(r).Folder);

                isRunning(r) = (isHome && ~info.IsManaged) || ...
                    (hasCopy && localSame(rows(r).Folder, info.Root));
                isNext = (isHome && ~selLive) || ...
                    (hasCopy && selLive && localSame(rows(r).Folder, sel.Folder));

                status = {};
                if isRunning(r), status{end+1} = 'running now'; end
                if isNext, status{end+1} = 'next start'; end
                if hasCopy && ~isRunning(r), status{end+1} = 'copy installed'; end

                available = 'yes';
                if ~rows(r).Selectable, available = 'no'; end

                C(r, :) = {rows(r).Label, localShort(rows(r).Commit), rows(r).Date, ...
                    strjoin(status, ', '), available};
            end

            obj.Rows = rows;
            obj.Info_ = info;

            t = obj.H.table;
            t.Data = C;
            t.Selection = [];
            removeStyle(t);
            grey = find(~[rows.Selectable]);
            if ~isempty(grey)
                addStyle(t, uistyle('FontColor', gui.VersionSelector.GREY), 'row', grey);
            end
            if any(isRunning)
                addStyle(t, uistyle('FontWeight', 'bold'), 'row', find(isRunning));
            end

            % --- what runs now, and what runs next ---
            if info.IsManaged
                nowText = sprintf('EPsych "%s" (%s), from %s', ...
                    info.Ref, localShort(info.Commit), info.Root);
            else
                nowText = sprintf('this checkout (%s), %s', localShort(info.Commit), info.Root);
            end
            obj.H.running.Text = ['Running now: ' nowText];

            if selLive
                nextText = sprintf('EPsych "%s" (%s), from %s', ...
                    sel.Ref, localShort(sel.Commit), sel.Folder);
                switching = ~localSame(sel.Folder, info.Root);
            elseif selOurs
                nextText = sprintf(['this checkout -- the chosen version "%s" is no longer ' ...
                    'at %s'], sel.Ref, sel.Folder);
                switching = info.IsManaged;
            else
                nextText = 'this checkout';
                switching = info.IsManaged;
            end
            if switching
                nextText = [nextText '. Choose it again and Switch Now, or restart MATLAB, to switch.'];
            end
            obj.H.next.Text = ['At the next MATLAB start: ' nextText];

            obj.updateButtons_();
        end

    end

    % -------------------------------------------------------------------
    methods (Access = private)

        function buildUI_(obj)
            fig = uifigure('Name', gui.VersionSelector.TITLE, ...
                'Tag', gui.VersionSelector.FIGURE_TAG, ...
                'Position', [100 100 780 520], ...
                'Visible', 'off');
            obj.Figure = fig;
            % Anchored to its window: called without an output, the object
            % would otherwise be deleted as the constructor returns.
            setappdata(fig, gui.VersionSelector.APPDATA_KEY, obj);
            fig.CloseRequestFcn = @(~,~) delete(obj);

            g = uigridlayout(fig, [7 1]);
            g.RowHeight = {'fit', 'fit', '1x', 'fit', 'fit', 'fit', 'fit'};
            g.RowSpacing = 8;
            g.Padding = [12 12 12 12];

            obj.H.running = uilabel(g, 'Text', '', 'WordWrap', 'on', 'FontWeight', 'bold');
            obj.H.next = uilabel(g, 'Text', '', 'WordWrap', 'on');

            % Not sortable: every index taken from the table is a row of
            % obj.Rows, which only holds while display order is data order.
            obj.H.table = uitable(g, ...
                'ColumnName', {'Version', 'Commit', 'Date', 'Status', 'Available'}, ...
                'ColumnWidth', {190, 110, 90, '1x', 75}, ...
                'RowName', {}, ...
                'SelectionType', 'row', ...
                'Multiselect', 'off', ...
                'SelectionChangedFcn', @(~,~) obj.updateButtons_());

            refGrid = uigridlayout(g, [1 3]);
            refGrid.ColumnWidth = {'fit', '1x', 'fit'};
            refGrid.Padding = [0 0 0 0];
            uilabel(refGrid, 'Text', 'Or name one:');
            obj.H.ref = uieditfield(refGrid, 'text', ...
                'Placeholder', 'tag, branch or commit, e.g. v2.7.0, master, 0ac0841');
            obj.H.useRef = uibutton(refGrid, 'Text', 'Use This Version...', ...
                'ButtonPushedFcn', @(~,~) obj.useRef_());

            btnGrid = uigridlayout(g, [1 5]);
            btnGrid.ColumnWidth = {'fit', 'fit', 'fit', '1x', 90};
            btnGrid.Padding = [0 0 0 0];
            obj.H.use = uibutton(btnGrid, 'Text', 'Use Selected Version...', ...
                'ButtonPushedFcn', @(~,~) obj.useSelected_());
            obj.H.remove = uibutton(btnGrid, 'Text', 'Remove Copy...', ...
                'Tooltip', 'Delete the checked-out copy of the selected version', ...
                'ButtonPushedFcn', @(~,~) obj.remove_());
            obj.H.fetch = uibutton(btnGrid, 'Text', 'Fetch Versions', ...
                'Tooltip', 'Fetch new tags and branches from the remote repository (needs the network)', ...
                'ButtonPushedFcn', @(~,~) obj.fetch_());
            uilabel(btnGrid, 'Text', '');
            obj.H.close = uibutton(btnGrid, 'Text', 'Close', ...
                'ButtonPushedFcn', @(~,~) delete(obj));

            obj.H.status = uilabel(g, 'Text', '', 'WordWrap', 'on');

            uilabel(g, 'WordWrap', 'on', 'FontAngle', 'italic', ...
                'FontColor', [0.40 0.40 0.40], ...
                'Text', ['A chosen version runs from its own copy beside this checkout, which ' ...
                    'is never changed. Switch Now restarts EPsych in this MATLAB session; ' ...
                    'either way the choice holds for every later MATLAB start (startup.m ' ...
                    'calling epsych_startup with no arguments). Versions from before this ' ...
                    'window existed cannot be chosen: they would have no way back. The ' ...
                    'subject roster, protocols, phases and data folders are shared by every ' ...
                    'version, not copied.']);

            movegui(fig, 'center');
        end

        function r = selectedRow_(obj)
            r = [];
            idx = obj.H.table.Selection;
            if isempty(idx) || idx(1) > numel(obj.Rows), return; end
            r = obj.Rows(idx(1));
        end

        function updateButtons_(obj)
            r = obj.selectedRow_();
            obj.H.use.Enable = ~isempty(r) && r.Selectable;
            obj.H.remove.Enable = ~isempty(r) && ~strcmp(r.Kind, 'home') && ~isempty(r.Folder);
            if ~isempty(r) && ~r.Selectable
                obj.setStatus_(r.Reason);
            end
        end

        function useSelected_(obj)
            r = obj.selectedRow_();
            if isempty(r)
                obj.setStatus_('Select a version first.');
                return
            end
            if ~r.Selectable
                obj.alert_(r.Reason, 'info');
                return
            end
            if strcmp(r.Kind, 'home')
                obj.chooseHome_();
            else
                obj.choose_(r.Ref, r.Commit, r.Folder);
            end
        end

        function useRef_(obj)
            if ~obj.mayAct_(), return; end
            ref = strtrim(char(obj.H.ref.Value));
            if isempty(ref)
                obj.setStatus_('Type a tag, branch or commit first.');
                return
            end

            obj.busy_(true, sprintf('Looking up "%s" ...', ref));
            try
                % The name it was found under is what is shown and recorded:
                % "origin/master" when the local master is behind the fetch.
                [commit, ref] = epsych.VersionManager.resolve(ref, obj.Home);
                [ok, why] = epsych.VersionManager.isSelectable(commit, obj.Home);
            catch ME
                obj.busy_(false);
                obj.alert_(ME.message, 'error');
                return
            end
            obj.busy_(false);

            if ~ok
                obj.alert_(sprintf('"%s" (%s) cannot be chosen.\n\n%s', ref, localShort(commit), why{1}), 'info');
                return
            end

            % An existing copy of that commit is reused, wherever it is.
            folder = '';
            hit = find(strcmpi({obj.Rows.Commit}, commit) & ~strcmp({obj.Rows.Kind}, 'home') ...
                & ~cellfun(@isempty, {obj.Rows.Folder}), 1);
            if ~isempty(hit), folder = obj.Rows(hit).Folder; end

            obj.choose_(ref, commit, folder);
        end

        function choose_(obj, ref, commit, folder)
            if ~obj.mayAct_(), return; end
            if isempty(folder)
                folder = epsych.VersionManager.folderFor(ref, commit, obj.Home);
                where = sprintf('It will be checked out into a copy of its own:\n%s', folder);
            else
                where = sprintf('It runs from its copy at:\n%s', folder);
            end
            canSwitch = ~localSame(folder, obj.Info_.Root);

            msg = sprintf(['EPsych "%s" (%s) becomes the version this rig runs.\n\n' ...
                '%s\n\nThis checkout is not changed, and the choice can be changed back ' ...
                'here at any time.'], ref, localShort(commit), where);
            previous = localRawChoice();
            answer = obj.confirm_(msg, commit, canSwitch);
            if isempty(answer), return; end

            obj.busy_(true, sprintf('Checking out EPsych "%s" -- this can take a minute ...', ref));
            try
                sel = epsych.VersionManager.select(ref, Commit = commit);
            catch ME
                obj.busy_(false);
                vprintf(0, 1, ME);
                obj.alert_(ME.message, 'error');
                return
            end
            obj.refreshQuietly_();
            obj.busy_(false);

            if strcmp(answer, 'now')
                obj.switch_(sel.Folder, sprintf('EPsych "%s"', ref), previous);
            elseif canSwitch
                obj.setStatus_(sprintf(['EPsych "%s" will run at the next MATLAB start. Restart ' ...
                    'MATLAB to switch.'], ref));
            else
                obj.setStatus_(sprintf('EPsych "%s" is running now and runs at the next start too.', ref));
            end
        end

        function chooseHome_(obj)
            if ~obj.mayAct_(), return; end
            if ~obj.Info_.IsManaged && isempty(epsych.VersionManager.selection(obj.Home))
                obj.setStatus_('This checkout is running now and runs at the next start too.');
                return
            end
            homeCommit = '';
            if ~isempty(obj.Rows), homeCommit = obj.Rows(1).Commit; end
            canSwitch = obj.Info_.IsManaged;

            msg = sprintf('This checkout (%s) becomes the version this rig runs:\n%s', ...
                localShort(homeCommit), obj.Home);
            previous = localRawChoice();
            answer = obj.confirm_(msg, homeCommit, canSwitch);
            if isempty(answer), return; end

            % Only this checkout's choice: another checkout on this machine
            % keeps the version it chose.
            epsych.VersionManager.clearSelection(obj.Home);
            obj.refreshQuietly_();
            if strcmp(answer, 'now')
                obj.switch_(obj.Home, 'this checkout', previous);
            elseif canSwitch
                obj.setStatus_('This checkout will run at the next MATLAB start. Restart MATLAB to switch.');
            else
                obj.setStatus_('This checkout is running now and runs at the next start too.');
            end
        end

        function switch_(obj, folder, label, previous)
            % Hand over to epsych_switchVersion, which closes this window
            % (and every other) from a timer once this callback has returned.
            obj.setStatus_(sprintf('Switching to %s ...', label));
            try
                epsych_switchVersion(folder, Label = label, PreviousChoice = previous);
            catch ME
                vprintf(0, 1, ME);
                obj.alert_(sprintf(['%s\n\nIt is still chosen for the next MATLAB start; ' ...
                    'restart MATLAB to switch.'], ME.message), 'error');
                obj.setStatus_('');
            end
        end

        function answer = confirm_(obj, msg, commit, canSwitch)
            % Ask before choosing: 'now' (switch this MATLAB session too),
            % 'next' (record the choice only), or '' (cancelled). Warns first
            % when the choice is not a move forward from what is running: an
            % older version saving a shared file drops the fields it does not
            % know.
            icon = 'question';
            rel = "unknown";
            try
                rel = epsych.VersionManager.relation(commit, obj.Info_.Commit, obj.Home);
            catch ME
                vprintf(2, 1, ME);
            end
            if ~(rel == "newer" || rel == "same")
                icon = 'warning';
                switch rel
                    case "older"
                        what = 'older than the one running now';
                    case "diverged"
                        what = 'on a different line of development from the one running now';
                    otherwise
                        what = 'possibly older than the one running now (git could not tell)';
                end
                msg = sprintf(['%s\n\nThis version is %s. Files every version shares are not ' ...
                    'copied: the subject roster, protocols, phases and data folders stay where ' ...
                    'they are. A version older than the one that last saved such a file does ' ...
                    'not know that file''s newest fields, and drops them when it saves it. For ' ...
                    'the subject roster that means the first change made under the older ' ...
                    'version removes those fields for every subject, on every rig that shares ' ...
                    'the roster.'], msg, what);
            end

            if canSwitch
                msg = sprintf(['%s\n\nSwitch Now restarts EPsych in this MATLAB session: ' ...
                    'every figure window closes (a window with unsaved work may ask first), ' ...
                    'the MATLAB workspace is cleared, and RunExpt reopens on the chosen ' ...
                    'version. Subjects in the current session must be added again. At Next ' ...
                    'MATLAB Start changes nothing until MATLAB is restarted.'], msg);
                options = {'Switch Now', 'At Next MATLAB Start', 'Cancel'};
                values = {'now', 'next', ''};
            else
                options = {'Use This Version', 'Cancel'};
                values = {'next', ''};
            end
            default = 1;
            if strcmp(icon, 'warning'), default = numel(options); end

            choice = uiconfirm(obj.Figure, msg, gui.VersionSelector.TITLE, ...
                'Options', options, 'DefaultOption', default, ...
                'CancelOption', numel(options), 'Icon', icon);
            answer = values{strcmp(options, choice)};
        end

        function remove_(obj)
            if ~obj.mayAct_(), return; end
            r = obj.selectedRow_();
            if isempty(r) || strcmp(r.Kind, 'home') || isempty(r.Folder)
                obj.setStatus_('Select a version that has a copy installed.');
                return
            end

            msg = sprintf(['Delete the copy of EPsych "%s" at\n%s?\n\nNothing in this checkout ' ...
                'and none of the lab''s data is touched. A copy holding any file that is not ' ...
                'part of the version -- a log, a saved phase, an edited file -- is left alone, ' ...
                'and those files are listed instead.'], r.Label, r.Folder);
            answer = uiconfirm(obj.Figure, msg, gui.VersionSelector.TITLE, ...
                'Options', {'Remove', 'Cancel'}, ...
                'DefaultOption', 2, 'CancelOption', 2, 'Icon', 'warning');
            if ~strcmp(answer, 'Remove'), return; end

            obj.busy_(true, sprintf('Removing %s ...', r.Folder));
            try
                epsych.VersionManager.remove(r.Folder, obj.Home);
            catch ME
                obj.busy_(false);
                vprintf(0, 1, ME);
                obj.alert_(ME.message, 'error');
                return
            end
            obj.refreshQuietly_();
            obj.busy_(false);
            obj.setStatus_(sprintf('Removed the copy of EPsych "%s".', r.Label));
        end

        function fetch_(obj)
            if ~obj.mayAct_(), return; end
            obj.busy_(true, 'Fetching versions from the remote repository ...');
            try
                epsych.VersionManager.fetch(obj.Home);
            catch ME
                obj.busy_(false);
                vprintf(0, 1, ME);
                obj.alert_(ME.message, 'error');
                return
            end
            obj.refreshQuietly_();
            obj.busy_(false);
            obj.setStatus_('Fetched the latest tags and branches.');
        end

        function refreshQuietly_(obj)
            % After an action has already succeeded: a failed re-read must not
            % be reported as the action failing.
            try
                obj.refresh();
            catch ME
                vprintf(0, 1, ME);
                obj.setStatus_(sprintf('The list could not be re-read: %s', ME.message));
            end
        end

        function tf = mayAct_(obj)
            tf = ~gui.SessionBrowser.sessionIsRunning(obj.RunExpt);
            if ~tf
                obj.alert_(['A session is running. The EPsych version can be changed only ' ...
                    'between sessions.'], 'info');
            end
        end

        function busy_(obj, tf, msg)
            if isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            ctrls = [obj.H.use obj.H.remove obj.H.fetch obj.H.useRef obj.H.ref obj.H.table];
            if tf
                set(ctrls, 'Enable', 'off');
                obj.Figure.Pointer = 'watch';
                obj.setStatus_(msg);
                drawnow
            else
                set(ctrls, 'Enable', 'on');
                obj.Figure.Pointer = 'arrow';
                obj.updateButtons_();
            end
        end

        function setStatus_(obj, msg)
            if isempty(obj.Figure) || ~isvalid(obj.Figure), return; end
            obj.H.status.Text = msg;
        end

        function alert_(obj, msg, icon)
            if isempty(obj.Figure) || ~isvalid(obj.Figure)
                vprintf(0, 1, '%s', msg);
                return
            end
            uialert(obj.Figure, msg, gui.VersionSelector.TITLE, 'Icon', icon);
        end

    end
end

% =======================================================================
function r = localRow(kind, label, ref, commit, date, folder, selectable, reason)
r = struct('Kind', kind, 'Label', label, 'Ref', ref, 'Commit', commit, ...
    'Date', date, 'Folder', folder, 'Selectable', logical(selectable), 'Reason', reason);
end

function v = localRawChoice()
% Preference EPsych/RunVersion exactly as stored, [] when absent: a switch that
% fails puts it back, and selection() would drop any field a newer version
% added to it.
v = [];
if ispref('EPsych', 'RunVersion'), v = getpref('EPsych', 'RunVersion'); end
end

function s = localShort(commit)
commit = char(commit);
s = commit(1:min(12, numel(commit)));
end

function d = localDay(stamp)
% 'yyyy-MM-dd HH:mm:ss' -> 'yyyy-MM-dd'
stamp = char(stamp);
d = stamp(1:min(10, numel(stamp)));
end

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
