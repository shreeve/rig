#!/usr/bin/env python3
"""Check that a generic body keeps what its view instance keeps.

    tools/generic-diff.py [--rig BIN] [-j N] [--known FILE] [--tree DIR]
                          [--floor N] [--most-untyped N]
                          [--most-untyped-decls N] [-v] [PATH...]
    tools/generic-diff.py --self-test

A generic body is checked once for every instance (SPEC "Generic
bodies"), so it must refuse what its body would be refused for with a
type parameter written as a view, or have each call at that instance
refused: a program `rig check` accepts with a generic function whose
copy at `T = ?String` it refuses may keep a view it does not say it
keeps, a use after free at that instance.

For each file (each PATH: a `.rig` file, or a directory's `.rig`
files; with none, each case of test/rig under --tree DIR, by default as
`swarm test/rig.rip tree` writes them out, a case of several files
judged in a copy of its directory), each top-level `sub`, `fun`, or
`obj` with type parameters is copied, renamed NAME__S, with each type
parameter written as an instance that holds a read view (INSTANCES):
`?String` where `T` copies (a `Copy` bound) and stands alone, else an
object holding one, copying as `T` does: so a view or an optional of
`T` the declaration writes (`?T`, `!T`, `T?`) means one of a value that
holds a view, never `??String`. Where a bound asks for more than they
give (`T: Shape`), an object of the file that provides that API and
holds a read view (`providers`). `Int` for an `Owned` bound, an error
set of its own for an `Int!E`. Value parameters (`n: Int`) are kept.
Both are checked, each with a canary, a use after drop the ownership
checker always refuses, which shows it ran (a program with a type error
is not checked for ownership, and is left out, as SKIPS counts).

A copy refused at its lines where the generic body is not is a FLAG,
unless a wrapper with the copy's signature that only calls the generic
function (or method) is refused for the same stores (at least one), or
the wrapper's own call is refused at the copy's instance (`bf[?String]`
cannot use `K = ?String`), or, for a copy refused only as it makes another
generic's view instance (`inner[?String]`), at that one: the body
leaves them to each call. A wrapper moves a value its call must move
(`<mk`). Each wrapper is checked alone, before the program, so the
instance check, which says an instance once, at its first call, says
it at the wrapper's.

An API default method's body (one with a body in an `api`) is copied
too, at each plain object of the file that provides the API and does
not give the method itself: `@` its value, each associated type what
the object's method of the same name gives where the API's gives it
bare (`-> Item`). Such a copy refused where the default is not is a
FLAG unless a wrapper that only calls the default on the object is
refused there: the default is left to each call. Errors no view decides are left out (IGNORE).
test/oracle/generic-diff lists the flags the concrete check alone
gives, a line each, `<program> <copy> <why>`; a listed one no longer
flagged fails too. It prints each flag, and the tally, and exits 1 on a
flag, a stale line, fewer programs judged than --floor, or more
with no instance that type-checks than --most-untyped, or more
declarations with none than --most-untyped-decls; -v names each
declaration left out. --self-test checks
when a wrapper's errors excuse a copy's (SELF_TESTS) and exits.
"""
import concurrent.futures as cf
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DECL = re.compile(r"^(pub |inline )*(sub|fun|obj) ([A-Za-z_]\w*)\[")
ERROR = re.compile(r"^(.*?):(\d+):(\d+): error: (.*)$")
# The instances each type parameter is written as, in turn, until the
# copies type-check: by whether its bounds give `Copy` and whether the
# declaration writes a view or an optional of it (`?T`, `!T`, `*T`,
# `T?`), a type that holds a read view. `?String` where `T` stands
# alone; an object that holds one where a view of `T` is written (a
# `??String` means nothing), `GdView__` copying, `GdHold__` not (a body
# that does not copy its `T` is judged at a `T` that does not copy).
# Both stand-ins give `Ord` and `Hash` (and `Eq`, `Print`), as
# `?String` does. A bound of `Owned`: `Int`, which holds no view.
INSTANCES = (
    {(True, False): "?String", (True, True): "GdView__", (False, False): "GdHold__", (False, True): "GdHold__"},
    {(True, False): "GdView__", (True, True): "?String", (False, False): "?String", (False, True): "?String"},
)
TAIL = ("error GdErr__", "  oops", "", "obj GdView__: Ord + Hash", "  s: ?String", "", "obj GdHold__: Ord + Hash", "  s: ?String", "  n: String")
# Errors a copy may give that no view decides: lints, a move of a
# value that copies at `?String`, and a copy of one that does not at
# `GdHold__` (a `$plain(T)` branch the copy does not narrow).
IGNORE = re.compile(r"never read|it copies, so `<`|which can't be copied")
STORE = re.compile(r"stores a view of `(\w+)` in `(@|\w+)`")
# A wrapper's call that passes a value it must move (`pick(mk)`).
MOVE = re.compile(r"and `(\w+)` can't be copied: write `<\1`")
INSTANCE = re.compile(r"`([\w.]+\[[^`]*\])` cannot use `[\w.]+ = ")
# A call of an API's default refused at a type whose associated type
# may hold a view (`Dv.dflt` is an API's default here, ...).
DEFAULT_REFUSED = re.compile(r"`([^`]+)\.(\w+)` is an API's default here")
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


