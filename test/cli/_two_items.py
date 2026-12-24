#!/usr/bin/env python3
"""A type parameter whose bounds reach two APIs that each declare an
associated type of one name (`M: Mk + Mj`, both `type Item`) is judged as
one under a single bound: `Q[M]`, whose field is the `Item` of `Mk`, moves,
drops, and views what that item does.

  test/cli/_two_items.py <rig> --out DIR
  test/cli/_two_items.py --write DIR

A cell is what a generic body does with a `Q[M]`: one that would copy it, or
put it where no view is tracked (REFUSED), which is refused for any item; one that keeps it past a change of the
String its item was made of (KEEPS), refused where the item views; and what
`$plain` says of it (PLAIN). Each is asked under one bound, `Mk`, and under
each way to reach both (BOUNDS), at each item (ITEMS), as one file and with
the bodies in an imported module. What `rig check` says must be the same,
line by line, as under one bound, but for what it says to do about an `M.Item`
with no bound: `[M.Item: Copy]` is an error where two bounds name one, so each
such line must say, word for word, what works there (`advised`). And it must
be what the cell states; a
program with no cell refused must run, sanitizer-clean, and give each item
back once. Prints each failure and exits 1 if any.
"""
import argparse, os, re, subprocess, sys

# `Mb` builds on both, which `rig check` reads and no build takes yet: the
# witness of one type for it would name two `Item`s.
BOUNDS = {"one": "Mk", "two": "Mk + Mj", "back": "Mj + Mk", "over": "Mb"}

SHARED = """api Mk
  type Item

  fun some(?@, s: ?String) -> Item from s

api Mj
  type Item

  sub other(?@, x: Item)

api Mb: Mk + Mj
  fun third(?@) -> Int

obj D
  s: String

  drop(!@)
    print("drop", @s)

obj Q[M: Mk]
  x: M.Item

obj R[M: Mk]
  q: Q[M]
  n: Int

obj W[T]
  v: T

api Nm
  fun nm(?@) -> Int

obj P[M: Mk]: Nm
  q: Q[M]

  fun nm(?@) -> Int
    _ = ?@q
    1

sub eat[T](x: T)
  _ = <x

"""

# An item: its type, one made of `s`, what the other API's item is, whether
# it views `s`, and whether it is plain data.
ITEMS = {
    "int": ("Int", "s.len", "String", False, True),
    "text": ("String", "+s", "Int", False, False),
    "owner": ("D", "D(s: +s)", "Int", False, False),
    "view": ("?String", "s", "Int", True, False),
    "handle": ("*D", "*D(s: +s)", "Int", False, False),
}

