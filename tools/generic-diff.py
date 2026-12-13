#!/usr/bin/env python3
"""Check that a generic body keeps what its view instance keeps.

    tools/generic-diff.py [--rig BIN] [-j N] [--known FILE] [--tree DIR]
                          [--floor N] [-v] [PATH...]

A generic body is checked once for every instance (SPEC "Generic
bodies"), so it must refuse what its body would be refused for with a
type parameter written as a view, or have each call at that instance
refused: a program `rig check` accepts with a generic function whose
copy at `T = ?String` it refuses may keep a view it does not say it
keeps, a use after free at that instance.

For each program (each PATH: a `.rig` file, or a directory's `.rig`
files; with none, each case of test/rig under --tree DIR, by default
as `swarm test/rig.rip tree` writes them out), each top-level `sub`,
`fun`, or `obj` with type parameters is copied, renamed NAME__S, with
each type parameter written out (INSTANCES): `int` for one whose bounds
give `Owned`; one bound `Copy` as `?String`, any other as an object that
holds one and does not copy, else the other way about (a `?T` or `!T`
cannot be a `?String`). Both are checked, each with a canary, a use
after drop the ownership checker always refuses, which shows it ran (a
program with a type error is not checked for ownership, and is left
out).

A copy refused at its lines where the generic body is not is a FLAG,
unless a wrapper with the copy's signature that only calls the generic
function (or method) is refused for the same stores: the body leaves
them to each call. Errors no view decides are left out (IGNORE).
test/oracle/generic-diff lists the flags the concrete check alone
gives, a line each, `<program> <copy> <why>`; a listed one no longer
flagged fails too. It prints each flag, and the tally, and exits 1 on a
flag, a stale line, or fewer programs judged than --floor.
"""
import concurrent.futures as cf
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DECL = re.compile(r"^(pub |inline )*(sub|fun|obj) ([A-Za-z_]\w*)\[")
ERROR = re.compile(r"^(.*?):(\d+):(\d+): error: (.*)$")
# The instances each type parameter is written as, in turn, until the
# copies type-check: one with a `Copy` bound as a read view, else an
# object that holds one (for a `?T` or a `!T`, which a view cannot be);
# one without, as a resource that holds a read view (a `T` the body
# does not copy), else a read view. A bound of `Owned`: `int`.
INSTANCES = (("?String", "GdHold__"), ("GdView__", "?String"))
TAIL = ("obj GdView__", "  s: ?String", "", "obj GdHold__", "  s: ?String", "  n: String")
# Errors a copy may give that no view decides: lints, a move of a
# value that copies at `?String`, and a copy of one that does not at
# `GdHold__` (a `$plain(T)` branch the copy does not narrow).
IGNORE = re.compile(r"never read|it copies, so `<`|which can't be copied")
STORE = re.compile(r"stores a view of `(\w+)` in `(\w+)`")
CANARY = 'sub gd_canary__()\n  s = String("canary")\n  v = ?s\n  <s\n  print(v)\n'


def bracket(text, i):
    """The index just past the `]` matching the `[` at text[i]."""
    depth = 0
    for j in range(i, len(text)):
        if text[j] == "[":
            depth += 1
        elif text[j] == "]":
            depth -= 1
            if depth == 0:
                return j + 1
    return -1


def split_top(s):
    out, depth, cur = [], 0, ""
    for ch in s:
        if ch in "[(":
            depth += 1
        elif ch in "])":
            depth -= 1
        if ch == "," and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    out.append(cur)
    return [p.strip() for p in out if p.strip()]