def providers(lines):
    """API: the first plain object of the file that names it and has a
    field that is a read view: the instance of a parameter it bounds."""
    out = {}
    for i, line in enumerate(lines):
        m = OBJ_OF.match(line)
        if m and any(VIEW_FIELD.match(x) for x in lines[i + 1:block(lines, i)]):
            for api in m.group(2).split("+"):
                out.setdefault(api.strip(), m.group(1))
    return out


def concrete(lines, start, plan, given={}):
    """The copy of the generic declaration at lines[start], each type
    parameter written as `given` gives for an API that bounds it, else
    as `plan` does (INSTANCES), its value parameters (`n: Int`) kept;
    None for a parameter it cannot read."""
    head = lines[start]
    m = DECL.match(head)
    name = m.group(3)
    open_at = m.end() - 1
    close_at = bracket(head, open_at)
    if close_at < 0:
        return None
    end = start + 1
    while end < len(lines) and (lines[end] == "" or lines[end].startswith((" ", "\t"))):
        end += 1
    while end > start + 1 and lines[end - 1].strip() == "":
        end -= 1
    text = "\n".join(lines[start:end])
    subst, keep, kept = {}, [], []
    for k, p in enumerate(split_top(head[open_at + 1:close_at - 1])):
        pname, _, bounds = p.partition(":")
        pname, bounds = pname.strip(), bounds.strip()
        if re.fullmatch(r"[a-z_]\w*", pname) and bounds:
            keep.append(k)
            kept.append(p)
            continue
        if not re.fullmatch(r"[A-Z]\w*", pname) or (bounds and not re.match(r"[A-Z]", bounds)):
            return None
        if re.search(r"[\w\])?]!%s\b" % pname, text):
            # An error set (`Int!E`): one of its own, which holds nothing.
            subst[pname] = "GdErr__"
            continue
        held = bool(re.search(r"[?!*]%s\b|\b%s\?" % (pname, pname), text))
        copies = bool(re.search(r"\bCopy\b", bounds))
        api = next((b.strip() for b in bounds.split("+") if b.strip() in given), None)
        # An API built on `Owned` gives it (`api Job: Owned`).
        owned = {"Owned"} | {a.group(1) for a in map(API.match, lines) if a and re.search(r"\bOwned\b", a.group(2) or "")}
        subst[pname] = "Int" if any(b.strip() in owned for b in bounds.split("+")) else given[api] if api else plan[(copies, held)]
    copy_name = name + "__S"
    brackets = "[%s]" % ", ".join(kept) if kept else ""
    body = [head[:m.start(3)] + copy_name + brackets + head[close_at:]] + lines[start + 1:end]

    def refs(code):
        # `Name[args]` in the object's own body: its copy, at the
        # value arguments.
        out, i = "", 0
        for r in re.finditer(r"\b%s\[" % re.escape(name), code):
            if r.start() < i:
                continue
            j = bracket(code, r.end() - 1)
            if j < 0:
                break
            args = split_top(code[r.end():j - 1])
            vals = [args[k] for k in keep if k < len(args)]
            out += code[i:r.start()] + copy_name + ("[%s]" % ", ".join(vals) if vals else "")
            i = j
        return out + code[i:]

    out = []
    for k, line in enumerate(body):
        code, hash_, comment = line.partition("#") if '"' not in line else (line, "", "")
        if m.group(2) == "obj" and k > 0:
            code = refs(code)
            code = re.sub(r"\b%s\b(?!__S)" % re.escape(name), copy_name, code)
        for p, t in subst.items():
            code = re.sub(r"\b%s\b" % re.escape(p), t, code)
        out.append(code + hash_ + comment)
    inst = None if kept else "%s[%s]" % (name, ", ".join(subst.values()))
    return {"name": copy_name, "generic": name, "obj": m.group(2) == "obj", "body": out, "inst": inst, "range": (start + 1, end)}


