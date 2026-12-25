#!/usr/bin/env python3
"""Check that a generic body keeps what its view instance keeps.

    tools/generic-diff.py [--rig BIN] [-j N] [--known FILE] [--tree DIR]
                          [--floor N] [--bounds-floor N]
                          [--most-untyped N] [--most-untyped-decls N]
                          [-v] [PATH...]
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
holds a read view, or gives an associated type that does, `Iter` among
them (`providers`), each `I.Item` as it gives it. `Int` for an `Owned`
bound, an error set of its own for an `Int!E`. Value parameters
(`n: Int`) are kept. A block an `if $plain(T)` keeps from the instance is
left out (`compiled`).
Both are checked, each with a canary, a use after drop the ownership
checker always refuses, which shows it ran (a program with a type error
is not checked for ownership, and is left out, as SKIPS counts).

A method declared outside its type whose brackets bound a parameter
(`fun Bag[T: Copy].out(?@)`) is copied alone, as a function of its self
at an instance its bounds allow (`method_copy`): the type's copy stands
for every `T`, and the method for some. A program is judged when each
such method in it is.

A copy refused at its lines where the generic body is not is a FLAG,
unless a wrapper with the copy's signature that only calls the generic
function (or method) is refused for the same stores (at least one), or
the wrapper's own call is refused at the copy's instance (`bf[?String]`
cannot use `K = ?String`, or breaks a rule in the generic body), or, for
a copy refused only as it makes another generic's view instance
(`inner[?String]`), at that one, or in the generic body itself once the
program's `main` is empty (`without_main`): the body leaves them to each
call. A wrapper moves a value its call must move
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
flag, a stale line, fewer programs judged than --floor, fewer
methods under bounds judged than --bounds-floor, or more programs
with no instance that type-checks than --most-untyped, or more
declarations with none than --most-untyped-decls; -v names each
declaration left out. --self-test checks
when a wrapper's errors excuse a copy's (SELF_TESTS), how a copy is
written, and that methods under bounds are copied and judged
(METHOD_TESTS, with $RIG or bin/rig), and exits.
"""
import concurrent.futures as cf
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DECL = re.compile(r"^(pub |inline )*(sub|fun|obj|enum) ([A-Za-z_]\w*)\[")
# A method declared outside its type, up to its type's brackets, and the
# name after them (`fun Bag[T: Copy].out`); the type those brackets
# belong to.
METHOD = re.compile(r"\.(\w+)(?=[\[(])")
OWNER = re.compile(r"^(?:pub )?(?:obj|enum) (\w+)\[")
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
# The instance a message refuses: of a function or a type
# (`bf[?String]`), or of a method under bounds (`Bag[?String].out`).
INSTANCE = re.compile(r"`([\w.]+\[[^`]*\](?:\.\w+)?)` (?:cannot use `[\w.]+ = |breaks a rule in the generic body)")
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


def holders(lines):
    """The file's types that hold a read view: an object with a field,
    or an enum with a payload, whose type is one or names one of them."""
    decls = {}
    for i, line in enumerate(lines):
        m = TYPE.match(line)
        if m:
            decls[m.group(1)] = "\n".join(x.partition("#")[0] for x in lines[i + 1:block(lines, i)] if FIELD.match(x) or PAYLOAD.match(x))
    out = {n for n, text in decls.items() if re.search(r"[:\[(] *\(?\?\w", text)}
    while True:
        more = {n for n, text in decls.items() if n not in out and any(re.search(r"\b%s\b" % re.escape(h), text) for h in out)}
        if not more:
            return out
        out |= more


def viewing(lines):
    """Whether a type of the file, as written, is a read view or holds one."""
    held = holders(lines)
    return lambda t: "?" in t.lstrip("(")[:1] or any(re.search(r"\b%s\b" % re.escape(h), t) for h in held)


def imported(file, root):
    """The modules the program's file `file` sees, `root` its directory:
    what names one there (`lib.`, nothing for the other files of its own
    directory module) and its lines."""
    read = lambda files: [line for f in files for line in open(f).read().rstrip("\n").split("\n") + [""]]
    within = lambda d: [os.path.join(d, f) for f in sorted(os.listdir(d)) if f.endswith(".rig")]
    here = os.path.dirname(file)
    out = [] if here == root else [("", read(f for f in within(here) if f != file))]
    for m in re.finditer(r"^use (\w+)(?: as (\w+))?\s*$", open(file).read(), re.M):
        one = os.path.join(root, m.group(1))
        out.append(((m.group(2) or m.group(1)) + ".", read([one + ".rig"] if os.path.isfile(one + ".rig") else within(one) if os.path.isdir(one) else [])))
    return out


