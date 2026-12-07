# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

**EPsych v2** is a MATLAB toolbox for designing and running behavioral experiments, with support for Tucker-Davis Technologies (TDT) hardware, electrophysiology recording, stimulus generation, and real-time analysis. The project combines legacy procedural code, GUIDE-era GUIs, and newer object-oriented runtime components—it is not a greenfield framework but an evolved, actively-used laboratory tool.

### Key Facts

- **Language**: MATLAB R2024b (supports R2014b+)
- **Available Toolboxes**: Audio, Curve Fitting, DSP System, Global Optimization, Image Acquisition, Image Processing, Optimization, Parallel Computing, Signal Processing, Statistics and Machine Learning
- **Architecture**: Mixed procedural/OOP with newer APIs in obj/+epsych/, obj/+hw/, obj/+gui/, obj/+psychophysics/, and the obj/stimgen/ submodule
- **License**: GNU GPL v3.0
- **Author**: Daniel Stolzberg, PhD

## Quick Start Commands

### Setup

```bash
# Clone with submodules (stimgen and granary each live in a separate repo)
git clone --recurse-submodules https://github.com/dstolz/epsych2.git
# For an existing clone:
git submodule update --init --recursive

# granary (the logging package, obj/granary) is a HARD dependency -- nothing in
# the toolbox can log without it, so a clone that skipped the submodules will
# not start. Keeping it somewhere else? Point at that copy once instead:
#   setpref('EPsych','GranaryPath','<folder holding +granary>')
```

```matlab
% Add repository to MATLAB path (run once after opening MATLAB)
addpath('C:\path\to\epsych2')
epsych_startup
```

### Main Entry Points

```matlab
% Main session GUI
epsych.RunExpt

% Protocol design GUI
epsych.ProtocolDesigner

% Stimulus player
stimgen.StimPlayer

% Speaker calibration GUI, wired to EPsych hardware via stimbridge
epsych.calibrate

% Offline behavioral analysis is an add-on in its own repository,
% https://github.com/dstolz/behavior_analysis -- behavior.App("D:\Data\Lab")

% View repository information
E = EPsychInfo;
disp(E.meta)
```

### Testing & Validation
EPsych does not have a formal automated test suite. Manual validation is performed via:
- **Smoke tests** in 	mp/ directory (e.g., smoke_test_stimplayer_standalone.m)
- Protocol validation through epsych.Protocol.validate() method
- Trial preview via RunExpt GUI's "View Trials" button before running experiments

#### Running MATLAB through the MCP server

The MathWorks `matlab-mcp-server` is registered for this project and is the preferred way to
lint and run code: it holds **one persistent MATLAB session**, so the engine starts once
(~7.5 s) instead of paying `matlab -batch`'s 20-60 s startup on every invocation. Tools:
`check_matlab_code` (Code Analyzer, read-only), `run_matlab_file`, `evaluate_matlab_code`,
`detect_matlab_toolboxes`, `run_matlab_test_file` (unused - there is no `matlab.unittest`
suite here). All tool arguments must be **absolute paths**.

`--initial-working-folder` is configured to the repo root but does **not** take effect - MATLAB
starts in whatever `userpath` is set to for the logged-in user (verified: `C:\Users\dstolz\My
Drive\temp_analysis` on this workstation, `C:\Users\caraslab\Documents\MATLAB` on the rig), the
same quirk that makes `-batch` ignore `-sd`. Never assume a relative path resolves or that the
fallback folder is the same on two machines: pass absolute `script_path`
values, and pass `project_path` to `evaluate_matlab_code` when the code needs the repo as cwd.
Repo scripts that bootstrap themselves off `mfilename` (as `tmp/smoke_test_*.m` do) are
unaffected.

Rules that matter:

- **One session is shared by every call, and concurrent calls interleave in it.** Two
  `run_matlab_file` calls issued together execute against the same base workspace. Run
  dependent checks one at a time.
- **Never `clear`, `close all`, or `delete(timerfindall)`** when the server is attached to a
  live session (`--matlab-session-mode=existing`) - it destroys running experiment state.
- **Restart the MATLAB session after any COM/ActiveX work.** MATLAB caches one COM wrapper
  class per CLSID per session, so an `actxcontrol` call poisons every later `actxserver` use
  of the same class. Each `-batch` exit used to reset that; a persistent session does not.
  This is the one hazard the persistent model adds.
- `actxcontrol` still hard-crashes MATLAB when there is no display, and the server runs
  `--matlab-display-mode=nodesktop`.
- `matlab -batch` remains the fallback when the server is unavailable, and is still required
  for `exportapp` GUI screenshot capture.

## Architecture & Key Components

### High-Level Flow: From Protocol to Runtime

1. **Protocol Design**: User creates experiment via epsych.ProtocolDesigner GUI, defines hardware interfaces, parameters, and trial options, saves as .eprot file
2. **Session assembly**: epsych.RunExpt commits subjects from the roster; each membership carries its protocol, box memory, and session settings
3. **Runtime Setup**: epsych.Runtime creates hardware connections, compiles trials, initializes event system
4. **Execution**: MATLAB timer fires callbacks: ep_TimerFcn_Start -> ep_TimerFcn_RunTime (repeated) -> ep_TimerFcn_Stop
5. **Data Saving**: Configurable save function persists session data

### Core Classes & Their Roles

#### obj/+epsych/ – Experiment Framework
- **epsych.RunExpt** (440 lines): Main session GUI; manages CONFIG (subject/protocol), RUNTIME state, and program transitions.
  Closing the window mid-run stops the session through `ExptDispatch("Stop")`,
  the Stop control's own path, before anything is torn down; `delete(rx)` runs
  the same close sequence without the question (`onCloseRequest(false)`), so a
  script or a test that deletes the object gets the window closed and the
  hardware released. Two traps behind that, fixed 2026-11-22: `isvalid(self)`
  is already FALSE inside a handle's `delete`, so a destructor guarded by it
  does nothing; and `isfield` on an object is always false, which is how the
  close sequence never reached its own timer stop
- **epsych.Runtime** (120+ lines): Central state container; holds HW interfaces, TRIALS, EVENTS (event broadcaster), and TIMER.
  `TIMER` is `timer.empty` until a run creates one (test `isempty` before
  `isvalid`): a `(1,1) timer` property makes MATLAB construct a timer when the
  class loads, shared by every instance and deleted by nothing
- **epsych.Protocol** (212 lines): Data model for experiment; owns hw.Interface objects, parameters, compiled trials
- **epsych.ProtocolDesigner** (326 lines): GUI for building protocols (~57 UI callbacks)
- **epsych.EventHub**: Lightweight event broadcaster (NewData, NewTrial, ModeChange)
- **epsych.TrialSelector** (abstract): Pluggable trial selection
- **epsych.BlockSequence**: block-randomized value sequence a trial selector indexes by
  trial number — an ITI, a hold duration, a level — where `hw.Parameter.isRandom` would
  redraw `randi([Min Max])` per dispatch, unbalanced and unrecoverable. A block is a
  shuffled permutation of `Values` with optional integer `Repeats`; `MaxConsecutive`,
  `NoRepeatAcrossBlocks`, and `Jitter` are all off by default because each distorts the
  sampling distribution and must be asked for. The **caller owns the index**, so the class
  holds no cursor and a rewind is exact: extension only ever appends, and jitter is baked
  at generation rather than drawn at read. Two things a reader would otherwise re-derive:
  a mid-session edit to `Values` **freezes what was already delivered** and regenerates
  only from the next whole block (a partial block is abandoned rather than spliced, since
  half-old/half-new would break balance silently), and a parameter driven from a
  BlockSequence **must have `isRandom = false`** or `set.Value` overwrites the drawn value
  on dispatch. `Seed` resolves eagerly and never touches the global stream, so it can be
  recorded and replayed. Its first consumer is `cl_AppetitiveStimDetect`'s
  stimulus delay, which is also where the practical traps are written down:
  the list ends live on `StimDelayList.Min/.Max` but the STEP needs its own
  parameter (`hw.Parameter` clamps `Value` into `[Min Max]` and
  `gui.components.Parameter_Control` limits the edit field to the same range, so a 250 ms
  step in a 1000-4000 ms list silently becomes 1000); a repeat-on-abort is a
  held index rather than a stashed value; and anything ELSE that drives the
  same parameter — `gui.AdaptiveTraining` in training mode — has to make the
  sequence stand down, since suspending `isRandom` does not stop a selector
  (see documentation/epsych/epsych_BlockSequence.md,
  documentation/paradigms/cl_AppetitiveStimDetect.md)
