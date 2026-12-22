#!/usr/bin/env python3
"""The generated ownership tests: every program test/views/gen.py and
test/views/traps.py write, each with the verdict the header-names rule
gives it, and test/views/maybe.py, with CORE's on a statement's
temporaries, held to that verdict and to test/views/known.txt.

    test/views/views.py                      # the sample, every step, one shard
    test/views/views.py --set full           # every program (by hand: hours of CPU)
    test/views/views.py --shard 3/8          # the families that hash to shard 3 of 8
    test/views/views.py --shard ripsaw       # RIPSAW_INDEX of RIPSAW_COUNT (ripsaw run -n)
    test/views/views.py --steps check,zig    # only those steps (check, run, oracle, zig)
    test/views/views.py --report             # the last run's findings against known.txt,
                                             # every shard's: `+ CLASS ID  # what` new, `- CLASS ID` gone
    test/views/views.py --update             # rewrite known.txt from the last run's shards
    test/views/views.py --apply FILE         # apply the +/- lines a report printed (burst's)
    test/views/views.py --show ID            # one program: its text, its verdict, what it got
    test/views/views.py --set full --only PATTERN   # only the programs whose id or family matches
    test/views/views.py --compare CORPUS.jsonl.gz   # regenerate and compare with a corpus
    test/views/views.py --rig BIN --oracle BIN      # another compiler and reference checker

Each program goes through four steps, and the judge turns what they say
into findings, one `CLASS ID` each:

  check   `rig check`; the verdict against the program's `want`
          (classes 0 to 9, and `place`: below)
  run     every accepted program built in debug with RIG_SANITIZE=1 and
          with --release, and run: both must exit 0 and print the same,
          and print nothing the program's `absent` names (`run`); and the
          placements of a family that run must print the same (`out`, by
          family). A build is made once per distinct emitted Zig, so
          placements that emit the same Zig cost one build.
  oracle  the reference ownership checker (bin/rig-oracle) over every
          program, both ways: a function it rejects that rig accepts is a
          finding (`oracle`), and one it accepts that rig rejects for its
          ownership, a false rejection or the oracle's gap (`ostrict`)
  zig     the placements of a family the spec gives one meaning must
          emit the same Zig, comments aside (`zig`, by family)

The classes of `check`, worst first, as the review that wrote the
generators numbered them:

  0   rig crashed, or rejected with no position
  1   accepted, where the spec wants it rejected (OWN, ANY)
  1b  accepted, wants REF, and the base compiler's loan check rejects it
  2   accepted, where the spelling rule should ask for a mark (MARK)
  3   safe (OK), rejected
  4   wants MARK, rejected by another rule
  5   the mark's error is not at the keep's line
  6   not one report for each place (traps' `nrep`)
  7   the keep's fix is not in the message
  8   the message offers a header's `?` that is not enough by itself
  9   a `part.*` program's verdict is not its twin's (twins.py)
  place  a family whose marked placements want one verdict and get two

known.txt is exactly what main gives: a run fails on a finding it does
not list (`+ CLASS ID`) and on a line it lists that the run covered and
no longer finds (`- CLASS ID`, to remove). It never lists a finding of
REFUSED, which `--update` and `--apply` refuse to add. An oracle finding
is one function's rejection, matched by its rule and message too:
`oracle ID FUNCTION RULE L:C MESSAGE`, and `ostrict ID FUNCTION` for one
the oracle accepts and rig rejects. `--update` rewrites the lines the
last run's shards covered, so a fix that ends a finding removes its
line, and a known.txt without that line is the fix's failing test.
A line may end in `  # REASON`, one word saying why it is expected
(`--apply FILE --reason REASON` tags the lines it adds). Every line has
one, and only a reason known.txt's head names, the reviewed list: a new
reason is a change to the head, which review sees, and `--update` adds no
line, it only takes out the lines that are gone. A line keeps its reason
while it stays, so the lines of one cause stay countable apart.
A comparison that does not run fails as one that differs: a Zig twin
`rig emit` gives no Zig for, a program not run in both modes, and a
program the oracle did not read.
The generators want what the read-view projection gives (CORE §2): a
place reached through a read view is one, so a keep of it wants no `?`;
a class 2 line is a missing mark.

The sample (`--set sample`, the core's `views.N` jobs) is every trap,
then the fewest families that show every feature of a family (header,
depth, source, part, keep, next step, and a loop's or a `maybe`'s parts), then those
that show the most new pairs of features, up to SAMPLE programs, a
`part.*` family always with its `parm.*` twin; the traps and the
families that show every feature are also built and run. The full set
(`--set full`, `views-full.N` in `all`) is every program, every step.

Programs are generated once per change to the generators and
filter.txt, into RIG_VIEWS_DIR (default .zig-cache/rig-tests/views),
and each shard's findings are kept there for --report and --update.
Programs build in the build store (RIG_BUILD_STORE, test/README.md;
empty: in each pack's directory)."""

import argparse
import fcntl
import fnmatch
import gzip
import hashlib
import heapq
import itertools
import json
import os
import random
import re
import resource
import shutil
import subprocess
import sys
import tempfile
import time
import zlib
from collections import Counter, defaultdict

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
WORK = os.environ.get("RIG_VIEWS_DIR") or os.path.join(ROOT, ".zig-cache", "rig-tests", "views")
KNOWN = os.path.join(HERE, "known.txt")
FILTER = os.path.join(HERE, "filter.txt")
GENERATORS = ["gen.py", "twins.py", "loops.py", "traps.py", "maybe.py", "filter.txt"]


# The sources gen.py reaches an owner through a read view by.
PROJECTED = ("self", "qpar", "view", "fview", "par", "cview", "sview")