def providers(lines, mods=()):
    """API: (object, {associated type: its type}) for the first plain
    object of the file that provides the API (names it, or for `Iter`
    declares `next`) and holds a read view, or gives an associated type
    that is one or holds one: the instance of a parameter it bounds. One
    of an API built on others provides those too, and gives what they
    declare, but for a name two of them do, which no `I.Item` means.
    `mods` are the modules it sees (`imported`), whose APIs and objects
    are named through them; an object of its own comes first."""
    files = [("", lines)] + list(mods)
    known = {at + m.group(1) for at, text in files for m in map(API.match, text) if m}
    names = lambda at, text: [at + a if at + a in known else a for a in [a.strip() for a in (text or "").split("+")] if a]
    assoc, over = {}, {}
    for at, text in files:
        for i, line in enumerate(text):
            m = API.match(line)
            if m:
                over[at + m.group(1)] = names(at, m.group(2))
                end = block(text, i)
                types = [t.group(1) for t in map(ASSOC.match, text[i + 1:end]) if t]
                sigs = {n: RETURNS.search(text[k]) for n, (k, _) in members(text, i + 1, end).items()}
                assoc[at + m.group(1)] = {t: [n for n, r in sigs.items() if r and r.group(1).strip() == t] for t in types}

    def built(api):
        # The API and those it builds on, each once.
        found = [api]
        for a in found:
            found += [b for b in over.get(a, []) if b not in found]
        return found

    out = {}
    for at, text in files:
        held, views = holders(text), viewing(text)
        for i, line in enumerate(text):
            m = OBJ_PLAIN.match(line)
            if not m:
                continue
            gives = {n: r.group(1).strip() for n, (k, _) in members(text, i + 1, block(text, i)).items() for r in [RETURNS.search(text[k])] if r}
            own = {a: {t: next((gives[n] for n in ns if n in gives), None) for t, ns in types.items()} for a, types in assoc.items()}
            if gives.get("next", "").endswith("?"):
                own["Iter"] = {"Item": re.sub(r"^\((.*)\)$", r"\1", gives["next"][:-1])}
            apis = {}
            for api in [b for a in names(at, m.group(2)) for b in built(a)] + ["Iter"] * ("Iter" in own):
                each = [(t, ty) for a in built(api) for t, ty in own.get(a, {}).items()]
                apis[api] = {t: ty for t, ty in each if sum(t == u for u, _ in each) == 1}
            for api, bind in apis.items():
                if None not in bind.values() and (m.group(1) in held or any(map(views, bind.values()))):
                    out.setdefault(api, (at + m.group(1), bind))
    return out


PLAIN = re.compile(r"\$plain\(([A-Z]\w*)\)")


def compiled(body, subst):
    """`body` without the blocks an `if $plain(T)` of its own line keeps
    from the instance: a type that holds a view is not plain, `Int` is.
    Only a condition of `and`s that one such test decides is read."""
    def answer(cond):
        # False where the instance's types make the condition false,
        # True where they make it true, else None.
        said = []
        for c in cond.split(" and "):
            m = re.fullmatch(r"(not )?\$plain\(([A-Z]\w*)\)", c.strip())
            said.append((subst[m.group(2)] == "Int") != bool(m.group(1)) if m and m.group(2) in subst else None)
        return False if False in said else True if all(said) else None

    out, i = list(body), 1
    while i < len(out):
        m = re.match(r"^( *)if ([^#]*?)\s*$", out[i])
        if not m or not PLAIN.search(m.group(2)) or " or " in m.group(2) or answer(m.group(2)) is None:
            i += 1
            continue
        pad, holds = m.group(1), answer(m.group(2))
        end = lambda k: next((j for j in range(k, len(out)) if out[j].strip() and not out[j].startswith(pad + " ")), len(out))
        then = (i + 1, end(i + 1))
        other = re.match(r"^%selse( if .*)?\s*$" % pad, out[then[1]]) if then[1] < len(out) else None
        rest = (then[1] + 1, end(then[1] + 1)) if other else None
        if other and other.group(1):
            if holds:
                i += 1
                continue
            out[i:then[1] + 1] = [pad + other.group(1).strip()]
            continue
        stay = then if holds else rest
        kept = [x[2:] for x in out[stay[0]:stay[1]]] if stay else [pad + "pass"]
        past = (rest or then)[1]
        # What the block goes on with is not reached where the side that
        # stays always returns.
        last = next((x for x in reversed(kept) if x.strip() and not x.startswith(pad + " ")), "")
        if re.match(r"%sreturn\b(?!.* if )" % pad, last) and kept[-1] is last:
            past = next((j for j in range(past, len(out)) if out[j].strip() and not out[j].startswith(pad)), len(out))
        out[i:past] = kept
    return out


def type_bounds(lines, name, k):
    """The bounds of parameter `k` of the type `name`: those its header and
    its methods' brackets write (`fun Bg[M: Mk].q` of `obj Bg[M]`), since one
    type stands for it in all of them."""
    out = []
    for line in lines:
        m = DECL.match(line)
        if not m or m.group(3) != name:
            continue
        close_at = bracket(line, m.end() - 1)
        params = split_top(line[m.end():close_at - 1]) if close_at > 0 else []
        if k < len(params):
            out += [b.strip() for b in params[k].partition(":")[2].split("+")]
    return out


