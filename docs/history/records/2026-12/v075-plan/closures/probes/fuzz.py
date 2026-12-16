#!/usr/bin/env python3
"""fuzz.py N OUTDIR: N programs mixing gen2.py's nested expression shapes at random (depth 2-4),
each in a fallible function; then compares `rig check` of rig-main with the memo build (on, and verify)."""
import sys, os, random, subprocess, concurrent.futures as cf
here = os.path.dirname(os.path.abspath(__file__))
src = open(os.path.join(here, "gen2.py")).read()
# take gen2's definitions only (its head and E), not its argv driver
defs = src[src.index("head = '''"):src.index("def ic(")]
g = {}
exec("import sys, os\n" + defs, g)
E, head = g["E"], g["head"]
skip = {"tparam"}
names = [k for k in E if k not in skip]
N, out = int(sys.argv[1]), sys.argv[2]
S = "/private/tmp/claude-501/s/323570147689/scratchpad"
progs = []
for i in range(N):
    rnd = random.Random(i)
    def r(k, rr):
        if k == 0: return "1"
        return E[rnd.choice(names)](k, rr)
    ex = r(rnd.randint(2, 4), r)
    if os.environ.get("FUZZ_NO_N"):
        import re as _re
        ex = _re.sub(r"\bn\b", "3", ex).replace("|+3, ", "|")
    uses = ("use std.par\n" if "par." in ex else "") + ("use std.task\n" if "task." in ex else "")
    text = uses + "\n" + head + f"fun go(n: Int) -> Int!\n  print(n)\n  {ex}\n\nsub main()\n  t = String(\"a\")\n  n = t.len\n  print(go(n) catch 0)\n"
    d = os.path.join(out, "f%04d" % i); os.makedirs(d, exist_ok=True)
    open(os.path.join(d, "main.rig"), "w").write(text)
    progs.append(os.path.join(d, "main.rig"))
def run(env, f):
    e = dict(os.environ, RIG_OUT_DIR=S + "/out", **env)
    try:
        p = subprocess.run([os.environ.get("FUZZ_RIG", S + "/rig-probe2"), "check", f], capture_output=True, text=True, env=e, timeout=60)
        return p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired:
        return -1, "TIMEOUT"
def one(f):
    base = run({"RIG_LAMBDA_MEMO": "0"}, f)
    on = run({"RIG_LAMBDA_MEMO": "1"}, f)
    ver = run({"RIG_LAMBDA_MEMO": "2"}, f)
    hits = run({"RIG_LAMBDA_MEMO": "1", "RIG_LAMBDA_PROBE": "1"}, f)[1].count("MEMO-HIT")
    return f, base, on, ver, hits
with cf.ThreadPoolExecutor(4) as ex:
    res = list(ex.map(one, progs))
acc = sum(1 for r in res if r[1][0] == 0)
diff = [r[0] for r in res if r[1] != r[2] and "TIMEOUT" not in (r[1][1] + r[2][1])]
mism = [r[0] for r in res if "MEMO MISMATCH" in r[3][1]]
vdiff = [r[0] for r in res if r[3][1].replace("", "") != r[1][1] and "MEMO MISMATCH" not in r[3][1] and "TIMEOUT" not in r[1][1] + r[3][1]]
tout = [r[0] for r in res if "TIMEOUT" in r[1][1] + r[2][1]]
print(f"programs {len(res)} accepted {acc} hits {sum(r[4] for r in res)} in {sum(1 for r in res if r[4])} programs")
print(f"memo-on output differs: {len(diff)}  verify mismatches: {len(mism)}  verify output differs: {len(vdiff)}  timeouts: {len(tout)}")
for f in (diff + mism + vdiff)[:10]: print("  ", f)
