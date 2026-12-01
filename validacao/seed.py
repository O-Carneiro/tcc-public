#!/usr/bin/env python3
"""Seed one simulated install's kw.db through real kw calls on a fake clock (MOCK history).
usage: seed.py <home> <plan.jsonl>
Runs under install.sh's kw_env with TZ=UTC, LC_ALL=C and KW_FAKE_CLOCK set, so every kw call finds the
stubs (date, make, ssh, rsync, scp, sleep) first on PATH. Per plan line, in order: set the clock to the
event's date and time, write the fake tree's .config, run the kw command with FAKE_SECS / FAKE_RC, and
require exactly one new row in kw.db's event table. kw's exit code is not the test: only build and full
deploy exit non-zero on a planned failure.
"""
import calendar, datetime, json, os, sqlite3, subprocess, sys, time

home, plan_path = sys.argv[1], sys.argv[2]
tree = os.path.join(home, "linux")
db = os.path.join(home, ".local", "share", "kw", "kw.db")
clock = os.environ["KW_FAKE_CLOCK"]

COMMANDS = {
    "build": ["kw", "build"],
    "deploy": ["kw", "deploy"],
    "modules_deploy": ["kw", "deploy", "--modules"],
    "list": ["kw", "deploy", "--list"],
    "uninstall": ["kw", "deploy", "--uninstall", "6.18.0-demo"],
}


def events():
    con = sqlite3.connect(db)
    try:
        return con.execute("SELECT COUNT(*) FROM event").fetchone()[0]
    finally:
        con.close()


with open(plan_path, encoding="utf-8") as f:
    plan = [json.loads(l) for l in f if l.strip()]

with open(os.path.join(home, "seed.log"), "a", encoding="utf-8") as log:
    for i, e in enumerate(plan, 1):
        at = datetime.datetime.strptime(f"{e['date']} {e['time']}", "%Y-%m-%d %H:%M:%S")
        with open(clock, "w") as f:
            f.write(f"{calendar.timegm(at.timetuple())}\n")
        if "modules" in e:
            with open(os.path.join(tree, ".config"), "w") as f:
                f.writelines(f"CONFIG_{m.upper()}=m\n" for m in e["modules"])
                f.write("CONFIG_BUILTIN=y\n")
        if e["kind"] == "pomodoro":
            cmd = ["kw", "pomodoro", "-t", f"{e['secs']}s", "-g", e["tag"], "-d", "mock"]
        else:
            cmd = COMMANDS[e["kind"]]
        env = dict(os.environ, FAKE_SECS=str(e["secs"]), FAKE_RC="1" if e.get("status") == "failure" else "0")
        before = events()
        log.write(f"== {i} {json.dumps(e)[:200]}\n")
        log.flush()
        rc = subprocess.run(cmd, cwd=tree, env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log).returncode
        after = events()
        # The pomodoro row is written by kw's background timer thread, so it may land a moment later.
        deadline = time.monotonic() + 10
        while e["kind"] == "pomodoro" and after == before and time.monotonic() < deadline:
            time.sleep(0.05)
            after = events()
        if after != before + 1:
            sys.exit(f"seed.py: event {i} ({e['kind']} {e['date']} {e['time']}) added {after - before} rows "
                     f"(kw exit {rc}); see {home}/seed.log")
os.remove(clock)
