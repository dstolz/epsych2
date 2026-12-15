classdef SubjectManager < handle
    % gui.SubjectManager
    % obj = gui.SubjectManager()
    % obj = gui.SubjectManager(runExpt)
    % Browse subjects by project and put several of them into a session at once.
    %
    % This is the operator's entry point for session subjects. Pick a project,
    % tick the animals running today, and commit them in one action: each gets
    % a free box and the protocol it last ran, so the common case takes two
    % clicks instead of one dialog and one file browser per animal.
    %
    % It is also where the roster is maintained -- creating projects, copying
    % one whose settings already work into the study that follows it, moving
    % subjects between them, editing the session settings a membership carries,
    % and retiring finished animals.
    %
    % All state lives in epsych.SubjectRoster; this class only lays out controls
    % and renders what the engine returns. Opening it with no session window is
    % supported: the roster is fully browsable, and only "Add Checked to
    % Session" needs a session.
    %
    % Opening it before a roster file has been chosen is supported too, and is
    % what a fresh install looks like: the window explains that EPsych keeps no
    % default location and leaves everything but New Project and New Subject
    % switched off. Clicking one of those is what asks for the
    % file, through ensureRoster_ -- the operator is never made to answer a
    % question before they have done anything, and never allowed to fill in a
    % record with nowhere to save it.
    %
    % Properties:
    %   Roster  - the epsych.SubjectRoster being displayed
    %   RunExpt - the session subjects are committed into, or [] when standalone
    %   H       - struct of graphics handles
    %
    % Methods:
    %   refresh(obj)              - re-read the roster and repopulate the window
    %   addToSession(obj)         - commit the checked rows into RunExpt.CONFIG
    %   revealSubject(obj, name)  - select a subject, switching project if needed
    %
    % Examples:
    %   gui.SubjectManager                 % standalone; finds any open session
    %   gui.SubjectManager(runExpt)        % bound to a specific session
    %
    %   m = gui.SubjectManager;
    %   m.revealSubject('M001');
    %
    % See also: documentation/gui/gui_SubjectManager.md, epsych.SubjectRoster,
    %   epsych.RunExpt.OpenSubjectManager

    properties (SetAccess = private)
        Roster              % epsych.SubjectRoster backing this window
        RunExpt             % epsych.RunExpt to commit into, or []
        H = struct()        % graphics handles
    end

    % The two places the lab-database integration asks the operator something,
    % swappable so a test can answer them without a timer racing a modal
    % window. Signatures as gui.selectRegistrySubjects and uiconfirm.
    properties (Hidden)
        RegistryPickerFcn = @gui.selectRegistrySubjects
        RegistryConfirmFcn = @uiconfirm
    end

    properties (Access = private)
        Rows_ = []          % subject records currently shown, one per table row
        Statuses_ = []      % protocolStatus for Rows_, in the same order
        Retired_ = []       % logical per row of Rows_: retired in the current view
        Checked_ = {}       % SubjectIDs ticked, preserved across a refresh
        BoxOverrides_       % containers.Map SubjectID -> box, cleared on commit
        ProtocolOverrides_  % containers.Map SubjectID -> .eprot, cleared on commit
        Refreshing_ (1,1) logical = false  % guards callbacks fired by repopulation
        Committing_ (1,1) logical = false  % addToSession in progress; a second click is ignored
        PendingProject_ (1,:) char = ''    % project to select once refresh builds the list
        ContextRow_ = []                   % row the table's context menu was last opened on
        DefaultsListeners_ = {}            % DefaultsSaved listeners on open parameter-default editors

        % Which face the Retire tool is currently wearing, so its icon is
        % repainted on the transition rather than on every refresh.
        RetireShowsRestore_ (1,1) logical = false

        % In-flight filter text while the operator is typing. A 0x0 string means
        % "not typing", so the committed H.filter.Value applies; "" means the
        % operator has typed the field empty. Writing the keystrokes here rather
        % than back into H.filter.Value is what keeps live search whole: setting
        % Value from inside ValueChangingFcn re-renders the field mid-edit and
        % drops characters, so a filter typed as '123' would search only '1'.
        LiveFilter_ = string.empty
    end

    properties (Constant, Access = private)
        FIGURE_TAG (1,:) char = 'EPsychSubjectManager'
        PREF_TAG   (1,:) char = 'epsych2_gui_SubjectManager'
        PREF_GROUP (1,:) char = 'ep_RunExpt_Subjects'

        % Pinned first in the project list. Not a project: it shows every
        % subject regardless of membership, which is both the empty state for a
        % fresh roster and the way to find a subject whose project you forgot.
        ALL_SUBJECTS (1,:) char = '<All Projects>'

        DEFAULT_POSITION (1,4) double = [100 100 1190 640]

        % The Video column's dropdown and the membership value each choice
        % writes (epsych.SubjectRoster.recordVideoSetting), in the same order.
        % "Rig toggle" first because it is what every existing membership
        % holds: the session window's Record Video toggle decides, as it did
        % before memberships carried a setting.
        VIDEO_CHOICES = {'Rig toggle', 'Record', 'Off'}
        VIDEO_VALUES (1,3) double = [NaN 1 0]
    end

    % -----------------------------------------------------------------------
    methods

        function self = SubjectManager(runExpt)
            % self = gui.SubjectManager()
            % self = gui.SubjectManager(runExpt)
            % Open the manager, replacing any window already open.
            %
            % Parameters:
            %   runExpt - epsych.RunExpt to commit subjects into. Defaults to
            %             the live session, or [] when none is open.
            arguments
                runExpt = epsych.SelfTest.findActiveRunExpt()
            end

            self.RunExpt = runExpt;
            self.BoxOverrides_      = containers.Map('KeyType','char','ValueType','any');
            self.ProtocolOverrides_ = containers.Map('KeyType','char','ValueType','any');

            % One window at a time. Detach UserData and CloseRequestFcn first
            % so deleting it cannot re-enter this object's own teardown.
            existing = findall(groot, 'Type','figure', 'Tag', self.FIGURE_TAG);
            for i = 1:numel(existing)
                if ~isgraphics(existing(i)), continue, end
                prior = existing(i).UserData;
                existing(i).UserData = [];
                existing(i).CloseRequestFcn = '';
                delete(existing(i));
                if isobject(prior) && isvalid(prior)
                    delete(prior);
                end
            end

            try
                self.Roster = epsych.SubjectRoster();
            catch ME
                % A roster that cannot even be constructed must still leave a
                % usable window, so the operator can re-point the file.
                vprintf(0, 1, ME);
                self.Roster = [];
            end

            self.buildUI();
            self.restoreProject_();
            self.refresh();

            if nargout == 0
                clear self
            end
        end

        function delete(self)
            % delete(self)
            % Tear down the window, saving its position.
            try
                if isfield(self.H,'figure') && isgraphics(self.H.figure)
                    gui.BehaviorGUI.saveFigurePosition(self.PREF_TAG, self.H.figure.Position);
                    self.H.figure.UserData = [];
                    self.H.figure.CloseRequestFcn = '';
                    delete(self.H.figure);
                end
            catch ME
                vprintf(2, ME);
            end
        end

        refresh(self)
        addToSession(self)
        revealSubject(self, name)

    end

    % -----------------------------------------------------------------------
    % Substantial private behaviour lives in its own file; the small callbacks
    % below stay here, following gui.SelfTest.
    % -----------------------------------------------------------------------
    methods (Access = private)
        buildUI(self)
        tf = ensureRoster_(self, action)
        P = projectDialog_(self, seed, options)
        M = membershipDialog_(self, seed, options)
        S = sessionDefaultsGrid_(self, parent, seed, tagPrefix, options)
        onUpdateProtocol_(self, scope, options)
        onRevertProtocol_(self)
        out = registryAction_(self, action, varargin)
        updateRegistryView_(self)
    end

    % -----------------------------------------------------------------------
    methods (Access = private)

        function id = selectedProject_(self)
            % ProjectID of the current selection, or '' for All Projects.
            id = '';
            if isfield(self.H,'projectList') && isgraphics(self.H.projectList)
                id = self.H.projectList.Value;
            end
            if isempty(id), id = ''; end
        end

        function recs = visibleSubjects_(self)
            % Subject records for the current project, filter, and retired toggle.
            projectId = self.selectedProject_();
            showRetired = self.H.showRetired.Value;

            if isempty(projectId)
                recs = self.Roster.Subjects;
                if ~isempty(recs)
                    [~, order] = sort(lower(string({recs.Name})));
                    recs = recs(order);
                end
                if ~showRetired && ~isempty(recs)
                    recs = recs(~self.retiredEverywhere_(recs));
                end
            else
                recs = self.Roster.subjectsInProject(projectId, IncludeRetired = showRetired);
            end

            needle = self.filterText_();
            if isempty(needle) || isempty(recs), return, end

            % Plain case-insensitive contains anywhere in the text, never a
            % regex and never anchored: 'M(1' must narrow the list rather than
            % raise, and '123' must find 'SUBJ-ID-1231' as readily as '123ab'.
            hay = lower(string({recs.Name}) + " " + string({recs.Species}) + ...
                " " + string({recs.Notes}));
            recs = recs(contains(hay, lower(needle)));
        end

        function needle = filterText_(self)
            % The text to filter on, trimmed.
            %
            % While the operator is typing, the keystrokes have not reached
            % H.filter.Value yet, so the in-flight text wins; otherwise the
            % committed value does.
            if isempty(self.LiveFilter_)
                needle = strtrim(self.H.filter.Value);
            else
                needle = strtrim(char(self.LiveFilter_));
            end
        end

        function clearFilter_(self)
            % The Clear button. Setting Value fires no callback of its own, so
            % the in-flight text has to be dropped here too.
            self.setFilterText_('');
            self.refresh(Reload = false);
        end

        function setFilterText_(self, txt)
            % Set the filter programmatically, discarding any in-flight text.
            arguments
                self
                txt (1,:) char = ''
            end
            self.LiveFilter_ = string.empty;
            self.H.filter.Value = txt;
        end

        function tf = retiredEverywhere_(self, recs)
            % True for subjects with no active membership anywhere. A subject in
            % no project at all counts as active: it has not been retired, it
            % has just not been filed yet, and hiding it would lose it.
            tf = false(1, numel(recs));
            if isempty(self.Roster.Memberships), return, end

            for i = 1:numel(recs)
                mine = self.Roster.Memberships( ...
                    strcmp({self.Roster.Memberships.SubjectID}, recs(i).SubjectID));
                if isempty(mine), continue, end
                tf(i) = ~any([mine.Active]);
            end
        end

        function tf = isRetiredIn_(self, subjectId, projectId)
            % True when a subject counts as retired for the view on screen.
            %
            % Retirement is per membership, so the answer depends on which
            % project is selected; in the All Projects view a subject is
            % retired only when it is retired everywhere it is filed. A
            % subject in no project at all has not been retired, only unfiled.
            arguments
                self
                subjectId (1,:) char
                projectId (1,:) char = self.selectedProject_()
            end

            tf = false;
            if isempty(self.Roster) || isempty(self.Roster.Memberships), return, end

            mine = self.Roster.Memberships( ...
                strcmp({self.Roster.Memberships.SubjectID}, subjectId));
            if isempty(mine), return, end

            if isempty(projectId)
                tf = ~any([mine.Active]);
                return
            end

            mine = mine(strcmp({mine.ProjectID}, projectId));
            if isempty(mine), return, end
            tf = ~mine(1).Active;
        end

        function tf = retiredRows_(self)
            % Retired flag per table row, aligned with Rows_ and Statuses_.
            %
            % refresh works this out once per repaint while building the Status
            % column; this only fills in when something asks before a repaint
            % has happened, so the two can never disagree.
            n = numel(self.Rows_);
            tf = false(n, 1);
            if n == 0, return, end

            if numel(self.Retired_) == n
                tf = logical(self.Retired_(:));
                return
            end

            projectId = self.selectedProject_();
            for i = 1:n
                tf(i) = self.isRetiredIn_(self.Rows_(i).SubjectID, projectId);
            end
        end

        function [ids, nSkipped] = activeOnly_(self, ids, projectId)
            % Drop retired subjects from a list of IDs, and say how many went.
            %
            % Every protocol-version action funnels through here: a retired
            % animal is finished, so moving it onto a newer protocol would
            % rewrite the record of what it actually ran, for no session that
            % is ever going to happen.
            arguments
                self
                ids cell
                projectId (1,:) char = self.selectedProject_()
            end

            if isempty(ids), nSkipped = 0; return, end

            keep = ~cellfun(@(id) self.isRetiredIn_(id, projectId), ids);
            nSkipped = nnz(~keep);
            ids = ids(keep);
        end

        function ids = checkedIds_(self)
            % SubjectIDs ticked in the table right now.
            ids = {};
            if isempty(self.Rows_) || isempty(self.H.table.Data), return, end

            flags = cell2mat(self.H.table.Data(:,1));
            n = min(numel(flags), numel(self.Rows_));
            ids = {self.Rows_(flags(1:n)).SubjectID};
        end

        function setStatus_(self, message)
            % Post one line to the footer.
            if isfield(self.H,'status') && isgraphics(self.H.status)
                self.H.status.Text = message;
            end
        end

        function restoreProject_(self)
            % Re-select the project this roster was last left on.
            %
            % Keyed by roster path, so re-pointing the roster file cannot
            % restore a project ID belonging to a different roster.
            if isempty(self.Roster), return, end
            if ~ispref(self.PREF_GROUP,'LastProject'), return, end

            try
                saved = getpref(self.PREF_GROUP,'LastProject');
                key = matlab.lang.makeValidName(self.Roster.FilePath);
                if ~isstruct(saved) || ~isfield(saved, key), return, end

                id = saved.(key);
                if isempty(self.Roster.findProject(id))
                    vprintf(2, 'Remembered project no longer exists; showing all subjects.');
                    return
                end

                % The listbox has no items until refresh builds it, so the
                % choice is parked here for refresh to apply.
                self.PendingProject_ = id;
            catch ME
                vprintf(2, ME);
            end
        end

        function rememberProject_(self)
            % Persist the selected project, keyed by roster path.
            %
            % Called only from the listbox callback, never from a programmatic
            % selection: a script driving this window must not overwrite what
            % the operator chose.
            if isempty(self.Roster), return, end

            try
                saved = struct();
                if ispref(self.PREF_GROUP,'LastProject')
                    prior = getpref(self.PREF_GROUP,'LastProject');
                    if isstruct(prior), saved = prior; end
                end
                saved.(matlab.lang.makeValidName(self.Roster.FilePath)) = ...
                    self.selectedProject_();
                setpref(self.PREF_GROUP,'LastProject',saved);
            catch ME
                vprintf(2, ME);
            end
        end

        function updateProjectSummary_(self)
            % Rebuild the info card under the project list: what the selected
            % project carries, and what it will apply to its members.
            %
            % Rebuilt rather than patched, because which rows a project has to
            % show changes with the selection and a handful of labels is cheaper
            % to recreate than to diff. Building all of it in one pass is also
            % what keeps the links honest -- they used to be refreshed on their
            % own and were left showing the previous project's after a move to
            % <All Projects>, which returned before reaching them.
            panel = self.H.projectInfo;
            delete(panel.Children);

            id = self.selectedProject_();
            p = [];
            if ~isempty(id) && ~isempty(self.Roster) && isvalid(self.Roster)
                p = self.Roster.findProject(id);
            end

            heading = '';
            note    = '';
            links   = epsych.SubjectRoster.emptyLink();
            fields  = cell(0,5);   % label, value, tooltip, value colour, folder

            if isempty(id)
                heading = self.ALL_SUBJECTS;
                note    = 'Every subject in the roster, in any project or none.';
            elseif ~isempty(p)
                heading = p.Name;
                note    = p.Notes;
                links   = p.Links;
                fields  = localProjectFields(p);
            end

            % The link row is always laid out, collapsed to zero height when the
            % project has none: a hidden child still claims its cell, and this is
            % the row the rest of the card is measured against.
            nRows = double(~isempty(heading)) + double(~isempty(note)) ...
                  + size(fields,1) + 1;
            panel.RowHeight = repmat({'fit'}, 1, nRows);

            row = 0;
            record = {};

            if ~isempty(heading)
                row = row + 1;
                h = uilabel(panel, 'Text', heading, ...
                    'FontWeight','bold', 'WordWrap','on', ...
                    'VerticalAlignment','top', 'FontColor',[0.20 0.22 0.26]);
                h.Layout.Row = row;
                h.Layout.Column = [1 2];
                record{end+1} = heading;
            end

            if ~isempty(note)
                row = row + 1;
                h = uilabel(panel, 'Text', note, 'WordWrap','on', ...
                    'VerticalAlignment','top', 'FontAngle','italic', ...
                    'FontColor',[0.35 0.38 0.42]);
                h.Layout.Row = row;
                h.Layout.Column = [1 2];
                record{end+1} = note;
            end

            for i = 1:size(fields,1)
                row = row + 1;
                h = uilabel(panel, 'Text', fields{i,1}, ...
                    'HorizontalAlignment','right', 'VerticalAlignment','top', ...
                    'FontColor',[0.45 0.48 0.52]);
                h.Layout.Row = row;
                h.Layout.Column = 1;

                if isempty(fields{i,5})
                    h = uilabel(panel, 'Text', fields{i,2}, 'WordWrap','on', ...
                        'VerticalAlignment','top', 'FontColor', fields{i,4}, ...
                        'Tooltip', fields{i,3});
                else
                    % A folder the project points at opens in the file manager.
                    % As with the project's links, no URL is set: the click goes
                    % through openProjectFolder_ so a folder that is not there
                    % yet can be offered rather than silently doing nothing.
                    h = uihyperlink(panel, 'Text', fields{i,2}, 'WordWrap','on', ...
                        'VerticalAlignment','top', 'FontColor',[0.00 0.35 0.72], ...
                        'Tooltip', fields{i,3}, ...
                        'HyperlinkClickedFcn', @(~,~) self.openProjectFolder_(fields{i,5}));
                end
                h.Layout.Row = row;
                h.Layout.Column = 2;

                record{end+1} = sprintf('%s: %s', fields{i,1}, fields{i,2});
            end

            % What the card says, as plain lines. Kept because it is the only
            % form a test -- or a status message -- can read back once the same
            % text is spread over two dozen labels.
            self.H.projectSummaryText = record;

            self.buildProjectLinks_(panel, row + 1, links);
        end

        function buildProjectLinks_(self, panel, row, links)
            % Fill the card's last row with the project's links.
            %
            % URL is deliberately left unset on each hyperlink and the click
            % routed through openProjectLink_. A uihyperlink with a URL navigates
            % on its own, before anything has re-checked an address that came out
            % of a shared file.
            n = numel(links);

            if n == 0
                panel.RowHeight{row} = 0;
            else
                h = uilabel(panel, 'Text','Links', ...
                    'HorizontalAlignment','right', 'VerticalAlignment','top', ...
                    'FontColor',[0.45 0.48 0.52]);
                h.Layout.Row = row;
                h.Layout.Column = 1;
            end

            g = uigridlayout(panel, [max(n,1) 1]);
            g.Layout.Row = row;
            g.Layout.Column = 2;
            g.ColumnWidth = {'1x'};
            g.Padding = [0 0 0 0];
            g.RowSpacing = 2;
            g.BackgroundColor = panel.BackgroundColor;
            if n == 0
                g.RowHeight = {0};
            else
                g.RowHeight = repmat({18}, 1, n);
            end
            self.H.projectLinks = g;

            for i = 1:n
                h = uihyperlink(g, ...
                    'Text', links(i).Label, ...
                    'Tooltip', links(i).URL, ...
                    'FontColor', [0.00 0.35 0.72], ...
                    'HyperlinkClickedFcn', @(~,~) self.openProjectLink_(links(i).URL));
                h.Layout.Row = i;
            end
        end

        function openProjectLink_(self, url)
            % Open one project link, reporting a refusal rather than throwing
            % out of a hyperlink callback.
            try
                epsych.SubjectRoster.openLink(url);
                self.setStatus_(sprintf('Opened %s', url));
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Open Link', 'Icon','warning');
            end
        end

        function openProjectFolder_(self, pth)
            % Open one of the project's folders in the file manager, offering to
            % create it when it is not there yet.
            %
            % A missing folder is the ordinary case rather than a fault: a
            % project's data and recording roots are configured when the study
            % is set up, and nothing writes to them until the first session
            % runs. Creating it here is what makes the card's paths worth
            % clicking -- the alternative is a dead link until an experiment
            % has already been run.
            %
            % Routed through openLink so the platform dispatch, and the refusal
            % of anything that is not a plain path, live in one place.
            try
                if ~isfolder(pth)
                    answer = uiconfirm(self.H.figure, ...
                        sprintf(['%s\n\nThis folder does not exist yet. ' ...
                        'Create it now?'], pth), 'Open Folder', ...
                        'Options', {'Create Folder','Cancel'}, ...
                        'DefaultOption', 1, 'CancelOption', 2, 'Icon','question');
                    if ~strcmp(answer, 'Create Folder')
                        self.setStatus_(sprintf('%s does not exist.', pth));
                        return
                    end
                    [ok, msg] = mkdir(pth);
                    if ~ok
                        error('epsych:SubjectManager:CreateFolder', ...
                            'Could not create %s\n\n%s', pth, msg);
                    end
                    vprintf(1, 'Created project folder: %s', pth);
                end
                epsych.SubjectRoster.openLink(pth);
                self.setStatus_(sprintf('Opened %s', pth));
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Open Folder', 'Icon','warning');
            end
        end

        function txt = emptyStateText_(self)
            % The right "nothing to show" sentence for the current situation.

            % Checked before the filter: with no file chosen there is nothing
            % to filter, and this is the one the operator has to act on.
            if isempty(self.Roster) || ~isvalid(self.Roster) || ~self.Roster.IsBound
                txt = sprintf(['No subject roster file has been chosen.\n\n' ...
                    'EPsych keeps no default location for subjects and projects, ' ...
                    'so choose where this rig''s roster lives:\nput it on a shared ' ...
                    'drive to share one roster across the lab, or keep it beside ' ...
                    'your own data to make it private to this workstation.\n\n' ...
                    'Press Change... above to choose one, or just create a project ' ...
                    'and you will be asked.']);
                return
            end

            % Before the filter as well: a stale pointer explains the empty
            % table far better than "no subjects match" does.
            if self.rosterFolderMissing_()
                txt = sprintf(['This rig is pointed at a roster whose folder no longer ' ...
                    'exists:\n%s\n\nNothing has been lost from the roster itself -- ' ...
                    'the path is stale. A share that moved, a drive that is not ' ...
                    'mounted, or a folder that was deleted all look like this.\n\n' ...
                    'Use Change... above to point this rig at the right file.'], ...
                    self.Roster.FilePath);
                return
            end

            needle = self.filterText_();
            if ~isempty(needle)
                txt = sprintf('No subjects match "%s".', needle);
                return
            end

            if isempty(self.Roster.Subjects)
                txt = sprintf(['No subjects yet. The roster will be created at\n%s\n' ...
                    'when you add the first one.'], self.Roster.FilePath);
                return
            end

            id = self.selectedProject_();
            if isempty(id)
                txt = 'No subjects to show.';
                return
            end

            p = self.Roster.findProject(id);
            name = id;
            if ~isempty(p), name = p.Name; end
            txt = sprintf(['No subjects in "%s". Choose %s and use ' ...
                'Add to Project to enrol one.'], name, self.ALL_SUBJECTS);
        end

        function tf = rosterFolderMissing_(self)
            % True when the configured roster lives in a folder that is not
            % there. Distinct from "the file does not exist yet", which is the
            % normal way to start a roster and must stay silent; a missing
            % FOLDER means the path itself has gone stale.
            tf = false;
            if isempty(self.Roster) || ~isvalid(self.Roster) || ~self.Roster.IsBound
                return
            end

            folder = fileparts(self.Roster.FilePath);
            tf = ~isempty(folder) && ~isfolder(folder);
        end

        function showEmptyState_(self, message)
            % Put a centred explanation where the table would be.
            self.H.table.Data = {};
            self.H.table.Visible = 'off';
            self.H.emptyState.Text = message;
            self.H.emptyState.Visible = 'on';
        end

        function updateEnableStates_(self)
            % Enable only what makes sense for the current selection.
            hasRoster   = ~isempty(self.Roster) && isvalid(self.Roster);
            writable    = hasRoster && self.Roster.IsWritable && ~self.Roster.IsReadOnly;
            unbound     = hasRoster && ~self.Roster.IsBound;
            % The three actions that create something stay live with no file
            % chosen, because clicking one is how the operator is asked for a
            % roster in the first place; a read-only roster still disables them.
            canCreate   = writable || unbound;
            inProject   = ~isempty(self.selectedProject_());
            hasRows     = ~isempty(self.Rows_);
            hasChecked  = hasRows && ~isempty(self.checkedIds_());
            hasSelection = hasRows && ~isempty(self.H.table.Selection);
            hasSession  = ~isempty(self.RunExpt) && isa(self.RunExpt,'epsych.RunExpt') ...
                && isvalid(self.RunExpt);

            onoff = @(tf) matlab.lang.OnOffSwitchState(tf);

            % Each action is switched once and copied to its other surfaces --
            % button, menu item, toolbar tool -- so the three can never
            % disagree about whether the action is available.
            self.H.btnNewSubject.Enable  = onoff(canCreate);
            self.H.mnu_new_subject.Enable = onoff(canCreate);
            self.H.tb_new_subject.Enable = onoff(canCreate);
            self.H.btnEditSubject.Enable = onoff(writable && hasSelection);
            self.H.mnu_edit_subject.Enable = onoff(writable && hasSelection);
            self.H.tb_edit_subject.Enable = onoff(writable && hasSelection);
            self.H.mnu_delete_subject.Enable = onoff(writable && hasSelection);
            self.H.tb_delete_subject.Enable = onoff(writable && hasSelection);

            self.H.btnAddToProject.Enable = onoff(writable && inProject && hasChecked);
            self.H.mnu_add_to_project.Enable = self.H.btnAddToProject.Enable;
            self.H.tb_add_to_project.Enable = self.H.btnAddToProject.Enable;
            self.H.btnRemoveFromProject.Enable = onoff(writable && inProject && hasChecked);
            self.H.mnu_remove_from_project.Enable = self.H.btnRemoveFromProject.Enable;
            self.H.tb_remove_from_project.Enable = self.H.btnRemoveFromProject.Enable;

            self.H.btnRetire.Enable = onoff(writable && inProject && hasChecked);
            self.H.mnu_retire.Enable = self.H.btnRetire.Enable;
            self.H.tb_retire.Enable = self.H.btnRetire.Enable;

            self.H.btnEditProject.Enable   = onoff(writable && inProject);
            self.H.mnu_edit_project.Enable = self.H.btnEditProject.Enable;
            self.H.tb_edit_project.Enable  = self.H.btnEditProject.Enable;
            % Copy needs a project to copy, so it is gated like Edit rather
            % than like New: an unbound roster has nothing selected anyway.
            self.H.btnCopyProject.Enable   = onoff(writable && inProject);
            self.H.mnu_copy_project.Enable = self.H.btnCopyProject.Enable;
            self.H.tb_copy_project.Enable  = self.H.btnCopyProject.Enable;
            self.H.btnDeleteProject.Enable = onoff(writable && inProject);
            self.H.mnu_delete_project.Enable = self.H.btnDeleteProject.Enable;
            self.H.tb_delete_project.Enable  = self.H.btnDeleteProject.Enable;
            % Re-apply writes into the checked memberships, so it is gated
            % like the other membership writes. The Subject-menu Session
            % Settings item follows Edit Subject plus the project context it
            % needs; its context-menu twin stays enabled and validates in the
            % handler, like every other right-click action here.
            self.H.mnu_reapply_template.Enable = onoff(writable && inProject && hasChecked);
            self.H.mnu_edit_membership.Enable = onoff(writable && inProject && hasSelection);
            % Webcam recording is a membership write too. The project-wide
            % submenu needs no ticks: it covers every member.
            self.H.mnu_video_checked.Enable = onoff(writable && inProject && hasChecked);
            self.H.mnu_video_project.Enable = onoff(writable && inProject);
            self.H.mnu_parameter_defaults.Enable = onoff(writable && inProject && hasSelection);
            % The toolbar twin is gated only on there being a roster to
            % read, so a click with no row selected can explain itself.
            self.H.tb_parameter_defaults.Enable = onoff(hasRoster);
            self.H.btnNewProject.Enable = onoff(canCreate);
            self.H.tb_new_project.Enable = onoff(canCreate);

            self.H.btnAddToSession.Enable = onoff(hasSession && hasChecked);
            self.H.mnu_add_to_session.Enable = self.H.btnAddToSession.Enable;
            self.H.tb_add_to_session.Enable = self.H.btnAddToSession.Enable;
            self.H.mnu_set_protocol.Enable = onoff(hasChecked);
            self.H.tb_set_protocol.Enable = self.H.mnu_set_protocol.Enable;

            % Protocol versions. Every write here goes into a membership, so
            % everything but the read-only check and the designer needs a
            % project selected. The context-menu twins are deliberately left
            % enabled and validate in their handlers, as Edit Subject... does:
            % a right-click acts on the row under the pointer, and gating them
            % on a selection this method last saw would grey out the very
            % action the click was for.
            self.H.mnu_check_versions.Enable = onoff(hasRows);
            self.H.mnu_open_designer.Enable  = onoff(hasSelection);

            % Every version action skips retired members, so these are
            % switched on what would actually be acted on rather than on the
            % raw tick count: a menu that stays live and then reports there
            % was nothing to do is worse than one plainly unavailable.
            activeChecked   = hasChecked && ~isempty(self.activeOnly_(self.checkedIds_()));
            activeSelection = hasSelection && ~self.selectionIsRetired_();

            self.H.mnu_update_checked.Enable = onoff(writable && inProject && activeChecked);
            self.H.mnu_update_project.Enable = onoff(writable && inProject);
            self.H.mnu_use_default.Enable    = onoff(writable && inProject && activeChecked);
            self.H.mnu_revert.Enable         = onoff(writable && inProject && activeSelection);

            if ~inProject
                self.H.btnAddToProject.Tooltip = ...
                    'Select a project on the left to add subjects to it.';
                self.H.btnRemoveFromProject.Tooltip = ...
                    'Select a project on the left to remove subjects from it.';
            else
                self.H.btnAddToProject.Tooltip = '';
                self.H.btnRemoveFromProject.Tooltip = '';
            end

            if ~hasSession
                self.H.btnAddToSession.Tooltip = ...
                    'No session window is open. Start epsych.RunExpt first.';
            else
                self.H.btnAddToSession.Tooltip = '';
            end

            % Says what the click will actually do first, so the file dialog
            % that appears is expected rather than a surprise.
            if unbound
                pending = 'You will be asked where to keep the roster file first.';
                self.H.btnNewProject.Tooltip = pending;
                self.H.btnNewSubject.Tooltip = pending;
            else
                self.H.btnNewProject.Tooltip = '';
                self.H.btnNewSubject.Tooltip = '';
            end

            % Retire and Restore are the same button; the label follows what
            % ticking those rows would actually do.
            showRestore = hasChecked && inProject && self.checkedAreRetired_();
            if showRestore
                self.H.btnRetire.Text = 'Restore';
                self.H.mnu_retire.Text = 'Res&tore';
            else
                self.H.btnRetire.Text = 'Retire';
                self.H.mnu_retire.Text = 'Re&tire';
            end

            % The tool wears the same two faces, but only repaint it when the
            % face actually changes: assigning Icon redraws the toolbar, and
            % this method runs on every keystroke typed into the filter.
            if showRestore ~= self.RetireShowsRestore_
                self.RetireShowsRestore_ = showRestore;
                if showRestore
                    self.H.tb_retire.Icon = gui.toolbarIcon("restore");
                    self.H.tb_retire.Tooltip = ...
                        'Restore the checked subjects to the selected project';
                else
                    self.H.tb_retire.Icon = gui.toolbarIcon("retire");
                    self.H.tb_retire.Tooltip = ...
                        'Retire the checked subjects from the selected project';
                end
            end
        end

        function tf = selectionIsRetired_(self)
            % True when the row under the table selection is a retired member.
            %
            % Reads the table directly rather than through selectedRow_, which
            % posts to the status line when nothing is selected -- this runs on
            % every keystroke typed into the filter.
            tf = false;
            sel = self.H.table.Selection;
            if isempty(sel) || isempty(self.Rows_), return, end

            row = sel(1);
            if row > numel(self.Rows_), return, end

            flags = self.retiredRows_();
            tf = flags(row);
        end

        function tf = checkedAreRetired_(self)
            % True when every checked subject is retired from this project.
            tf = false;
            ids = self.checkedIds_();
            projectId = self.selectedProject_();
            if isempty(ids) || isempty(projectId), return, end

            flags = false(1, numel(ids));
            for i = 1:numel(ids)
                rec = self.Roster.findMembership(ids{i}, projectId);
                flags(i) = ~isempty(rec) && ~rec.Active;
            end
            tf = all(flags);
        end

        function pfn = resolveProtocol_(self, subjectId)
            % Protocol proposed for one subject: an override the operator set
            % in this window, else what the engine remembers.
            if self.ProtocolOverrides_.isKey(subjectId)
                pfn = self.ProtocolOverrides_(subjectId);
                return
            end
            pfn = self.Roster.lastProtocol(subjectId, self.selectedProject_());
        end

        % ---- protocol versions -------------------------------------------

        function [protoText, verText, flag] = protocolCells_(self, subjectId, st)
            % Text for one row's Protocol and Version cells, and how loudly the
            % version should be drawn: 0 plain, 1 needs attention, 2 muted,
            % 3 deliberately held back.
            %
            % 3 is its own mark rather than either of the other two: a held
            % subject is not on the file's current version, so drawing it plain
            % would hide that, but nothing is wrong with it either, so drawing
            % it in the "you are behind" orange would send the operator to
            % Update All to fix what they themselves asked for.
            %
            % An uncommitted override describes a file the roster has never
            % seen, so its version is read from that file rather than from the
            % membership: the two columns must always describe the same thing.
            flag = 0;

            if self.ProtocolOverrides_.isKey(subjectId)
                pfn = self.ProtocolOverrides_(subjectId);
                [~, pn, pe] = fileparts(pfn);
                protoText = [pn pe];
                verText = epsych.Protocol.versionOnDisk(pfn);
                if isempty(verText)
                    verText = 'not recorded';
                    flag = 2;
                end
                return
            end

            if isempty(st.Protocol)
                protoText = '(none)';
                verText = '';
                return
            end

            [~, pn, pe] = fileparts(st.Protocol);
            protoText = [pn pe];

            switch st.Status
                case 'missing'
                    verText = '(missing)';
                    flag = 1;
                case 'outdated'
                    % The recorded version, not the newer one: this column says
                    % what the subject is on. The banner and the tooltip say
                    % what it could be on.
                    verText = st.Version;
                    if isempty(verText), verText = 'not recorded'; end
                    flag = 1;
                case 'pinned'
                    % The held version, with the mark that says it is held on
                    % purpose. Which version the file has moved on to is in the
                    % tooltip, where it belongs: this column says what runs.
                    verText = sprintf('%s (held)', st.Version);
                    flag = 3;
                case 'unknown'
                    verText = 'not recorded';
                    flag = 2;
                otherwise
                    verText = st.Version;
            end
        end

        function showVersionBanner_(self, message)
            % Show or collapse the protocol-version banner above the table.
            %
            % The row height is what toggles, not the children's Visible: an
            % invisible child in a 'fit' row still reserves space, which would
            % leave a permanent gap over every healthy project.
            if ~isfield(self.H,'bannerGrid') || ~isgraphics(self.H.bannerGrid), return, end

            if isempty(message)
                self.H.rightGrid.RowHeight{2} = 0;
                self.H.bannerGrid.Visible = 'off';
                return
            end

            self.H.bannerLabel.Text = message;
            % Nothing to press without a project: protocol memory is per
            % membership, so the All Projects view can report but not fix.
            self.H.bannerButton.Visible = ...
                matlab.lang.OnOffSwitchState(~isempty(self.selectedProject_()));
            self.H.bannerGrid.Visible = 'on';
            self.H.rightGrid.RowHeight{2} = 30;
        end

        function onCheckVersions_(self)
            % Report protocol-version state for the active subjects on screen.
            %
            % Retired members are counted out rather than reported as behind:
            % their protocol is the record of what they ran, and nothing here
            % will move them onto a newer one.
            if isempty(self.Statuses_)
                self.setStatus_('There are no subjects to check.');
                return
            end

            active = ~self.retiredRows_();
            st = self.Statuses_(active);
            nRetired = nnz(~active);
            if isempty(st)
                self.setStatus_(sprintf( ...
                    'Nothing to check: all %d subject(s) shown are retired.', nRetired));
                return
            end

            counts = struct( ...
                'current',  nnz(strcmp({st.Status},'current')), ...
                'outdated', nnz(strcmp({st.Status},'outdated')), ...
                'pinned',   nnz(strcmp({st.Status},'pinned')), ...
                'differs',  nnz(strcmp({st.Status},'differs')), ...
                'unknown',  nnz(strcmp({st.Status},'unknown')), ...
                'missing',  nnz(strcmp({st.Status},'missing')), ...
                'none',     nnz(strcmp({st.Status},'none')));

            lines = {sprintf('%d active subject(s) shown:', numel(st)), ''};
            lines = localCount(lines, counts.current,  'on the current version');
            lines = localCount(lines, counts.outdated, 'behind the protocol saved on disk');
            lines = localCount(lines, counts.pinned,   'held on an earlier version by a revert');
            lines = localCount(lines, counts.differs,  'on a protocol other than the project default');
            lines = localCount(lines, counts.unknown,  'with no version recorded yet');
            lines = localCount(lines, counts.missing,  'whose protocol file is missing');
            lines = localCount(lines, counts.none,     'with no protocol at all');

            behind = st(strcmp({st.Status},'outdated'));
            if ~isempty(behind)
                lines{end+1} = '';
                for i = 1:numel(behind)
                    lines{end+1} = sprintf('%s: %s on record, %s in the file', ...
                        behind(i).Name, behind(i).Version, behind(i).LatestVersion);
                end
                lines{end+1} = '';
                lines{end+1} = 'Protocol > Update All in Project to Latest Version brings them forward.';
            end

            % Listed separately from the ones behind, and without the Update
            % All advice: these are deliberate, and an update is what ends them.
            held = st(strcmp({st.Status},'pinned'));
            if ~isempty(held)
                lines{end+1} = '';
                for i = 1:numel(held)
                    lines{end+1} = sprintf('%s: held on %s, file holds %s', ...
                        held(i).Name, held(i).Version, held(i).LatestVersion);
                end
                lines{end+1} = '';
                lines{end+1} = ['A held subject''s sessions load its version from the ' ...
                    'protocol file''s archive. Updating it releases the hold.'];
            end

            % Said plainly rather than left as a discrepancy between this
            % count and the row count: a retired animal missing from the
            % tally would otherwise read as a bug.
            if nRetired > 0
                lines{end+1} = '';
                lines{end+1} = sprintf( ...
                    '%d retired subject(s) were not checked. Restore one to bring it back in.', ...
                    nRetired);
            end

            uialert(self.H.figure, lines, 'Protocol Versions', 'Icon','info');

            function out = localCount(out, n, what)
                if n > 0, out{end+1} = sprintf('  %d %s', n, what); end
            end
        end

        function onOpenInDesigner_(self)
            % Open the selected subject's protocol in epsych.ProtocolDesigner.
            %
            % The shortest path from "this animal's protocol is wrong" to
            % fixing it. It opens the file the subject would actually run --
            % including an uncommitted override -- rather than the project
            % default, which may be a different file entirely.
            rec = self.selectedRow_();
            if isempty(rec), return, end

            pfn = self.resolveProtocol_(rec.SubjectID);
            if isempty(pfn)
                uialert(self.H.figure, sprintf( ...
                    ['"%s" has no protocol yet. Use Set Protocol for This Row... ' ...
                     'to point it at one first.'], rec.Name), ...
                    'Open in Protocol Designer', 'Icon','info');
                return
            end

            if ~isfile(pfn)
                uialert(self.H.figure, sprintf('The protocol file is missing:\n%s', pfn), ...
                    'Open in Protocol Designer', 'Icon','error');
                return
            end

            try
                epsych.ProtocolDesigner.openFromFile(pfn);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, sprintf('Could not open "%s".\n\n%s', pfn, ME.message), ...
                    'Open in Protocol Designer', 'Icon','error');
                return
            end

            [~, pn, pe] = fileparts(pfn);
            self.setStatus_(sprintf(['Opened %s%s in the Protocol Designer. Refresh (F5) ' ...
                'after saving to see the new version.'], pn, pe));
        end

        function onTableContextMenuOpening_(self, evt)
            % Note the row the right-click landed on, and switch View Data
            % Files... on or off for the session state right now.
            %
            % The state is read here because nothing tells this window when a
            % session starts or stops, so a value updateEnableStates_ saw at the
            % last refresh could be minutes stale.
            self.ContextRow_ = [];
            try
                row = evt.InteractionInformation.Row;
                if ~isempty(row) && row(1) <= numel(self.Rows_)
                    self.ContextRow_ = row(1);
                end
            catch ME
                vprintf(3, 'gui.SubjectManager: cannot resolve the right-clicked row: %s', ME.message)
            end

            running = gui.SessionBrowser.sessionIsRunning(self.RunExpt);
            self.H.cmnu_data_files.Enable = matlab.lang.OnOffSwitchState(~running && ~isempty(self.Rows_));
            if running
                self.H.cmnu_data_files.Text = 'View Data Files... (not while a session runs)';
            else
                self.H.cmnu_data_files.Text = 'View Data Files...';
            end
        end

        function onViewDataFiles_(self)
            % Open gui.SessionBrowser on the subject that was right-clicked,
            % falling back on the selected row for a click that landed off one.
            %
            % Refused while a session runs -- by the browser itself, and again
            % here so the operator gets the reason rather than an error.
            rec = [];
            if ~isempty(self.ContextRow_) && self.ContextRow_ <= numel(self.Rows_)
                rec = self.Rows_(self.ContextRow_);
            end
            if isempty(rec)
                rec = self.selectedRow_();
            end
            if isempty(rec), return, end

            if gui.SessionBrowser.sessionIsRunning(self.RunExpt)
                uialert(self.H.figure, ['A session is running. A subject''s data files ' ...
                    'can be browsed once it has stopped.'], 'View Data Files', 'Icon','info');
                return
            end

            try
                gui.SessionBrowser(rec.Name, Roster = self.Roster, RunExpt = self.RunExpt);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'View Data Files', 'Icon','error');
                return
            end
            self.setStatus_(sprintf('Opened the data files of "%s".', rec.Name));
        end

        % ---- table and filter plumbing ---------------------------------

        function onCellEdit_(self, evt)
            % Handle a tick or a box number typed into the grid.
            if self.Refreshing_, return, end

            row = evt.Indices(1);
            col = evt.Indices(2);
            if row > numel(self.Rows_), return, end
            id = self.Rows_(row).SubjectID;

            switch col
                case 1
                    if evt.NewData
                        self.Checked_ = union(self.Checked_, {id});
                    else
                        self.Checked_ = setdiff(self.Checked_, {id});
                    end

                case 3
                    box = evt.NewData;
                    if isempty(box) || (isnumeric(box) && isnan(box))
                        if self.BoxOverrides_.isKey(id)
                            self.BoxOverrides_.remove(id);
                        end
                    elseif ~isnumeric(box) || box < 1 || box > 16 || box ~= fix(box)
                        % Put the old value back rather than storing nonsense.
                        self.H.table.Data{row, col} = evt.PreviousData;
                        self.setStatus_('Box must be a whole number from 1 to 16, or blank to assign one automatically.');
                        return
                    else
                        self.BoxOverrides_(id) = box;
                    end

                case 7
                    % Written straight to the roster, unlike Box and
                    % Protocol, which are proposals for the next commit: the
                    % setting is the membership's, and it repaints the table.
                    self.onVideoCellEdit_(row, evt);
                    return
            end

            self.updateEnableStates_();
            nChecked = numel(self.checkedIds_());
            self.H.countLabel.Text = sprintf('%d of %d shown \x00B7 %d checked', ...
                numel(self.Rows_), numel(self.Roster.Subjects), nChecked);
        end

        function onSelectionChanged_(self)
            % Row selection changed: re-evaluate what acts on "the selected
            % subject". Without this the row-scoped actions stay as they were
            % at the last refresh, so the first row clicked appears unusable.
            if self.Refreshing_, return, end
            self.updateEnableStates_();
        end

        function onShowArchivedChanged_(self)
            % Persist the toggle, then repopulate the project list.
            if self.Refreshing_, return, end
            try
                setpref(self.PREF_GROUP, 'ShowArchived', self.H.showArchived.Value);
            catch ME
                vprintf(2, ME);
            end
            self.refresh();
        end

        function onProjectChanged_(self)
            % Operator picked a project: remember it, then repopulate.
            if self.Refreshing_, return, end
            self.rememberProject_();
            self.refresh();
        end

        function onFilterChanged_(self, liveValue)
            % Re-filter as the operator types.
            %
            % Called with the in-flight text from ValueChangingFcn on every
            % keystroke, and with nothing from ValueChangedFcn once the edit
            % commits. The keystrokes are stashed instead of assigned back to
            % the field -- see LiveFilter_ -- so nothing interrupts the edit in
            % progress and the whole typed string is searched.
            arguments
                self
                liveValue (1,:) char = ''
            end
            if self.Refreshing_, return, end

            if nargin > 1
                self.LiveFilter_ = string(liveValue);
            else
                self.LiveFilter_ = string.empty;
            end

            % No disk read on a keystroke: re-filtering is a view change over
            % records already in memory, and a roster on a network drive would
            % otherwise be re-read once per character typed.
            self.refresh(Reload = false);
        end

        function onKeyPress_(self, evt)
            % Window-level shortcuts.
            mods = evt.Modifier;
            hasCtrl  = any(strcmp(mods,'control'));
            hasShift = any(strcmp(mods,'shift'));

            switch evt.Key
                case 'f'
                    if hasCtrl, focus(self.H.filter); end
                case 'n'
                    if hasCtrl && hasShift
                        self.onNewProject_();
                    elseif hasCtrl
                        self.onNewSubject_();
                    end
                case 'f5'
                    self.refresh();
                case 'delete'
                    % Deliberately the reversible action: deleting from the
                    % roster is menu-only and confirmed.
                    self.onRemoveFromProject_();
                case 'escape'
                    delete(self);
            end
        end

        % ---- subject actions -------------------------------------------

        function onNewSubject_(self)
            % Create a subject through whichever dialog the session is
            % configured to use, so a lab's custom AddSubjectFcn still applies.
            %
            % Asked before the dialog rather than after it: filling in an animal
            % only to be told there is nowhere to save it would waste the work.
            if ~self.ensureRoster_('adding a subject'), return, end

            reserved = {};
            if ~isempty(self.Roster.Subjects)
                reserved = {self.Roster.Subjects.Name};
            end

            try
                if ~isempty(self.RunExpt) && isvalid(self.RunExpt)
                    % Tell the dialog which boxes are still free so it can mark
                    % the rest; every box stays selectable, and the operator's
                    % answer seeds the Box column rather than being discarded.
                    boxids = self.freeSessionBoxes_();
                    S = self.RunExpt.dispatchAddSubjectFcn_(struct(), boxids, reserved);
                else
                    S = epsych.DefaultSubject.open(struct(), 1:16, 'ReservedNames', reserved);
                end
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'New Subject', 'Icon','error');
                return
            end

            if isempty(S), return, end

            try
                id = self.Roster.addSubject(S);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'New Subject', 'Icon','error');
                return
            end

            % The dialog's box answer is session state, not roster state, so it
            % is carried as an override rather than stored on the record.
            if isa(S,'epsych.Subject') && ~isempty(S.BoxID)
                self.BoxOverrides_(id) = S.BoxID;
            end

            projectId = self.selectedProject_();
            if ~isempty(projectId)
                try
                    self.Roster.assign(id, projectId);
                catch ME
                    vprintf(0, 1, ME);
                end
            end

            self.Checked_ = union(self.Checked_, {id});
            self.refresh();
            self.setStatus_(sprintf('Added subject "%s".', S.Name));
        end

        function onEditSubject_(self)
            % Edit the selected subject's details.
            rec = self.selectedRow_();
            if isempty(rec), return, end

            reserved = {};
            if ~isempty(self.Roster.Subjects)
                names = {self.Roster.Subjects.Name};
                reserved = names(~strcmp(names, rec.Name));
            end

            seed = self.Roster.toSubject(rec.SubjectID);

            try
                if ~isempty(self.RunExpt) && isvalid(self.RunExpt)
                    S = self.RunExpt.dispatchAddSubjectFcn_(seed, 1:16, reserved);
                else
                    S = epsych.DefaultSubject.open(seed, 1:16, 'ReservedNames', reserved);
                end
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Edit Subject', 'Icon','error');
                return
            end

            if isempty(S), return, end

            try
                self.Roster.updateSubject(rec.SubjectID, S);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Edit Subject', 'Icon','error');
                return
            end

            self.refresh();
            self.setStatus_(sprintf('Updated subject "%s".', S.Name));
        end

        function onDeleteSubject_(self)
            % Delete a subject from the roster, after naming what is lost.
            rec = self.selectedRow_();
            if isempty(rec), return, end

            if self.isInSession_(rec.Name)
                uialert(self.H.figure, sprintf( ...
                    ['"%s" is in the current session and cannot be deleted from the ' ...
                     'roster. Remove it from the session first.'], rec.Name), ...
                    'Delete Subject', 'Icon','warning');
                return
            end

            projects = self.Roster.projectsForSubject(rec.SubjectID);
            msg = sprintf('Delete "%s" from the roster?', rec.Name);
            if ~isempty(projects)
                msg = sprintf('%s\n\nIt will be removed from: %s.', msg, ...
                    strjoin({projects.Name}, ', '));
            end
            msg = sprintf(['%s\n\nSaved experiment data is not affected. This cannot ' ...
                'be undone -- consider Retire instead.'], msg);

            answer = uiconfirm(self.H.figure, msg, 'Delete Subject', ...
                'Options', {'Delete','Cancel'}, ...
                'DefaultOption','Cancel', 'CancelOption','Cancel', 'Icon','warning');
            if ~strcmp(answer,'Delete'), return, end

            try
                self.Roster.deleteSubject(rec.SubjectID);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Delete Subject', 'Icon','error');
                return
            end

            self.Checked_ = setdiff(self.Checked_, {rec.SubjectID});
            self.refresh();
            self.setStatus_(sprintf('Deleted "%s" from the roster.', rec.Name));
        end

        function onToggleRetired_(self)
            % Retire the checked subjects from this project, or restore them.
            ids = self.checkedIds_();
            projectId = self.selectedProject_();
            if isempty(ids) || isempty(projectId), return, end

            makeActive = self.checkedAreRetired_();

            for i = 1:numel(ids)
                try
                    self.Roster.setActive(ids{i}, projectId, makeActive);
                catch ME
                    vprintf(0, 1, ME);
                end
            end

            self.refresh();
            if makeActive
                self.setStatus_(sprintf('Restored %d subject(s).', numel(ids)));
            else
                self.setStatus_(sprintf(['Retired %d subject(s). Tick "Show retired" ' ...
                    'and press Restore to undo.'], numel(ids)));
            end
        end

        function onAddToProject_(self)
            % Enrol the checked subjects in the selected project.
            ids = self.checkedIds_();
            projectId = self.selectedProject_();
            if isempty(ids) || isempty(projectId), return, end

            for i = 1:numel(ids)
                try
                    self.Roster.assign(ids{i}, projectId);
                catch ME
                    vprintf(0, 1, ME);
                end
            end

            self.refresh();
            self.setStatus_(sprintf('Added %d subject(s) to the project.', numel(ids)));
        end

        function onRemoveFromProject_(self)
            % Take the checked subjects out of the selected project.
            ids = self.checkedIds_();
            projectId = self.selectedProject_();
            if isempty(ids) || isempty(projectId), return, end

            p = self.Roster.findProject(projectId);
            pName = projectId;
            if ~isempty(p), pName = p.Name; end

            answer = uiconfirm(self.H.figure, sprintf( ...
                ['Remove %d subject(s) from "%s"?\n\nThey stay in the roster and in ' ...
                 'their other projects.'], numel(ids), pName), ...
                'Remove from Project', ...
                'Options', {'Remove','Cancel'}, ...
                'DefaultOption','Cancel', 'CancelOption','Cancel', 'Icon','question');
            if ~strcmp(answer,'Remove'), return, end

            for i = 1:numel(ids)
                try
                    self.Roster.unassign(ids{i}, projectId);
                catch ME
                    vprintf(0, 1, ME);
                end
            end

            self.refresh();
            self.setStatus_(sprintf('Removed %d subject(s) from "%s".', numel(ids), pName));
        end

        function onSetProtocol_(self, allChecked)
            % Point one row, or every checked row, at a protocol file.
            if allChecked
                ids = self.checkedIds_();
            else
                rec = self.selectedRow_();
                ids = {};
                if ~isempty(rec), ids = {rec.SubjectID}; end
            end
            if isempty(ids)
                self.setStatus_('Select or tick a subject first.');
                return
            end

            start = getpref('ep_RunExpt_Setup','PDir',cd);
            if ~isfolder(start), start = cd; end

            [fn, pn] = uigetfile( ...
                {'*.eprot','Protocol Files (*.eprot)'; '*.*','All Files (*.*)'}, ...
                'Select Protocol', start);
            if isequal(fn, 0), return, end

            setpref('ep_RunExpt_Setup','PDir', pn);
            pfn = fullfile(pn, fn);

            for i = 1:numel(ids)
                self.ProtocolOverrides_(ids{i}) = pfn;
            end

            self.refresh();
            self.setStatus_(sprintf('Protocol set for %d subject(s): %s', numel(ids), fn));
        end

        function onEditMembership_(self)
            % Open the session settings of the selected row's membership in
            % the current project. The context-menu twin of the Subject-menu
            % item; both need a project context, because session settings are
            % per-membership.
            projectId = self.selectedProject_();
            if isempty(projectId)
                self.setStatus_('Select a project first: session settings live on the membership.');
                return
            end

            rec = self.selectedRow_();
            if isempty(rec), return, end

            m = self.Roster.findMembership(rec.SubjectID, projectId);
            if isempty(m)
                uialert(self.H.figure, sprintf( ...
                    '"%s" is not a member of this project.', rec.Name), ...
                    'Session Settings', 'Icon','warning');
                return
            end

            p = self.Roster.findProject(projectId);
            pName = projectId;
            if ~isempty(p), pName = p.Name; end

            M = self.membershipDialog_(m, Title = sprintf( ...
                'Session Settings - %s in %s', rec.Name, pName));
            if isempty(M), return, end

            try
                self.Roster.updateMembership(rec.SubjectID, projectId, M);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Session Settings', 'Icon','error');
                return
            end

            self.refresh();
            self.setStatus_(sprintf('Updated session settings for "%s".', rec.Name));
        end

        function onEditParameterDefaults_(self, fromContextMenu)
            % Open gui.ParameterDefaultsEditor on a row in the current
            % project: the right-clicked one from the table's menu, else the
            % selected one. Needs a project for the same reason Session
            % Settings does: the defaults are the membership's, and the
            % parameter names come from its protocol.
            % Only the table's own menu may use ContextRow_: it is left over
            % from the last right-click, which the menu bar knows nothing of.
            rec = [];
            if fromContextMenu && ~isempty(self.ContextRow_) && self.ContextRow_ <= numel(self.Rows_)
                rec = self.Rows_(self.ContextRow_);
            end
            if isempty(rec)
                rec = self.selectedRow_();
            end
            if isempty(rec)
                % The toolbar tool is never greyed, so say why nothing opened.
                uialert(self.H.figure, 'Select a subject first.', ...
                    'Parameter Defaults', 'Icon','info');
                return
            end

            projectId = self.selectedProject_();
            if isempty(projectId)
                uialert(self.H.figure, ['Select a project first: parameter defaults ' ...
                    'live on the subject''s membership in it.'], ...
                    'Parameter Defaults', 'Icon','info');
                return
            end

            if isempty(self.Roster.findMembership(rec.SubjectID, projectId))
                uialert(self.H.figure, sprintf( ...
                    '"%s" is not a member of this project.', rec.Name), ...
                    'Parameter Defaults', 'Icon','warning');
                return
            end

            try
                E = gui.ParameterDefaultsEditor.open(self.Roster, rec.SubjectID, projectId, ...
                    RunExpt = self.RunExpt);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Parameter Defaults', 'Icon','error');
                return
            end

            % One listener per editor, however many times it is raised; a
            % closed editor's listener is dropped on the next open.
            keep = cellfun(@(L) isvalid(L) && all(cellfun(@isvalid, L.Source)), self.DefaultsListeners_);
            self.DefaultsListeners_ = self.DefaultsListeners_(keep);
            if ~any(cellfun(@(L) L.Source{1} == E, self.DefaultsListeners_))
                self.DefaultsListeners_{end+1} = listener(E, 'DefaultsSaved', ...
                    @(src, ~) self.onParameterDefaultsSaved_(src));
            end
            self.setStatus_(sprintf('Editing the parameter defaults of "%s".', rec.Name));
        end

        function onParameterDefaultsSaved_(self, editor)
            % The Settings column counts defaults, so repaint once they land.
            if ~isvalid(self) || ~isfield(self.H, 'figure') || ~isgraphics(self.H.figure)
                return
            end
            self.refresh();
            self.setStatus_(sprintf('Saved the parameter defaults of "%s".', editor.SubjectName));
        end

        function onReapplyTemplate_(self)
            % Stamp the project's current template onto the checked
            % memberships: the named fix for the commit-time mismatch refusal,
            % and the migration story for memberships written before they
            % carried session settings.
            projectId = self.selectedProject_();
            ids = self.checkedIds_();
            % Say why nothing happened: this menu item silently doing nothing
            % is how a rig ran the generic GUI for a day.
            if isempty(projectId)
                self.setStatus_(['Select a project first: templates are ' ...
                    'per-project, so there is nothing to re-apply in All Subjects.']);
                return
            end
            if isempty(ids)
                self.setStatus_('Check the subjects to re-apply the template to first.');
                return
            end

            p = self.Roster.findProject(projectId);
            pName = projectId;
            if ~isempty(p), pName = p.Name; end

            answer = uiconfirm(self.H.figure, sprintf( ...
                ['Copy the current "%s" session-defaults template onto %d checked ' ...
                 'subject(s)?\n\nAny per-subject session settings they carry are ' ...
                 'replaced.'], pName, numel(ids)), ...
                'Re-apply Project Template', ...
                'Options', {'Re-apply','Cancel'}, ...
                'DefaultOption','Re-apply', 'CancelOption','Cancel', 'Icon','question');
            if ~strcmp(answer,'Re-apply'), return, end

            try
                rep = self.Roster.reapplyTemplate(ids, projectId);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Re-apply Project Template', 'Icon','error');
                return
            end

            self.refresh();
            self.setStatus_(rep.message);
        end

        % ---- webcam recording ------------------------------------------

        function onSetRecordVideo_(self, scope, value)
            % Set the automatic webcam recording of the checked memberships
            % ('checked') or of every member of the project ('project').
            %
            % value is true (record), false (do not), or NaN (follow the
            % session window's Record Video toggle). The project-wide form
            % confirms first, because it reaches subjects the operator cannot
            % see -- filtered out, unticked, or retired.
            projectId = self.selectedProject_();
            if isempty(projectId)
                self.setStatus_(['Select a project first: webcam recording is set ' ...
                    'on each subject''s membership in a project.']);
                return
            end

            p = self.Roster.findProject(projectId);
            pName = projectId;
            if ~isempty(p), pName = p.Name; end

            try
                switch scope
                    case 'checked'
                        ids = self.checkedIds_();
                        if isempty(ids)
                            self.setStatus_('Check the subjects to set webcam recording for first.');
                            return
                        end
                        rep = self.Roster.setRecordVideo(ids, projectId, value);

                    case 'project'
                        n = numel(self.Roster.subjectsInProject(projectId, IncludeRetired = true));
                        if n == 0
                            self.setStatus_(sprintf('"%s" has no subjects to set.', pName));
                            return
                        end
                        answer = uiconfirm(self.H.figure, sprintf( ...
                            ['Set all %d subject(s) in "%s" to %s?\n\nRetired subjects ' ...
                             'are included. A subject added to the project later follows ' ...
                             'the rig toggle until it is set.'], n, pName, localVideoPhrase(value)), ...
                            'Webcam Recording for All Subjects', ...
                            'Options', {'Apply','Cancel'}, ...
                            'DefaultOption','Apply', 'CancelOption','Cancel', 'Icon','question');
                        if ~strcmp(answer, 'Apply'), return, end
                        rep = self.Roster.setRecordVideo([], projectId, value, AllMembers = true);
                end
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Webcam Recording', 'Icon','error');
                return
            end

            self.refresh();
            self.setStatus_(self.recordVideoMessage_(rep));
        end

        function onVideoCellEdit_(self, row, evt)
            % A choice made in the Video column: write it to that row's
            % membership, or put the cell back and say why not.
            projectId = self.selectedProject_();
            k = find(strcmp(self.VIDEO_CHOICES, char(string(evt.NewData))), 1);
            if isempty(projectId) || isempty(k)
                self.H.table.Data{row, 7} = evt.PreviousData;
                self.setStatus_(['Select a project first: webcam recording is set ' ...
                    'on each subject''s membership in a project.']);
                return
            end

            rec = self.Rows_(row);
            try
                rep = self.Roster.setRecordVideo({rec.SubjectID}, projectId, self.VIDEO_VALUES(k));
            catch ME
                vprintf(0, 1, ME);
                self.H.table.Data{row, 7} = evt.PreviousData;
                uialert(self.H.figure, ME.message, 'Webcam Recording', 'Icon','error');
                return
            end

            self.refresh();
            self.setStatus_(self.recordVideoMessage_(rep));
        end

        function msg = recordVideoMessage_(self, rep)
            % The status line after a webcam-recording change, naming any
            % changed subject already in the open session: the setting is read
            % when a subject is ADDED, so those are not affected until they are
            % added again -- the Record Video toggle covers this session.
            msg = rep.message;
            if ~rep.ok || isempty(rep.updated), return, end

            names = {rep.updated.Name};
            live = names(cellfun(@(n) self.isInSession_(n), names));
            if isempty(live), return, end

            msg = sprintf(['%s %s already in the open session: add again to apply, ' ...
                'or use its Record Video toggle.'], msg, strjoin(live, ', '));
        end

        function txt = videoCell_(self, mrec)
            % The Video column's text for one membership, or '' with none
            % (the All Projects view, where a subject's projects may disagree).
            txt = '';
            if isempty(mrec), return, end

            v = epsych.SubjectRoster.recordVideoSetting(mrec.RecordVideo);
            k = find(self.VIDEO_VALUES == v, 1);
            if isempty(k), k = 1; end   % NaN never compares equal: the rig toggle
            txt = self.VIDEO_CHOICES{k};
        end

        % ---- project actions -------------------------------------------

        function onNewProject_(self)
            % Creating the first project is where a roster stops being
            % hypothetical, so it is the natural moment to demand a file.
            if ~self.ensureRoster_('creating a project'), return, end

            % Every session default is seeded empty here and filled in by the
            % dialog, which knows both the recently-used values and this
            % machine's own settings; NaN is the record's "no period yet".
            seed = struct('Name','', 'Notes','', 'Investigator','', ...
                'IACUCProtocol','', 'DefaultProtocol','', 'DefaultDataPath','', ...
                'SavingFcn','', ...
                'TimerPeriod',NaN, 'VideoRootDir','', ...
                'IntanRootDir','', 'IntanSettingsFile','', ...
                'BehaviorGUI','', 'Archived',false, ...
                'RecordBuffers',NaN, 'RecordStimulusSettings',NaN);
            % Assigned rather than passed to struct() above: an empty
            % struct-array value would make struct() return a 0x0 seed.
            seed.Links = epsych.SubjectRoster.emptyLink();

            P = self.projectDialog_(seed);
            if isempty(P), return, end

            try
                id = self.Roster.addProject(P.Name, Notes = P.Notes, ...
                    Investigator = P.Investigator, ...
                    IACUCProtocol = P.IACUCProtocol, ...
                    DefaultProtocol = P.DefaultProtocol, ...
                    DefaultDataPath = P.DefaultDataPath, ...
                    SavingFcn = P.SavingFcn, ...
                    TimerPeriod = P.TimerPeriod, ...
                    VideoRootDir = P.VideoRootDir, ...
                    IntanRootDir = P.IntanRootDir, ...
                    IntanSettingsFile = P.IntanSettingsFile, ...
                    BehaviorGUI = P.BehaviorGUI, ...
                    RecordBuffers = P.RecordBuffers, ...
                    RecordStimulusSettings = P.RecordStimulusSettings, ...
                    Links = P.Links, ...
                    Archived = P.Archived);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'New Project', 'Icon','error');
                return
            end

            self.refresh();
            % Programmatic selection, so rememberProject_ is called explicitly
            % rather than through the listbox callback.
            self.H.projectList.Value = id;
            self.rememberProject_();
            self.refresh();
            self.setStatus_(sprintf('Created project "%s".', P.Name));
        end

        function onEditProject_(self)
            id = self.selectedProject_();
            if isempty(id), return, end

            seed = self.Roster.findProject(id);
            if isempty(seed), return, end

            P = self.projectDialog_(seed);
            if isempty(P), return, end

            try
                self.Roster.updateProject(id, P);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Edit Project', 'Icon','error');
                return
            end

            self.refresh();
            self.setStatus_(sprintf('Updated project "%s".', P.Name));
        end

        function onCopyProject_(self)
            % Start a project from one that already works.
            %
            % Two dialogs, in this order on purpose: what to do about the
            % subjects is asked first, because it is the only question the edit
            % dialog cannot show, and then the copy itself is put up for editing
            % before a single record is written -- the operator names it, points
            % it at next phase's protocol, and sees every inherited setting.
            id = self.selectedProject_();
            if isempty(id), return, end

            src = self.Roster.findProject(id);
            if isempty(src), return, end

            nActive  = numel(self.Roster.subjectsInProject(id));
            nRetired = numel(self.Roster.subjectsInProject(id, IncludeRetired = true)) - nActive;

            % Nothing to decide when the project is empty, so it is not asked.
            withSubjects = false;
            if nActive > 0
                msg = sprintf(['Copy "%s" into a new project: its notes, default ' ...
                    'protocol, and every session default come along.\n\nIts %d ' ...
                    'active subject(s) can come too. They stay in "%s" as well -- ' ...
                    'a subject can be in both -- and each keeps the protocol it ' ...
                    'is on.'], src.Name, nActive, src.Name);
                if nRetired > 0
                    msg = sprintf(['%s\n\n%d retired member(s) are left behind ' ...
                        'either way.'], msg, nRetired);
                end

                answer = uiconfirm(self.H.figure, msg, 'Copy Project', ...
                    'Options', {'Copy with Subjects','Settings Only','Cancel'}, ...
                    'DefaultOption','Copy with Subjects', 'CancelOption','Cancel', ...
                    'Icon','question');
                if strcmp(answer,'Cancel'), return, end
                withSubjects = strcmp(answer,'Copy with Subjects');
            end

            seed = src;
            seed.Name = self.uniqueProjectName_(src.Name);
            % A copy is made to start work; inheriting Archived would hide it.
            seed.Archived = false;

            P = self.projectDialog_(seed, Title = 'Copy Project');
            if isempty(P), return, end

            try
                newId = self.Roster.copyProject(id, P.Name, ...
                    IncludeSubjects = withSubjects, ...
                    Notes = P.Notes, ...
                    Investigator = P.Investigator, ...
                    IACUCProtocol = P.IACUCProtocol, ...
                    DefaultProtocol = P.DefaultProtocol, ...
                    DefaultDataPath = P.DefaultDataPath, ...
                    SavingFcn = P.SavingFcn, ...
                    TimerPeriod = P.TimerPeriod, ...
                    VideoRootDir = P.VideoRootDir, ...
                    IntanRootDir = P.IntanRootDir, ...
                    IntanSettingsFile = P.IntanSettingsFile, ...
                    BehaviorGUI = P.BehaviorGUI, ...
                    RecordBuffers = P.RecordBuffers, ...
                    RecordStimulusSettings = P.RecordStimulusSettings, ...
                    Links = P.Links, ...
                    Archived = P.Archived);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Copy Project', 'Icon','error');
                return
            end

            self.refresh();
            % Programmatic selection, so rememberProject_ is called explicitly
            % rather than through the listbox callback.
            self.H.projectList.Value = newId;
            self.rememberProject_();
            self.refresh();

            if withSubjects
                self.setStatus_(sprintf('Copied "%s" to "%s" with %d subject(s).', ...
                    src.Name, P.Name, numel(self.Roster.subjectsInProject(newId))));
            else
                self.setStatus_(sprintf('Copied the settings of "%s" to "%s".', ...
                    src.Name, P.Name));
            end
        end

        function name = uniqueProjectName_(self, base)
            % A name the copy dialog can open on: "Study" -> "Study (copy)",
            % then "Study (copy 2)". Proposed rather than imposed -- the
            % operator renames it in the dialog -- but it must not collide, or
            % the first thing they see is a duplicate-name warning.
            name = sprintf('%s (copy)', base);
            n = 2;
            while ~isempty(self.Roster.findProject(name))
                name = sprintf('%s (copy %d)', base, n);
                n = n + 1;
            end
        end

        function onDeleteProject_(self)
            id = self.selectedProject_();
            if isempty(id), return, end

            p = self.Roster.findProject(id);
            if isempty(p), return, end

            n = numel(self.Roster.subjectsInProject(id, IncludeRetired = true));
            answer = uiconfirm(self.H.figure, sprintf( ...
                ['Delete the project "%s"?\n\nIts %d subject(s) stay in the roster; ' ...
                 'only their membership in this project is removed.'], p.Name, n), ...
                'Delete Project', ...
                'Options', {'Delete','Cancel'}, ...
                'DefaultOption','Cancel', 'CancelOption','Cancel', 'Icon','warning');
            if ~strcmp(answer,'Delete'), return, end

            try
                self.Roster.deleteProject(id);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Delete Project', 'Icon','error');
                return
            end

            self.H.projectList.Value = '';
            self.rememberProject_();
            self.refresh();
            self.setStatus_(sprintf('Deleted project "%s"; its subjects were kept.', p.Name));
        end

        % ---- file actions ----------------------------------------------

        function tf = chooseRosterFile_(self, mode)
            % Open an existing roster or create a new one, and show it. Shared
            % by the File menu, the toolbar, the Change... button and
            % ensureRoster_, which needs the answer rather than just the side
            % effect. mode is "ask" (put the question first), "open" or
            % "create"; see gui.chooseRosterFile for why they are separate.
            arguments
                self
                mode (1,1) string = "ask"
            end
            tf = false;

            % Nothing configured yet means nowhere obvious to start. The
            % session's data path is the best guess available -- it is already
            % somewhere this operator writes -- but only as a starting folder;
            % the choice itself stays theirs.
            startDir = '';
            if ~isempty(self.RunExpt) && isvalid(self.RunExpt)
                startDir = char(self.RunExpt.DefaultDataPath);
            end

            [file, mode] = gui.chooseRosterFile(self.H.figure, Mode = mode, ...
                Current = epsych.SubjectRoster.configuredFile(), StartFolder = startDir);
            if isempty(file), return, end

            try
                report = epsych.SubjectRoster.setConfiguredFile(file);
                self.Roster = epsych.SubjectRoster(report.FilePath);
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Roster File', 'Icon','error');
                return
            end

            self.Checked_ = {};
            self.BoxOverrides_.remove(self.BoxOverrides_.keys);
            self.ProtocolOverrides_.remove(self.ProtocolOverrides_.keys);
            self.H.projectList.Value = '';

            self.restoreProject_();
            self.refresh();

            if strcmp(mode, 'create') && ~report.Existed
                self.setStatus_(sprintf(['New roster: %s -- the file is created ' ...
                    'when the first record is saved.'], report.FilePath));
            else
                self.setStatus_(sprintf('Opened roster: %s', report.FilePath));
            end

            tf = true;
        end

        function onExportCsv_(self)
            if isempty(self.Roster.Subjects)
                self.setStatus_('There is nothing to export.');
                return
            end

            [~, base] = fileparts(self.Roster.FilePath);
            [fn, pn] = uiputfile({'*.csv','Comma-Separated Values (*.csv)'}, ...
                'Export Roster', [base '.csv']);
            if isequal(fn, 0), return, end

            try
                writetable(self.Roster.exportTable(), fullfile(pn, fn));
            catch ME
                vprintf(0, 1, ME);
                uialert(self.H.figure, ME.message, 'Export CSV', 'Icon','error');
                return
            end

            self.setStatus_(sprintf('Exported to %s', fullfile(pn, fn)));
        end

        % ---- shared helpers ---------------------------------------------

        function rec = selectedRow_(self)
            % Subject record under the table selection, or [].
            rec = [];
            sel = self.H.table.Selection;
            if isempty(sel) || isempty(self.Rows_)
                self.setStatus_('Select a subject first.');
                return
            end
            row = sel(1);
            if row > numel(self.Rows_), return, end
            rec = self.Rows_(row);
        end

        function tf = isInSession_(self, name)
            % True when a subject of this name is in the open session.
            tf = false;
            if isempty(self.RunExpt) || ~isvalid(self.RunExpt), return, end
            C = self.RunExpt.CONFIG;
            if isempty(C) || ~isa(C(1).SUBJECT,'epsych.Subject'), return, end
            tf = any(strcmpi(name, arrayfun(@(c) c.SUBJECT.Name, C, 'uni', 0)));
        end

        function boxids = freeSessionBoxes_(self)
            % Boxes the open session has not already claimed.
            boxids = 1:16;
            if isempty(self.RunExpt) || ~isvalid(self.RunExpt), return, end
            C = self.RunExpt.CONFIG;
            if isempty(C) || ~isa(C(1).SUBJECT,'epsych.Subject'), return, end
            boxids = setdiff(boxids, arrayfun(@(c) c.SUBJECT.BoxID, C));
            if isempty(boxids), boxids = 1:16; end
        end

    end

end

function fields = localProjectFields(p)
% The info card's label/value rows for one project: {label, value, tooltip,
% value colour, folder}.
%
% The labels are short because the card is a narrow column and the label
% column is fixed: the value is what an operator scans for, and a label wide
% enough to say "Default protocol" would take that width from it. What the
% short label leaves out goes in the tooltip.
%
% A non-empty fifth column makes the row a hyperlink onto that folder. It is
% the path as configured, not the row's text, so a row is free to abbreviate.
NORMAL = [0.13 0.15 0.18];
MUTED  = [0.45 0.48 0.52];
FLAG   = [0.62 0.35 0.02];

