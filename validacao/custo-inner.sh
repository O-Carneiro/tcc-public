#!/usr/bin/env bash
# Runs inside the container of custo.sh: /src/kw and /src/kw_tele are read-only, so kw is copied.
# shellcheck disable=SC2016  # the sed pattern and the wrapper script are literal text
set -euo pipefail

WARMUP=10
STATES=(s1 s2 s3 s3b s4)

die()
{
  echo "FATAL: $1" >&2
  exit 1
}

cp -a /src/kw /tmp/work
cd /tmp/work
export HOME=/tmp/perf
unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_DATA_HOME
mkdir -p "$HOME/.config/kw" "$HOME/.local/state/kw" "$HOME/.local/share/kw" /tmp/bin /tmp/res /tmp/stub /tmp/trace
cfg="$HOME/.config/kw/telemetry.config"
st="$HOME/.local/state/kw/telemetry.state"
db="$HOME/.local/share/kw/kw.db"
sp="$HOME/.local/state/kw/telemetry.spawn"

sqlite3 "$db" < database/kwdb.sql
sqlite3 "$db" "CREATE INDEX event_unsent_idx ON event(id) WHERE sent_at IS NULL"
sqlite3 "$db" "WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<200) INSERT INTO event(date,time) SELECT '2026-01-01','10:00:00' FROM c"
cp -a /src/kw_tele /tmp/ktw
sh /tmp/ktw/build.sh /tmp/bin/kw_tele

# The baseline is the same kw minus the block that sources and calls the gate.
sed '/^  # Plain `.` instead of `include`/,/^  fi$/d' kw > kw.base
if grep -q telemetry_gate kw.base; then die "the baseline still calls telemetry_gate"; fi
# A range whose end never matches deletes to the end of the file.
bash -n kw.base || die "the baseline is not valid bash: the sed removed more than the gate block"
chmod +x kw.base

export PATH=/tmp/bin:$PATH
P0=$PATH
PNOKT=${PATH/\/tmp\/bin:/}
# s4 uses a stub kw_tele: the real one records a failed attempt (no collector here), which puts every later run in
# backoff, so the bench would time the early return instead of the spawn. The stub only counts its starts.
printf '#!/bin/sh\necho x >> /tmp/spawns\n' > /tmp/stub/kw_tele
PSTUB=/tmp/stub:$PNOKT
# The gate silences stderr around its COUNT query, which hides it from xtrace, and ignores its failure. So a sqlite3
# wrapper records the exit status and the answer of that query.
cat > /tmp/trace/sqlite3 << SH
#!/bin/sh
real=$(command -v sqlite3)
SH
cat >> /tmp/trace/sqlite3 << 'SH'
case "$*" in
  *'SELECT COUNT'*) ;;
  *) exec "$real" "$@" ;;
esac
out=$("$real" "$@")
status=$?
echo "$status:$out" >> /tmp/count.log
printf '%s\n' "$out"
exit "$status"
SH
pending=$(sqlite3 "$db" 'SELECT COUNT(*) FROM event WHERE sent_at IS NULL')
[[ $pending == 200 ]] || die "expected 200 pending events in the database, found $pending"
chmod +x /tmp/stub/kw_tele /tmp/trace/sqlite3

yes_cfg()
{
  printf 'telemetry_consent=yes\ninstance_id=abc\nconsented_endpoint=http://localhost:4318/v1/logs\nendpoint=http://localhost:4318/v1/logs\n' > "$cfg"
}

write_state()
{ # write_state <last_attempt_at> <last_success_at>
  printf 'last_attempt_at=%s\nlast_success_at=%s\nconsecutive_failures=0\n' "$1" "$2" > "$st"
}

# Sets the config and state files and PATH. Times are taken now, so that s3b stays inside the backoff.
setup()
{
  local now
  now=$(date +%s)
  PATH=$P0
  rm -f "$sp"
  case $1 in
    base) ;;
    s1) PATH=$PNOKT ;;
    s2) printf 'telemetry_consent=no\n' > "$cfg" ;;
    s3)
      yes_cfg
      write_state $((now - 7200)) $((now - 100))
      ;;
    s3b)
      yes_cfg
      write_state $((now - 30)) $((now - 100))
      ;;
    s4)
      PATH=$PSTUB
      yes_cfg
      write_state 0 0
      ;;
  esac
}

calls()
{ # calls <function>: how many times the xtrace shows it called
  grep -cE "^\++ $1( |\$)" /tmp/xtrace || true
}

spawn_count()
{
  if [[ -f /tmp/spawns ]]; then wc -l < /tmp/spawns; else echo 0; fi
}

