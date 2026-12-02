#!/usr/bin/env bash
# The monograph's end-to-end validation: real kw + real kw_tele -> real collector -> real sink -> retrieval API.
# The users are MOCK (seeded plans run through real kw on a fake clock); see validacao/README.md.
# usage: validacao/run.sh [-n INSTALLS] [--skip-retrieval] [--keep] [--export DIR]
# env:   SINK_PORT, COLLECTOR_PORT (default: first free port at or above 18000 / 14318), SEED (42),
#        KW_TELEMETRY (kw_telemetry checkout; default: the kw_telemetry submodule),
#        KW_REPO (kworkflow checkout on branch telemetry; default: the kworkflow submodule)
# shellcheck disable=SC2016  # bash -c bodies are meant to expand their own $1
set -uo pipefail

VAL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TCC="$(cd "$VAL/.." && pwd)"
N=30
SKIP_RETRIEVAL=0
KEEP=0
EXPORT=""
usage()
{
  echo "usage: $0 [-n INSTALLS] [--skip-retrieval] [--keep] [--export DIR]" >&2; exit 2
}
while [ $# -gt 0 ]; do
  case "$1" in
    -n)
      [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || usage
      N="$2"; shift
      ;;
    --skip-retrieval) SKIP_RETRIEVAL=1 ;;
    --keep) KEEP=1 ;;
    --export)
      if [ -z "${2:-}" ] || [[ "$2" == -* ]]; then usage; fi
      EXPORT="$2"; shift
      ;;
    *) usage ;;
  esac
  shift
done
[ "$N" -ge 8 ] || {
  echo "-n must be at least 8" >&2; exit 2
}
if [ -n "$EXPORT" ]; then
  [ "$SKIP_RETRIEVAL" = 0 ] || {
    echo "--export needs the retrieval stage; drop --skip-retrieval" >&2; exit 2
  }
  # A fresh directory only, so stale files from an earlier run never mix into this export.
  if [ -e "$EXPORT" ] && { [ ! -d "$EXPORT" ] || [ -n "$(ls -A "$EXPORT")" ]; }; then
    echo "--export $EXPORT exists and is not an empty directory" >&2; exit 2
  fi
fi

for t in docker sqlite3 python3 curl setsid timeout flock; do
  command -v "$t" > /dev/null || {
    echo "missing: $t" >&2; exit 2
  }
done
docker compose version > /dev/null 2>&1 || {
  echo "missing: docker compose" >&2; exit 2
}
KW_TELEMETRY="${KW_TELEMETRY:-$TCC/kw_telemetry}"
[ -f "$KW_TELEMETRY/server/docker-compose.yml" ] && [ -f "$KW_TELEMETRY/kw_tele/build.sh" ] || {
  echo "kw_telemetry not found at $KW_TELEMETRY: run git submodule update --init, or set KW_TELEMETRY" >&2
  exit 2
}
KW_REPO="${KW_REPO:-$TCC/kworkflow}"
[ -x "$KW_REPO/kw" ] || {
  echo "kworkflow not found at $KW_REPO: run git submodule update --init," \
    "or set KW_REPO to a kworkflow checkout on branch telemetry" >&2
  exit 2
}
# Absolute paths: install.sh symlinks $KW_REPO/kw from other directories, and compose resolves
# COLLECTOR_CONFIG against --project-directory, so a relative override would break either.
KW_REPO="$(cd "$KW_REPO" && pwd)"
KW_TELEMETRY="$(cd "$KW_TELEMETRY" && pwd)"
SERVER="$KW_TELEMETRY/server"

free_port()
{
  python3 - "$1" << 'PY'
import socket, sys
p = int(sys.argv[1])
while True:
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", p))
        print(p)
        break
    except OSError:
        p += 1
    finally:
        s.close()
PY
}
SINK_PORT="${SINK_PORT:-$(free_port 18000)}"
COLLECTOR_PORT="${COLLECTOR_PORT:-$(free_port 14318)}"
[ "$SINK_PORT" != "$COLLECTOR_PORT" ] || COLLECTOR_PORT="$(free_port $((COLLECTOR_PORT + 1)))"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kwvalidacao.XXXXXX")"
# The install without history uses the real clock (TZ=UTC); take the smaller of the local and UTC day to be safe.
RUN_DAY="$(printf '%s\n' "$(date +%F)" "$(date -u +%F)" | sort | head -n 1)"
DB="$WORK/data/telemetry.db"
SINK="http://127.0.0.1:$SINK_PORT"
export VAL KW_REPO WORK COLLECTOR_PORT SEED="${SEED:-42}"