def changed(c, r=None):
    """Why a program of the review's corpus is changed on purpose since,
    or None. --compare counts these apart from the rest."""
    f = c["fam"]
    # The projection relabels a keep through a read view: a source that is
    # one (`@xs` in a `?@` method, `qb.xs`, `vw`, `pass_xs(vw)`, `vw[0..]`),
    # or a header with its `?`, whose names are read views and so are their
    # owned parts. Only the want changes, and only from MARK.
    if r is not None and r["want"] != c["want"] and c["want"] == "MARK" and r["want"] in ("OK", "OWN") \
            and all(r[k] == c[k] for k in ("fam", "mark", "line", "fixes", "cls", "src")) \
            and (f.partition(":")[2].split(":")[0] in PROJECTED or "?" in c["mark"]):
        return "the projection's wants (CORE §2): a place reached through a read view needs no `?`"
    # CORE §5: "A view reached through a read view that a value holds
    # counts as that view, not as a view of the holder": `v0.hv` of an
    # element of `ms` views `t`, so a move of `ms` leaves it be, and the
    # base's OWN was a false rejection (#1537, clobber-checked).
    if f in ("p1_ms:own:hv:new:chgh", "p1_ms:own:hv:tsk:chgh"):  # gen.py wants OK (was REF)
        return "a view read through a view field counts as that view, not as a view of its holder (CORE §5)"
    if fnmatch.fnmatchcase(f, "loop:*:point:*"):
        return "loops.py's `point` re-points to other values, and wants OK"
    head, _, rest = f.partition(":")
    src = rest.split(":")[0]
    if head.split("/")[0] in ("mx", "pn") and not f.startswith("loop:"):
        if src in ("call", "cview") and c["mark"][0] == "?":
            return "gen.py's header `?` of `match pass_xs(xs)[0]` is on the subject"
        if src in ("view", "par", "cview") and c["mark"][0] == "-":
            return "gen.py's fixes of a bare header over a view's element (clarification 1)"
        if src == "call":
            return "gen.py's fixes offer the header's `?` on the subject"
    return None

# The sample: about this many programs besides the traps checked (pick).
SAMPLE = 920
# Families the sample always has, and runs: header and keep placements
# that must agree, which a generator once got wrong (`match pass_xs(?xs)[0]`).
PINNED = ["mx:call:self:new:none", "mx:call:self:new:chg", "pn:cview:self:new:none", "pn:cview:self:psh:chg", "pn:call:self:stf:none",
          "mx/mc:call:call:new:none", "mx/mw.sl:cview:sl:psh:none", "mx/ic/mc:cview:trim:new:none", "pn/sp:call:self:psh:drop", "pn/so/mw:call:call:new:re"]
PACK = 200            # programs a `rig batch build`
CHECK_SECONDS = 120   # each `rig check` and `rig emit`
RUN_SECONDS = 60      # each program's run
STEPS = ("check", "run", "oracle", "zig")
CHECK_CLASSES = ("0", "1", "1b", "2", "3", "4", "5", "6", "7", "8", "9", "place")
STEP_OF = {**{c: "check" for c in CHECK_CLASSES}, "run": "run", "out": "run", "oracle": "oracle", "ostrict": "oracle", "zig": "zig"}
# Safety findings: known.txt never lists one. Each is fixed, or the
# generator or the spec changes, with review.
REFUSED = ("0", "1", "1b", "run", "out")


def sha256(*parts):
    h = hashlib.sha256()
    for p in parts:
        p = p if isinstance(p, bytes) else str(p).encode()
        h.update(b"%d:" % len(p) + p)
    return h.hexdigest()


def read(path):
    with open(path, "rb") as f:
        return f.read()


# ---- The programs ------------------------------------------------------------

def read_filter():
    """filter.txt: the families to drop, the patterns of families with no
    base verdict, the REF placements the base settles as OK, and the base's
    verdicts that are not the default."""
    drop, new, pats, ok, bv = set(), set(), [], defaultdict(set), defaultdict(dict)
    for line in open(FILTER):
        w = line.split()
        if not w or w[0].startswith("#"):
            continue
        if w[0] == "drop":
            drop.add(w[1])
        elif w[0] == "new":
            (pats.append(w[1]) if any(c in w[1] for c in "*?[") else new.add(w[1]))
        elif w[0] == "ok":
            ok[w[1]].update(w[2:])
        elif w[0] == "bv":
            for x in w[2:]:
                m, _, v = x.rpartition("=")
                bv[w[1]][m] = v
        else:
            raise SystemExit(f"test/views/filter.txt: no such line: {line.strip()}")
    return drop, new, pats, ok, bv


def settled(rows):
    """The generated rows less the dropped families, each REF the base
    accepts made OK, and each with `bv`, the base's verdict where the judge
    reads one (None where the base never saw the family)."""
    drop, new, pats, ok, bv = read_filter()
    out = []
    for r in rows:
        f = r["fam"]
        if f in drop:
            continue
        if f in new or any(fnmatch.fnmatchcase(f, p) for p in pats):
            r["bv"] = None
        else:
            if r["mark"] in ok.get(f, ()):
                assert r["want"] == "REF", r["id"]
                r["want"] = "OK"
            r["bv"] = bv.get(f, {}).get(r["mark"]) or {"OK": "OK", "REF": "MARK"}.get(r["want"])
        out.append(r)
    return out


def shard_key(r):
    """Rows with one key go to one shard: a family's placements, and a
    `part.*` family with its `parm.*` twin."""
    return r["fam"].replace("parm.", "part.", 1)


def features(fam):
    """A family's features, for the sample's cover: its headers, depth,
    source, part, keep, and next step (a loop's or a `maybe`'s: each of its
    parts)."""
    head, _, rest = fam.partition(":")
    if head in ("loop", "maybe"):
        return [(head, i, v) for i, v in enumerate(rest.split(":"))]
    lv = head.split("/")
    return [("h", lv[-1]), ("o", lv[0]), ("d", len(lv))] + [(k, v) for k, v in zip("spkn", rest.split(":"))]


def twin(fam):
    """A `part.*` family's `parm.*` twin, and the other way round."""
    return {"part.": "parm.", "parm.": "part."}.get(fam[:5], "") + fam[5:] if fam[:5] in ("part.", "parm.") else None