def concrete(lines, start, plan, given={}):
    """The copy of the generic declaration at lines[start], each type
    parameter written as `given` gives for an API that bounds it, each
    associated type of it (`I.Item`) as that object gives it, else as
    `plan` does (INSTANCES), its value parameters (`n: Int`) kept, and
    a block its types do not compile left out (`compiled`); None for a
    parameter it cannot read."""
    head = lines[start]
    views = viewing(lines)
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
    subst, items, keep, kept = {}, {}, [], []
    for k, p in enumerate(split_top(head[open_at + 1:close_at - 1])):
        pname, _, bounds = p.partition(":")
        pname, bounds = pname.strip(), bounds.strip()
        if re.fullmatch(r"[a-z_]\w*", pname) and bounds:
            keep.append(k)
            kept.append(p)
            continue
        if not re.fullmatch(r"[A-Z]\w*", pname) or (bounds and not re.match(r"[A-Z]", bounds) and not any(b.strip() in given for b in bounds.split("+"))):
            return None
        if re.search(r"[\w\])?]!%s\b" % pname, text):
            # An error set (`Int!E`): one of its own, which holds nothing.
            subst[pname] = "GdErr__"
            continue
        held = bool(re.search(r"[?!*]%s\b|\b%s\?" % (pname, pname), text))
        copies = bool(re.search(r"\bCopy\b", bounds))
        # Its own bounds, and after them those the type's others give it.
        apis = [b for b in [b.strip() for b in bounds.split("+")] + type_bounds(lines, name, k) if b in given]
        api = apis[0] if apis else None
        # An API built on `Owned` gives it (`api Job: Owned`).
        owned = {"Owned"} | {a.group(1) for a in map(API.match, lines) if a and re.search(r"\bOwned\b", a.group(2) or "")}
        subst[pname] = "Int" if any(b.strip() in owned for b in bounds.split("+")) else given[api][0] if api else plan[(copies, held)]
        if api and subst[pname] == given[api][0]:
            for b in apis:
                if given[b][0] == given[api][0]:
                    for a, t in given[b][1].items():
                        items.setdefault("%s.%s" % (pname, a), t)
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
    for k, line in enumerate(compiled(body, subst)):
        code, hash_, comment = line.partition("#") if '"' not in line else (line, "", "")
        if m.group(2) in ("obj", "enum") and k > 0:
            code = refs(code)
            code = re.sub(r"\b%s\b(?!__S)" % re.escape(name), copy_name, code)
        for p, t in items.items():
            code = re.sub(r"\b%s\b(\??)" % re.escape(p), lambda x: "(%s)?" % t if x.group(1) else t, code)
        for p, t in subst.items():
            code = re.sub(r"\b%s\b" % re.escape(p), t, code)
        # `from` names what a result views: none for an `I.Item` that
        # views nothing at this instance.
        r = re.search(r"-> *([A-Z]\w*\.[A-Z]\w*)( from\b.*)$", line) if k == 0 else None
        if r and r.group(1) in items and not views(items[r.group(1)]):
            code = code[:code.rindex(" from ")]
        out.append(code + hash_ + comment)
    inst = None if kept else "%s[%s]" % (name, ", ".join(subst.values()))
    return {"name": copy_name, "generic": name, "obj": m.group(2) in ("obj", "enum"), "body": out, "inst": inst, "range": (start + 1, end)}


HEAD = re.compile(r"^\s*((?:pub |inline )*(?:sub|fun) )(\w+)\(")


def method_at(lines, i):
    """(the match of DECL, the end of the type's brackets, the match of
    METHOD) of the method under bounds at lines[i], one written outside
    its type whose brackets bound a type parameter (`fun Bag[T:
    Copy].out(?@)`); else None. Its `T` is not every `T` its type may
    have, so no copy of the type at one instance holds it with the
    type's other methods: it is copied by `method_copy`."""
    m = DECL.match(lines[i])
    if not m or m.group(2) in ("obj", "enum"):
        return None
    close = bracket(lines[i], m.end() - 1)
    n = METHOD.match(lines[i], close) if close > 0 else None
    if not n or not any(re.match(r"[A-Z]\w*\s*:", p) for p in split_top(lines[i][m.end():close - 1])):
        return None
    return m, close, n


def owner_of(lines, name):
    """The parameters of the type `name` this file declares, as written,
    and its text: ([], "") for one it does not declare."""
    for i, line in enumerate(lines):
        m = OWNER.match(line)
        if m and m.group(1) == name:
            close = bracket(line, m.end() - 1)
            return split_top(line[m.end():close - 1]), "\n".join(lines[i:block(lines, i)])
    return [], ""


def modules_of(ws, lines):
    """name: the lines, of each module of the program's own the file
    under test uses."""
    out = {}
    for line in lines:
        m = re.match(r"^use (\w+)$", line)
        path = m and os.path.join(os.path.dirname(ws["file"]), m.group(1) + ".rig")
        if path and os.path.exists(path):
            out[m.group(1)] = open(path).read().split("\n")
    return out


def stand_in(tail, apis, name, wanted):
    """`tail` with its object `name` providing the APIs `wanted` of the
    program's own too, each method that has no default a `panic`; None
    where one has an associated type."""
    at = next(k for k, line in enumerate(tail) if line.startswith("obj %s:" % name))
    end = block(tail, at)
    seen, stubs = set(), []
    for api in [a for w in wanted for a in api_closure(apis, w, seen)]:
        assoc, methods, bodies, _, text = apis[api]
        if assoc:
            return None
        for n, (k, _) in methods.items():
            if n not in bodies:
                stubs += ["", text[k], '    panic("%s")' % name]
    return tail[:at] + [tail[at] + "".join(" + " + w for w in wanted)] + tail[at + 1:end] + stubs + tail[end:]