HEAD = re.compile(r"^\s*((?:pub |inline )*(?:sub|fun) )(\w+)\(")


API = re.compile(r"^(?:pub )?api (\w+)(?:\s*:\s*(.+))?$")
OBJ_OF = re.compile(r"^(?:pub )?obj (\w+): (.+)$")
VIEW_FIELD = re.compile(r"^  (?:pub )?\w+: \?\w")
MEMBER = re.compile(r"^  ((?:pub |inline )*(?:sub|fun) )(\w+)\((.*)$")
RETURNS = re.compile(r"->\s*(.+?)(?:\s+from\b.*)?$")


def block(lines, start):
    """The end of the indented block under lines[start]."""
    end = start + 1
    while end < len(lines) and (lines[end] == "" or lines[end].startswith((" ", "\t"))):
        end += 1
    while end > start + 1 and lines[end - 1].strip() == "":
        end -= 1
    return end


def members(lines, start, end):
    """name: (first line, end) of each method declared in lines[start:end]."""
    out = {}
    for i in range(start, end):
        m = MEMBER.match(lines[i])
        if m:
            j = i + 1
            while j < end and (lines[j] == "" or lines[j].startswith("    ")):
                j += 1
            while j > i + 1 and lines[j - 1].strip() == "":
                j -= 1
            out[m.group(2)] = (i, j)
    return out


