classdef SessionClock < handle
    % gui.components.SessionClock(parent, options)
    % Compact status widget showing up to four live-updating readouts:
    %   - Time since the most recent trial was completed
    %   - Time since the first trial was completed
    %   - Duration of the experiment since the session was started
    %   - The current computer (wall-clock) time
    %
    % Both trial lines read "--" until a trial has been COMPLETED (NewData),
    % and are timed from each record's computerTimestamp -- the same origin
    % gui.components.History's Time column uses. A dispatch is not a trial:
    % trial 1 is armed the moment the session starts, and on a paradigm the
    % subject initiates it may sit armed for minutes, so a NewTrial-based
    % clock read "since first trial" as the session duration and never
    % restarted it when the first trial actually happened. Regenerate and a
    % phase load re-dispatch the held trial; they complete nothing, so they
    % move nothing here either.
    %
    % Right-click the widget for a context menu that toggles which lines
    % are shown, sizes the text, and resets the Session Duration line to 0
    % (resetSessionDuration; the reset is noted in the session record). Both choices persist across sessions via
    % getpref/setpref, keyed by PreferenceTag (by default the hosting figure's
    % Tag, which for a gui.BehaviorGUI subclass is that GUI's own PreferenceTag
    % — so the remembered display is scoped per BehaviorGUI automatically). Each
    % line can also be toggled programmatically via the Show* properties; a
    % change takes effect on the next timer tick, or immediately via refresh().
    %
    % Font size is settable the same two ways — obj.FontSize = 22, or the
    % right-click "Font Size" menu — so an operator who sized the clock to be
    % read from across the room gets it back next session. Unlike the Show*
    % properties, a font change applies immediately.
    %
    % Every readout STOPS with the session. attachRuntime wires a ModeChange
    % listener, and the first terminal mode (Stop, Idle or Error — RunExpt
    % broadcasts Stop the moment the operator presses it, ep_TimerFcn_Stop
    % Idle just after) holds all four lines at that instant: the three
    % durations report how long the session ran rather than how long ago it
    % was, and the computer time reads when it ended. With nothing left to
    % move, the refresh timer stops too. A Pause is not a stop: wall time
    % passes and the readouts keep counting. Record or Preview releases the
    % hold, which is what lets one clock survive a stop-and-rerun.
    %
    % Usage (inside a gui.BehaviorGUI build(fig)):
    %   c = gui.components.SessionClock(parent);
    %   c.attachRuntime(obj.RUNTIME);
    %   c.start();
    %   obj.register(c);
    %
    %   c.ShowClockTime = false;   % programmatic control
    %   c.refresh();               % apply immediately
    %   c.FontSize = 24;           % applies (and persists) at once
    %
    % See also: gui.BehaviorGUI, gui.components.ElapsedTrialTimer, gui.components.NextTrial, epsych.Runtime

    properties
        ShowTimeSinceLastTrial  (1,1) logical = true  % Time since the most recent trial was completed
        ShowTimeSinceFirstTrial (1,1) logical = true  % Elapsed time since the first trial was completed
        ShowSessionDuration     (1,1) logical = true  % Elapsed time since RUNTIME.StartTime
        ShowClockTime           (1,1) logical = true  % Current wall-clock time
        UpdatePeriod (1,1) double {mustBePositive, mustBeFinite} = 1 % Display refresh interval (s)
        Format       (1,:) char = 'hms' % 'hms', 'ms', 's', or a custom sprintf pattern receiving total seconds
        FontPresets  (1,:) double {mustBePositive} = [10 12 14 16 20 24 28 36] % Sizes offered as one-click entries on the Font Size menu
    end

    properties (Dependent)
        FontSize % Label font size in points; applies and persists on set
        IsStopped % True while the elapsed readouts are held at a stopped session's last instant
    end

    properties (SetAccess = private)
        PreferenceTag (1,:) char = '' % getpref/setpref group for remembered line visibility and font size
        LabelH        (1,1) struct = struct() % uilabel handles for the right-justified time, keyed by line name
        PrefixH       (1,1) struct = struct() % uilabel handles for the left-justified caption, keyed by line name
        ContextMenuH                 % Right-click menu handle
        PanelH                       % Outer uipanel handle
        GridH                        % Inner uigridlayout handle (one row per line)
    end

    properties (Access = private)
        Timer_
        NewDataListener_  event.listener
        ModeListener_     event.listener
        SessionStartTime_ datetime = NaT
        FirstTrialTime_   datetime = NaT  % Earliest trial completion seen (NaT = none yet)
        LastTrialTime_    datetime = NaT  % Latest trial completion seen (NaT = none yet)
        StopTime_        datetime = NaT % Instant the session stopped; every elapsed line is measured to it while set
        Runtime_                         % Attached epsych.Runtime, for the session record; empty when standalone
        Started_ (1,1) logical = false  % Whether the host asked for ticks; a mode change must not start a clock nobody started
        FontSize_ (1,1) double = 12
        FontMenuH_                   % "Font Size" submenu handle
    end

    properties (Constant, Access = private)
        PREF_KEY      = 'SessionClockVisibleLines'
        PREF_KEY_FONT = 'SessionClockFontSize'
        FONT_LIMITS   = [6 72] % Clamp, so no scripted or typed size can leave the clock unreadable
        LINES_ = struct( ...
            'Key',    {'LastTrial',              'FirstTrial',               'SessionDuration',     'ClockTime'}, ...
            'Prop',   {'ShowTimeSinceLastTrial',  'ShowTimeSinceFirstTrial',  'ShowSessionDuration',  'ShowClockTime'}, ...
            'Text',   {'Time Since Last Trial',   'Time Since First Trial',   'Session Duration',     'Computer Time'}, ...
            'Prefix', {'Last trial: ',            'Since first trial: ',     'Session duration: ',   'Time: '})
    end

    methods (Static)
        function s = getComponentSpec()
            % s = gui.components.SessionClock.getComponentSpec()
            % How gui.BehaviorGUI.add builds this component. Constructed with
            % the container alone, then given the runtime; the one component
            % that also wants start(). See gui.ComponentSpec.
            s = gui.ComponentSpec();
            s.type          = 'SessionClock';
            s.label         = 'Session Clock';
            s.category      = 'Displays';
            s.description   = 'Clock, session duration, and time-since-trial readouts';
            s.shape         = "parent";
            s.attachRuntime = true;
            s.start         = true;
            s.options       = [ ...
                gui.ComponentSpecOption('name','PreferenceTag','inputType','text'), ...
                gui.ComponentSpecOption('name','FontSize','inputType','numeric')];
        end
    end

    methods

        function obj = SessionClock(parent, options)
            % gui.components.SessionClock(parent, options)
            % Construct a SessionClock embedded in a ui container.
            %
            % Parameters:
            %   parent        - Any UI container (uifigure, uigridlayout cell, uipanel, etc.).
            %   PreferenceTag - getpref/setpref group; default is the ancestor figure's Tag.
            %   UpdatePeriod  - Timer refresh interval in seconds (default: 1).
            %   FontSize      - Label font size in points (default: 12), overridden
            %                   by a saved preference if one exists.
            %   FontColor     - Label font color [R G B] (default: [0 0 0]).
            %   ShowTimeSinceLastTrial, ShowTimeSinceFirstTrial, ShowSessionDuration,
            %   ShowClockTime - Initial visibility, overridden by a saved preference if one exists.
            arguments
                parent
                options.PreferenceTag (1,:) char = ''
                options.UpdatePeriod  (1,1) double {mustBePositive, mustBeFinite} = 1
                options.FontSize      (1,1) double {mustBePositive, mustBeFinite} = 12
                options.FontColor     (1,3) double {mustBeNonnegative} = [0 0 0]
                options.ShowTimeSinceLastTrial  (1,1) logical = true
                options.ShowTimeSinceFirstTrial (1,1) logical = true
                options.ShowSessionDuration     (1,1) logical = true
                options.ShowClockTime           (1,1) logical = true
            end

            obj.ShowTimeSinceLastTrial  = options.ShowTimeSinceLastTrial;
            obj.ShowTimeSinceFirstTrial = options.ShowTimeSinceFirstTrial;
            obj.ShowSessionDuration     = options.ShowSessionDuration;
            obj.ShowClockTime           = options.ShowClockTime;
            obj.UpdatePeriod            = options.UpdatePeriod;
            obj.FontSize_               = gui.components.SessionClock.clampFontSize_(options.FontSize);

            obj.PreferenceTag = options.PreferenceTag;
            if isempty(obj.PreferenceTag)
                obj.PreferenceTag = gui.components.SessionClock.inferPreferenceTag_(parent);
            end

            obj.buildUI_(parent, obj.FontSize_, options.FontColor);
            obj.loadPreferences_();
            obj.buildTimer_();
            obj.updateDisplay_();
        end

        function attachRuntime(obj, RUNTIME)
            % obj.attachRuntime(RUNTIME)
            % Wire NewData and ModeChange listeners and capture the session
            % start time. Replaces any previously attached listener, and
            % releases a hold left over from an earlier session: attaching a
            % runtime is what says this clock is timing a new one.
            arguments
                obj
                RUNTIME % epsych.Runtime
            end
            delete(obj.NewDataListener_);
            delete(obj.ModeListener_);
            obj.StopTime_ = NaT;
            obj.SessionStartTime_ = NaT;
            obj.Runtime_ = RUNTIME;
            try
                if ~isnat(RUNTIME.StartTime)
                    obj.SessionStartTime_ = RUNTIME.StartTime;
                end
            catch
            end
            if isnat(obj.SessionStartTime_)
                obj.SessionStartTime_ = datetime('now');
            end
            obj.seedTrialTimes_(RUNTIME);
            obj.NewDataListener_ = addlistener(RUNTIME.EVENTS, 'NewData', @(~,ev) obj.onNewData_(ev));
            obj.ModeListener_ = addlistener(RUNTIME.EVENTS, 'ModeChange', @(~,ev) obj.onModeChange_(ev));
            obj.updateDisplay_();
            vprintf(2, 'SessionClock attached to runtime')
        end

        function refresh(obj)
            % obj.refresh()
            % Apply the current Show* properties and redraw immediately,
            % instead of waiting for the next timer tick.
            obj.updateDisplay_();
        end

        function sz = get.FontSize(obj)
            sz = obj.FontSize_;
        end

        function tf = get.IsStopped(obj)
            tf = ~isnat(obj.StopTime_);
        end

        function set.FontSize(obj, points)
            obj.setFontSize(points);
        end

        function setFontSize(obj, points)
            % obj.setFontSize(points)
            % Set the label font size, in points. Sizes outside 6-72 are
            % clamped rather than refused, so a scripted value cannot leave
            % the display unreadable. Applies at once and persists like a
            % menu choice.
            arguments
                obj
                points (1,1) double {mustBePositive, mustBeFinite}
            end
            obj.FontSize_ = gui.components.SessionClock.clampFontSize_(points);
            obj.applyFontSize_();
            obj.saveFontPreference_();
        end

        function start(obj)
            % obj.start()
            % Start the periodic display-refresh timer.
            wasTicking = obj.isTicking_();
            obj.Started_ = true;
            obj.applyTickRequirement_();
            if ~wasTicking && obj.isTicking_()
                vprintf(2, 'SessionClock started')
            end
        end

        function stop(obj)
            % obj.stop()
            % Stop the periodic display-refresh timer. This is the host's own
            % decision and outranks the run mode: a clock stopped here does not
            % start ticking again because a session did.
            wasTicking = obj.isTicking_();
            obj.Started_ = false;
            obj.applyTickRequirement_();
            if wasTicking
                vprintf(2, 'SessionClock stopped')
            end
        end

        function resetSessionDuration(obj)
            % obj.resetSessionDuration()
            % Restart the Session Duration line from 0 now. Only that line
            % moves: the time since the first and the last trial are facts
            % about trials and keep their origins. On a stopped session the
            % origin is the stop instant, so the held line reads 0 rather
            % than clamping a future origin. The reset is written to
            % RUNTIME.NOTES, since nothing else in the data file would show
            % that the duration was not measured from the session start.
            if obj.IsStopped
                obj.SessionStartTime_ = obj.StopTime_;
            else
                obj.SessionStartTime_ = datetime('now');
            end
            obj.updateDisplay_();
            if ~isempty(obj.Runtime_)
                epsych.SessionNotes.log(obj.Runtime_, 'Session Clock: session duration reset to 0');
            end
            vprintf(2, 'SessionClock session duration reset')
        end

        function sessionStopped(obj, when)
            % obj.sessionStopped(when)
            % Hold every readout, computer time included, at the instant the
            % session ended, and stop the refresh timer.
            % Normally the ModeChange listener calls this; a paradigm that ends
            % a run some other way can call it by hand.
            %   when - the stop instant. Default now.
            arguments
                obj
                when (1,1) datetime = datetime('now')
            end
            if obj.IsStopped, return; end % the first stop is the one that ended the session
            obj.StopTime_ = when;
            obj.updateDisplay_();
            vprintf(2, 'SessionClock holding elapsed times at the end of the session')
        end

        function sessionResumed(obj)
            % obj.sessionResumed()
            % Release a hold and measure to the wall clock again. Called by the
            % ModeChange listener when a run starts; the elapsed times continue
            % from their existing origins, so a clock that should time the NEW
            % session wants attachRuntime instead.
            if ~obj.IsStopped, return; end
            obj.StopTime_ = NaT;
            obj.updateDisplay_();
            vprintf(2, 'SessionClock resumed')
        end

        function delete(obj)
            % Clean up the timer, listener, and context menu.
            try
                stop(obj.Timer_);
                delete(obj.Timer_);
            catch ME
                vprintf(0, 1, ME)
            end
            delete(obj.NewDataListener_);
            delete(obj.ModeListener_);
            try
                if ~isempty(obj.ContextMenuH) && isvalid(obj.ContextMenuH)
                    delete(obj.ContextMenuH);
                end
            catch
            end
        end

    end % public methods

    methods (Access = private)

        function buildUI_(obj, parent, fontSize, fontColor)
            % Lay out one row per line in a grid. Rows use 'fit' height
            % and labels use WordWrap so a line never clips: hidden rows
            % collapse to zero height instead of reserving clipped, blank
            % space, and shown rows grow to fit wrapped text.
            obj.PanelH = uipanel(parent, 'BorderType', 'none');

            n = numel(obj.LINES_);
            g = uigridlayout(obj.PanelH, [n 2]);
            g.RowHeight   = repmat({'fit'}, 1, n);
            g.ColumnWidth = {'fit', '1x'};
            g.RowSpacing  = 2;
            g.ColumnSpacing = 8;
            g.Padding     = [4 4 4 4];
            obj.GridH = g;

            % Two labels per row so the caption stays left-justified while
            % the time is right-justified, keeping the digits aligned.
            for i = 1:n
                key = obj.LINES_(i).Key;
                cap = uilabel(g, ...
                    'Text',                strtrim(obj.LINES_(i).Prefix), ...
                    'HorizontalAlignment', 'left', ...
                    'FontSize',            fontSize, ...
                    'FontColor',           fontColor);
                cap.Layout.Row    = i;
                cap.Layout.Column = 1;
                obj.PrefixH.(key) = cap;

                lbl = uilabel(g, ...
                    'Text',                '', ...
                    'HorizontalAlignment', 'right', ...
                    'FontSize',            fontSize, ...
                    'FontColor',           fontColor);
                lbl.Layout.Row    = i;
                lbl.Layout.Column = 2;
                obj.LabelH.(key) = lbl;
            end

            obj.buildContextMenu_(ancestor(parent, 'figure'));
        end

        function buildContextMenu_(obj, hostFig)
            % Right-click menu with one checked toggle per line, plus a
            % Font Size submenu. The submenu's entries are rebuilt on open
            % (see refreshFontMenu_) rather than on every timer tick.
            if isempty(hostFig), return; end
            try
                cm = uicontextmenu(hostFig);
                for i = 1:numel(obj.LINES_)
                    key = obj.LINES_(i).Key;
                    uimenu(cm, 'Text', obj.LINES_(i).Text, 'Tag', ['line|' key], ...
                        'MenuSelectedFcn', @(~,~) obj.toggleLine_(key));
                end
                obj.FontMenuH_ = uimenu(cm, 'Text', 'Font Size', 'Tag', 'fontmenu', ...
                    'Separator', 'on');
                obj.refreshFontMenu_();
                uimenu(cm, 'Text', 'Reset Session Duration to 0', 'Tag', 'resetduration', ...
                    'Separator', 'on', 'MenuSelectedFcn', @(~,~) obj.resetSessionDuration());
                try
                    cm.ContextMenuOpeningFcn = @(~,~) obj.refreshMenus_();
                catch
                    cm.Callback = @(~,~) obj.refreshMenus_(); % legacy figure
                end
                obj.ContextMenuH = cm;
                obj.PanelH.ContextMenu = cm;
                fns = fieldnames(obj.LabelH);
                for k = 1:numel(fns)
                    obj.LabelH.(fns{k}).ContextMenu = cm;
                    obj.PrefixH.(fns{k}).ContextMenu = cm;
                end
            catch ME
                vprintf(3, 'gui.components.SessionClock: context menu unavailable: %s', ME.message)
            end
        end

        function buildTimer_(obj)
            % Create the internal display-refresh timer.
            T = timer();
            T.Name           = 'SessionClock';
            T.Tag            = 'EPsychSessionClock';
            T.BusyMode       = 'drop';
            T.ExecutionMode  = 'fixedRate';
            T.TasksToExecute = inf;
            T.Period         = obj.UpdatePeriod;
            T.TimerFcn       = @(~,~) obj.tick_();
            T.ErrorFcn       = @(~, ev) vprintf(0, 1, 'SessionClock error: %s', ev.Data.message);
            obj.Timer_       = T;
        end

        function toggleLine_(obj, key)
            % Right-click menu handler: flip one line's visibility, apply
            % it immediately, and remember the choice.
            idx = strcmp({obj.LINES_.Key}, key);
            prop = obj.LINES_(idx).Prop;
            obj.(prop) = ~obj.(prop);
            obj.updateDisplay_();
            obj.savePreferences_();
        end

        function onModeChange_(obj, ev)
            % Terminal modes hold the elapsed readouts; a run releases them.
            % Both of a stop's two broadcasts land here -- RunExpt's Stop when
            % the operator presses it, ep_TimerFcn_Stop's Idle once the timer
            % has wound up -- and the first one is the stop instant. Pause is
            % deliberately neither: wall time passes during one.
            try
                mode = ev.NewMode;
                if mode.isIdle()
                    obj.sessionStopped();
                elseif mode == hw.DeviceState.Record || mode == hw.DeviceState.Preview
                    obj.sessionResumed();
                end
            catch ME
                % A paradigm may broadcast something other than an
                % hw.DeviceState; that is not this widget's business to fail on.
                vprintf(3, 'gui.components.SessionClock: ignoring mode change (%s)', ME.message)
            end
        end

        function onNewData_(obj, ev)
            % Stamp the trial clocks from a completed trial. The times are
            % the records' own computerTimestamp (the first record for the
            % first-trial line, the newest for the last-trial line), so a
            % listener that ran late still reads when the trial ended; an
            % event carrying no records falls back to now. A trial arriving
            % after the session stopped is ignored: the display stands at
            % the stop instant, and stamping it there would only read as a
            % trial that took no time. A review re-notifies NewData as it
            % seeks, which says nothing about the wall clock.
            if obj.IsStopped, return; end
            try
                if ~isempty(obj.Runtime_) && obj.Runtime_.ReviewMode, return; end
            catch
            end
            [first, last] = gui.components.SessionClock.recordTimes_(ev);
            if isnat(first), first = datetime('now'); end
            if isnat(last),  last  = datetime('now'); end
            obj.noteCompletion_(first, last);
            obj.updateDisplay_();
        end

        function noteCompletion_(obj, first, last)
            % Widen the [first, last] completion span to include this one.
            % Boxes complete independently, so first is the earliest seen
            % on any box and last the latest.
            if isnat(obj.FirstTrialTime_) || first < obj.FirstTrialTime_
                obj.FirstTrialTime_ = first;
            end
            if isnat(obj.LastTrialTime_) || last > obj.LastTrialTime_
                obj.LastTrialTime_ = last;
            end
        end

        function seedTrialTimes_(obj, RUNTIME)
            % seedTrialTimes_(obj, RUNTIME)
            % Start the trial clocks from trials already completed before
            % this clock was attached (a GUI rebuilt or a clock added mid-
            % session). A trial that has only been DISPATCHED -- trial 1 is,
            % the moment the session starts -- has not happened yet, so with
            % no completed record the lines read "--".
            obj.FirstTrialTime_ = NaT;
            obj.LastTrialTime_  = NaT;
            try
                if RUNTIME.ReviewMode, return; end
                T = RUNTIME.TRIALS;
                % ep_TimerFcn_Start creates no DATA field; the first completed
                % trial does.
                if isempty(T) || ~isfield(T, 'DATA'), return; end
                for i = 1:numel(T)
                    [first, last] = gui.components.SessionClock.dataTimes_(T(i).DATA);
                    if isnat(first), continue; end
                    obj.noteCompletion_(first, last);
                end
            catch ME
                vprintf(3, 'gui.components.SessionClock: trial clocks not seeded from the runtime (%s)', ME.message)
            end
        end

        function updateDisplay_(obj)
            % Single source of truth: every call re-applies row visibility
            % from the current Show* properties, refreshes all label text,
            % and syncs the context menu's checkmarks — so programmatic
            % property changes, menu toggles, and timer ticks all converge
            % on the same displayed state.
            if isempty(obj.GridH) || ~isvalid(obj.GridH), return; end

            timeSource = struct( ...
                'LastTrial',       obj.LastTrialTime_, ...
                'FirstTrial',      obj.FirstTrialTime_, ...
                'SessionDuration', obj.SessionStartTime_);

            rh = cell(1, numel(obj.LINES_));
            for i = 1:numel(obj.LINES_)
                L   = obj.LINES_(i);
                tf  = obj.(L.Prop);
                lbl = obj.LabelH.(L.Key);
                lbl.Visible = matlab.lang.OnOffSwitchState(tf);
                obj.PrefixH.(L.Key).Visible = lbl.Visible;
                if tf
                    rh{i} = 'fit';
                else
                    rh{i} = 0;
                end

                if strcmp(L.Key, 'ClockTime')
                    t = obj.elapsedReference_();
                    t.Format = 'HH:mm:ss';
                    lbl.Text = char(t);
                else
                    lbl.Text = obj.formatLine_('', timeSource.(L.Key));
                end
            end
            obj.GridH.RowHeight = rh;
            obj.refreshMenuChecks_();
            obj.applyTickRequirement_();
        end

        function tick_(obj)
            % tick_(obj)
            % The once-a-second refresh. Only the text can have changed since
            % the last one: which lines show, their row heights and the
            % menu's check marks follow the Show* properties, and everything
            % that changes those calls updateDisplay_ itself. Re-applying
            % them here cost more than the text did -- eight visibility
            % writes, a layout write and a findall over the menu, every
            % second of every session, each one more for the window to
            % repaint.
            if isempty(obj.GridH) || ~isvalid(obj.GridH), return; end

            timeSource = struct( ...
                'LastTrial',       obj.LastTrialTime_, ...
                'FirstTrial',      obj.FirstTrialTime_, ...
                'SessionDuration', obj.SessionStartTime_);

            for i = 1:numel(obj.LINES_)
                L = obj.LINES_(i);
                if ~obj.(L.Prop), continue; end      % hidden: updateDisplay_ fills it when shown
                if strcmp(L.Key, 'ClockTime')
                    t = obj.elapsedReference_();
                    t.Format = 'HH:mm:ss';
                    txt = char(t);
                else
                    txt = obj.formatLine_('', timeSource.(L.Key));
                end
                lbl = obj.LabelH.(L.Key);
                if ~strcmp(lbl.Text, txt)
                    lbl.Text = txt;
                end
            end
            obj.applyTickRequirement_();
        end

        function tf = isTicking_(obj)
            % tf = isTicking_(obj)
            % Whether the refresh timer is currently running.
            tf = ~isempty(obj.Timer_) && isvalid(obj.Timer_) && strcmp(obj.Timer_.Running, 'on');
        end

        function applyTickRequirement_(obj)
            % Run the refresh timer only while something on the widget can
            % change. A stopped session holds every line, computer time
            % included, so it needs no timer at all; a run releasing the hold
            % starts one again, since every path through updateDisplay_ ends
            % here. Stopping from inside the timer's own callback is allowed.
            if isempty(obj.Timer_) || ~isvalid(obj.Timer_), return; end
            want = obj.Started_ && ~obj.IsStopped;
            if want && ~obj.isTicking_()
                obj.Timer_.Period = obj.UpdatePeriod;
                start(obj.Timer_);
            elseif ~want && obj.isTicking_()
                stop(obj.Timer_);
            end
        end

        function refreshMenus_(obj)
            % Context-menu opening handler: bring both the line checkmarks
            % and the font entries up to date with the current state.
            obj.refreshMenuChecks_();
            obj.refreshFontMenu_();
        end

        function refreshFontMenu_(obj)
            % Presets plus relative steps and a prompt, rebuilt on open so
            % the check mark and the custom entry follow a size that was set
            % programmatically.
            m = obj.FontMenuH_;
            if isempty(m) || ~isvalid(m), return; end
            delete(m.Children);

            sz = obj.FontSize_;
            for k = 1:numel(obj.FontPresets)
                n = obj.FontPresets(k);
                item = uimenu(m, 'Text', sprintf('%g pt', n), ...
                    'MenuSelectedFcn', @(~,~) obj.setFontSize(n));
                item.Checked = sz == n;
            end

            uimenu(m, 'Text', 'Larger', 'Separator', 'on', ...
                'MenuSelectedFcn', @(~,~) obj.setFontSize(sz + 2));
            uimenu(m, 'Text', 'Smaller', ...
                'MenuSelectedFcn', @(~,~) obj.setFontSize(max(sz - 2, obj.FONT_LIMITS(1))));

            item = uimenu(m, 'Text', 'Custom...', 'Separator', 'on', ...
                'MenuSelectedFcn', @(~,~) obj.promptFontSize_());
            item.Checked = ~ismember(sz, obj.FontPresets);
        end

        function promptFontSize_(obj)
            % inputdlg opens its own dialog, so it works from a uifigure; a
            % cancelled or unparseable entry is ignored.
            try
                a = inputdlg({'Font size (points):'}, 'Font Size', [1 30], ...
                    {num2str(obj.FontSize_)});
            catch ME
                vprintf(0, 1, 'gui.components.SessionClock: cannot prompt for a font size: %s', ME.message)
                return
            end
            if isempty(a), return; end

            n = str2double(strtrim(a{1}));
            if ~isfinite(n) || n <= 0
                vprintf(1, 'gui.components.SessionClock: "%s" is not a font size', strtrim(a{1}))
                return
            end
            obj.setFontSize(n);
        end

        function applyFontSize_(obj)
            % Push the current size onto every label. Rows are 'fit'-height,
            % so the widget grows or shrinks with the text.
            fns = fieldnames(obj.LabelH);
            for k = 1:numel(fns)
                lbl = obj.LabelH.(fns{k});
                if isempty(lbl) || ~isvalid(lbl), continue; end
                try
                    lbl.FontSize = obj.FontSize_;
                    obj.PrefixH.(fns{k}).FontSize = obj.FontSize_;
                catch ME
                    vprintf(3, 'gui.components.SessionClock: unable to set font size: %s', ME.message)
                end
            end
        end

        function refreshMenuChecks_(obj)
            % Sync menu checkmarks with the current Show* property values.
            cm = obj.ContextMenuH;
            if isempty(cm) || ~isvalid(cm), return; end
            items = findall(cm, 'Type', 'uimenu');
            for k = 1:numel(items)
                t = items(k).Tag;
                if startsWith(t, 'line|')
                    key = extractAfter(t, 'line|');
                    idx = strcmp({obj.LINES_.Key}, key);
                    items(k).Checked = obj.(obj.LINES_(idx).Prop);
                end
            end
        end

        function str = formatLine_(obj, prefix, t0)
            % str = formatLine_(obj, prefix, t0)
            % Format an elapsed duration since t0 (NaT reads as "not yet").
            if isempty(t0) || isnat(t0)
                str = [prefix '--'];
                return
            end
            secs = max(0, seconds(obj.elapsedReference_() - t0));
            str = [prefix gui.components.SessionClock.formatDuration_(secs, obj.Format)];
        end

        function t = elapsedReference_(obj)
            % t = elapsedReference_(obj)
            % The instant every line is measured to: the moment the session
            % stopped, once it has, so the durations report how long the
            % session ran rather than counting on into the night, and the
            % computer time reads when it ended.
            if obj.IsStopped
                t = obj.StopTime_;
            else
                t = datetime('now');
            end
        end

        function loadPreferences_(obj)
            % Apply a saved visibility choice, if one exists, on top of
            % the constructor-supplied defaults.
            obj.loadFontPreference_();
            try
                if ispref(obj.PreferenceTag, obj.PREF_KEY)
                    s = getpref(obj.PreferenceTag, obj.PREF_KEY);
                    for i = 1:numel(obj.LINES_)
                        f = obj.LINES_(i).Prop;
                        if isfield(s, f)
                            obj.(f) = logical(s.(f));
                        end
                    end
                    vprintf(3, 'gui.components.SessionClock: loaded saved line visibility')
                end
            catch ME
                vprintf(2, 'gui.components.SessionClock: failed to load saved preferences: %s', ME.message)
            end
        end

        function savePreferences_(obj)
            % Persist the current line visibility for this PreferenceTag.
            try
                s = struct();
                for i = 1:numel(obj.LINES_)
                    f = obj.LINES_(i).Prop;
                    s.(f) = obj.(f);
                end
                setpref(obj.PreferenceTag, obj.PREF_KEY, s);
            catch ME
                vprintf(2, 'gui.components.SessionClock: failed to save preferences: %s', ME.message)
            end
        end

        function loadFontPreference_(obj)
            % Apply a saved font size on top of the constructor's, under a
            % key of its own so an older visibility-only preference — and a
            % clock built before this control existed — still loads.
            try
                if ~ispref(obj.PreferenceTag, obj.PREF_KEY_FONT), return; end
                n = getpref(obj.PreferenceTag, obj.PREF_KEY_FONT);
                if ~isnumeric(n) || ~isscalar(n) || ~isfinite(n) || n <= 0, return; end
                obj.FontSize_ = gui.components.SessionClock.clampFontSize_(n);
                obj.applyFontSize_();
                vprintf(3, 'gui.components.SessionClock: loaded saved font size')
            catch ME
                vprintf(2, 'gui.components.SessionClock: failed to load saved font size: %s', ME.message)
            end
        end

        function saveFontPreference_(obj)
            % Persist the current font size for this PreferenceTag.
            try
                setpref(obj.PreferenceTag, obj.PREF_KEY_FONT, obj.FontSize_);
            catch ME
                vprintf(2, 'gui.components.SessionClock: failed to save font size: %s', ME.message)
            end
        end

    end % private methods

    methods (Static, Access = private)

        function tag = inferPreferenceTag_(parent)
            % Default PreferenceTag: the ancestor figure's Tag (which, for
            % a gui.BehaviorGUI subclass, is that GUI's own PreferenceTag), so
            % line visibility is remembered per BehaviorGUI without the host
            % needing to pass anything. Falls back to a fixed tag when no
            % ancestor figure exists yet (e.g. standalone construction).
            tag = '';
            try
                f = ancestor(parent, 'figure');
                if ~isempty(f) && isvalid(f) && ~isempty(f.Tag)
                    tag = f.Tag;
                end
            catch
            end
            if isempty(tag)
                tag = 'gui_SessionClock';
            end
        end

        function [first, last] = recordTimes_(ev)
            % [first, last] = recordTimes_(ev)
            % Completion times out of a NewData payload (an epsych.TrialsData
            % whose Data is one TRIALS entry). NaT when the event carries no
            % usable records, e.g. a paradigm broadcasting NewData itself.
            first = NaT;
            last  = NaT;
            try
                [first, last] = gui.components.SessionClock.dataTimes_(ev.Data.DATA);
            catch
            end
        end

        function [first, last] = dataTimes_(D)
            % [first, last] = dataTimes_(D)
            % computerTimestamp of the first and the newest record of a DATA
            % array; NaT where a record has none.
            first = NaT;
            last  = NaT;
            if ~isstruct(D) || isempty(D) || ~isfield(D, 'computerTimestamp'), return; end
            t = D(1).computerTimestamp;
            if isa(t, 'datetime') && isscalar(t), first = t; end
            t = D(end).computerTimestamp;
            if isa(t, 'datetime') && isscalar(t), last = t; end
        end

        function points = clampFontSize_(points)
            % points = clampFontSize_(points)
            % Round to whole points and hold inside FONT_LIMITS.
            lims = gui.components.SessionClock.FONT_LIMITS;
            points = min(max(round(points), lims(1)), lims(2));
        end

        function str = formatDuration_(totalSecs, fmt)
            % str = formatDuration_(totalSecs, fmt)
            % Convert total seconds to a display string per Format.
            totalSecs = max(0, totalSecs);
            switch lower(fmt)
                case 'hms'
                    h = floor(totalSecs / 3600);
                    m = floor(mod(totalSecs, 3600) / 60);
                    s = floor(mod(totalSecs, 60));
                    str = sprintf('%02d:%02d:%02d', h, m, s);
                case 'ms'
                    m = floor(totalSecs / 60);
                    s = floor(mod(totalSecs, 60));
                    str = sprintf('%02d:%02d', m, s);
                case 's'
                    str = sprintf('%.1f s', totalSecs);
                otherwise
                    str = sprintf(fmt, totalSecs);
            end
        end

    end
end
