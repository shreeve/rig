"""By turns on dude: the compilers that wrote guard.txt and the new one (part A), then the releases between (part B).
A round: each arm runs the guard's workload 7 times, its best is kept, as the guard does; the order changes each round. 12 rounds.
Then each pass's instructions, from builds whose --time counts them (count.py), the fewest of 7."""
import json, os, sys, time, statistics as st, tempfile
W = os.environ["W"] + "/"  # the folder of build.sh, with the compilers in t/ and a checkout in rig/
sys.path.insert(0, W + "rig/bench/check"); sys.dont_write_bytecode = True
import guard, gen
A = ["old1", "old2", "new", "new-again", "old2-again"]
B = ["old2", "v040", "v050", "v060", "v070", "v075", "v0710", "new", "new-again"]
exe = lambda k, x="rig": W + "t/" + k.replace("-again", "") + "." + x
def quiet():
    for _ in range(180):
        why, busy = guard.in_the_way()
        if not why: return busy
        print("waiting:", why, flush=True); time.sleep(5)
    sys.exit("no quiet machine")
out = {}
with tempfile.TemporaryDirectory() as t:
    d = guard.write(t + "/w", gen.workload())
    for part, arms in (("A", A), ("B", B)):
        got = {k: [] for k in arms}; print("part", part, "before:", quiet(), "load", os.getloadavg()[0])
        for r in range(12):
            for i in range(len(arms)):
                k = arms[(i + r) % len(arms)] if r % 2 == 0 else arms[(r - i) % len(arms)]
                got[k].append(guard.pass_times(exe(k), d, 7))
        print("part", part, "after:", guard.in_the_way(), "load", os.getloadavg()[0])
        out[part] = got
    out["count"] = {k: guard.pass_times(exe(k, "count"), d, 7) for k in dict.fromkeys(["old1"] + B[:-1])}
    out["count2"] = {k: guard.pass_times(exe(k, "count"), d, 7) for k in dict.fromkeys(["old1"] + B[:-1])}
    out["whole"] = {k: guard.fewest_instructions(exe(k), d, 7) for k in dict.fromkeys(["old1"] + B[:-1])}
json.dump(out, open(W + "rounds.json", "w"))
base = guard.read_base()
P = ["lex_and_parse", "resolve", "typecheck", "storage", "lower", "ownership", "proofs", "inlining", "other", "total"]
def table(title, arms, f, first=None):
    print("\n" + title); print("%-14s" % "" + ("%10s" % "guard.txt" if first else "") + "".join("%11s" % k for k in arms))
    for p in P: print("%-14s" % p + ("%10.3f" % base.get("ms." + p, 0) if first else "") + "".join("%11s" % f(k, p) for k in arms))
for part in "AB":
    arms = list(out[part])
    table("part %s, ms, median of 12 rounds' best of 7" % part, arms, lambda k, p: "%.3f" % st.median(x[p] for x in out[part][k]) if p in out[part][k][0] else "-", True)
    table("part %s, lowest and highest round" % part, arms, lambda k, p: "%.2f-%.2f" % (min(x[p] for x in out[part][k]), max(x[p] for x in out[part][k])) if p in out[part][k][0] else "-")
arms = list(out["count"])
table("million instructions, fewest of 7", arms, lambda k, p: "%.2f" % out["count"][k][p] if p in out["count"][k] else "-")
print("largest gap between two counts:", max(abs(out["count"][k][p] / out["count2"][k][p] - 1) for k in arms for p in out["count"][k]))
print("whole process, plain build:", out["whole"])