def defaults(lines):
    """A copy of each API default method's body (one with a body) at
    each type of the file that provides the API and takes the default:
    `@` its value, each associated type what the type's method of the
    same name gives where the API's gives it bare (`-> Item`). A plain
    object only; one whose bindings this cannot read is left out."""
    apis = {}
    for i, line in enumerate(lines):
        m = API.match(line)
        if not m:
            continue
        end = block(lines, i)
        assoc = [t.group(1) for t in (re.match(r"^  type (\w+)\s*$", lines[k]) for k in range(i + 1, end)) if t]
        ms = members(lines, i + 1, end)
        bases = [x.strip() for x in (m.group(2) or "").split("+") if x.strip()]
        apis[m.group(1)] = (assoc, ms, {n: (a, b) for n, (a, b) in ms.items() if b > a + 1}, bases)

    def closure(api, seen):
        # The API and those it builds on, each once.
        if api in seen or api not in apis:
            return []
        seen.add(api)
        out = [api]
        for b in apis[api][3]:
            out += closure(b, seen)
        return out

    out = []
    for i, line in enumerate(lines):
        m = OBJ_OF.match(line)
        if not m:
            continue
        t = m.group(1)
        own = members(lines, i + 1, block(lines, i))
        seen = set()
        for api in [a for x in m.group(2).split("+") for a in closure(x.strip(), seen)]:
            group = closure(api, set())
            assoc = [x for g in group for x in apis[g][0]]
            sigs = {n: v for g in group for n, v in apis[g][1].items()}
            bodies = apis[api][2]
            bind = {}
            for a in assoc:
                for n, (k, _) in sigs.items():
                    r = RETURNS.search(lines[k])
                    if r and r.group(1).strip() == a and n in own:
                        tr = RETURNS.search(lines[own[n][0]])
                        if tr:
                            bind[a] = tr.group(1).strip()
                            break
            for name, (a, b) in bodies.items():
                if name in own:
                    continue
                head = lines[a]
                if any(x not in bind for x in assoc if re.search(r"\b%s\b" % x, "\n".join(lines[a:b]))):
                    continue
                hm = MEMBER.match(head)
                params = hm.group(3)
                recv = re.match(r"\s*([?!]?)@\s*(,\s*|\))", params)
                if not recv:
                    continue
                rest = params[recv.end():] if recv.group(2) != ")" else ")" + params[recv.end():]
                sep = ", " if recv.group(2) != ")" else ""
                copy_name = "gd_%s_%s__S" % (t, name)
                new_head = hm.group(1) + copy_name + "(o: %s%s%s%s" % (recv.group(1) or "", t, sep, rest)
                body = [new_head] + [x[2:] if x.startswith("  ") else x for x in lines[a + 1:b]]
                outl = []
                for k, x in enumerate(body):
                    code, hash_, comment = x.partition("#") if '"' not in x else (x, "", "")
                    if k == 0:
                        # The default's `from` names what `@` may give at
                        # any type; the copy's result says only what its
                        # body gives.
                        code = re.sub(r"\s+from\s+[^#]*$", "", code)
                    code = re.sub(r"@(?=[A-Za-z_])", "o.", code)
                    code = code.replace("@", "o")
                    code = re.sub(r"\bSelf\b", t, code)
                    for x2, ty in bind.items():
                        code = re.sub(r"\b%s\b" % x2, ty, code)
                    outl.append(code + hash_ + comment)
                out.append({"name": copy_name, "generic": name, "obj": False, "body": outl, "inst": None, "range": (a + 1, b), "default": (t, name)})
    return out


def wrapper(head, callee, new_name, inst=None, moves=()):
    """A function with the signature of `head`, a copy's function or
    method (on `inst`), that only calls the generic one, `callee`: what
    the generic body tells its callers it keeps at `?String`, moving
    the parameters `moves` names (`<mk`); None for a header it cannot
    read."""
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
        if p in ("@", "?@", "!@") and inst:
            recv = p[:-1].strip("?")
            params.append("o: %s%s" % ("!" if recv else "?", inst))
            continue
        pname, _, ty = p.partition(":")
        pname, ty = pname.strip(), ty.strip()
        if not re.fullmatch(r"[a-z_]\w*", pname) or not ty:
            return None
        params.append(p)
        args.append(("!" if ty.startswith("!") else "<" if pname in moves else "") + pname)
    rest = head[j + 1:]
    if inst:
        params = [re.sub(r"\bSelf\b", inst, p) for p in params]
        rest = re.sub(r"\bSelf\b", inst, rest)
    call = callee + "(" + ", ".join(args) + ")"
    if inst:
        rest = re.sub(r"\b\w+__S\b", inst, rest).replace("@", "o")
        # A method with no self is called through the type.
        call = (inst if recv is None else recv + "o") + "." + call
    if rest.startswith("!"):
        call += "!"
    return [m.group(1) + new_name + "(" + ", ".join(params) + ")" + rest, "  " + call]


def units(copy, hit):
    """The wrappers that judge the copy's errors `hit`: the function's,
    or for an `obj`, each method's with an error, with its errors; each
    a function of the parameters it moves (`wrapper`), or None."""
    if not copy["obj"]:
        return [(lambda moves: wrapper(copy["body"][0], copy["generic"], copy["generic"] + "__W", moves=moves), hit)]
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
        out.append((lambda moves, k=k, callee=callee: wrapper(copy["body"][k], callee, "gdw_%s__" % callee, copy["inst"], moves), h))
    return out