def cover(fams, size, gain, seen, took, n, budget):
    """Take families while n < budget, each time the one with the most
    of `gain` not yet seen for each of its programs (ties: the order of
    fams), and with each its twin. A lazy greedy: a family's gain only
    falls as more is seen."""
    heap = [(-len(gain[f]) / size[f], i, f) for i, f in enumerate(fams)]
    heapq.heapify(heap)
    taken = set(took)
    while heap and n < budget:
        _, i, f = heapq.heappop(heap)
        g = gain[f] - seen
        if f in taken or not g:
            continue
        if heap and -len(g) / size[f] > heap[0][0]:
            heapq.heappush(heap, (-len(g) / size[f], i, f))
            continue
        for x in (f, twin(f)):
            if x in size and x not in taken:
                seen |= gain[x]
                took.append(x)
                taken.add(x)
                n += size[x]
    return n


def pick(rows):
    """The sample's families, in order, and those of them to run: every
    trap family; then, in a fixed shuffled order, the fewest programs
    that show every feature (features); then, while under SAMPLE
    programs, those that show the most new pairs of features. A `part.*`
    family comes with its `parm.*` twin, so class 9 can show. PINNED
    comes first. The traps, PINNED, and the families that show every
    feature are built and run."""
    size = defaultdict(int)
    for r in rows:
        size[r["fam"]] += 1
    traps = [f for f in size if f.startswith("trap:")]
    rest = sorted(f for f in size if not f.startswith("trap:"))
    random.Random(7).shuffle(rest)
    feats = {f: set(features(f)) for f in rest}
    pairs = {f: set(itertools.combinations(features(f), 2)) for f in rest}
    missing = [f for f in PINNED if f not in size]
    if missing:
        raise SystemExit(f"views: PINNED names families the generators no longer make: {', '.join(missing)}")
    took = list(PINNED)
    n = cover(rest, size, feats, set().union(*(feats[f] for f in took)), took, sum(size[f] for f in took), float("inf"))
    shown = len(took)
    n = cover(rest, size, pairs, set().union(*(pairs[f] for f in took)), took, n, SAMPLE)
    return traps + took, set(traps + took[:shown])