# The sink must write as the invoking user so the host can read and remove data/.
dc()
{
  env UID="$(id -u)" GID="$(id -g)" SINK_PORT="$SINK_PORT" COLLECTOR_PORT="$COLLECTOR_PORT" \
    SINK_DATA_DIR="$WORK/data" COLLECTOR_CONFIG="$SERVER/collector/config.yaml" \
    docker compose -p kwvalidacao --project-directory "$SERVER" "$@"
}
cleanup()
{
  dc down -v --remove-orphans > /dev/null 2>&1
  if [ "$KEEP" = 1 ]; then echo "kept: $WORK (stack stopped)"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT

FAILS=0
EMPTY="{}"
pass()
{
  echo "  PASS  $1"
}
fail()
{
  echo "  FAIL  $1${2:+   [$2]}"
  FAILS=$((FAILS + 1))
}
check()
{ # check <description> <command...>
  local d="$1"
  shift
  if "$@"; then pass "$d"; else fail "$d"; fi
}
stage()
{
  echo "== $1"
}
die()
{
  echo "FATAL: $1" >&2; exit 1
}

homes()
{
  ls -d "$WORK"/homes/h*
}
# TZ=UTC for every kw/kw_tele call: kw.db stores wall-clock date and time (seeding writes UTC) and kw_tele
# reads them back as local time, so a host zone would shift the history.
kw_in()
{ # kw_in <home> <args...>
  local h="$1"
  shift
  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME \
    HOME="$h" KW_TELE_CONFIG="$h/.config/kw/telemetry.config" XDG_CONFIG_DIRS="$h/xdg" \
    KW_DATA_DIR="$h/.local/share/kw" KW_STATE_DIR="$h/.local/state/kw" TZ=UTC \
    PATH="$h/stub:$h/bin:$PATH" kw "$@"
}
sink_count()
{
  sqlite3 -readonly "$DB" 'SELECT COUNT(*) FROM log_record'
}
sink_received()
{ # records in every POST the sink accepted, counted before its dedupe drops a repeat
  sqlite3 -readonly "$DB" 'SELECT COALESCE(SUM(point_count),0) FROM export_batch'
}
local_sent()
{ # sent-marked events plus their build_modules rows = records the sink must hold
  sqlite3 "$1/.local/share/kw/kw.db" \
    "SELECT (SELECT COUNT(*) FROM event WHERE sent_at>0)
          + (SELECT COUNT(*) FROM build_modules b JOIN event e ON e.id=b.id WHERE e.sent_at>0)"
}
local_pending()
{
  sqlite3 "$1/.local/share/kw/kw.db" 'SELECT COUNT(*) FROM event WHERE sent_at IS NULL'
}
total_local_sent()
{
  local t=0 h
  for h in $(homes); do t=$((t + $(local_sent "$h"))); done
  echo "$t"
}
wait_http()
{
  local _
  for _ in $(seq 60); do
    curl -s -o /dev/null "$1" && return 0
    sleep 0.5
  done
  return 1
}
state_val()
{ # state_val <home> <key>: a value from kw_tele's telemetry.state
  sed -n "s/^$2=//p" "$1/.local/state/kw/telemetry.state" 2> /dev/null | head -n 1
}
cfg_val()
{ # cfg_val <home> <key> <default>: a telemetry.config value as kw reads it (the last line wins)
  local v
  v="$(sed -n "s/^$2=//p" "$1/.config/kw/telemetry.config" | tail -n 1)"
  echo "${v:-$3}"
}
wait_upload()
{ # wait_upload <home>: a gate-spawned kw_tele (timeout 90) started after telemetry.spawn and released the lock
  local s="$1/.local/state/kw" at _
  for _ in $(seq 190); do
    if [ -f "$s/telemetry.spawn" ] && [ -f "$s/telemetry.state" ]; then
      at="$(sed -n 's/^last_attempt_at=//p' "$s/telemetry.state" | head -n 1)"
      if [ "${at:-0}" -ge "$(cat "$s/telemetry.spawn")" ] && flock -n "$s/telemetry.lock" true; then
        return 0
      fi
    fi
    sleep 0.5
  done
  return 1
}
export -f wait_upload
instance_id()
{
  sed -n 's/^instance_id=//p' "$1/.config/kw/telemetry.config" | tail -n 1
}
sink_rows_of()
{
  sqlite3 -readonly "$DB" "SELECT COUNT(*) FROM log_record WHERE service_instance_id='$(instance_id "$1")'"
}
role()
{
  cat "$1/role.txt"
}
by_role()
{
  local h
  for h in $(homes); do [ "$(role "$h")" = "$1" ] && echo "$h"; done
}

stage "1. start collector (filters nothing) + sink: ports sink=$SINK_PORT collector=$COLLECTOR_PORT"
mkdir -p "$WORK/data" "$WORK/bin"
dc up -d --build --wait > "$WORK/compose.log" 2>&1 || {
  tail -n 20 "$WORK/compose.log"
  die "docker compose up failed"
}
ready_fail() {
  dc logs --tail 40 > "$WORK/ready.log" 2>&1
  cat "$WORK/ready.log" >&2
  die "$1"
}
wait_ready() { # sink /healthz up and the collector forwards an empty OTLP logs POST (2xx)
  local _
  for _ in $(seq 90); do
    if curl -fsS -o /dev/null "$SINK/healthz" 2> /dev/null \
      && curl -fsS -o /dev/null -H 'Content-Type: application/json' -d '{"resourceLogs":[]}' \
        "http://127.0.0.1:$COLLECTOR_PORT/v1/logs" 2> /dev/null; then
      return 0
    fi
    sleep 1
  done
  return 1
}
wait_ready || ready_fail "stack not ready after 90 s (sink $SINK, collector port $COLLECTOR_PORT)"

stage "2. build kw_tele, create $N isolated installs (MOCK history: real kw calls on a fake clock, stub make/ssh/rsync/scp)"
bash "$KW_TELEMETRY/kw_tele/build.sh" "$WORK/bin/kw_tele" || die "kw_tele build failed"
seq 0 $((N - 1)) | xargs -P 8 -I{} "$VAL/install.sh" {} "$N"
echo "  installs: $(homes | wc -l)"
seed_mismatches()
{ # seed_mismatches <home...>: "<mismatches> <events> <first mismatch>"
  python3 -I - "$@" << 'PY'
import json, os, sqlite3, sys
bad, total, first = 0, 0, ""
def miss(home, i, what):
    global bad, first
    bad += 1
    first = first or f"{os.path.basename(home)} event {i}: {what}"
for home in sys.argv[1:]:
    plan_path = os.path.join(home, "plan.jsonl")
    if not os.path.isfile(plan_path):
        miss(home, 0, "no plan.jsonl")
        continue
    with open(plan_path) as f:
        plan = [json.loads(l) for l in f if l.strip()]
    db = sqlite3.connect(f"file:{home}/.local/share/kw/kw.db?mode=ro", uri=True)
    for i, p in enumerate(plan, 1):
        total += 1
        ev = db.execute("SELECT date, time FROM event WHERE id=?", (i,)).fetchone()
        if ev is None:
            miss(home, i, "no event row"); continue
        got, want = {"date": ev[0], "time": ev[1]}, {"date": p["date"], "time": p["time"]}
        if p["kind"] == "pomodoro":
            r = db.execute("SELECT t.duration, g.name FROM timebox t JOIN tag g ON g.id=t.tag_id"
                           " WHERE t.id=?", (i,)).fetchone()
            got.update(zip(("secs", "tag"), r or (None, None)))
            want.update(secs=p["secs"], tag=p["tag"])
        else:
            r = db.execute("SELECT c.name, s.name, x.elapsed_time_in_secs, b.module_count, b.module_names"
                           " FROM executed x JOIN command_label c ON c.id=x.command_label_id"
                           " JOIN status s ON s.id=x.status_id LEFT JOIN build_modules b ON b.id=x.id"
                           " WHERE x.id=?", (i,)).fetchone()
            got.update(zip(("kind", "status", "secs"), (r or (None,) * 3)[:3]))
            want.update(kind=p["kind"], status=p["status"], secs=p["secs"])
            if p["kind"] in ("build", "deploy", "modules_deploy"):
                got.update(zip(("count", "names"), (r or (None,) * 5)[3:]))
                want.update(count=len(p["modules"]),
                            names=",".join(sorted(n.upper() for n in p["modules"])))
        diff = {k: (got.get(k), v) for k, v in want.items() if got.get(k) != v}
        if diff:
            miss(home, i, f"{p['kind']} (got, want) {str(diff)[:200]}")
print(bad, total, first)
PY
}
# Python's sorted() matches kw's `sort` only because seeding runs kw under LC_ALL=C (byte order).
read -r seed_bad seed_total seed_first <<< "$(seed_mismatches $(homes))"
check "seeding: every install's plan.jsonl line i == its kw.db event i (${seed_bad:-?} of ${seed_total:-?} differ${seed_first:+; first: $seed_first})" \
  test "${seed_bad:-x}" = 0 -a "${seed_total:-0}" -gt 0

stage "3. collection and storage"
for h in $(by_role never); do
  check "$(basename "$h"): never opted in, nothing marked sent" test "$(local_sent "$h")" = 0
  rc="$(cat "$h/upload1.rc" 2> /dev/null)"
  check "$(basename "$h"): kw telemetry upload refused, exit 3 (got $rc)" test "$rc" = 3
done
for h in $(by_role in-nohistory); do
  b="$(basename "$h")"
  kdb="$h/.local/share/kw/kw.db"
  iid="$(instance_id "$h")"
  excl="$(sqlite3 "$kdb" 'SELECT COUNT(*) FROM event WHERE sent_at=-1')"
  sent="$(local_sent "$h")"
  srows="$(sink_rows_of "$h")"
  gst="$(cat "$h/gate_status.txt" 2> /dev/null)"
  check "$b: opted in without history: the gate-spawned upload finished ($(cat "$h/gate_upload.txt" 2> /dev/null)) with last_status $gst" \
    test "$(cat "$h/gate_upload.txt" 2> /dev/null)" = "done" -a "$gst" = ok
  check "$b: excluded history kept locally ($excl events with sent_at=-1)" test "$excl" -gt 0
  check "$b: its sink rows ($srows) == its locally sent-marked records ($sent)" test "$srows" = "$sent" -a "$sent" -gt 0
  local_ids="$(sqlite3 "$kdb" 'SELECT id FROM event WHERE sent_at>0 ORDER BY id' | tr '\n' ' ')"
  sink_ids="$(sqlite3 -readonly "$DB" "SELECT DISTINCT event_id FROM log_record WHERE service_instance_id='$iid' ORDER BY event_id" | tr '\n' ' ')"
  check "$b: its sink event ids ($sink_ids) == its local sent ids ($local_ids)" test "$sink_ids" = "$local_ids"
  excl_ids="$(sqlite3 "$kdb" "SELECT group_concat(id) FROM event WHERE sent_at=-1")"
  leaked="$(sqlite3 -readonly "$DB" "SELECT COUNT(*) FROM log_record WHERE service_instance_id='$iid' AND event_id IN (${excl_ids:-NULL})")"
  check "$b: none of its excluded (sent_at=-1) events is at the sink ($leaked rows)" test "$leaked" = 0
  early="$(sqlite3 "$kdb" 'SELECT COUNT(*) FROM event WHERE sent_at>0 AND id <= (SELECT MAX(id) FROM event WHERE sent_at=-1)')"
  check "$b: every sent id is above the last excluded id, no pre-opt-in event sent ($early not)" test "$early" = 0
done
expected="$(total_local_sent)"
got="$(sink_count)"
check "sink log_record rows ($got) == locally sent-marked records ($expected)" test "$got" = "$expected" -a "$expected" -gt 0
check "records the sink received ($(sink_received)) == locally sent-marked records ($expected): nothing sent twice" \
  test "$(sink_received)" = "$expected"
outs=""
for h in $(by_role in-history) $(by_role in-nohistory); do outs="$outs$(kw_in "$h" telemetry upload 2>&1 | tail -n 1)"$'\n'; done
check "second upload on every opted-in install (with and without history): nothing to send, count unchanged" \
  bash -c '! grep -v "nothing to send" <<<"$1" | grep -q .' _ "$(sed '/^$/d' <<< "$outs")"
check "sink count unchanged after second upload, nothing received" \
  test "$(sink_count)" = "$got" -a "$(sink_received)" = "$expected"
read -r mod_rows mod_bad <<< "$(sqlite3 -readonly -separator ' ' "$DB" "
  WITH m AS (SELECT json_extract(attributes,'\$.\"kw.build_modules.module_count\"') AS c,
                    json_extract(attributes,'\$.\"kw.build_modules.module_names\"') AS n
             FROM log_record WHERE body='build_modules')
  SELECT COUNT(*), COALESCE(SUM(CAST(c AS INTEGER) IS NOT length(n) - length(replace(n,',','')) + 1),0) FROM m WHERE n <> ''")"
check "sink build_modules records with module names ($mod_rows): module_count == number of names in all but $mod_bad" \
  test "${mod_bad:-x}" = 0 -a "${mod_rows:-0}" -gt 0
# The sink's own week expression (Monday date of time_unix_nano, UTC); END 2026-11-29 is in week 2026-11-23.
SINK_WEEK="date((time_unix_nano - ((time_unix_nano % 1000000000) + 1000000000) % 1000000000) / 1000000000, 'unixepoch', 'weekday 0', '-6 days')"
seeded=0 late_wk=0 late_first=""
for h in $(homes); do
  np="$(grep -c . "$h/plan.jsonl" 2> /dev/null)"
  read -r n l f <<< "$(sqlite3 -readonly -separator ' ' "$DB" "
    SELECT COUNT(*), COALESCE(SUM($SINK_WEEK > '2026-11-23'),0),
           (SELECT 'event ' || event_id || ' ' || body || ' week ' || $SINK_WEEK FROM log_record
            WHERE service_instance_id='$(instance_id "$h")' AND event_id <= ${np:-0} AND $SINK_WEEK > '2026-11-23'
            ORDER BY event_id LIMIT 1)
    FROM log_record WHERE service_instance_id='$(instance_id "$h")' AND event_id <= ${np:-0}")"
  seeded=$((seeded + ${n:-0}))
  late_wk=$((late_wk + ${l:-0}))
  [ -z "$f" ] || late_first="${late_first:-$(basename "$h") $f}"
done
check "sink records of seeded events ($seeded) all in a week <= END's week 2026-11-23 ($late_wk later${late_first:+; first: $late_first})" \
  test "$late_wk" = 0 -a "$seeded" -gt 0

stage "3b. example exclusion (user's per-field choice)"
XKEY="kw.build_modules.module_names"
xh=""
for h in $(homes); do [ -f "$h/exclude_fields.txt" ] && xh="$h" && break; done
if [ -z "$xh" ]; then
  fail "example exclusion: no install was given exclude_fields"
else
  xid="$(instance_id "$xh")"
  echo "  example exclusion: $(basename "$xh") (service_instance_id $xid) has exclude_fields=$XKEY"
  check "example exclusion: that install has build_modules records at the sink" \
    test "$(sqlite3 -readonly "$DB" "SELECT COUNT(*) FROM log_record WHERE service_instance_id='$xid' AND body='build_modules'")" -gt 0
  check "example exclusion: none of them carries $XKEY" \
    test "$(sqlite3 -readonly "$DB" "SELECT COUNT(*) FROM log_record WHERE service_instance_id='$xid' AND json_extract(attributes,'\$.\"$XKEY\"') IS NOT NULL")" = 0
  check "at least one other install has $XKEY at the sink" \
    test "$(sqlite3 -readonly "$DB" "SELECT COUNT(*) FROM log_record WHERE service_instance_id<>'$xid' AND json_extract(attributes,'\$.\"$XKEY\"') IS NOT NULL")" -gt 0
fi

stage "4. sink down -> exit 5 -> recovery -> each row once (D23)"
h="$(by_role in-history | sed -n 3p)"
(cd "$h/linux" && echo CONFIG_DEMO=m > .config && kw_in "$h" build > /dev/null 2>&1 && kw_in "$h" build > /dev/null 2>&1)
pend="$(local_pending "$h")"
before="$(sink_count)"
dc stop sink > /dev/null 2>&1
kw_in "$h" telemetry upload > "$WORK/down.log" 2>&1
rc=$?
check "sink down: upload exits 5 (got $rc), pending stays $pend" test "$rc" = 5 -a "$(local_pending "$h")" = "$pend" -a "$pend" -ge 2
dc start sink > /dev/null 2>&1
wait_http "$SINK/healthz" || die "sink did not come back"
kw_in "$h" telemetry upload > "$WORK/up.log" 2>&1
rc=$?
check "after recovery: upload exits 0 (got $rc), pending 0" test "$rc" = 0 -a "$(local_pending "$h")" = 0
check "sink holds exactly the sent-marked records, each received once" \
  test "$(sink_count)" = "$(total_local_sent)" -a "$(sink_count)" -gt "$before" -a "$(sink_received)" = "$(total_local_sent)"

stage "4b. uploads started by kw's gate (no \`kw telemetry upload\`): both triggers"
gate_check()
{ # gate_check <home> <trigger>: run a non-exempt command that records nothing, wait, check the result
  local h="$1" b
  b="$(basename "$h")"
  kw_in "$h" backup -h > /dev/null 2>&1
  wait_upload "$h" || {
    fail "$b ($2): gate-spawned upload did not finish within 95 s"
    return
  }
  check "$b ($2): last_status $(state_val "$h" last_status), pending $(local_pending "$h")" \
    test "$(state_val "$h" last_status)" = ok -a "$(local_pending "$h")" = 0
  check "$b ($2): its sink rows ($(sink_rows_of "$h")) == its locally sent-marked records ($(local_sent "$h"))" \
    test "$(sink_rows_of "$h")" = "$(local_sent "$h")"
}
gate_build()
{ # gate_build <home>: one real kw build in the install's fake tree (one pending event)
  (cd "$1/linux" && echo CONFIG_DEMO=m > .config && kw_in "$1" build > /dev/null 2>&1)
}
h="$(by_role in-history | sed -n 2p)"
# Set after the build: with interval 1 s the build's own gate would already spawn.
gate_build "$h"
kw_in "$h" telemetry config --set-upload-interval 1 --set-upload-backoff 1 > /dev/null 2>&1
sleep 2
bs="$(cfg_val "$h" batch_size 500)"
check "$(basename "$h") (time): pending $(local_pending "$h") > 0, below batch_size $bs, no spawn yet" \
  test "$(local_pending "$h")" -gt 0 -a "$(local_pending "$h")" -lt "$bs" -a ! -e "$h/.local/state/kw/telemetry.spawn"
echo "  trigger exercised on $(basename "$h"): time since last send (upload_interval=1 s elapsed)"
gate_check "$h" time
h="$(by_role in-history | sed -n 4p)"
BATCH=3
kw_in "$h" telemetry config --set-batch-size "$BATCH" --set-upload-backoff 1 > /dev/null 2>&1
for _ in $(seq "$BATCH"); do gate_build "$h"; done
sleep 2
since=$(($(date +%s) - $(state_val "$h" last_success_at)))
ui="$(cfg_val "$h" upload_interval 86400)"
check "$(basename "$h") (batch): pending $(local_pending "$h") >= batch_size $BATCH, last send ${since} s ago < upload_interval $ui, no spawn yet" \
  test "$(local_pending "$h")" -ge "$BATCH" -a "$since" -lt "$ui" -a ! -e "$h/.local/state/kw/telemetry.spawn"
echo "  trigger exercised on $(basename "$h"): full batch ($BATCH pending, upload_interval not elapsed)"
gate_check "$h" batch
check "after the gate uploads: sink rows ($(sink_count)) and records received ($(sink_received)) == locally sent-marked records ($(total_local_sent))" \
  test "$(sink_count)" = "$(total_local_sent)" -a "$(sink_received)" = "$(total_local_sent)"
late=0 leaked=0 leak_at=""
for h in $(homes); do
  np="$(grep -c . "$h/plan.jsonl" 2> /dev/null)"
  read -r n l <<< "$(sqlite3 -readonly -separator ' ' "$h/.local/share/kw/kw.db" \
    "SELECT COUNT(*), COALESCE(SUM(date < '$RUN_DAY'),0) FROM event WHERE id > ${np:-0}")"
  late=$((late + ${n:-0}))
  [ "${l:-1}" = 0 ] || { leaked=$((leaked + ${l:-1})); leak_at="${leak_at:-$(basename "$h")}"; }
done
check "events after seeding ($late) are all dated on or after the run's start day $RUN_DAY, no fake clock left ($leaked not${leak_at:+, first in $leak_at})" \
  test "$leaked" = 0 -a "$late" -gt 0
trips="$(for t in "$WORK"/homes/h*/tripwire.log; do [ -e "$t" ] && echo "$(basename "$(dirname "$t")"): $(sort -u "$t" | paste -sd, -)"; done | paste -sd';' -)"
check "no install ran a tripwire stub${trips:+ ($trips)}" test -z "$trips"

if [ "$SKIP_RETRIEVAL" = 1 ]; then
  stage "5. retrieval: skipped (--skip-retrieval)"
else
  stage "5. retrieval through /analysis/schemas and /analysis/query"
  Q="$WORK/q"
  mkdir -p "$Q"
  get()
  { # get <file> <path> [curl args...]: keep the raw response in $Q/<file> and print it
    curl -fsS --get -o "$Q/$1" "$SINK$2" "${@:3}" && cat "$Q/$1"
  }
  get schemas.json /analysis/schemas > /dev/null || fail "GET /analysis/schemas"
  for k in executed build_modules timebox; do
    get "attributes_$k.json" "/analysis/schema/$k/attributes" > /dev/null || fail "GET /analysis/schema/$k/attributes"
  done
  attrs="$(cat "$Q/attributes_build_modules.json" 2> /dev/null)"
  check "build_modules attributes show kw.build_modules.module_names (no filter exists; kw_tele sends it unless the user excludes it)" \
    bash -c 'grep -q "kw.build_modules.module_names" <<<"$1"' _ "$attrs"
  # name, then the /analysis/query parameters (no spaces inside a value).
  # deploy and modules_deploy also write build_modules rows (as real kw); the module queries keep builds only (D57).
  QUERIES=(
    "executed_command_week schema=executed by=kw.executed.command_label measure=kw.executed.elapsed_time_in_secs bucket=week"
    "build_modules_count schema=build_modules join=executed by=kw.build_modules.module_count where=kw.executed.command_label:build"
    "timebox_tag_week schema=timebox by=kw.timebox.tag bucket=week"
    "build_modules_by_status schema=build_modules join=executed by=kw.executed.status measure=kw.build_modules.module_count where=kw.executed.command_label:build"
    "executed_by_install schema=executed bucket=install"
    "build_modules_by_install schema=build_modules bucket=install"
    "build_modules_names_by_status schema=build_modules join=executed by=kw.build_modules.module_names,kw.executed.status where=kw.executed.command_label:build"
  )
  for q in "${QUERIES[@]}"; do
    read -r name params <<< "$q"
    args=()
    for p in $params; do args+=(--data-urlencode "$p"); done
    get "query_$name.json" /analysis/query "${args[@]}" > /dev/null || fail "GET /analysis/query $params"
  done
  g1="$(cat "$Q/query_executed_command_week.json" 2> /dev/null)"
  g4="$(cat "$Q/query_build_modules_by_status.json" 2> /dev/null)"
  nq="$(find "$Q" -maxdepth 1 -name 'query_*.json' | wc -l)"
  # The export prints these responses; a truncated one would print a partial table.
  check "all ${#QUERIES[@]} query responses present ($nq) and none truncated (under the sink's group limit)" \
    python3 -c 'import glob,json,sys; fs=glob.glob(sys.argv[1]+"/query_*.json"); sys.exit(len(fs)!=int(sys.argv[2]) or any(json.load(open(f))["truncated"] for f in fs))' "$Q" "${#QUERIES[@]}"
  # Fetched outside $Q, so the export's file list stays unchanged.
  deploys="$(curl -fsS --get "$SINK/analysis/query" --data-urlencode schema=build_modules \
    --data-urlencode join=executed --data-urlencode by=kw.executed.command_label 2> /dev/null |
    python3 -c 'import json,sys; print(sum(g["records"] for g in json.load(sys.stdin)["groups"] if g["kw.executed.command_label"] in ("deploy","modules_deploy")))' 2> /dev/null)"
  check "deploy-side build_modules rows reach the sink (${deploys:-?} rows from deploy or modules_deploy)" \
    test "${deploys:-0}" -gt 0
  check "modules vs failures (builds only, build_modules join executed by status): both a success and a failure group" \
    python3 -c 'import json,sys; s={x["kw.executed.status"] for x in json.loads(sys.argv[1])["groups"]}; sys.exit(0 if {"success","failure"}<=s else 1)' "${g4:-$EMPTY}"
  echo "  executed by command_label (per week), first groups:"
  python3 -c 'import json,sys