def check(rig, ws):
    """The errors `rig check` gives the workspace's program at its
    file under test, (line, message) each."""
    p = subprocess.run([rig, "check", os.path.relpath(ws["root"], ws["dir"])], cwd=ws["dir"], capture_output=True, text=True, timeout=120, env={**os.environ, "RIG_NO_CPUQ": "1"})
    errs = []
    for line in (p.stdout + p.stderr).splitlines():
        e = ERROR.match(line)
        if e and os.path.normpath(os.path.join(ws["dir"], e.group(1))) == ws["file"]:
            errs.append((int(e.group(2)), e.group(4)))
    return errs


def checked(rig, ws, lines, tail=()):
    """Check the program with the file under test as `lines`, then the
    canary, then `tail`: its errors there, or None when the ownership
    checker did not run (a type error)."""
    at = len(lines) + 1
    canary = CANARY.rstrip("\n").split("\n")
    open(ws["file"], "w").write("\n".join(list(lines) + canary + [""] + list(tail)) + "\n")
    errs = check(rig, ws)
    if not any(at <= ln < at + len(canary) for ln, _ in errs):
        return None, errs
    return [e for e in errs if e[0] < at], errs


# Why a program is left out, as the tally counts it.
SKIPS = (
    ("none", "no type parameters"),
    ("module", "of a program of several modules"),
    ("written", "a type error as written"),
    ("params", "no parameter the copy can write"),
    ("viewless", "a use bounds it to no view"),
    ("instance", "no instance type-checks"),
)


def judge(rig, path, case, base, tried):
    """(verdict, details) of the file `path`, of the program whose
    directory is `case` (or the file alone): flag, accepted (as its
    copies), deferred (a copy's error said at each call), refused (as
    written), or a skip (SKIPS) with why. It is judged in a copy of the
    program under `base`. `tried` gets each declaration with type
    parameters: its name, and "judged" or the skip that left it out."""
    text = open(path).read()
    w = os.path.join(base, "w")
    if case:
        shutil.copytree(case, w)
        ws = {"dir": w, "root": os.path.join(w, "main.rig"), "file": os.path.normpath(os.path.join(w, os.path.relpath(path, case)))}
    elif re.search(r"^use (?!std\b)", text, re.M):
        return "module", []
    else:
        os.makedirs(w)
        ws = {"dir": w, "root": os.path.join(w, "main.rig"), "file": os.path.join(w, "main.rig")}
    lines = text.rstrip("\n").split("\n")
    dflts = defaults(lines)
    if not any(DECL.match(line) for line in lines) and not dflts:
        return "none", []
    errs, _ = checked(rig, ws, lines + [""])
    if errs is None:
        return "written", []
    refused = bool(errs)
    held = judge_defaults(rig, ws, lines, errs, dflts)
    if not any(DECL.match(line) for line in lines):
        return ("flag", held) if held else (("refused" if refused else "accepted"), [])
    why = []
    given = providers(lines)
    owned = False
    plans = [(p, {}) for p in INSTANCES] + ([(INSTANCES[0], given)] if given else [])
    decls = [i for i, line in enumerate(lines) if DECL.match(line)]
    names = {i: "%s:%d" % (DECL.match(lines[i]).group(3), i + 1) for i in decls}
    tried.update((n, "instance") for n in names.values())
    # Where no plan types every copy, each declaration is judged alone.
    found = []
    for at in [decls] + ([[i] for i in decls] if len(decls) > 1 else []):
        for k, (plan, own) in enumerate(plans):
            read = [(i, concrete(lines, i, plan, own)) for i in at]
            copies = [c for _, c in read if c]
            if not copies:
                tried.update((names[i], "params") for i in at)
                if at is decls:
                    return "params", []
                break
            out = lines + [""]
            ranges = []
            for c in copies:
                ranges.append((len(out) + 1, len(out) + len(c["body"])))
                out += c["body"] + [""]
            cerrs, all_errs = checked(rig, ws, out, TAIL)
            if cerrs is None:
                if at is decls:
                    why.append("instance %d: %s" % (k + 1, "; ".join("%d: %s" % e for e in all_errs[:1])))
                    owned = bool(all_errs) and "may hold a view" in all_errs[0][1]
                continue
            found.append(verdict(rig, ws, lines, errs, refused, copies, ranges, cerrs, TAIL))
            tried.update((names[i], "judged" if c else "params") for i, c in read)
            break
        if at is decls and found:
            break
    if found:
        flagged = sorted(held + [f for v, fl in found if v == "flag" for f in fl])
        if flagged:
            return "flag", flagged
        return next((v for v in ("deferred", "refused") if any(v == f[0] for f in found)), "accepted"), []
    if held:
        return "flag", held
    # A type argument the program's own use bounds to hold no view
    # (`Gn[?String]` cannot use `T = ?String`): no instance has one.
    return ("viewless" if owned else "instance"), why