# A generic body that copies the `Q[M]` it is given, or puts it where no view
# is tracked: those the types refuse, and those the ownership rules do, which
# are asked once the types are right.
TYPED = ("viewed", "nested", "wrapped", "field", "element", "optional", "array", "cloned", "captured")
REFUSED = {
    "twice": "sub $F[M: BB](m: ?M, q: Q[M])\n  _ = m\n  eat(q)\n  eat(q)\n",
    "assign": "sub $F[M: BB](m: ?M, q: Q[M])\n  _ = m\n  a = q\n  b = q\n  _ = ?a\n  _ = ?b\n",
    "viewed": "fun $F[M: BB](m: ?M, q: ?Q[M]) -> Q[M]\n  _ = m\n  q\n",
    "nested": "fun $F[M: BB](m: ?M, r: ?R[M]) -> R[M]\n  _ = m\n  r\n",
    "wrapped": "fun $F[M: BB](m: ?M, w: ?W[Q[M]]) -> W[Q[M]]\n  _ = m\n  w\n",
    "field": "fun $F[M: BB](m: ?M, r: ?R[M]) -> Q[M]\n  _ = m\n  r.q\n",
    "element": "fun $F[M: BB](m: ?M, l: ?List[Q[M]]) -> Q[M]\n  _ = m\n  l[0]\n",
    "optional": "fun $F[M: BB](m: ?M, o: ?Q[M]?) -> Q[M]?\n  _ = m\n  o\n",
    "narrowed": "fun $F[M: BB](m: ?M, o: ?Q[M]?) -> Q[M]?\n  _ = m\n  if o as x\n    return x\n  none\n",
    "array": "fun $F[M: BB](m: ?M, q: ?Q[M]) -> [2]Q[M]\n  _ = m\n  [q, q]\n",
    "cloned": "fun $F[M: BB](m: ?M, q: ?Q[M]) -> Q[M]\n  _ = m\n  +q\n",
    "captured": "fun $F[M: BB](m: ?M, q: ?Q[M]) -> *sub()\n  _ = m\n  *|+q| eat(q)\n",
    "looped": "sub $F[M: BB](m: ?M, l: ?List[Q[M]])\n  _ = m\n  for x in l\n    eat(x)\n",
    "object": "sub $F[M: BB](m: ?M, q: Q[M])\n  _ = m\n  a: ^{Nm} = ^P[M](q: q)\n  b: ^{Nm} = ^P[M](q: q)\n  print(a.nm() + b.nm())\n",
    "celled": "fun $F[M: BB + Owned](m: ?M, q: Q[M]) -> *Cell[Q[M]]\n  _ = m\n  *Cell(<q)\n",
    "closed": "fun $F[M: BB + Owned](m: ?M, q: Q[M]) -> *sub()\n  _ = m\n  *|<q| eat(?q)\n",
}

# The local each body of REFUSED copies or clones, which it could move instead;
# an array's element, and what a Cell or a closure keeps, is none.
MOVED = {"twice": "q", "assign": "q", "narrowed": "x", "cloned": "q", "captured": "q", "looped": "x", "object": "q"}

# A generic body that keeps the `Q[M]` it is given, and the lines of a cell
# that calls it at `Q[Ms](x: it(?s))` and changes `s` before it is used.
KEEPS = {
    "result": ("fun $F[M: BB](m: ?M, q: Q[M]) -> Q[M]\n  _ = m\n  <q\n", ["c = $L.$F(?m, <q)", "CHANGE", "_ = ?c"]),
    "lent": ("fun $F[M: BB](m: ?M, q: ?Q[M]) -> ?Q[M] from q\n  _ = m\n  q\n", ["p = <q", "c = $L.$F(?m, ?p)", "CHANGE", "_ = c"]),
    "listed": ("sub $F[M: BB](m: ?M, q: Q[M], l: !List[Q[M]])\n  _ = m\n  !l.push(<q)\n", ["c: List[$L.Q[Ms]] = List()", "$L.$F(?m, <q, !c)", "CHANGE", "_ = ?c"]),
    "nested": ("fun $F[M: BB](m: ?M, q: Q[M]) -> R[M]\n  _ = m\n  R(q: <q, n: 1)\n", ["c = $L.$F(?m, <q)", "CHANGE", "_ = ?c"]),
    "optional": ("fun $F[M: BB](m: ?M, q: Q[M]) -> Q[M]?\n  _ = m\n  <q\n", ["c = $L.$F(?m, <q)", "CHANGE", "_ = ?c"]),
    "tasked": ("fun $F[M: BB](m: ?M, q: Q[M]) -> Int\n  _ = m\n  _ = ?q\n  1\n", ["c = $L.$F(?m, <q)&", "CHANGE", "print(>c)"]),
}

PLAIN = {
    "itself": ("fun $F[M: BB](m: ?M, q: ?Q[M]) -> Int\n  _ = m\n  _ = q\n  if $plain(Q[M])\n    a = q\n    eat(a)\n    return 1\n  2\n", ["print($L.$F(?m, ?q))"]),
    "listed": ("fun $F[M: BB](m: ?M, q: ?Q[M]) -> Int\n  _ = m\n  _ = q\n  return 1 if $plain(List[Q[M]])\n  2\n", ["print($L.$F(?m, ?q))"]),
    "nested": ("fun $F[M: BB](m: ?M, q: ?Q[M]) -> Int\n  _ = m\n  _ = q\n  return 1 if $plain(R[M])\n  2\n", ["print($L.$F(?m, ?q))"]),
}