for g in json.loads(sys.argv[1])["groups"][:4]:
    print("   ", g["week"], g["kw.executed.command_label"], "records", g["records"], "installs", g["installs"], "measured", g["measured"], "mean_secs", round(g["mean"], 1))' "${g1:-$EMPTY}" 2> /dev/null
fi

if [ -n "$EXPORT" ]; then
  stage "6. export (MOCK data) to $EXPORT"
  rev()
  {
    local r
    r="$(git -C "$1" rev-parse HEAD 2> /dev/null)" || r=unknown
    [ -n "$(git -C "$1" status --porcelain --untracked-files=no 2> /dev/null)" ] && r="$r (dirty)"
    echo "$r"
  }
  mkdir -p "$EXPORT" || die "cannot create $EXPORT"
  written="$(python3 - "$Q" "$EXPORT" << 'PY'
import csv, json, os, shutil, sys

src, out = sys.argv[1:3]
STATS = ["measured", "non_numeric", "sum", "mean", "min", "max"]


def load(name):
    base = name[: -len(".json")]
    shutil.copyfile(os.path.join(src, name), os.path.join(out, base + ".raw.json"))
    with open(os.path.join(src, name), encoding="utf-8") as f:
        doc = json.load(f)
    with open(os.path.join(out, name), "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(base + ".raw.json")
    print(name)
    return doc


def write_csv(name, header, rows):
    with open(os.path.join(out, name), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    print(name)


doc = load("schemas.json")
write_csv("schemas.csv", ["schema", "records", "installs"],
          [[s["schema"], s["records"], s["installs"]] for s in doc["schemas"]])
for k in ("executed", "build_modules", "timebox"):
    doc = load(f"attributes_{k}.json")
    write_csv(f"attributes_{k}.csv", ["name", "records"], [[a["name"], a["records"]] for a in doc["attributes"]])
for f in sorted(os.listdir(src)):
    if not f.startswith("query_"):
        continue
    doc = load(f)
    name = f[len("query_"):-len(".json")]
    rest = doc["bucket"] + ["records", "installs"] + (STATS if doc["measure"] is not None else [])
    if doc["keyed"]:
        # A by name collides with a group field, so the sink nests the attribute values under "key".
        header = [f"key.{n}" for n in doc["by"]] + rest
        rows = [[g["key"].get(n) for n in doc["by"]] + [g.get(c) for c in rest] for g in doc["groups"]]
    else:
        header = doc["by"] + rest
        rows = [[g.get(c) for c in header] for g in doc["groups"]]
    write_csv(f"{name}.csv", header, rows)
PY
)" || fail "export: JSON/CSV files"
  {
    echo "MOCK DATA: seeded usage planned by validacao/mockdata.py and written by real kw calls (validacao/seed.py, fake clock, stub make/ssh/rsync/scp) in simulated installs; it says nothing about real kw users."
    echo "date_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "files: <name>.raw.json = the server's response bytes unchanged; <name>.json = the same, indented (key order as served); <name>.csv = one row per group"
    echo "kworkflow: $(rev "$KW_REPO")"
    echo "kworkflow branch: $(git -C "$KW_REPO" rev-parse --abbrev-ref HEAD 2> /dev/null || echo unknown)"
    echo "kw_telemetry: $(rev "$KW_TELEMETRY")"
    echo "tcc-public: $(rev "$TCC")"
    echo "seed: $SEED"
    echo "installs: $(homes | wc -l)"
    for r in in-history in-nohistory never; do echo "role $r: $(by_role "$r" | wc -l)"; done
    echo "schemas.json: GET /analysis/schemas"
    for k in executed build_modules timebox; do echo "attributes_$k.json: GET /analysis/schema/$k/attributes"; done
    for q in "${QUERIES[@]}"; do
      read -r name params <<< "$q"
      [ -f "$EXPORT/query_$name.json" ] || continue
      echo "query_$name.json, $name.csv: GET /analysis/query?$(tr ' ' '&' <<< "$params")"
    done
    echo "files written by this run:"
    sed 's/^/  /' <<< "$written"
    echo "  manifest.txt"
  } > "$EXPORT/manifest.txt" || fail "export: manifest.txt"
  echo "  wrote $(($(grep -c . <<< "$written") + 1)) files"
fi

stage "summary"
echo "  installs: $(homes | wc -l) (roles: $(for h in $(homes); do role "$h"; done | sort | uniq -c | tr '\n' ' '))"
echo "  records in sink: $(sink_count); log_record_raw: $(sqlite3 -readonly "$DB" 'SELECT COUNT(*) FROM log_record_raw')"
if [ "$FAILS" -eq 0 ]; then
  echo "RESULT: all checks passed (usage data is MOCK)"
else
  echo "RESULT: $FAILS check(s) FAILED"
  exit 1
fi