def judge_defaults(rig, ws, lines, errs, dflts):
    """The flags of the API default copies `dflts` (`defaults`): a copy
    refused where its default body is not, unless the program refuses
    the type for taking the default. Each is checked alone; one that
    does not type-check is left out."""
    norm = lambda t: t.replace(" ", "")
    out = []
    for c in dflts:
        a = len(lines) + 2
        cerrs, _ = checked(rig, ws, lines + [""] + c["body"] + [""], TAIL)
        if cerrs is None:
            continue
        hit = [(ln - a + 1, msg) for ln, msg in cerrs if a <= ln < a + len(c["body"]) and not IGNORE.search(msg)]
        ga, gb = c["range"]
        if not hit or any(ga <= ln <= gb for ln, _ in errs):
            continue
        # A wrapper that calls the default at the type: refused there,
        # it is left to each call.
        t, name = c["default"]
        w = default_wrapper(c)
        if w:
            werrs, _ = checked(rig, ws, w + [""] + lines + [""], TAIL)
            if werrs is not None and any(m and norm(m.group(1)) == norm(t) and m.group(2) == name for ln, msg in werrs if ln <= len(w) for m in [DEFAULT_REFUSED.search(msg)]):
                continue
        out.append((c["name"], hit))
    return out


def default_wrapper(c):
    """A function with the signature of the default's copy `c` that
    only calls the default on its `o`; None for a header it cannot
    read."""
    m = HEAD.match(c["body"][0])
    if not m:
        return None
    head = c["body"][0]
    i = m.end() - 1
    depth = 0
    for j in range(i, len(head)):
        depth += 1 if head[j] in "([" else -1 if head[j] in ")]" else 0
        if depth == 0:
            break
    params = split_top(head[i + 1:j])
    if not params or not params[0].startswith("o:"):
        return None
    args = []
    for p in params[1:]:
        pname, _, ty = p.partition(":")
        if not re.fullmatch(r"[a-z_]\w*", pname.strip()):
            return None
        args.append(("!" if ty.strip().startswith("!") else "") + pname.strip())
    recv = params[0][2:].strip()
    sig = "!" if recv.startswith("!") else ""
    call = "%so.%s(%s)" % (sig, c["default"][1], ", ".join(args))
    if head[j + 1:].lstrip().startswith("!"):
        call += "!"
    return [m.group(1) + c["name"].replace("__S", "__W") + head[i:], "  " + call]


