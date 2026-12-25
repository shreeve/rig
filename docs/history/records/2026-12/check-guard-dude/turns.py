"""0.7.10, 0.7.11 and the new compiler by turns, on the guard's workload with the guard's code; best and median of 21, by pass."""
import os, sys, statistics, tempfile
W = os.environ["W"] + "/"
sys.path.insert(0, W + "rig/bench/check"); sys.dont_write_bytecode = True
import guard, gen
rigs = {"0.7.10": W + "aaaab11c5/bin/rig", "0.7.11": W + "22e9f9de5/bin/rig", "new": W + "rig/bin/rig", "new-again": W + "rig/bin/rig"}
base = guard.read_base()
with tempfile.TemporaryDirectory() as t:
    d = guard.write(t + "/w", gen.workload())
    print("before:", guard.in_the_way())
    got = {k: [] for k in rigs}; names = list(rigs)
    for r in range(21):
        for i in range(len(names)):
            k = names[(i + r) % len(names)]
            got[k].append(guard.pass_times(rigs[k], d, 1))
    ins = {k: guard.fewest_instructions(rigs[k], d, 7) for k in rigs}
    print("after:", guard.in_the_way())
print("%-14s %8s" % ("", "guard.txt"), *("%19s" % k for k in rigs))
for p in got["new"][0]:
    print("%-14s %8.3f " % (p, base.get("ms." + p, 0)), *("%9.3f %9.3f" % (min(x[p] for x in got[k]), statistics.median(x[p] for x in got[k])) for k in rigs))
print("instructions", int(base["instructions"]), ins)