def method_copy(lines, i, plan, modules=None, provided={}, value=None):
    """The copy of the method under bounds at lines[i]: a function of its
    self, `@`, as the parameter `gd_self__`, a value of the type at the
    instance `plan` gives each parameter by its bounds, the method's and
    the type's in its place (`fun gd_Bag_out__S(gd_self__:
    ?Bag[?String]) -> ?String`). The type is not copied: at that
    instance it is the program's own. `provided` (`providers`) gives an object
    of the program for a parameter an API of it bounds, and its
    associated types; `value`, what an `Int` value parameter is, which
    else the copy takes as one. None for a parameter it cannot read."""
    m, close, n = method_at(lines, i)
    head, name, method = lines[i], m.group(3), n.group(1)
    end = block(lines, i)
    declared, decl_text = owner_of(lines, name)
    text = "\n".join(lines[i:end])
    own_at, own = n.end(), []
    if head[own_at] == "[":
        own_end = bracket(head, own_at)
        if own_end < 0:
            return None
        own, own_at = split_top(head[own_at + 1:own_end - 1]), own_end
    subst, items, args, kept = {}, {}, [], []
    apis, given = apis_of(lines, modules), {}
    params = split_top(head[m.end():close - 1])
    for k, p in enumerate(params + own):
        pname, _, bounds = p.partition(":")
        pname, bounds = pname.strip(), bounds.strip()
        of_type = k < len(params)
        decl = declared[k] if of_type and k < len(declared) else ""
        dname, _, dbounds = decl.partition(":")
        if re.fullmatch(r"[a-z_]\w*", pname):
            # A value parameter (`n`), which the function takes itself.
            ty = bounds or dbounds.strip()
            if not ty:
                return None
            if value and ty == "Int" and of_type:
                subst[pname] = value
                args.append(value)
                continue
            kept.append("%s: %s" % (pname, ty))
            args.append(pname)
            continue
        if not re.fullmatch(r"[A-Z]\w*", pname):
            return None
        # An API of the program's own is provided by a stand-in, which
        # copies where the API builds on `Copy`.
        names = [x.strip() for x in (bounds + "+" + dbounds).split("+") if x.strip()]
        wanted = [x for x in names if x in apis]
        all_bounds = " + ".join(names + [b for w in wanted for a in api_closure(apis, w, set()) for b in apis[a][3]])
        viewed = lambda x, t: bool(re.search(r"[?!*]%s\b|\b%s\?" % (x, x), t))
        held = viewed(pname, text) or (of_type and bool(dname.strip()) and viewed(dname.strip(), decl_text))
        if re.search(r"[\w\])?]!%s\b" % pname, text):
            subst[pname] = "GdErr__"
        else:
            copies = bool(re.search(r"\bCopy\b", all_bounds))
            mine = next((x for x in names if x in provided), None)
            subst[pname] = "Int" if re.search(r"\bOwned\b", all_bounds) else provided[mine][0] if mine else plan[(copies, held)]
            if mine and subst[pname] == provided[mine][0]:
                items.update(("%s.%s" % (pname, a), t) for x in names if provided.get(x, ("",))[0] == subst[pname] for a, t in provided[x][1].items())
            elif wanted and subst[pname] != "Int":
                subst[pname] = "GdView__" if copies else "GdHold__"
                given.setdefault(subst[pname], {}).update(dict.fromkeys(wanted))
        if of_type:
            args.append(subst[pname])
    if head[own_at:own_at + 1] != "(":
        return None
    tail = list(TAIL)
    for stand, wanted in given.items():
        tail = stand_in(tail, apis, stand, wanted)
        if tail is None:
            return None
    inst = "%s[%s]" % (name, ", ".join(args))
    # Its self, by the sigil written before `@`; none, for a method
    # called on the type (`Bag[Int].of(1)`).
    recv = re.match(r"\(\s*([?!<]?)@\s*(,\s*|(?=\)))", head[own_at:])
    params = head[own_at + 1:]
    if recv:
        params = "@: " + ("" if recv.group(1) == "<" else recv.group(1) or "?") + "Self" + (", " if recv.group(2) else "") + head[own_at + recv.end():]
    copy_name = "gd_%s_%s__S" % (name, method)
    brackets = "[%s]" % ", ".join(kept) if kept else ""
    body = compiled([m.group(0)[:m.start(3)] + copy_name + brackets + "(" + params] + lines[i + 1:end], subst)
    out = []
    for line in body:
        code, hash_, comment = line.partition("#") if '"' not in line else (line, "", "")
        code = re.sub(r"@(?=[A-Za-z_])", "gd_self__.", code).replace("@", "gd_self__")
        for p, t in items.items():
            code = re.sub(r"\b%s\b(\??)" % re.escape(p), lambda x: "(%s)?" % t if x.group(1) else t, code)
        for p, t in subst.items():
            code = re.sub(r"\b%s\b" % re.escape(p), t, code)
        out.append(re.sub(r"\bSelf\b", inst, code) + hash_ + comment)
    return {"name": copy_name, "generic": method, "obj": False, "body": out, "inst": None if kept else "%s.%s" % (inst, method), "type": inst, "range": (i + 1, end), "recv": recv.group(1) if recv else None, "tail": tail}


def method_wrapper(c, moves):
    """A function with the signature of the copy `c` of a method under
    bounds that only calls the method on its self (`wrapper`)."""
    w = wrapper(c["body"][0], c["generic"], c["name"].replace("__S", "__W"), moves=moves)
    if not w:
        return None
    if c["recv"] is None:
        return [w[0], "  %s.%s" % (c["type"], w[1].strip())]
    call = re.sub(r"\(([!<]?)gd_self__(, )?", "(", w[1].strip(), count=1)
    return [w[0], "  " + ("" if c["recv"] == "?" else c["recv"]) + "gd_self__." + call]


API = re.compile(r"^(?:pub )?api ([\w.]+)(?:\s*:\s*(.+))?$")
OBJ_OF = re.compile(r"^(?:pub )?obj (\w+): (.+)$")
OBJ_PLAIN = re.compile(r"^(?:pub )?obj (\w+)(?:: (.+))?$")
TYPE = re.compile(r"^(?:pub )?(?:obj|enum) (\w+)(?:[\[:].*)?$")
FIELD = re.compile(r"^  (?:pub )?\w+: ")
PAYLOAD = re.compile(r"^  \w+\(.*\)\s*(?:#.*)?$")
ASSOC = re.compile(r"^  type (\w+)\s*$")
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