- **Offline behavioral analysis is not in this repository.** Since 2026-10-08
  it is [behavior_analysis](https://github.com/dstolz/behavior_analysis)
  (`behavior.App` over the `behavior.*` package; here it was
  `epsych.BehaviorAnalysis`, `obj/+behavior/` and `obj/+gui/+behavior/`), an
  add-on cloned beside this checkout. The dependency points ONE way: it calls
  about 35 EPsych APIs (`psychophysics.Staircase`, `epsych.SessionFiles`,
  `epsych.SubjectRoster`, `gui.toolbarIcon`, `gui.PopOut`, ...), and **nothing
  here may reference it**, so EPsych never needs a commit for an analysis
  change. Three things here exist for it and would look unused without it:
  `epsych.SessionFiles.summarize`'s `Extra=` callback,
  `psychophysics.Staircase.psychometricCounts` (which `fitPsychometric` also
  calls), and `gui.toolbarIcon`'s offline-analysis glyphs. Changing an API it
  calls means a follow-up commit there; its `behavior_analysis_startup`
  refuses an EPsych older than the APIs it uses
- **epsych.SelfTest**: Headless pre-flight diagnostics for a RunExpt session (9 check groups; Environment's A7 is the optional subject registry); GUI in obj/+gui/@SelfTest/
- **epsych.BitMask**: uint32 enumeration for trial outcomes
- **epsych.SubjectRoster**: shared, file-backed roster of subjects organized by
  project (many-to-many, with a per-project active/retired flag and per-membership
  protocol memory). Three flat arrays plus a join table in a `-mat` `.esub` file —
  MAT not JSON because `jsonencode(NaN)` would destroy the "not measured" `Weight`.
  **There is no default file location and no fallback.** `configuredFile`
  returns `''` until an operator names one, and a roster with no path is
  *unbound*: empty, `IsBound` false, `IsWritable` false, and `mutate_` throws
  `epsych:SubjectRoster:NoFile` — it throws rather than returning false because
  the CRUD methods mint an ID and report success without consulting that return.
  Until 2026-08-14 it fell back to `<prefdir>/epsych/subjects.esub`, which put a
  lab's only copy somewhere release-specific (silently empty after a MATLAB
  upgrade) that nobody chose. `setConfiguredFile` validates at the
  moment of choosing (absolute-izes, refuses a folder, appends `.esub`, makes
  the parent) rather than at the first save.
  The **MEMBERSHIP carries the session settings a paradigm decides**
  (`SESSION_FIELDS`: `DefaultDataPath`, `SavingFcn`, `BehaviorGUI`,
  `TimerPeriod`, the four `Timer*Fcn` PsychTimer callbacks, the recording
  roots, and the two yes/no trial-record settings `RecordBuffers` and
  `RecordStimulusSettings` — see The Trial Boundary & Runtime Performance):
  selecting a subject selects all config required to run it. The
  project's Session Defaults are a **template**, stamped verbatim at `assign`
  (and in `copyProject`'s member copies — from the NEW project's template,
  never the source memberships); later template edits reach existing members
  only through `reapplyTemplate`, and one subject diverges with
  `updateMembership`. `assignToSession` resolves the planned subjects'
  memberships before any side effect and **refuses the batch when they
  disagree** on a session-level field (`report.aborted` + machine-readable
  `report.mismatch`; the manager's Settings column shows `template`/`edited`
  so the refusal is predictable). The agreed membership lands on the session:
  `BehaviorGUI` → `FUNCS.BehaviorGUI`, `SavingFcn` → `FUNCS.SavingFcn`,
  `Timer*Fcn` → `FUNCS.TIMERfcn.*`, `TimerPeriod` → `FUNCS.TimerPeriod`,
  `DefaultDataPath` → `RunExpt.DefaultDataPath`, and the recording roots →
  `RunExpt.PATHS` (a session-level struct seeded from the `ep_RunExpt_Video`/
  `ep_RunExpt_Intan` prefs, which exists so a study can override a recording
  root for ONE session — the readers used to `getpref` at the point of use).
  Two rules: **empty means inherit the BUILT-IN default** (`NaN` for
  `TimerPeriod`; there is no rig-pref floor under the callbacks anymore —
  `GetDefaultFuncs` returns literals, and only `AddSubjectFcn` keeps a pref),
  which is the only reading an older roster can have, and **nothing is written
  back to the preferences** — closing the session persists nothing.
  `BehaviorGUI` has a third state: `BEHAVIORGUI_NONE` runs no GUI. These fields were
  RunExpt's Customize dialog until they moved here; what stayed there describes
  the machine (log path/viewer, roster file, add-subject
  function, the rig's default data path). The dialogs (shared grid:
  `gui.SubjectManager.sessionDefaultsGrid_`, `ProjectDlg_*` vs `MembershipDlg_*`
  tags) fill every session default in before the operator sees it — from a
  per-field MRU under `ep_RunExpt_Subjects/Recent<Field>`, else the built-in —
  and refuse a blank one, so "empty" in practice means an old roster or a
  scripted project. When two memberships must converge, the fixes are the
  Subject menu's Session Settings... and the Project menu's Re-apply Project
  Template to Checked.
  A project also carries its own bookkeeping: `Investigator` and `IACUCProtocol`
  (recorded, never enforced), an `Archived` flag that hides the project from the
  manager's list without touching its subjects or their protocol memory, and
  `Links` — a `Label`/`URL` array for the study's notebook, sheet, or NAS folder.
  Link addresses go through `isSafeUrl`, which allows only `http`/`https`/
  `mailto`/`file` (plus local and UNC paths, normalized to `file:///`) and
  refuses everything else: a roster is a **shared** file, so `matlab:` in one
  would make an `.esub` executable on every rig that clicks it. Validation is on
  the way in only — `reload` deliberately does not validate, or one typo would
  make the roster unreadable for the lab — with `openLink` re-checking at the
  click. Adding a project field means `blankProject_` + `addProject` +
  `updateProject`'s field list (which coerces with `char(string(...))`, so a
  non-char field needs its own branch) + `copyProject`'s carry list;
  `normalize_` handles old files, so
  **every default must mean what a file written before the field meant**.
  `copyProject` clones a project's whole configuration for the study that
  follows it, delegating every validation to `addProject` rather than
  re-implementing it. Its override options carry **no `arguments` defaults**,
  so "not stated" (follow the source) stays distinguishable from "stated as
  empty" — that is what lets the GUI show the copy in the edit dialog first.
  Three deliberate exclusions: `Archived` (a copy is made to start work),
  subjects unless `IncludeSubjects` (a new cohort and a second phase want
  opposite things), and `ProtocolHistory` even when `CopyProtocolMemory` is on
  (a membership created a moment ago has no way it was). Retired members stay
  behind unless `IncludeRetired`. The project is written first and the
  memberships second, so an interrupted copy leaves an empty project — the
  recoverable half, since "Add to Project" can finish it.
  Roster records carry **no BoxID**: a box belongs to a session, so `toSubject`
  materializes an `epsych.Subject` at assignment time, which is why `epsych.Subject`
  needs no subclassing. Every mutation goes through `mutate_` (reload-if-stale →
  apply → atomic temp+`movefile` write), which is what lets two rigs share one file
  on a network drive. `assignToSession` is the batch commit into `RunExpt.CONFIG`,
  all-or-nothing on a bad protocol or box exhaustion. `ReplaceExisting` (which the
  manager's button passes, and a script does not) makes the batch the session's
  WHOLE subject list: the clear happens after every refusal check and after every
  protocol has loaded, so an aborted batch leaves the session intact, and the
  outgoing subjects' boxes and names are not "taken" — otherwise re-ticking an
  animal already in the session would skip as a duplicate and commit nothing.
  `epsych.RunExpt.ClearConfig` moved out of the private block into the
  `?epsych.SubjectRoster` one for it. Renaming a subject is refused
  once `<DataPath>/<Name>/` exists, because nothing downstream knows about
  `NameHistory`.
  **Protocol versions**: a membership records `LastProtocolVersion` alongside the
  path, because a subject carries no version of its own — the roster is the only
  thing that can notice a protocol edited between sessions. `protocolStatus`
  reports `current|outdated|pinned|differs|unknown|missing|none` (`outdated` =
  the file moved on; `differs` = not the project default), `updateProtocol`
  records the version now in the file, and `revertProtocol` restores an entry from
  `ProtocolHistory`. Every `Protocol.save` archives the version it replaces
  INSIDE the `.eprot` (four MAT variables: `protocol` unchanged, `history`,
  `historyIndex`, `historyFormat`; `epsych.Protocol.writeProtocolFile` is the
  one writer, atomic, shared with phase saves so they cannot drop the archive;
  `listVersions`/`hasVersion`/`loadVersion`/`restoreVersion` read it), so revert
  reports `Source = disk|archive|none`: `disk` re-points exactly, `archive`
  restores bytes too when asked (`RestoreContent=true`, exact mode, default OFF
  because the file is shared — `OthersOnFile` says who else it changes), `none`
  = a file last saved pre-archiving, pointer-and-version only.
  An `archive` revert that does NOT rewrite the file **pins** the membership
  (`ProtocolPinned`), and `assignToSession` then loads that version out of the
  archive (`loadVersion`) instead of the file's content — so the subject runs
  what was restored while the shared file keeps serving everyone else. That is
  what makes such a revert mean anything: before it, the session loaded the file
  and `rememberProtocol` wrote the file's version straight back over the revert,
  so ADDING THE SUBJECT TO A SESSION SILENTLY UNDID IT. Three rules keep it
  coherent — a pin is set only where the file disagrees and the content is still
  reachable; `rememberProtocol` clears it whenever the file or version it records
  differs from what is on record (honouring a hold hands back the pinned version,
  so only a move forward ends it); and a hold whose version has left the archive
  ABORTS the batch rather than quietly running the file. `pinned` is kept out of
  `IsOutdated`, the manager's banner, and Update All — it is deliberate, not a
  problem — and `RunExpt.UpdateSubjectList` infers it with no new CONFIG field
  (`Protocol.load` always yields current content, so loaded ≠ disk but present in
  the archive can only be a honoured hold), showing `vN (held)` unflagged. Version reads go
  through `epsych.Protocol.versionOnDisk`/`versionNumber`, shared with
  `RunExpt.UpdateSubjectList` — both selectively load the one MAT variable, as
  does the phase fast parse, so the archive costs readers nothing; minting
  reconciles with the disk (`max(memory, disk) + 1`) so two stale objects
  cannot coin one version for different content. **What changed** between two
  versions is `epsych.Protocol.compareVersions`/`diffStructs`, reading the stored
  `toStruct` payloads and never rebuilding the object graph — cheap enough for a
  dialog's selection change, and able to compare a version naming a backend class
  this installation cannot construct. It takes a file AND a version PER SIDE, so
  a subject's history compares across the two FILES a protocol revised under a
  new name leaves behind. `lastModified` is excluded (every save rewrites it, so
  it would appear in every comparison saying nothing) and `protocolVersion`
  always is (it is the identity of the sides, not a difference between them);
  matching is by name, so a rename reads as one add and one remove, because
  nothing in the file records otherwise. It never throws — every caller is a
  dialog that has to say why instead. `gui.compareProtocolVersions` is the one
  window over it, modal because both callers (the designer's Version History,
  the Subjects window's Revert Protocol) open it from a modal dialog of their
  own, where an ordinary window would be stranded behind its parent.
  Roster fields stay additive,
  so `FORMAT_VERSION` stays 1; standing proof
  `tmp/smoke_test_protocol_versioning.m`
  (see documentation/epsych/epsych_SubjectRoster.md,
  documentation/epsych/epsych_Protocol.md)
  A subject and a project may be **linked to the lab's subject registry**
  (`RegistryID`, `''` = not linked, which is what an older file means).
  The registry owns identity and the roster owns how an animal is run.
  One registry id links at most one subject (`DuplicateRegistryID`).
  `findSubject` deliberately does NOT resolve registry ids, or a new
  subject's name could collide with another's link; `findByRegistryID`
  does. `importSubjects(records, ProjectID=)` does everything in ONE
  write: it links by id, then by name to an unlinked subject, else adds;
  it updates Sex/Species only; it enrols without reviving a retired
  member. A finite weight given to `addSubject`, or a CHANGED one given to
  `updateSubject`, calls `epsych.SubjectRegistry.notifyWeight` (an
  unchanged one does not, since `EditSubjectDetails` mirrors every edit
  with the weight it already had)
- **epsych.SubjectRegistry**: the seam to a lab's subject registry (the
  Caras lab's CarasLabDB through `labdb.Registry`, below). **EPsych needs
  none**: the base class IS the "none" registry, and `current()` returns
  it until preference `EPsych/SubjectRegistry` names an adapter (RunExpt
  → Customize → Subject Registry). Nothing creates that preference, and
  every surface that shows registry state asks `isEnabled()` and stays
  hidden otherwise. Things a reader would otherwise re-derive:
  - Core calls only the never-throwing statics
    (`notifySessionRunning`/`notifySessionSaved`/`notifyWeight`):
    `PsychTimerStart` suspends (`true`), and `SaveDataCallback` records
    after a SUCCESSFUL save (never a Preview) and resumes (`false`)
    whether or not the save worked. The trial loop shares the MATLAB
    thread with anything an adapter sends.
  - An adapter must record locally and send later, never during a run.
    `subjectStatus` answers from a cache (with `AsOf`); `findSubjects`
    honours `CacheOnly`, which the manager sets during a run.
  - `sessionWarnings` (endpoint recorded, or weight under
    `LOW_WEIGHT_PERCENT` = 85 of baseline) is concrete in the base so
    every adapter warns alike. The manager's Add Checked to Session ASKS;
    `assignToSession` only reports (`report.registryWarnings`) and logs.
  - A method added to the base must be concrete with a safe default (the
    stimbridge rule). `KNOWN_ADAPTERS` lists what the Customize dialog
    offers.
  - `epsych.SessionRecord.fromRun(RUNTIME, CONFIG, i)` is the per-subject
    record, built in RunExpt rather than a saving function (which gets
    only RUNTIME, so knows neither the protocol file nor the roster link),
    reading the roster's links NOW.
  - **`SessionUID`**: minted per subject per Run in `ExptDispatch` beside
    the reserved filename (`epsych.newUUID`: `tempname`'s OS v4 UUID, no
    Java, never the global random stream), captured into `Info.SessionUID`
    and the recovery seed, reported by `epsych.SessionFiles`. It is useful
    without any registry.
  - Self-test check A7 passes with none.
  - Standing proofs `tmp/smoke_test_subject_registry.m` and
    `tmp/smoke_test_subject_registry_gui.m` (opens windows) over
    `tmp/FakeSubjectRegistry.m`
  (documentation/epsych/epsych_SubjectRegistry.md)
- **epsych.TrialJournal**: append-only, crash-safe `.epj` journal that per-trial data
  is written to during a run (flat ~2 ms, versus a `save('-append')` that grew to
  40 ms by trial 600). `ep_TimerFcn_Stop` merges it back into the seed `.mat`, so the
  recovery artifact keeps its `info + data_NNNN` layout; `TrialJournal.recover`
  rebuilds it after a crash. Durability is guarded by a hard-kill harness, not a
  throughput benchmark — run `tmp/crash_test_trialjournal.m` after any change to it
  (see documentation/epsych/epsych_TrialJournal.md)
- **epsych.SessionNotes**: the operator's typed notes for one session, always
  present as `RUNTIME.NOTES` so no caller has to test for it. A note is one line
  stamped with the COMPLETED trial count (0 before the first trial, and the
  furthest-along subject for a session-wide note on a multi-box rig) — the trial
  index is the axis the data is already on, where a wall clock has to be
  reconciled with the session's start first. Notes are session-wide by default
  (one behavior GUI per session, not per subject) and written into every
  subject's file; `Subject=i` tags one animal and is then filtered into that
  file alone. Two things make them durable, and neither costs a saving function
  an edit: `epsych.SessionSnapshot.withNotes` — called by `forSubject`, NOT by
  `capture`, since notes are typed long after the start-of-session snapshot is
  frozen — folds `Notes`/`NotesText`/`NotesEdited` into the `Info` every saving
  function already writes; and every commit rewrites the WHOLE log into each
  subject's journal under one record name (`notes`), which the journal reader
  resolves last-wins, so a crash leaves the newest complete log rather than
  fragments. **Hand-edited text wins**: `setText` stores the operator's text
  verbatim and re-parses `Records` from it, a line whose stamp is gone parsing
  as `Trial = NaN` rather than being dropped, and `NotesEdited` is what tells a
  later reader which of the two is the operator's own. `fromSnapshot` rebuilds
  a store from a saved file for `epsych.ReviewSession`, deliberately unbound to
  a runtime — a review has no journal to write and no trial to stamp with.
  The log also carries **automatic session-record entries**: the stock commit
  paths (`gui.components.Parameter_Update`, autoCommit `gui.components.Parameter_Control` edits,
  `gui.components.PhaseSelector` load/save) record what the operator changed through the
  never-throwing static `epsych.SessionNotes.log(RUNTIME, fmt, ...)`, so those
  actions are in every data file whether or not the GUI shows a notes
  component — standard for every `gui.BehaviorGUI` subclass. **No call site
  adds a device read to build its note**: `hw.Parameter.get.Value` is a round
  trip that rethrows what the backend throws, so a read the commit was not
  already making would let the record of a successful write fail the write
  that had already landed. Every entry is built from values the caller
  already holds (`gui.components.Parameter_Update`'s immediate path was reading
  `P.ValueStr` either side of the write before it recorded anything, and its
  note reuses those reads), so a note names the value REQUESTED — which
  is also why a deferred commit reads `Staged X = v for the next trial`
  rather than a before/after it has not earned. A staged note is written only
  for a parameter with a trials-table column (anything else never reaches a
  trial, and is told to the operator instead), and only AFTER the trial
  table's write-back lands, so a commit that throws part way leaves no note
  asserting a staging that was lost; the autoCommit note gate is `isequal`,
  matching `ValueUpdated`'s own, so a committed NaN is recorded. Per-trial
  automatic writes (a staircase stepping a parameter) and `addButton` toggles
  and triggers deliberately record nothing, and `log` no-ops in `ReviewMode`
  (see documentation/gui/gui_Notes.md)
- **epsych.ReviewSession** + **epsych.SessionSnapshot** + **hw.Replay**: offline
  session review — reopen a finished session in the paradigm's own
  `gui.BehaviorGUI`, every display showing what it showed when the session ended,
  with a `gui.ReviewTransport` scrubber. **No display component was modified**,
  because three things already held: `epsych.EventHub` declares its events
  `NotifyAccess = 'public'`; every consumer takes the WHOLE `DATA` array out of the
  payload and recomputes (`Psych.update_data` assigns `obj.DATA = event.Data.DATA`),
  so one notify carrying `Data(1:k)` is worth k notifies and seeking BACKWARD costs
  what seeking forward costs; and `gui.components.Parameter_Control` already greys out on an
  interface `mode` of `Idle`. The runtime is therefore a REAL `epsych.Runtime` with a
  real `EventHub`, not a fake — required rather than tidy, since a paradigm's
  `createPsych` builds its analysis over the runtime it is handed and so listens to
  `RUNTIME.EVENTS` (an online analysis also seeds from `RUNTIME.TRIALS`).
  Things a reader would otherwise re-derive: `hw.Replay` reports
  `IsConnected = true` **on purpose**, because `get.Value` short-circuits to the
  cached DESIGN-TIME value for an `hw.Software` parent or a disconnected one, and
  reporting connected is what routes the read into `get_parameter`; it never assigns
  `Value` (that would run `randomize_value`/`Expression`/`clamp_value_` over the very
  numbers being reviewed, and throw on a read-only parameter), so its design-time
  fallback is read from the struct — asking the parameter would recurse; the
  interfaces go `Standby → Idle` only AFTER `build` returns, since `mode` is
  `AbortSet` and a control built at `Idle` would never see the transition; and
  `Runtime.ReviewMode` suppresses the one-shot dispatch in `set.TRIALS`, which would
  otherwise write every parameter and fire the hardware triggers. The constructor
  runs `seek(NumTrials, Notify=false)` **before** launching the GUI, because two
  components read state at construction rather than waiting for an event:
  `gui.components.Parameter_Control` seats once and then waits for a `PostSet` a review never
  fires (so it must seat from the trial the session ENDED on, not the design-time
  value), and `gui.components.NextTrial.seedFromRuntime_` indexes the trial table with
  `NextTrialID` — empty there yields zero elements and throws. Monitors and the
  debugger poll, so those DO follow the scrubber; the controls deliberately do not. Every window a
  review opens **anchors it** in appdata (`epsych_ReviewSession`) — load-bearing,
  not tidiness: the no-output call ends in `clear obj`, and an unanchored handle
  object is deleted the moment the constructor returns, closing the windows it
  just opened (it survived by accident only while a transport was open). The snapshot is
  captured by `ep_TimerFcn_Start` (so the crash-recovery file is reviewable too) onto
  `TRIALS(i).SessionInfo`, and **any** saving function writes it with one line —
  `Info = epsych.SessionSnapshot.forSubject(RUNTIME,i)`. It **blanks buffer
  CONTENTS** (`Buffer`/`Coefficient Buffer`), keeping the metadata: `toStruct`
  serializes `Values` AND `Value`, and one 131072-sample calibration buffer measured
  245x the whole rest of the protocol — 16 MB into every session `.mat` and every
  `.epj` info record. Nothing is lost that a review can show, which is why
  `gui.ParameterDebugger` already refuses to read those two types. A file with no snapshot still
  opens: `addControl` already skips parameters it cannot resolve, so the data
  displays work and the controls are absent (`IsDegraded` says so). A GUI that DRIVES
  the rig must stand down on `gui.BehaviorGUI.ReviewMode` — the base class cannot
  tell display from contingency (see documentation/epsych/epsych_ReviewSession.md)
- **epsych.SessionFiles**: static-only, headless — finds a subject's session
  files and describes each in one row (start, duration, trials, box, paradigm,
  video, notes, whether a review will be Full or data-only), for
  `gui.SessionBrowser` and for scripts. `locations` gathers every root the data
  can be under, since nothing records which one a session used: the
  `RunExpt/DataPath` pref, the session window's path, and every project's AND
  membership's `DefaultDataPath`, under the current name and every
  `NameHistory` name. It reads prefs behind `ispref` because
  `getpref(group,pref,default)` CREATES a missing pref — an empty `DataPath`
  planted that way would replace RunExpt's fallback to `cd`. What a reader
  would otherwise re-derive: a session is decided from `whos` alone (struct
  `Data`, or scalar struct `info` for a recovery seed), so an analysis `.mat`
  is never loaded; a recovery seed loads `info` plus only its first and last
  `data_NNNN`; an all-empty `Data` record is ZERO trials (old saving functions'
  placeholder), not one; three name generations are parsed
  (`_yyMMddTHHmmss`, the recovery stamp — read to the MINUTE, because seeds
  written before 2026-09-25 carry hundredths in its last two digits, an `SS`
  in `ep_TimerFcn_Start`'s format since fixed to `ss` — and `_dd-MMM-yyyy`);
  a seed whose journal was never merged is replaced by its `.epj`, which is
  also what a review must open; recovery names match the WHOLE name
  (`M1` never finds `M10`); summaries are cached on size + mtime; and
  `SessionSnapshot.fromInfo` gained `Quiet=true` for it, or every legacy file
  would log a debug line. Standing proof `tmp/smoke_test_session_browser.m`
  (documentation/epsych/epsych_SessionFiles.md)
- **epsych.ParameterDefaults**: per-subject parameter values — a start depth,
  a reward volume, a delay range — stored on the MEMBERSHIP
  (`SubjectRoster.setParameterDefaults`/`parameterDefaults`, field
  `ParameterDefaults`: records of `Interface`/`Module`/`Name` plus `Value`
  ([] = keep) and `Min`/`Max` (NaN = keep)) and applied to the subject's
  protocol **every time Run or Preview is pressed**, by
  `RunExpt.applyParameterDefaults_` at the top of `ExptDispatch`, before
  validate and compile. Static only; `gui.ParameterDefaultsEditor` is the
  window. Things a reader would otherwise re-derive: they are read from the
  roster AT RUN, not trusted from the commit — `assignToSession` puts a link
  on `CONFIG(i).ROSTER` (`rosterLink`: file, IDs, and a commit-time copy used
  only when the roster cannot be read then), so an edit after adding the
  subject counts; a default replaces the parameter's design `Values` (and
  seats `Value` for one level), since `compile` builds from `Values` and
  `resetSession` returns undispatched parameters to `Values{1}` —
  `needsCompile` cannot see an in-memory change, so `ExptDispatch`
  recompiles whatever changed; bounds go on BEFORE the value because
  `set.Value` clamps, and `check` refuses a value still out of range rather
  than letting the clamp change it; what a Run replaced is kept in
  `ROSTER.State` and RESTORED before the next Run applies anything, so a
  default removed between runs returns the protocol's value (the state is
  tied to the protocol handle, so a reloaded protocol starts clean); a record
  that no longer fits is SKIPPED and logged, noted and put on the status
  bar, never thrown — a protocol revision must not stop a subject running;
  only writable, non-trigger, non-transient, expression-free
  Float/Integer/Boolean/String/File parameters qualify, and a randomized one
  takes bounds only; a paired parameter must keep its level count; not part
  of the project template, never stamped, never a mismatch refusal;
  `copyProject` carries them (`CopyParameterDefaults`, default true). What
  was applied goes into the subject's `RUNTIME.NOTES`, and `ViewTrials`
  previews with them. Capture: `readSession` (the phase-save rule —
  committed trial-table value for dispatched parameters, live `Value`
  otherwise — except a staircase-managed column reads its live level),
  `latestDataFile` (via `epsych.SessionFiles`, saved non-Preview sessions)
  and `readDataFile` (last filled `Data` record, values only). Standing proof
  `tmp/smoke_test_parameter_defaults.m`
  (documentation/epsych/epsych_ParameterDefaults.md)
- **Phase loading**: `Runtime.phaseParameterData` is the single chokepoint for reading a
  phase (.eprot) file. It reads the saved `hw.Parameter.toStruct` entries straight out of
  the MAT file — the file already holds exactly what it returns — and falls back to the
  full `epsych.Protocol.load` reconstruction whenever the shape is not recognized in full.
  Results are memoized by `Runtime.phaseCache` on path+mtime+size. Both are transparent:
  `FastParse=false`, `UseCache=false`, and `phaseCache('clear'|'disable')` restore the
  original behavior, and `tmp/smoke_test_phase_fastparse.m` is the standing equivalence proof.
  **A load can leave parameters out**: `readParameters(file, Exclude=params)` skips them
  entirely (no metadata, `Values`, or `Value`) and returns them as `Excluded`. The trap is
  the recompile the load still schedules — it rebuilds EVERY column from design-time
  `Values`, which no runtime edit updates — so each excluded single-level parameter first
  gets `Values = {what it runs now}`, by the rule a phase save applies to its snapshot
  (`@Runtime/private/effectiveDesignValue.m` + `committedTrialValues.m`, shared with
  `writeParametersProtocol` so the two cannot drift). Without it, "leave it alone" would
  revert an operator's edit at the next boundary. Unlike a save this mutates the live
  protocol, because the recompile reads it; buffers are skipped (dispatch content, and a
  multi-megabyte read). **A load can also replace values**: `readParameters(file,
  Override=O)` writes each value into its OWN COPY of the parsed entry — `Value` and
  `Values = {v}`, since the recompile rebuilds from `Values` — before `fromStruct`, so
  neither the file nor `phaseCache` changes; `epsych.Runtime.phaseValueOverridable` is
  the one rule (no expression — including the live one kept when the file's is empty —
  randomization, roving, non-value type, read-only, or session control) shared by the
  chooser's editable cells and the loader's refusal. The operator's way in is
  `gui.components.PhaseSelector`: Load plus a **Parameters...** button whose answer
  (unchecks and edited values) is KEPT in `ParameterSelection` until Load, tied to the
  file path AND its mtime — a re-saved phase makes Load refuse rather than silently load
  what was unchecked — and consumed by any load; everything else (Save, Change
  Directory, Rescan, Always Choose Before Loading, ...) is one right-click menu shared by
  every part of the component. `SelectParametersOnLoad` opens the chooser from Load (the
  button then reads `Load...`; only the menu toggle is remembered, as a pref). **Only
  the button consults that property or the kept selection** — `loadPhaseParameters`'
  `SelectParameters` and `UseSelection` default false, so a scripted load never blocks
  on a modal dialog or inherits an operator's pending choice. Standing proof
  `tmp/smoke_test_phaseselector_select_parameters.m`, -batch only (it drives the dialog
  from a timer).
  **A phase can be brought up to a protocol version**: a phase is a whole
  protocol snapshot, so loading one saved under an older version reverts
  whatever the protocol changed since. `epsych.Protocol.updatePhase(phase,
  protocolFile, version)` rewrites it — the phase keeps
  `hw.Parameter.PHASE_OWNED_FIELDS` (Value/Values/Min/Max/isRandom), the
  protocol wins on every other field, interfaces and options; added/removed
  parameters follow the protocol; a parameter whose `PHASE_VALUE_DEFINING_FIELDS`
  (Type/Unit/isArray) changed takes the protocol's values, reported in
  `Dropped`. Struct-level, never throws, dry run by default; overwrites in place
  with the old content archived as `<ver>+pre-update.<stamp>` (a same-version
  stale phase must not put one version string in the file twice), so
  `restoreVersion` undoes it. The target is read from the FILE —
  `Runtime.updatePhase` uses `Runtime.ProtocolFile` (set by `ExptDispatch`
  beside `Runtime.Protocol`) at `Protocol.meta.protocolVersion` (archived for a
  held membership) — never from the live object, which carries session edits.
  `gui.components.PhaseSelector`'s right-click Update Selected / Update All
  items call it after a confirmation; a phase whose parameters mostly do not
  exist in the protocol (`LooksForeign`) or that is newer than the target is
  refused. Standing proof `tmp/smoke_test_phase_update.m`
- **epsych.VersionManager** + **gui.VersionSelector**: run a chosen EPsych
  version (release tag, branch, or commit) and go back, from RunExpt's
  **View > EPsych Version...** (also Version Info's Change Version...).
  Static/headless core plus the window; every call runs git on the MATLAB
  thread, so both refuse during a session. Things a reader would otherwise
  re-derive:
  - **Never checked out in place.** A version is a detached `git worktree` at
    `<checkout>-versions/<ref>_<commit12>` (pref `EPsych/VersionsFolder`,
    never inside the checkout). Its submodules are worktrees of the HOME
    checkout's submodule repos at the pinned commits (offline; fetched only
    if missing). A copy at the same commit is reused, after a check that it
    is whole: an emptied submodule folder is checked out again, a missing
    `epsych_startup.m` raises `epsych:VersionManager:IncompleteCopy`, and the
    copy's recorded `Ref` is relabelled to the name it was chosen under. A
    copy deleted by hand is `git worktree prune`d before the add, or git
    refuses the path.
  - **The choice is pref `EPsych/RunVersion`**, followed at every MATLAB
    start. **One choice per checkout**: the pref is shared by every checkout
    on the machine, so the newest choice is the top-level struct and the other
    checkouts' ride in its `Others` cell array; `selection(homeDir)`,
    `clearSelection(homeDir)` and `select` touch only their own checkout's
    record, and the hand-off follows the first record whose `Home` is its
    own, skipping any it cannot read (a pref holding only others' records
    hands nothing over and is not changed). `resolve` has a second output,
    the name the commit was found under: a local branch strictly BEHIND
    `origin/<ref>` gives way to it (labelled `origin/<ref>`), one ahead or
    diverged is kept. A BARE `epsych_startup` (startup.m, the prompt) calls the
    root-level `epsych_startVersion`, which takes home off the path, cds into
    the copy (the current folder outranks the path, and `run()` stands in
    home) and calls the COPY's `epsych_startup(folder, showsplash)`; it
    stays in the copy afterwards if MATLAB stood inside home, or home's
    root-level files would shadow the copy's — except under startup.m's
    `run()`, where it cds back so `run` returns MATLAB to the folder it was
    in before (else relative saves land in the copy, which then cannot be
    removed). It is a separate
    file because inside `epsych_startup.m` that name means the file itself.
    No hand-off for a named root, or when code INSIDE the checkout called it
    (`calledFromInside`: every `tmp/smoke_test_*` bootstraps with `run()`).
    A missing or failing copy falls back to home, loudly; a failing one is
    unloaded first, and a class that survives gets a restart-MATLAB message.
  - **Switch Now** (`epsych_switchVersion`, root-level) switches the RUNNING
    MATLAB too: from a one-shot timer (so no caller object is on the stack)
    it closes every figure through its own close request — any that stays
    open aborts the switch — deletes RunExpt (releasing hardware), runs
    `evalin('base','clear classes')`, and only then changes the path and runs
    the chosen tree's `epsych_startup(folder,false)` and `epsych.RunExpt`.
    The check that makes it safe: a class still in memory when the path
    changes keeps its OLD definition, so after the clear every class in
    `inmem` is attributed with `which` (while the old tree is still on the
    path; granary counts even when kept outside the tree) and ANY survivor
    from the running tree aborts before the path
    moves — the old tree restarts and the operator is asked to restart
    MATLAB. A plain function, not a method, because nothing in a package is
    callable between the clear and the next startup (vprintf included); a
    deleted handle in a local variable still counts as an instance, hence
    the small local helpers. A target that fails to start is unloaded the
    same way, the old tree restarts, and the previous choice is restored.
    Not reset by it: COM wrappers, .NET assemblies, MEX.
  - RunExpt's title names the running code: `EPsych "<ref>" (chosen
    version) @ <commit7>`, or `EPsych <latestTag> @ <commit7>` for home.
  - **The floor**: a commit is selectable only if its tree holds
    `obj/+epsych/@VersionManager/VersionManager.m` (`FLOOR_FILE`), so every
    selectable version has the chooser and the hand-off, i.e. a way back. A
    file, not a hash, so it survives a squash merge; `MINIMUM_COMMIT` raises it.
  - **Lab data follows home**: `EPsychInfo.homeRoot` (= `root` unless this tree
    is a chosen copy) for the crash-recovery `DATA` folder (ExptDispatch,
    SessionFiles.locations, SelfTest H2), the `cl_AppetitiveDetection` phase
    library, and granary's `LogRoot`. The copy's link to home is
    `epsych-version.json` in its git ADMIN folder, never a file in the tree.
    `EPsychInfo.root` became the class file's own location (was
    `which('epsych_startup')`, which the current folder could redirect to
    another checkout, recording the wrong `chksum` in saved data).
  - **Going back is not free**: roster fields are additive (`FORMAT_VERSION`
    stays 1) and an older build's `normalize_` drops unknown ones, so its next
    roster write removes them for everyone. The window warns before any choice
    that is not a move forward (`relation`).
  - **Removal is never forced**, and refuses any copy with modified,
    untracked OR IGNORED files: `git worktree remove` deletes ignored files
    (logs, saved phases) silently. Submodule worktrees are removed first and
    their folders recreated empty, or git refuses the superproject.
  - **Cross-version contract** (fields may only be added): the pref struct
    (`Folder`, `Home` required; optional `Others`, further records of the
    same shape for other checkouts), the JSON record (`Ref`, `Commit`, `Home`),
    and `epsych_startup(rootdir, showsplash)` with a named root never handing
    over. Standing proof `tmp/smoke_test_version_manager.m`; the positive
    hand-off needs a fresh MATLAB and is checked by hand
    (documentation/epsych/epsych_VersionManager.md)
- **PRGMSTATE** (top-level class in obj/PRGMSTATE.m): Session state enumeration

#### obj/+hw/ – Hardware Abstraction Layer
- **hw.Interface** (abstract base): Uniform API for all backends (connect, disconnect, get/set parameter, trigger).
  A failed connect at session start is not automatically fatal: three concrete
  hooks with safe defaults — `connectionRecoveryLabel` (`''` = offer nothing,
  so it doubles as the capability query), `recoverConnection`, `canRunOffline`
  — decide what `RunExpt.connectInterfaces_` may put to the operator. Accepting
  "continue without it" sets `RunOffline`, and `Runtime.Interfaces` then skips
  connect and assert but **keeps the interface in the array**: removing it would
  take its parameters out of `dispatchNextTrial` and `readParameters`. The flag
  is cleared every connect pass, so the choice lasts one run. Only override
  `canRunOffline` for a peripheral whose absence is visible (the reward pump),
  never for the interface making the stimulus or taking the data.
  Interfaces are borrowed from the protocol and stay connected across Stop→Run
  (`Runtime.delete`: RPcoX/zBus cannot survive a delete/recreate per run), so
  a fourth concrete no-op hook, `resetSession(runtime)`, is called on every
  interface at the start of every Run/Preview — before `prepareRecording` and
  the mode write — to clear what the device accumulated last run.
  `hw.TDT_RPcox` reloads its circuits there (`TDTRP.reload`: Halt → ClearCOF →
  LoadCOF → Run, every return value checked) because Halt/Run leave DSP memory
  intact — issue #19, a counter tag carrying its count into the same subject's
  next run while a new subject's fresh constructor started at zero — and
  `hw.Software` resets its in-memory values. Both call the protected
  `resetParametersToDesign_`, which returns to `Values{1}` only the writable
  parameters `dispatchNextTrial` will NOT write on trial 1 (`~Visible` or
  neither `UpdateEveryTrial` nor `SetOnce`), so a stimulus or coefficient
  buffer is not uploaded twice. Do not put once-per-run work in `set.mode`:
  `mode` is `AbortSet` against the LIVE getter, and a freshly loaded circuit
  already reports Record, so that write is skipped.
  Three more concrete hooks, `parameterCapacity(P)` (`NaN` = unknown; RPcox from
  `PARTAG`, Synapse from its size cache), `isSimulated()` (true only for
  `hw.Software`/`hw.Replay`) and `transferContext()` (records built with
  `hw.Interface.transferContextRecord`; default empty; RPcox reports device,
  link, the RPcoX calls and format, and `GetCycUse` live — offline, the module
  configuration with no COM call — and its call strings must change with
  `TDTRP.write`/`read`), exist so `hw.benchmarkIO` — the backend-agnostic
  I/O timer, standing proof `tmp/smoke_test_hw_benchmark_io.m` — never branches
  on class. It calls nothing below `hw.Interface`; the RPcoX calls themselves
  are timed by the separate rig script `tmp/diag_rpcox_buffer_transfer.m`. Two
  things it reports that a reader would otherwise re-derive: under a whole-tag
  read a buffer's read is timed ONCE per path (later read sizes are
  `Unsupported`, since each would repeat one transfer) and labelled by the
  samples it moved; and the `hw.Software` floor is a backend that writes,
  logs and probes nothing, so `AboveFloor_s` includes the real backend's
  connection probe and per-write log record, not just transport. A failed
  round trip is a `Problems` row, a red figure heading and the first thing on
  RunExpt's status line (documentation/hw/hw_benchmarkIO.md)
- **hw.Module**: Parameter container
- **hw.Parameter**: Single parameter with validation and callbacks
- **Concrete Backends**:
  - hw.TDT_Synapse: TDT Synapse API backend (under development). A module
    is one Synapse object that answers `getParameterNames` — a gizmo, or a
    processor in LEGACY mode, where Synapse loads an RPvdsEx circuit whole
    and lists the processor as its own gizmo (`RZ6(1)`, category `Legacy`,
    NO parent, so its sample rate is read under its own name) with the
    circuit's tags as parameters; the module's Label OR Name is that name,
    verbatim (`resolveGizmo_`: Label first, since RPcox keeps its device
    type there, then Name, which `hw.Module` documents as the
    hardware-specific field — the first protocol put `RZ6(2)` in Name and
    `Behavior` in Label; the match is recorded as `Info.SynapseName` and
    is what all I/O addresses). `connect` goes to Standby and BINDS
    existing modules (parameters populated only where there are none) —
    it used to rebuild `obj.Module` from the server on every Run,
    discarding the protocol's parameters. A protocol must not ALSO hold a
    `TDT_RPcox` interface for the same processor: RPcox loads the circuit
    over RPco.x at connect, which legacy-mode Synapse does itself. The
    lab's PHASE LIBRARY was saved under RPcox, every entry stamped
    `ParentType='TDT_RPcox'`, and `Runtime.readParameters` matches on that
    type; it now falls back to `Runtime.INTERCHANGEABLE_PARENT_TYPES`
    (the RPcox/Synapse pair, one circuit) only when the session has NO
    interface of the recorded type, logging the crossing once
    (`tmp/smoke_test_phase_parent_type_fallback.m`). Two
    traps the first Run found: the SynapseAPI client's size cache is a
    struct keyed `Gizmo_Param`, so `getParameterValues` with no count
    throws `Invalid field name: 'RZ6(2)_Stim'` for EVERY legacy
    processor — every array read states its count (`readOne_`); and a
    mode change takes seconds and may answer 503 mid-change, so
    `awaitMode_` polls for the target up to `ModeTimeout` (20 s) rather
    than reading the request's return. Synapse's vocabulary is not
    `hw.Parameter`'s (`Int`/`Logic`; `Array` is `'Yes'` at design time and
    a COUNT at runtime; `Access` values undocumented), and
    `parameterSpecFromInfo` is the one pure translation; a tag listed but
    not described is kept as `Undefined`, not dropped (the old integration
    met these on triggers). Name conventions are RPcox's and ONLY RPcox's
    (`!` trigger; `_~#` hidden): the runtime's `x_NewTrial_<box>` tags are
    ordinary parameters the author marks as triggers in the designer, as
    for RPcox. Confirmed live (2026-10-07): Synapse at IDLE reports every
    legacy tag as `Float`/`Read / Write`/±1e20/`Array='No'`, FIR
    coefficient buffer included, so Read HW Params cannot type a buffer —
    ±1e20 reads as unbounded, and `bindModules_` reports at connect (the
    first moment sizes are visible) any array on the device still typed
    as a scalar. `#` tags are unreachable over the
    HTTP path and dropped by `filterParameterNames`. A `StimType` is
    written into the circuit's buffer tag with `setParameterValues`,
    bounded by `getParameterSize`, as RPcox does with WriteTagV. No
    `resetSession`: Stop writes Idle, which unloads the circuit. Standing
    proof `tmp/smoke_test_synapse_legacy.m` over `tmp/SynapseAPI_Mock`
    (documentation/hw/hw_TDT_Synapse.md, which also lists what only a
    live rig can confirm)
  - hw.TDT_RPcox: RPvds/RPco.x backend
  - hw.Intan_RHX: Intan RHX TCP interface (under development)
  - hw.Teensy: Teensy 4.x USB-serial backend; firmware in firmware/EPsychTeensy/ (under development)
  - hw.Bpod: Bpod 0.5/0.6 state machine over USB serial. Speaks the Arduino
    firmware's byte protocol directly and never loads c:\src\Bpod, whose
    RunStateMatrix blocks; see documentation/hw/hw_Bpod.md (under development)
  - hw.NE1000: New Era NE-1000 syringe pump over RS-232 Basic-mode ASCII;
    drives the pump as a single-rate reward dispenser, not its Phase program.
    Its TTL Operational Trigger (pin 2) splits in two: the `TTLTrigger`
    enable is a parameter, a designer option, and an operator checkbox,
    while `TriggerMode` (default `LE`) is programmatic only — the mode
    follows the rig's wiring, not the operator. The configuration is
    asserted on every connect, since the pump remembers it through a power
    cycle. The only backend so far to implement the connect-recovery hooks:
    a pump that is off or on a renumbered COM port gets the operator a port
    picker instead of ending the run, and may be left offline for one session
    (its transactions no-op while disconnected, so trial dispatch is inert
    rather than broken). Picking a port by hand clears `AutoDetect`, or the
    connect-time rescan could pick a different pump in a daisy chain
    (see documentation/hw/hw_NE1000.md) (under development)
  - hw.Software: In-memory software backend
  - hw.Replay: read-only backend answering parameter reads from a saved
    session record, for `epsych.ReviewSession`. Deliberately absent from the
    four registry sites below — it is built from a session snapshot, never
    saved into an `.eprot`, and must not be offerable in ProtocolDesigner
  - hw.VlcRecorder: VLC video recording control

