#!/usr/bin/env python3
"""The check-speed guard: how fast `rig check` is, on a ReleaseSafe build
of the compiler, against bench/check/guard.txt. Three gates:

  - instructions: the instructions retired by `rig check` of the
    workload (bench/check/gen.py, `workload`: every generator in one
    program, about the size of Trig's parser), the fewest of 7, more
    than 2% above the baseline fails;
  - passes: each pass's time (`rig check --time`), the best of 7, more
    than 20% and 0.25 ms above its baseline fails. Times move with the
    machine's load, so above a load of 5 (`uptime`'s last minute) this
    gate is skipped, and says so; with `--wait MINUTES`, as in a release,
    it is never skipped: it waits that long at most for a quiet machine,
    and with none it fails, and says what was in the way. Either way it
    names each process over half a CPU that ran beside it, and its share;
  - scaling: for each dimension (modules, variants, fields, functions,
    statements), the instructions of checking a program n and 8n large,
    less those of one of size 1 (what every program costs), give an
    exponent, log(I(8n) / I(n)) / log 8; above 1.15 fails. A pass whose
    time grows with the square of something shows here at once.

Instruction counts come from `/usr/bin/time -l`, so the guard runs on
macOS only. That count includes the kernel's work for the process,
which grows with the machine's load: on a loaded Mac one binary's count
moved 1.8% from run to run, where on Linux its user instructions alone
hold within 0.003%. So the guard takes the fewest of several runs,
the run the load added least to, not the median, and prints the load
beside it: a sustained load still lifts every run a little (at a load
of 4, about 0.6% over a quiet machine's), so a regression found above
a load of 5 says to confirm it on a quieter one. After a change meant to move the baseline (a faster pass, a
new Zig), `--update` writes it, and it is committed.

usage: bench/check/guard.py [--update] [--rig PATH] [--wait MINUTES]

Without --rig it builds the compiler (`zig build -Doptimize=safe`)
into a temporary directory.
"""
import json, math, os, re, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import gen  # noqa: E402

BASE = os.path.join(HERE, "guard.txt")
INSTR_LIMIT = 1.02
PASS_LIMIT = 1.20
PASS_FLOOR_MS = 0.25
LOAD_LIMIT = 5.0
BUSY_CPU = 50.0  # % of one CPU: a process of someone else's above it is named
BUSY_LIMIT = 150.0  # and those together may take this much: one that never rests, no second
EXP_LIMIT = 1.15
# Each dimension's n (scale.py's sizes); the pair is n and 8n.
SCALING = {"modules": 25, "variants": 250, "fields": 250, "funcs": 1000, "stmts": 1000}


def write(d, files):
    os.makedirs(d, exist_ok=True)
    for name, text in files.items():
        with open(os.path.join(d, name), "w") as f:
            f.write(text)
    return d


def instructions(rig, d):
    p = subprocess.run(["/usr/bin/time", "-l", rig, "check", "main.rig"], cwd=d, capture_output=True, text=True)
    m = re.search(r"(\d+)\s+instructions retired", p.stderr)
    if p.returncode != 0 or not m:
        sys.exit("guard: rig check in %s failed: %s" % (d, p.stderr[-400:]))
    return int(m.group(1))


def fewest_instructions(rig, d, n):
    return min(instructions(rig, d) for _ in range(n))


def pass_times(rig, d, n):
    """Each pass's best time of n runs of `rig check --time`, in ms."""
    best = {}
    for _ in range(n):
        p = subprocess.run([rig, "check", "--time", "main.rig"], cwd=d, capture_output=True, text=True)
        if p.returncode != 0:
            sys.exit("guard: rig check --time failed: %s" % p.stderr[-400:])
        for line in p.stderr.splitlines():
            m = re.match(r"^(.*?)\s+([\d.]+) ms$", line)
            if m:
                name = m.group(1).strip().replace(" ", "_")
                best[name] = min(best.get(name, float("inf")), float(m.group(2)))
    return best


def in_the_way():
    """What keeps the machine from being quiet, empty when it is; and the
    busy processes that are not this one's; both as text."""
    why = []
    load = os.getloadavg()[0]
    if load >= LOAD_LIMIT:
        why.append("load %.1f is %.0f or more" % (load, LOAD_LIMIT))
    try:
        t = json.loads(subprocess.run(["ripsaw", "status", "--json"], capture_output=True, text=True).stdout)
        for j in t["jobs"] if t["running"] else []:
            n = j["waiting"] + j["running"]
            if n and str(j["id"]) != os.environ.get("RIPSAW_RUN"):  # the job this guard runs in
                why.append("job %s, %d live or waiting" % (j["label"], n))
    except (OSError, ValueError, KeyError) as e:
        why.append("could not read ripsaw status (%s)" % type(e).__name__)
    ps = subprocess.run(["ps", "-A", "-ww", "-o", "pid=,ppid=,%cpu=,comm="], capture_output=True, text=True).stdout
    rows = [l.split(None, 3) for l in ps.splitlines()]
    parent = {r[0]: r[1] for r in rows}
    own, pid = set(), str(os.getpid())
    while pid in parent and pid not in own:  # this process and what started it
        own.add(pid)
        pid = parent[pid]
    if not own:
        why.append("could not read the list of processes")
    busy = [r for r in rows if r[0] not in own and float(r[2]) > BUSY_CPU]
    names = ", ".join("%s at %s%% of a CPU" % (os.path.basename(r[3]), r[2]) for r in busy)
    total = sum(float(r[2]) for r in busy)
    if total > BUSY_LIMIT:
        why.append("busy processes take %.0f%% of a CPU, more than %.0f%%" % (total, BUSY_LIMIT))
    return ", ".join(why), names or "none"


