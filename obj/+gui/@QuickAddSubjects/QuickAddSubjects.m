classdef QuickAddSubjects < handle
    % gui.QuickAddSubjects
    % gui.QuickAddSubjects.open(runExpt)
    % The quick way to put a project's subjects into a session: a project
    % dropdown and a table of that project's active members, nothing else.
    %
    % This is the everyday half of gui.SubjectManager. The manager is where the
    % roster is MAINTAINED -- projects, memberships, session settings, protocol
    % versions -- and it is a large window to open just to add the animal that
    % runs next. This dialog opens on the project the manager was last left on
    % (the same ep_RunExpt_Subjects/LastProject preference, so the two always
    % agree), lists its active members, and commits the ticked ones through the
    % same engine call the manager uses, epsych.SubjectRoster.assignToSession.
    % Every rule -- box assignment, protocol memory, the session settings a
    % membership carries, the all-or-nothing refusals -- therefore belongs to
    % the engine, and this class has none of its own.
    %
    % By default it REPLACES the session's subject list, as the manager's "Add
    % Checked to Session" does: what is ticked is the answer to "who is
    % running", and a leftover animal would keep dispatching trials in its
    % box. The "Keep subjects already in the session" checkbox turns that into
    % an APPEND for adding one more animal; subjects already in the session are
    % then listed greyed, with the box they are in, and cannot be ticked. The
    % checkbox is cleared at every open, so replacing stays the default rather
    % than whatever the last visit left behind.
    %
    % Unlike the manager it does not read the protocol files. The manager's
    % Version column costs one file read per protocol per repaint; this table
    % shows only the protocol's file name, which is what keeps it instant.
    %
    % Opening it fast is the whole point, so the window is built ONCE per
    % session window and hidden rather than deleted when it is closed or after
    % a commit: the next open only re-reads the roster (and only when the file
    % changed on disk) and repaints the table. It goes with the session window
    % that opened it.
    %
    % Use: tick one or more subjects (double-click one to tick it and commit
    % at once), optionally type a box (blank = the lowest free box), then Add
    % or Enter. Tick "Keep subjects already in the session" first to add
    % rather than replace. Escape closes.
    %
    % Properties:
    %   Roster  - epsych.SubjectRoster being shown
    %   RunExpt - epsych.RunExpt subjects are committed into, or []
    %   Append  - true to add to the session's subjects, false (default) to
    %             replace them; the dialog's checkbox
    %   H       - struct of graphics handles
    %
    % Methods:
    %   gui.QuickAddSubjects.open(runExpt) - show the dialog, building it once
    %   show(obj)                 - refresh from the roster and bring forward
    %   hide(obj)                 - put the window away for the next open
    %   addToSession(obj, ids)    - commit ids (default: the ticked rows)
    %   selectProject(obj, key)   - switch project by ProjectID or Name
    %   setChecked(obj, names)    - tick rows by subject Name or SubjectID
    %
    % Example:
    %   gui.QuickAddSubjects.open(rx)     % what RunExpt's toolbar button does
    %
    % See also: documentation/gui/gui_QuickAddSubjects.md, gui.SubjectManager,
    %   epsych.SubjectRoster.assignToSession, epsych.RunExpt.OpenQuickAddSubjects

    properties (SetAccess = private)
        Roster              % epsych.SubjectRoster backing this window
        RunExpt             % epsych.RunExpt to commit into, or []
        H = struct()        % graphics handles
    end

    properties (Dependent)
        % true to keep the subjects already in the session and add the ticked
        % ones to them; false (the default at every open) to replace them.
        % The "Keep subjects already in the session" checkbox.
        Append (1,1) logical
    end

    properties (Access = private)
        Rows_ = []          % subject records shown, one per table row
        InSession_ = false(0,1)  % logical per row: already in the session
        Locked_ = false(0,1)     % logical per row: in the session AND appending, so not tickable
        SessionBox_ = []    % per row: the box an in-session subject occupies
        Checked_ = {}       % SubjectIDs ticked
        BoxOverrides_       % containers.Map SubjectID -> box typed by the operator
        Stamp_ = []         % [datenum bytes] of the roster file when last read
        Listeners_ = {}     % session-window lifetime listeners
        Busy_ (1,1) logical = false     % a commit is in progress; a second Add is ignored
    end

    properties (Constant, Access = private)
        FIGURE_TAG (1,:) char = 'EPsychQuickAddSubjects'
        PREF_TAG   (1,:) char = 'epsych2_gui_QuickAddSubjects'
        PREF_GROUP (1,:) char = 'ep_RunExpt_Subjects'   % shared with gui.SubjectManager
        DEFAULT_SIZE (1,2) double = [560 380]
        IN_SESSION_COLOR (1,3) double = [0.55 0.57 0.60]
        NO_PROTOCOL_COLOR (1,3) double = [0.80 0.45 0.05]
        % The Run button's green: the button lights up once there is
        % something to add, so a ready commit reads at a glance.
        READY_COLOR (1,3) double = [0.20 0.75 0.20]
    end

    % -----------------------------------------------------------------------
    methods (Static)

        function obj = open(runExpt)
            % obj = gui.QuickAddSubjects.open()
            % obj = gui.QuickAddSubjects.open(runExpt)
            % Show the dialog for this session window, reusing the one already
            % built for it. A window left over from a different (or closed)
            % session window is discarded rather than retargeted, since it
            % would otherwise commit into the wrong session.
            arguments
                runExpt = epsych.SelfTest.findActiveRunExpt()
            end

            obj = [];
            figs = findall(groot, 'Type','figure', 'Tag', gui.QuickAddSubjects.FIGURE_TAG);
            for k = 1:numel(figs)
                cand = figs(k).UserData;
                if isempty(obj) && isa(cand, 'gui.QuickAddSubjects') && isvalid(cand) ...
                        && localSameSession(cand.RunExpt, runExpt)
                    obj = cand;
                elseif isa(cand, 'gui.QuickAddSubjects') && isvalid(cand)
                    delete(cand);
                elseif isgraphics(figs(k))
                    delete(figs(k));
                end
            end

            if isempty(obj)
                obj = gui.QuickAddSubjects(runExpt);
            else
                obj.show();
            end

            if nargout == 0
                clear obj
            end
        end

    end

    % -----------------------------------------------------------------------
    methods

        function self = QuickAddSubjects(runExpt)
            % self = gui.QuickAddSubjects(runExpt)
            % Build the window and show it. Prefer gui.QuickAddSubjects.open,
            % which reuses an existing window instead of building a second.
            arguments
                runExpt = epsych.SelfTest.findActiveRunExpt()
            end

            self.RunExpt = runExpt;
            self.BoxOverrides_ = containers.Map('KeyType','char','ValueType','any');

            self.buildUI_();

            % The window lives as long as the session window that opened it:
            % hidden between uses, deleted with it.
            if localIsLive(runExpt)
                self.Listeners_{end+1} = listener(runExpt, 'ObjectBeingDestroyed', ...
                    @(~,~) delete(self));
                if isfield(runExpt.H, 'figure1') && isgraphics(runExpt.H.figure1)
                    self.Listeners_{end+1} = listener(runExpt.H.figure1, ...
                        'ObjectBeingDestroyed', @(~,~) delete(self));
                end
            end

            self.show();

            if nargout == 0
                clear self
            end
        end

        function delete(self)
            % delete(self)
            % Tear down the window, saving its position.
            for i = 1:numel(self.Listeners_)
                try
                    delete(self.Listeners_{i});
                catch ME
                    vprintf(3, ME);
                end
            end
            self.Listeners_ = {};

            try
                if isfield(self.H, 'figure') && isgraphics(self.H.figure)
                    self.savePosition_();
                    self.H.figure.UserData = [];
                    self.H.figure.CloseRequestFcn = '';
                    delete(self.H.figure);
                end
            catch ME
                vprintf(2, ME);
            end
        end

        function tf = get.Append(self)
            tf = isfield(self.H, 'append') && isgraphics(self.H.append) ...
                && logical(self.H.append.Value);
        end

        function set.Append(self, tf)
            if ~isfield(self.H, 'append') || ~isgraphics(self.H.append), return, end
            self.H.append.Value = tf;
            self.onAppendChanged_();
        end

        function show(self)
            % show(self)
            % Re-read the roster if it changed, repaint, and bring the window
            % forward with keyboard focus in the table.
            fig = self.H.figure;

            % Replacing is the default at every open: appending is a choice
            % about one visit, not a setting.
            self.H.append.Value = false;

            before = self.selectedProject_();
            self.loadRoster_();
            self.populateProjects_();
            if ~strcmp(before, self.selectedProject_())
                self.clearChoices_();
            end
            self.populateTable_();

            % An always-on-top session window would otherwise cover this one,
            % and turning the operator's setting off (as the manager does) is
            % too heavy a side effect for a quick picker: match it instead.
            style = 'normal';
            if localIsLive(self.RunExpt) && isfield(self.RunExpt.H, 'figure1') ...
                    && isgraphics(self.RunExpt.H.figure1)
                style = self.RunExpt.H.figure1.WindowStyle;
                if ~strcmp(style, 'alwaysontop'), style = 'normal'; end
            end
            if ~strcmp(fig.WindowStyle, style)
                fig.WindowStyle = style;
            end

            fig.Visible = 'on';
            figure(fig);
            try
                focus(self.H.table);
            catch ME
                vprintf(3, ME);
            end
        end

        function hide(self)
            % hide(self)
            % Put the window away. It is kept, not deleted, so the next open
            % is a repaint rather than a rebuild.
            if ~isfield(self.H, 'figure') || ~isgraphics(self.H.figure), return, end
            self.savePosition_();
            self.H.figure.Visible = 'off';
        end

        function selectProject(self, key)
            % selectProject(self, key)
            % Switch to a project by ProjectID or Name, as the dropdown does,
            % but without remembering it: a script must not overwrite the
            % project the operator last chose.
            arguments
                self
                key (1,:) char
            end
            p = [];
            if ~isempty(self.Roster), p = self.Roster.findProject(key); end
            if isempty(p)
                error('gui:QuickAddSubjects:NoProject', 'No project matches "%s".', key);
            end
            if ~any(strcmp(p.ProjectID, self.H.project.ItemsData))
                % Archived, so not listed: list it, as the manager does for the
                % project it is showing.
                self.populateProjects_(p.ProjectID);
            end
            self.H.project.Value = p.ProjectID;
            self.onProjectChanged_(false);
        end

        function setChecked(self, names)
            % setChecked(self, names)
            % Tick exactly these rows, by subject Name or SubjectID. Rows not
            % in the table, or locked (already in the session while
            % appending), are ignored.
            arguments
                self
                names
            end
            names = cellstr(string(names));
            self.Checked_ = {};
            for i = 1:numel(self.Rows_)
                r = self.Rows_(i);
                if self.Locked_(i), continue, end
                if any(strcmpi(r.Name, names)) || any(strcmp(r.SubjectID, names))
                    self.Checked_{end+1} = r.SubjectID;
                end
            end
            self.populateTable_();
        end

        function report = addToSession(self, ids)
            % report = addToSession(self)
            % report = addToSession(self, ids)
            % Commit subjects into the session: replacing whoever is there,
            % unless the Append property (the "Keep subjects already in the
            % session" checkbox) is set.
            %
            % With no ids, the ticked rows. On a full commit the window is
            % put away and the session window raised; on a refusal or a
            % partial commit it stays open with the reason, so the operator
            % can fix it without reopening.
            arguments
                self
                ids = {}
            end
            report = [];

            % The commit yields (uiconfirm, the engine's status drawnow), so a
            % second Enter or click must not start a nested commit.
            if self.Busy_, return, end

            ids = cellstr(string(ids));
            if isempty(ids)
                ids = self.checkedIds_();
            end
            if isempty(ids)
                self.setStatus_('Tick at least one subject, or double-click one to add it.');
                return
            end

            if ~localIsLive(self.RunExpt)
                self.setStatus_('No session window is open, so there is nothing to add subjects to.');
                return
            end

            self.Busy_ = true;
            cleanup = onCleanup(@() localEndCommit(self));
            self.H.add.Enable = 'off';

            boxes = nan(1, numel(ids));
            for i = 1:numel(ids)
                if self.BoxOverrides_.isKey(ids{i})
                    boxes(i) = self.BoxOverrides_(ids{i});
                end
            end

            if ~self.registryGuard_(ids) || ~isvalid(self)
                return
            end

            try
                report = self.Roster.assignToSession(self.RunExpt, ids, ...
                    ProjectID = self.selectedProject_(), ...
                    BoxIDs = boxes, ...
                    ReplaceExisting = ~self.Append);
            catch ME
                vprintf(0, 1, ME);
                if isvalid(self)
                    uialert(self.H.figure, ME.message, 'Add to Session', 'Icon','error');
                end
                return
            end

            % The roster wrote protocol memory; take the new stamp so the next
            % open does not re-read our own write.
            if ~isvalid(self), return, end
            self.Stamp_ = localStamp(self.Roster.FilePath);

            if report.aborted
                self.populateTable_();
                self.setStatus_(report.message);
                uialert(self.H.figure, report.message, 'Add to Session', 'Icon','warning');
                return
            end

            added = {report.added.Name};
            keep = true(size(self.Checked_));
            for i = 1:numel(self.Rows_)
                if ~any(strcmpi(self.Rows_(i).Name, added)), continue, end
                id = self.Rows_(i).SubjectID;
                keep = keep & ~strcmp(self.Checked_, id);
                if self.BoxOverrides_.isKey(id), self.BoxOverrides_.remove(id); end
            end
            self.Checked_ = self.Checked_(keep);

            if ~report.ok || ~isempty(report.skipped)
                % Something did not go in: stay open, say what and why.
                self.populateTable_();
                self.setStatus_(report.message);
                uialert(self.H.figure, sprintf('%s\n\n%s', report.message, ...
                    localSkipList(report.skipped)), 'Add to Session', 'Icon','info');
                return
            end

            % Everything went in: the session window already carries the
            % report on its status bar, and is the operator's next stop.
            self.hide();
            localRaiseSession(self.RunExpt);
        end

    end

    % -----------------------------------------------------------------------
    methods (Access = private)

        function buildUI_(self)
            % Build the (hidden) window. Shown by show() once populated, so
            % the operator never sees an empty table fill in.
            w = self.DEFAULT_SIZE(1);
            h = self.DEFAULT_SIZE(2);
            pos = [];
            if ispref(self.PREF_TAG, 'FigurePosition')
                pos = gui.BehaviorGUI.getSavedFigurePosition(self.PREF_TAG, [100 100 w h]);
            elseif localIsLive(self.RunExpt) && isfield(self.RunExpt.H, 'figure1') ...
                    && isgraphics(self.RunExpt.H.figure1)
                % First open: centred over the session window it belongs to.
                rp = self.RunExpt.H.figure1.Position;
                pos = gui.fitPositionToMonitor([rp(1) + (rp(3)-w)/2, rp(2) + (rp(4)-h)/2, w, h]);
            end
            if isempty(pos)
                pos = gui.fitPositionToMonitor([100 100 w h]);
            end

            fig = uifigure('Name', 'Add Subjects to Session', ...
                'Tag', self.FIGURE_TAG, ...
                'Visible', 'off', ...
                'Position', pos, ...
                'WindowKeyPressFcn', @(~,evt) self.onKeyPress_(evt), ...
                'CloseRequestFcn', @(~,~) self.hide());
            fig.UserData = self;
            self.H.figure = fig;

            g = uigridlayout(fig, [4 1]);
            g.RowHeight = {'fit', '1x', 'fit', 'fit'};
            g.Padding = [10 10 10 10];
            g.RowSpacing = 8;

            % --- project --------------------------------------------------
            gTop = uigridlayout(g, [1 2]);
            gTop.Layout.Row = 1;
            gTop.ColumnWidth = {'fit', '1x'};
            gTop.Padding = [0 0 0 0];
            uilabel(gTop, 'Text', 'Project', 'FontWeight', 'bold');
            self.H.project = uidropdown(gTop, ...
                'Items', {'(no projects)'}, 'ItemsData', {''}, ...
                'Tooltip', 'The project to add subjects from. Starts on the project Subjects & Projects was last left on.', ...
                'ValueChangedFcn', @(~,~) self.onProjectChanged_(true));

            % --- subjects -------------------------------------------------
            self.H.table = uitable(g, ...
                'Data', cell(0, 5), ...
                'ColumnName', {'Add', 'Subject', 'Box', 'Protocol', 'Last Run'}, ...
                'ColumnFormat', {'logical', 'char', 'numeric', 'char', 'char'}, ...
                'ColumnEditable', [true false true false false], ...
                'ColumnWidth', {40, '3x', 50, '4x', 125}, ...
                'RowStriping', 'on', ...
                'SelectionType', 'row', ...
                'Multiselect', 'off', ...
                'Tooltip', ['Tick subjects to add, or double-click one to tick it and add the ticked ones. ' ...
                    'Box: blank picks the lowest free box.'], ...
                'CellEditCallback', @(~,evt) self.onCellEdit_(evt), ...
                'DoubleClickedFcn', @(~,evt) self.onDoubleClick_(evt));
            self.H.table.Layout.Row = 2;

            % --- replace or append -----------------------------------------
            % Off = the ticked subjects become the session's whole list, as in
            % Subjects & Projects. Cleared at every open (show), so replacing
            % is always the default.
            self.H.append = uicheckbox(g, ...
                'Text', 'Keep subjects already in the session (add to them instead of replacing them)', ...
                'Value', false, ...
                'Tooltip', ['Off: the ticked subjects replace everyone in the session. ' ...
                    'On: they are added, and the subjects already there stay.'], ...
                'ValueChangedFcn', @(~,~) self.onAppendChanged_());
            self.H.append.Layout.Row = 3;

            % --- footer ---------------------------------------------------
            gBot = uigridlayout(g, [1 3]);
            gBot.Layout.Row = 4;
            gBot.ColumnWidth = {'1x', 90, 130};
            gBot.Padding = [0 0 0 0];
            self.H.status = uilabel(gBot, 'Text', '', 'WordWrap', 'on', ...
                'FontColor', [0.35 0.38 0.42]);
            self.H.cancel = uibutton(gBot, 'push', 'Text', 'Close', ...
                'Tooltip', 'Close without adding (Esc)', ...
                'ButtonPushedFcn', @(~,~) self.hide());
            self.H.add = uibutton(gBot, 'push', 'Text', 'Add to Session', ...
                'FontWeight', 'bold', ...
                'UserData', struct('BackgroundColor', [], 'FontColor', []), ...
                'Tooltip', ['Put the ticked subjects in the session (Enter). Unless "Keep subjects ' ...
                    'already in the session" is ticked, they replace everyone there.'], ...
                'ButtonPushedFcn', @(~,~) self.addToSession());
        end

        function loadRoster_(self)
            % Open the configured roster, or re-read it if the file changed
            % since this window last looked. A dir() stamp is all an
            % unchanged file costs, which is what keeps a reopen instant.
            want = epsych.SubjectRoster.configuredFile();
            if isempty(self.Roster) || ~isvalid(self.Roster) || ~strcmp(self.Roster.FilePath, want)
                try
                    self.Roster = epsych.SubjectRoster(want);
                catch ME
                    vprintf(0, 1, ME);
                    self.Roster = [];
                end
                self.Stamp_ = localStamp(want);
                return
            end

            stamp = localStamp(self.Roster.FilePath);
            if ~isequal(stamp, self.Stamp_)
                self.Roster.reload();
                self.Stamp_ = stamp;
            end
        end

        function populateProjects_(self, extraId)
            % Fill the dropdown with the roster's unarchived projects and
            % select the remembered one (or keep the current selection).
            arguments
                self
                extraId (1,:) char = ''
            end
            dd = self.H.project;
            % The manager's last project wins over this dropdown's own value:
            % "the project I was just looking at" is what a quick add means,
            % and both windows write the same preference.
            wanted = self.rememberedProject_();
            if isempty(wanted)
                wanted = char(dd.Value);
            end
            if ~isempty(extraId), wanted = extraId; end

            projects = [];
            if ~isempty(self.Roster) && self.Roster.IsBound
                projects = self.Roster.Projects;
            end
            if ~isempty(projects)
                keep = ~[projects.Archived] | strcmp({projects.ProjectID}, wanted);
                projects = projects(keep);
            end

            if isempty(projects)
                dd.Items = {'(no projects)'};
                dd.ItemsData = {''};
                dd.Value = '';
                dd.Enable = 'off';
                return
            end

            [~, order] = sort(lower(string({projects.Name})));
            projects = projects(order);
            names = {projects.Name};
            archived = [projects.Archived];
            names(archived) = strcat(names(archived), '  (archived)');

            dd.Items = names;
            dd.ItemsData = {projects.ProjectID};
            dd.Enable = 'on';
            if any(strcmp(wanted, dd.ItemsData))
                dd.Value = wanted;
            else
                dd.Value = dd.ItemsData{1};
            end
        end

        function populateTable_(self)
            % Repaint the table for the selected project.
            %
            % A subject already in the session is marked either way. When
            % appending it is LOCKED -- greyed, showing the box it is in, not
            % tickable -- because the engine would skip it as a duplicate.
            % When replacing it is an ordinary row: re-ticking it is how the
            % operator keeps that animal, and its box is free to the batch.
            tbl = self.H.table;
            removeStyle(tbl);

            self.Rows_ = [];
            self.InSession_ = false(0,1);
            self.Locked_ = false(0,1);
            self.SessionBox_ = [];

            appending = self.Append;
            [sessionNames, sessionBoxes] = self.sessionOccupants_();
            projectId = self.selectedProject_();

            recs = [];
            if ~isempty(projectId)
                recs = self.Roster.subjectsInProject(projectId);
            end

            if isempty(recs)
                tbl.Data = cell(0, 5);
                self.setStatus_(self.emptyText_(projectId));
                self.updateAddButton_();
                return
            end

            [~, order] = sort(lower(string({recs.Name})));
            recs = recs(order);
            n = numel(recs);

            data = cell(n, 5);
            inSession = false(n, 1);
            sessionBox = nan(n, 1);
            noProtocol = false(n, 1);
            for i = 1:n
                r = recs(i);
                k = find(strcmpi(r.Name, sessionNames), 1);
                inSession(i) = ~isempty(k);
                if inSession(i), sessionBox(i) = sessionBoxes(k); end
                locked = inSession(i) && appending;

                data{i,1} = ~locked && any(strcmp(r.SubjectID, self.Checked_));
                if inSession(i)
                    data{i,2} = sprintf('%s  (in session)', r.Name);
                else
                    data{i,2} = r.Name;
                end
                if locked
                    data{i,3} = sessionBox(i);
                else
                    box = [];
                    if self.BoxOverrides_.isKey(r.SubjectID)
                        box = self.BoxOverrides_(r.SubjectID);
                    end
                    data{i,3} = box;   % empty, not NaN: blank reads "auto"
                end

                pfn = self.Roster.lastProtocol(r.SubjectID, projectId);
                if isempty(pfn)
                    data{i,4} = '(none: will be skipped)';
                    noProtocol(i) = ~locked;
                else
                    [~, pn, pe] = fileparts(pfn);
                    data{i,4} = [pn pe];
                end

                data{i,5} = '';
                m = self.Roster.findMembership(r.SubjectID, projectId);
                if ~isempty(m) && ~isnat(m.Modified)
                    data{i,5} = char(m.Modified, 'dd-MMM-yyyy HH:mm');
                end
            end

            self.Rows_ = recs;
            self.InSession_ = inSession;
            self.Locked_ = inSession & appending;
            self.SessionBox_ = sessionBox;
            tbl.Data = data;

            if any(self.Locked_)
                addStyle(tbl, uistyle('FontColor', self.IN_SESSION_COLOR, 'FontAngle', 'italic'), ...
                    'row', find(self.Locked_));
            elseif any(inSession)
                % Replacing: only the name says it, since the row is live.
                addStyle(tbl, uistyle('FontAngle', 'italic'), ...
                    'cell', [find(inSession), repmat(2, nnz(inSession), 1)]);
            end
            if any(noProtocol)
                addStyle(tbl, uistyle('FontColor', self.NO_PROTOCOL_COLOR), ...
                    'cell', [find(noProtocol), repmat(4, nnz(noProtocol), 1)]);
            end

            self.setStatus_(self.readyText_());
            self.updateAddButton_();
        end

        function onAppendChanged_(self)
            % Replace <-> append changes which rows can be ticked and which
            % boxes are free, so repaint. A tick on a row that is now locked
            % is dropped rather than kept invisibly; a typed box that is now
            % taken is left for the engine to report as a skip.
            if self.Append && ~isempty(self.Rows_)
                lockedIds = {self.Rows_(self.InSession_).SubjectID};
                self.Checked_ = setdiff(self.Checked_, lockedIds, 'stable');
            end
            self.populateTable_();
        end

        function onProjectChanged_(self, byOperator)
            % A new project starts with nothing ticked: a tick made in another
            % project's list is not a choice about this one.
            self.clearChoices_();
            if byOperator
                self.rememberProject_();
            end
            self.populateTable_();
        end

        function clearChoices_(self)
            % Forget ticks and typed boxes: they were choices about another
            % project's list.
            self.Checked_ = {};
            if self.BoxOverrides_.Count > 0
                self.BoxOverrides_.remove(self.BoxOverrides_.keys);
            end
        end

        function onCellEdit_(self, evt)
            % Ticks and typed boxes. An edit that cannot stand is put back,
            % with the reason on the status line.
            row = evt.Indices(1);
            col = evt.Indices(2);
            if row > numel(self.Rows_), return, end
            r = self.Rows_(row);

            if self.Locked_(row)
                self.H.table.Data{row, col} = evt.PreviousData;
                self.setStatus_(sprintf('"%s" is already in the session (box %d).', ...
                    r.Name, self.SessionBox_(row)));
                return
            end

            switch col
                case 1
                    if logical(evt.NewData)
                        self.Checked_ = union(self.Checked_, {r.SubjectID}, 'stable');
                    else
                        self.Checked_ = setdiff(self.Checked_, {r.SubjectID}, 'stable');
                    end
                    self.setStatus_(self.readyText_());

                case 3
                    box = evt.NewData;
                    if isempty(box) || (isscalar(box) && isnan(box))
                        if self.BoxOverrides_.isKey(r.SubjectID)
                            self.BoxOverrides_.remove(r.SubjectID);
                        end
                        self.H.table.Data{row, 3} = [];
                        return
                    end
                    if ~isscalar(box) || box ~= round(box) || box < 1 || box > 16
                        self.H.table.Data{row, 3} = evt.PreviousData;
                        self.setStatus_('A box is a whole number from 1 to 16, or blank for the lowest free one.');
                        return
                    end
                    % Only appending keeps the session's boxes occupied; a
                    % replacement frees them all.
                    taken = [];
                    if self.Append
                        [~, taken] = self.sessionOccupants_();
                    end
                    if any(box == taken)
                        self.H.table.Data{row, 3} = evt.PreviousData;
                        self.setStatus_(sprintf('Box %d is already taken in the session.', box));
                        return
                    end
                    self.BoxOverrides_(r.SubjectID) = box;
                    % Typing a box says "this one": tick it.
                    self.Checked_ = union(self.Checked_, {r.SubjectID}, 'stable');
                    self.H.table.Data{row, 1} = true;
                    self.setStatus_(self.readyText_());
            end
            self.updateAddButton_();
        end

        function onDoubleClick_(self, evt)
            % Double-click a subject's name, protocol, or date to tick it and
            % commit the ticked set at once. The two editable columns are left
            % to edit. Committing the WHOLE ticked set, not the one row, is
            % what keeps a double-click safe when replacing: it can never
            % silently drop animals the operator had already ticked.
            try
                info = evt.InteractionInformation;
                row = info.Row;
                col = info.Column;
            catch ME
                vprintf(3, ME);
                return
            end
            if isempty(row) || isempty(col) || row > numel(self.Rows_), return, end
            if any(col == [1 3]), return, end

            if self.Locked_(row)
                self.setStatus_(sprintf('"%s" is already in the session (box %d).', ...
                    self.Rows_(row).Name, self.SessionBox_(row)));
                return
            end
            self.Checked_ = union(self.Checked_, {self.Rows_(row).SubjectID}, 'stable');
            self.H.table.Data{row, 1} = true;
            self.addToSession();
        end

        function onKeyPress_(self, evt)
            % Enter adds, Escape closes.
            switch evt.Key
                case {'return', 'enter'}
                    if strcmp(self.H.add.Enable, 'on')
                        self.addToSession();
                    end
                case 'escape'
                    self.hide();
            end
        end

        function ids = checkedIds_(self)
            % SubjectIDs ticked among the rows on screen.
            ids = {};
            if isempty(self.Rows_), return, end
            shown = {self.Rows_(~self.Locked_).SubjectID};
            ids = shown(ismember(shown, self.Checked_));
        end

        function [names, boxes] = sessionOccupants_(self)
            % Names and boxes of the subjects already in the session.
            names = {};
            boxes = [];
            rx = self.RunExpt;
            if ~localIsLive(rx) || isempty(rx.CONFIG) || isempty(rx.CONFIG(1).SUBJECT)
                return
            end
            names = arrayfun(@(c) c.SUBJECT.Name, rx.CONFIG, 'uni', 0);
            boxes = arrayfun(@(c) c.SUBJECT.BoxID, rx.CONFIG);
        end

        function tf = sessionRunning_(self)
            tf = localIsLive(self.RunExpt) && self.RunExpt.STATE >= PRGMSTATE.RUNNING;
        end

        function updateAddButton_(self)
            % Name the count on the button, and refuse what the engine would.
            n = numel(self.checkedIds_());
            if n > 1
                self.H.add.Text = sprintf('Add %d to Session', n);
            else
                self.H.add.Text = 'Add to Session';
            end
            ok = n > 0 && ~self.Busy_ && localIsLive(self.RunExpt) && ~self.sessionRunning_();
            self.H.add.Enable = matlab.lang.OnOffSwitchState(ok);

            % Green while at least one subject is ticked; the default look
            % (kept from build time) otherwise.
            btn = self.H.add;
            if isempty(btn.UserData.BackgroundColor)
                btn.UserData = struct('BackgroundColor', btn.BackgroundColor, ...
                    'FontColor', btn.FontColor);
            end
            if n > 0
                btn.BackgroundColor = self.READY_COLOR;
                btn.FontColor = [1 1 1];
            else
                btn.BackgroundColor = btn.UserData.BackgroundColor;
                btn.FontColor = btn.UserData.FontColor;
            end
        end

        function txt = readyText_(self)
            % The status line when the table has rows.
            if ~localIsLive(self.RunExpt)
                txt = 'No session window is open: subjects can be browsed but not added.';
            elseif self.sessionRunning_()
                txt = 'A session is running. Subjects can be added after Stop.';
            else
                n = numel(self.checkedIds_());
                if n == 0
                    txt = 'Tick subjects to add, or double-click one.';
                else
                    txt = sprintf('%d ticked. Enter adds them.', n);
                end
                % Say who goes, since replacing is the default.
                nIn = numel(self.sessionOccupants_());
                if ~self.Append && nIn > 0
                    txt = sprintf('%s Replaces the %d subject(s) now in the session.', txt, nIn);
                end
            end
        end

        function txt = emptyText_(self, projectId)
            % The status line when the table is empty, saying where to go.
            if isempty(self.Roster)
                txt = 'The subject roster could not be opened. Use Subjects & Projects (Ctrl+B).';
            elseif ~self.Roster.IsBound
                txt = 'No roster file is chosen on this computer. Use Subjects & Projects (Ctrl+B) to choose one.';
            elseif ~isempty(self.Roster.LoadError)
                txt = sprintf('The roster could not be read: %s', self.Roster.LoadError);
            elseif isempty(projectId)
                txt = 'The roster has no projects. Create one in Subjects & Projects (Ctrl+B).';
            else
                txt = 'This project has no active subjects. Add some in Subjects & Projects (Ctrl+B).';
            end
        end

        function id = selectedProject_(self)
            id = self.H.project.Value;
            if isempty(id), id = ''; end
            id = char(id);
        end

        function id = rememberedProject_(self)
            % The project gui.SubjectManager was last left on for this roster
            % (its preference, keyed by roster path), or ''.
            id = '';
            if isempty(self.Roster) || ~self.Roster.IsBound, return, end
            if ~ispref(self.PREF_GROUP, 'LastProject'), return, end
            try
                saved = getpref(self.PREF_GROUP, 'LastProject');
                key = matlab.lang.makeValidName(self.Roster.FilePath);
                if isstruct(saved) && isfield(saved, key)
                    id = char(saved.(key));
                end
            catch ME
                vprintf(2, ME);
            end
        end

        function rememberProject_(self)
            % Persist the operator's choice in the manager's own preference, so
            % the manager and the next quick add open on the same project.
            if isempty(self.Roster) || ~self.Roster.IsBound, return, end
            try
                saved = struct();
                if ispref(self.PREF_GROUP, 'LastProject')
                    prior = getpref(self.PREF_GROUP, 'LastProject');
                    if isstruct(prior), saved = prior; end
                end
                saved.(matlab.lang.makeValidName(self.Roster.FilePath)) = self.selectedProject_();
                setpref(self.PREF_GROUP, 'LastProject', saved);
            catch ME
                vprintf(2, ME);
            end
        end

        function tf = registryGuard_(self, ids)
            % The lab registry's word on these animals (an endpoint, a low
            % weight), asked exactly as the manager asks it: never enforced,
            % and a no-op unless a subject registry is set up.
            tf = true;
            try
                reg = epsych.SubjectRegistry.current();
                if ~reg.isEnabled(), return, end
                found = cell(1, numel(ids));
                for i = 1:numel(ids)
                    found{i} = self.Roster.findSubject(ids{i});
                end
                W = reg.sessionWarnings([found{:}]);
                if isempty(W), return, end
                label = char(reg.label());
                msg = sprintf('%s\n\n', W.Message);
                choice = uiconfirm(self.H.figure, sprintf('%sAdd them to the session anyway?', msg), ...
                    sprintf('%s: check these animals', label), ...
                    'Options', {'Add Anyway', 'Cancel'}, 'DefaultOption', 2, 'CancelOption', 2, ...
                    'Icon', 'warning');
                tf = strcmp(choice, 'Add Anyway');
                if tf
                    vprintf(0, 'Added to the session despite the %s: %s', label, ...
                        strjoin(cellstr([W.Message]), ' '));
                elseif isvalid(self)
                    self.setStatus_('Not added: see the warnings about these animals.');
                end
            catch ME
                % A broken registry must not stop a session being assembled.
                vprintf(0, 1, ME);
                tf = true;
            end
        end

        function setStatus_(self, message)
            if isfield(self.H, 'status') && isgraphics(self.H.status)
                self.H.status.Text = message;
            end
        end

        function savePosition_(self)
            try
                if strcmp(self.H.figure.Visible, 'on')
                    gui.BehaviorGUI.saveFigurePosition(self.PREF_TAG, self.H.figure.Position);
                end
            catch ME
                vprintf(3, ME);
            end
        end

    end
end

% -----------------------------------------------------------------------
function tf = localIsLive(rx)
% A session window that can still take subjects.
tf = ~isempty(rx) && isa(rx, 'epsych.RunExpt') && isvalid(rx);
end

% -----------------------------------------------------------------------
function tf = localSameSession(a, b)
% Identity, not equality: two session windows are never interchangeable.
if isempty(a) || isempty(b)
    tf = isempty(a) && isempty(b);
    return
end
tf = isvalid(a) && isvalid(b) && a == b;
end

% -----------------------------------------------------------------------
function stamp = localStamp(filePath)
% What has to change for the roster file to need re-reading.
stamp = [];
if isempty(filePath), return, end
d = dir(filePath);
if isscalar(d) && ~d.isdir
    stamp = [d.datenum d.bytes];
end
end

% -----------------------------------------------------------------------
function localEndCommit(self)
% Release the re-entry guard, unless the window went with the commit.
if isvalid(self)
    self.Busy_ = false;
    if isfield(self.H, 'add') && isgraphics(self.H.add)
        self.updateAddButton_();
    end
end
end

% -----------------------------------------------------------------------
function localRaiseSession(rx)
% Bring the session window forward so the operator sees the rows land.
try
    if ~localIsLive(rx) || ~isfield(rx.H, 'figure1') || ~isgraphics(rx.H.figure1), return, end
    fig = rx.H.figure1;
    fig.Visible = 'on';
    figure(fig);   % figure(), not uifigure(): the latter rejects a handle
catch ME
    vprintf(2, ME);
end
end

% -----------------------------------------------------------------------
function txt = localSkipList(skipped)
% One line per subject that was not added, and why.
if isempty(skipped)
    txt = '';
    return
end
lines = cell(1, numel(skipped));
for i = 1:numel(skipped)
    lines{i} = sprintf('  %s - %s', skipped(i).Name, skipped(i).reason);
end
txt = sprintf('Not added:\n%s', strjoin(lines, newline));
end
