# Validation: collect, store, retrieve

The monograph's end-to-end validation setup: simulated (MOCK) users run real kw calls, and the real
kw_tele, collector and sink carry their records; the checks below must all pass. It is not part of the
telemetry system itself. It uses the two submodules of this repository: `kworkflow/` (branch `telemetry`)
and `kw_telemetry/` (the collector, sink and kw_tele), so initialise them first with
`git submodule update --init`. `KW_REPO` and `KW_TELEMETRY` point it at other checkouts. Run it from any
directory:

```sh
validacao/run.sh                    # about 1-2 min, 30 installs
validacao/run.sh -n 12              # fewer installs (minimum 8)
validacao/run.sh --skip-retrieval   # stop after the storage checks
validacao/run.sh --keep             # keep the work directory (the stack is still stopped)
validacao/run.sh --export DIR       # also write the retrieval responses as JSON and CSV into DIR (new or empty)
```

Needs: docker with compose, sqlite3, python3 (3.10+), curl, setsid, timeout, flock. The first run pulls
`python:3.12-slim` and the collector image.

What it does:

1. `docker compose` (project `kwvalidacao`) starts the collector and the sink on free host ports
   (`SINK_PORT` / `COLLECTOR_PORT` override). The collector uses
   `kw_telemetry/server/collector/config.yaml`, which filters nothing. Privacy is the user's per-field
   choice in kw_tele's config (`exclude_fields`, empty by default).
   The first opted-in install with `build_modules` rows sets `exclude_fields=kw.build_modules.module_names`
   as an example exclusion (`module_names` is an example, not a chosen field); the checks expect its records
   to lack that attribute and the other installs' records to have it. Stored times are coarsened to the week.
2. Builds `kw_tele` and creates N installs, each with its own `HOME`, `KW_TELE_CONFIG`, `KW_DATA_DIR`,
   `KW_STATE_DIR`, a `kw.db` from kw's real `kwdb.sql`, the real `kw`, and the real `kw_tele`.
   - **MOCK history, written by real kw:** `mockdata.py` plans each install's past kw calls (`kw build`,
     `kw deploy`, `kw deploy --modules`, `--list`, `--uninstall`, `kw pomodoro`) over up to 8 weeks ending
     2026-11-29; `seed.py` runs them in order, so every history row in the install's `kw.db` is written by
     kw's own unmodified code. The clock is fake only while seeding: a stub `date` reads the event's time
     (UTC) from a file, and stub `make` / `ssh` advance it by the planned duration and exit with the planned
     status. `deploy` uses kw's default remote target with stub `ssh` / `rsync` / `scp`; nothing runs
     outside the install's `HOME` (`stubs/`; tripwire stubs such as `sudo` or `update-grub` log to
     `tripwire.log`, which must not exist). Seeded random values; they say nothing about real users. The
     shapes are a demonstration, not a choice of which data kw collects.
   - Real, on the real clock: `kw telemetry opt-in` / `opt-out` / `upload`. A few installs never opt in.
     One install opts in without history, then runs `kw build`; with no upload state yet, kw's gate starts
     a background upload, and the script waits for it (lock free, at most 95 s) before its own
     `kw telemetry upload`. The check on it is that it finished with `last_status=ok`; the build's event
     may go in either upload.
   - Each MOCK build or deploy writes a full `.config`: one `CONFIG_<NAME>=m` line per module (0 for the
     installs without modules), so the module count equals the number of names, as in real kw. kw stores
     the names upper-cased as written (`BUTTERFS`), C-sorted.
   - MOCK module names come from `module_names.txt`: 800 real Linux module names with a silly animal/food
     twist (`butterfs`, `coretempura`, ...), frozen. 5 of them, drawn from SEED and the same in every
     install, are failure-prone; each appears in a run with probability 0.07. A MOCK build fails with
     probability 0.60 if its modules include one, else 0.03; as in real kw, a failed build is still
     recorded with status `failure`, its modules and the full runtime. `deploy` and `modules_deploy` fail
     with 0.40 vs 0.02, `list` and `uninstall` with 0.08. This link is injected on purpose so the
     per-module failure query has a known answer; it says nothing about real kw. The set depends only on
     SEED: each install's `profile.txt` (kept only with `--keep`) prints it by name, and so does
     `mockdata.py <idx> <N> <SEED>` on stderr.