Adding a backend requires edits in four hardcoded registry sites outside the
class folder (`getAvailableInterfaceSpecs`, `getInterfaceEditState`,
`Protocol.toStruct`, `Protocol.createInterfaceFromStruct_`) — there is no
reflection. See documentation/hw/hw_Interface_Tutorial.md
and the `hw.Teensy` commit for the full list; omitting
`Protocol.createInterfaceFromStruct_` in particular fails silently, reloading
saved protocols as `hw.Software` stubs.

#### obj/stimgen/ – Stimulus Generation (GIT SUBMODULE)
Separate repository: [dstolz/stimgen](https://github.com/dstolz/stimgen) — package is at `obj/stimgen/+stimgen/`.
Edits here belong to that repo, not epsych2; commit there and update the submodule pointer.
- **stimgen.StimType** (abstract): Base for all stimuli
- **Stimulus Subclasses**: not listed here — the set changes with the submodule.
  Use `stimgen.StimType.list` or `obj/stimgen/documentation/stimgen_StimTypes.md`.
- **stimgen.StimPlayer**: Multi-stimulus manager
- **stimgen.StimCalibration**: Frequency response and SPL-to-voltage lookup
- **stimgen.HardwareHost** (abstract): Contract EPsych implements for hardware access

stimgen has NO dependency on epsych2. Never add `epsych.*` or `hw.*` references
inside `obj/stimgen/` — route them through the bridge below.

stimgen is pinned to an exact commit and released independently, so do not
duplicate its class inventory, signal-pipeline details, or per-class docs in this
repository; link to the submodule's own documentation instead. `epsych.SelfTest`
check A3 verifies the pinned commit still satisfies the stimbridge contract, and
`EPsychInfo.stimgenChksum` records that commit in saved session metadata.
Inside `obj/stimgen/` call `stimgen.util.vprintf`, never the bare `vprintf`.
It is bridged into this repository's logger at startup (see `stimbridge.LogBridge`
below), so those messages reach `.error_logs/` like everything else; without a
host it falls back to `fullfile(tempdir,'stimgen_error_logs')`.

#### obj/+stimbridge/ – EPsych ↔ stimgen Seam
- **stimbridge.RuntimeHost**: Implements `stimgen.HardwareHost` over epsych.Runtime/Protocol
- **stimbridge.InterfaceAdapter**: Implements `stimgen.calibration.HwAdapter` over hw.Interface
- **stimbridge.LogBridge**: Implements `stimgen.LogSink` over `granary.Logger`, so stimgen's
  messages land in the session log attributed to their own call site. Installed by
  `epsych_startup`, guarded so a stimgen pinned before the seam still starts

All three contracts follow the same rule: a new method added to a `stimgen.*` abstract
class must be **concrete with a safe default**, or the `stimbridge` subclass becomes
unconstructable. `epsych.SelfTest` check A3 is the tripwire.

