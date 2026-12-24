classdef RunExpt < handle
    % Run and manage experiment sessions from the main RunExpt GUI.
    %
    % Constructing epsych.RunExpt creates or reuses the session window,
    % assembles the session from a roster project when one is named, and
    % coordinates CONFIG, FUNCS, and RUNTIME state for the active run.
    %
    % Important properties:
    %   CONFIG   - Per-subject protocol and runtime configuration entries.
    %   FUNCS    - Callback names for saving, timers, and auxiliary GUIs.
    %   RUNTIME  - Shared epsych.Runtime state for the active session.
    %
    % Documentation: documentation/overviews/RunExpt_GUI_Overview.md
    % See also: epsych.Runtime, ep_ExperimentDesign, ep_CompiledProtocolTrials.

    % Observable so a window that is only usable between sessions can follow
    % the state instead of re-checking it at every click (gui.SessionBrowser).
    properties (SetObservable)
        STATE (1,1) PRGMSTATE = PRGMSTATE.NOCONFIG                                              % Current experiment program state
    end

    properties
        H                                                                                        % Handles to UI components and figures
        % One element per subject. Declared (1,:) rather than (1,1) because
        % AddSubject appends via CONFIG(numel+1); a scalar constraint here made
        % every multi-subject session fail with "Value must be a scalar".
        % ROSTER is where a roster subject came from (see
        % epsych.ParameterDefaults.rosterLink): what a Run reads its parameter
        % defaults through, and what those defaults replaced last run. [] for a
        % subject that did not come from a roster.
        CONFIG (1,:) struct = struct('SUBJECT',[],'PROTOCOL',[],'RUNTIME',[],'protocol_fn',[],'ROSTER',[])  % Per-subject configuration array; each element holds SUBJECT, PROTOCOL, RUNTIME, protocol_fn, and ROSTER
        FUNCS (1,1) struct = struct()                                                            % Preference-backed callback function names for saving, timers, and GUI
        RUNTIME (1,1) epsych.Runtime = epsych.Runtime                                           % Shared runtime state passed to all callbacks during the session
        DefaultDataPath (1,1) string = cd                                                          % Default directory for saving experiment data
        % Recording locations in force for THIS session. Seeded from the
        % per-machine preferences at construction and overwritten by a project
        % when its subjects are added (epsych.SubjectRoster.assignToSession), so
        % a study's paths travel with the study while the rig's own defaults
        % survive in the preferences for the next session. An empty field still
        % means "fall back to DefaultDataPath", exactly as the preference did.
        PATHS (1,1) struct = struct('VideoRootDir','','IntanRootDir','','IntanSettingsFile','') % Session-level video and Intan recording paths
        IsClosing (1,1) logical = false                                                         % True while the close sequence is in progress; prevents re-entrant callbacks

        % Stop the session when ANY interface reports Idle, on a session with
        % more than one interface. Off by default, because it never has been
        % on there: the check this class always made,
        %   any(get(Interfaces,'mode') == hw.DeviceState.Idle)
        % only ever worked for a session with ONE interface. On a mixed
        % array -- software plus hardware, i.e. every real rig -- get()
        % returns a cell of EMPTY values without calling any backend's
        % get.mode (measured, R2024b), so the comparison was always false.
        % Turning this on is therefore a change in when sessions stop, and
        % each backend in the protocol must report a run state while it runs
        % (see hardwareIdle_). Set from preference EPsych/StopOnIdleHardware
        % at every Run when that preference exists.
        StopOnIdleHardware (1,1) logical = false
    end

    % Whether THIS session records webcam video, which is what the Record Video
    % toolbar toggle shows. Seeded from the rig preference ('EnableRecording')
    % at construction; the toggle sets both. Adding roster subjects sets only
    % this, from their memberships' RecordVideo (see
    % epsych.SubjectRoster.assignToSession), so an animal that must be filmed
    % is filmed without the operator remembering to press the toggle, and the
    % rig's own choice survives in the preference for the next session.
    % SetAccess private so nothing can change it without the toggle following.
    properties (SetAccess = private)
        RecordVideo (1,1) logical = false                                                       % Session's webcam-recording choice; see applyRecordVideo_
    end

    properties (Access = private)
        VlcRecorder_ = []          % Lazily-created hw.VlcRecorder backing the webcam setup dialog
        VlcRecorderSetupGUI_ = []  % Currently-open gui.VlcRecorderSetup instance, if any
        VideoRecordingActive_ (1,1) logical = false  % True only while a run-owned VLC recording is in progress
        VideoLiveViewActive_ (1,1) logical = false   % True only while a display-only (non-recording) VLC view is open
        % Last STATE announced on the status bar, so a repeated UpdateGUIstate
        % refresh does not overwrite the more specific message an action posted.
        LastStatusState_ (1,1) PRGMSTATE = PRGMSTATE.NOCONFIG
        StatusStateReported_ (1,1) logical = false   % False until the first state message is posted
        % An I/O benchmark (LaunchHardwareBenchmark) holds the MATLAB thread.
        % While it does, Run/Preview/Pause and the 'setup' items are locked and
        % Stop means "stop the benchmark", not "stop the session".
        BenchmarkRunning_ (1,1) logical = false
        BenchmarkStopRequested_ (1,1) logical = false
        BenchmarkLastYield_ (1,1) uint64 = uint64(0)   % tic of the last drawnow the benchmark's Stop poll made
        IdleCheckTic_ = []   % tic of the last all-interface idle check (hardwareIdle_); empty = check next tick
    end

    methods
        ok = LocateProtocol(self, pfn)  % Validate and register protocol file pfn; ok is true on success
        AddSubject(self, S)             % Append subject struct S to CONFIG
        RemoveSubject(self, idx)        % Remove subject at index idx from CONFIG

        DefineAddSubject(self, a)       % Set the add-subject callback function name
        DefineLogPath(self)             % Set the directory +granary writes daily error logs to

        OpenCustomizeDialog(self)       % Open the Customize Settings dialog for this machine's settings (the membership owns the rest)
        OpenSelfTest(self)              % Open the pre-flight self-test window
        OpenParameterDebugger(self)     % Open the parameter debugger window
        OpenMetricsExplorer(self)       % Open the psychophysics metrics explorer window
        OpenSubjectManager(self)        % Open the Subjects & Projects manager window
        OpenQuickAddSubjects(self)      % Open the quick Add Subjects dialog (one project, tick and add)
        OpenSessionForReview(self, datafile) % Reopen a saved session in its behavior GUI
        ShowSubjectInManager(self, idx) % Open the manager with the selected session subject revealed
        DefineRosterFile(self, mode)    % Open or create the subject roster (.esub) this rig uses
        EditSubjectDetails(self, idx)   % Edit a session subject's details, writing back to the roster

        % Public because it is a pure UI refresh with no invariant to protect,
        % and epsych.SelfTest drives it to verify the control-enable contract.
        UpdateGUIstate(self)            % Refresh all UI control states to match current STATE

        ToggleVideoLiveView(self)       % Show/hide the webcam stream without recording it

        % Public so custom behavior GUIs, save functions, and trial selectors can
        % report their own progress in the session window.
        setStatus(self, message, nextStep)  % Post a message to the status bar

        function self = RunExpt(project, opts)
            % self = RunExpt()
            % self = RunExpt(project)
            % self = RunExpt(project, Name=Value)
            % Create or reactivate the main experiment control window.
            %
            % Naming a project assembles the whole session from the roster:
            % its subjects, each one's protocol and box, and the session
            % settings each membership carries. There are no config options
            % at launch time by design -- the project names the grouping, and
            % config rides each subject's membership.
            %
            %   epsych.RunExpt("Aversive Detection", Subjects=["M1","M2"], Run=true)
            %
            % Parameters:
            %	project	- Roster project Name or ProjectID; "" opens an empty session.
            %	Name-Value options:
            %		Subjects            - Subject Names/IDs to commit (default: the
            %		                      project's non-retired members).
            %		Boxes               - Per-subject BoxID, NaN auto-assigns.
            %		Protocols           - Per-subject .eprot path, '' resolves from
            %		                      protocol memory.
            %		RosterFile          - .esub to read (default: the configured one).
            %		Verbosity           - Override global verbosity level (nonnegative integer).
            %		ReuseExisting       - Reuse an active RunExpt instance when available.
            %		CleanupStaleFigures - Remove duplicate/stale RunExpt figures during startup.
            %		BringToFront        - Bring reused RunExpt figure to the foreground.
            %		Run                 - Start the experiment immediately (requires project).
            %
            % Returns:
            %	self	- Existing or newly created RunExpt instance.
            %
            % See also: epsych.SubjectRoster.assignToSession, gui.SubjectManager
            arguments
                project (1,1) string = ""
                opts.Subjects = []
                opts.Boxes double = []
                opts.Protocols cell = {}
                opts.RosterFile (1,1) string = ""
                opts.Verbosity = []
                opts.ReuseExisting (1,1) logical = true
                opts.CleanupStaleFigures (1,1) logical = true
                opts.BringToFront (1,1) logical = true
                opts.Run (1,1) logical = false
            end
            global GVerbosity

            if ~isempty(opts.Verbosity)
                validateattributes(opts.Verbosity, {'numeric'}, {'scalar','integer','nonnegative','finite'});
                GVerbosity = double(opts.Verbosity);
            elseif isempty(GVerbosity) || ~isnumeric(GVerbosity)
                GVerbosity = 1;
            end

            f = findall(groot,'Type','figure','-and','Tag','RunExpt');
            existingFigure = [];
            existingInstance = [];
            for i = 1:numel(f)
                if ~isgraphics(f(i)), continue, end

                try
                    candidate = f(i).UserData;
                catch
                    candidate = [];
                end

                if isa(candidate,'epsych.RunExpt') && isvalid(candidate) && ~candidate.IsClosing
                    if opts.ReuseExisting && isempty(existingInstance)
                        existingFigure = f(i);
                        existingInstance = candidate;
                    elseif opts.CleanupStaleFigures
                        try
                            epsych.RunExpt.saveFigurePosition(f(i).Position);
                            f(i).UserData = [];
                            f(i).CloseRequestFcn = [];
                            f(i).Tag = '';
                            delete(f(i));
                        catch
                        end
                    end
                elseif opts.CleanupStaleFigures
                    try
                        epsych.RunExpt.saveFigurePosition(f(i).Position);
                        f(i).UserData = [];
                        f(i).CloseRequestFcn = [];
                        f(i).Tag = '';
                        delete(f(i));
                    catch
                    end
                end
            end

            if ~isempty(existingInstance)
                if opts.BringToFront
                    try
                        existingFigure.Visible = 'on';
                    catch
                    end
                    % Move it only if it has actually drifted off a screen.
                    % This used to be movegui(...,'onscreen'), which yanked a
                    % window the operator had placed on a secondary monitor
                    % back onto the primary every time the session was raised.
                    % A maximized window is left alone: its Position already
                    % reports the screen it fills.
                    try
                        if strcmp(char(existingFigure.WindowState),'normal')
                            fitted = gui.fitPositionToMonitor(existingFigure.Position);
                            if ~isequal(fitted, existingFigure.Position)
                                existingFigure.Position = fitted;
                            end
                        end
                    catch
                    end
                    try
                        uifigure(existingFigure);
                    catch
                        try
                            figure(existingFigure);
                        catch
                        end
                    end
                end
                self = existingInstance;

                if project ~= ""
                    self.assignFromRoster_(project, opts)
                end

                return
            end

            self.buildUI
            self.FUNCS = self.GetDefaultFuncs;
            self.ClearConfig
            self.UpdateGUIstate
            self.DefaultDataPath = getpref('RunExpt','DataPath',cd);
            self.PATHS = self.GetDefaultPaths;
            % The rig's choice, the same value buildUI seeded the toggle from.
            self.RecordVideo = logical(getpref('ep_RunExpt_Video','EnableRecording',false));
            % The data-path prompt is skipped on a project launch: a stamped
            % membership names its data path, and a modal here would block a
            % headless script on a fresh machine.
            if project == ""
                self.promptForDataPath_
            else
                self.assignFromRoster_(project, opts)
            end

            if nargout == 0, clear self; end
        end

        function delete(self)
            % delete(self)
            % Close the GUI cleanly when the object is destroyed. There is
            % no isvalid(self) test: it is already false inside a handle's
            % delete, which is how this used to do nothing and leave the
            % window open. A running session is stopped without asking,
            % since a destructor cannot be cancelled.
            try
                if ~self.IsClosing
                    self.onCloseRequest(false)
                end
            catch
            end
        end

        ViewTrials(self)  % Display a preview of compiled trials for the selected subject

        function halt(self)
            % obj.halt
            % Stop a running session from outside the session window — a box
            % GUI closed mid-run does this. Routes through the same dispatch
            % and failure recovery as the window's Stop control, so the stop
            % is identical either way. No-op unless the session is running.
            if self.STATE < PRGMSTATE.RUNNING, return, end
            self.dispatchCommand_("Stop");
        end

        function EditProtocol(self)
            % obj.EditProtocol
            % Open the selected subject's protocol in ProtocolDesigner.
            selection = self.H.subject_list.Selection;
            if isempty(selection), return, end

            idx = selection(1);
            protocolFile = string(self.CONFIG(idx).protocol_fn);
            if strlength(protocolFile) == 0 || ~isfile(protocolFile)
                errordlg(sprintf('The protocol file "%s" could not be found.', protocolFile), ...
                    'EPsych', 'modal');
                return
            end

            self.AlwaysOnTop(false);
            epsych.ProtocolDesigner.openFromFile(protocolFile);
        end

        function UpdateProtocol(self)
            % obj.UpdateProtocol
            % Reload the selected subject's protocol from its file on disk so
            % the session uses the latest saved version of that protocol.
            if self.STATE >= PRGMSTATE.RUNNING, return, end

            selection = self.H.subject_list.Selection;
            if isempty(selection)
                uialert(self.H.figure1,'Select a subject first.','EPsych','Icon','info');
                return
            end
            idx = selection(1);

            [ok, oldV, newV, msg] = self.reloadProtocolForSubject_(idx);
            name = self.CONFIG(idx).SUBJECT.Name;

            if ~ok
                uialert(self.H.figure1, msg, 'EPsych','Icon','error');
                return
            end

            if strcmp(oldV, newV)
                uialert(self.H.figure1, ...
                    sprintf('Subject "%s" is already using the latest protocol version (%s).',name,newV), ...
                    'EPsych','Icon','info');
            else
                uialert(self.H.figure1, ...
                    sprintf('Updated protocol for subject "%s" to version %s.',name,newV), ...
                    'EPsych','Icon','success');
            end

            self.UpdateSubjectList
            self.CheckReady
        end

        function ReloadProtocols(self)
            % obj.ReloadProtocols
            % Reload every subject's protocol object from its .eprot on disk.
            %
            % The one-click "everyone onto the freshly saved file" for a
            % multi-subject session: UpdateProtocol covers only the selected
            % row, and the roster's Update to Latest Version re-records the
            % expected version without touching the loaded objects.
            if self.STATE >= PRGMSTATE.RUNNING, return, end
            if isempty(self.CONFIG) || isempty(self.CONFIG(1).SUBJECT)
                uialert(self.H.figure1,'The session has no subjects.','EPsych','Icon','info');
                return
            end

            nUpdated = 0; nLatest = 0;
            failures = {};
            for idx = 1:numel(self.CONFIG)
                [ok, oldV, newV, msg] = self.reloadProtocolForSubject_(idx);
                if ~ok
                    failures{end+1} = sprintf('%s: %s', ...
                        char(string(self.CONFIG(idx).SUBJECT.Name)), msg);
                elseif strcmp(oldV, newV)
                    nLatest = nLatest + 1;
                else
                    nUpdated = nUpdated + 1;
                end
            end

            summary = sprintf('%d updated, %d already latest, %d failed.', ...
                nUpdated, nLatest, numel(failures));
            if isempty(failures)
                uialert(self.H.figure1, summary, 'Reload Protocols','Icon','success');
            else
                uialert(self.H.figure1, ...
                    sprintf('%s\n\n%s', summary, strjoin(failures, newline)), ...
                    'Reload Protocols','Icon','warning');
            end
            self.setStatus(sprintf('Reloaded protocols: %s', summary));

            self.UpdateSubjectList
            self.CheckReady
        end

        function ChangeProtocolFile(self)
            % obj.ChangeProtocolFile
            % Assign a different protocol file to the selected subject.
            if self.STATE >= PRGMSTATE.RUNNING, return, end

            selection = self.H.subject_list.Selection;
            if isempty(selection)
                uialert(self.H.figure1,'Select a subject first.','EPsych','Icon','info');
                return
            end
            idx = selection(1);

            pn = getpref('ep_RunExpt_Setup','PDir',cd);
            if ~exist(pn,'dir'), pn = cd; end

            ontop = self.AlwaysOnTop(false);
            [fn,pn] = uigetfile({'*.eprot','Protocol Files (*.eprot)'; ...
                '*.*','All Files (*.*)'},'Locate Protocol',pn);
            self.AlwaysOnTop(ontop);
            if isequal(fn,0), return, end
            setpref('ep_RunExpt_Setup','PDir',pn)
            pfn = fullfile(pn,fn);

            warning('off','MATLAB:dispatcher:UnresolvedFunctionHandle');
            try
                newProtocol = epsych.Protocol.load(pfn);
            catch ME
                warning('on','MATLAB:dispatcher:UnresolvedFunctionHandle');
                vprintf(0,1,ME);
                uialert(self.H.figure1, ...
                    sprintf('Failed to load protocol "%s".',pfn),'EPsych','Icon','error');
                return
            end
            warning('on','MATLAB:dispatcher:UnresolvedFunctionHandle');

            self.CONFIG(idx).protocol_fn = pfn;
            self.CONFIG(idx).PROTOCOL    = newProtocol;

            name = self.CONFIG(idx).SUBJECT.Name;
            self.reportProtocolValidation(newProtocol, name);
            vprintf(1,'Assigned protocol "%s" to subject "%s".',fn,name);

            self.UpdateSubjectList
            self.CheckReady
        end

        function SortBoxes(self)
            % obj.SortBoxes
            % Reorder subjects in CONFIG by their assigned behavioral box ID.
            if self.STATE >= PRGMSTATE.RUNNING, return, end
            if ~isfield(self.CONFIG,'SUBJECT'), return, end
            ids = arrayfun(@(c) c.SUBJECT.BoxID, self.CONFIG);
            C = self.CONFIG;
            for i = 1:length(ids)
                CS(i) = C(ids(i));
            end
            self.CONFIG = CS;
            self.UpdateSubjectList
        end

        function DefineDataPath(self)
            % obj.DefineDataPath
            % Prompt for and persist the default data-saving directory.
            ontop = self.AlwaysOnTop(false);
            pth = uigetdir(self.DefaultDataPath,'Select Default Data Directory');
            self.AlwaysOnTop(ontop);

            if isequal(pth,0) || strlength(string(pth))==0, return, end
            pth = string(pth);

            self.DefaultDataPath = pth;
            setpref('RunExpt','DataPath',pth);

            self.CheckReady
        end

        LaunchUtility(self, target)      % Open a standalone tool from the Utilities menu
        OpenExampleExperiment(self, exampleName)  % Open an examples/ walkthrough README in the default browser

        LaunchHardwareBenchmark(self, options)    % Time a loaded protocol's interface with hw.benchmarkIO

        function OpenVlcRecorderSetup(self)
            % obj.OpenVlcRecorderSetup
            % Open the webcam recorder configuration dialog (gui.VlcRecorderSetup),
            % seeded from the 'ep_RunExpt_Video' preference group so values applied
            % in a previous session round-trip.
            if ~isempty(self.VlcRecorderSetupGUI_) && isvalid(self.VlcRecorderSetupGUI_)
                try
                    figure(self.VlcRecorderSetupGUI_.Parent);
                catch
                end
                return
            end

            % The dialog stops the recorder and opens the camera itself, which
            % would tear down a live view behind the UI's back.
            self.StopVideoLiveView_;

            rec = self.getVlcRecorder_();

            try
                self.VlcRecorderSetupGUI_ = rec.setupGUI();
            catch ME
                vprintf(0,1,ME)
            end
        end

        originalState = AlwaysOnTop(self, ontop)  % Set always-on-top state of main figure; returns previous state

        version_info(self)  % Display toolbox version metadata in a dedicated dialog window

        function AssignRuntimeToCommandWindow(self)
            % obj.AssignRuntimeToCommandWindow
            % Export the RUNTIME object to the base workspace as 'RUNTIME'.
            assignin('base','RUNTIME',self.RUNTIME);
            vprintf(0,'Assigned `RunExpt.RUNTIME` to workspace variable `RUNTIME`.')
            commandwindow
        end

        OpenCurrentErrorLog(self, useExternalViewer)  % Open today's EPsych error log outside the MATLAB editor

        ReportIssue(self)                       % Review and open a GitHub bug report prefilled with the environment and error log
        RequestFeature(self)                    % Open the GitHub feature-request form, prefilled with the version line only
        fields = issueReportFields(self, opts)  % Gather the prefilled sections of that report; public so a script can compose one headlessly

        verbosity(self, varargin)  % Set or query the global output verbosity level

        requestRecompile(self, subjectIdx)  % Request a safe-boundary Protocol recompile for subject subjectIdx
    end

    % The subject roster resolves boxes and protocols, then writes the result
    % here. Scoped to epsych.SubjectRoster rather than made public: the CONFIG
    % slot-reuse rule and the two refreshes are internals, but they are exactly
    % the internals a batch commit has to drive.
    % Public so tmp/smoke_test_idle_watchdog.m can call it; hidden because it
    % is the timer tick's own question, not an operator's.
    methods (Hidden)
        function tf = hardwareIdle(self)
            % tf = hardwareIdle(self)
            % Whether the session should stop because hardware went Idle;
            % asked by PsychTimerRunTime on every tick.
            %
            % ONE interface (a software-only session): its mode is read on
            % every tick, which is what the original check did and all it
            % ever did.
            %
            % SEVERAL interfaces: nothing, unless StopOnIdleHardware is on --
            % again what the original check did, since get() on a mixed
            % interface array reaches no backend. With it on, every
            % interface that is not deliberately offline is asked its mode
            % at most four times a second. The TDT backends answer that from
            % a short-lived cache. hw.Bpod must not come to depend on being
            % asked here: its get.mode drives its byte pump, and the per-tick
            % TrialComplete read drives that as well.
            %
            % A backend that never leaves Idle while a session runs would
            % stop every session the moment this is turned on, so check the
            % protocol's interfaces before enabling it.
            I = self.RUNTIME.Interfaces;
            if isscalar(I)
                tf = isequal(I.mode, hw.DeviceState.Idle);
                return
            end

            tf = false;
            if ~self.StopOnIdleHardware
                return
            end
            if ~isempty(self.IdleCheckTic_) && toc(self.IdleCheckTic_) < 0.25
                return
            end
            self.IdleCheckTic_ = tic;
            for k = 1:numel(I)
                if I(k).RunOffline
                    continue
                end
                if isequal(I(k).mode, hw.DeviceState.Idle)
                    vprintf(0, 1, 'Hardware interface %s reports Idle; stopping the session.', class(I(k)))
                    tf = true;
                    return
                end
            end
        end
    end

    methods (Access = {?epsych.RunExpt, ?epsych.SubjectRoster})
        appendSubjectToConfig_(self, S, pfn, protocol, roster) % Write one subject, its protocol, and its roster link into the next CONFIG slot
        ClearConfig(self)                                  % Reset CONFIG to empty defaults and update program state if not running
        changed = applyRecordVideo_(self, tf)              % Set this session's webcam-recording choice and the toggle showing it, leaving the rig preference alone
        CheckReady(self)                                   % Evaluate whether all conditions to run are met and update STATE
        UpdateSubjectList(self)                            % Repopulate the subject list and flag subjects with an outdated protocol version
    end

    % The manager's "New Subject..." must open whatever dialog this session is
    % configured to use, so the FUNCS.AddSubjectFcn dispatch is shared rather
    % than reimplemented there.
    methods (Access = {?epsych.RunExpt, ?gui.SubjectManager})
        S = dispatchAddSubjectFcn_(self, seed, boxids, reservedNames)  % Open the configured subject dialog; [] when cancelled
    end

    methods (Access=private)
        buildUI(self)                                      % Build main figure and all UI components
        onFigureKeyPress(self, evt)                        % Handle key-press events on the main figure
        onCloseRequest(self, ask)                          % Stop experiment if running and destroy the figure; ask=false (the destructor) does not ask first
        SaveDataCallback(self)                             % Invoke the configured data-saving callback
        recent = GetRecentFuncs(self, prefKey)             % Return the MRU function-name list for a Customize dialog field
        RememberRecentFunc(self, prefKey, name)            % Record an accepted function name in a Customize dialog field's MRU list
        ExptDispatch(self, COMMAND)                        % Dispatch a named command (Start/Stop/Pause) to the experiment
        changed = applyParameterDefaults_(self)            % Put each subject's roster parameter defaults on its protocol before a run
        T = CreateTimer(self)                              % Create and configure the psychophysics trial timer object
        PsychTimerStart(self)                              % Initialize runtime state and start the trial timer

        assignFromRoster_(self, project, opts)             % Assemble the session from a roster project (scripted launch)

        rec = getVlcRecorder_(self)                        % Lazily create/return the shared, preference-seeded hw.VlcRecorder
        configureIntanRecorder_(self, interfaces)          % Seed hw.Intan_RHX interfaces from the session's PATHS before they connect
        connectInterfaces_(self, interfaces)               % Connect every interface, offering the operator a fix when one fails
        action = promptConnectFailure_(self, iface, ME)    % Ask what to do about an interface that would not connect
        StartVideoRecording_(self)                          % Begin the per-run webcam recording when the checkbox/preference is enabled
        txt = videoCaptionText_(self, recordingFile)        % Resolve the recorder's caption template against this session's subjects
        StopVideoRecording_(self)                           % Stop the active per-run webcam recording, if any
        onRecordVideoToggled_(self, enable)                 % Persist the "Record video" opt-in and start/stop recording when toggled mid-session
        StopVideoLiveView_(self)                            % Close the display-only webcam view, if any
        UpdateVideoLiveViewUI_(self)                        % Sync the live-view menu item and bottom-bar banner with VideoLiveViewActive_
        promptForDataPath_(self)                            % Ask for the default data directory when the DataPath preference was never set
        txt = issueEnvironmentText_(self)                   % Build the Environment block of a GitHub bug report

        function raisePriority_(~)
            % raisePriority_(self)
            % Put this MATLAB process at High priority for the session, so a
            % busy desktop does not take the trial loop's thread. Windows
            % only; High needs no elevation (Realtime would). It is left
            % raised afterwards, as the wmic call it replaces left it.
            %
            % Failure is reported and never fatal: priority is a courtesy
            % from the operating system, not something a session depends on.
            if ~ispc, return, end
            try
                proc = System.Diagnostics.Process.GetCurrentProcess();
                high = System.Diagnostics.ProcessPriorityClass.High;
                if proc.PriorityClass ~= high
                    proc.PriorityClass = high;
                    vprintf(2, 'MATLAB process priority raised to High for the session')
                end
            catch ME
                vprintf(0, 1, 'The MATLAB process priority could not be raised: %s', ME.message)
            end
        end

        function onCommand(self, hObj)
            % Adapts menu item callbacks; forwards the item's text label.
            self.dispatchCommand_(string(hObj.Text));
        end

        function dispatchCommand_(self, commandText)
            % Run one named command with the controls locked for its
            % duration, restoring a usable UI state if it throws. Shared by
            % the window's own controls (onCommand) and by halt.
            if self.BenchmarkRunning_
                % There is no session to stop: the only live command is Stop,
                % and it ends the benchmark. Everything else is ignored, since
                % the buttons are locked and a stale click must not start a
                % run on a thread the benchmark is holding.
                if commandText == "Stop"
                    self.BenchmarkStopRequested_ = true;
                    set(self.H.ctrl_halt, 'Enable', 'off')
                    self.setStatus('Stopping the I/O benchmark ...', ...
                        'it ends after the call in progress finishes.');
                end
                return
            end
            hCtrl = findobj(self.H.figure1, '-regexp', 'tag', '^ctrl')';
            set(hCtrl, 'Enable', 'off');
            drawnow
            previousState = self.STATE;
            try
                self.ExptDispatch(commandText);
            catch ME
                % Restore a usable UI state when command dispatch fails.
                self.StopVideoRecording_;
                if isfield(self.H,'figure1') && isgraphics(self.H.figure1)
                    set(self.H.figure1,'pointer','arrow');
                end
                if previousState < PRGMSTATE.RUNNING
                    self.STATE = previousState;
                else
                    self.STATE = PRGMSTATE.ERROR;
                end
                self.UpdateGUIstate;
                vprintf(0,1,ME);
                self.setStatus(sprintf('%s failed: %s',commandText,ME.message), ...
                    'see Help > Diagnostics > Open Current Error Log.');
            end
        end

        function tf = benchmarkStopRequested_(self)
            % Polled by hw.benchmarkIO between timed calls. A full drawnow is
            % what lets the Stop button's callback run at all while the
            % benchmark holds the thread (drawnow limitrate flushes graphics
            % but does not reliably service queued callbacks), so it is made
            % at most every 50 ms: a click is seen promptly without paying a
            % drawnow between every 400 ns call.
            if self.BenchmarkLastYield_ == 0 || toc(self.BenchmarkLastYield_) > 0.05
                drawnow
                self.BenchmarkLastYield_ = tic;
            end
            tf = self.BenchmarkStopRequested_;
        end

        function endBenchmark_(self)
            % Hand the controls back to whatever the session state says they
            % should be. Runs from an onCleanup, so on every exit.
            if ~isvalid(self)
                return
            end
            self.BenchmarkRunning_ = false;
            self.BenchmarkStopRequested_ = false;
            if isfield(self.H,'figure1') && isgraphics(self.H.figure1)
                self.UpdateGUIstate
            end
        end

        function PsychTimerRunTime(self)
            % Timer runtime callback; stops the experiment automatically if hardware enters idle state.
            ts = self.RUNTIME.TickStats;
            timed = ~isempty(ts);
            if timed, ts.tickBegin(); end
            if self.hardwareIdle()
                self.ExptDispatch("Stop")
                return
            end
            self.RUNTIME = feval(self.FUNCS.TIMERfcn.RunTime, self.RUNTIME);
            if timed, ts.tickEnd(); end
        end

        function PsychTimerError(self, evt)
            % PsychTimerError(self, evt)
            % Timer error callback; records the error, invokes the error
            % handler, saves data, and updates GUI state.
            %
            % The error comes from the timer's ErrorFcn event: a callback
            % that fails inside a timer never reaches lasterror, which the
            % old code read and found empty, so the Error timer function
            % logged a blank line and rethrew nothing. The event carries only
            % the message and identifier (MATLAB has already printed the
            % stack to the command window as "Error while evaluating
            % StartFcn"); they are put into an MException so that
            % ep_TimerFcn_Error can log and rethrow it as one record.
            %
            % Because of that rethrow the save below may never be reached,
            % so the subject registry is told here, however this returns,
            % that the run is over and it may send again.
            cleanupRegistry = onCleanup(@() epsych.SubjectRegistry.notifySessionRunning(false));
            if nargin < 2
                evt = [];
            end
            self.STATE = PRGMSTATE.ERROR;
            self.RUNTIME.ERROR = epsych.RunExpt.timerErrorException_(evt);
            self.RUNTIME = feval(self.FUNCS.TIMERfcn.Error, self.RUNTIME);
            self.UpdateGUIstate
            self.SaveDataCallback
        end

        function PsychTimerStop(self)
            % Timer stop callback; invokes the stop handler, updates GUI state, and saves data.
            self.STATE = PRGMSTATE.STOP;
            % Stop video before the save handler so recordings never run through a save dialog;
            % this is the single choke point for user Stop, auto-stop, and post-error StopFcn.
            self.StopVideoRecording_;
            vprintf(3,'PsychTimerStop:Calling timer Stop function: %s',self.FUNCS.TIMERfcn.Stop)
            self.RUNTIME = feval(self.FUNCS.TIMERfcn.Stop, self.RUNTIME);
            % Trial-loop timing, when this run recorded any (preference
            % EPsych/TickStats). It stays on RUNTIME.TickStats afterwards.
            if ~isempty(self.RUNTIME.TickStats)
                try
                    self.RUNTIME.TickStats.report();
                catch ME
                    vprintf(0,1,ME);
                end
            end
            vprintf(3,'PsychTimerStop:Calling UpdateGUIstate')
            self.UpdateGUIstate
            vprintf(3,'PsychTimerStop:Calling SaveDataCallback')
            self.SaveDataCallback
        end

        subject_list_SelectionChanged(self, hObj, evt)  % Prints subject and protocol info to the command window when selection changes

        function F = GetDefaultFuncs(self)
            % F = GetDefaultFuncs(self)
            % The built-in session callbacks a fresh session starts on.
            %
            % Constants, not preferences: a paradigm's settings ride each
            % subject's roster membership and land on the session at commit
            % (epsych.SubjectRoster.assignToSession), so a rig-local default
            % layer would only make "inherit" mean something different on
            % every machine. AddSubjectFcn is the one survivor -- it names the
            % lab's add-subject dialog, a fact about the rig, set in the
            % Customize dialog. A stored value that no longer resolves is
            % silently reset to the built-in default.
            DFLT_ADD_SUBJECT = 'epsych.DefaultSubject.open';
            stored = getpref('ep_RunExpt_FUNCS','AddSubjectFcn', DFLT_ADD_SUBJECT);
            % Validate: accept the built-in static method or any function on the path
            if strcmp(stored, DFLT_ADD_SUBJECT)
                F.AddSubjectFcn = stored;
            elseif ~isempty(which(stored))
                F.AddSubjectFcn = stored;
            else
                vprintf(1, 'Stored AddSubjectFcn ''%s'' not found; resetting to default.\n', stored);
                F.AddSubjectFcn = DFLT_ADD_SUBJECT;
                setpref('ep_RunExpt_FUNCS', 'AddSubjectFcn', DFLT_ADD_SUBJECT);
            end

            F.SavingFcn   = 'ep_SaveDataFcn';
            F.BehaviorGUI = 'ep_GenericGUI';

            F.TIMERfcn.Start   = 'ep_TimerFcn_Start';
            F.TIMERfcn.RunTime = 'ep_TimerFcn_RunTime';
            F.TIMERfcn.Stop    = 'ep_TimerFcn_Stop';
            F.TIMERfcn.Error   = 'ep_TimerFcn_Error';
            F.TimerPeriod      = 0.01;

            % What a trial record holds of buffers and of stimuli; handed to
            % the runtime at Run (ExptDispatch). The membership states them
            % (the project's Session Defaults), and every commit writes
            % both, stated or not -- epsych.SubjectRoster.assignToSession.
            F.RecordBuffers          = epsych.SubjectRoster.SESSION_FLAG_DEFAULTS.RecordBuffers;
            F.RecordStimulusSettings = epsych.SubjectRoster.SESSION_FLAG_DEFAULTS.RecordStimulusSettings;
        end

        function P = GetDefaultPaths(self)
            % P = GetDefaultPaths(self)
            % Load the per-machine recording paths into the PATHS struct.
            %
            % These are the rig's own values. A project overwrites them on the
            % live session when its subjects are added, which is why they are
            % read once here rather than at every use: the preference must not
            % win back over the project mid-session.
            P.VideoRootDir      = strtrim(char(getpref('ep_RunExpt_Video','RecordingRootDir','')));
            P.IntanRootDir      = strtrim(char(getpref('ep_RunExpt_Intan','RecordingRootDir','')));
            P.IntanSettingsFile = strtrim(char(getpref('ep_RunExpt_Intan','SettingsFile','')));
        end

        function [ok, oldV, newV, msg] = reloadProtocolForSubject_(self, idx)
            % Reload one CONFIG entry's protocol from its .eprot on disk.
            % The engine shared by UpdateProtocol (one row) and
            % ReloadProtocols (all rows); raises no dialogs and leaves
            % UpdateSubjectList/CheckReady to the caller, so a batch pays
            % for them once.
            ok = false; oldV = ''; newV = ''; msg = '';

            protocolFile = char(self.CONFIG(idx).protocol_fn);
            if isempty(protocolFile) || ~isfile(protocolFile)
                msg = sprintf('The protocol file "%s" could not be found.', protocolFile);
                return
            end

            proto = self.CONFIG(idx).PROTOCOL;
            if isa(proto,'epsych.Protocol') && isvalid(proto)
                oldV = char(proto.meta.protocolVersion);
            end

            warning('off','MATLAB:dispatcher:UnresolvedFunctionHandle');
            try
                newProtocol = epsych.Protocol.load(protocolFile);
            catch ME
                warning('on','MATLAB:dispatcher:UnresolvedFunctionHandle');
                vprintf(0,1,ME);
                msg = sprintf('Failed to load protocol "%s".', protocolFile);
                return
            end
            warning('on','MATLAB:dispatcher:UnresolvedFunctionHandle');

            self.CONFIG(idx).PROTOCOL = newProtocol;

            name = self.CONFIG(idx).SUBJECT.Name;
            newV = char(newProtocol.meta.protocolVersion);
            self.reportProtocolValidation(newProtocol, name);

            if strcmp(oldV, newV)
                vprintf(1,'Reloaded protocol for subject "%s" (version %s; already latest).',name,newV);
            else
                vprintf(1,'Updated protocol for subject "%s": %s -> %s.',name,oldV,newV);
            end
            ok = true;
        end

        function reportProtocolValidation(~, protocol, subjectName)
            % reportProtocolValidation(self, protocol, subjectName)
            % Log protocol validation errors so the user can review before running.
            report = protocol.validate();
            errs = report([report.severity] == 2);
            if ~isempty(errs)
                vprintf(0,1,'Protocol for subject "%s" has %d validation error(s). Review before starting.', ...
                    subjectName, numel(errs));
            end
        end

        function addVersionInfoRow(~, parent, rowIdx, labelText, valueText)
            % addVersionInfoRow(self, parent, rowIdx, labelText, valueText)
            % Create a label/value row in the version info dialog.
            lbl = uilabel(parent,'Text',[labelText ':']);
            lbl.Layout.Row = rowIdx;
            lbl.Layout.Column = 1;
            lbl.FontWeight = 'bold';
            lbl.FontColor = [0.21 0.25 0.31];

            value = uilabel(parent,'Text',string(valueText));
            value.Layout.Row = rowIdx;
            value.Layout.Column = 2;
            value.WordWrap = 'on';
            value.FontColor = [0.16 0.18 0.23];
        end

        function addVersionInfoLinkRow(~, parent, rowIdx, labelText, linkText, url)
            % addVersionInfoLinkRow(self, parent, rowIdx, labelText, linkText, url)
            % Create a label/hyperlink row in the version info dialog.
            lbl = uilabel(parent,'Text',[labelText ':']);
            lbl.Layout.Row = rowIdx;
            lbl.Layout.Column = 1;
            lbl.FontWeight = 'bold';
            lbl.FontColor = [0.21 0.25 0.31];

            link = uihyperlink(parent,'Text',string(linkText),'URL',char(url));
            link.Layout.Row = rowIdx;
            link.Layout.Column = 2;
            link.FontColor = [0.00 0.35 0.72];
        end

        function checksumText = formatVersionChecksum(~, checksum)
            % checksumText = formatVersionChecksum(self, checksum)
            % Normalize the git checksum display for the version info dialog.
            if ischar(checksum) || (isstring(checksum) && strlength(checksum) > 0)
                checksumText = char(string(checksum));
                return
            end

            checksumText = 'Unavailable';
        end

        commitText = formatVersionTimestamp(self, commitTimestamp)  % Format the latest commit timestamp for display in the version info dialog
    end

    methods (Static)
        [status, detail] = benchmarkStatus_(R, label)   % Status-bar text for a finished hw.benchmarkIO run

        function ME = timerErrorException_(evt)
            % ME = epsych.RunExpt.timerErrorException_(evt)
            % The exception a timer ErrorFcn event describes. The event's
            % Data carries a message and a messageID and nothing else (the
            % stack has already gone to the command window); an empty or
            % unfamiliar argument becomes a generic exception rather than a
            % blank one, so the Error timer function always has something
            % to log and to rethrow.
            message = 'The PsychTimer callback failed; see the command window for the error.';
            identifier = 'epsych:PsychTimer:CallbackFailed';

            if isa(evt, 'MException')
                ME = evt;
                return
            end

            data = [];
            if isstruct(evt) && isfield(evt, 'Data')
                data = evt.Data;
            elseif isstruct(evt)
                data = evt;
            end

            if isstruct(data)
                if isfield(data, 'message') && ~isempty(data.message)
                    message = char(data.message);
                end
                for field = {'messageID', 'identifier'}
                    if isfield(data, field{1}) && ~isempty(data.(field{1})) ...
                            && ~isempty(regexp(char(data.(field{1})), '^[A-Za-z]\w*(:[A-Za-z]\w*)+$', 'once'))
                        identifier = char(data.(field{1}));
                        break
                    end
                end
            end

            ME = MException(identifier, '%s', message);
        end

        position = getSavedFigurePosition(defaultPosition)
        saveFigurePosition(position)
        ffn = defaultFilename(pth,name)
        ffn = videoRecordingFilename(rootDir, dataFilename)  % Build the .ts recording path under rootDir that pairs by name with a behavioral data file
        [url, trimmedLines] = issueURL(fields, opts)         % Build the prefilled bug-report URL, trimming the log excerpt to fit

        function s = encodeQueryValue(text)
            % s = epsych.RunExpt.encodeQueryValue(text)
            % Percent-encode one value for an issue-form query string.
            %
            % Spaces become %20 rather than urlencode's '+'. Both are legal in
            % a query string, but only %20 survives a reader that decodes with
            % decodeURIComponent, and a prefilled section turned into plus
            % signs is unreadable. Every '+' urlencode leaves is a space: a
            % literal one comes back as %2B.
            s = strrep(urlencode(char(string(text))), '+', '%20');
        end

        function app = defaultLogViewer()
            % app = epsych.RunExpt.defaultLogViewer()
            % The plain-text application to hand the error log to when the
            % operator asks for it outside MATLAB.
            %
            % MATLAB installs itself as the handler for .txt on many machines,
            % which is exactly what "open this outside the editor" is trying to
            % escape, so the fallback names a text viewer rather than relying
            % on the file association.
            if ispc
                app = 'notepad.exe';
            elseif ismac
                app = 'TextEdit';
            else
                app = 'xdg-open';
            end
        end
    end
end

