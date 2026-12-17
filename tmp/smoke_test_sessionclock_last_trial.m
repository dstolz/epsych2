% smoke_test_sessionclock_last_trial.m
% gui.components.SessionClock's trial lines count from trial COMPLETION
% (NewData), never from a dispatch (NewTrial):
%   1. before any trial completes both lines read "--", although trial 1
%      was dispatched at session start;
%   2. a NewTrial -- trial 1's dispatch, a Regenerate, a phase load --
%      stamps nothing;
%   3. the first completion starts both lines from its computerTimestamp;
%   4. a later completion restarts "last trial" only;
%   5. a clock attached mid-session seeds from the completed records;
%   6. a NewData with no records still counts, stamped now.
% Opens a hidden uifigure; no hardware.

here = fileparts(mfilename('fullpath'));
addpath(fileparts(here));
if isempty(which('vprintf')), epsych_startup; end

R = epsych.Runtime;
R.EVENTS = epsych.EventHub;
T = struct('Subject', struct('Name','M1'), 'BoxID', 1, 'TrialIndex', 1);
R.ReviewMode = true;         % keep set.TRIALS from dispatching (no hardware)
R.TRIALS = T;
R.ReviewMode = false;
R.StartTime = datetime('now') - seconds(30);

fig = uifigure('Visible','off');
cleanup = onCleanup(@() delete(fig));
c = gui.components.SessionClock(fig, PreferenceTag='smokeSessionClockLastTrial');

% 1. Dispatched but not completed: nothing to time yet.
c.attachRuntime(R);
assert(strcmp(c.LabelH.LastTrial.Text, '--'), 'last trial should read "--" before a completion, got %s', c.LabelH.LastTrial.Text);
assert(strcmp(c.LabelH.FirstTrial.Text, '--'), 'first trial should read "--" before a completion, got %s', c.LabelH.FirstTrial.Text);
assert(~strcmp(c.LabelH.SessionDuration.Text, '--'), 'session duration should count from StartTime');
fprintf('PASS: no completed trial -> both trial lines read "--"\n');

% 2. Dispatches (trial 1, a redispatch) stamp nothing.
R.EVENTS.notify('NewTrial', epsych.TrialsData(R.TRIALS(1)));
R.EVENTS.notify('NewTrial');
c.refresh();
assert(strcmp(c.LabelH.LastTrial.Text, '--') && strcmp(c.LabelH.FirstTrial.Text, '--'), ...
    'a NewTrial must not stamp the trial lines');
fprintf('PASS: NewTrial (dispatch / redispatch) is ignored\n');

% 3. First completion, 20 s ago by its record.
t1 = datetime('now') - seconds(20);
T1 = R.TRIALS(1);
T1.DATA = struct('RespCode', 1, 'computerTimestamp', t1);
R.EVENTS.notify('NewData', epsych.TrialsData(T1));
c.refresh();
assert(any(strcmp(c.LabelH.LastTrial.Text, {'00:00:20','00:00:21'})), 'last trial should be timed from the record, got %s', c.LabelH.LastTrial.Text);
assert(strcmp(c.LabelH.FirstTrial.Text, c.LabelH.LastTrial.Text), 'first == last after one trial, got %s', c.LabelH.FirstTrial.Text);
fprintf('PASS: first completion starts both lines from its timestamp (%s)\n', c.LabelH.FirstTrial.Text);

% 4. Second completion, now.
T1.DATA(2) = struct('RespCode', 2, 'computerTimestamp', datetime('now'));
R.EVENTS.notify('NewData', epsych.TrialsData(T1));
c.refresh();
assert(strcmp(c.LabelH.LastTrial.Text, '00:00:00'), 'last trial should restart, got %s', c.LabelH.LastTrial.Text);
assert(any(strcmp(c.LabelH.FirstTrial.Text, {'00:00:20','00:00:21'})), 'first trial must keep its origin, got %s', c.LabelH.FirstTrial.Text);
fprintf('PASS: a later completion restarts "last trial" only\n');

% 5. A clock attached mid-session seeds from the completed records.
R.ReviewMode = true;
R.TRIALS = T1;
R.ReviewMode = false;
c2 = gui.components.SessionClock(fig, PreferenceTag='smokeSessionClockLastTrial');
c2.attachRuntime(R);
assert(strcmp(c2.LabelH.LastTrial.Text, '00:00:00'), 'seeded last trial wrong, got %s', c2.LabelH.LastTrial.Text);
assert(any(strcmp(c2.LabelH.FirstTrial.Text, {'00:00:20','00:00:21'})), 'seeded first trial wrong, got %s', c2.LabelH.FirstTrial.Text);
fprintf('PASS: seeded from completed records\n');

% 6. A NewData without records still counts.
c3 = gui.components.SessionClock(fig, PreferenceTag='smokeSessionClockLastTrial');
R2 = epsych.Runtime; R2.EVENTS = epsych.EventHub; R2.StartTime = datetime('now');
c3.attachRuntime(R2);
R2.EVENTS.notify('NewData');
c3.refresh();
assert(strcmp(c3.LabelH.LastTrial.Text, '00:00:00'), 'record-less NewData ignored, got %s', c3.LabelH.LastTrial.Text);
fprintf('PASS: NewData without records stamps now\n');

delete(c); delete(c2); delete(c3);
if ispref('smokeSessionClockLastTrial'), rmpref('smokeSessionClockLastTrial'); end
fprintf('ALL PASS\n');