def apis_of(lines, modules=None):
    """name: (its associated types, its methods, those with a body, the
    APIs it builds on, the lines it is in) of each API the file
    declares, and as `m.Name`, of each that one of `modules` (name: its
    lines) does."""
    apis = {}
    for mod, text in (modules or {}).items():
        theirs = apis_of(text)
        for name, (assoc, ms, bodies, bases, _) in theirs.items():
            apis["%s.%s" % (mod, name)] = (assoc, ms, bodies, ["%s.%s" % (mod, b) if b in theirs else b for b in bases], text)
    for i, line in enumerate(lines):
        m = API.match(line)
        if not m:
            continue
        end = block(lines, i)
        assoc = [t.group(1) for t in (re.match(r"^  type (\w+)\s*$", lines[k]) for k in range(i + 1, end)) if t]
        ms = members(lines, i + 1, end)
        bases = [x.strip() for x in (m.group(2) or "").split("+") if x.strip()]
        apis[m.group(1)] = (assoc, ms, {n: (a, b) for n, (a, b) in ms.items() if b > a + 1}, bases, lines)
    return apis


def api_closure(apis, api, seen):
    """The API and those of `apis` it builds on, each once."""
    if api in seen or api not in apis:
        return []
    seen.add(api)
    out = [api]
    for b in apis[api][3]:
        out += api_closure(apis, b, seen)
    return out


def defaults(lines):
    """A copy of each API default method's body (one with a body) at
    each type of the file that provides the API and takes the default:
    `@` its value, each associated type what the type's method of the
    same name gives where the API's gives it bare (`-> Item`). A plain
    object only; one whose bindings this cannot read is left out."""
    apis = apis_of(lines)
    closure = lambda api, seen: api_closure(apis, api, seen)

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
    if "recv" in copy:
        return [(lambda moves: method_wrapper(copy, moves), hit)]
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
    methods = [i for i in range(len(lines)) if method_at(lines, i)]
    bounded, unjudged = judge_methods(rig, ws, lines, errs, methods, tried)
    held += bounded
    decls = [i for i, line in enumerate(lines) if DECL.match(line) and i not in methods]
    # A program is judged when every method under bounds is, too.
    rest = ("flag", sorted(held)) if held else ("instance", unjudged) if unjudged else None
    if not decls:
        return rest or (("refused" if refused else "accepted"), [])
    why = []
    given = providers(lines, imported(ws["file"], ws["dir"]))
    owned = False
    plans = [(p, {}) for p in INSTANCES] + ([(INSTANCES[0], given)] if given else [])
    names = {i: "%s:%d" % (DECL.match(lines[i]).group(3), i + 1) for i in decls}
    tried.update((n, "instance") for n in names.values())
    # Where no plan types every copy, each declaration is judged alone.
    found = []
    for at in [decls] + ([[i] for i in decls] if len(decls) > 1 else []):
        for k, (plan, own) in enumerate(plans):
            read = [(i, concrete(lines, i, plan, own)) for i in at]
            copies = [c for _, c in read if c]
            if not copies and k + 1 < len(plans):
                continue
            if not copies:
                tried.update((names[i], "params") for i in at)
                if at is decls:
                    return rest or (("refused" if refused else "accepted") if methods else "params", [])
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
        return rest or (next((v for v in ("deferred", "refused") if any(v == f[0] for f in found)), "accepted"), [])
    if held:
        return "flag", held
    # A type argument the program's own use bounds to hold no view
    # (`Gn[?String]` cannot use `T = ?String`): no instance has one.
    return ("viewless" if owned else "instance"), why


def judge_methods(rig, ws, lines, errs, methods, tried):
    """The flags of the methods under bounds at `methods` (lines), each
    copy (`method_copy`) checked alone, at each instance in turn until
    one type-checks, and why each that has none has none. `tried` gets
    each, as `judge`'s does."""
    out, unjudged = [], []
    modules = modules_of(ws, lines)
    mine = providers(lines, imported(ws["file"], ws["dir"]))
    ways = [(plan, {}, None) for plan in INSTANCES] + ([(INSTANCES[0], mine, None)] if mine else []) + [(plan, {}, "4") for plan in INSTANCES]
    for i in methods:
        m, _, n = method_at(lines, i)
        name = "%s.%s:%d" % (m.group(3), n.group(1), i + 1)
        why = "line %d: a parameter the copy cannot write" % (i + 1)
        tried[name] = "params"
        for c in filter(None, (method_copy(lines, i, plan, modules, own, value) for plan, own, value in ways)):
            tried[name] = "instance"
            a = len(lines) + 2
            cerrs, all_errs = checked(rig, ws, lines + [""] + c["body"] + [""], c["tail"])
            if cerrs is None:
                why = "line %d: %s" % (i + 1, "; ".join("%d: %s" % e for e in all_errs[:1]))
                continue
            JUDGED.append(c["name"])
            tried[name] = "judged"
            _, flagged = verdict(rig, ws, lines, errs, False, [c], [(a, a + len(c["body"]) - 1)], cerrs, c["tail"])
            out += flagged
            break
        else:
            unjudged.append(why)
    return out, unjudged