def prepare():
    """The rows file (every program, a `KEY<TAB>JSON` line each) and the
    sample's, made once per change to the generators: (rows, sample)."""
    key = sha256(*[read(os.path.join(HERE, f)) for f in GENERATORS], SAMPLE, "views 2")[:16]
    rows_path = os.path.join(WORK, f"rows-{key}.txt")
    sample_path = os.path.join(WORK, f"sample-{key}.txt")
    os.makedirs(WORK, exist_ok=True)
    with open(os.path.join(WORK, "generate.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not os.path.exists(sample_path):
            sys.path.insert(0, HERE)
            import gen, maybe, traps
            rows = settled(gen.programs()) + [dict(r, bv=None) for r in traps.rows() + maybe.rows()]
            sys.path.remove(HERE)
            for f in os.listdir(WORK):
                if re.match(r"(rows|sample)-[0-9a-f]{16}\.txt", f):
                    os.remove(os.path.join(WORK, f))
            fams, run = pick(rows)
            order = {f: i for i, f in enumerate(fams)}
            chosen = sorted((dict(r, run=r["fam"] in run) for r in rows if r["fam"] in order), key=lambda r: order[r["fam"]])
            for path, rs in ((rows_path, rows), (sample_path, chosen)):
                with open(path + ".tmp", "w") as fo:
                    for r in rs:
                        fo.write(shard_key(r) + "\t" + json.dumps(r) + "\n")
                os.rename(path + ".tmp", path)
    return rows_path, sample_path


def rows_of(path, k, n, only=None):
    """The rows of shard k of n (from 1), less those whose id and family
    no pattern (fnmatch) of `only`, a comma-separated list, matches."""
    out = []
    with open(path) as f:
        for line in f:
            key, _, js = line.partition("\t")
            if zlib.crc32(key.encode()) % n == k - 1:
                r = json.loads(js)
                if only is None or any(fnmatch.fnmatchcase(r["id"], p) or fnmatch.fnmatchcase(r["fam"], p) for p in only.split(",")):
                    out.append(r)
    return out


# ---- The steps ---------------------------------------------------------------

class Scratch:
    """A temporary directory under TMPDIR; each program is written as
    `v.rig` in a folder of its own, so every program's Zig names the same
    module and placements that mean the same emit the same."""

    def __init__(self):
        self.dir = tempfile.mkdtemp(prefix="rig-views-")
        self.n = 0

    def write(self, src):
        self.n += 1
        d = os.path.join(self.dir, "p", str(self.n))
        os.makedirs(d)
        path = os.path.join(d, "v.rig")
        with open(path, "w") as f:
            f.write(src)
        return path

    def close(self):
        shutil.rmtree(self.dir, ignore_errors=True)


ERROR = re.compile(r"^[^\n:]*?:(\d+):\d+: error: (.*)$", re.M)


def check(args, rows, tmp):
    """`rig check` of each: id -> [] (accepted), [[line, text], ...], or
    [["CRASH", text]]."""
    V = {}
    path = os.path.join(tmp.dir, "c", "v.rig")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    env = dict(os.environ, RIG_OUT_DIR=os.path.join(tmp.dir, "c", "out"))
    for r in rows:
        with open(path, "w") as f:
            f.write(r["src"])
        try:
            p = subprocess.run([args.rig, "check", path], capture_output=True, text=True, errors="replace", timeout=CHECK_SECONDS, env=env, stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired:
            V[r["id"]] = [["CRASH", "timeout"]]
            continue
        e = p.stderr + p.stdout
        if p.returncode == 0:
            V[r["id"]] = []
            continue
        m = ERROR.findall(e)
        if p.returncode != 1 or "panic" in e or "internal" in e or not m:
            V[r["id"]] = [["CRASH", f"{p.returncode} {e[:500]}"]]
            continue
        V[r["id"]] = [[int(a), t] for a, t in m]
    return V


def emit(args, src, tmp, sanitize):
    """The root module's Zig, `//` comments taken off; None when emit fails."""
    path = tmp.write(src)
    env = dict(os.environ, RIG_OUT_DIR=os.path.join(os.path.dirname(path), "out"))
    env.pop("RIG_SANITIZE", None)
    if sanitize:
        env["RIG_SANITIZE"] = "1"
    try:
        p = subprocess.run([args.rig, "emit", path], capture_output=True, text=True, errors="replace", timeout=CHECK_SECONDS, env=env, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return None
    shutil.rmtree(os.path.dirname(path), ignore_errors=True)
    if p.returncode != 0:
        return None
    return "\n".join(re.sub(r"\s*//.*", "", x) for x in p.stdout.split("\n"))


def store():
    """Where packs build: RIG_BUILD_STORE, else the store in the
    repository's git directory (tools/gitdir)."""
    if "RIG_BUILD_STORE" in os.environ:
        return os.environ["RIG_BUILD_STORE"]
    r = subprocess.run([os.path.join(ROOT, "tools", "gitdir"), "test/views/views.py"], capture_output=True, text=True)
    if r.returncode != 0:
        sys.stderr.write(r.stderr)
        sys.exit(2)
    return os.path.join(r.stdout.strip(), "rig-build-store")


def build_and_run(args, srcs, mode, tmp):
    """Build each source (key -> source) in packs with `mode` (debug: with
    RIG_SANITIZE=1; rel: --release) and run it: key -> [exit, stdout,
    stderr], or a build failure in place of the exit."""
    res = {}
    env = dict(os.environ, RIG_NO_CRASH_REPORT="1", RIG_BUILD_STORE=args.store)
    env.pop("RIG_SANITIZE", None)
    if mode == "debug":
        env["RIG_SANITIZE"] = "1"
    keys = sorted(srcs)
    for a in range(0, len(keys), PACK):
        part = keys[a:a + PACK]
        d = os.path.join(tmp.dir, f"{mode}{a}")
        env["RIG_OUT_DIR"] = os.path.join(d, "out")
        cases = []
        for j, k in enumerate(part):
            os.makedirs(os.path.join(d, "s", str(j)))
            cases.append(os.path.join(d, "s", str(j), "v.rig"))
            with open(cases[-1], "w") as f:
                f.write(srcs[k])
        name = dict(zip(cases, part))
        # A pack Zig will not build is built again without the programs its
        # errors name (`pN/`, program N's own files).
        for _ in range(12):
            r = subprocess.run([args.rig, "batch", "build"] + (["--release"] if mode == "rel" else []) + [os.path.join(d, "pack")] + cases,
                               capture_output=True, text=True, env=env, errors="replace", stdin=subprocess.DEVNULL, timeout=3600)
            if r.returncode == 0 or "no program to build" in r.stderr:
                break
            bad = {int(x) for x in re.findall(r"(?:^|[/\s])p(\d+)/[^\s:]*\.zig:\d+", r.stderr, re.M)}
            if not bad:
                for c in cases:
                    res[name[c]] = ["BUILD", "", r.stderr[-600:]]
                cases = []
                break
            for x in bad:
                if x < len(cases):
                    res[name[cases[x]]] = ["ZIG", "", "\n".join(l for l in r.stderr.split("\n") if f"p{x}/" in l or "error" in l)[:800]]
            cases = [c for x, c in enumerate(cases) if x not in bad]
            if not cases:
                break
        listing = os.path.join(d, "pack", "programs")
        if cases and os.path.exists(listing):
            for line in open(listing).read().split("\n"):
                if not line:
                    continue
                x, f = line.split("\t")
                try:
                    p = subprocess.run([args.rig, "batch", "run", os.path.join(d, "pack"), x], capture_output=True, text=True, timeout=RUN_SECONDS, env=env, errors="replace", stdin=subprocess.DEVNULL)
                    res[name[f]] = [p.returncode, p.stdout[:2000], p.stderr[:1200]]
                except subprocess.TimeoutExpired:
                    res[name[f]] = ["TIMEOUT", "", ""]
        # A program a pack cannot hold (its errors carry fields) is built
        # and run alone; any other reason to leave one out is a finding.
        for c in cases:
            if name[c] in res:
                continue
            why = [l for l in r.stderr.split("\n") if os.sep + os.path.relpath(c, d) + ":" in l]
            if not any("built alone" in l for l in why):
                res[name[c]] = ["BUILD", "", "the pack left it out: " + "; ".join(why)[:600]]
                continue
            try:
                p = subprocess.run([args.rig, "run"] + (["--release"] if mode == "rel" else []) + [c], capture_output=True, text=True, timeout=600, env=env, errors="replace", stdin=subprocess.DEVNULL)
                res[name[c]] = [p.returncode, p.stdout[:2000], p.stderr[:1200]]
            except subprocess.TimeoutExpired:
                res[name[c]] = ["TIMEOUT", "", ""]
        shutil.rmtree(d, ignore_errors=True)
    return res


def run(args, rows, tmp, plain):
    """Build and run each row, debug and --release, once per distinct
    emitted Zig of that mode: id -> {mode: [exit, stdout, stderr]}."""
    out = {}
    for mode in ("debug", "rel"):
        by, srcs = {}, {}
        for r in rows:
            z = emit(args, r["src"], tmp, True) if mode == "debug" else plain.get(r["id"]) or emit(args, r["src"], tmp, False)
            if z is None:
                out.setdefault(r["id"], {})[mode] = ["EMIT", "", ""]
                continue
            k = sha256(z)
            by[r["id"]] = k
            srcs.setdefault(k, r["src"])
        res = build_and_run(args, srcs, mode, tmp)
        for i, k in by.items():
            out.setdefault(i, {})[mode] = res[k]
    return out


def oracle(args, rows, tmp):
    """The reference checker over the rows, both ways: id -> its findings,
    (`oracle`, FUNCTION RULE L:C MESSAGE) for a function it rejects that
    rig accepts (DIFF), and (`ostrict`, FUNCTION) for one it accepts that
    rig rejects for its ownership (STRICTER; one rig rejects for its types
    the oracle does not judge)."""
    got = {}
    for a in range(0, len(rows), 200):
        part = rows[a:a + 200]
        listing = os.path.join(tmp.dir, "oracle.list")
        with open(listing, "w") as f:
            for j, r in enumerate(part):
                f.write(f"q{j}\t{tmp.write(r['src'])}\n")
        p = subprocess.run([args.oracle, "--list", listing], capture_output=True, text=True, errors="replace", timeout=1800, stdin=subprocess.DEVNULL)
        t = p.stdout + p.stderr
        diffs = re.findall(r"^DIFF q(\d+) (.*)$", t, re.M)
        strict = re.findall(r"^STRICTER q(\d+) (\S+) prod=reject ref=accept", t, re.M)
        n = re.search(r"^oracle: (\d+) programs", t, re.M)
        if p.returncode not in (0, 1) or (p.returncode == 1 and not diffs and not strict) or not n:
            raise SystemExit(f"rig-oracle failed (exit {p.returncode}): {t[-600:]}")
        # A comparison that did not run fails the run, as one that differs.
        if int(n[1]) != len(part):
            raise SystemExit(f"rig-oracle read {n[1]} of the {len(part)} programs it was given: {t[-600:]}")
        for j, line in diffs:
            got.setdefault(part[int(j)]["id"], []).append(("oracle", " ".join(line.replace("prod=accept ref=reject ", "").split())[:300]))
        for j, function in strict:
            got.setdefault(part[int(j)]["id"], []).append(("ostrict", function))
        shutil.rmtree(os.path.join(tmp.dir, "p"), ignore_errors=True)
    return got


# ---- The judge ---------------------------------------------------------------

LIFT = re.compile(r"does not live long enough|cannot return a view of|is dropped here, at the end of its scope|bare use of loop view|does not outlive")
MARK = re.compile(r"is kept here, so it is written|keeps a view of|keeps it, so it is written|views it; write|bare use of loop view|write `[^`]*\?|header|to view it")
OWN = re.compile(r"(still in use|long enough|belongs to this function|outlives|does not outlive|is dropped here|would view|would walk)")


def kind(e):
    """A check result's verdict: OK, CRASH, OWN, MARK, or OTHER."""
    if e is None:
        return "GONE"
    if not e:
        return "OK"
    if e[0][0] == "CRASH":
        return "CRASH"
    t = " ".join(x[1] for x in e)
    return "OWN" if OWN.search(t) and not re.search(r"is written|views it; write|keeps a view", t) else "MARK" if MARK.search(t) else "OTHER"


def shape(text):
    return re.sub(r"`[^`]*`", "_", text)[:90]


def judge_check(rows, V):
    """The check step's findings: (class, id or family) -> what it is."""
    F = {}
    wantof = defaultdict(dict)
    for r in rows:
        wantof[r["fam"]][r["mark"]] = r["want"]
    for r in rows:
        e = V.get(r["id"])
        k, w, i = kind(e), r["want"], r["id"]
        if k == "GONE":
            continue
        first = e and f"{e[0][0]}: {e[0][1][:200]}"
        if k == "CRASH":
            F["0", i] = first
        elif k == "OK" and w in ("OWN", "ANY"):
            F["1", i] = f"accepted; wants {w}"
        elif k == "OK" and w == "REF" and r.get("bv") == "OWN":
            F["1b", i] = "accepted; the base's loan check rejects it"
        elif k == "OK" and w == "MARK":
            F["2", i] = f"accepted; wants the mark at line {r['line']}"
        elif k != "OK" and w == "OK":
            F["3", i] = f"base {r.get('bv')}: {first}"
        elif w == "MARK" and k != "MARK":
            F["4", i] = f"{k}: {first}"
        if w == "MARK" and k == "MARK":
            if r["line"] and e[0][0] != r["line"]:
                F["5", i] = f"at line {e[0][0]}, the keep is at {r['line']}"
            elif len(e) != r.get("nrep", 1):
                F["6", i] = f"{len(e)} reports, wants {r.get('nrep', 1)}"
            elif r["fixes"] and "`" + r["fixes"][0] not in e[0][1] and r["fixes"][0] not in e[0][1]:
                F["7", i] = f"wants `{r['fixes'][0]}`: {first}"
            # A header's `?` that the message offers must be enough by itself.
            for j, x in enumerate(r["fixes"][1:]):
                m = "".join("?" if q == j else "-" for q in range(len(r["mark"])))
                if x and wantof[r["fam"]].get(m) == "MARK" and re.search(r"(?<![\w.])" + re.escape(x) + r"(?![\w.\[(]*\.(name|value)|\[|\()", e[0][1].replace(r["fixes"][0], "")):
                    F["8", i] = f"offers `{x}`, and {m} wants MARK"
    for r in rows:
        if r.get("twin") in V and r["id"] in V and kind(V[r["id"]]) != kind(V[r["twin"]]):
            F["9", r["id"]] = f"{kind(V[r['id']])}, twin {r['twin']} {kind(V[r['twin']])}"
    # A family's marked placements, which want one verdict, get one.
    fam = defaultdict(dict)
    for r in rows:
        if "?" in r["mark"] and r["id"] in V:
            fam[r["fam"]][r["mark"]] = (kind(V[r["id"]]), r["want"])
    for f, x in fam.items():
        if len({v[0] for v in x.values()}) > 1 and len({v[1] for v in x.values()}) == 1 and not any(v[1] in ("ANY", "REF") for v in x.values()):
            F["place", f] = " ".join(f"{m}={v[0]}" for m, v in sorted(x.items()))
    return F


def judge_run(R, rows):
    """The run step's findings: a run that is not exit 0 in both modes
    with the same output, or that prints what the program's `absent`
    names (a value only a source the loop must not read again holds); and
    a family whose placements that run do not all print the same."""
    F = {}
    # A program the step was given that did not run in both modes is a
    # comparison that did not run (debug against release): a finding.
    for r in rows:
        gone = [m for m in ("debug", "rel") if m not in R.get(r["id"], {})]
        if gone:
            F["run", r["id"]] = f"not run ({', '.join(gone)}): the comparison did not run"
    absent = {r["id"]: r["absent"] for r in rows if r.get("absent")}
    fam = defaultdict(dict)
    for r in rows:
        if r["id"] in R:
            fam[r["fam"]][r["mark"]] = tuple(R[r["id"]].get("debug", ["GONE", "", ""])[:2])
    for f, x in fam.items():
        if len(set(x.values())) > 1:
            a, b = sorted(x.items())[0], next(v for v in sorted(x.items()) if v[1] != sorted(x.items())[0][1])
            F["out", f] = f"{a[0]} prints {a[1][1][:80]!r} (exit {a[1][0]}), {b[0]} {b[1][1][:80]!r} (exit {b[1][0]})"
    for i, v in R.items():
        x = [tuple(v.get(m, ["GONE", "", ""])[:2]) for m in ("debug", "rel")]
        if not (x[0] == x[1] and x[0][0] == 0):
            F["run", i] = "; ".join(f"{m} {v[m][0]} {v[m][2][-160:].strip()!r}" for m in ("debug", "rel") if m in v)
        elif i in absent and absent[i] in x[0][1]:
            F["run", i] = f"prints `{absent[i]}`, which only the source the body re-points to holds"
    return F


def judge_zig(rows, V, args, tmp, plain):
    """Families with two or more accepted placements that want OK: each
    must emit the Zig the first does. Returns (findings, families)."""
    fam = defaultdict(list)
    for r in rows:
        # A `?` on plain data makes a view: twins.py's `plain` parts are
        # not placements of one program.
        if V.get(r["id"]) == [] and r["mark"] and r["want"] == "OK" and r["cls"] != "plain":
            fam[r["fam"]].append(r)
    F, done = {}, []
    for f, rs in sorted(fam.items()):
        if len(rs) < 2:
            continue
        done.append(f)
        z = []
        for r in rs:
            if r["id"] not in plain:
                plain[r["id"]] = emit(args, r["src"], tmp, False)
            z.append((r["mark"], plain[r["id"]]))
        # A placement `rig emit` gave no Zig for is a comparison that did
        # not run: a finding, never two empty texts that agree.
        missing = [m for m, t in z if not t]
        if missing:
            F["zig", f] = f"no Zig from {', '.join(missing)}: the comparison did not run"
            continue
        for m, t in z[1:]:
            if t != z[0][1]:
                d = next(([a.strip(), b.strip()] for a, b in zip(z[0][1].split("\n"), t.split("\n")) if a != b), ["length"])
                F["zig", f] = f"{z[0][0]} and {m}: {' | '.join(d)[:200]}"
                break
    return F, done


# ---- Known findings ----------------------------------------------------------

REASON = re.compile(r"^#   ([a-z0-9][a-z0-9.-]*)  +\S")


def reasons(head):
    """The reasons known.txt's head names, the reviewed list: a line's
    reason is one of them, and a new one is a change to the head, which
    review sees."""
    return {m[1] for l in head if (m := REASON.match(l))}


def read_known(path=KNOWN):
    """known.txt's findings, its comment lines (kept by --update), and
    each finding's reason, which every line has, one of the head's."""
    head, found, why = [], set(), {}
    if os.path.exists(path):
        for line in open(path):
            if not line.split() or line.startswith("#"):
                if not found:
                    head.append(line.rstrip("\n"))
                continue
            line, _, reason = line.partition("  # ")
            w = line.split(None, 1)
            if len(w) != 2 or w[0] not in STEP_OF or (w[0] in ("oracle", "ostrict")) != (" " in w[1].strip()):
                raise SystemExit(f"test/views/known.txt: not `CLASS ID` (`oracle ID FUNCTION RULE L:C MESSAGE`, `ostrict ID FUNCTION`): {line.strip()}")
            if w[0] in REFUSED:
                raise SystemExit(f"test/views/known.txt lists a safety finding, which is fixed, never listed: {line.strip()}")
            found.add((w[0], w[1].strip()))
            if reason.strip():
                why[w[0], w[1].strip()] = reason.strip()
    ok = reasons(head)
    bad = sorted(f"{c} {i}" + (f"  # {why[c, i]}" if (c, i) in why else "") for c, i in found if why.get((c, i)) not in ok)
    if bad:
        raise SystemExit(f"test/views/known.txt: {len(bad)} line(s) with no reason its head names (the reviewed list), e.g. {bad[0]}")
    return head, found, why


def refuse(lines):
    """Refuse, before known.txt changes, to list a finding of REFUSED."""
    bad = sorted(l for l in lines if l[0] in REFUSED)
    for c, i in bad:
        print(f"views: refused: `{c} {i}` is a safety finding: fix it, or change the generator or the spec, with review", file=sys.stderr)
    return bool(bad)


def write_known(head, found, why):
    with open(KNOWN + ".tmp", "w") as f:
        f.write("\n".join(head) + "\n" if head else "")
        for c, i in sorted(found):
            f.write(f"{c} {i}  # {why[c, i]}\n" if (c, i) in why else f"{c} {i}\n")
    os.rename(KNOWN + ".tmp", KNOWN)


def in_domain(line, domain):
    return line[1].split(" ", 1)[0] in domain.get(STEP_OF[line[0]], ())


def out_dir(args):
    return os.path.join(WORK, "out", args.set)


def merged(args):
    """Every shard's last findings and domains for this set, which must be
    one run's shards, all of them."""
    d = out_dir(args)
    files = [f for f in os.listdir(d) if re.fullmatch(r"\d+-\d+\.json\.gz", f)] if os.path.isdir(d) else []
    if not files:
        raise SystemExit(f"views: no shard of `{args.set}` has run (in {d})")
    # The shards of the newest run's count.
    n = max(files, key=lambda f: os.path.getmtime(os.path.join(d, f))).split("-")[0]
    files = sorted(f for f in files if f.split("-")[0] == n)
    if len(files) != int(n):
        raise SystemExit(f"views: {d} holds {len(files)} of the {int(n)} shards of `{args.set}`; run every one")
    found, domain, details = set(), defaultdict(set), {}
    for f in files:
        with gzip.open(os.path.join(d, f), "rt") as fi:
            x = json.load(fi)
        found |= {tuple(l) for l in x["found"]}
        details.update({(c, i): t for c, i, t in x.get("details", [])})
        for s, keys in x["domain"].items():
            domain[s].update(keys)
    return found, domain, details


def report(args):
    head, known, _ = read_known()
    found, domain, details = merged(args)
    new = sorted(found - known)
    gone = sorted(l for l in known - found if in_domain(l, domain))
    for c, i in new:
        print(f"+ {c} {i}  # {details.get((c, i), '')}")
    for c, i in gone:
        print(f"- {c} {i}")
    print(f"views: {len(found)} findings, {len(new)} new, {len(gone)} gone, of {len(known)} known", file=sys.stderr)
    return 1 if new or gone else 0


def update(args):
    head, known, why = read_known()
    found, domain, _ = merged(args)
    keep = {l for l in known if not in_domain(l, domain)}
    if refuse(found):
        return 1
    # A line is added only with its reviewed reason (`--apply FILE
    # --reason REASON`); --update only takes out the lines that are gone.
    new = sorted(found - known)
    for c, i in new[:20]:
        print(f"views: not added: `{c} {i}` needs a reason: --apply FILE --reason REASON", file=sys.stderr)
    write_known(head, keep | (found & known), why)
    print(f"views: known.txt: {len(keep | (found & known))} findings ({len(known - found - keep)} removed; {len(new)} new, not added)")
    return 1 if new else 0


def apply(args):
    head, known, why = read_known()
    text = sys.stdin.read() if args.apply == "-" else open(args.apply).read()
    add, rm = set(), set()
    for m in re.finditer(r"^\s*([+-]) (\S+) (.+?)(?:  # .*)?$", text, re.M):
        if m[2] in STEP_OF:
            (add if m[1] == "+" else rm).add((m[2], m[3].strip()))
    if refuse(add):
        return 1
    # Every line added carries a reason the head names (the reviewed list).
    if add - known:
        if args.reason not in reasons(head):
            print(f"views: refused: lines added need --reason REASON, one of known.txt's head: {', '.join(sorted(reasons(head)))}", file=sys.stderr)
            return 1
        why.update({l: args.reason for l in add - known})
    write_known(head, (known - rm) | add, why)
    print(f"views: known.txt: {len(add - known)} added, {len(known & rm)} removed")
    return 0


# ---- A run -------------------------------------------------------------------

def compare(path):
    """Regenerate and compare with a corpus (the review's corpus.jsonl.gz):
    every one of its programs must come out the same, and every other
    program must be of a family filter.txt marks `new`."""
    sys.path.insert(0, HERE)
    import gen
    rows = {r["id"]: r for r in settled(gen.programs())}
    _, new, pats, _, _ = read_filter()
    seen, bad, why = set(), 0, defaultdict(Counter)
    with gzip.open(path, "rt") as f:
        for line in f:
            c = json.loads(line)
            r = rows.get(c["id"])
            seen.add(c["id"])
            diff = [k for k in ("fam", "mark", "want", "line", "fixes", "cls", "src") if r is None or r[k] != c[k]]
            # The base's verdict is compared where the program wants what it did.
            diff += ["bv"] if r and r["want"] == c["want"] and r["bv"] != c["bv"] and c["want"] in ("OK", "REF") else []
            if diff and changed(c, r):
                why[changed(c, r)][", ".join(diff)] += 1
            elif diff:
                bad += 1
                if bad <= 10:
                    print(f"differs: {c['id']}: {', '.join(diff)}")
    for w, n in sorted(why.items()):
        print(f"changed: {sum(n.values())} programs: {w} ({'; '.join(f'{k}: {v}' for k, v in sorted(n.items()))})")
    extra = [i for i in rows if i not in seen]
    unseen = [i for i in extra if not (rows[i]["fam"] in new or any(fnmatch.fnmatchcase(rows[i]["fam"], p) for p in pats))]
    print(f"views: {len(seen)} programs of the corpus, {bad} differ, {sum(sum(n.values()) for n in why.values())} changed on purpose; {len(extra)} more, of families marked new, {len(unseen)} not")
    return 1 if bad or unseen else 0


def show(args):
    """One program: its text, what it wants, and what each step gives it."""
    rows_path, _ = prepare()
    rows = [r for r in rows_of(rows_path, 1, 1, args.show) if r["id"] == args.show]
    if not rows:
        raise SystemExit(f"views: no program has the id {args.show}")
    r = rows[0]
    print(r["src"].rstrip("\n"))
    print(f"\n# {r['id']}: family {r['fam']}, mark {r['mark']}, wants {r['want']}"
          + (f" (the mark at line {r['line']}, fixes {r['fixes']})" if r["line"] or r["fixes"] else "")
          + f", the base gave {r.get('bv')}" + (f", twin {r['twin']}" if r.get("twin") else ""))
    tmp = Scratch()
    try:
        path = tmp.write(r["src"])
        p = subprocess.run([args.rig, "check", path], capture_output=True, text=True, errors="replace", timeout=CHECK_SECONDS,
                           env=dict(os.environ, RIG_OUT_DIR=os.path.join(tmp.dir, "out")), stdin=subprocess.DEVNULL)
        print(f"# rig check: exit {p.returncode}")
        for line in (p.stderr + p.stdout).strip().split("\n"):
            if line:
                print("#   " + line.replace(path, "v.rig"))
        V = check(args, [r], tmp)
        F = judge_check([r], V)
        if V[r["id"]] == []:
            R = run(args, [r], tmp, {})
            for m in ("debug", "rel"):
                code, out, err = R[r["id"]][m]
                print(f"# {'debug, RIG_SANITIZE=1' if m == 'debug' else '--release'}: exit {code}")
                for line in (out + err).rstrip("\n").split("\n"):
                    print("#   " + line)
            F.update(judge_run(R, [r]))
        for c, line in oracle(args, [r], tmp).get(r["id"], []):
            print(f"# oracle: {c} {line}")
        for (c, i), t in sorted(F.items()):
            print(f"# finding: {c} {i}  # {t}")
    finally:
        tmp.close()
    return 0


def cpu():
    """CPU seconds this process and the commands it ran have used."""
    a, b = resource.getrusage(resource.RUSAGE_SELF), resource.getrusage(resource.RUSAGE_CHILDREN)
    return a.ru_utime + a.ru_stime + b.ru_utime + b.ru_stime


def passed_key(args):
    """What a shard's verdict depends on: the compilers, Zig, the RIG_
    settings, this folder's files, and the shard."""
    zig = subprocess.run([os.environ.get("ZIG", "zig"), "version"], capture_output=True, text=True).stdout
    settings = sorted(f"{k}={v}" for k, v in os.environ.items() if k.startswith("RIG_") and k not in ("RIG_OUT_DIR", "RIG_VIEWS_DIR", "RIG_BUILD_STORE"))
    files = [read(os.path.join(HERE, f)) for f in sorted(os.listdir(HERE)) if os.path.isfile(os.path.join(HERE, f))]
    return sha256(read(args.rig), read(args.oracle), zig, *settings, *files, args.set, args.k, args.n, ",".join(args.steps))


def shard(args):
    k, n = args.k, args.n
    pass_file = os.path.join(WORK, "passed", f"{args.set}-{k}-{n}")
    key = passed_key(args) if args.cached else None
    if key and os.path.exists(pass_file) and read(pass_file).decode() == key:
        print(f"views: {args.set} {k}/{n}: unchanged since it passed")
        return 0
    rows_path, sample_path = prepare()
    rows = rows_of(sample_path if args.set == "sample" else rows_path, k, n, args.only)
    tmp = Scratch()
    try:
        F, domain, plain, took = {}, {}, {}, {}
        ran = 0
        t = time.monotonic()

        def lap(step):
            nonlocal t
            took[step] = time.monotonic() - t
            t = time.monotonic()
        V = check(args, rows, tmp)
        lap("check")
        if "check" in args.steps:
            F.update(judge_check(rows, V))
            domain["check"] = [r["id"] for r in rows] + sorted({r["fam"] for r in rows})
        accepted = [r for r in rows if V.get(r["id"]) == []]
        if "zig" in args.steps:
            z, domain["zig"] = judge_zig(rows, V, args, tmp, plain)
            F.update(z)
            lap("zig")
        if "oracle" in args.steps:
            # Every program rig decided, both ways; one it rejected for its
            # types (no ownership verdict) the oracle skips.
            for i, lines in oracle(args, rows, tmp).items():
                for c, line in lines:
                    F[c, f"{i} {line}"] = "the reference checker rejects it" if c == "oracle" else "the reference checker accepts it"
            domain["oracle"] = [r["id"] for r in rows]
            lap("oracle")
        if "run" in args.steps:
            torun = [r for r in accepted if args.set == "full" or r.get("run")]
            ran = len(torun)
            F.update(judge_run(run(args, torun, tmp, plain), torun))
            domain["run"] = [r["id"] for r in torun] + sorted({r["fam"] for r in torun})
            lap("run")
    finally:
        tmp.close()
    head, known, _ = read_known()
    mine = {l for l in known if in_domain(l, {s: set(v) for s, v in domain.items()})}
    new = sorted(set(F) - known)
    gone = sorted(mine - set(F))
    # A run of some programs (--only) is not a shard of its set.
    if not args.only:
        os.makedirs(out_dir(args), exist_ok=True)
        out = os.path.join(out_dir(args), f"{n:04d}-{k:04d}.json.gz")
        with gzip.open(out + ".tmp", "wt") as f:
            json.dump({"found": sorted(F), "domain": domain, "details": [[c, i, F[c, i]] for c, i in sorted(F)]}, f)
        os.rename(out + ".tmp", out)
    counts = Counter(c for c, _ in F)
    print(f"views: {args.set} {k}/{n}: {len(rows)} programs, {len(accepted)} accepted, {ran} run, "
          f"{len(domain.get('zig', []))} families' Zig compared; {len(F)} findings ({', '.join(f'{c} {counts[c]}' for c in sorted(counts))}), "
          f"{len(new)} new, {len(gone)} gone; seconds: {', '.join(f'{s} {v:.1f}' for s, v in took.items())}; CPU {cpu():.1f} s")
    most = None if args.only else 40
    for c, i in gone[:most]:
        print(f"- {c} {i}  # gone: take the line out of known.txt")
    for c, i in new[:most]:
        print(f"+ {c} {i}  # {F[c, i]}")
    if new or gone:
        print(f"views: `test/views/views.py --show ID` prints a program, its verdict, and what it got")
        return 1
    if key and not args.only:
        os.makedirs(os.path.dirname(pass_file), exist_ok=True)
        with open(pass_file, "w") as f:
            f.write(key)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--set", choices=("sample", "full"), default="sample")
    ap.add_argument("--shard", default="1/1", help="K/N, or `ripsaw` for RIPSAW_INDEX/RIPSAW_COUNT")
    ap.add_argument("--steps", default=",".join(STEPS))
    ap.add_argument("--rig", default=os.path.join(ROOT, "bin", "rig"))
    ap.add_argument("--oracle", default=os.path.join(ROOT, "bin", "rig-oracle"))
    ap.add_argument("--cached", action="store_true", help="skip a shard whose inputs are as they were when it last passed (test/rig.rip)")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--apply", metavar="FILE")
    ap.add_argument("--reason", metavar="WORD", help="with --apply: the reason the lines it adds are expected, kept at each line's end")
    ap.add_argument("--compare", metavar="CORPUS")
    ap.add_argument("--show", metavar="ID", help="one program, its verdict, and what each step gives it")
    ap.add_argument("--only", metavar="PATTERN", help="only the programs whose id or family matches (fnmatch)")
    args = ap.parse_args()
    if args.compare:
        return compare(args.compare)
    if args.report:
        return report(args)
    if args.update:
        return update(args)
    if args.apply:
        return apply(args)
    args.steps = [s for s in args.steps.split(",") if s]
    if set(args.steps) - set(STEPS):
        ap.error(f"--steps: each is one of {', '.join(STEPS)}")
    sh = args.shard
    if sh == "ripsaw":
        if not (os.getenv("RIPSAW_INDEX") and os.getenv("RIPSAW_COUNT")):
            ap.error("--shard ripsaw needs a task started with ripsaw run -n N")
        sh = f"{os.environ['RIPSAW_INDEX']}/{os.environ['RIPSAW_COUNT']}"
    m = re.fullmatch(r"(\d+)/(\d+)", sh)
    if not m or not 1 <= int(m[1]) <= int(m[2]):
        ap.error("--shard is K/N, 1 <= K <= N")
    args.k, args.n = int(m[1]), int(m[2])
    args.rig, args.oracle = os.path.abspath(args.rig), os.path.abspath(args.oracle)
    args.store = store()
    if args.show:
        return show(args)
    return shard(args)


if __name__ == "__main__":
    sys.exit(main())