#### obj/+labdb/ – the Caras lab's CarasLabDB as the subject registry (OPTIONAL)
The one `epsych.SubjectRegistry` adapter this repository ships. It needs the
CarasLabDB checkout on the path (its `@CarasLabDB` class and its `+labclient`
package, the offline-first client every lab toolbox shares, extracted from
ephys_analysis). Without that checkout, `labdb.Registry.isAvailable` is false,
the Customize dialog does not offer it, and nothing else here references it.
The checkout must also be recent enough: `labdb.Registry.CLIENT_VERSION` is the
version of labclient's interface the adapter is written for, held against
`labclient.Api.Version`, and `isAvailable`'s `why` says to update the checkout
when it is older (a checkout from before `labclient.Api` has no version and is
too old). Raise `CLIENT_VERSION` when the adapter starts to use something a
later labclient added; CarasLabDB's CI reads this repository's calls against
its package (`tests/check_consumers.py` there), so a call that package does
not have fails there.
It is the dependency direction that matters: core names it only as a string
in `SubjectRegistry.KNOWN_ADAPTERS`.
- **labdb.Registry**: records through `labclient`, so one computer has one
  setup (settings, vault password, storage roots), one outbox and one sender,
  whichever toolbox records. `sessionRunning(true)` holds a
  `labclient.Sync.suspend()` handle, and clearing it resumes the sender.
  Records are kept only while labclient's `Enabled` is on (as ephys_analysis
  does); the lamp then reads "off". A save after the record was SENT goes as
  a `labclient.Bundles.files` replacement (`Replaces` = the artifact of the
  record that was sent, so always the session's FIRST file; labclient follows
  it to the file at the path now, which is why version 3 is needed),
  because `Outbox.put` refuses a sent id. A save before then simply replaces
  the waiting record. A same-day weight correction reuses the waiting
  husbandry event's id; this is tracked per MATLAB session only.
- **labdb.SessionBundle**: the static mapping, testable with no outbox. A
  behavior event's id IS the `SessionUID`. It names the subject directly (the
  roster link, else the roster name, which holds the record until assigned)
  and has no dataset folder, so any MATLAB may send it. The output's
  artifact id is derived from the SessionUID and the file's SHA-256, so a
  record rebuilt from the same bytes names the same file. ephys_analysis's
  copySessions dedups against it by bytes (`labclient.Sync.copyOf`).
- Standing proof `tmp/smoke_test_labdb_registry.m` (SKIPPED without the
  checkout) over `labclient.FakeBackend`, in a temporary prefs file, client
  folder and vault (documentation/labdb/labdb_Registry.md)

#### obj/+gui/ – Reusable GUI Components
- **gui.BehaviorGUI** (abstract): base class for a paradigm's own experiment GUI, launched once per session as `feval(FUNCS.BehaviorGUI, RUNTIME)` — owns lifecycle, event listeners, position prefs, component-registry teardown, and Parameter_Update wiring; subclasses implement build(fig) (see documentation/gui/gui_BehaviorGUI.md, template in examples/customgui/).
  The `add*` helpers are the documented way to reach every reusable
  component, and each registers what it builds for teardown. A helper whose
  component needs something the session does not have returns `[]` and logs
  at debug level rather than throwing — the same tolerance `addControl` has
  for an unresolved parameter name, and what keeps `epsych.SelfTest` check
  I6 (open against a runtime with no interfaces) passing. `addHistory`,
  `addScatter`, `addPsychPlot`, `addStaircasePlot`, `addSessionClock`,
  `addTrialTimer`, `addModeIndicator` and `addSessionGate` were added
  2026-08-22 for components that already existed but had no entry point;
  before that a paradigm constructed them by hand and remembered to
  `register` and `attachRuntime` itself, which the BehaviorBuilder's
  emitters had to open-code
- **gui.BehaviorBuilder**: design-time builder that generates BehaviorGUI subclasses
  for naive users — load a protocol, pick components from a palette, drag snap-to-grid
  regions on an `images.roi.Rectangle` canvas, and export. The design round-trips
  through an `.eblt` JSON spec (NaN forbidden so `jsonencode` is exact; protocol
  reduced to a `ParameterSnapshot`, never serialized objects, which is what makes a
  moved protocol a degraded mode instead of a dead spec). Generated `build()` calls
  only the documented `add*` helper DSL plus guarded `obj.register(...)` natives, and
  never emits lifecycle code, so output survives SelfTest I6 like a hand-written
  subclass; duplicate component classes get explicit PreferenceTags. The spec model
  and codegen are headless statics (`specNew`/`specValidate`/`saveSpecFile`/
  `writeCode`); `tmp/smoke_test_behaviorbuilder.m` is the standing check. A
  component in the `gui.components` package is DISCOVERED onto the palette from
  its own `gui.ComponentSpec` (`componentCatalog` appends `discoveredEntries_`),
  emitted by `generateCode`'s generic branch and configured by
  `configureRegion`'s `specDialog` — adding one needs no builder edit. The 22
  hand-written catalog rows and emitter branches remain only because saved
  `.eblt` files use their option field names (documentation/gui/gui_BehaviorBuilder.md)
- Real-time visualization: Performance, PsychPlot, ParameterScatter (generic X/Y/color parameter scatter for custom GUIs)
- **gui.components.OnlinePlot**: the live multi-trace view of one box's hardware —
  parameters, or the bits of an RPvds bitmask bank, sampled on a timer
  against a scrolling (or trial-locked) time axis
  (`gui.BehaviorGUI.addOnlinePlot`). Reads are **batched per interface**,
  not per trace: `hw.Parameter.get.Value` costs an `isprop` probe plus an
  `IsConnected` probe before the value, and on `hw.TDT_RPcox` that
  connection probe is a `GetStatus` COM call per module, so an N-trace plot
  paid 2N round trips a tick where N+1 would do. Every backend but
  `hw.Software` and `hw.VlcRecorder` takes a whole `hw.Parameter` array in
  one `get_parameter` (`hw.Teensy` and `hw.Bpod` serve it from a single
  snapshot); a backend that refuses the array is demoted to per-parameter
  polling ONCE rather than failing a call every tick, and write-only,
  `StimType` and `hw.Software` parameters never join a batch because
  `get.Value` is where they are correctly served. Which traces, in what
  order, and how they look are settable BOTH from code (`setWatched`,
  `setTraceOrder`, `setTraceColor`, the aesthetic properties) and by the
  operator (right-click: Select Traces..., Reorder Traces..., palette, line
  width, per-trace colour) — the menu items call the public setters, so
  nothing the operator can do is out of a script's reach. The arrangement
  PERSISTS by `PreferenceTag`, with two rules that keep it from fighting the
  paradigm: order and per-trace style are always re-applied and are matched
  by trace NAME (so a colour follows its signal through a reorder or a
  protocol edit), while the trace SELECTION is re-applied only when the
  operator chose it by hand — a `source` passed to the constructor is what
  `build()` asked for. A `gui.PopOut` adopter, and the pop-out is a fully
  independent instance (own timer, read plan, buffers, preference key),
  which is the point: the usual reason to pop one out is to watch a
  DIFFERENT set of traces large. Four things a reader would otherwise
  re-derive: the ring is sized from the time window and timer period (a
  fixed 1000 samples is 50 s at the bitmask period, so a wider window drew a
  plot that stopped part way back); trial markers are recycled from a
  bounded pool, since one line plus one text per onset left ~900 of each on
  the axes after an hour, all re-rendered by every `drawnow`; a `Text`
  `Position` is plain numeric even on a duration ruler, and the trial-number
  labels used to be drawn above the y limit where nothing could see them;
  and `reorderTraces` may use no nested functions, because a nested callback
  handle keeps its parent workspace — and the `onCleanup` in it that deletes
  the window — alive for as long as the figure holds it, so CANCELLING the
  dialog leaked an invisible modal window and the next one blocked in
  `uiwait` forever (documentation/gui/gui_OnlinePlot.md)
- **gui.components.BufferPlot**: what is IN a buffer parameter, redrawn once per completed
  trial — the per-trial counterpart to `gui.components.OnlinePlot`'s scrolling scalars
  (`gui.BehaviorGUI.addBufferPlot`). The x axis is BUFFER SAMPLES by default,
  because that is the only thing a buffer knows about itself; a `SampleRate`
  (a number, or `"auto"` to take it from the owning `hw.Module`, whose `Fs`
  reads 1 when unset) turns it into seconds or milliseconds. The thing to know
  is **where the data comes from**: `ep_TimerFcn_RunTime` already reads every
  readable parameter at trial completion — buffers included, since
  `all_parameters(Access='Read')` excludes only write-only ones — so the
  component takes each buffer out of the TRIAL RECORD rather than reading the
  device again (a second read of a 131072-sample buffer is another
  multi-megabyte COM transfer for numbers the runtime is holding). Only a
  buffer the record cannot carry — an invisible parameter, filtered out of
  that read — falls back to `Parameter.Value`, once per trial, and is kept in
  a small ring since DATA will never hold it. That one decision is why the
  component works live, offline over a saved `DATA` struct array, and under
  `epsych.ReviewSession` (which notifies with `DATA(1:k)`, so the last record
  is the reviewed trial and seeking BACKWARD is just a redraw) with no
  special case for any of them — and why hardware is never read in
  `ReviewMode`, where `hw.Replay` would answer from a snapshot whose buffer
  contents were deliberately blanked. Three more a reader would otherwise
  re-derive: decimation to `MaxPoints` is a min/max ENVELOPE, not a stride,
  which would hide exactly the transient a buffer is watched for, and it is
  cached by trial index so a `NumTrialsShown` history costs one pass per
  trial rather than one per redraw; the history is REBUILT from `DATA` rather
  than accumulated, so nothing goes stale when `MaxPoints` changes and a
  review shows the trials before the one being scrubbed to; and faded history
  traces are BLENDED toward the axes background rather than given an RGBA
  `Color`, which not every supported release renders alike. Aesthetics are
  the operator's and persist by `PreferenceTag`; the buffer SELECTION is
  restored only when they chose it by hand, and a `SampleRate` the caller
  stated always outranks a saved one — it is a fact about the device, not a
  taste. A `gui.PopOut` adopter, and on `gui.BehaviorBuilder`'s palette where
  an EMPTY buffer list is a real answer (unlike Online Plot's source, which
  validation insists on): the plot then auto-selects the session's `Buffer`
  parameters, capped at four. `Coefficient Buffer` parameters are not
  plottable at all here — session-static calibration coefficients have
  nothing per-trial about them, so they are absent from `BUFFER_TYPES`, from
  the operator's Select Buffers... list, and from the builder's dialog
  (documentation/gui/gui_BufferPlot.md)