def provider(item):
    ty, one, other, _, _ = ITEMS[item]
    start = " from s" if ty == "?String" else ""
    return f"""obj Ms: Mb
  k: Int

  fun some(?@, s: ?String) -> {ty}{start}
    {one}

  sub other(?@, x: {other})
    _ = <x

  fun third(?@) -> Int
    @k

"""

def programs():
    """Each program: its name, its bodies and cells for a bound, and the cells it must refuse."""
    out = []
    for stage in ("typed", "owned"):
        part = {f"body_{n}": b for n, b in REFUSED.items() if (n in TYPED) == (stage == "typed")}
        out.append((f"bodies_{stage}", None, "".join(b.replace("$F", n) + "\n" for n, b in part.items()), [], set(part), None))
    for item, (_, _, _, views, plain) in ITEMS.items():
        for name, table in (("keeps", KEEPS), ("plain", PLAIN)):
            cells = []
            for n, (_, lines) in table.items():
                body = ['  s = String("a text long enough for the heap")', "  m = $L.Ms(k: 1)", "  q = $L.Q[$L.Ms](x: (?m).some(?s))"]
                for l in lines:
                    body.append("  " + ('s = String("another, which takes its place")' if l == "CHANGE" else l.replace("Q[Ms]", "Q[$L.Ms]")).replace("$F", f"{name}_{n}"))
                if name == "keeps":
                    body.append("  print(s.len)")
                cells.append((n, f"sub cell_{n}()\n" + "\n".join(body) + "\n"))
            bodies = "".join(b.replace("$F", f"{name}_{n}") + "\n" for n, (b, _) in table.items())
            refused = {f"cell_{n}" for n in table} if name == "keeps" and views else set()
            want = None if refused else ["1" if plain and n != "listed" else "2" for n in table] if name == "plain" else []
            out.append((f"{name}_{item}", item, bodies, cells, refused, want))
    return out

def public(text):
    """The declarations of a module, for another to use."""
    out, api = [], False
    for l in text.split("\n"):
        if re.match(r"\S", l):
            api = l.startswith("api ")
            l = re.sub(r"^(api|obj|fun|sub) ", r"pub \1 ", l)
        elif not api and re.match(r"  (fun |sub |\w+: )", l) and not body:
            l = "  pub " + l[2:]
        body = bool(re.match(r"(pub )?(fun|sub) ", l)) or (body if l and re.match(r"  ", l) else False) if out else False
        out.append(l)
    return "\n".join(out)

def write(out):
    """Write the programs to `out`: for each, the paths by bound and form, what it refuses, and what it prints."""
    made = []
    for name, item, bodies, cells, refused, want in programs():
        paths = {}
        for bound, spelled in BOUNDS.items():
            shared = SHARED + (provider(item) if item else "")
            if bound != "over":
                shared = shared.replace("obj Ms: Mb\n", "obj Ms: Mk + Mj\n")
            lib = shared + bodies.replace("BB", spelled)
            main = "\n".join(c for _, c in cells) + "\nsub main()\n" + "".join(f"  cell_{n}()\n" for n, _ in cells) + '  print("end")\n'
            for form in ("one", "two"):
                path = os.path.join(out, name, bound, form)
                os.makedirs(path, exist_ok=True)
                files = {"main.rig": lib + main.replace("$L.", "")} if form == "one" else {"main.rig": "use lib\n\n" + main.replace("$L.", "lib."), "lib.rig": public(lib)}
                for file, text in files.items():
                    with open(os.path.join(path, file), "w") as f:
                        f.write(text)
                paths[bound, form] = os.path.join(path, "main.rig")
        made.append((name, paths, refused, want))
    return made

def run(cmd, **env):
    r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", env=dict(os.environ, RIG_NO_CRASH_REPORT="1", **env))
    return r.returncode, r.stdout, r.stderr

