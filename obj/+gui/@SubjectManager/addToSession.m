function addToSession(self)
% addToSession(self)
% Commit the checked subjects into the session's CONFIG.
%
% Collects what the operator ticked and typed, hands it to
% epsych.SubjectRoster.assignToSession, and renders the report. All the
% decisions -- box assignment, protocol resolution, validation, all-or-nothing
% refusal -- belong to the engine, so this method has no rules of its own and
% the whole path stays testable without a window.
%
% The checked rows become the session's WHOLE subject list: whoever was in the
% table is removed as they land. What is ticked here is the operator's answer
% to "who is running", and leaving yesterday's subject behind it -- in a box,
% with a protocol, dispatching trials -- is the failure mode this prevents. The
% engine only clears once the batch is certain to commit, so a refused batch
% still leaves the session as it was, and the removed names are reported.
%
% On success the window closes and the session window is raised: the
% operator's next stop is the session, not this table. It stays open on
% failure, or when nothing was checked, so the operator can fix the problem
% without reopening it.
%
% See also: epsych.SubjectRoster.assignToSession, gui.SubjectManager.refresh
arguments
    self
end

% The commit yields to the event queue -- the registry question waits in a
% dialog, and RunExpt.setStatus ends assignToSession with a drawnow -- so a
% second click made while the first was still loading protocols used to run a
% whole nested commit there, close this window, and leave the first click to
% throw "Invalid or deleted object" on return. The second click is now dropped,
% and every yield is followed by a check that the window is still open (Escape
% or the close box can still end it mid-commit; the commit itself has landed).
if self.Committing_, return, end
self.Committing_ = true;
cleanup = onCleanup(@() localEndCommit(self));

ids = self.checkedIds_();
if isempty(ids)
    self.setStatus_('Tick at least one subject first.');
    return
end

boxes = nan(1, numel(ids));
protocols = cell(1, numel(ids));
for i = 1:numel(ids)
    if self.BoxOverrides_.isKey(ids{i})
        boxes(i) = self.BoxOverrides_(ids{i});
    end
    protocols{i} = self.resolveProtocol_(ids{i});
end

% The lab database's word on these animals (an endpoint recorded, a weight
% under baseline), from what it last told this computer: asked, never
% enforced, and a no-op unless a subject registry is set up.
if ~self.registryAction_('guard', ids) || ~isvalid(self)
    return
end

try
    report = self.Roster.assignToSession(self.RunExpt, ids, ...
        ProjectID = self.selectedProject_(), ...
        BoxIDs = boxes, ...
        Protocols = protocols, ...
        ReplaceExisting = true);
catch ME
    vprintf(0, 1, ME);
    if isvalid(self)
        uialert(self.H.figure, ME.message, 'Add to Session', 'Icon','error');
    end
    return
end

if ~isvalid(self)
    % Closed while the commit ran; RunExpt's own status bar reports the result.
    return
end

if report.aborted
    uialert(self.H.figure, report.message, 'Add to Session', 'Icon','warning');
    self.setStatus_(report.message);
    return
end

if ~report.ok
    detail = report.message;
    if ~isempty(report.skipped)
        detail = sprintf('%s\n\n%s', detail, localSkipList(report.skipped));
    end
    uialert(self.H.figure, detail, 'Add to Session', 'Icon','info');
    self.setStatus_(report.message);
    return
end

% Untick and clear the per-row overrides only for what actually went in, so a
% skipped subject keeps the box the operator typed for it.
added = {report.added.Name};
for i = 1:numel(self.Rows_)
    if ~any(strcmp(self.Rows_(i).Name, added)), continue, end
    id = self.Rows_(i).SubjectID;
    self.Checked_ = setdiff(self.Checked_, {id});
    if self.BoxOverrides_.isKey(id), self.BoxOverrides_.remove(id); end
    if self.ProtocolOverrides_.isKey(id), self.ProtocolOverrides_.remove(id); end
end

self.refresh();
self.setStatus_(report.message);

summary = localAddedList(report.added);
if ~isempty(report.removed)
    % Named only in a report the operator was already going to read: the
    % session table showing the new list is the primary evidence, and a dialog
    % on every commit would be in the way of the normal case.
    summary = sprintf('%s\n\nRemoved from the session:\n  %s', summary, ...
        strjoin(report.removed, sprintf('\n  ')));
end
if ~isempty(report.skipped)
    % Raised only once the report is dismissed: the alert belongs to this
    % window, so closing it out from under the operator would bury the list
    % of what didn't make it in.
    uialert(self.H.figure, sprintf('%s\n\n%s\n\n%s', report.message, summary, ...
        localSkipList(report.skipped)), 'Add to Session', 'Icon','info', ...
        'CloseFcn', @(~,~) localFinish(self));
else
    localFinish(self);
end

end

% -----------------------------------------------------------------------
function localEndCommit(self)
% Release the re-entry guard, unless the window went with the commit.
if isvalid(self)
    self.Committing_ = false;
end
end

% -----------------------------------------------------------------------
function localFinish(self)
% Raise the session window, then close this one: a full commit means the
% operator's next stop is the session, not this table.
localRaiseSession(self.RunExpt);
if isvalid(self)
    delete(self);
end
end

% -----------------------------------------------------------------------
function localRaiseSession(runExpt)
% Bring the session window forward so the operator sees the rows land in it.
% This window is closed by the caller straight after: a full commit is the end
% of the visit, and the operator's next stop is the session.
try
    if isempty(runExpt) || ~isvalid(runExpt), return, end
    if ~isfield(runExpt.H,'figure1') || ~isgraphics(runExpt.H.figure1), return, end

    % figure(), not uifigure(): the latter rejects a handle argument outright.
    fig = runExpt.H.figure1;
    fig.Visible = 'on';
    figure(fig);
catch ME
    vprintf(2, ME);
end
end

% -----------------------------------------------------------------------
function txt = localAddedList(added)
% One line per committed subject: name, box, protocol file name.
lines = cell(1, numel(added));
for i = 1:numel(added)
    [~, pn, pe] = fileparts(added(i).Protocol);
    lines{i} = sprintf('  %s  (box %d, %s%s)', added(i).Name, added(i).BoxID, pn, pe);
end
txt = sprintf('Added:\n%s', strjoin(lines, newline));
end

% -----------------------------------------------------------------------
function txt = localSkipList(skipped)
% One line per subject that was not added, and why.
lines = cell(1, numel(skipped));
for i = 1:numel(skipped)
    lines{i} = sprintf('  %s - %s', skipped(i).Name, skipped(i).reason);
end
txt = sprintf('Not added:\n%s', strjoin(lines, newline));
end