def concrete(lines, start, inst):
    """The copy of the generic declaration at lines[start], and its
    name, or None when a parameter is not a type parameter."""
    head = lines[start]
    m = DECL.match(head)
    name = m.group(3)
    open_at = m.end() - 1
    close_at = bracket(head, open_at)
    if close_at < 0:
        return None
    subst = {}
    for p in split_top(head[open_at + 1:close_at - 1]):
        pname, _, bounds = p.partition(":")
        pname, bounds = pname.strip(), bounds.strip()
        if not re.fullmatch(r"[A-Z]\w*", pname) or (bounds and not re.match(r"[A-Z]", bounds)):
            return None
        subst[pname] = "int" if re.search(r"\bOwned\b", bounds) else inst[0] if re.search(r"\bCopy\b", bounds) else inst[1]
    end = start + 1
    while end < len(lines) and (lines[end] == "" or lines[end].startswith((" ", "\t"))):
        end += 1
    while end > start + 1 and lines[end - 1].strip() == "":
        end -= 1
    copy_name = name + "__S"
    body = [head[:m.start(3)] + copy_name + head[close_at:]] + lines[start + 1:end]
    out = []
    for k, line in enumerate(body):
        code, hash_, comment = line.partition("#") if '"' not in line else (line, "", "")
        if m.group(2) == "obj":
            code = re.sub(r"\b%s\[[^\]]*\]" % re.escape(name), copy_name, code)
            if k > 0:
                code = re.sub(r"\b%s\b(?!__S)" % re.escape(name), copy_name, code)
        for p, t in subst.items():
            code = re.sub(r"\b%s\b" % re.escape(p), t, code)
        out.append(code + hash_ + comment)
    return {"name": copy_name, "generic": name, "obj": m.group(2) == "obj", "body": out, "inst": "%s[%s]" % (name, ", ".join(subst.values())), "range": (start + 1, end)}


HEAD = re.compile(r"^\s*((?:pub |inline )*(?:sub|fun) )(\w+)\(")


def wrapper(head, callee, new_name, inst=None):
    """A function with the signature of `head`, a copy's function or
    method (on `inst`), that only calls the generic one, `callee`: what
    the generic body tells its callers it keeps at `?String`; None for
    a header it cannot read."""
    m = HEAD.match(head)
    if not m:
        return None
    i = m.end() - 1
    depth = 0
    for j in range(i, len(head)):
        depth += 1 if head[j] in "([" else -1 if head[j] in ")]" else 0
        if depth == 0:
            break
    params, args, recv = [], [], None
    for p in split_top(head[i + 1:j]):
        if p in ("@", "!@") and inst:
            recv = p[:-1]
            params.append("o: %s%s" % ("!" if recv else "?", inst))
            continue
        pname, _, ty = p.partition(":")
        pname, ty = pname.strip(), ty.strip()
        if not re.fullmatch(r"[a-z_]\w*", pname) or not ty:
            return None
        params.append(p)
        args.append(("!" if ty.startswith("!") else "") + pname)
    if inst and recv is None:
        return None
    rest = head[j + 1:]
    call = callee + "(" + ", ".join(args) + ")"
    if inst:
        rest = re.sub(r"\b\w+__S\b", inst, rest).replace("@", "o")
        call = recv + "o." + call
    if rest.startswith("!"):
        call += "!"
    return [m.group(1) + new_name + "(" + ", ".join(params) + ")" + rest, "  " + call]


def units(copy, hit):
    """The wrappers that judge the copy's errors `hit`: the function's,
    or for an `obj`, each method's with an error, with its errors."""
    if not copy["obj"]:
        w = wrapper(copy["body"][0], copy["generic"], copy["generic"] + "__W")
        return [(w, hit)]
    by = {}
    for ln, msg in hit:
        k = ln - 1
        while k > 0 and not HEAD.match(copy["body"][k]):
            k -= 1
        by.setdefault(k, []).append((ln, msg))
    out = []
    for k, h in by.items():
        if k == 0:
            out.append((None, h))
            continue
        callee = HEAD.match(copy["body"][k]).group(2)
        out.append((wrapper(copy["body"][k], callee, "gdw_%s__" % callee, copy["inst"]), h))
    return out


def check(rig, path):
    p = subprocess.run([rig, "check", os.path.basename(path)], cwd=os.path.dirname(path), capture_output=True, text=True, timeout=120, env={**os.environ, "RIG_NO_CPUQ": "1"})
    errs = []
    for line in (p.stdout + p.stderr).splitlines():
        e = ERROR.match(line)
        if e:
            errs.append((int(e.group(2)), e.group(4)))
    return errs