def pass_times_when_quiet(rig, d, n, minutes):
    """`pass_times` on a machine that is quiet before and after them, and
    ""; or, when it is not within `minutes`, none, and what was in the way."""
    end = time.monotonic() + minutes * 60
    said = -60
    while True:
        why, busy = in_the_way()
        if not why:
            times = pass_times(rig, d, n)
            why, after = in_the_way()
            busy = "before: %s; after: %s" % (busy, after)
        left = end - time.monotonic()
        if not why or left <= 0:
            print("processes over %.0f%% of a CPU beside the passes: %s" % (BUSY_CPU, busy))
            return ({}, why) if why else (times, "")
        if time.monotonic() - said >= 60:
            said = time.monotonic()
            print("passes: waiting, %d min left: %s" % (math.ceil(left / 60), why), flush=True)
        time.sleep(min(5, left))


def build():
    # zig build writes bin/rig in the checkout (ReleaseSafe), whatever the prefix.
    subprocess.run(["zig", "build", "-j2", "-Doptimize=safe"], cwd=ROOT, check=True)
    return os.path.join(ROOT, "bin", "rig")


def read_base():
    base = {}
    for line in open(BASE):
        if line.strip() and not line.startswith("#"):
            k, v = line.split()
            base[k] = float(v)
    return base


def main():
    args = sys.argv[1:]
    if "--help" in args or "-h" in args:
        print(__doc__.strip())
        return
    if sys.platform != "darwin":
        sys.exit("guard: instruction counts come from macOS's /usr/bin/time -l")
    update = "--update" in args
    rig = args[args.index("--rig") + 1] if "--rig" in args else None
    wait = float(args[args.index("--wait") + 1]) if "--wait" in args else None
    with tempfile.TemporaryDirectory() as tmp:
        rig = os.path.abspath(rig) if rig else build()
        work = write(os.path.join(tmp, "workload"), gen.workload())
        now = {"instructions": fewest_instructions(rig, work, 7)}
        load = os.getloadavg()[0]
        times, why = {}, ""
        skipped = wait is None and not update and load >= LOAD_LIMIT
        if wait is not None:
            times, why = pass_times_when_quiet(rig, work, 7, wait)
            why = why and "no quiet machine in %g min: %s" % (wait, why)
        elif not skipped:
            times = pass_times(rig, work, 7)
        if not times and not skipped and not why:
            why = "rig check --time printed none"
        for k, v in times.items():
            now["ms." + k] = v
        exps = {}
        for name, n in SCALING.items():
            fixed = fewest_instructions(rig, write(os.path.join(tmp, "%s_1" % name), gen.program(name, 1)), 3)
            small = fewest_instructions(rig, write(os.path.join(tmp, "%s_%d" % (name, n)), gen.program(name, n)), 3) - fixed
            large = fewest_instructions(rig, write(os.path.join(tmp, "%s_%d" % (name, 8 * n)), gen.program(name, 8 * n)), 3) - fixed
            exps[name] = math.log(max(large, 1) / max(small, 1)) / math.log(8)

    bad = 0
    for name, e in exps.items():
        flag = "  TOO STEEP" if e > EXP_LIMIT else ""
        bad += bool(flag)
        print("scaling %-9s n to 8n: exponent %.2f (limit %.2f)%s" % (name, e, EXP_LIMIT, flag))
    if update:
        if bad:
            sys.exit("guard: not updating the baseline while a scaling pair fails")
        if why:
            sys.exit("guard: not updating the baseline without the pass times: " + why)
        with open(BASE, "w") as w:
            w.write("# rig check of bench/check/gen.py's workload, ReleaseSafe; bench/check/guard.py --update writes it\n")
            w.write("# instructions: fewest of 7; ms.PASS: best of 7 of `rig check --time`, on the Mac\n")
            for k, v in now.items():
                w.write("%s %s\n" % (k, int(v) if k == "instructions" else "%.3f" % v))
        print("guard: wrote %s" % os.path.relpath(BASE, ROOT))
        return
    base = read_base()
    ratio = now["instructions"] / base["instructions"]
    flag = "  REGRESSION" if ratio > INSTR_LIMIT else ""
    if flag and load >= LOAD_LIMIT:
        flag += ", at a load of %.1f: confirm it under %.0f, where the count reads lowest" % (load, LOAD_LIMIT)
    bad += bool(flag)
    print("instructions %d (baseline %d, %.1f%% %s; load %.1f)%s" % (now["instructions"], base["instructions"], abs(ratio - 1) * 100, "more" if ratio >= 1 else "fewer", load, flag))
    if skipped:
        print("passes: skipped, load %.1f is %.0f or more" % (load, LOAD_LIMIT))
    elif why:
        bad += 1
        print("passes: NOT MEASURED, " + why)
    else:
        names = [k for k in {**base, **now} if k.startswith("ms.")]
        alone = [k[3:] for k in names if k not in now or k not in base]
        for k in names:
            v, b = now.get(k), base.get(k)
            if v is None or b is None:
                print("%-16s missing from %s  REGRESSION" % (k[3:], "rig check --time" if v is None else "guard.txt"))
                continue
            slow = v > b * PASS_LIMIT and v - b > PASS_FLOOR_MS
            bad += slow
            print("%-16s %8.3f ms (baseline %.3f)%s" % (k[3:], v, b, "  REGRESSION" if slow else ""))
        if alone:
            bad += 1
            print("passes: NOT COMPARED, not in both rig check --time and guard.txt: " + ", ".join(alone))
        else:
            print("passes: all %d measured and compared" % len(names))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
