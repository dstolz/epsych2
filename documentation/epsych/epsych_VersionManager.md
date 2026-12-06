# epsych.VersionManager and gui.VersionSelector

Run a chosen EPsych version — a release tag, a branch, or a commit — on a rig, and go back again, without touching the checkout the rig normally runs.

- `epsych.VersionManager` — static, headless: lists versions, checks them out, records the choice, removes copies.
- `gui.VersionSelector` — the window over it, opened from RunExpt's **View > EPsych Version...** or the **Change Version...** button in **View > Version Info**.
- `epsych_startVersion` — the root-level function `epsych_startup` calls at MATLAB start to hand over to the chosen version.

## Using it

1. In RunExpt, between sessions, open **View > EPsych Version...**.
2. Pick a release from the list, or type a tag, branch, or commit (`v2.7.0`, `master`, `0ac0841`) and press **Use at Next Start...**. **Fetch Versions** first if the version was published after this checkout last fetched (needs the network).
3. Confirm. The first time a version is chosen it is checked out — a minute or so — into its own folder beside this checkout.
4. **Restart MATLAB.** The chosen version starts.

To return, choose **This checkout (default)** in the same window and restart MATLAB. Every version that can be chosen has this window, so the way back is always there.

The window title, **View > Version Info** (a **Chosen Version** row), and the log's first lines all name the version that is running; every saved session records its commit (`EPsychInfo.meta.Checksum`, and `meta.Worktree`, the copy's folder name).

## How it works

**A copy per version.** A chosen version is never checked out over this checkout. It becomes a detached `git worktree` of this repository at `<checkout>-versions/<ref>_<commit12>` (preference `EPsych/VersionsFolder` moves it; it may not be inside the checkout). Its submodules (`obj/stimgen`, `obj/granary`) are checked out as worktrees of *this* checkout's submodule repositories at exactly the commits the version pins, so the stimulus and logging code are the version's own and nothing already fetched needs the network. A submodule commit that is missing locally is fetched. The submodules must be initialized in this checkout (`git submodule update --init --recursive`). A second choice of the same commit reuses its copy.

**Applied at the next start, never mid-session.** MATLAB keeps class definitions in memory, so a session that changed trees under itself would run a mixture of both. The choice is preference `EPsych/RunVersion`. At MATLAB start, `startup.m` calls this checkout's `epsych_startup` with no arguments; that call reads the preference, takes this checkout off the path, and runs the chosen version's *own* `epsych_startup` (through `epsych_startVersion`), so path setup, logging, and submodule checks are the version's.

The hand-off happens only for a bare call — from `startup.m` or typed at the prompt:

- `epsych_startup('C:\gits\epsych2')` (a named root) starts that checkout regardless of the choice. This is also the way out by hand.
- A call made by code inside this checkout — every `tmp/smoke_test_*.m` bootstraps itself with `run(...)` — does not hand over, so a test exercises the tree it lives in.
- If the chosen copy is missing or fails to start, this checkout starts instead, with a message on the console and in the log.

If `startup.m` does not call `epsych_startup` with no arguments, the choice is not followed. RunExpt then says so on its status line when it opens ("Running ...; EPsych "x" is chosen for the next MATLAB start"), as it also does in the interval between choosing and restarting.

**The floor.** Only a commit whose tree contains `obj/+epsych/@VersionManager/VersionManager.m` can be chosen (`FLOOR_FILE`). An older version has no version selector and no hand-off in its `epsych_startup`, so a rig started on it would have no way back from within EPsych. The floor is a file rather than a commit hash so that it survives a squash or rebase merge. To raise it further — for example past a change that older versions cannot live with — set `MINIMUM_COMMIT` to a full commit hash; every selectable version must then descend from it. Rows below the floor are greyed out in the window with the reason.

**What stays with this checkout.** Data that was found relative to the code goes through `EPsychInfo.homeRoot` — this checkout, also when a chosen version is running — so a rig keeps one set of files whatever it runs:

| What | Where |
|---|---|
| Crash-recovery `DATA` folder (`RUNTIME.TempDataDir` default, `epsych.SessionFiles` RecoveryDir, SelfTest H2) | beside this checkout, as before |
| `cl_AppetitiveDetection_BehaviorGUI` phase library | this checkout's `paradigms/.../Phases` |
| `.error_logs` (when **Customize → Paths → Error Log Path** is not set) | this checkout's `.error_logs` |

The link from a copy to this checkout is a small record, `epsych-version.json`, in the copy's git administrative folder (`.git/worktrees/<name>/`). It is never a file inside the copy, and is deleted with it.

## Data compatibility

The subject roster, protocols, phases, and data folders are **shared** by every version, not copied. Going *forward* is safe. Going *back* is not free:

- **Subject roster (`.esub`).** Roster fields are additive and the format version stays 1, so an older build reads a newer roster without complaint — but `epsych.SubjectRoster.normalize_` drops the fields it does not know, and the next change saved under the older build writes the roster back without them: for every subject, project, and membership, on every rig that shares the file. This is pre-existing behaviour between rigs on different checkouts; switching versions makes it easy to trigger, which is why the window warns before choosing any version that is not a move forward from the running one.
- **Protocols and phases** saved under the older version are written in its format.

Choose an older version deliberately — to re-run an analysis or reproduce a session — and prefer not to edit the roster while it runs.

## Removing a copy

**Remove Copy...** deletes a version's folder. It refuses the version that is running, the one chosen for the next start, and any copy holding a file that is not exactly the checked-out version — modified, untracked, *or ignored*. The last matters: `git worktree remove` deletes ignored files without asking, so logs or a phase saved into the copy would be lost; they are listed instead and the copy is left alone. Removal is never forced.

## Scripting

```matlab
epsych.VersionManager.running()              % what this MATLAB runs, and its home checkout
epsych.VersionManager.listTags()             % releases, newest first, with Selectable/Reason
epsych.VersionManager.installed()            % copies already checked out
epsych.VersionManager.select("v2.7.0")       % check out (if needed) and choose; restart MATLAB
epsych.VersionManager.select("master", Commit="0ac0841...")  % pin the commit you were shown
epsych.VersionManager.clearSelection()       % back to the home checkout at the next start
epsych.VersionManager.remove(folder)         % delete a copy that holds nothing extra
epsych.VersionManager.fetch()                % git fetch --tags
```

Every method runs git synchronously on the MATLAB thread — the one the trial loop uses — so do not call them during a session. The window refuses then.

## Cross-version contract

An older version reads what a newer one wrote and the reverse. These must only ever gain fields:

- Preference `EPsych/RunVersion`: a struct with char fields `Folder` and `Home` (required), `Ref` and `Commit`. Absent means the home checkout runs.
- `<worktree gitdir>/epsych-version.json`: `Ref`, `Commit`, `Home`, `Created`.
- `epsych_startup(rootdir, showsplash)` stays callable, and a call with an explicit `rootdir` never hands over.

## Limits

- Needs git on the system `PATH`. **Fetch Versions** needs the network; nothing else does once a version's commits are local.
- One choice per MATLAB preferences folder: two checkouts on one machine share it, and each follows it only when it was made in that checkout.
- A copy is a full working tree (tens of MB). Remove copies no longer needed.
- Commands go through `system()`, so paths containing `"`, `` ` ``, `$`, or `%` are refused rather than quoted.

See also: [EPsychInfo.md](EPsychInfo.md), [../overviews/RunExpt_GUI_Overview.md](../overviews/RunExpt_GUI_Overview.md), `tmp/smoke_test_version_manager.m`.
