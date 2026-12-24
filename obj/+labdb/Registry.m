classdef Registry < epsych.SubjectRegistry
    % labdb.Registry
    % The Caras lab database as EPsych's subject registry
    % (epsych.SubjectRegistry), over the lab database client (the package
    % labclient), which EPsych holds as the git submodule
    % external/CarasLabDB-client.
    %
    % This class and labdb.SessionBundle are the one door to that client:
    % nothing else in EPsych names labclient. They are optional twice over:
    % EPsych never needs them, and the adapter switches itself off
    % (isAvailable false, so the Customize dialog does not offer it) unless
    % the submodule is checked out, MATLAB is R2024b or later with the Database
    % Toolbox, and the client's interface is CLIENT_VERSION or later
    % (useLabClient says what is wrong). Turn it on with
    % labdb.Registry.enable() or RunExpt > Customize > Subject Registry.
    %
    % It records through labclient, which every toolbox on the computer shares:
    % one settings struct (server, login, storage roots), one password in the
    % MATLAB vault, one sender; EPsych's records wait in its own outbox
    % (tool "epsych"). Set those up once in labclient's Database window
    % (openSettings, or the lamp in Subjects & Projects).
    %
    % What it records:
    %   - a session, as a behavior event whose id is the session's SessionUID,
    %     with the saved data file as its output (labdb.SessionBundle);
    %   - a weighing typed into the roster, as a husbandry event. A second
    %     weighing of the same animal the same day, while the first is still
    %     waiting to be sent, REPLACES it -- a typo fix is not a second
    %     weighing. Once the first was sent it cannot be changed from here: the
    %     second is a weighing of its own, the first stays in the database, and
    %     the log says so, in red, with the event to retract there if it was a
    %     mistake (labclient records events; it does not withdraw them).
    % A session saved again (RunExpt's Save Data) replaces its record while it
    % waits; once sent, the new bytes are registered as replacing the old file.
    %
    % It never waits on the network during a run: sessionRunning(true)
    % suspends labclient's sender until sessionRunning(false). Reads
    % (subjectStatus) come from labclient.SubjectCache; refreshStatus and
    % findSubjects without CacheOnly may contact the server, bounded by its
    % ConnectTimeout, and EPsych never calls them during a run.
    %
    % See also: documentation/labdb/labdb_Registry.md, epsych.SubjectRegistry,
    %   labdb.SessionBundle

    properties (Constant)
        % The version of labclient's interface this adapter is written for
        % (labclient.Api.Version), given to useLabClient. 23 is the first
        % with labclient.Help, which openHelp uses.
        CLIENT_VERSION = 23
        % EPsych's own page about the lab database (helpEntries' first entry).
        HELP_PAGE = 'https://github.com/dstolz/epsych2/blob/master/documentation/labdb/labdb_Registry.md'
        % The name EPsych's records and outbox carry (labclient.Sync.registerTool).
        TOOL = labdb.SessionBundle.TOOL
    end

    properties (Access = private)
        Suspension_ = []                % labclient.Sync.suspend() handle while a run is on
        Weighings_                      % containers.Map: subject|yyyy-MM-dd -> pending event id
    end

    methods (Static)
        function s = adapterLabel()
            s = "Lab DB (CarasLabDB)";
        end

        function [ok, why] = isAvailable(folder)
            % [ok, why] = labdb.Registry.isAvailable()
            % [ok, why] = labdb.Registry.isAvailable(folder)
            % Whether the lab database client can be used here: the
            % submodule external/CarasLabDB-client is checked out, MATLAB is
            % R2024b or later with the Database Toolbox, and the client's
            % interface is CLIENT_VERSION or later. WHY is one sentence for a
            % person when it cannot. Never throws, and sends nothing. FOLDER
            % names another place for the submodule (tests of its absence).
            if nargin < 1 || strlength(string(folder)) == 0
                folder = fullfile(fileparts(fileparts(fileparts(mfilename('fullpath')))), 'external', 'CarasLabDB-client');
            end
            ok = false;
            why = "";
            try
                if isMATLABReleaseOlderThan("R2024b")
                    why = "The lab database client needs MATLAB R2024b or later.";
                    return
                end
                if ~license('test', 'Database_Toolbox')
                    why = "The lab database client needs the Database Toolbox.";
                    return
                end
                % The client's folder is not on the path as a rule: epsych_startup
                % leaves it off, and useLabClient puts the one right folder on
                % it, once. Checked each time, because it is cheap when the
                % package is there, and a path reset must not leave this
                % adapter believing in a package that is gone.
                if exist('labclient.Api', 'class') == 8 && labclient.Api.Version >= labdb.Registry.CLIENT_VERSION
                    ok = true;
                else
                    if exist('labclient.Api', 'class') ~= 8 && ~isfile(fullfile(folder, 'useLabClient.m'))
                        why = "The lab database client is missing: run git submodule update --init.";
                        return
                    end
                    if exist('labclient.Api', 'class') ~= 8, addpath(folder); end
                    [ok, w] = useLabClient(labdb.Registry.CLIENT_VERSION);
                    if ~ok
                        why = string(w);
                        return
                    end
                end
                labclient.Sync.registerTool(labdb.Registry.TOOL);
            catch ME
                ok = false;
                why = string(ME.message);
            end
        end

        function enable()
            % Use the lab database as this computer's subject registry.
            epsych.SubjectRegistry.setConfiguredClass('labdb.Registry');
        end

        function disable()
            epsych.SubjectRegistry.setConfiguredClass('');
        end
    end

    methods
        function obj = Registry()
            [ok, why] = labdb.Registry.isAvailable();
            if ~ok
                error('labdb:Registry:Unavailable', 'The lab database cannot be used here. %s', why);
            end
            obj.Weighings_ = containers.Map('KeyType', 'char', 'ValueType', 'char');
            labdb.Registry.startSender_();
        end

        function delete(obj)
            obj.Suspension_ = [];
        end

        function tf = isEnabled(~)
            tf = true;
        end

        function s = label(~)
            s = "Lab DB";
        end

        function st = status(~)
            st = epsych.SubjectRegistry.blankStatus();
            try
                d = labclient.DB.status();
                st.State = string(d.State);
                st.Message = string(d.Message);
            catch ME
                st.State = "attention";
                st.Message = string(ME.message);
            end
            try
                c = labclient.Outbox.counts();
                st.Pending = double(c.pending);
                st.NeedYou = double(c.held) + double(c.failed);
                % Damaged record files, counted apart from interface 20 on;
                % the client's own lamp counts them as needing a person.
                if isfield(c, 'unreadable'), st.NeedYou = st.NeedYou + double(c.unreadable); end
            catch ME
                vprintf(2, 'labdb.Registry: outbox counts unavailable (%s)', ME.message);
            end
        end

        function sessionRunning(obj, tf)
            if tf
                if isempty(obj.Suspension_)
                    obj.Suspension_ = labclient.Sync.suspend();
                end
            else
                obj.Suspension_ = [];   % clearing the handle resumes the sender
            end
            labdb.Registry.startSender_();
        end

        function sessionSaved(obj, records)
            if ~labdb.Registry.recordingOn_(), return, end
            s = labclient.Settings.load();
            for i = 1:numel(records)
                rec = records(i);
                try
                    obj.recordSession_(rec, s);
                catch ME
                    vprintf(0, 1, 'Lab database: the session of %s was not recorded (%s).', rec.Subject, ME.message);
                    vprintf(2, ME);
                end
            end
        end

        function weightMeasured(obj, subject, grams, when)
            if ~labdb.Registry.recordingOn_() || ~(isfinite(grams) && grams > 0), return, end
            try
                s = labclient.Settings.load();
                b = labdb.SessionBundle.weight(subject, grams, when, s);
                if isempty(when.TimeZone), when.TimeZone = 'local'; end
                key = sprintf('%s|%s', labdb.SessionBundle.subjectId(subject.RegistryID, subject.Name), ...
                    char(string(when, 'yyyy-MM-dd')));
                % The same animal again the same day, its first weighing still
                % waiting: a correction, so it takes the first one's place.
                earlier = "";
                if obj.Weighings_.isKey(key)
                    prior = string(obj.Weighings_(key));
                    if labdb.Registry.isWaiting_(prior)
                        b = labdb.Registry.withId_(b, prior);
                    else
                        earlier = prior;
                    end
                end
                [~, why] = labclient.Outbox.put(b);
                labdb.Registry.startSender_();
                obj.Weighings_(key) = char(b.bundle_id);
                vprintf(1, 'Weighing of %s (%.1f g) kept for the lab database.', subject.Name, grams);
                labdb.Registry.sayHeld_('weighing', subject.Name, why);
                if earlier ~= ""
                    labdb.Registry.sayEarlierWeighing_(subject.Name, earlier);
                end
            catch ME
                vprintf(0, 1, 'Lab database: the weighing of %s was not recorded (%s).', subject.Name, ME.message);
                vprintf(2, ME);
            end
        end

        function T = subjectStatus(~, registryIds)
            T = epsych.SubjectRegistry.emptyStatus(registryIds);
            if isempty(registryIds), return, end
            C = labclient.SubjectCache.status(reshape(string(registryIds), [], 1));
            T.Known = logical(C.known);
            T.Endpointed = logical(C.is_endpointed);
            T.EndpointAt = labdb.Registry.zoned_(C.endpoint_at);
            T.WeightG = double(C.latest_weight_g);
            T.WeightAt = labdb.Registry.zoned_(C.latest_weight_at);
            T.BaselineG = double(C.baseline_weight_g);
            T.AsOf = labdb.Registry.zoned_(C.as_of);
        end

        function T = findSubjects(~, filter)
            T = epsych.SubjectRegistry.emptySubjects();
            if nargin < 2 || ~isstruct(filter), filter = struct(); end
            cacheOnly = isfield(filter, 'CacheOnly') && logical(filter.CacheOnly);
            b = [];
            if ~cacheOnly
                b = labclient.DB.connect();
            end
            if isempty(b)
                return
            end
            f = struct();
            if isfield(filter, 'Project') && strlength(filter.Project) > 0
                f.ProjectId = string(filter.Project);
            end
            S = b.subjects(f);
            if height(S) == 0, return, end
            P = b.projects();
            names = strings(height(S), 1);
            for k = 1:height(S)
                hit = string(P.project_id) == string(S.project_id(k));
                if any(hit), names(k) = string(P.name(find(hit, 1))); end
            end
            species = labdb.Registry.speciesNames_(b, string(S.species_code));
            endp = false(height(S), 1);
            try
                C = labclient.SubjectCache.status(reshape(string(S.subject_id), [], 1));
                endp = logical(C.is_endpointed);
            catch ME
                vprintf(2, 'labdb.Registry: no cached endpoints (%s)', ME.message);
            end
            % lab.subject has date_of_birth; a backend that leaves it out
            % (an older client, the test fake) means "not known".
            dob = NaT(height(S), 1);
            if ismember('date_of_birth', S.Properties.VariableNames)
                dob = labdb.Registry.dateOf_(S.date_of_birth);
            end
            T = table(string(S.subject_id), names, string(S.project_id), ...
                labdb.Registry.sexWord_(string(S.sex)), species, dob, endp, ...
                'VariableNames', epsych.SubjectRegistry.emptySubjects().Properties.VariableNames);
        end

        function T = projects(~)
            T = epsych.SubjectRegistry.emptyProjects();
            b = labclient.DB.connect();
            if isempty(b), return, end
            P = b.projects();
            if height(P) == 0, return, end
            active = true(height(P), 1);
            if ismember('is_active', P.Properties.VariableNames)
                active = logical(P.is_active);
            end
            T = table(string(P.project_id), string(P.name), active, ...
                'VariableNames', {'RegistryID', 'Name', 'IsActive'});
        end

        function rep = refreshStatus(~, registryIds)
            rep = struct('OK', false, 'Message', "");
            try
                r = labclient.SubjectCache.refresh(reshape(string(registryIds), [], 1), Budget=10);
                rep.OK = logical(r.Connected);
                rep.Message = string(r.Message);
                if rep.OK && rep.Message == ""
                    rep.Message = sprintf("Read %d subject(s) from the lab database", r.Refreshed);
                    if ~isempty(r.NotFound)
                        rep.Message = rep.Message + sprintf("; not in it: %s", strjoin(r.NotFound, ", "));
                    end
                    rep.Message = rep.Message + ".";
                end
            catch ME
                rep.Message = "The lab database could not be read: " + string(ME.message);
            end
        end

        function openSettings(~)
            labclient.Panel.open();
        end

        function E = helpEntries(~)
            % The three Help entries every lab program has, worded as the
            % client's INTEGRATING.md words them: this program's own page,
            % and the client's pages about its lamp and its Database window.
            E = struct('Label', {'Lab Database Help', 'Help: the lamp', 'Help: the Database window'}, ...
                'Topic', {'page', 'lamp', 'database_window'});
        end

        function openHelp(~, topic, parent)
            % openHelp(topic, parent)
            % "page" (the default) opens EPsych's page about the lab database
            % (HELP_PAGE) in the web browser; "lamp" and "database_window"
            % open the client's own help (labclient.Help), which says itself,
            % over PARENT, when no browser opens. Never throws.
            if nargin < 2, topic = "page"; end
            if nargin < 3, parent = []; end
            try
                topic = string(topic);
                if isscalar(topic) && any(topic == ["lamp" "database_window"]) && labdb.Registry.isAvailable()
                    labclient.Help.open(topic, parent);
                    return
                end
                if web(labdb.Registry.HELP_PAGE, '-browser') ~= 0
                    vprintf(1, 'Lab database: no web browser opened. The page is %s', labdb.Registry.HELP_PAGE);
                end
            catch ME
                vprintf(1, 'Lab database: help could not be opened (%s). The page is %s', ...
                    ME.message, labdb.Registry.HELP_PAGE);
            end
        end
    end

    methods (Access = private)
        function recordSession_(obj, rec, s)
            % A record being sent this moment (by another MATLAB) cannot be
            % replaced; it will be "done" in a moment, and then the new bytes
            % go as a replacing file. A few short tries settle it.
            for attempt = 1:5
                try
                    obj.recordSessionOnce_(rec, s);
                    return
                catch ME
                    if ~strcmp(ME.identifier, 'labclient:Outbox:Claimed') || attempt == 5
                        rethrow(ME);
                    end
                    pause(0.4);
                end
            end
        end

        function recordSessionOnce_(~, rec, s)
            b = labdb.SessionBundle.behavior(rec, s);
            id = string(b.bundle_id);
            [prior, state] = labclient.Outbox.read(id);
            if state == "" || state ~= "done"
                % Not sent yet (or never kept): this capture is the record.
                [~, why] = labclient.Outbox.put(b);
                vprintf(1, 'Session of %s kept for the lab database (%s).', rec.Subject, id);
                labdb.Registry.sayHeld_('session', rec.Subject, why);
                return
            end
            % Sent already, and saved again since: the new bytes are a file of
            % that event, replacing the one it was sent with.
            newOut = b.record.outputs;
            oldOut = prior.record.outputs;
            if isempty(newOut), return, end
            if ~isempty(oldOut) && string(oldOut(1).sha256) == string(newOut(1).sha256)
                return   % same bytes: nothing new to say
            end
            item = newOut(1);
            if ~isempty(oldOut)
                item.replaces = string(oldOut(1).artifact_id);
            end
            labclient.Outbox.put(labclient.Bundles.files(Tool=labdb.Registry.TOOL, EventId=id, Artifacts=item, ...
                CapturedBy=labclient.Bundles.capturedBy(s)));
            vprintf(1, 'Session of %s saved again: the new file is kept for the lab database.', rec.Subject);
        end
    end

    methods (Static, Access = private)
        function tf = recordingOn_()
            % Records are kept only while the lab database is turned on in
            % labclient's settings (as ephys_analysis does); the lamp then
            % reads "off" and the settings window turns it on.
            tf = false;
            try
                tf = logical(labclient.Settings.load().Enabled);
            catch ME
                vprintf(0, 1, ME);
            end
            if ~tf
                vprintf(2, 'labdb.Registry: the lab database is turned off on this computer; nothing recorded.');
            end
        end

        function startSender_()
            % The shared sender, one timer per MATLAB, only when the lab
            % database is turned on in labclient's settings. Asked again
            % after each run and weighing, because EPsych's error path
            % (ep_TimerFcn_Error) deletes every timer; a no-op while the
            % timer is there. Never throws.
            try
                labclient.Sync.start(IfEnabled=true);
            catch ME
                vprintf(0, 1, ME);
            end
        end

        function sayHeld_(what, name, why)
            % A record the database would refuse is kept and held; WHY is
            % Outbox.put's reasons, empty when there is nothing to say.
            if isempty(why), return, end
            vprintf(1, 'Lab database: the %s of %s was kept and is held (%s).', ...
                what, name, char(strjoin(string(why), '; ')));
        end

        function tf = isWaiting_(id)
            tf = false;
            try
                [~, state] = labclient.Outbox.read(id);
                tf = any(state == ["pending" "held" "failed"]);
            catch
            end
        end

        function sayEarlierWeighing_(name, id)
            % Today's earlier weighing of this animal was sent before this
            % one was typed: it stays in the database as a weighing, beside
            % the new one. Nothing here can take it back, so a person is told
            % which event it is, in case the new value corrects it.
            try
                [prior, state] = labclient.Outbox.read(id);
                if ~any(state == ["done" "claimed"]), return, end
                was = "";
                d = prior.record.event.detail;
                if isfield(d, 'weight_g') && isnumeric(d.weight_g) && isscalar(d.weight_g)
                    was = sprintf(' (%.1f g)', d.weight_g);
                end
                vprintf(0, 1, ['The earlier weighing of %s today%s was already sent to the lab database and stays ' ...
                    'there as a weighing of its own. If this one corrects it, retract the earlier one in the lab ' ...
                    'database app: event %s.'], name, was, id);
            catch ME
                vprintf(2, 'labdb.Registry: the earlier weighing could not be looked up (%s)', ME.message);
            end
        end

        function b = withId_(b, id)
            b.bundle_id = id;
            b.record.event.event_id = id;
            b = labclient.Bundles.seal(b);
        end

        function t = zoned_(v)
            % Cache times arrive as zoned text, datetime, or missing.
            n = numel(v);
            t = NaT(n, 1, 'TimeZone', 'local');
            for k = 1:n
                try
                    x = v(k);
                    if iscell(x), x = x{1}; end
                    if isdatetime(x)
                        if ~isnat(x)
                            if isempty(x.TimeZone), x.TimeZone = 'local'; end
                            t(k) = x;
                        end
                    elseif (ischar(x) || isstring(x)) && strlength(string(x)) > 0 && ~ismissing(string(x))
                        t(k) = datetime(string(x), 'InputFormat', "yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxx", ...
                            'TimeZone', 'local');
                    end
                catch
                end
            end
        end

        function d = dateOf_(v)
            d = NaT(numel(v), 1);
            for k = 1:numel(v)
                try
                    x = v(k);
                    if iscell(x), x = x{1}; end
                    if isdatetime(x)
                        d(k) = x;
                    elseif strlength(string(x)) > 0 && ~ismissing(string(x))
                        d(k) = datetime(string(x), 'InputFormat', 'yyyy-MM-dd');
                    end
                catch
                end
            end
        end

        function w = sexWord_(c)
            % The database's M/F/U as the roster spells them (epsych.DefaultSubject).
            w = strings(numel(c), 1);
            w(c == "M") = "Male";
            w(c == "F") = "Female";
            w(c == "U") = "Unknown";
        end

        function n = speciesNames_(b, codes)
            n = codes;
            try
                Sp = b.species();
                for k = 1:numel(codes)
                    hit = string(Sp.code) == codes(k);
                    if any(hit), n(k) = string(Sp.common_name(find(hit, 1))); end
                end
            catch
            end
            n(ismissing(n)) = "";
        end
    end
end