def checked(rig, path, lines, tail=()):
    """Check `lines`, then the canary, then `tail`: the errors, or
    None when the ownership checker did not run (a type error)."""
    at = len(lines) + 1
    canary = CANARY.rstrip("\n").split("\n")
    open(path, "w").write("\n".join(list(lines) + canary + [""] + list(tail)) + "\n")
    errs = check(rig, path)
    if not any(at <= ln < at + len(canary) for ln, _ in errs):
        return None, errs
    return [e for e in errs if e[0] < at], errs


def judge(rig, path, base):
    """(verdict, details): flag, accepted (as its copies), deferred (a
    copy's error said at each call), refused (as written), or skipped
    (no type parameter, a local module, or a type error)."""
    text = open(path).read()
    if re.search(r"^use (?!std\b)", text, re.M):
        return "skipped", ["local module"]
    lines = text.rstrip("\n").split("\n")
    if not any(DECL.match(line) for line in lines):
        return "skipped", ["no type parameters"]
    os.makedirs(base, exist_ok=True)
    errs, _ = checked(rig, os.path.join(base, "generic.rig"), lines + [""])
    if errs is None:
        return "skipped", ["type error as written"]
    refused = bool(errs)
    why = []
    tail = TAIL
    for inst in INSTANCES:
        copies = [c for c in (concrete(lines, i, inst) for i, line in enumerate(lines) if DECL.match(line)) if c]
        if not copies:
            return "skipped", ["no type parameters"]
        out = lines + [""]
        ranges = []
        for c in copies:
            ranges.append((len(out) + 1, len(out) + len(c["body"])))
            out += c["body"] + [""]
        cerrs, all_errs = checked(rig, os.path.join(base, "concrete.rig"), out, tail)
        if cerrs is None:
            why.append("type error at %s: %s" % ("/".join(inst), "; ".join("%d: %s" % e for e in all_errs[:1])))
            continue
        return verdict(rig, base, lines, errs, refused, copies, ranges, cerrs, tail)
    return "skipped", why


def verdict(rig, base, lines, errs, refused, copies, ranges, cerrs, tail):
    # A copy refused where its generic body is not.
    flagged = []
    for (a, b), c in zip(ranges, copies):
        ga, gb = c["range"]
        hit = [(ln - a + 1, msg) for ln, msg in cerrs if a <= ln <= b and not IGNORE.search(msg)]
        if hit and not any(ga <= ln <= gb for ln, _ in errs):
            flagged.append((c, hit))
    if not flagged:
        return ("refused" if refused else "accepted"), []
    # A copy refused for a store its generic body leaves to each call:
    # the wrapper, at the same instance, is refused for the same.
    wrapped = lines + [""]
    judged = []
    for c, hit in flagged:
        for w, h in units(c, hit):
            at = None
            if w:
                at = (len(wrapped) + 1, len(wrapped) + len(w))
                wrapped += w + [""]
            judged.append((c["name"], at, h))
    werrs, _ = checked(rig, os.path.join(base, "wrapper.rig"), wrapped, tail)
    stores = lambda msgs: {tuple("o" if n == "@" else n for n in pair) for msg in msgs for pair in STORE.findall(msg)}
    left = {}
    for name, at, h in judged:
        if werrs is not None and at:
            said = [msg for ln, msg in werrs if at[0] <= ln <= at[1]]
            if said and stores(m for _, m in h) <= stores(said):
                continue
        left.setdefault(name, []).extend(h)
    if not left:
        return ("refused" if refused else "deferred"), []
    return "flag", sorted(left.items())


GENERIC = re.compile(r"^(pub |inline )*(sub|fun|obj) \w+\[", re.M)


