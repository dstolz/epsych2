# `gui.QuickAddSubjects`

The quick way to choose who runs in a session. A project dropdown, a table of that project's active subjects, a **Keep subjects already in the session** checkbox and an **Add to Session** button: nothing else.

```matlab
epsych.RunExpt                    % then the Add Subjects toolbar button, or Ctrl+A
gui.QuickAddSubjects.open(rx)     % from code, for session window rx
```

> **Status: under development.** Not yet covered by a smoke test.

---

## When to use which window

| You want to... | Use |
|---|---|
| Choose who runs, from the project you are working in | **Add Subjects** (this dialog, `Ctrl+A`) |
| Add one more animal to the subjects already in the session | **Add Subjects**, with **Keep subjects already in the session** ticked |
| Choose subjects from several projects, or from All Projects | **Subjects & Projects** (`Ctrl+B`) |
| Create subjects or projects, edit session settings, update or revert protocols, retire animals | **Subjects & Projects** |

The dialog is the everyday half of [Subjects & Projects](gui_SubjectManager.md). Both commit through the same engine call, `epsych.SubjectRoster.assignToSession`, so boxes, protocol memory, the session settings a membership carries, and every refusal behave exactly alike.

---

## Using it

1. Press the **Add Subjects** toolbar button (a person with a green arrow, next to **Subjects**) or **Subjects → Add Subjects from Project...** (`Ctrl+A`).
2. The dropdown starts on the project Subjects & Projects was last left on. Pick another to list its subjects instead.
3. Tick the subjects to run. Double-clicking a subject's name ticks it and commits everything ticked straight away.
4. Press **Add to Session** or **Enter**.
5. On success the dialog closes and the session window comes to the front with the new rows. If anything was skipped or refused, the dialog stays open and says why.

**Esc** or **Close** puts the dialog away without changing the session.

### Replace or add

By default the ticked subjects **replace** everyone in the session, as **Add Checked to Session** does in Subjects & Projects. The status line says how many subjects will be removed. To keep a subject that is already in the session, tick it too. Its row is marked `(in session)`, and it can keep its box.

Tick **Keep subjects already in the session** to **add** the ticked subjects instead. Subjects already in the session then appear greyed, show the box they are in, and cannot be ticked.

The checkbox is cleared every time the dialog opens, so replacing is always the default.

### Columns

| Column | Meaning |
|---|---|
| Add | Tick to include the subject. |
| Subject | The subject's name, marked `(in session)` when it is already in the session. |
| Box | Blank picks the lowest free box at commit. Type a number (1-16) to choose one; typing a box also ticks the row. When adding, a box already used in the session is refused. When replacing, every box is free. |
| Protocol | The protocol file the subject will run: what it last ran in this project, else the project's default. `(none: will be skipped)` in orange means there is neither, so open Subjects & Projects to choose one. |
| Last Run | When the subject's membership in this project last changed, which is normally its last session. |

Only **active** members are listed. Retired subjects, and projects marked archived, are left out; manage those in Subjects & Projects.

---

## How it differs from Subjects & Projects

- **One project at a time.** There is no All Projects view.
- **No protocol version column.** Showing versions means reading every protocol file each time the table is drawn. Leaving that out is what lets the dialog open instantly. The manager's Version column and banner still report subjects whose protocol has changed.
- **It can add instead of replace**, with the checkbox.
- **It remembers the same project.** Changing the project in either window changes where the other opens next (preference `ep_RunExpt_Subjects/LastProject`, keyed by roster file).

Unchanged from the manager:

- A commit is refused when a session is running. The toolbar button and menu item are also disabled during a run.
- A refused batch leaves the session as it was. When replacing, the session is cleared only after every check has passed and every protocol has loaded.
- Subjects whose memberships carry **different session settings** (behavior GUI, data path, saving function, ...) are refused together. Add them separately or bring them into line in Subjects & Projects.
- When a lab subject registry is set up, its warnings (an endpoint recorded, a low weight) are shown first and you choose whether to continue.

---

## For developers

- **Opens fast by not being rebuilt.** The window is created once per session window. Closing it, or a successful commit, hides it instead of deleting it. `gui.QuickAddSubjects.open` finds the hidden window by its figure tag and only repaints it. Listeners on the `epsych.RunExpt` and on its figure delete the dialog along with the session window. A leftover window that belongs to a different session window is deleted rather than reused, so it can never commit into the wrong session.
- **The roster is re-read only when the file changed.** A `dir()` stamp (date and size) taken at the last read decides. After its own commit the dialog takes a fresh stamp, so its own protocol-memory write does not trigger a re-read. If the configured roster file changes (**Subjects → Open Roster File...**), the next open constructs a new `epsych.SubjectRoster`.
- **No rules of its own.** Box assignment, protocol resolution (`lastProtocol`), the mismatch refusal and the all-or-nothing protocol loading are all in `assignToSession`, called with `ReplaceExisting = ~Append`. The dialog only checks a typed box against the session's occupied boxes when appending, so the operator sees that refusal while typing rather than at commit.
- **Locked rows.** A subject in the session is locked (not tickable) only while appending, because the engine would skip it as a duplicate. When replacing it is an ordinary row, since re-ticking it is how the operator keeps that animal. Switching to appending drops ticks on rows that become locked.
- **Double-click commits the whole ticked set**, not just the row clicked. When replacing, a single-row commit would silently drop animals the operator had already ticked.
- **Window order.** The dialog copies the session window's `WindowStyle` when it opens. Without that, an always-on-top session window would cover it. The manager handles this by turning Always On Top off, which is too heavy a side effect for a quick picker.
- **Scripting.** `Append` (dependent, drives the checkbox), `selectProject(key)` switches project without writing the preference, `setChecked(names)` ticks rows, and `addToSession(ids)` commits and returns the engine's report. `show` clears `Append`, so set it after opening.
- RunExpt entry points: `OpenQuickAddSubjects`, toolbar handle `H.setup_tb_quick_add`, menu handle `H.mnu_quick_add` (tag `setup_mnu_quick_add`). Both carry the `setup` tag prefix, so `UpdateGUIstate` disables them while a session runs. Glyph: `gui.toolbarIcon("quickadd")`.

See also: [gui_SubjectManager.md](gui_SubjectManager.md), [epsych_SubjectRoster.md](../epsych/epsych_SubjectRoster.md), [RunExpt_GUI_Overview.md](../overviews/RunExpt_GUI_Overview.md)
