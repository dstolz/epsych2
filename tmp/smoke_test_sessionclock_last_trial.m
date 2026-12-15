% smoke_test_sessionclock_last_trial.m
% gui.components.SessionClock's "time since last trial":
%   1. seeds from the runtime, since trial 1's NewTrial is broadcast by
%      set.TRIALS before a behavior GUI (and its clock) exists;
%   2. ignores a redispatch of the same trial (Regenerate, phase load),
%      which broadcasts NewTrial with an unchanged TrialIndex;
%   3. restarts on a real new trial.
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
start0 = datetime('now') - seconds(30);
R.StartTime = start0;

fig = uifigure('Visible','off');
cleanup = onCleanup(@() delete(fig));
c = gui.components.SessionClock(fig, PreferenceTag='smokeSessionClockLastTrial');

c.attachRuntime(R);
lastT  = c.LabelH.LastTrial.Text;
firstT = c.LabelH.FirstTrial.Text;
assert(~strcmp(lastT, '--'), 'trial 1 should be seeded, got "--"');
assert(strcmp(lastT, '00:00:30') || strcmp(lastT, '00:00:31'), 'last trial seeded from StartTime, got %s', lastT);
assert(strcmp(firstT, lastT), 'first trial seeded from StartTime, got %s', firstT);
fprintf('PASS: seeded from Runtime.StartTime (%s)\n', lastT);

% Redispatch of trial 1: must NOT reset.
R.EVENTS.notify('NewTrial', epsych.TrialsData(R.TRIALS(1)));
c.refresh();
assert(~strcmp(c.LabelH.LastTrial.Text, '00:00:00'), 'redispatch reset the clock');
fprintf('PASS: redispatch of the same TrialIndex ignored (%s)\n', c.LabelH.LastTrial.Text);

% Real next trial: must reset.
T2 = R.TRIALS(1); T2.TrialIndex = 2;
R.EVENTS.notify('NewTrial', epsych.TrialsData(T2));
c.refresh();
assert(strcmp(c.LabelH.LastTrial.Text, '00:00:00'), 'new trial did not reset, got %s', c.LabelH.LastTrial.Text);
assert(~strcmp(c.LabelH.FirstTrial.Text, '00:00:00'), 'first-trial clock moved on trial 2');
fprintf('PASS: new TrialIndex restarts the clock; first-trial clock unchanged\n');

% Event with no trial data still counts (legacy broadcasters).
c2 = gui.components.SessionClock(fig, PreferenceTag='smokeSessionClockLastTrial');
c2.attachRuntime(R);
R.EVENTS.notify('NewTrial');
c2.refresh();
assert(strcmp(c2.LabelH.LastTrial.Text, '00:00:00'), 'data-less NewTrial ignored');
fprintf('PASS: NewTrial without trial data still stamps\n');

delete(c); delete(c2);
if ispref('smokeSessionClockLastTrial'), rmpref('smokeSessionClockLastTrial'); end
fprintf('ALL PASS\n');
