# labdb without CarasLabDB: design note (for review, not implemented)

Status: proposal, 2026-12-15. Nothing here is built yet.

Lab rule: no repository depends on the CarasLabDB repository. EPsych's
subject-registry adapter (`obj/+labdb`) calls CarasLabDB's `labclient`
package and, through it, the `CarasLabDB` class. This note says how
EPsych gets its own server interface. What the database stores, and what
EPsych reads from it, stay the same.

Sources read: CarasLabDB at `1cb59bf` (2026-12-01; `labclient.Api.Version`
9, `CarasLabDB.SchemaVersionExpected` 1). Citations use `L/` for
`+labclient/`, `C/` for `@CarasLabDB/`, and `S` for
`design_docs/schema.sql`.

## 1. What EPsych uses today

The only callers are `labdb.Registry` and `labdb.SessionBundle`. Core
EPsych reaches them only through `epsych.SubjectRegistry`, so core needs
no change.

| EPsych call | What it does |
|---|---|
| `Settings.load` | Reads pref group `CarasLabDBClient`, name `Settings` (L/Settings.m:39) |
| `Bundles.event` / `files` / `item` / `seal`, `fileSha256` | Builds a `caraslabdb-bundle/1` JSON record. Its digest is the SHA-256 of `jsonencode(canonicalRecord(record))` (L/Bundles.m:402-409, 742-756) |
| `Outbox.put` / `read` / `counts` | `<client>/outbox/<state>/<id>.json`. `<client>` is `%LOCALAPPDATA%\caraslabdb\client`, or `$CARASLABDB_CLIENT_DIR` when set, or `tempdir` when `LOCALAPPDATA` is unset (L/DB.m:120-133). The states are pending, claimed, held, failed, done and discarded (L/Outbox.m:48) |
| `Sync.start` / `suspend` | A 15 s `fixedSpacing` timer that sends one record per tick (L/Sync.m:100, 127). Suspension holds only this MATLAB's timer |
| `DB.connect` / `status` | Makes a TCP probe, then opens `CarasLabDB(...)`, with backoff `min(300, 5*2^(n-1))` s (L/DB.m:165-233) |
| `SubjectCache.status` / `refresh` | `<client>/subject_cache.json`. A refresh reads `lab.subject_current` and `variable_current` `'baseline weight'` |
| `Panel.open` | The shared settings window: server, login, vault password, storage roots, subject assignment |

How the server is reached:

- **Connection.** PostgreSQL through the Database Toolbox `postgresql()`, as the person's own login (a member of `lab_rw`).
- **At connect.** `CarasLabDB` sends `SET TIME ZONE '<local>'`, checks `max(version)` of `lab.schema_version` equals 1, sets `SET statement_timeout = 30000`, and resolves the current person (C/CarasLabDB.m:2886-2955, 2744-2814).
- **Writes.** Every write is a client-built SQL INSERT. No server function is involved.
- **No other write interface.** The MCP server and the dashboard are read-only. The forms server writes only observations.

## 2. The new module

`obj/+labdb/` keeps `Registry` and `SessionBundle` and their public behaviour. They call the new classes below instead of `labclient`. Nothing else in EPsych changes.