OPENS = ['\n\nClick to open this folder; you will be offered the chance to ' ...
    'create it if it is not there yet.'];

fields = cell(0,5);

if p.Archived
    fields(end+1,:) = {'Status', 'Archived', ...
        'Hidden from the project list; its subjects and their protocols are untouched.', FLAG, ''};
end
if ~isempty(p.Investigator)
    fields(end+1,:) = {'Investigator', p.Investigator, '', NORMAL, ''};
end
if ~isempty(p.IACUCProtocol)
    fields(end+1,:) = {'IACUC', p.IACUCProtocol, ...
        'Animal-use protocol number, recorded here and never enforced.', NORMAL, ''};
end

if isempty(p.DefaultProtocol)
    fields(end+1,:) = {'Protocol', '(none)', ...
        'No default protocol: a new member joins with none.', MUTED, ''};
else
    [~, pn, pe] = fileparts(p.DefaultProtocol);
    fields(end+1,:) = {'Protocol', [pn pe], ...
        sprintf('Default protocol for members of this project:\n%s', p.DefaultProtocol), NORMAL, ''};
end

% The three recording roots, each opening in the file manager. Named
% individually rather than folded into the Template line below, because a
% path is the one session default an operator goes looking for -- to check
% where last night's data landed, or to put a settings file beside it.
if ~isempty(p.DefaultDataPath)
    fields(end+1,:) = {'Data path', p.DefaultDataPath, ...
        sprintf(['Session data is written to <path>\\<subject>\\.\n%s' OPENS], ...
        p.DefaultDataPath), NORMAL, p.DefaultDataPath};
