# Lab database

`labdb.Registry` connects EPsych's [subject roster](../epsych/epsych_SubjectRoster.md) to the Caras lab's database, through the lab database client [CarasLabDB-client](https://github.com/dstolz/CarasLabDB-client), which EPsych holds as the git submodule `external/CarasLabDB-client`:

- every session saved on a rig becomes a **behavior event** in the database, with its data file;
- every weight typed into the roster becomes a **weigh-in**;
- the Subjects & Projects window links roster animals to the database's animals, imports them, and warns before an animal with an endpoint, or one under weight, is run.

It is optional. EPsych works the same without it, and with it **a database that is down or unreachable never stops or slows a session**. What would be sent waits on the rig and goes when the database answers.

## What is recorded

| In EPsych | In the database |
|---|---|
| A session saved on Stop (never a Preview) | One **behavior** event per subject. Its id is the session's `SessionUID`, which is also stored in the data file. It records the protocol name as `task`, the paradigm, and the number of completed trials. Its notes are the session notes. Its attributes hold the protocol file and version, box, rig, behavior GUI, roster ids and code versions. The data file is the event's output, with its SHA-256. |
| **Save Data** again before the record was sent | The waiting record is replaced. |
| **Save Data** again after it was sent | The new file is registered as replacing the old one at the same path. |
| A weight entered or changed in the roster | One **husbandry** event, `measure = weight`, in grams. A second change to the same animal on the same day, made before the first was sent, replaces it: a typo fix is not a second weighing. A change made after the first was sent is a second weighing: the first stays in the database, and EPsych's log says so in red and names the event. If the second one corrects the first, retract the first in the lab database app. |

A record names the animal by its **link** (the roster subject's `RegistryID`), or by its roster name when it has no link. An animal the database does not have holds the record. The Database window's **Assign subjects...** lets you pick the right animal, and the record is then sent. Until the lab has cut over from its master log, new animals are entered there and cannot be created here: the record stays held, and is assigned or released once the animal has arrived in the database.

When ephys_analysis copies a recording session that includes the ePsych file, its record finds this event by the file's bytes and is filed as a copy of it when the start time and the number of trials agree. Otherwise that record is held for a person (**File as copy** in the Database window).

## When it is sent

- Never while a session runs. The sender stands down from the moment the trial loop starts until the data are saved, or the run has ended in an error.
- Otherwise, every 15 s, one record at a time. Each try waits at most a few seconds for the server, and after a failure the next try waits longer (from 5 s up to 5 minutes).
- At once, from the Database window's **Send now**.

Sending a record twice writes it once.

While **Use the lab database on this computer** is off, nothing is recorded, and it is not made up later. A session still open in RunExpt can be recorded by turning it on and pressing **Save Data** again. A weighing must be entered in the database by hand.

## Turning it on

1. **RunExpt → Customize → Subject Registry**: choose **Lab DB (CarasLabDB)** and click OK.
2. Click **Settings...** on that tab (or the *Lab DB* lamp in Subjects & Projects). This opens the shared **Database window**, the same one ephys_analysis uses. A computer that is already set up for ephys_analysis is already set up here.
3. In the Database window:
   - tick **Use the lab database on this computer**;
   - fill in the server, your login and the time zone;
   - set the password (it goes to the MATLAB vault);
   - click **Test connection**.
4. Under **Storage roots on this computer**, map or register the folder this rig saves data into, for example `D:\Data` as `rig-booth3-d`. A data file outside every mapped root is held until its root is mapped.

## Records that need you

A held record waits on this computer, and the Database window lists it, until a person acts on it. Nothing is lost meanwhile.

- **An animal the database does not have.** The Database window's **Assign subjects...** lets you pick the right animal. Until the lab has cut over from its master log, new animals are entered there and cannot be created here: the record stays held, and is assigned or released once the animal has arrived in the database.
- **A data file outside every mapped storage root.** Map or register its root in the Database window.
- **A weighing corrected after it was sent.** The first weighing stays in the database. EPsych's log names the event; retract it in the lab database app if the second one corrects it.
- **A record made under another login.** **Send as me** sends it under yours.
- **A file or folder name the database does not take**: a character outside printable ASCII, one of `< > : " | ? *`, or a name ending in a period or a space. If the session is still open in RunExpt, saving it again under another name (**Save Data**) replaces the held record. Otherwise discard it.
- **The same file already recorded with another time or number of trials.** Check both values; **File as copy** files the record as a copy.
- **An unreadable (damaged) record file.** Look at it with **Details**, then discard it.

The client's wiki has more: [Records That Need You](https://github.com/dstolz/CarasLabDB-client/wiki/Records-That-Need-You).

## Working without the client

- The submodule `external/CarasLabDB-client`, checked out (`git clone --recurse-submodules`, or `git submodule update --init` in the EPsych folder). Nothing is added to the MATLAB path by hand: `epsych_startup` leaves the submodule off the path, and `labdb.Registry` loads it through the client's `useLabClient` when the registry is asked for. Another program's copy of the client already loaded in the same MATLAB is used if its interface is version 23 or later (`labdb.Registry.CLIENT_VERSION`; 23 is the first with the client's help pages); otherwise `[ok, why] = labdb.Registry.isAvailable()` says which folders clash.
- MATLAB R2024b or later with the Database Toolbox, which the client connects through.

Without these, the Customize dialog does not offer the registry (it says why), and EPsych runs as before. A missing submodule is always said as: `The lab database client is missing: run git submodule update --init.`

## In the Subjects & Projects window

The **Lab DB** menu, the lamp and the Lab DB column are described in [gui_SubjectManager.md](../gui/gui_SubjectManager.md#the-lab-database).

- What the column shows (an endpoint, or weight as a percentage of baseline) is what the database last told this computer. **Lab DB → Refresh Status** asks again, and is refused during a session.
- **Baseline weight** is the database's subject variable `baseline weight`. Without it, no percentage is shown.
- **Help.** The foot of the **Lab DB** menu has **Lab Database Help** (this page), **Help: the lamp** and **Help: the Database window** (the client's own wiki), as in every lab program. The client's page about the lamp describes its own lamp, which reads `Database: ...`; the lamp here reads `Lab DB: ...` with the same four state words (off, connected, offline, attention), and differs in its colors and in what it counts as waiting.

## In scripts

```matlab
labdb.Registry.enable()                      % or disable()
r = epsych.SubjectRegistry.current();        % the labdb.Registry
r.status()                                   % State, Message, Pending, NeedYou
r.refreshStatus(["SUBJ-ID-421"])             % ask the database (not during a run)
T = r.subjectStatus(["SUBJ-ID-421"])         % what it last said, offline
T = r.findSubjects(struct('Project', pid));  % its animals, in the roster's words
R = epsych.SubjectRoster();
R.importSubjects(table2struct(T), ProjectID = 'Detection');
```

## For developers

| File | What |
|---|---|
| `obj/+labdb/Registry.m` | The adapter and the one door to the client: `epsych.SubjectRegistry` over `labclient` |
| `obj/+labdb/SessionBundle.m` | The records: a session as a behavior event, a weighing as a husbandry event (`caraslabdb-bundle/2`, tool `epsych`) |
| `tmp/smoke_test_labdb_registry.m` | End to end over `labclient.FakeBackend`: no server, nothing of yours touched (the Database Toolbox license is still needed). It also checks that start-up leaves the client off the path and keeps it there, and that a missing submodule only turns the adapter off. It says SKIPPED without the submodule. |

A script or test that adds or weighs roster subjects must not put records in a person's outbox. It stands the "none" registry in for the run:

```matlab
epsych.SubjectRegistry.current(Use = epsych.SubjectRegistry());
cleanupReg = onCleanup(@() epsych.SubjectRegistry.current(Reset=true));
```

CI runs `python external/CarasLabDB-client/tools/check_integration.py .` (`.github/workflows/lab-database.yml`).

See also: [epsych_SubjectRegistry.md](../epsych/epsych_SubjectRegistry.md), `external/CarasLabDB-client/INTEGRATING.md`.

The client's `INTEGRATING.md`, "One shape for every program", says how the door, the lamp, the menu entry and the records are to look in every lab program. EPsych follows it in what a record says and when it is sent. It differs in three places, because here the database sits behind `epsych.SubjectRegistry`, an interface any registry implements, and EPsych is used by labs that have none:

- **The door's names.** The adapter keeps the interface's method names: `isAvailable` (the guide's `available`), `openSettings` (`openWindow`), `openHelp` with `helpEntries` (`openHelp`), `sessionRunning(true/false)` (`suspend`), `sessionSaved` and `weightMeasured` (`record<What>`).
- **The lamp.** The state is shown by the Subjects & Projects window from `status()`, not by the client's lamp in RunExpt's status bar, and there is no **Lab Database...** entry in a File menu: the Database window opens from **Customize → Subject Registry → Settings...** and from the Subjects & Projects window. The three Help entries are in that window's **Lab DB** menu, not in a Help menu: RunExpt's Help must not name a registry a rig never turned on.
- **Without the client** nothing is shown at all, rather than a grey button: a rig that never turned the registry on must not see it.