# The methods under bounds judged, for the tally.
JUDGED = []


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
    same stores (at least one), or its own call at the copy's instance
    (`bf[?String]` cannot use `K = ?String`, or breaks a rule in the
    generic body), or, where the copy is refused only as it makes
    another generic's view instance (`inner[?String]`), at that one, or
    where it calls an API's default its type may not take, for that
    default."""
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
    # The call is refused for the API's default the body calls at it, the
    # one the copy is refused for.
    dflts = lambda msgs: {m.groups() for msg in msgs for m in [DEFAULT_REFUSED.search(msg)] if m}
    if dflts(hit) & dflts(said):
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
    # The body's own rule, which its walk at the instance finds broken.
    ("bf[?String]", ["cannot return a view of `t`, which belongs to this function"], ["`bf[?String]` breaks a rule in the generic body, where `K = ?String` can hold a view: ..."], True),
    ("bf[?String]", ["cannot return a view of `t`, which belongs to this function"], ["`bf[Int]` breaks a rule in the generic body: ..."], False),
    ("bf[?String]", ["`inner[?String]` cannot use `T = ?String`: ..."], ["`bf[Int]` cannot use `K = Int`: ..."], False),
    # An API's default a call reaches: that one, at that type.
    ("Box[Dv].get", ["`gd_get__S` returns a view of `x`, but ...", "`Dv.dflt` is an API's default here, which ..."], ["`Dv.dflt` is an API's default here, which ..."], True),
    ("Box[Dv].get", ["`Dv.dflt` is an API's default here, which ..."], ["`Dw.dflt` is an API's default here, which ..."], False),
    ("Box[Dv].get", ["cannot return a view of `t`, which belongs to this function"], ["`Dv.dflt` is an API's default here, which ..."], False),
    # A method under bounds, refused by its name: no other method's
    # refusal, nor its own at another instance, excuses it.
    ("Bag[?String].put", ["cannot return a view of `t`, which belongs to this function"], ["`Bag[?String].put` cannot use `K = ?String`: ..."], True),
    ("Bag[?String].put", ["cannot return a view of `t`, which belongs to this function"], ["`Bag[?String].out` cannot use `K = ?String`: ..."], False),
    ("Bag[?String].put", ["cannot return a view of `t`, which belongs to this function"], ["`Bag[Int].put` breaks a rule in the generic body: ..."], False),
)


# (a body, its types, what the instance compiles of it)
COMPILED_TESTS = (
    ("if $plain(T)|  a()|b()", {"T": "?String"}, "pass|b()"),
    ("if $plain(T)|  a()|else|  if c|    b()|d()", {"T": "K"}, "if c|  b()|d()"),
    ("if $plain(T)|  a()|else|  b()|d()", {"T": "Int"}, "a()|d()"),
    ("if not $plain(T)|  a()|else|  b()", {"T": "K"}, "a()"),
    ("if $plain(T) and n > 0|  a()|else if c|  b()|else|  d()", {"T": "K"}, "if c|  b()|else|  d()"),
    # A condition the types do not decide, and one they may not: all kept.
    ("if $plain(T) and n > 0|  a()", {"T": "Int"}, "if $plain(T) and n > 0|  a()"),
    ("if $plain(T) or c|  a()", {"T": "K"}, "if $plain(T) or c|  a()"),
    ("if $plain(I.Item)|  a()", {"I": "K"}, "if $plain(I.Item)|  a()"),
    # A side that always returns leaves nothing after it to reach.
    ("if $plain(T)|  return 1|b()|c()", {"T": "Int"}, "return 1"),
    ("if $plain(T)|  return 1|b()|c()", {"T": "K"}, "pass|b()|c()"),
    ("if $plain(T)|  return 1 if d|b()", {"T": "Int"}, "return 1 if d|b()"),
    ("if e|  if $plain(T)|    return 1|  b()|c()", {"T": "Int"}, "if e|  return 1|c()"),
)

PROVIDERS_TEST = """api Mk
  type Item
  fun make(?@) -> Item from @
enum E
  has(v: ?String)
obj N: Mk
  s: String
  fun make(?@) -> String
obj M: Mk
  s: String
  fun make(?@) -> ?String from @
obj Count
  fun next(!@) -> Int?
obj Words
  fun next(!@) -> (?String)? from @
api Kp
  sub keep(!@, v: ?String) keeps v
obj Plain: Kp
  n: Int
obj Deep: Kp
  e: E
api Two
  type Item
  fun two(?@) -> Item
api Both: Mk + Two
  type Else
  fun other(?@) -> Else
obj B: Both
  e: E
  fun make(?@) -> Int
  fun two(?@) -> Bool
  fun other(?@) -> E
"""

METHOD_TYPE = """api Sized
  fun size(?@) -> Int

api Small: Copy + Sized

obj Bag[T]
  v: T

obj Two[K, V]
  k: K
  v: V