3. Checks: every install's `kw.db` holds exactly its plan, event by event (label, status, date, time,
   duration, modules, tag); no tripwire stub ran; events recorded after seeding carry the real date, so no
   fake clock is left. Sink rows equal locally sent-marked records, and so do the records the sink
   received (the sum of `export_batch.point_count`, counted before the sink's dedupe drops a repeat), so a
   client that sent a record twice fails; the second upload sends nothing (with and without history);
   installs that never opted in get exit 3 from `kw telemetry upload`. The install without history keeps
   its past events locally (`sent_at=-1`) and the sink holds exactly its sent events (same rows, same event
   ids, none of the excluded ones). Sink stopped gives `kw telemetry upload` exit 5, restarted gives exit 0
   and each record received once (D23). Also: the example exclusion, and every `build_modules` record at
   the sink with names has `module_count` equal to the number of names.
4. Uploads started by kw's gate, never by `kw telemetry upload`, one install per trigger: time since the
   last send (`upload_interval` and `upload_backoff` set to 1 s) and a full batch (`batch_size` 3,
   `upload_interval` left at its default). A non-exempt command that records nothing (`kw backup -h`)
   starts each; the checks expect the spawn file, `last_status=ok`, nothing pending, and the install's sink
   rows equal to its sent records, then the global equalities again.
5. Retrieval through `GET /analysis/schemas`, `GET /analysis/schema/{schema}/attributes` and
   `GET /analysis/query` (schema, join, where, by, measure, bucket=week/install; no query may come back
   truncated; needs a sink that has these endpoints; skip with `--skip-retrieval`). The module queries,
   `build_modules_count`, the modules-vs-status `build_modules_by_status` and
   `build_modules_names_by_status` (by module names and status, for the injected module-failure link), join
   `executed` and keep builds only (`where=kw.executed.command_label:build`); the status query must show
   both a success and a failure group. `build_modules_names_by_status` groups by the whole comma-joined
   name list (one group per distinct list), so per-module counts come from splitting the list after the
   export, outside the sink. It gives about one group per build with names: under the sink's 1000-group
   limit the default `-n 30` fits, but above roughly `-n 80` that response comes back truncated and the
   "none truncated" check fails. `build_modules_by_install` is unfiltered (builds and deploys), and the
   deploy-side `build_modules` rows must reach the sink (a query by command label, outside the export).
   What the sink's retrieval computes (sums, joins, measures, no install ids) is checked by the sink's unit
   tests, not here.
6. With `--export DIR` (needs the retrieval stage), after all checks, writes into DIR:
   - each response twice: `<name>.raw.json`, the server's bytes unchanged, and `<name>.json`, the same
     JSON indented with the server's key order; names: `schemas`, `attributes_{executed,build_modules,timebox}`,
     and `query_<name>` for each query;
   - one CSV per response with a header row: `schemas.csv` (schema, records, installs),
     `attributes_<schema>.csv` (name, records), and for the queries `executed_command_week.csv`,
     `build_modules_count.csv`, `timebox_tag_week.csv`, `build_modules_by_status.csv`,
     `executed_by_install.csv`, `build_modules_by_install.csv`, `build_modules_names_by_status.csv`. Query
     columns: the `by` attributes, then `week` / `install`, then `records`, `installs`, and with a measure
     `measured`, `non_numeric`, `sum`, `mean`, `min`, `max`;
   - `manifest.txt`: a MOCK-data notice, what the `.raw.json` / `.json` / `.csv` files are, the UTC date,
     the kworkflow, kw_telemetry and tcc-public commits (`(dirty)` if the work tree has changes), the
     kworkflow branch, SEED, the number of installs per role, each request's
     parameters, and the list of files this run wrote.

   DIR must not exist or be empty; otherwise the script exits 2 before starting anything.
7. Prints a summary, tears the stack down, exits non-zero if any check failed.

## Querying a kept database

With `--keep`, the script ends with `kept: <work dir> (stack stopped)`; the work dir is
`$TMPDIR/kwvalidacao.XXXXXX` (`/tmp` when `TMPDIR` is unset). The sink's database is
`<work dir>/data/telemetry.db`. To serve it again, start only the sink on it, from `kw_telemetry/server/`
(`env` because bash does not let `UID` be assigned):

```sh
WORK=/tmp/kwvalidacao.XXXXXX   # the path printed after "kept:"
env UID="$(id -u)" GID="$(id -g)" SINK_DATA_DIR="$WORK/data" SINK_PORT=17999 \
  docker compose -p kwvalidacao-kept up -d --build --wait sink
curl -s http://127.0.0.1:17999/analysis/schemas
curl -s --get http://127.0.0.1:17999/analysis/query --data-urlencode schema=executed --data-urlencode bucket=week
docker compose -p kwvalidacao-kept down   # when done
```

The project name `kwvalidacao-kept` and port 17999 keep it apart from a run in progress (project
`kwvalidacao`, ports searched upward from 18000 and 14318). Without the collector nothing new arrives;
the database holds what the run stored. Remove the work dir when done.

Files: `run.sh` (driver), `install.sh` (one simulated user), `mockdata.py` (MOCK history plan),
`seed.py` (runs the plan through real kw), `module_names.txt` (MOCK module names), `stubs/` (fake clock,
`make`, remote target and tripwires).

## Cost of the gate

`custo.sh` measures the time kw's telemetry gate adds to a command. It is separate from the validation
above and needs only docker. It uses the same two checkouts (`KW_REPO`, `KW_TELEMETRY`), mounted read-only
and copied inside the container; where the host has git, the output starts with their commits. The script
works from any directory; the commands below are written from the repository root:

```sh
validacao/custo.sh                    # 10 rounds of 300 runs per state
ROUNDS=2 N=30 validacao/custo.sh      # quick check that it works, not a measurement
```

It times `kw backup --help` with hyperfine against a baseline, the same kw without the block that loads
`telemetry.sh` and calls the gate (so loading the file is part of the overhead), with 200 events pending in
`kw.db`. From a checkout the command exits 2 ("Couldn't find the man page") in baseline and gated runs
alike, so what is timed ends on that error path, after the gate has run. The states are:

- `s1`: `kw_tele` not installed;
- `s2`: consent refused;
- `s3`: consented, upload not due, so the gate counts the pending events;
- `s3b`: consented, inside the backoff after an attempt;
- `s4`: consented and due, so the gate starts the upload (a stub `kw_tele` stands in for the real one).

Each round runs the baseline and the five states in a shuffled order (`SEED`). The overhead of a state is
its median minus the baseline median of the same round; the `SUMMARY` lines give the median, quartiles and
range over the rounds. Before each timing of a state, an untimed run checks that it takes its intended
path, and the script exits non-zero if it does not; the baseline has no path check.

It does not cover other machines (the numbers are those of the one that ran it), a locked database, the
consent question, or the send itself.