def programs(paths, tree):
    """(label, path) of each program to judge: each PATH's, else each
    program under `tree` that declares a type parameter, labeled by its
    path there."""
    if paths:
        out = []
        for p in paths:
            if os.path.isdir(p):
                out += [(os.path.join(p, f), os.path.join(p, f)) for f in sorted(os.listdir(p)) if f.endswith(".rig")]
            else:
                out.append((p, p))
        return out
    if tree is None:
        try:
            r = subprocess.run(["swarm", "test/rig.rip", "tree"], cwd=ROOT, capture_output=True, text=True)
        except FileNotFoundError:
            sys.exit("generic-diff: swarm (Rip's Swarm) is needed to write test/rig's cases out")
        if r.returncode != 0:
            sys.exit("generic-diff: swarm test/rig.rip tree failed:\n" + r.stdout + r.stderr)
        tree = os.path.join(ROOT, ".zig-cache", "rig-tests", "tree")
    out = []
    for d, _, files in sorted(os.walk(tree)):
        for f in sorted(files):
            path = os.path.join(d, f)
            if f.endswith(".rig") and GENERIC.search(open(path, encoding="utf-8", errors="replace").read()):
                out.append((os.path.relpath(path, tree), path))
    return out


def main():
    args = sys.argv[1:]
    rig = os.path.join(ROOT, "bin", "rig")
    jobs = 4
    known_file = os.path.join(ROOT, "test", "oracle", "generic-diff")
    verbose = False
    tree = None
    floor = 0
    paths = []
    while args:
        a = args.pop(0)
        if a == "--rig":
            rig = os.path.abspath(args.pop(0))
        elif a == "-j":
            jobs = int(args.pop(0))
        elif a == "--known":
            known_file = args.pop(0)
        elif a == "--tree":
            tree = os.path.abspath(args.pop(0))
        elif a == "--floor":
            floor = int(args.pop(0))
        elif a == "-v":
            verbose = True
        else:
            paths.append(os.path.abspath(a))
    known = {}
    if not paths and os.path.exists(known_file):
        for line in open(known_file).read().splitlines():
            if line.strip() and not line.startswith("#"):
                prog, copy, why = line.split(None, 2)
                known[(prog, copy)] = why
    progs = programs(paths, tree)
    tally = {"flag": 0, "known": 0, "accepted": 0, "deferred": 0, "refused": 0, "skipped": 0}
    unexplained = []
    seen = set()
    with tempfile.TemporaryDirectory(prefix="generic-diff-") as tmp:
        with cf.ThreadPoolExecutor(jobs) as pool:
            results = list(pool.map(lambda k: (progs[k][0], judge(rig, progs[k][1], os.path.join(tmp, str(k)))), range(len(progs))))
    for label, (verdict, flagged) in results:
        if verdict != "flag":
            tally[verdict] += 1
            if verbose and verdict == "skipped":
                print("skipped %s: %s" % (label, " / ".join(flagged)))
            continue
        seen.update((label, n) for n, _ in flagged)
        new = [(n, h) for n, h in flagged if (label, n) not in known]
        if not new:
            tally["known"] += 1
            continue
        tally["flag"] += 1
        unexplained.append((label, new))
    for label, new in unexplained:
        for name, hit in new:
            print("FLAG %s %s" % (label, name))
            for ln, msg in hit:
                print("    %d: %s" % (ln, msg))
    # The list stays exact: a listed copy no longer flagged fails too.
    stale = sorted(k for k in known if k not in seen)
    for prog, copy in stale:
        print("STALE %s %s: no longer flagged; remove it from %s" % (prog, copy, os.path.relpath(known_file, ROOT)))
    judged = len(progs) - tally["skipped"]
    print("generic-diff: %d programs: %d flagged, %d known, %d accepted, %d left to each call, %d refused as written, %d skipped" % (
        len(progs), tally["flag"], tally["known"], tally["accepted"], tally["deferred"], tally["refused"], tally["skipped"]))
    if judged < floor:
        print("generic-diff: %d programs judged, fewer than the floor, %d" % (judged, floor))
    sys.exit(1 if unexplained or stale or judged < floor else 0)


if __name__ == "__main__":
    main()
