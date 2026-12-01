#!/usr/bin/env python3
"""MOCK usage plan for one simulated install. Prints one JSON object per kw call (build, deploy,
modules_deploy, list, uninstall, pomodoro) in the order seed.py runs them through the real kw, so every
history row in the install's kw.db is written by kw itself. All values are random (seeded) and say nothing
about real kw users. The record shapes are a demonstration of the pipeline, not a choice of which data kw
collects.
Module names come from module_names.txt (real Linux module names with a silly twist, mock only). A fixed set
of 5 of them, drawn from the seed alone and the same in every install, is "failure-prone": a build or deploy
whose modules include one fails more often. This module<->failure link is injected on purpose, so the validation's
per-module failure query has a known answer; it says nothing about real kw.
usage: mockdata.py <idx> <N> [seed]   -> JSON Lines on stdout; profile summary on stderr
"""
import datetime, json, os, random, sys

idx, n = int(sys.argv[1]), int(sys.argv[2])
seed = int(sys.argv[3]) if len(sys.argv) > 3 else 42
rng = random.Random(seed * 1000 + idx)
END = datetime.date(2026, 11, 29)   # fixed, so a rerun of the same seed gives the same history

with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "module_names.txt"), encoding="utf-8") as f:
    POOL = sorted(l.strip() for l in f if l.strip() and not l.startswith("#"))
# A separate Random so the set is the same in every install and the per-install rng is not consumed.
PRONE = random.Random(seed).sample(POOL, 5)
OTHER = [m for m in POOL if m not in PRONE]
P_PRONE_IN_RUN = 0.07
P_FAIL_BUILD_PRONE, P_FAIL_BUILD = 0.60, 0.03
P_FAIL_DEPLOY_PRONE, P_FAIL_DEPLOY = 0.40, 0.02
P_FAIL_STATS = 0.08

grp = idx % 3                       # 0 heavy builder, 1 light config, 2 mixed
if idx in (1, 2):
    modules = lambda: 0              # installs without a .config
elif idx in (0, 3, 6):
    modules = lambda: rng.randint(520, 700)          # installs with many modules
elif grp == 0:
    modules = lambda: rng.randint(200, 480)
elif grp == 1:
    modules = lambda: rng.choice([rng.randint(10, 49), rng.randint(60, 190)])
else:
    modules = lambda: rng.randint(100, 330)

weeks_active = rng.randint(2, 8)    # installs differ in how long they have been around
join_day = rng.randint(0, 7 * (8 - weeks_active) + 6) if idx % 5 == 0 else 0   # some join late
other = []                          # (label, mean_secs, runs)
if grp in (0, 2):
    other.append(("deploy", 45, rng.randint(2, 10)))
if grp == 1:
    other.append(("list", 2, rng.randint(2, 8)))
if idx in (2, 5):
    other.append(("uninstall", 12, rng.randint(1, 3)))
if idx % 7 == 3:
    other.append(("modules_deploy", 30, rng.randint(1, 4)))
pomo_tag = "rare-tag" if idx in (4, 5, 7) else ("kernel" if idx % 2 == 0 else None)

def day():
    back = rng.randint(1, 7 * weeks_active)
    back = max(1, back - join_day) if join_day else back
    return (END - datetime.timedelta(days=back - 1)).isoformat()

def hms():
    return "%02d:%02d:%02d" % (rng.randint(8, 22), rng.randint(0, 59), rng.randint(0, 59))

def draw_modules(cnt):
    if not cnt:
        return []
    mods = [m for m in PRONE if rng.random() < P_PRONE_IN_RUN][:cnt]
    return mods + rng.sample(OTHER, cnt - len(mods))

def status(mods, p_prone, p_other):
    return "failure" if rng.random() < (p_prone if set(PRONE).intersection(mods) else p_other) else "success"

def event(kind, **fields):
    return {"kind": kind, "date": day(), "time": hms(), **fields}

out = []
nb = rng.randint(4, 22)
for _ in range(nb):
    cnt = modules()
    secs = max(1, int(rng.lognormvariate(0, 0.35) * (60 + cnt * 1.1)))
    mods = draw_modules(cnt)
    out.append(event("build", status=status(mods, P_FAIL_BUILD_PRONE, P_FAIL_BUILD), secs=secs, modules=mods))
for label, mean, runs in other:
    for _ in range(runs):
        secs = max(0, int(rng.expovariate(1 / mean)))
        if label in ("deploy", "modules_deploy"):
            mods = draw_modules(modules())
            out.append(event(label, status=status(mods, P_FAIL_DEPLOY_PRONE, P_FAIL_DEPLOY), secs=secs, modules=mods))
        else:
            st = "failure" if rng.random() < P_FAIL_STATS else "success"
            out.append(event(label, status=st, secs=secs))
if pomo_tag:
    for _ in range(rng.randint(2, 9)):
        out.append(event("pomodoro", tag=pomo_tag, secs=rng.choice([900, 1500, 1800])))
out.sort(key=lambda e: (e["date"], e["time"]))
print("\n".join(json.dumps(e) for e in out))
print(f"idx={idx} group={grp} builds={nb} other={[o[0] for o in other]} pomo={pomo_tag} weeks={weeks_active} join_day={join_day} failure_prone={PRONE}", file=sys.stderr)
