#!/usr/bin/env bash
# One simulated kw user with an isolated HOME, real kw (repo mode) and real kw_tele on PATH.
# usage: install.sh <idx> <N>   env: VAL, KW_REPO, WORK, COLLECTOR_PORT, SEED; function wait_upload (run.sh exports it)
set -uo pipefail
i="$1"
n="$2"
kwrepo="$KW_REPO"
H="$WORK/homes/h$(printf %02d "$i")"
rm -rf "$H"
mkdir -p "$H/bin" "$H/.config/kw" "$H/.local/share/kw" "$H/.local/state/kw" "$H/stub"
ln -s "$kwrepo/kw" "$H/bin/kw"
ln -s "$WORK/bin/kw_tele" "$H/bin/kw_tele"
sqlite3 "$H/.local/share/kw/kw.db" < "$kwrepo/database/kwdb.sql"
sed "s#^endpoint=.*#endpoint=http://127.0.0.1:${COLLECTOR_PORT}/v1/logs#" \
  "$kwrepo/etc/telemetry.config" > "$H/.config/kw/telemetry.config"

# Fake kernel tree; stubs first on PATH for every kw call, so kw's real build/deploy/pomodoro paths run
# without a kernel, a target machine or root (see stubs/). Tripwire stubs log to $H/tripwire.log.
T="$H/linux"
mkdir -p "$T"/{Documentation,arch/x86_64/boot,include,drivers,fs,init,ipc,kernel,lib,scripts}
for f in COPYING CREDITS Kbuild MAINTAINERS Makefile README; do touch "$T/$f"; done
echo mock > "$T/arch/x86_64/boot/bzImage"
for s in make ssh rsync scp sleep; do cp "$VAL/stubs/$s" "$H/stub/$s"; done
real_date="$(command -v date)"
[ -n "$real_date" ] && [ "${real_date#"$H/stub/"}" = "$real_date" ] || {
  echo "install $i: no host date outside $H/stub" >&2; exit 1
}
sed "s|@REAL_DATE@|$real_date|g" "$VAL/stubs/date" > "$H/stub/date"
for s in sudo kernel-install update-grub grub-mkconfig grub2-mkconfig grub-reboot update-initramfs dracut \
  mkinitcpio reboot bootctl mount tune2fs ssh-copy-id ssh-keygen lzop pv notify-send paplay; do
  sed "s|@TRIPWIRE_LOG@|$H/tripwire.log|g" "$VAL/stubs/tripwire" > "$H/stub/$s"
done
chmod +x "$H"/stub/*
echo "deploy_default_compression=gzip" > "$H/.config/kw/deploy.config"
: > "$H/mock.log"

# TZ=UTC for every kw/kw_tele call: kw.db stores wall-clock date and time (seeding writes UTC) and kw_tele
# reads them back as local time, so a host zone would shift the history.
kw_env()
{
  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME \
    HOME="$H" KW_TELE_CONFIG="$H/.config/kw/telemetry.config" XDG_CONFIG_DIRS="$H/xdg" \
    KW_DATA_DIR="$H/.local/share/kw" KW_STATE_DIR="$H/.local/state/kw" TZ=UTC \
    PATH="$H/stub:$H/bin:$PATH" "$@"
}

for c in ssh rsync scp make date sleep; do
  [ "$(kw_env sh -c "command -v $c")" = "$H/stub/$c" ] || {
    echo "install $i: $c does not resolve to $H/stub/$c" >&2; exit 1
  }
done

# MOCK history, written by real kw calls on a fake clock (stub date) with stub make/ssh/rsync/scp.
python3 "$VAL/mockdata.py" "$i" "$n" "${SEED:-42}" > "$H/plan.jsonl" 2> "$H/profile.txt" || {
  echo "install $i: mockdata.py failed" >&2; exit 1
}
kw_env env TZ=UTC LC_ALL=C KW_FAKE_CLOCK="$H/fake_clock" \
  python3 "$VAL/seed.py" "$H" "$H/plan.jsonl" >> "$H/mock.log" 2>&1 || {
  echo "install $i: seeding failed (see $H/mock.log)" >&2; exit 1
}

role=in-history
if [ "$i" -ge $((n - 3)) ]; then
  role=never
elif [ "$i" -eq $((n - 4)) ]; then
  role=in-nohistory
fi
case "$role" in
  in-history)
    kw_env kw telemetry opt-in --include-history > "$H/optin.log" 2>&1
    # Example exclusion: the lowest-index opted-in install with build_modules rows excludes one field.
    if [ "$i" -eq 0 ] && [ "$(sqlite3 "$H/.local/share/kw/kw.db" 'SELECT COUNT(*) FROM build_modules')" -gt 0 ]; then
      echo "exclude_fields=kw.build_modules.module_names" >> "$H/.config/kw/telemetry.config"
      echo "kw.build_modules.module_names" > "$H/exclude_fields.txt"
    fi
    kw_env kw telemetry upload > "$H/upload1.log" 2>&1
    echo "upload exit $?" >> "$H/mock.log"
    ;;
  in-nohistory)
    kw_env kw telemetry opt-in > "$H/optin.log" 2>&1
    # Recorded after consent, so it must be sent. With no telemetry.state yet, kw's gate spawns a
    # background upload here; wait for it so the explicit upload below does not race it.
    (cd "$T" && kw_env kw build > "$H/real_build2.log" 2>&1)
    if wait_upload "$H"; then echo "done" > "$H/gate_upload.txt"; else echo timeout > "$H/gate_upload.txt"; fi
    # Saved now: the explicit upload below rewrites last_status.
    sed -n 's/^last_status=//p' "$H/.local/state/kw/telemetry.state" 2> /dev/null | head -n 1 > "$H/gate_status.txt"
    kw_env kw telemetry upload > "$H/upload1.log" 2>&1
    echo "upload exit $?" >> "$H/mock.log"
    ;;
  never)
    kw_env kw telemetry opt-out > "$H/optin.log" 2>&1
    kw_env kw telemetry upload > "$H/upload1.log" 2>&1
    echo $? > "$H/upload1.rc"
    ;;
esac
echo "$role" > "$H/role.txt"
