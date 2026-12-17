#!/usr/bin/env bash
# What kw's telemetry gate adds to a kw command, measured with hyperfine in a container; see README.md.
# usage: validacao/custo.sh
# env:   ROUNDS (10), N (timed runs per state and round, 300), SEED (state order, 20261128),
#        KW_TELEMETRY (kw_telemetry checkout; default: the kw_telemetry submodule),
#        KW_REPO (kworkflow checkout on branch telemetry; default: the kworkflow submodule)
set -euo pipefail

VAL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TCC="$(cd "$VAL/.." && pwd)"
IMAGE=kwvalidacao-custo
ROUNDS="${ROUNDS:-10}"
N="${N:-300}"
SEED="${SEED:-20261128}"
die()
{
  echo "$1" >&2
  exit 2
}
# Printed only for a directory that is itself a git checkout and that the host's git can read.
code_version()
{ # code_version <name> <dir>
  local rev
  [[ -e "$2/.git" ]] || return 0
  rev="$(git -C "$2" rev-parse --short HEAD 2> /dev/null)" || return 0
  # --no-optional-locks keeps git status from rewriting the index of the checkout.
  if [[ -n "$(git --no-optional-locks -C "$2" status --porcelain 2> /dev/null)" ]]; then
    rev+=' dirty'
  fi
  echo "CODE $1 $rev"
}

# Quartiles and standard deviations need at least two samples.
[[ "$ROUNDS $N $SEED" =~ ^[0-9]+\ [0-9]+\ [0-9]+$ && $ROUNDS -ge 2 && $N -ge 2 ]] ||
  die "ROUNDS, N and SEED must be integers, ROUNDS and N at least 2"
command -v docker > /dev/null || die "missing: docker"

KW_TELEMETRY="${KW_TELEMETRY:-$TCC/kw_telemetry}"
[ -f "$KW_TELEMETRY/kw_tele/build.sh" ] ||
  die "kw_telemetry not found at $KW_TELEMETRY: run git submodule update --init, or set KW_TELEMETRY"
KW_REPO="${KW_REPO:-$TCC/kworkflow}"
[[ -x "$KW_REPO/kw" && -f "$KW_REPO/src/lib/telemetry.sh" ]] ||
  die "kworkflow with telemetry not found at $KW_REPO: run git submodule update --init, or set KW_REPO"
# docker -v takes a relative path for a volume name.
KW_REPO="$(cd "$KW_REPO" && pwd)"
KW_TELEMETRY="$(cd "$KW_TELEMETRY" && pwd)"

# No build context: the image takes nothing from the checkouts. stdout is left for the results.
docker build -t "$IMAGE" - < "$VAL/custo.Dockerfile" >&2
code_version kw "$KW_REPO"
code_version kw_tele "$KW_TELEMETRY"
# The host's uid reads the checkouts whatever their permissions are. Without the process-group setting, the init
# passes Ctrl-C to bash alone, which then carries on with the run.
docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 --user "$(id -u):$(id -g)" \
  -e ROUNDS="$ROUNDS" -e N="$N" -e SEED="$SEED" \
  -v "$KW_REPO:/src/kw:ro" \
  -v "$KW_TELEMETRY/kw_tele:/src/kw_tele:ro" \
  -v "$VAL/custo-inner.sh:/custo-inner.sh:ro" \
  "$IMAGE" bash /custo-inner.sh