# One untimed run of the state, to check that the gate takes the path the state is meant to measure.
check_path()
{ # check_path <state> <round>
  local got want count=no spawn=no
  rm -f /tmp/count.log /tmp/spawns
  # kw's own exit status is not 0 here (see README.md).
  PATH=/tmp/trace:$PATH bash -x ./kw backup --help > /dev/null 2> /tmp/xtrace || true
  [[ -f $sp ]] && spawn=yes
  if [[ $1 == s4 ]]; then
    # The upload starts in the background; let it finish so that it is not counted in the bench.
    for _ in {1..100}; do
      [[ $(spawn_count) -gt 0 ]] && break
      sleep 0.1
    done
    [[ $(spawn_count) -gt 0 ]] || die "r$2 $1: the stub kw_tele never started"
  fi
  # <exit status>:<answer> of each COUNT
  if [[ -f /tmp/count.log ]]; then count=$(paste -sd, /tmp/count.log); fi
  got="gate=$(calls telemetry_gate) config=$(calls telemetry_load_config) read_kv=$(calls telemetry_read_kv)"
  got+=" count=$count spawn=$spawn"
  case $1 in
    s1) want='gate=1 config=0 read_kv=0 count=no spawn=no' ;;
    s2) want='gate=1 config=1 read_kv=1 count=no spawn=no' ;;
    s3) want="gate=1 config=1 read_kv=2 count=0:$pending spawn=no" ;;
    s3b) want='gate=1 config=1 read_kv=2 count=no spawn=no' ;;
    s4) want='gate=1 config=1 read_kv=2 count=no spawn=yes' ;;
  esac
  echo "PATH r$2 $1: $got"
  [[ $got == "$want" ]] || die "r$2 $1 took the wrong path, expected: $want"
}

bench()
{ # bench <state> <round>
  local cmd='./kw backup --help'
  local json="/tmp/res/r$2_$1.json"
  local args=(-i --warmup "$WARMUP" -N --runs "$N" --export-json "$json")
  local spawns
  [[ $1 == base ]] && cmd='./kw.base backup --help'
  [[ $1 == s4 ]] && args+=(--prepare "rm -f $sp")
  rm -f /tmp/spawns
  hyperfine "${args[@]}" "$cmd" > /tmp/hyperfine.log 2>&1 || {
    cat /tmp/hyperfine.log >&2
    die "r$2 $1: hyperfine failed"
  }
  if [[ $1 == s4 ]]; then
    sleep 1
    spawns=$(spawn_count)
    echo "SPAWNS r$2 s4: $spawns of $((N + WARMUP)) runs"
    # A late start can miss the count; fewer than the timed runs means the bench did not time the spawn.
    [[ $spawns -ge $N ]] || die "r$2 s4: the timed runs did not start the upload"
  else
    [[ ! -f $sp ]] || die "r$2 $1: an upload was started during the bench"
  fi
  python3 - "$json" "r$2 $1" << 'PY'
import json, sys
r = json.load(open(sys.argv[1]))['results'][0]
print('RESULT %s median=%.3f mean=%.3f sd=%.3f n=%d ms'
      % (sys.argv[2], r['median'] * 1e3, r['mean'] * 1e3, r['stddev'] * 1e3, len(r['times'])))
PY
}

stamp()
{
  echo "$(cut -d' ' -f1-3 /proc/loadavg) $(date -u +%H:%M:%SZ)"
}

echo "SETTINGS rounds=$ROUNDS runs=$N warmup=$WARMUP seed=$SEED command='kw backup --help' pending_events=200"

for r in $(seq 1 "$ROUNDS"); do
  order=$(python3 -c "import random;s=['base','s1','s2','s3','s3b','s4'];random.Random($SEED+$r).shuffle(s);print(' '.join(s))")
  echo "ROUND $r order: $order load_before: $(stamp)"
  for s in $order; do
    if [[ $s != base ]]; then
      setup "$s"
      check_path "$s" "$r"
    fi
    setup "$s"
    bench "$s" "$r"
  done
  echo "ROUND $r load_after: $(stamp)"
done

# Overhead is the state's median minus the baseline median of the same round.
python3 - "$ROUNDS" "${STATES[@]}" << 'PY'
import json, sys, statistics as S
R = int(sys.argv[1])
med = lambda r, s: json.load(open(f'/tmp/res/r{r}_{s}.json'))['results'][0]['median'] * 1e3
b = [med(r, 'base') for r in range(1, R + 1)]
print('SUMMARY times in ms')
print('SUMMARY base median-of-rounds=%.2f min=%.2f max=%.2f' % (S.median(b), min(b), max(b)))
for s in sys.argv[2:]:
    d = [med(r, s) - med(r, 'base') for r in range(1, R + 1)]
    q1, q2, q3 = S.quantiles(d, n=4, method='inclusive')
    print('SUMMARY %s overhead median=%+.2f q1=%+.2f q3=%+.2f min=%+.2f max=%+.2f per-round=%s'
          % (s, q2, q1, q3, min(d), max(d), ' '.join('%+.2f' % x for x in d)))
PY