end
if ~isempty(p.VideoRootDir)
    fields(end+1,:) = {'Video path', p.VideoRootDir, ...
        sprintf(['Root for webcam recordings.\n%s' OPENS], p.VideoRootDir), ...
        NORMAL, p.VideoRootDir};
end
if ~isempty(p.IntanRootDir)
    fields(end+1,:) = {'Intan path', p.IntanRootDir, ...
        sprintf(['Root for Intan RHX recordings.\n%s' OPENS], p.IntanRootDir), ...
        NORMAL, p.IntanRootDir};
end

% Named even when unset: this is where the behavior GUI is configured now, so
% the card has to say so rather than stay silent.
if isempty(p.BehaviorGUI)
    fields(end+1,:) = {'Behavior GUI', '(built-in default)', ...
        'This project stamps no behavior GUI; the session runs the built-in default.', MUTED, ''};
elseif strcmpi(p.BehaviorGUI, epsych.SubjectRoster.BEHAVIORGUI_NONE)
    fields(end+1,:) = {'Behavior GUI', '(none)', ...
        'Members of this project run no behavior GUI.', MUTED, ''};
else
    fields(end+1,:) = {'Behavior GUI', p.BehaviorGUI, '', NORMAL, ''};
end

rest = localSessionDefaults(p);
if ~isempty(rest)
    fields(end+1,:) = {'Template', rest, ...
        'Session settings stamped onto a membership when a subject joins.', NORMAL, ''};