def excused(inst, hit, said):
    """Whether the wrapper's errors `said` leave the copy's errors `hit`
    (messages, at `inst`) to each call: the wrapper is refused for the
    same stores (at least one), or its own call at the copy's instance (`bf[?String]`
    cannot use `K = ?String`), or, where the copy is refused only as it
    makes another generic's view instance (`inner[?String]`), at that
    one."""
    stores = lambda msgs: {tuple("o" if n == "@" else n for n in pair) for msg in msgs for pair in STORE.findall(msg)}
    norm = lambda t: t.replace(" ", "")
    insts = lambda msgs: {norm(m.group(1)) for msg in msgs for m in [INSTANCE.search(msg)] if m}
    if not hit or not said:
        return False
    # The empty set of stores is no store: a copy refused for none is
    # not excused by whatever else the wrapper is refused for.
    held = stores(hit)
    if held and held <= stores(said):
        return True
    by = insts(said)
    if inst and norm(inst) in by:
        return True
    return all(INSTANCE.search(m) for m in hit) and insts(hit) <= by


SELF_TESTS = (
    # (instance, the copy's errors, the wrapper's errors, excused)
    ("bf[?String]", ["stores a view of `x` in `o`, which its caller reaches"], ["stores a view of `x` in `o`, which its caller reaches"], True),
    ("bf[?String]", ["stores a view of `x` in `o`, which its caller reaches"], ["`bf[?String]` cannot use `K = ?String`: ..."], True),
    ("bf[?String]", ["`inner[?String]` cannot use `T = ?String`: ..."], ["`inner[?String]` cannot use `T = ?String`: ..."], True),
    # A copy refused for no store is not excused by any wrapper error,
    # one in the wrapper's own signature among them.
    ("bf[?String]", ["cannot return a view of `t`, which belongs to this function"], ["`o: ?Dv` cannot hold a view of memory it does not own"], False),
    ("bf[?String]", ["stores a view of `x` in `o`, which its caller reaches"], ["stores a view of `y` in `o`, which its caller reaches"], False),
    ("bf[?String]", ["stores a view of `x` in `o`, which its caller reaches"], [], False),
    # A method's store into `@` is the wrapper's into `o`.
    ("Map[?String]", ["`put` stores a view of `k` in `@`, which its caller reaches"], ["`gdw_put__` stores a view of `k` in `o`, which its caller reaches"], True),
    ("bf[?String]", ["`inner[?String]` cannot use `T = ?String`: ..."], ["`bf[Int]` cannot use `K = Int`: ..."], False),
)


def self_test():
    bad = [t for t in SELF_TESTS if excused(*t[:3]) != t[3]]
    for inst, hit, said, want in bad:
        print("self-test: excused(%r, %r, %r) is %s, wanted %s" % (inst, hit, said, not want, want))
    sys.exit(1 if bad else 0)


def verdict(rig, ws, lines, errs, refused, copies, ranges, cerrs, tail):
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
    # the wrapper, at the same instance, is refused for the same. Each
    # wrapper is checked alone, before the program, so the instance
    # check, which says an instance once, at its first call, says it at
    # the wrapper's.
    left = {}
    for c, hit in flagged:
        for make, h in units(c, hit):
            w = make(()) if make else None
            if w:
                werrs, _ = checked(rig, ws, w + [""] + lines + [""], tail)
                said = [msg for ln, msg in werrs or () if 1 <= ln <= len(w)]
                # A value the call must move is moved (`<mk`), so the
                # wrapper's own call is what its errors say.
                moves = {m.group(1) for msg in said for m in [MOVE.search(msg)] if m}
                if moves:
                    w = make(moves)
                    werrs, _ = checked(rig, ws, w + [""] + lines + [""], tail)
                    said = [msg for ln, msg in werrs or () if 1 <= ln <= len(w)]
                if werrs is not None and excused(c["inst"], [m for _, m in h], said):
                    continue
            left.setdefault(c["name"], []).extend(h)
    if not left:
        return ("refused" if refused else "deferred"), []
    return "flag", sorted(left.items())


GENERIC = re.compile(r"^(pub |inline )*(sub|fun|obj) \w+\[", re.M)
API_ANY = re.compile(r"^(?:pub )?api \w+", re.M)