- **gui.components.SessionPerformance**: generic session summary panel (rates, counts, d'); computes through psychophysics.SessionMetrics and exposes the trial window both programmatically and on a right-click menu. Every row states the trials its value rests on in aligned numerator|/denominator columns (`ShowDetail`, right-click Show Trial Counts) — over what the metric was DIVIDED by (answered stimulus trials for a hit rate), not the window's trial count; a sensitivity index shows both of its fractions, and the panel lays out `SessionMetrics.metric`'s 4th output `support` rather than parsing the text (documentation/gui/gui_SessionPerformance.md)
- **gui.components.NextTrial**: generic upcoming-trial display driven by NewTrial events
- **gui.ReviewTransport**: the trial scrubber for an `epsych.ReviewSession` —
  slider, step, play/pause, rate, and elapsed-time readout. Its OWN window, not a
  strip added to the behavior GUI, because that layout belongs to the paradigm's
  `build` and the base class offers no seam for inserting into it; keeping it
  separate is also why a paradigm needs to know nothing about review to be
  reviewable. Marked with `gui.PopOut.markStandaloneWindow`, so it gets "Keep
  Window on Top" and remembers being pinned. The slider commits on RELEASE
  (`ValueChangedFcn`), since each seek re-notifies every display and each
  recomputes the whole session from the DATA array. Closing it closes only the
  transport (`R.showTransport()` brings it back); closing the BEHAVIOR GUI takes
  it with them, since there is then nothing to scrub. Two controls at the right
  are not transport at all: a `gui.components.ScreenCapture` aimed at the **behavior GUI**
  rather than at this window (a picture of a scrubber is no use in a notebook,
  and the reason the transport has its own window is to stay out of the
  paradigm's layout — screenshots included), and an **On Top** state button, so
  a review stays readable while the operator works in another application. The
  slider row is 56 px because a `uislider`'s tick labels hang BELOW its track
  and ran into the buttons at the 32 px an ordinary control gets; a remembered
  window position is floored at `DEFAULT_SIZE` for the same reason
- **gui.SessionBrowser**: one subject's saved sessions in a sortable table,
  with Review Session handing the selected file to `epsych.ReviewSession`
  (the same door as RunExpt's Review Saved Session...). Opened from
  `gui.SubjectManager`'s right-click **View Data Files...**, which acts on the
  row under the pointer. **Only between sessions**: listing reads every file
  on the MATLAB thread the trial-loop timer runs on, so a scan mid-run holds up
  dispatch — whereas Review Saved Session... (one chosen file) deliberately
  stays available during a run. The gate is in three places: the manager's
  item, re-checked in `ContextMenuOpeningFcn` because the manager is never told
  when a run starts; the constructor (`gui:SessionBrowser:SessionRunning`);
  and `review`/`rescan` themselves, failing closed. An open window follows the
  session through a PostSet listener on `epsych.RunExpt.STATE`, which was made
  `SetObservable` for it (its own properties block). `sessionIsRunning([])`
  asks whichever RunExpt is open, so an unbound caller cannot read "not told"
  as "stopped"; RUNNING and POSTRUN both count. Two display decisions: Date
  and Trials are typed columns but Start, Duration and Box are FIXED-WIDTH
  TEXT, because a typed column shows unknown as `NaN` (every legacy file's
  Box) and fixed width keeps a text sort numeric; and unreviewable rows (no
  trials, unreadable) are greyed, never hidden. Every row index is the DATA
  row, never the sorted display row. Alerts go through `alert_`, since
  `uialert` throws on a hidden figure and `review` is public
  (documentation/gui/gui_SessionBrowser.md)
- **gui.ParameterDefaultsEditor**: the window over `epsych.ParameterDefaults`
  for one membership, opened from `gui.SubjectManager`'s right-click
  **Parameter Defaults for This Row...** and **Subject > Parameter
  Defaults...**. Non-modal and ONE PER MEMBERSHIP (`open` raises an existing
  window rather than building a second that could overwrite its edits). Lists
  every parameter of the subject's protocol that can take a default — the
  membership's protocol, loaded out of the version archive when the
  membership is held — beside the protocol's value and range; Default/Min/Max
  are edited in place and checked on entry, a refused edit is put back by the
  repaint. Nothing is written until Save; `DefaultsSaved` makes the manager
  repaint, whose Settings column appends `+ N defaults`. Copy from Session /
  Copy from Last Data File take only what DIFFERS from the protocol and never
  clear a default; the session copy is refused until the subject has run in
  it, the file copy while a session runs (it reads folders on the trial
  loop's thread) and names the file before copying. The filter keeps
  keystrokes in `LiveFilter_`, never writing the field's `Value` from
  `ValueChangingFcn` (the manager's documented dropped-characters trap). The
  editing methods are public so a script can do what the table does
  (documentation/gui/gui_ParameterDefaultsEditor.md)
- **gui.SubjectManager**: the Subjects & Projects window, and the operator's only path to putting subjects in a session — the RunExpt `add_subject` toolbar button and the new Subjects menu (Ctrl+B) both open it. **Add Checked to Session** REPLACES the session's subject list rather than appending to it (`assignToSession`'s `ReplaceExisting`) — what is ticked is the operator's answer to "who is running", and a leftover animal would keep dispatching trials in its box; the displaced names go in the commit report, and the button and its tool say so in a tooltip. Projects are a `uilistbox`, subjects a `uitable` because each row carries its own box before commit; Protocol is read-only in the grid because `uitable`'s `ColumnFormat` is per-column, so a dropdown there could not offer per-row protocols. **Copy...** (also `Project > Copy Project...` and a two-folders tool) starts a study's next phase from one that already works: it asks the subjects question FIRST in a `uiconfirm` — with subjects, or settings only, skipped entirely for a project with no active members — because that is the one thing the edit dialog cannot show, then opens the ordinary dialog titled `Copy Project` on a non-colliding `(copy)` name, so nothing is written until OK. Copied subjects stay in the source too (membership is many-to-many); the roster's `IncludeRetired`/`CopyProtocolMemory` are script-only. The project dialog has two tabs: **Project** (identity, links, archived) and **Session Defaults**, which is where the settings that moved off Customize are set — protocol, data path, saving function, behavior GUI, timer period, video and Intan paths. Nothing there opens blank: each field is seeded from its MRU (`ep_RunExpt_Subjects/Recent<Field>`, written only on OK) and then the machine pref, and OK refuses a blank one; `DefaultProtocol` and `IntanSettingsFile` are the two deliberate exceptions. The behavior GUI dropdown is fed by the behavior GUIs other projects in the roster use, not by the `RecentBehaviorGUI` pref, so it works with no session open. All state lives in `epsych.SubjectRoster`; every callback ends in `refresh`. On a rig with no roster file chosen the window opens *unbound* — header `Roster: (no file chosen)`, an explanation where the table goes, and everything off EXCEPT New Project / New Subject / Import, because clicking one of those three is how `ensureRoster_` asks for the file. That prompt loops with two exits (name a file, or close the window): "carry on without one" is never offered, since it would mean filling in a record with nowhere to save it. Browsing never prompts. A configured path whose FOLDER is gone (share moved, drive unmounted, temp dir cleaned up) is treated the same way and marked `(folder not found)` — otherwise it is indistinguishable from a fresh empty roster, and `saveAtomic_` would re-create that dead folder and save into it. The header shows the FULL path plus a Change... button, redundantly with the toolbar tool and File menu, because an icon-only toolbar is no help to someone whose roster is not where they expected. "New Subject..." routes through `RunExpt.dispatchAddSubjectFcn_` so a lab's custom `FUNCS.AddSubjectFcn` still applies. A **Version** column and a **Protocol** menu surface `SubjectRoster`'s version checking: the column shows the version each subject is *on* (bold orange when the file has been saved since), a collapsible banner over the table announces how many are behind and offers Update All, and right-click opens that row's protocol in `epsych.ProtocolDesigner`. "Update All in Project" deliberately covers filtered-out members, but RETIRED members are outside the version workflow entirely: they are skipped by every update, left out of the banner, the tooltip, and Check Protocol Versions, and their Version cell is greyed rather than flagged. A finished animal's recorded protocol is the record of what it ran, and no session will follow to make a newer version true. A project's **links** render under the summary as `uihyperlink`s whose `URL` is left EMPTY on purpose — the click routes through `SubjectRoster.openLink` so a stored address is re-checked before anything navigates, and a `file:` folder goes to the file manager rather than a browser. "Show archived projects" is the project-level counterpart of "Show retired", and the selected project is never hidden by it The project and membership dialogs (`projectDialog_`, `membershipDialog_`, one shared field grid) end EVERY answer by deleting the window and block in `waitfor(dlg)`, the `gui.selectPhaseParameters` rule, not `uiwait`/`uiresume`: showing a uifigure yields, so a timer or a fast click can answer the dialog before the wait starts, and then `uiresume` had nothing to resume (the answer was lost) or `uiwait` threw on the window closed under it. `tmp/smoke_test_subject_manager.m`'s probe timer does exactly that, and twice the MATLAB running it died of an access violation seconds into the NEXT test. Which is also why a smoke test should not repoint `ep_RunExpt_Subjects/RosterFile` when it can open the roster by path and commit through it: a MATLAB that dies mid-test runs no `onCleanup`, and the rig is left aimed at a temporary roster (`tmp/smoke_test_session_record_settings.m` starts its session from the Preview button for that reason, rather than `epsych.RunExpt("<project>", Run=true)`) (documentation/gui/gui_SubjectManager.md)
- **gui.components.SyringePump**: operator panel for an `hw.NE1000` pump — dispensed-volume readout (4 Hz), COM port picker with auto-detect, syringe diameter, rate, infuse/withdraw, a TTL-trigger enable, and manual Start/Stop/Zero. Drives a protocol's pump, or one it constructs itself when the session has none, so the panel still opens with no hardware. Every part is individually hideable through `Sections`/`show`/`hide` or the right-click menu, and a hidden control still works (the menu can set it); operator-made changes — layout, port, units, values — persist by `PreferenceTag`, while programmatic ones do not. The value options carry no `arguments`-block defaults, which is what lets a saved configuration fill in for what the caller did not state. Rate and readout **units** are the operator's too, from the right-click Units menu (µL/mL per min/hr, mL/min by default): changing them converts `Rate` rather than reinterpreting it, puts the interface into the same units — so a protocol column that writes `Rate` means them as well — and is refused while the pump runs, because the pump rejects a units-bearing `RAT` mid-dispense and `hw.NE1000`'s bare-value fallback would land in the OLD units (`gui.BehaviorGUI.addSyringePump`; documentation/gui/gui_SyringePump.md)
- **gui.components.Notes**: the operator's note pad — one entry line (Enter or the button
  beside it commits), above it a log of everything typed, each line stamped with
  the trial (`[T042 00:17:05] ear plug slipped`). It STORES NOTHING: every note
  goes to `epsych.SessionNotes` (normally `RUNTIME.NOTES`), which is what puts
  it in the data file and the journal, so any number of instances — an embedded
  panel, its pop-out, a second GUI — are views over one log kept in step by
  `NotesChanged`. Two forms, and the second is why the pop-out machinery is load
  bearing rather than a nicety: `ButtonOnly=true`
  (`gui.BehaviorGUI.addNotesButton`) builds a single button whose click is
  `popOut()`, so a GUI with no room for a log gets the notes in a window that
  remembers its position, pins on top, raises instead of duplicating, and closes
  with its host — all from `gui.PopOut`, with `createPopOut_` returning a full
  panel over the same store. The log box is a `uitextarea` filling whatever row
  the host layout gives it (no size option, by design) and is **read-only until
  the right-click Editable is ticked**, remembered per host GUI; an edit then
  makes that text authoritative (see `epsych.SessionNotes`). `TimeStamp`
  (`elapsed` default, `clock`, `none`) and `Subject` are programmatic only — the
  stamp is the paradigm's decision, not the operator's. In `ReviewMode` the
  entry row is disabled and Editable is refused: what a review shows is the
  record the file was saved with. On `gui.BehaviorBuilder`'s palette under
  Add-ons, where the ButtonOnly form is the one case that CLEARS a region's
  pop-out flag in `normalizeRegion_` — that button already opens the window a
  pop-out button would (documentation/gui/gui_Notes.md)
- **gui.KeyBindings**: the keyboard-command processor a behavior GUI owns
  (`obj.Keys`), and the answer to a figure having exactly ONE
  `WindowKeyPressFcn` slot that three parties used to claim by assignment —
  `gui.components.Parameter_Update` outright, `gui.components.RegenerateTrial` by chaining and
  re-installing on every ModeChange, and the subclass itself. Last write won,
  silently: `TwoAFCBehaviorGUI` wired its arrow keys and then called
  `addUpdateButton`, so the keys its own tooltips advertised were dead. The
  class **owns both slots** rather than using `addlistener` — listeners
  compose, but that leaves the slots a live clobber surface with no defined
  order, and owning it is what lets `claimFigure` (called by the base AFTER
  `build`) notice a foreign claim and chain it for unbound keys instead of
  throwing it away. Bindings are **code, never operator preference**: nothing
  is persisted, there is no rebinding UI, and `showHelp` (Ctrl+Shift+?, F1) is
  the only place the set is visible. A chord is the WHOLE modifier set
  (`ctrl+shift+r` does not fire `ctrl+r`), normalized to one canonical
  spelling with the aliases the older handlers each special-cased
  (`command`→ctrl, `numpadN`→N, `?`→slash); a **duplicate errors** rather than
  warning, since a collision in code is a paradigm bug that should not leave
  one command quietly dead. Four things a reader would otherwise re-derive: a
  bare modifier press is STATE and is never looked up as a chord, or holding
  Ctrl to arm something would also fire whatever `ctrl` was bound to — but it
  IS still chained to a displaced foreign handler, which tracks held
  modifiers from exactly those presses (a release only ever reports a
  smaller set); the instance registers on its figure and
  `gui.KeyBindings.getOrCreate(fig)` returns it, which is how
  `gui.components.Parameter_Update` and `gui.components.RegenerateTrial` with no `KeySource` join
  the figure's one dispatcher instead of claiming the slot themselves — two
  components that each claimed and chained the slot could chain EACH OTHER
  and recurse to the recursion limit per keystroke, so neither keeps hook
  machinery of its own any more; dispatch is **suppressed in a review**
  unless a binding asks for `EnableInReview`, defence in depth over the
  components' own gates; and a binding with an `Owner` dies with that
  component. A chained legacy handler is called with the FIGURE as src, as
  MATLAB itself would. The helpers that ship a
  default chord are `addUpdateButton` (Ctrl+Enter, via a new `commitPending`
  that is inert when nothing is pending), `addScreenCapture` (Ctrl+Shift+C)
  and `addNotes`/`addNotesButton` (Ctrl+Shift+N), each dropped with
  `KeyBinding='none'`; `addSessionGate`, `addSyringePump` and
  `addRegenerateTrial` deliberately have NONE, since those start a session,
  move a syringe, or interrupt the trial in progress — the regenerate hold
  gesture IS its key handling. Two limits are documented rather than fixed: a
  uifigure delivers no window key event while an edit field has focus (which
  is also what stops a shortcut firing mid-note), and a modifier released
  while another window has focus corrects itself only at the next keystroke.
  Standing proof `tmp/smoke_test_keybindings.m`, whose group 11 is the
  regression itself — a key bound before `addUpdateButton` still firing after
  it (documentation/gui/gui_KeyBindings.md)
- **gui.components.RegenerateTrial**: a button that re-arms the trial the rig is holding
  (`gui.BehaviorGUI.addRegenerateTrial`). One press is
  `epsych.Runtime.dispatchNextTrial` — the same call the trial loop makes at
  every boundary — so `set.Value` redraws every `isRandom` parameter and
  re-evaluates every `Expression`, and a mid-trial edit reaches the hardware
  without waiting for the next trial. The button is **dead until
  Ctrl+Alt+Shift are all held** and dies again as one is released — the
  combination `gui.components.Parameter_Update` already uses held-while-clicking, so the
  gesture is not new to an operator. The gate is re-checked inside
  `regenerate` and not only in the button's `Enable`, so a script or a stale
  enable state fails closed. The modifiers always arrive from a
  `gui.KeyBindings`: the one passed as `KeySource` inside a behavior GUI, or
  the figure's shared instance (`gui.KeyBindings.getOrCreate`) resolved by
  the constructor when standalone — the component installs no figure hooks
  of its own, since two hook-chaining components on one figure could chain
  each other and recurse. A self-resolved source is re-claimed
  (`claimFigure`) on the first `ModeChange` — the first moment every
  component has had its turn at the slot — so a neighbour that assigned the
  figure callbacks outright after this button was built is chained rather
  than left holding the keys; a `KeySource` handed in is never re-claimed,
  because whoever supplied it owns that policy. `isInstalled_` (now only in
  `gui.KeyBindings`) tests `~isempty(hook)` before
  `isequal`, because `isequal('',[])` is TRUE in MATLAB — an `isequal`-only
  test reports the hook as installed on the bare figure every first install
  starts from, so nothing was ever wired and the button could never arm.
  **Once armed it interrupts the trial in progress
  and asks nothing further**: the component cannot tell an ITI from an animal
  part way through a response, the reset and new-trial triggers go out
  either way, and since a `DATA` record is assembled at completion the trial
  is recorded with the LAST dispatch's values. `TrialIndex` deliberately
  does not move — one trial, one record, so a session never counts trials
  the subject never saw — which is exactly why nothing downstream can see it
  happened, and why every press is written into `RUNTIME.NOTES` tagged with
  the box. It does **not** re-run the trial selector: selecting is where a
  paradigm's state moves (a staircase steps, a catch hazard climbs, a queued
  reminder is consumed), so redrawing a delay must not advance the schedule;
  `Reselect=true` asks for that and is safe only because every
  `epsych.TrialSelector` already tolerates being called twice for one trial.
  The enable state FOLLOWS `ModeChange` rather than being read at
  construction, since a behavior GUI is built from the PsychTimer `StartFcn`
  before `RunExpt` broadcasts the mode; a review never arms it. Kept off the
  `gui.BehaviorBuilder` palette on purpose — that builder is for operators
  assembling a GUI without writing code, who should not get this button by
  accident. The dispatch itself is the public static `redispatch` (no
  arming, optional `Reason`), which `gui.components.PhaseSelector` calls
  after every load that changed something during a run, so a loaded phase
  reaches the held trial at once rather than at the next boundary — it
  interrupts that trial exactly as a press would (`RegenerateOnLoad=false`
  turns it off; `tmp/smoke_test_phaseselector_regenerate.m`). Used by
  `cl_AppetitiveDetection_BehaviorGUI`, last in the
  trigger row and set apart from it; standing proof
  `tmp/smoke_test_regenerate_trial.m`
  (documentation/gui/gui_RegenerateTrial.md)
- **gui.components.ScreenCapture**: camera button that copies a picture of the whole window
  — controls and plots alike — to the system clipboard, for pasting into a
  notebook entry (`gui.BehaviorGUI.addScreenCapture`). `exportapp` is the
  capture because it is the only one that includes UI components, and it
  renders offscreen, so an obscured window still copies; the image reaches the
  clipboard through .NET because MATLAB's `clipboard()` is text-only, which is
  what makes the full-window form Windows-only (elsewhere it falls back to
  `copygraphics` and logs which happened). The glyph comes from
  `gui.toolbarIcon("camera")`, since `uibutton`'s `Icon` accepts only four
  built-in names — the confirmation flash after a copy is the one place those
  are used (documentation/gui/gui_ScreenCapture.md)
- **gui.components.SessionGate**: the "Begin Experiment" button for a rig that must not
  start dispatching the moment the session does — the syringe line purged,
  the animal placed. It comes in TWO HALVES in two places, which is the
  thing to know: `gui.BehaviorGUI.addSessionGate` puts the button in
  `build`, and `waitForSessionGate` in the SUBCLASS CONSTRUCTOR is what
  actually holds the session; the wait cannot live in `build`, which runs
  from inside the base constructor before the window is shown. Blocking
  works at all because `RunExpt` builds the behavior GUI from the
  PsychTimer's `StartFcn` and a timer will not fire its `TimerFcn` during
  another of its own callbacks, so the trial loop is held without the
  runtime knowing a gate exists. It `pause`s rather than spins, since
  priming the line through `gui.components.SyringePump`'s manual controls is most of
  what the operator does during the hold. Pressing it RETIRES the button
  into a status line (`Experiment Running`/`Preview Running`/`Session
  Complete`) rather than removing it, which would reflow the layout, or
  merely greying it, which could not tell a preview from a record — and
  Preview is tested alongside Record everywhere because it is a distinct
  `hw.DeviceState` and is not `isIdle`. `attachRuntime` catches up when a
  run starts without a press, so a script never leaves an armed button in
  front of a running loop; an idle mode arriving BEFORE anything ran leaves
  it armed, since that is a session waiting rather than one that finished.
  Never in a review — blocking would hang `epsych.ReviewSession` inside
  `feval`. Extracted from `examples/syringepump/PumpBehaviorGUI`, which now
  uses it (documentation/gui/gui_SessionGate.md)
- **gui.PopOut** (abstract mixin): adds the right-click "Open in Separate Window" item and the `popOut` method to a display component. A pop-out is a SECOND instance over the same data source with its own graphics, listeners, and preference key (`<hostTag>_<Class>_PopOut`), so it never disturbs the embedded one; adopters implement `createPopOut_` and `popOutHostContainer_`. Adopted by ParameterScatter, History, SessionPerformance, NextTrial, Parameter_Monitor, SyringePump, PsychPlot, OnlinePlot, BufferPlot, and psychophysics.Staircase; `gui.BehaviorGUI.addPopOutButton` opens one from a button, `gui.components.ComponentToolbar` puts them all on one toolbar. A second item, **Keep Window on Top**, pins the window (`WindowStyle='alwaysontop'`) so a display stays readable while the operator works in another application, and is remembered with the window position. It appears only in a window holding ONE component — a pop-out, or one `ComponentToolbar` opened for a lazy entry, marked as such by `gui.PopOut.markStandaloneWindow` before the component is built — never on the embedded copy, whose window belongs to the behavior GUI and everything else on it. A `PopOutStateChanged` event says when a window opened or closed — NOT when one is merely raised, and not during the host's own destruction, which is what keeps closing a GUI from reading as the operator closing its windows — and is what `gui.BehaviorGUI`'s `RestorePopOuts` listens to: with it on, the GUI remembers WHICH displays were open (`OpenPopOuts` under its own `PreferenceTag`, rewritten at each change rather than at teardown, so a killed MATLAB still remembers) and reopens them at construction. It records only the list; how each window looks — position, font, columns, pinned — was already the component's own pop-out preference key, which is why "restore the configuration" needed no new persistence. Two decisions: an identity is the component-toolbar label (register name, else the class name spaced out, uniquified by registration order), so `register(comp, name)` is what pins it when a GUI holds two of a class; and an entry this GUI cannot resolve is skipped but KEPT in the list — a protocol showing fewer displays than another must not erase the fuller layout (documentation/gui/gui_PopOut.md)
- **gui.components.ComponentToolbar**: the optional icon toolbar a behavior GUI adds with
  `addComponentToolbar` — one tool per display, opening it in a window of its
  own. Two kinds of entry, differing in who owns the window: **automatic**
  entries are the registered `gui.PopOut` components, whose windows stay
  theirs, and are collected AFTER `build` returns (not when the toolbar is
  made) so a GUI can ask for the toolbar on its first line and still list
  everything built after; **lazy** entries are declared with
  `addLazyComponent(name, factory, ...)` for displays the GUI does not show at
  all, and the toolbar owns those windows — the factory runs on first click,
  which is the whole point, since constructing a Parameter_Monitor starts a
  polling timer and a ParameterScatter attaches listeners. Closing a lazy
  window deletes the component; clicking again builds a fresh one, so a
  component that remembers itself by `PreferenceTag` reopens as it was.
  `Style="toggle"` shows which windows are open and decides from
  `hasPopOut`/window validity rather than from the button state the click just
  set, so a window opened from a right-click menu — which the toolbar is never
  told about — still closes on ONE click. Tool labels come from `register`'s
  long-unused `name` argument, else the class name split at camelCase
  (documentation/gui/gui_ComponentToolbar.md)
- **gui.selectSerialPort**: the modal port picker RunExpt offers when a serial
  backend will not connect. **Refresh** re-enumerates rather than reusing the
  list the session started with — a device powered on while the dialog is open
  is the case it exists for — and an optional `Probe` callback adds a detect
  button (`hw.NE1000.findPumpPort`), which is the only thing that tells a wrong
  port from a device that is off. Ports held by another process are listed but
  not selectable, because a pump held open by a stale MATLAB is a likely reason
  for the failure and hiding it would make the port look missing. Every widget
  write after an enumeration or probe re-checks `isvalid(fig)`: `serialportlist`
  and the probe yield, so a rig's timers (gui.components.SyringePump polls at 4 Hz) can
  close the dialog mid-scan
- **gui.selectPhaseParameters**: the modal checkbox table `gui.components.PhaseSelector`
  opens from Parameters... (or before a load) — one row per parameter the phase would
  load (Current, New, and "Other Changes": range, roved levels, expression,
  randomization, type, visibility), every box checked, unchanged rows hidden behind
  "Show unchanged" (a hidden row keeps its check; loading it is a no-op). New is
  editable on rows the caller marks `Editable` (shaded); a caller-supplied
  `ValidateFcn` checks each entry, a refused one is put back with the reason in the
  status line, and an edited row is checked and stays listed whatever the filter.
  Returns the check mask and the edits (missing = phase value), `[]` on Cancel. Built
  HIDDEN and shown complete, and blocks in `waitfor`, not `uiwait`: building a uifigure
  yields, so a timer (or a fast click) could answer a half-built window, and `uiwait`
  yields again before validating its argument and throws on the deleted handle
  (documentation/gui/PhaseSelector.md)
- **gui.compareProtocolVersions**: the modal window showing what differs between
  two protocol versions — a filtered table over `epsych.Protocol.compareVersions`
  with a Copy Report button for a notebook entry. Shared by the designer's
  Version History and the Subjects window's Revert Protocol; see the version
  comparison notes under `epsych.SubjectRoster` above
- **gui.toolbarIcon**: the 16x16 glyphs for `uitoolbar` tools, drawn as pixel art
  (a string mask per row over a shared palette) so the toolbox ships no image
  files. `uitoolbar` does render in a `uifigure`, but `uibutton`/`uiimage` `Icon`
  accepts only four built-in names — `success`, `error`, `warning`, `info` — so
  every other glyph has to be drawn here or supplied as a file. Shared by
  `epsych.RunExpt`, `gui.SubjectManager`, `epsych.ProtocolDesigner` (its
  toolbar and its panel/dialog buttons), and `gui.components.ComponentToolbar`; a new tool
  adds a `case` to it. The component-toolbar section is the one place a MISSING
  case is not an error: those names are computed from a class name
  (`gui.components.Parameter_Monitor` → `parametermonitor`) and `gui.components.ComponentToolbar`
  falls back to the generic `component` glyph, so a new `gui.PopOut` adopter
  works before anyone draws for it
- Session control: StatusBar, Triggers
- **gui.AdaptiveTraining**: the step rule driving one `hw.Parameter` during
  progressive training, and the plot of where it has gone. The rule is a pure
  static (`stepValue`), so the four VALUE SPACES a step can be taken in are
  testable with no figure: linear, `logarithmic` (proportional — a fixed
  fraction per step), `power` (Stevens-law compression or expansion), and
  `piecewise` (magnitudes from a breakpoint table — coarse far from
  threshold, fine near it). The thing that makes them interchangeable is the
  CALIBRATION: `StepUp`/`StepDown` always mean parameter units AT the
  reference, and each space matches a linear step's slope there, so changing
  space cannot silently rescale a ladder that already works — it only changes
  how the ladder spreads out away from the reference. The reference must be a
  FIXED value (it seeds itself from `MinValue` and is shown in the field the
  moment a warped space is chosen): calibrating on the current value would
  make every step the same fraction of wherever the track happens to be,
  which is a linear step with extra arithmetic. Four more a reader would
  otherwise re-derive: a proportional step from a non-positive value is
  REFUSED rather than fudged, logged once instead of once a trial, since
  training runs unattended; the preview line (`Next ▲ 1600 ms (+350) ▼ 1150 ms
  (−100)`) is what makes a warped space legible at all and so follows the
  CURRENT value, refreshed after every step and never by reading the device;
  the plot's y axis is scaled to the TRACE with a bound pulled in only when
  the ladder gets near it, because a range of 800–1600 inside bounds of
  400–4000 drew the fine structure — which reversal the animal is on — in a
  quarter of the axes; and the window opens over a parameter with an EMPTY
  `Value` (`add_parameter` fills `Values`, not `Value`, and a checkbox or a
  phase load can switch training on before the first dispatch), stepping only
  once there is something to step from. The `≥`/`≤` edit limits moved into an
  Advanced disclosure — two of the four columns an operator read past every
  time they changed a step size — remembered per rig; the RULE settings
  deliberately do NOT persist, since a remembered regime would change how a
  subject is trained without anyone choosing it that session. Nothing here
  changes the `.eprot` format, so **no phase file needs re-saving**:
  `gui.eval_adaptive_training_mode` records what it suspends in
  `Parameter.UserData.ADAPTIVE`, and since `hw.Parameter.fromStruct` assigns
  `UserData` WHOLESALE a phase loaded mid-training carries that snapshot
  away — so the pre-rename `STAIRCASE` key is read as an equal alternative
  (same content, older release), and a snapshot gone entirely logs and leaves
  `isRandom` alone rather than throwing, which would abort the teardown and
  strand the parameter with randomization suspended. Standing proof
  `tmp/smoke_test_adaptive_training.m`
  (documentation/gui/AdaptiveTraining.md)
- **gui.ParameterDebugger**: the other window on RunExpt's Help menu (Ctrl+E) — every
  hw.Parameter a protocol defines, in one table, readable and writable by hand. It
  **never polls**: a read happens only on a double-click, Read Selected, or Read All
  (F5), which is what makes it safe to leave open beside a running experiment;
  `gui.components.Parameter_Monitor` is the polling display when you want one. Colour on the
  Value cell IS the read report — green read, blue written-and-confirmed, amber
  written-but-reads-back-different (clamping, an `Expression`, a coarse device — not
  an error), red threw, grey unreadable, uncoloured never asked. Read All skips
  write-only parameters (`get.Value` logs a critical record and returns NaN for them)
  and `Buffer`/`Coefficient Buffer` (megabytes off the device) — naming one always
  reads it. Typed values go through `str2num` behind a numeric-literal regexp, because
  this window points at live hardware and a cell that could `eval` anything would be a
  trap. Every write is followed by a read-back, since on a real backend that is the
  only proof it landed. Sources come from `CONFIG(i).PROTOCOL.Interfaces`, not
  RUNTIME, so it works before a run; `(offline)` on a timestamp means the backend was
  never asked. The Find box filters **as you type** (`ValueChanging`, not on Enter),
  which is affordable precisely because filtering touches only handles already in
  memory; a Regex tick makes it a pattern, and a half-typed one (`Freq[`) leaves the
  list alone rather than emptying it, since MATLAB's `regexp` accepts those silently
  and only `patternIncomplete_` notices. A filter change CARRIES the read report over
  (matched on the parameter handle — same object, same evidence) while a rebuild still
  starts clean, and Esc clears the box before it closes the window. Sorting and column
  rearranging are on: safe only because every callback uses the DATA index uitable
  reports (`Selection`, `evt.Indices`, `InteractionInformation.Row`), never the
  `Display*` one a header click reorders (documentation/gui/gui_ParameterDebugger.md)
- **gui.ParameterTracker**: the live plot the debugger opens with Track Selected
  (Ctrl+T) — scalar parameters against seconds since tracking started, one colour
  each. It is where the polling the debugger refuses to do actually lives: its own
  window, its own timer, an operator-set rate (0.1-20 Hz, default 5), and a Pause
  button, so bus traffic is something visibly turned on. Samples are stamped with
  the clock rather than the sample index, so a period the timer misses widens a gap
  instead of drifting the time axis; a failed or non-scalar read is NaN and is logged
  once per parameter (again only if the message changes), or a disconnected rig writes
  five records a second. A parameter added mid-run gets NaN for what it missed rather
  than invented history, and removing one takes its samples with it
  (documentation/gui/gui_ParameterTracker.md)
- **gui.MetricsExplorer**: one signal-detection metric drawn over the whole
  hit-rate/false-alarm plane (RunExpt's View menu, Ctrl+M) — d', c, c', ln beta,
  A', B'' and the balanced proportion correct, with contours, a readout of every
  metric at the point clicked, and the selected one explained in words beside the
  map. It **computes nothing of its own**: every surface and every readout is
  `psychophysics.Metrics`, so it is a picture OF the arithmetic a session runs
  rather than a second implementation that could drift, and adding a metric is a
  `catalog` entry naming a Metrics method — there is no formula in the class.
  Four decisions a reader would otherwise re-derive: the CORRECTION for rates of
  0 and 1 is a control rather than a default, because the interesting part of
  this plane is its edges and z(0)/z(1) are infinite — and the three metrics
  defined at 0 and 1 (`aprime`, `bprimeprime`, `percentCorrect`) grey those
  controls out and say why, rather than leaving a setting on screen the picture
  is ignoring (the same split `fromCounts` makes internally); colour limits are
  SYMMETRIC about the metric's neutral value so white always means chance or no
  bias, only the half-width is settable, and a scale that clips says so with
  `<=`/`>=` on the end ticks, since a saturated colour that does not admit it
  reads as a measured value; infinities are LEFT infinite (they saturate, which
  is what they mean) and dropped only from the contour input, where a crossing
  at infinity is meaningless; and the heavy black line is the metric's neutral
  LEVEL, which is why `ln beta` shows two branches — it is c*d', so it vanishes
  both at no bias and at chance. No runtime, no hardware, no listeners, so it is
  safe beside a running session. Catalog entries cite by KEY into one
  `citations` table (DOI written once; a bad key fails at catalog build), shown
  under the explanation as `uihyperlink`s to `doi.org` because a `uitextarea`
  cannot hold a link; a work with no DOI (Green & Swets) is listed unlinked.
  The Help menu and the panel's foot open the wiki page (`WIKI_URL`,
  Metrics-Explorer). Standing proof
  `tmp/smoke_test_metrics_explorer.m`, which cross-checks every surface against
  `psychophysics.Metrics` and every readout against `Metrics.fromCounts`
  (documentation/gui/gui_MetricsExplorer.md)
- Diagnostics: SelfTest (window for epsych.SelfTest; opened from RunExpt's Help menu)
- Parameter control: Parameter_Control, Parameter_Monitor, Parameter_Update.
  `Parameter_Control` seats its widget ONCE at construction and then waits for a
  `PostSet`, so whatever it seats from is what it shows until the parameter is
  written. `initialWidgetValue_` clamps that seed into the field's own `Limits`:
  a stored value outside the parameter's bounds is not a corrupt file but a
  routine one — `hw.Parameter` clamps on write and not on read, so a backend
  read-back, a protocol saved while a device reported 0, or a `Min`/`Max` edited
  after the value was set all produce one (`cl_AppetitiveDetection`'s `StimDelay`
  ships `Value = 0` with `Min = 400`). `uieditfield` rejects it outright, and one
  such parameter used to abort the whole `build`, taking every control after it.
  Only the WIDGET is clamped; the parameter is left alone.
  A STAGED (non-autoCommit) edit outranks an outside write that RE-ASSERTS the
  bound value it was made against (`PendingBase_`, recorded in `value_changed`),
  because `dispatchNextTrial` re-writes every per-trial parameter at each
  boundary. Without that, the first boundary replaced the edit with the old
  value under a still-green Update button, and the click committed the OLD value.
  A write that CHANGES the parameter (phase load, linked parameter) supersedes the
  edit instead — widget follows, flag clears, logged — or the stale edit would hide
  the phase's value and a later Update would write it back over it.
  That is why `Parameter_Update` clears the flag BEFORE writing (so its own write
  shows the clamped read-back that goes into the trial table), and why its failure
  path re-marks the edit through `value_changed`: `Value` is `AbortSet`, so
  assigning the value the widget already shows is skipped
  (`tmp/smoke_test_pending_edit_survives_dispatch.m`). Both commit paths (Update
  button, autoCommit with a `Runtime`) then call `Runtime.holdCommittedValues`,
  which — ONLY while `RECOMPILE_REQUESTED` is set — brings each committed
  single-level parameter's `Values` up to the value (`effectiveDesignValue`, the
  excluded-phase-load rule). A phase load's recompile rebuilds every column from
  `Values`, so a commit made between the load and the next boundary was
  otherwise lost after one trial; with nothing pending `Values` stays the
  protocol's design, keeping one session's edits out of the next Run's compile.
  Enable is the AND of TWO INDEPENDENT GATES kept in separate fields: the
  interface `mode` (dead while the hardware is idle) and a dependency gate
  set by `EnabledBy=`/`DisabledBy=` (a governing checkbox), or by hand with
  `setEnabled`. They must stay apart, or ungating a control would light it up
  over an idle rig and starting the rig would light up a gated one. Gating
  covers `widgets()` AND `h_label` (a `range` owns two entry fields, and a
  greyed field beside a black label reads as an oversight) and re-applies
  from `runPostUpdateFcn` — which is shared by the operator and external-write
  paths, so a phase load moves the greying with it — rather than from
  `PostUpdateFcn`, a single slot a paradigm may already be using.
  `cl_AppetitiveDetection_BehaviorGUI` predates this and still greys three
  control groups by hand.
  **`ModifierActions`** gives one button a second job — a normal reward and a
  large one, a trigger and a line purge — armed while a declared modifier
  chord is held, so a cramped layout needs one slot rather than two
  (`addButton(..., ModifierActions={'ctrl', @fcn, 'Large Reward'})`, or
  `addModifierAction` after the fact; the callback shape is
  `fcn(control,event,parameter)`, matching `PreUpdateFcn`). The armed button
  REPAINTS itself, which is the point rather than decoration: the whole risk
  is a button doing what its label does not say. Chords match by EXACT set
  equality, not `modifiersDown`'s subset test — with `ctrl` and `ctrl+shift`
  both declared, a subset test makes the longer one match both and the winner
  falls out of declaration order — through
  `gui.KeyBindings.normalizeModifiers`, a second canonicalizer because
  `normalize` refuses the modifier-only input a HELD gesture is named by (the
  two cover disjoint inputs over one alias table, so a mac's `command` cannot
  drift from a paradigm's `ctrl`). Four things a reader would otherwise
  re-derive: the armed action REPLACES the normal trigger or commit, and a
  toggle's widget is put back first, since a `uistatebutton` has already
  flipped its `Value` by the time the callback runs; the arm is re-checked
  from the live modifier set INSIDE the click, so a stale state or a script
  fails closed, and a greyed control never arms at all (the same AND of
  dependency gate and interface mode the widget's enable is, which is what
  covers a review); the pre-arm appearance is CACHED and restored verbatim
  rather than recomputed, because the obvious repaint goes through
  `getBoundValue` — a device round trip per keystroke that
  `hw.Parameter.get.Value` rethrows from; and every alternate press IS written
  to `RUNTIME.NOTES` although an ordinary `addButton` press is not, the
  action being invisible in the trial record and different from the label
  (the note reaches a store through an injected `Host`, never a `Runtime` —
  injecting one here would put this variant's self-clearing toggles into the
  trial table). Code only: it carries function handles, so it is no
  `gui.ComponentSpecOption` and stays off the `gui.BehaviorBuilder` palette.
  Standing proof `tmp/smoke_test_modifier_buttons.m`
  (documentation/gui/Parameter_Control.md)
- Utilities: ElapsedTrialTimer

#### obj/+teensy/ – Teensy Trial Programs
Design-time tooling that turns an operant paradigm into a state table the Teensy executes, so
the contingency lives in a file rather than in firmware. No dependency on the GUI layer, which
is what makes the whole feature testable headlessly.
- **teensy.Program**: the document — channels, variables, states, timers, counters. Handle class;
  renames cascade through every reference, including nested condition operands.
- **teensy.Channel / State / Transition / Condition / Action / Variable / BoardProfile**: value
  classes. Value semantics make toStruct/fromStruct an exact round trip, which is what makes the
  designer's undo exact.
- **teensy.Compiler**: emits the wire records documented in
  documentation/hw/hw_Teensy_Program_Protocol.md, and checks the program against the firmware's
  fixed array sizes.
- **teensy.Simulator**: reference implementation of the firmware's execution semantics. Powers
  the designer's test bench, the headless tests, and tells the firmware author what to build.
- **teensy.Templates**: ready-made paradigms (Go/No-Go, 2AFC, fixed ratio, shaping, passive).
- **teensy.TrialDesigner**: the GUI (documentation/teensy/teensy_TrialDesigner_UserGuide.md).

Any numeric field may hold a literal or an "@Name" reference to a teensy.Variable; a reference
compiles to a constant-table index, which is how a protocol varies a duration per trial without
re-uploading the state table.

#### obj/+psychophysics/ – Online & Offline Analysis
- **psychophysics.Metrics**: the signal-detection formulas, with no state — d',
  criterion, relative criterion, ln β, A', B'', proportion correct, and the
  z-transform under them. Static only and not constructible; it never touches
  `epsych.BitMask`, `DATA`, or `RUNTIME`, so it is testable with four integers,
  and **classification deliberately stays with `Psych`** — turning response codes
  into counts needs the trial window, the exclusion mask, and an aborts policy,
  which are properties of a session rather than arithmetic. `fromCounts` is the
  seam. Three things a reader would otherwise re-derive: `z` is built on
  `norminv` (and `zinv` on `normcdf`), so the normal-distribution arithmetic is
  the toolbox's rather than this repository's — reversed on 2026-09-11 from an
  `erfcinv` expansion guarded by a source scan, which is gone; the correction for rates of 0 and 1 is
  **named at every call** — `"none"`, `"clamp"` (default `[0.01 0.99]`),
  `"halfcell"`, `"loglinear"` — and the two trial-count dependent modes **error**
  rather than falling back to a clamp, since a silent fallback is exactly how the
  toolbox came to have three correction defaults nobody chose; and NaN propagates
  instead of becoming a bound, because MATLAB's `min`/`max` drop NaN, so the
  obvious `max(min(p,hi),lo)` turned "no catch trials" into "99% false alarms"
  (three call sites carried a workaround for that and a fourth did not). The
  method is `z`, never `norminv`: an unqualified `norminv(p)` inside a classdef
  resolves to the toolbox function rather than to the static, which is the only
  reason the `Detection.norminv` it replaced ever worked. Aborts are the one
  judgement call in the denominators, and `rateDenominator` is the single place
  it lives: **excluded by default** (an abort is a lapse of engagement, not a
  wrong answer), with an `IncludeAborts` option on `fromCounts`,
  `SessionMetrics`, and `Detection` — `gui.components.SlidingWindowPerformancePlot`
  follows its analysis object. Before 2026-08-19 the toolbox disagreed with
  itself here: `SessionMetrics` excluded aborts while `Detection.Hit_Rate`, the
  sliding-window plot, and the offline examples divided by EVERY trial at a
  stimulus value, so one session gave two different d'. `gui.Helper.dprime2AFC`/
  `criterion`/`percent_correct` are forwarders kept because they are public API
  and an inherited mixin; Detection's own `d_prime`/`bias`/`a_prime`/`norminv`
  forwarders went with its re-base on Psych (2026-11-17)
  (see documentation/psychophysics/psychophysics_Metrics.md)
- **psychophysics.Psych** (abstract): Base for all analysis. Since 2026-10-07 an
  OFFLINE (DATA-sourced) object broadcasts `Events.NewData` on `refresh`, on an
  `ExcludedTrials` change and on `setData` exactly as an online one does on a
  trial (the payload's `Subject`/`BoxID` are empty), so a History table or a
  pop-out over a saved session follows it; `setData` is the one door through
  which an offline object's trials change, and is refused on a runtime-bound one
  (proof `tmp/smoke_test_psych_offline_fixes.m`). Three base fixes made with the
  Detection re-base (2026-11-17), proved by `tmp/smoke_test_detection.m`: `Events`
  is made in the CONSTRUCTOR — as a property default it was built once per
  class, so every analysis in the session shared one hub and each one's NewData
  fired every other's listeners; `responseCodes` and the TrialType reader go
  through `perTrialNumeric_`, one value per trial with a fill where a trial
  recorded none, because `[DATA.(f)]` drops an empty value and slid every later
  outcome onto the wrong trial (a TrialType field empty on EVERY trial still
  falls back to the bits); and an online `refresh` over a multi-box runtime
  builds its payload from the object's own DATA, since `epsych.TrialsData`
  takes one TRIALS entry and threw on the array
- **psychophysics.Detection**: yes/no detection grouped by stimulus value, a
  `Psych` subclass since 2026-11-17 (it stood alone before, which is where most
  of its defects came from — documentation/psychophysics/psychophysics_Detection.md
  lists them). Stimulus trials are grouped by the value they recorded for
  `Parameter`; every catch trial goes into ONE pool whatever value it recorded;
  each value gets hit rate and, against the pooled false-alarm rate, d'/A'/c/B''
  from `Metrics.fromCounts` (a row of per-value counts broadcast against the
  catch counts), so one stimulus value agrees exactly with `SessionMetrics`.
  `Results` (Values, per-value `N`, pooled `Catch`, `Rate`, the four indices,
  `NumNoValue`, `TrialIndex`, `Message`) is recomputed on every change;
  `metric(name)` is a row over Values for plotting; `windowed(w)` is every metric
  as a curve over trials from running sums (cumulative or sliding) — the whole
  of what `gui.components.SlidingWindowPerformancePlot` draws, so it redraws the
  whole curve rather than appending a point per event; `candidateParameters()`
  is what `gui.components.PsychPlot`'s abscissa picker offers. Things a reader
  would otherwise re-derive: READING NEVER WRITES — the old getters set
  `targetTrialType` as a side effect, so a PsychPlot sharing the object with a
  sliding-window plot read values over one set of trials and rates over
  another; every setting (Parameter, Stimulus/CatchTrialType — caught by a
  PostSet listener because the base declares them — TrialWindow,
  ExcludedTrials, IncludeAborts, CorrectionMode, infCorrection) recomputes and
  broadcasts once; a DATA field NAME is a valid Parameter online too
  (`normalizeParameter_` override; the base refuses it because a Staircase needs
  the hw.Parameter); `BoxID` filters NewData on a multi-box rig (empty follows
  every box, the ParameterScatter convention) and an online object seeds from
  `RUNTIME.TRIALS` at construction, so a pop-out or a second analysis is not
  empty until the next trial; History rows stay pastel (`ROW_COLORS` into
  `BitColors`). The plot components declare `psychTypes` so a Staircase GUI
  skips them, and BehaviorBuilder's rows and emitted guards ask for a Detection.
  **A'** is the nonparametric sensitivity index (Grier 1971): chance 0.5,
  defined at rates of 0 and 1, so it takes the observed rates under every
  `CorrectionMode` — correcting them would only bias it toward chance.
  Exposed as `Results.APrime` (per value), `SessionMetrics.Results.APrime`, and
  the `APrime` plot type on PsychPlot and SlidingWindowPerformancePlot
  (documentation/psychophysics/psychophysics_APrime.md). Standing proof
  `tmp/smoke_test_detection.m`
- **psychophysics.NAFC**: N-alternative forced choice — choice functions, proportion
  correct vs a 1/N chance level, confusion matrix, choice bias — with customizable,
  self-refreshing plotting (three PlotTypes, right-click switchable, gui.PopOut).
  Choices come from Choice_* bits or a named DATA field, the correct alternative from
  TrialType (field or bits); embedded live in examples/two_afc.
  It also **defines the forced-choice bit encoding**, which is not the detection
  one: every alternative is a response, so no outcome name may carry the side.
  `Choice_k` is the only bit saying which alternative was chosen and is set on
  exactly the answered trials; `Hit` means that choice was correct and `Miss`
  means the subject chose and chose wrong; `Abort` is a response that arrived
  BEFORE the response window; and a trial with no response carries no outcome
  bit at all — **Undefined**, whose absence is what distinguishes it from Miss.
  `CorrectReject`/`FalseAlarm` name what a subject does when there is nothing to
  respond to and are never set in an N-AFC; `Reward`/`Punish` are the paradigm's
  contingency rather than scoring, and may be omitted. `TrialType_k` is the
  trial's CATEGORY (stimulus, catch, remind, ...) — the bit fallback for the
  correct alternative works only where the category IS the correct alternative
  (examples/two_afc's left-target/right-target trials), which is why anything
  else must name a `CorrectField`. Three consequences a reader would otherwise
  re-derive: correctness is computed from choice vs correct alternative and
  **never** from the outcome bits, which is what lets NAFC score a rig that
  wrote only `Choice_*` (`teensy.Templates.twoAFC_`, whose condition language
  has no variable comparison, so the board cannot know); `NumAborted` counts the
  Abort bit while `NumNoResponse` counts the rest of the unanswered trials, so
  the two failure modes stay separable; and **psychophysics.SessionMetrics does
  not apply** — its hit/false-alarm/d'/criterion model assumes a stimulus/catch
  split a forced choice does not have, which is why TwoAFCBehaviorGUI has no
  gui.components.SessionPerformance panel
  (documentation/psychophysics/psychophysics_NAFC.md)
- **psychophysics.Staircase**: Reversal detection and threshold estimation, and —
  since 2026-09-10 — the OTHER threshold the same trials can give: `fitPsychometric`
  fits a psychometric function to them by maximum likelihood. The two are not
  redundant and should not be reconciled: `Results.Threshold` averages the last N
  reversals and so converges on whatever proportion the STEP RULE targets (a
  symmetric 2-down-1-up settles near 70.7%, not 50%), while the fit uses every
  scored trial at every level visited and reports the function's own location
  parameter plus the level at a criterion the caller names. The estimator
  (`fitProportions`) is a pure static over counts and the function it fits
  (`psychometricFunction`/`psychometricLevel`) another, so both are testable with
  no DATA, no runtime and no figure; `psychometricCounts` is the seam that turns
  a session into `(levels, numYes, numTotal)` (and the catch-trial false-alarm
  rate) — Hit is a yes, Miss a no, an abort neither
  (`Metrics.rateDenominator`'s convention), a code carrying both counted in
  `NumUnscored` rather than resolved — and `fitPsychometric` fits what it
  returns, as behavior_analysis's `behavior.fit.Psignifit` does with psignifit. Shapes and parameterization are
  `psychophysics.BestPEST`'s exactly, so a threshold from either is comparable,
  and the arithmetic is the Statistics Toolbox's throughout (`normcdf`,
  `norminv`, `chi2cdf`, `binornd`, `prctile`, with `fminsearch` optimizing). What a reader would otherwise
  re-derive: the result is RETURNED and never written onto `Results`, since a fit
  stored beside live trials is a stale number waiting to be read; a dataset that
  cannot support a fit gets `Converged`/`Identifiable` false and a `Message`
  rather than a plausible number, and the tests behind that are EXACT statements
  about the data (fewer than two distinct levels, every scored trial the same
  outcome, and complete separation — every "no" level below every "yes" — where
  the slope is unbounded and whatever the optimizer stopped at is an artifact of
  its iteration cap) rather than tolerances on the estimate; `ThresholdCriterion`
  is read BETWEEN THE ASYMPTOTES by default, which is the only reading that is
  always reachable and that makes 0.5 mean alpha whatever gamma is, with
  `CriterionScale="absolute"` for "the 70.7% level" and a deliberate NaN when
  that proportion lies outside them (a 2AFC absolute 0.5 is not a midpoint, it is
  unreachable); the `MinResponseRange` flag names `Direction` when the data run
  the other way, turning a flat non-result into a signpost; a seeded bootstrap
  leaves the global random stream exactly as it found it, since a trial selector
  may be drawing from it — `binornd` takes no `RandStream`, as no Statistics
  Toolbox generator does, so the state is saved, seeded, and put back through an
  `onCleanup` rather than held privately; and no Hessian standard error is
  offered at all, because adaptive
  sampling breaks exactly its assumptions — the same reason the slope from a
  staircase is documented as biased upward and the deviance p-value as
  untrustworthy at one trial per level. Standing proof
  `tmp/smoke_test_staircase_fit.m`, whose group 9 parses both `arguments` blocks
  because MATLAB cannot inherit one and `fitPsychometric` must repeat
  `fitProportions`' 16 forwarded declarations
  (see documentation/psychophysics/psychophysics_StaircaseFit.md).
  Since 2026-09-11 it also corrects a WEIGHTED (asymmetric-step, Kaernbach)
  staircase — which `cl_AppetitiveStimDetect` runs whenever `Depth_StepOnHit` and
  `Depth_StepOnMiss` differ in magnitude — whose reversal mean is biased toward
  the tail of the psychometric function: `weightedThreshold` (seam) over
  `correctedReversalMean` (pure static) returns Hoover's (2025) balanced mean plus
  (δ₋ − δ₊)/4, with `StepDown`/`StepUp`/`StepRatio`/`TargetProbability` named for
  the paper's δ₋/δ₊/r/ψ. What a reader would otherwise re-derive: steps are SIGNED
  and named by the response that preceded them, and written that way the
  correction is `-(stepAfterYes + stepAfterNo)/4` whichever way the parameter runs
  — mirroring the axis flips steps and correction together — so there is
  deliberately no Direction option, and ascending/descending are read in raw units
  with `StaircaseDirection`'s plot flip undone; balance is ENFORCED
  (`selectBalancedReversals_`: last N, then the most recent k of each direction)
  rather than assumed from alternation, because on a ψ = 0.75 track the peaks and
  troughs alone sit near p = 0.86 and 0.60, so one surplus reversal costs about
  what the correction removes; steps are stated, read from a NAMED per-trial DATA
  field (never auto-detected — guessing a column is how you read the wrong one;
  `ep_TimerFcn_RunTime` already saves the two step parameters, and a field is the
  only way to see an operator's mid-session `autoCommit` edit), or inferred as the
  MODE of the non-zero steps, so a clamp at `Min`/`Max` cannot drag it; both read
  only the steps behind the reversals used, which is what makes a coarse-then-fine
  track report the fine steps; inconsistent steps are FLAGGED (`StepConsistency`,
  `StepsConsistent`, `Message`) and never refused, refusals being reserved for an
  impossible number (zero/same-signed step, no reversals, one direction, no way to
  find a step); `ExpectedTarget` is an assertion that never moves the threshold,
  there to catch a ratio wired backwards (0.25 for 0.75). The opt-in
  `ApplyWeightedCorrection` (default false, recomputing as it is set like every
  Staircase analysis setting) makes `Results.Threshold` the corrected value and `NaN` —
  never the uncorrected mean — while it cannot be computed; it SKIPS the legacy
  threshold rather than overwriting it (else `GeometricMean` logs "threshold not
  shown" beside a shown one), and its five properties are in `createPopOut_`'s
  copy list or a pop-out would show the uncorrected number beside a corrected
  plot. The plot's right-click **Apply Weighted Correction** toggles it (and
  persists), and since 2026-10-07 the flag corrects the SLIDING-BLOCK
  thresholds too — each block by the steps behind its own reversals, via
  `weightedThreshold(LastReversal=)` — so the title's min/median/max, the
  sliding line, and the sliding-threshold distribution never sit uncorrected
  beside a corrected threshold; those blocks are memoized on an unchanged
  input prefix (a block reads nothing past the next reversal's trial), or a
  300-trial session paid ~60 ms a trial. The display keys on
  `~isempty(Results.Weighted)`, not the flag, which can be set before a
  refresh. Not for mAFC with few alternatives, lapse rates above 1/10, asymmetric
  PFs (Weibull), or `gui.AdaptiveTraining`'s warped-space ladders. Too little
  data is always a refusal naming its cause, never a throw — the minimum is one
  ascending and one descending reversal (four stimulus trials) — and the
  "why none were selected" sentence lives in `selectBalancedReversals_` alone so
  every path says the same thing; under the flag an empty session still gets a
  `Results.Weighted` struct, and a refusal leaves `ThresholdStd` NaN too. The
  seam pairs reversals with `Results.StimulusTrialIdx`, not a fresh mask, so a
  `StimulusTrialType` changed without `refresh_history()` reads the trials its
  reversals came from. `stimulusValues` reads an EMPTY tracked value as NaN
  (`stimulusValuesPerTrial_`): `[DATA.(f)]` silently drops that trial, sliding
  every later level onto the wrong trial and throwing from the constructor and
  the NewData listener; a missing response code reads as 0 (unscored) since
  `Psych.responseCodes` went per-trial (2026-11-17), so that trial moves
  neither step and every later code stays on its own trial — it used to be
  refused for inference, because the same slide misattributed every later
  step. Standing
  proof `tmp/smoke_test_weighted_staircase.m`, whose Monte Carlo moves ψ = 0.75
  from p = 0.794 to 0.759 and whose group 11 is every short, empty and
  malformed session (see documentation/psychophysics/psychophysics_WeightedStaircase.md).
  Since 2026-10-07 every Staircase ANALYSIS setting recomputes as it is set
  (`refresh_history` remains for `StimulusTrialType`/`CatchTrialType` and a DATA
  field edited in place); `Plot` restores the remembered analysis menu choices —
  reversal count, formula, weighted correction — only for a RUNTIME-sourced
  staircase, never over an offline caller's settings, which are the record of
  the analysis (display choices are restored for both); and `Subject`/`BoxID`/
  `Unit` label an offline plot, whose title and y axis used to read only the
  runtime and the `hw.Parameter` (proof `tmp/smoke_test_psych_offline_fixes.m`)
- **psychophysics.BestPEST**, **psychophysics.MLP**: Threshold-seeking algorithms
- **psychophysics.SessionMetrics**: Session-level counts, rates, d', A' and criterion over a
  `psychophysics.TrialWindow` (all trials, last N, first N, or an explicit range). The
  computation behind `gui.components.SessionPerformance`; also usable headlessly and offline
  (documentation/psychophysics/psychophysics_SessionMetrics.md)

#### runtime/ – Execution Callbacks & Services
- **runtime/timerfcns/**: Timer lifecycle (Start, RunTime, Stop, Error)
- **runtime/savefcns/**: Data persistence
- **runtime/guis/**: Base GUI classes

#### TDTfun/ – Low-Level TDT Integration
- RPco.x connection (TDTRP) and RPvds tag reading (ReadRPvdsTags)
- Synapse SDK (SynapseAPI/)

#### obj/granary – Logging (GIT SUBMODULE)
The machinery behind vprintf; almost nothing should call it directly.
Separate repository: [dstolz/granary](https://github.com/dstolz/granary), pinned
here at `obj/granary`. Edits there belong to that repo; bumping the pointer here
is a separate, deliberate commit, exactly as for `obj/stimgen`. It is a hard
dependency: vprintf is a thin facade over `granary.printf`, so nothing in the
toolbox can log without it. A checked-out submodule is already on the path by
the time `epsych_startup`'s `setup_granary` runs, since `genpath` took
`obj/granary` with the rest of the tree; the search that follows is the fallback
for a clone made without `--recurse-submodules` and for a **git worktree**,
which `git worktree add` leaves unpopulated — `getpref('EPsych','GranaryPath')`,
else `obj/granary`, else a sibling of the checkout, else a sibling one level up.
Failing all of those it asserts, naming `git submodule update --init
--recursive`, rather than letting "Undefined variable granary" surface from
whichever call site logged first. Three settings are applied there
and nowhere else: `LogRoot` = the checkout (so `.error_logs` stays where EPsych
has always written), `FacadeFiles` = `{'vprintf.m','LogBridge.m'}` (see
`granary.callerFrame` below), and **`PrefGroup` = `'eplog'`, deliberately not
the package default** — that preference predates the extraction and renaming
the group would silently orphan every rig's configured Error Log Path.
Ask `granary.config().PrefGroup` rather than spelling `'eplog'` at a new call site.
- **granary.isEnabled**: the verbosity gate, and the only interpreter of GVerbosity
  (console) and GLogVerbosity (error log, default Inf = log everything). It answers
  per destination — `isEnabled(level,'console'|'log'|'any')` — because the two are
  decoupled: a quiet command window no longer costs the record of what happened
- **granary.Logger**: session singleton; builds one record per message and dispatches
  to its sinks. `instance()`, `emit`, `flush`, `addSink`, `LogFile`
- **granary.sink.Console / TextFile / JsonLines**: destinations. Each applies its own
  level in `accepts(rec)` — the logger's gate only asks whether ANY destination
  wants the record. FileSink owns the daily .error_logs file — rotation, flush,
  handle recovery, failure latching
- **granary.format / formatException**: message text policy; an exception (or a
  lasterror/timer-event struct) becomes ONE record at the catch site
- **granary.callerFrame**: attributes a record to the code that logged it, by skipping
  the package's own frames plus every filename in `granary.config`'s `FacadeFiles`.
  Any new wrapper in the call chain must be added to that list — set in
  `epsych_startup`, not in the package — or it silently claims every message
  routed through it, at one fixed line number
Nothing in the package throws: EPsych logs from inside catch blocks.
stimgen reaches this package through `stimbridge.LogBridge`, not by calling `vprintf`.
See documentation/granary/granary_Logging.md for the seam, and the granary
repository's own README for the package. Its standing proofs are split to match:
`obj/granary/tests/smoke_test_logging.m` covers the package,
`tmp/smoke_test_granary_integration.m` here covers the wiring.

#### helpers/ – Shared Utilities
- **vprintf.m**: Verbosity-gated printing and logging; a façade over `granary.printf`
- **visenabled.m**: The gate alone, for guarding expensive log arguments
- **EPsychInfo**: Version and git metadata
- **Trial sequence generators**: randGellerman, RandomTrialSequence, FellowsSeq
- **GUI helpers**: findFigure

### Event System & Runtime Communication

The epsych.EventHub event broadcaster is the primary communication channel:
- **NewData**: Fired when a trial completes; listeners update results
- **NewTrial**: Fired when a new trial begins
- **ModeChange**: Fired when session mode changes

Subscribers (e.g., psychophysics.Psych subclasses, gui.components.OnlinePlot) listen to these events and update state.

### The Trial Boundary & Runtime Performance

Everything at runtime shares ONE MATLAB thread, and what MATLAB controls is the
**trial boundary**: the time from one trial ending to the `NewTrial` pulse of
the next, which the subject waits through. In `ep_TimerFcn_RunTime` that is
sweep (`Runtime.trialRecord`) → journal → `selector.onComplete` →
`notify('NewData')` → optional recompile → `selectNext` →
`Runtime.dispatchNextTrial` (ResetTrig pulse, parameter writes, NewTrial
pulse, deferred display work, `notify('NewTrial')`). The 2026-11 review
(plans/runtime-performance-review.md) and the settings it led to are in
documentation/overviews/Runtime_Performance.md. What a reader would otherwise
re-derive:

- **Measure from inside a timer callback.** Code in a timer callback is never
  interrupted by another timer, not even at a `pause` or `drawnow`; top-level
  code is interrupted between statements. `tmp/bench_trial_boundary.m` drives
  the real loop from a singleShot timer for that reason, against
  `tmp/CountingProbeInterface.m`, which COUNTS device calls so the answer does
  not depend on the machine. `epsych.TickStats` (preference
  `EPsych/TickStats`) times the phases of a real session and reports at Stop.
- **A real session is measured by `tmp/bench_rig_preview.m`**: a Preview of
  one roster subject through `epsych.RunExpt` on the rig's own hardware, with
  `tmp/RigPreviewSubject.m` as the animal and `tmp/bench_rig_report.m` reading
  the result. `tmp/bench_rig_tick.m` wraps the RunTime function to stamp tick
  starts, which is the only way to see graphics holding the thread AFTER a
  boundary's callback has returned. Three things it rests on: in the
  appetitive platform circuit the response is LEAVING THE PLATFORM
  (`ManualTrigger` to 0 during `RespWindow`), not the trough — a held platform
  spoof scores a Miss, and a correct reject completes only at `SpoofTrough`;
  `RUNTIME.P` holds no trigger parameters, so it resolves them as
  `gui.BehaviorGUI` does (`all_parameters(includeTriggers=true)`); and it
  swaps the saving function for `ep_SaveDataFcn`, because a lab's own
  (`cl_SaveDataFcn`) has no Preview guard and writes into the animal's data
  folder. It fires the real pellet dispenser. On the rig in 2026-11 most
  boundaries cost the subject ~83 ms (390 ms before the review's changes)
  with nothing growing over 250 trials, and one in five ran 5-7x slower in
  every phase at once — before and after those changes, cause not found
  (documentation/overviews/Runtime_Performance.md, "A whole session").
- **No `pause` or `drawnow` inside the boundary.** It does not let other
  timers in, but it renders every pending graphics update there (24 ms
  measured for one table change). Triggers hold their pulse with
  `hw.Interface.holdPulse`, a busy wait; the benchmark counts yields through
  `tmp/.yieldspy`, whose folder name is dotted so `epsych_startup`'s
  `genpath` never puts shadows of `pause`/`drawnow` on a session's path.
- **The device is fast; MATLAB is what a call costs.** On an RZ6 over GB a raw
  RPcoX call is 20-40 us while `P.Value` was 362 us, most of it connection
  probes. `hw.Interface.ioReady` is the hot-path connection check (concrete,
  default `IsConnected`); `hw.TDT_RPcox` answers it from a 0.25 s cache that
  `dropLink_` clears on everything that can change the answer, and both TDT
  backends cache `mode` for 0.1 s. `IsConnected` stays live.
- **`hw.Parameter.hostValue`** is what `set.Value` last stored, with no device
  I/O. Use it to ask "did the host change this?" (a control deciding whether
  to refresh, a trace record), never "what does the device hold?": a float32
  tag, an integer tag and a pump's four digits all hold something else.
  `gui.components.Parameter_Control` uses it only to skip the read-back for a
  write that changed nothing.
- **`hw.Interface.InDispatch`** is true from the ResetTrig pulse to the end of
  the NewTrial pulse. Backends leave their per-write success record out while
  it is set, because `dispatchNextTrial` writes ONE trace record for the
  trial; with the log taking every level by default there were two records
  per parameter per trial.
- **`hw.ReadPlan`** reads a parameter list with one `get_parameter(array)` per
  interface and returns exactly what `P(k).Value` returns. The trial-end
  sweep and `gui.components.Parameter_Monitor` use it; write-only, `StimType`
  and software parameters are served locally, and a backend that refuses an
  array (a signature error, never a read failure) is demoted for good.
- **An Expression reads only the siblings its text names** (a plain identifier
  scan in `hw.Parameter.resolveExpressionContext`). It still reads them from
  the DEVICE; using the host value would change what the expression sees
  wherever a value is coerced. **How the text resolved is kept**
  (`hw.Parameter.ExpressionPlan_`, from the resolver's fourth output): the
  rewriting gives the same answer every trial and was most of an Expression's
  cost, so `evaluateExpression_` rebuilds the context from the kept bindings
  and re-reads only the values. The plan is dropped the moment it stops
  describing the expression — different text, different sibling objects, a
  different number of parameters in scope, a bound parameter deleted — and a
  failed read falls back to the resolver. The earlier objection to caching
  (invalidation) is answered by checking identity at every use rather than
  trying to be told (`tmp/smoke_test_expression_plan.m`).
- **The first boundaries after MATLAB starts are slow because the code is
  new to MATLAB**, not to the session: 384/184/119/126 ms of wait at the
  first four on the rig, 167/82/76 in a second session of the same MATLAB.
  `epsych.warmUp` rehearses six boundaries of the real loop on an
  `hw.Software` protocol with a staircase and session metrics listening;
  `RunExpt.ExptDispatch` calls it at the first Run or Preview (about 2 s,
  preference `EPsych/WarmUp = false` to refuse). It deliberately stops
  there: `Displays=true` also builds and draws the standard displays in a
  hidden window, which is most of a first boundary's thread time but takes
  about 12 s — far more than it saves in front of a Run. A paradigm's own
  selector and GUI, and the backend, cannot be rehearsed without touching
  the session (`tmp/smoke_test_warmup.m`).
- **High process priority is set through .NET** (`RunExpt.raisePriority_`).
  The `wmic` command it replaced is gone from current Windows, and `dos()`
  hid the failure, so sessions had been running at Normal priority.
- **A per-trial `uitable` needs explicit column widths.** With the default
  `'auto'` every `Data` assignment makes MATLAB measure each column's cell
  text and resend the column model (`MWTableDataStore.setMinimumWidthCellContent`
  runs only for `'auto'`/`'fit'`). `gui.components.NextTrial` sets `'1x'`;
  `gui.components.History` sets WEIGHTS it measures itself (`fitColumns_`:
  characters per column, written only when a column needs more than it has,
  so a handful of times a session), because equal shares truncated the long
  columns in anything but a maximized window.
- **Deferred display work** (`epsych.EventHub.defer`/`deferFor`): a display
  hands its drawing to the hub, which runs it at once unless a trial boundary
  is open, and then right after the NewTrial pulse, before the NewTrial
  event. Opt-in per session (`EventHub.DeferralEnabled`, set by
  `gui.BehaviorGUI.deferDisplayWork` or preference `EPsych/DeferDisplays`).
  ANALYSIS IS NEVER DEFERRED: a Psych recomputes inside NewData, where the
  next trial's selection can depend on it. What changes when it is on is that
  a NewData listener reading a DISPLAY sees the previous trial's drawing.
- **`hw.Interface.SkipUnchangedStimulus`** (default on): a `StimType` is
  regenerated on every dispatch, but the upload is left out when the tag was
  last sent the same samples in single precision (278 ms per second of
  stimulus on the RZ6). The backend forgets what it sent on connect, the
  circuit reload in `resetSession`, a mode write, a refused write and any
  other write to the tag.
- **`hw.Interface.SkipUnchangedWrites`** (default OFF, preference
  `EPsych/SkipUnchangedWrites`): the trial loop's dispatch leaves out a write
  the device was read back holding since the trial ended. Evidence is
  recorded by the BACKEND for a value the device itself returned
  (`hw.Parameter.noteDeviceRead`) under `DeviceEpoch`, which
  `ep_TimerFcn_RunTime` bumps before its sweep so nothing older can excuse a
  write; `holdsValue` (concrete, default false) is the backend's judgement of
  equality and doubles as the capability query. Only
  `dispatchNextTrial(i, AllowSkip=true)` — the trial loop — may skip, so the
  first dispatch, a regenerated trial and every operator write are sent. It
  rests on nothing but the host changing a parameter between the trial-end
  read and the dispatch, which is why it is opt-in.
- **What a trial record holds** (`Runtime.RecordBuffers`,
  `RecordStimulusSettings`, both default to what was always recorded): a
  visible buffer tag is read whole into every record, and a readable
  `StimType` records the LIVE handle object — the same one in every trial, so
  an earlier record shows the stimulus as it is at save time, and 0.9 MB of
  journal per trial for a 1 s stimulus. The second setting records
  `stimgen.StimType.toStruct` instead. Both change a saved file, hence the
  defaults, and are applied at Run because every record of a session needs
  the same fields. They are the STUDY's settings, not the rig's: two
  SESSION_FIELDS on the roster membership (the `SESSION_FLAG_FIELDS`), set
  by two checkboxes on the project's Session Defaults tab, landed on
  `RunExpt.FUNCS` by `assignToSession` and handed to the runtime in
  `ExptDispatch`; `Info.RecordBuffers`/`Info.RecordStimulusSettings` record
  which a file was saved under. Stored tri-state as a double (1, 0, NaN =
  not stated; `epsych.SubjectRoster.sessionFlag`), and unlike every other
  session field in two ways: NaN means the BUILT-IN default at every commit
  (`sessionFlagValue`), never "leave the session as the last batch left
  it", so one study's choice of what a data file holds cannot ride into the
  next study's files — `assignToSession` writes both even with no project;
  and they are compared as what they MEAN, so stating the default and
  stating nothing agree in the mismatch check and the manager's Settings
  column (a template that came to state the default would otherwise turn
  every member stamped before it into a refusal over nothing). The dialog
  opens them on the stated value or the built-in, deliberately with no
  MRU. `sessionFlagValue`'s arguments block names the two fields as
  literals because a validator cannot reference a class constant. Standing
  proof `tmp/smoke_test_session_record_settings.m`.
- **The idle watchdog never fired on a multi-interface rig**:
  `get(heterogeneousArray,'mode')` returns a cell of `[]` and calls no
  getter. `RunExpt.hardwareIdle` keeps that as the default and makes stopping
  on idle hardware an explicit choice (`StopOnIdleHardware`). It is NOT
  rate-limited in RunExpt, because `hw.Bpod`'s `get.mode` is its per-tick
  byte pump; the TDT backends cache instead.
- **A display writes a graphics property only when the value changes**, and
  sets the matching `...Mode` to manual explicitly, since a skipped write no
  longer flips it (`gui.components.ParameterScatter.setIfChanged_`). And no
  `vprintf` per trial in a display or an analysis.

### Program State Machine

NOCONFIG -> CONFIGLOADED -> READY -> RUNNING -> POSTRUN -> STOP

ERROR is reachable from any state.

### Key Design Patterns

1. **Heterogeneous Hardware Abstraction**: All backends inherit from hw.Interface with common API
2. **Event-Driven Analysis**: GUIs subscribe to epsych.EventHub events rather than polling
3. **Roster-backed sessions**: the .esub subject roster is the persistent session configuration; a subject's membership carries everything a session needs (there is no .ecfg config file)
4. **Auto-Discovery**: Backends auto-discover modules/parameters on connect via setup_interface()
5. **Pluggable Trial Selection**: epsych.TrialSelector is abstract and customizable
6. **Parameter Expressions**: Parameters can reference other parameters (e.g., Param.Prop or Module.Param.Prop). On `String`/`StimType` parameters the result is a 1-based index into `Values` instead of the value itself — `hw.Parameter.expressionSelectsIndex` is the single predicate that decides which meaning applies. A non-empty Expression is re-evaluated by `set.Value` on every dispatch, overriding the assigned value — so constants must live in `Values`, never as an Expression: the ProtocolDesigner converts literal-constant entries to fixed Values on edit and on load (see documentation/design/ProtocolDesigner.md, "Constants are values, not expressions")

## Coding Conventions & Standards

### From .github/copilot-instructions.md

**MATLAB Syntax**
- Target MATLAB R2024b (baseline R2014b+)
- Use arguments syntax for functions with >2 parameters or when validation needed
- Do NOT use compiler directives (e.g., %#ok<AGROW>)

**Toolbox functions over hand-rolled equivalents**
- The toolboxes listed under Key Facts are licensed and available on the lab's
  machines. **Call the toolbox function** — `normcdf`, `norminv`, `binornd`,
  `prctile`, `chi2cdf`, `glmfit`, `fitdist` — rather than reimplementing it from
  a primitive such as `erfc`/`erfcinv` or open-coding a percentile. A MathWorks
  implementation is tested, documented, and maintained by someone else; a custom
  one is a correctness liability the lab owns forever.
- This is a standing preference, not a case-by-case judgement, and it REVERSED
  the older "no Statistics Toolbox" position on 2026-09-11. `Metrics.z` and
  `Metrics.zinv` are now `norminv` and `normcdf`; the source-scanning assertion
  in `tmp/smoke_test_metrics.m` that forbade those names inside `Metrics` is
  gone. Do not add new guards of that kind. `Metrics.z`/`zinv` keep their names
  rather than being deleted for `norminv`/`normcdf` at each call site, for a
  concrete reason: a static method named `norminv` would capture the
  unqualified call in its own body and recurse.
- The reverse still holds where a dependency is genuinely optional: nothing in a
  hot trial-loop path should acquire a licence it does not need, and
  `obj/stimgen` and `obj/granary` are released independently and must not gain
  toolbox dependencies through EPsych.

**Naming**
- PascalCase for components, interfaces, type aliases
- camelCase for variables, functions, methods
- Suffix private class members with underscore (_)
- ALL_CAPS for constants

**Messaging & Logging**
- Use vprintf(level, msg, ...) for all formatted messages instead of fprintf
  - Never add \n at end; each record is its own line and a trailing newline is stripped
  - Examples: vprintf(0,1, 'Error: %s', msg); vprintf(2, 'Debug info')
  - Level -1 logs only; 0 = critical; 1 = info; 2 = debug; 3 = verbose; 4 = trace
- Format policy: **with** values the message is a printf format string; **with no**
  values it is literal text. Pass runtime-built strings (ME.message, file paths,
  tool output) as the whole message so '%' and backslashes survive
- vprintf is a façade over `granary.printf` (the `obj/granary` submodule), which logs to .error_logs/
- The console and the log have separate levels: GVerbosity gates the command window,
  GLogVerbosity gates the file and defaults to Inf, so EVERY message is logged
- Never rebuild the log path by hand. `granary.Logger.instance().LogFile` names the
  current file; call `flush()` first if something is about to read or open it
- Guard only genuinely expensive log arguments with `visenabled(level)`; vprintf's
  own gate already makes a message no destination wants ~4 us. Note visenabled is
  true whenever the LOG wants the level, which by default is always

**Error Handling**
- Use try/catch sparingly, only for expected errors
- Do NOT check isprop or isfield before accessing properties/fields
- Log caught exceptions with: catch ME; vprintf(0,1,ME); end

**Commenting**
- Concise comments explaining *why*, not *what*
- Function syntax first, then description, parameters, return values
- Class comments include purpose, properties, methods, minimal usage examples
- Avoid redundant comments

### File Organization

Class files: One class per directory with @ prefix

```text
obj/+packagename/@ClassName/
  ClassName.m          % Constructor and main methods
  methodName.m         % Separate method files (optional)
```

Procedural functions: Loose .m files in appropriate subdirectories
Protocol files: .eprot (a MAT file holding a `protocol` struct)

## Common Development Tasks

### Adding a New Hardware Backend

1. Create obj/+hw/@YourBackend/YourBackend.m inheriting from hw.Interface
2. Implement: setup_interface(), close_interface(), connect(), get_parameter(), set_parameter(), trigger()
3. Implement dependent property IsConnected
4. Create hw.Module objects and populate with hw.Parameter objects
5. Implement static getCreationSpec() returning hw.InterfaceSpec
6. Test with epsych.Protocol.addInterface()

Reference: obj/+hw/@TDT_Synapse/, obj/+hw/@Software/

### Adding a New Stimulus Type

1. Create obj/stimgen/+stimgen/YourStimulus.m inheriting from stimgen.StimType
2. Implement: IsMultiObj, CalibrationType, Normalization properties
3. Implement update_signal() to generate raw waveform
4. Define user-facing properties (e.g., Frequency, Depth)
5. Base class handles gating, normalization, calibration automatically
6. Test via stimgen.StimPlayer GUI

Reference: obj/stimgen/+stimgen/Tone.m, obj/stimgen/+stimgen/Noise.m

### Adding a New Online Analysis Tool

1. Create obj/+psychophysics/YourAnalyzer.m inheriting from psychophysics.Psych
2. Implement update(varargin) to process trial data
3. In epsych.RunExpt, wire listener via Runtime.EVENTS.NewData event
4. Optional: Create GUI in obj/+gui/ to visualize results

Reference: obj/+psychophysics/@Detection/, obj/+gui/@OnlinePlot/

### Adding Experiment-Specific Behavior

1. Use paradigms/ directory as pattern for paradigm-specific code
2. Custom GUIs: subclass gui.BehaviorGUI (copy examples/customgui/ExampleBehaviorGUI.m); the base provides lifecycle, listeners, and teardown — the subclass only writes build(fig) and event hooks. For a starting point without hand-writing code, `gui.BehaviorBuilder` generates one from a protocol + drag-and-drop layout
3. Create custom save functions
4. Subscribe to epsych.EventHub events for trial and mode changes (BehaviorGUI subclasses get onNewTrial/onNewData/onModeChange hooks instead)
5. Example: Custom epsych.TrialSelector for closed-loop

Reference: examples/customgui/, runtime/guis/@ep_GenericGUI/, paradigms/cl_SaveDataFcn.m, obj/+epsych/@DefaultSubject/

## Where to Look When Making Changes

- **Startup or runtime flow**: obj/+epsych/@RunExpt/, obj/+epsych/@Runtime/, runtime/timerfcns/
- **Protocol loading or compilation**: obj/+epsych/@Protocol/, obj/+epsych/@ProtocolDesigner/
- **Hardware integration**: obj/+hw/@Interface/, concrete backends, TDTfun/
- **Stimulus generation**: obj/stimgen/+stimgen/@StimType/, obj/stimgen/+stimgen/@StimPlayer/ (submodule)
- **Online analysis**: obj/+psychophysics/Psych.m, obj/+gui/@OnlinePlot/
- **Session GUI**: obj/+epsych/@RunExpt/, obj/+gui/
- **New paradigm**: Use paradigms/ as pattern

## File & Folder Highlights

| Path | Purpose |
|------|---------|
| obj/+epsych/ | Experiment framework |
| obj/+hw/ | Hardware abstraction |
| obj/stimgen/ | Stimulus generation (git submodule: dstolz/stimgen) |
| obj/+stimbridge/ | EPsych-to-stimgen adapters (hardware host, calibration adapter, log bridge) |
| obj/+labdb/ | Optional CarasLabDB subject-registry adapter (needs the CarasLabDB checkout and its +labclient package) |
| examples/stimgen/ | Demo protocol/config/TDT circuit assets |
| obj/+gui/ | GUI components |
| obj/+teensy/ | Teensy trial programs: state-machine model, compiler, simulator, TrialDesigner GUI |
| obj/granary/ | Logging: verbosity gate, record dispatcher, console/file/JSON sinks (git submodule: dstolz/granary) |
| obj/+psychophysics/ | Analysis (Detection, Staircase, BestPEST, MLP) |
| obj/+peripherals/ | Pump communication |
| firmware/ | Microcontroller firmware (EPsychTeensy) |
| runtime/timerfcns/ | Timer callbacks |
| runtime/savefcns/ | Data saving |
| TDTfun/ | Low-level TDT integration |
| paradigms/ | Experiment-specific implementations (one lab's paradigms; `cl_*` function names unchanged) |
| helpers/ | Shared utilities |
| documentation/ | User and developer docs |

## Important Git Practices

- Commit messages should reference the area changed
- Use feature branches for significant changes
- No force pushes to main/master without discussion
- `obj/stimgen` and `obj/granary` are submodules pinned to `main`. Changes there
  are committed in the stimgen and granary repos; bumping a pointer here is a
  separate, deliberate commit.

## Documentation Resources

- **User setup**: documentation/overviews/Installation_Guide.md
- **Session walkthrough**: documentation/overviews/RunExpt_GUI_Overview.md
- **Pre-flight self-test**: documentation/overviews/RunExpt_SelfTest.md
- **Runtime events**: documentation/epsych/Event_Notifications.md
- **Runtime performance**: documentation/overviews/Runtime_Performance.md
- **Offline session review**: documentation/epsych/epsych_ReviewSession.md
- **Logging**: documentation/granary/granary_Logging.md, documentation/helpers/helpers_vprintf.md
- **Architecture**: documentation/overviews/Architecture_Overview.md
- **Class map**: documentation/overviews/Class_Map.md
- **Toolbox overview**: documentation/overviews/Toolbox_Overview.md
- **Full wiki**: https://github.com/dstolz/epsych2/wiki

## Repository Information

- **Latest commit**: EPsychInfo.commitTimestamp and EPsychInfo.chksum
- **Version**: EPsych v2, Data format v1.2
- **Author/Contact**: Daniel Stolzberg, PhD (daniel.stolzberg@gmail.com)
- **Repository**: https://github.com/dstolz/epsych2