def errors(rig, path, bound):
    """The errors of a program, each by the function it is in, its line, and its text, the bound it names written `BB`."""
    _, out, err = run([rig, "check", path])
    found = []
    for file, line, message in re.findall(r"^(\S+\.rig):(\d+):\d+: error: (.*)$", out + err, re.M):
        with open(os.path.join(os.path.dirname(path), os.path.basename(file))) as f:
            lines = f.read().split("\n")
        inside = next((m[1] for l in lines[int(line) - 1::-1] if (m := re.match(r"(?:pub )?(?:sub|fun) (\w+)", l))), "")
        found.append((inside, int(line), message.replace(f"M: {BOUNDS[bound]}", "M: BB")))
    if not found and "error" in out + err:
        found.append(("", 0, (out + err)[-1500:]))
    return found

def advised(cell, line, message, bound):
    """The error `message` under one bound as it must be under `bound`, whose two APIs both name an `Item`."""
    if bound == "one":
        return cell, line, message
    # Which of the two it is, by the API that declares it.
    message = message.replace("`M.Item`", "`M.Item of Mk`")
    m = re.fullmatch(r"(.*); give it one: `\[M\.Item: (\w+)\]`", message)
    if not m:
        return cell, line, message
    of = cell.removeprefix("body_")
    move = f"; where the body owns `{MOVED[of]}` and is done with it, `<{MOVED[of]}` moves it" if of in MOVED else ""
    owned = " + Owned" if "BB + Owned" in REFUSED[of] else ""
    # `Mb` alone names both, so no body can leave one out.
    alone = f"a bound on `M.Item` could mean the `Item` of `Mj` too, so do it in a generic bounded by `Mk` alone, `[N: Mk, N.Item: {m[2]}]`" if bound == "over" else f"no bound can be written on it where two bounds of `M` name an associated type `Item`; a body that needs no `Mj` can say `[M: Mk{owned}, M.Item: {m[2]}]`"
    return cell, line, f"{m[1]}{move}; {alone}"

def judge(rig, name, paths, refused, want):
    """What is wrong with one program under each bound, a line each."""
    bad = []
    for form in ("one", "two"):
        alone = errors(rig, paths["one", form], "one")
        # The cells of a program whose bodies are refused are not reached.
        inside = {f for f, _, _ in alone}
        if inside != refused:
            bad.append(f"{name}/one/{form}: refuses {sorted(inside)}, not {sorted(refused)}: {alone[:3]}")
        for bound in BOUNDS:
            got = errors(rig, paths[bound, form], bound)
            due = [advised(*e, bound) for e in alone]
            if got != due:
                bad.append(f"{name}/{bound}/{form}: not as under one bound: {sorted(set(got) ^ set(due))[:3]}")
    if bad or refused:
        return bad
    texts = {}
    for bound in ("one", "two", "back"):
        path = paths[bound, "one" if bound == "back" else "two"]
        code, out, err = run([rig, "run", path], RIG_SANITIZE="1", RIG_OUT_DIR=os.path.dirname(path) + ".out")
        texts[bound] = out
        if code or not out.endswith("end\n"):
            bad.append(f"{name}/{bound}: `rig run` exits {code}:\n{(err or out)[-2000:]}")
        elif want and [l for l in out.split("\n") if l in ("1", "2")] != want:
            bad.append(f"{name}/{bound}: prints {out!r}, not {want}")
        elif out != texts["one"]:
            bad.append(f"{name}/{bound}: prints {out!r}, and under one bound {texts['one']!r}")
    return bad

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("rig", nargs="?")
    ap.add_argument("--out")
    ap.add_argument("--write")
    a = ap.parse_args()
    if a.write:
        write(a.write)
        return
    made = write(a.out)
    bad = [line for m in made for line in judge(a.rig, *m)]
    cells = (len(REFUSED) + len(ITEMS) * (len(KEEPS) + len(PLAIN))) * len(BOUNDS) * 2
    print("\n".join(bad + [f"two items: {cells} cells, {len(bad)} failures"]))
    sys.exit(1 if bad else 0)

main()