def programs(paths, tree):
    """(label, path, case) of each file to judge: each PATH, else each
    file under `tree` that declares a type parameter, labeled by its
    path there, with the directory of its case where that has several
    files."""
    if paths:
        out = []
        for p in paths:
            if os.path.isdir(p):
                out += [(os.path.join(p, f), os.path.join(p, f), None) for f in sorted(os.listdir(p)) if f.endswith(".rig")]
            else:
                out.append((p, p, None))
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
            if f.endswith(".rig") and (lambda t: GENERIC.search(t) or (API_ANY.search(t) and defaults(t.rstrip("\n").split("\n"))))(open(path, encoding="utf-8", errors="replace").read()):
                # A case of several files is its directory (`<kind>/<area>/<name>/`).
                parts = os.path.relpath(path, tree).split(os.sep)
                case = os.path.join(tree, *parts[:3]) if len(parts) > 3 else None
                out.append((os.path.relpath(path, tree), path, case))
    return out


def main():
    args = sys.argv[1:]
    rig = os.path.join(ROOT, "bin", "rig")
    jobs = 4
    known_file = os.path.join(ROOT, "test", "oracle", "generic-diff")
    verbose = False
    tree = None
    floor = 0
    most_instance = None
    most_decls = None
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
        elif a == "--most-untyped":
            most_instance = int(args.pop(0))
        elif a == "--most-untyped-decls":
            most_decls = int(args.pop(0))
        elif a == "-v":
            verbose = True
        elif a == "--self-test":
            self_test()
        else:
            paths.append(os.path.abspath(a))
    known = {}
    if not paths and os.path.exists(known_file):
        for line in open(known_file).read().splitlines():
            if line.strip() and not line.startswith("#"):
                prog, copy, why = line.split(None, 2)
                known[(prog, copy)] = why
    progs = programs(paths, tree)
    tally = {"flag": 0, "known": 0, "accepted": 0, "deferred": 0, "refused": 0, **{k: 0 for k, _ in SKIPS}}
    unexplained = []
    seen = set()
    with tempfile.TemporaryDirectory(prefix="generic-diff-") as tmp:
        with cf.ThreadPoolExecutor(jobs) as pool:
            tried = [{} for _ in progs]
            results = list(pool.map(lambda k: (progs[k][0], judge(rig, progs[k][1], progs[k][2], os.path.join(tmp, str(k)), tried[k])), range(len(progs))))
    # Each declaration counts by itself: a file is judged where one is.
    decls = {"judged": 0, "params": 0, "instance": 0}
    for (label, _), t in zip(results, tried):
        for why in t.values():
            decls[why] += 1
        if verbose:
            for name, why in t.items():
                if why != "judged":
                    print("left out %s %s: %s" % (label, name, dict(SKIPS)[why]))
    for label, (verdict, flagged) in results:
        if verdict != "flag":
            tally[verdict] += 1
            if verbose and verdict in dict(SKIPS):
                print("skipped %s: %s%s" % (label, dict(SKIPS)[verdict], "".join(" / " + w for w in flagged)))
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
    judged = tally["flag"] + tally["known"] + tally["accepted"] + tally["deferred"] + tally["refused"]
    print("generic-diff: %d programs: %d judged (%d flagged, %d known, %d accepted, %d left to each call, %d refused as written); skipped: %s" % (
        len(progs), judged, tally["flag"], tally["known"], tally["accepted"], tally["deferred"], tally["refused"],
        ", ".join("%d %s" % (tally[k], why) for k, why in SKIPS)))
    print("generic-diff: %d declarations: %d judged; left out: %d no parameter the copy can write, %d no instance type-checks" % (sum(decls.values()), decls["judged"], decls["params"], decls["instance"]))
    low = judged < floor
    if low:
        print("generic-diff: %d programs judged, fewer than the floor, %d" % (judged, floor))
    untyped = False
    for most, n, what in ((most_instance, tally["instance"], "programs"), (most_decls, decls["instance"], "declarations")):
        if most is not None and n > most:
            untyped = True
            print("generic-diff: %d %s with no instance that type-checks, more than %d" % (n, what, most))
    sys.exit(1 if unexplained or stale or low or untyped else 0)


if __name__ == "__main__":
    main()