"""

METHOD_TESTS = (
    # (a method under bounds, its copy's first lines, what judging it
    # gives when its program is taken as accepted as written: "judged",
    # a word of the FLAG, or None for no instance)
    ("fun Bag[T: Copy].out(?@) -> T\n  @v", ["fun gd_Bag_out__S(gd_self__: ?Bag[?String]) -> ?String", "  gd_self__.v"], "judged"),
    ("fun Bag[T: Clone].dup(?@) -> T\n  +@v", ["fun gd_Bag_dup__S(gd_self__: ?Bag[GdHold__]) -> GdHold__"], "judged"),
    ("fun Bag[T: Print].give(<@) -> T\n  <@v", ["fun gd_Bag_give__S(gd_self__: Bag[GdHold__]) -> GdHold__"], "judged"),
    ("fun Bag[T: Copy + Owned].own(?@) -> T\n  @v", ["fun gd_Bag_own__S(gd_self__: ?Bag[Int]) -> Int"], "judged"),
    ("fun Bag[T: Copy].of(x: T) -> Self\n  Bag(v: x)", ["fun gd_Bag_of__S(x: ?String) -> Bag[?String]"], "judged"),
    ("fun Bag[T: Copy].two[U: Copy](?@, u: U) -> (T, U)\n  return @v, u", ["fun gd_Bag_two__S(gd_self__: ?Bag[?String], u: ?String) -> (?String, ?String)"], "judged"),
    # Each parameter at its own bounds.
    ("fun Two[K, V: Copy].right(?@) -> V\n  @v", ["fun gd_Two_right__S(gd_self__: ?Two[GdHold__, ?String]) -> ?String"], "judged"),
    # A body that uses a view past what it views, or gives back a view of
    # its own memory: its copy must be refused, or the tool sees nothing.
    ("sub Bag[T: Copy + Print].late(!@, x: ?T)\n  s = String(\"a\")\n  k = ?s\n  <s\n  print(k, x)", ["sub gd_Bag_late__S(gd_self__: !Bag[GdView__], x: ?GdView__)"], "`s`"),
    # A store its calls answer for: the wrapper is refused for the same.
    ("sub Bag[T: Copy].put(!@, x: T)\n  @v = x", ["sub gd_Bag_put__S(gd_self__: !Bag[?String], x: ?String)", "  gd_self__.v = x"], "judged"),
    ("fun Bag[T: Print].lose(?@) -> ?String\n  s = String(\"a\")\n  ?s[..]", ["fun gd_Bag_lose__S(gd_self__: ?Bag[GdHold__]) -> ?String"], "`s`"),
    # An API of the program's own, which the stand-ins are given.
    ("fun Bag[T: Sized].big(?@) -> Int\n  @v.size()", ["fun gd_Bag_big__S(gd_self__: ?Bag[GdHold__]) -> Int"], "judged"),
    ("fun Two[K: Sized, V: Sized].sum(?@) -> Int\n  @k.size() + @v.size()", ["fun gd_Two_sum__S(gd_self__: ?Two[GdHold__, GdHold__]) -> Int"], "judged"),
    ("fun Bag[T: Small].two(?@) -> (T, Int)\n  return @v, @v.size()", ["fun gd_Bag_two__S(gd_self__: ?Bag[GdView__]) -> (GdView__, Int)"], "judged"),
    # No instance: `Int`, for `Owned`, provides no `Sized`.
    ("fun Bag[T: Owned + Sized].big(?@) -> Int\n  @v.size()", ["fun gd_Bag_big__S(gd_self__: ?Bag[Int]) -> Int"], None),
)

# What `judge` says of a whole program with such a method, and how many
# it judges in it.
JUDGE_TESTS = (
    ("fun Bag[T: Copy].out(?@) -> T\n  @v", "accepted", 1),
    ("fun Bag[T: Owned + Sized].big(?@) -> Int\n  @v.size()", "instance", 0),
    # A value parameter of the type's, read in a closure.
    ("obj O[E, p: Int]\n  e: E\n\nsub O[E: Clone, p].deep(?@)\n  f = |?@|\n    print(p)\n  f()", "accepted", 1),
    # An object of the program's that gives an associated type a view: the
    # copy is refused, and so is its call, which leaves it to each call.
    ("api Mk\n  type Item\n  fun make(?@, s: ?String) -> Item from s\n\nobj Mv: Mk\n  n: Int\n\n  fun make(?@, s: ?String) -> ?String from s\n    s\n\n"
     "obj Box[M: Mk, M.Item: Copy]\n  m: M\n\nfun Box[M: Clone].get(?@) -> M.Item\n  t = String(\"abc\")\n  @m.make(?t)", "accepted", 1),
    # One whose item only the type's own bound gives.
    ("api Mk\n  type Item\n  fun make(?@, s: ?String) -> Item from s\n\napi Tag\n  fun tag(?@) -> Int\n\nobj Mv: Mk + Tag\n  n: ?String\n\n  fun make(?@, s: ?String) -> ?String from s\n    s\n\n  fun tag(?@) -> Int\n    1\n\n"
     "obj Box[M: Mk, M.Item: Print]\n  m: M\n\nfun Box[M: Tag].get(?@, s: ?String) -> M.Item from @, s\n  _ = @m.tag()\n  @m.make(s)", "accepted", 1),
)


def method_test(rig, text):
    """(the copy's lines, what judging it gives) for METHOD_TESTS."""
    lines = (METHOD_TYPE + "\n" + text).split("\n")
    at = [i for i in range(len(lines)) if method_at(lines, i)]
    copies = [c["body"] if c else None for c in (method_copy(lines, i, INSTANCES[0]) for i in at)]
    if len(at) != 1 or not copies[0]:
        return copies, "not copied"
    with tempfile.TemporaryDirectory(prefix="generic-diff-") as tmp:
        f = os.path.join(tmp, "main.rig")
        open(f, "w").write("\n".join(lines) + "\n")
        flags, unjudged = judge_methods(rig, {"dir": tmp, "root": f, "file": f}, lines, [], at, {})
    if unjudged:
        return copies[0], None
    return copies[0], "; ".join(msg for _, hit in flags for _, msg in hit) or "judged"


def self_test():
    bad = [t for t in SELF_TESTS if excused(*t[:3]) != t[3]]
    for body, subst, want in COMPILED_TESTS:
        got = "|".join(compiled(["sub f()"] + body.split("|"), subst)[1:])
        if got != want:
            print("self-test: compiled(%r, %r) is %r, wanted %r" % (body, subst, got, want))
            bad.append(None)
    got, want = providers(PROVIDERS_TEST.split("\n")), {"Mk": ("M", {"Item": "?String"}), "Iter": ("Words", {"Item": "?String"}), "Kp": ("Deep", {}), "Two": ("B", {"Item": "Bool"}), "Both": ("B", {"Else": "E"})}
    if got != want:
        print("self-test: providers gives %r, wanted %r" % (got, want))
        bad.append(None)
    # An API of another module, one built on it, and an object there that provides it.
    lib = "api Mk\n  type Item\n  fun make(?@) -> Item from @\nobj V: Mk\n  s: ?String\n  fun make(?@) -> ?String from @\napi On: Mk\n  fun on(?@) -> Int".split("\n")
    own = ["  s: ?String", "  fun make(?@) -> ?String from @"]
    for text, want in (([], {"lib.Mk": "lib.V"}), (["obj W: lib.Mk"] + own, {"lib.Mk": "W"}), (["obj W: lib.On"] + own, {"lib.On": "W", "lib.Mk": "W"})):
        got, want = providers(text, [("lib.", lib)]), {a: (o, {"Item": "?String"}) for a, o in want.items()}
        if got != want:
            print("self-test: providers of a module gives %r, wanted %r" % (got, want))
            bad.append(None)
    # A method's own bound is its type's too: one object stands for both.
    lines, given = ["obj Bg[M]", "  g: M", "", "fun Bg[M: Mk].q(?@) -> Q[M]", "  Q[M](x: ?@g.make())"], {"Mk": ("V", {"Item": "?String"})}
    got = [concrete(lines, i, INSTANCES[0], given)["inst"] for i in (0, 3)]
    if got != ["Bg[V]", "Bg[V]"]:
        print("self-test: concrete gives %r at a method's own bound, wanted Bg[V]" % got)
        bad.append(None)
    for inst, hit, said, want in filter(None, bad):
        print("self-test: excused(%r, %r, %r) is %s, wanted %s" % (inst, hit, said, not want, want))
    rig = os.path.abspath(os.environ.get("RIG") or os.path.join(ROOT, "bin", "rig"))
    for text, head, want in METHOD_TESTS:
        copy, got = method_test(rig, text)
        ok = copy[:len(head)] == head and (got == want if want in (None, "judged") else bool(got) and got != "judged" and want in got)
        if not ok:
            bad.append(text)
            print("self-test: a method under bounds, %r: copied as %r, wanted %r; %r, wanted %r" % (text, copy[:len(head)], head, got, want))
    for text, want, many in JUDGE_TESTS:
        with tempfile.TemporaryDirectory(prefix="generic-diff-") as tmp:
            f = os.path.join(tmp, "p.rig")
            open(f, "w").write(METHOD_TYPE + "\n" + text + "\n\nsub main()\n  pass\n")
            before = len(JUDGED)
            got = judge(rig, f, None, tmp, {})[0], len(JUDGED) - before
        if got != (want, many):
            bad.append(text)
            print("self-test: judge(%r) is %r, wanted %r" % (text, got, (want, many)))
    sys.exit(1 if bad else 0)


def without_main(lines):
    """The program with nothing in its `main`, or None where it has none."""
    for i, line in enumerate(lines):
        if re.match(r"^(pub )?sub main\(\)\s*$", line):
            return lines[:i + 1] + ["  pass"] + lines[block(lines, i):]
    return None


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
                # An instance the program's own `main` makes is said there,
                # so the wrapper is asked once more without that body: the
                # instance is refused at the wrapper, or in the generic
                # body itself.
                bare = without_main(lines) if any(INSTANCE.search(m) for _, m in h) else None
                if bare:
                    werrs, _ = checked(rig, ws, w + [""] + bare + [""], tail)
                    ga, gb = (len(w) + 1 + ln for ln in c["range"])
                    said = [msg for ln, msg in werrs or () if 1 <= ln <= len(w) or ga <= ln <= gb]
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
    floor = bounds_floor = 0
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
        elif a == "--bounds-floor":
            bounds_floor = int(args.pop(0))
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
    print("generic-diff: %d programs: %d judged (%d flagged, %d known, %d accepted, %d left to each call, %d refused as written), and %d methods under bounds; skipped: %s" % (
        len(progs), judged, tally["flag"], tally["known"], tally["accepted"], tally["deferred"], tally["refused"], len(JUDGED),
        ", ".join("%d %s" % (tally[k], why) for k, why in SKIPS)))
    print("generic-diff: %d declarations: %d judged; left out: %d no parameter the copy can write, %d no instance type-checks" % (sum(decls.values()), decls["judged"], decls["params"], decls["instance"]))
    low = judged < floor
    if low:
        print("generic-diff: %d programs judged, fewer than the floor, %d" % (judged, floor))
    if len(JUDGED) < bounds_floor:
        low = True
        print("generic-diff: %d methods under bounds judged, fewer than the floor, %d" % (len(JUDGED), bounds_floor))
    untyped = False
    for most, n, what in ((most_instance, tally["instance"], "programs"), (most_decls, decls["instance"], "declarations")):
        if most is not None and n > most:
            untyped = True
            print("generic-diff: %d %s with no instance that type-checks, more than %d" % (n, what, most))
    sys.exit(1 if unexplained or stale or low or untyped else 0)


if __name__ == "__main__":
    main()