| Class | Operations |
|---|---|
| `labdb.Record` | Builds the event record (`behavior`, `husbandry`) and the files record. Provides `canonicalJson`, `seal` (digest), `timeText`, `newId`, `sha256` (file or text, via Java `MessageDigest` as today), and `problems` (only the rules that apply to EPsych's two event types) |
| `labdb.Queue` | EPsych's own outbox: `put`, `read`, `counts`, `list`, `take`, `finish`, `recoverStale`. Each write is atomic: a temporary file, then a rename |
| `labdb.Connection` | `open` (TCP probe, `postgresql`, the session setup above), `close`, `isOpen`, `person`, and quoting of literals (one `sqlLiteral` port, limited to the types EPsych sends) |
| `labdb.Server` | The writes `recordEvent(behavior\|husbandry)`, `addArtifact` and `addDisposition`. The reads `storageRoots`, `subjectExists`, `personByEmail`, `eventVersion`, `artifactsBy(Id\|Checksum\|Place)`, `fileDisposition`, `subjects(Project)`, `projects`, `species`, `subjectCurrent`, `baselineWeights` |
| `labdb.Sender` | Timer, `flush`, `suspend`, backoff, and the send rules from section 3 |
| `labdb.Settings`, `labdb.Cache`, `labdb.SettingsWindow` | Settings and password, the subject-status cache, and EPsych's settings window |

## 3. What the server receives, and confirmation that it stays the same

For each operation, the new code issues the same statements, in the same order, with the same literals as the current path does through labclient and CarasLabDB.

**Session record (event, `behavior`).** The record keeps today's fields, in today's order, so the digest and `client_digest` are identical:

- `event_id` = the SessionUID.
- `detail`: `task`, `paradigm`, `trials_completed`.
- `attributes_json`: the EPsych struct.
- `notes`, `subject_id`, and `performer` (person_id and email from settings).
- One output with role `raw`, kind `epsych`, format `mat`, the SHA-256, and the derived `artifact_id`.

At send time, these steps are kept, citing L/Sync.m:

1. **Login check.** A record whose `captured_by.db_username` is not the settings login is held with `needs_login` (638-645).
2. **Storage root.** The root is looked up by name in `lab.storage_root`. A path under no mapped root, or a root the database does not have, holds the record with today's reason text (1540-1568). The path is mapped with the longest-prefix rule and the marker file of `Roots.locate`, and checked with `pathProblem`.
3. **Subject.** A subject that is not in `lab.subject` holds the record with `needs_subject` (1409-1431).
4. **Performer.** It is resolved as today: `person_id`, else a single email match, else the connection's person (679-685, 1526-1538).
5. **Copy check.** Because the output role is `raw`, the copy check runs: the file is matched by checksum in `lab.artifact_active` (790-956). A file that ephys_analysis registered first is filed as that event's copy with no new event. This path has to be ported too (see Q4).
6. **The transaction.** It is CarasLabDB's `recordEvent`, one transaction (C/CarasLabDB.m:2233-2434):
   1. `SET LOCAL caraslabdb.txn`.
   2. The `client_digest` lookup. The same digest means "existing". A different digest is a conflict, which is held.
   3. The current-file lookup through `lab.fn_normalized_path`.
   4. `INSERT lab.event … RETURNING event_id`.
   5. `INSERT lab.behavior_event`.
   6. `INSERT lab.artifact`.
   7. The restored or replaced dispositions.
   8. The marker check, then `COMMIT`.

   `attributes` gets `"client_digest":"…"` spliced in right after the opening `{`, exactly as `CarasLabDBJson.withMember` does it. Times are sent as `TIMESTAMPTZ '… +00:00'` (UTC).

**Weighing (event, `husbandry`).**

- Detail is `measure='weight'` and `weight_g`. Values that were not measured are dropped.
- It is written to `lab.husbandry_event`, by the same transaction with no output.
- A same-day correction still takes the id of the waiting record (the `Weighings_` map), now against EPsych's own queue.

**Session saved again after sending (files record).** The output is the new file, with `replaces` set to the first file's artifact id. The steps are kept as in L/Sync.m:958-1239:

1. Follow `lab.event_version` to the event version in force.
2. Root and path checks.
3. Skip the file if it is already registered (by id, or by place and checksum).
4. Otherwise `INSERT lab.artifact`. Its subject and session come from the event row, and `created_by` is the connection's person, not the performer. That difference exists today and is kept.
5. `replaceFile`: follow `lab.artifact_version` to the version in force, check `lab.artifact_disposition_latest`, follow the replaced successors, then `INSERT lab.artifact_disposition('replaced', successor, captured_at)`.

**Reads.** The queries match L/CarasBackend.m and C/CarasLabDB.m:

| Operation | Query |
|---|---|
| `findSubjects` | `SELECT * FROM lab.subject WHERE project_id=…`, plus `lab.project` and `lab.species` |
| `projects` | `SELECT * FROM lab.project ORDER BY name` |
| `refreshStatus` | `lab.subject_current`, one query per id, and `lab.variable_current` for `baseline weight` (kind `subject`). The baseline counts only when its unit is `g` or blank (L/SubjectCache.m:399-415) |

**How identity is shown.** A test builds both paths from the same inputs, with ids and `captured_at` fixed, and compares them in three ways:

- the record text, byte for byte;
- the digest;
- the ordered list of SQL statements each path sends to a recording connection, statement by statement and literal by literal.

That comparison test needs the old code, so it runs once against a CarasLabDB checkout on the development machine, before `labclient` is removed. Its output is committed as golden text, and the permanent tests compare the new code against those golden files. The goldens are produced by running the current code, not by copying its files.

## 4. Records already waiting in the shared outbox

- `%LOCALAPPDATA%\caraslabdb\client` is shared, through labclient, by every toolbox of that OS user: EPsych, ephys_analysis, and anything else. This includes the outbox, `subject_cache.json`, the pref group `CarasLabDBClient`, and the vault entry `CarasLabDB:<user>@<server>:<port>/<db>` (L/Secrets.m:28-32).
- Today any MATLAB running `labclient.Sync` sends EPsych's records, because records without a dataset need no tool (L/Bundles.m:351-367). That includes a MATLAB in which ephys_analysis is running while a session runs, because suspension covers only one process.
- Proposed: the new code writes only to its own queue (`<LOCALAPPDATA>\epsych\labdb\`). It never deletes, rewrites, moves or sends anything in the shared outbox. Records EPsych left there are sent by whatever labclient still runs on that computer, or wait. What to do about rigs where nothing else runs labclient is question Q1.

## 5. When the server cannot be reached

This must be no worse than today, and it is kept the same:

- nothing is sent while a session runs (see Q5 on `flush`);
- the TCP probe is limited to `min(ConnectTimeout, 10)` s, with a 5 s default;
- a failed connection backs off from 5 s to 300 s;
- each send is one record per tick, with a timer using `BusyMode drop`;
- a record that cannot be sent stays pending, with `will try again: …`;
- SQLSTATE 40P01, 40001 and 57014 make a record step aside for 600 s.

One thing gets better: EPsych's records are sent only by EPsych's sender, so another MATLAB on the rig can no longer send one mid-session.

## 6. Tests without CarasLabDB's test doubles

- **`tmp/FakeLabServer.m`, EPsych's own.** It implements `labdb.Server` in memory with the rules the sender depends on: subject foreign key, digest idempotency and conflict, one active file per place, and the disposition policy. Every statement it is asked to run is logged, so the golden comparison can run against it. It replaces `labclient.FakeBackend` in the rewritten `tmp/smoke_test_labdb_registry.m`, which keeps its nine groups and their assertions.
- **The real-backend probe (group 9).** It keeps the non-routable address, so the connect wait is checked with no server.
- **Optional integration test.** `tmp/integration_labdb_scratch.m` runs only when `EPSYCH_LABDB_SCRATCH` names a scratch database that someone set up. Without one it reports SKIPPED. It never reads the production settings.
- **Not runnable here.** This container has no MATLAB and no PostgreSQL server, only the `psql` client. None of the MATLAB tests can run in it.

## 7. What the server does not offer

There is no server-side write API: no SQL function for "record event", and no HTTP endpoint for events or artifacts. EPsych therefore has to write the same multi-statement INSERT sequence that CarasLabDB writes, tied to schema version 1. It checks `lab.schema_version` at connect and refuses any other version, as CarasLabDB does.

A `lab.fn_record_event(...)` on the server would shrink that duplication for every client. That is a CarasLabDB change, so it is only reported here.

## 8. Outside this repository (reported, not changed)

CarasLabDB's CI job `consumers` (`.github/workflows/tests.yml:365-383`) clones epsych2 and runs `tests/check_consumers.py` over it. Once EPsych has no `labclient.` references, the job prints a warning (`check_consumers.py:41-42`) and does not fail, so the clone serves no purpose. CarasLabDB's `CLAUDE.md` and `README.md:263-270` describe EPsych as a labclient consumer.