end
end

% -----------------------------------------------------------------------
function txt = localSessionDefaults(p)
% The rest of the session-defaults template on one line, or '' when it names
% none of them.
%
% Only the fields that are set: an older project, or one made by a script,
% stamps "inherit the built-in default", and listing those as blanks would
% read as "this project clears them".
%
% The video and Intan roots are absent because they have rows of their own
% now; naming them here as well would say the same thing twice.
txt = '';

parts = {};
if ~isempty(p.SavingFcn),   parts{end+1} = sprintf('save %s', p.SavingFcn); end
if ~isnan(p.TimerPeriod),   parts{end+1} = sprintf('timer %.4g s', p.TimerPeriod); end
% Reported although no dialog sets them any more: an older project, or one a
% script configured, can still carry a custom trial loop, and the card is then
% the only place that says so.
if ~isempty(p.TimerStartFcn) || ~isempty(p.TimerRunTimeFcn) ...
        || ~isempty(p.TimerStopFcn) || ~isempty(p.TimerErrorFcn)
    parts{end+1} = 'custom timer functions';
end
if ~isempty(p.IntanSettingsFile), parts{end+1} = 'Intan settings'; end
% Named only when they depart from what every session used to record: the
% card says what is particular to this study.
if ~epsych.SubjectRoster.sessionFlagValue('RecordBuffers', p.RecordBuffers)
    parts{end+1} = 'buffers not recorded';
end
if epsych.SubjectRoster.sessionFlagValue('RecordStimulusSettings', p.RecordStimulusSettings)
    parts{end+1} = 'stimuli recorded as settings';
end

if ~isempty(parts)
    txt = strjoin(parts, ', ');
end
end

function s = localVideoPhrase(value)
% What a webcam-recording value does, worded for a confirmation question.
v = epsych.SubjectRoster.recordVideoSetting(value);
if isnan(v)
    s = 'follow the session window''s Record Video toggle';
elseif v == 1
    s = 'record webcam video automatically';
else
    s = 'not record webcam video';
end
end
