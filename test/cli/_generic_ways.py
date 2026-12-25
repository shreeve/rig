#!/usr/bin/env python3
"""A generic body is checked at every type a program uses it at, however
the program reaches it: each way to reach a method (WAYS), inside each
other way.

  test/cli/_generic_ways.py <rig> --out DIR
  test/cli/_generic_ways.py --write DIR

A cell is two layers, `obj Outer[T: Run]` over `obj Inner[T: Run]`, whose
methods reach the method of the layer below by the cell's two ways, and
last `deep`, a generic function that drops a value before a list that
views it. The layer's method is its type's own, an `add`'s, a default's,
or a default's that an `add` provides (HOSTS), and `main` reaches the
outer one by a call, a bound, an API object, or a `drop` body (ENTRIES);
hosts and entries take turns over the cells. Each cell has a type of its
own at the bottom, `K1`, `K2`, ..., so that `deep[K1]` is reached by that
cell alone.

The cells are built as a few programs, each once for every kind of
`deep` (KINDS). One breaks an ownership rule where a `K` has a `drop`
that reads its view; the others ask of a `K` what it does not give, as a
`Table` that holds no view. `rig check` must refuse each once for every
cell. The last, `safe`, must build and run sanitizer-clean, with the body
of every cell run as often as its two ways reach it, each counted under
the cell's own number. There an ownership check that was not asked is a
compiler bug the emitted program reports as it is built. What a body
requires of a type has no such report, so there `rig check` alone finds a
miss. Prints each failure and exits 1 if any.
"""
import argparse, os, re, subprocess, sys

# A `K` for a cell; `%s` is its `drop`.
K = """obj K: Keep
  own: String = ""
  v: ?String = ""
%s
  fun dup(?@) -> K from @
    K(own: String("another text long enough for the heap, ", 1), v: ?@own)

"""
DROP = """
  drop(!@)
    print("drop", @v)
"""
ORDERED = """  fun eq(?@, other: ?Self) -> Bool
    @own == other.own

  fun order(?@, other: ?Self) -> Order
    @own.len.order(?other.own.len)

  fun dup"""

HEAD = """api Keep
  fun dup(?@) -> Self from @

"""
SHARED = """fun look[T](x: ?T) -> Int
  1

sub deep[U: Keep](u: U)
DEEP
  print("in")

api Run
  sub start(?@)

  sub run(?@)
    @start()

obj B[V: Keep]: Run
  c: V

  sub start(?@)
    print("start")

  sub run(?@)
    deep(@c.dup())

sub see(o: ?{Run})
  o.run()

sub via[W: Run](w: ?W)
  w.run()

"""

VIEWS = ["ys: List[U] = List()", "x = <u", "y = x.dup()", "!ys.push(<y)"]
# Each kind of `deep`: its lines; a field its `K` has too, and the value of
# it; and how `rig check` refuses a cell's `K`.
KINDS = {
    "view": (VIEWS, None, None, r"`deep\[K(\d+)\]` breaks a rule in the generic body"),
    "table": (["t: Table[U, 4] = Table()", "print(t.len)"], None, None, r".* instantiates `Table\[K(\d+), 4\]`"),
    "frozen": (["f = *Frozen(<u)", 'print("frozen")'], "h: *Cell[Int]", "*Cell(1)", r"`deep\[K(\d+)\]` cannot use .*freezes a value"),
    "task": (["t = look(?u)&", "print(>t)"], "f: *fun() -> Int", "*|| 4", r"`deep\[K(\d+)\]` cannot use .*is passed to a task"),
    "safe": (VIEWS, None, None, None),
}

HOLDER = """obj P%i[V: Run]API
  c: ?V
  n: Int = 0

"""
NEXT = """  fun next(!@) -> Int?
    return none if @n > 0
    @n += 1
    @c.run()
    @n

"""
EQ = """  fun eq(?@, other: ?Self) -> Bool
    @n == other.n

"""

def holder(api, body):
    return HOLDER.replace("API", ": " + api if api else "") + body

# Each way's declarations, `%i` being the layer's number, and the lines
# by which a layer's method reaches the `run` of what it holds, `@b`.
WAYS = {
    "bound": ("", ["@b.run()"]),
    "type": ("", ["Run.run(?@b)"]),
    "fn": ("", ["via(?@b)"]),
    "erase": ("", ["see(?@b)"]),
    "eq": (holder("Eq", """  fun eq(?@, other: ?Self) -> Bool
    @c.run()
    @n == other.n

"""), ["d = P%i(c: ?@b)", "print(d == d)"]),
    "print": (holder("Print", """  sub print(?@, out: !Printer)
    @c.run()
    !out.text("p")

"""), ["d = P%i(c: ?@b)", "print(d)"]),
    "hash": (holder("Eq + Hash", EQ + """  sub hash_into(?@, h: !Hasher)
    @c.run()
    !h.add(@n)

"""), ["m: Set[P%i[T]] = Set()", "_ = !m.add(P%i(c: ?@b))", "print(m.len)"]),
    "order": (holder("Eq + Ord", EQ + """  fun order(?@, other: ?Self) -> Order
    @c.run()
    @n.order(?other.n)

"""), ["l: List[P%i[T]] = List()", "!l.push(P%i(c: ?@b))", "!l.push(P%i(c: ?@b, n: 1))", "!l.sort()", "print(l.len)"]),
    "for": (holder("", NEXT), ["for x in P%i(c: ?@b)", "  print(x)"]),
    "for_fn": (holder("", NEXT) + """sub each%i[I: Iter](it: I)
  for _ in <it
    print("each")

""", ["each%i(P%i(c: ?@b))"]),
    "item": ("""api Source%i
  type Item

  fun give(?@) -> Item from @

obj Q%i[V: Run]: Print
  c: ?V

  sub print(?@, out: !Printer)
    @c.run()
    !out.text("q")

""" + holder("Source%i", """  fun give(?@) -> Q%i[V] from @
    Q%i(c: @c)

""") + """sub take%i[M: Source%i, M.Item: Copy + Print](m: ?M)
  print(m.give())

""", ["take%i(?P%i(c: ?@b))"]),
    "default": ("""api Go%i
  sub begin%i(?@)

  sub go%i(?@)
    @begin%i()

""" + holder("Go%i", """  sub begin%i(?@)
    @c.run()

"""), ["P%i(c: ?@b).go%i()"]),
    "default_self": ("""api Go%i: Run
  sub go%i(?@)
    via(@)

""" + holder("Run + Go%i", """  sub start(?@)
    @c.run()

"""), ["P%i(c: ?@b).go%i()"]),
    "recur": ("""api Again%i
  sub again%i(?@, n: Int)

sub step%i[W: Again%i](w: ?W, n: Int)
  w.again%i(n)

""" + holder("Again%i", """  sub again%i(?@, n: Int)
    if n > 0
      step%i(@, n - 1)
    else
      @c.run()

"""), ["P%i(c: ?@b).again%i(1)"]),
    "recur_two": ("""api Toss%i
  sub ping%i(?@, n: Int)

  sub pong%i(?@, n: Int)

sub to_ping%i[W: Toss%i](w: ?W, n: Int)
  w.ping%i(n)

sub to_pong%i[W: Toss%i](w: ?W, n: Int)
  w.pong%i(n)

""" + holder("Toss%i", """  sub ping%i(?@, n: Int)
    to_pong%i(@, n - 1) if n > 0

  sub pong%i(?@, n: Int)
    to_ping%i(@, n - 1) if n > 0
    @c.run()

"""), ["P%i(c: ?@b).ping%i(3)"]),
    # A method under bounds of its own, on a type that has none.
    "bounded": ("""obj P%i[V]
  c: ?V

sub P%i[V: Run].go%i(?@)
  @c.run()

""", ["P%i(c: ?@b).go%i()"]),
    "bounded_type": ("""obj P%i[V]
  c: ?V

sub P%i[V: Run].go%i[W: Run](x: ?V, w: ?W)
  _ = w
  x.run()

sub P%i[V: Run].on%i(?@)
  P%i[V].go%i(@c, @c)

""", ["P%i[T].on%i(?P%i(c: ?@b))"]),
    # One whose own bound gives the item its result names.
    "bounded_item": ("""api Source%i
  type Item

  fun give(?@) -> Item from @

obj Q%i[V: Run]
  c: ?V

  sub look%i(?@)
    @c.run()

""" + holder("Source%i", """  fun give(?@) -> Q%i[V] from @
    Q%i(c: @c)

""") + """obj G%i[M]
  m: ?M

fun G%i[M: Source%i].got%i(?@) -> M.Item from @
  @m.give()

""", ["p = P%i(c: ?@b)", "g = G%i(m: ?p)", "q = ?g.got%i()", "q.look%i()"]),
    "closure": ("", ["f = |?@| @b.run()", "f()"]),
    "task": ("""fun work%i[V: Run](w: ?V) -> Int
  w.run()
  1

""", ["t = work%i(?@b)&", "print(>t)"]),
}
# A layer that sorts what holds its `T`, or whose holder's associated type
# prints, needs that of `T`, and so of every type below it.
NEEDS = {"item": "Print", "order": "Ord"}
HOSTS = ("own", "added", "default", "added_default")
# How `main` reaches a cell, and what it declares; `H` is the cell's type.
ENTRIES = {
    "call": (["h.run()"], ""),
    "bound": (["via(?h)"], ""),
    "erase": (["see(?h)"], ""),
    "drop": (["e = End(h: <h)", 'print("e")'], "obj End\n  h: H\n\n  drop(!@)\n    @h.run()\n\n"),
}

def layer(i, way, host):
    declares, lines = WAYS[way]
    body = "    " + "\n    ".join(lines) + "\n\n"
    own = host in ("own", "default")
    text = declares + "obj L%i[T: Run]" + (": Run" if own else "") + "\n  b: T\n\n" + ("" if own else "add L%i[T: Run]: Run\n")
    if host in ("own", "added"):
        text += '  sub start(?@)\n    print("start")\n\n  sub run(?@)\n'
    else:
        text += "  sub start(?@)\n"
    return (text + body).replace("%i", str(i))

def cells():
    """Each program's name, what its layers need, and its cells: `(number, outer layer, inner layer, entry)`."""
    ways, hosts, entries = list(WAYS), len(HOSTS), list(ENTRIES)
    groups = {"plain": [], "Print": [], "Ord": []}
    for i, a in enumerate(ways):
        for j, b in enumerate(ways):
            needs = {NEEDS[w] for w in (a, b) if w in NEEDS}
            if len(needs) > 1:
                continue
            group = groups[needs.pop() if needs else "plain"]
            group.append((len(group) + 1, (a, HOSTS[(i + j) % hosts]), (b, HOSTS[(i + 2 * j + j // 4) % hosts]), entries[(i // 2 + j) % len(entries)]))
    # `rig check` stops at 100 errors, so a program has fewer cells.
    plain, most = groups["plain"], 90
    parts = [(f"plain{k // most + 1}", "", plain[k:k + most]) for k in range(0, len(plain), most)]
    return parts + [("print", "Print", groups["Print"]), ("ord", "Ord", groups["Ord"])]

def program(needs, some, kind):
    layers = sorted({l for _, outer, inner, _ in some for l in (outer, inner)})
    number = {l: n + 1 for n, l in enumerate(layers)}
    lines, field, value, _ = KINDS[kind]
    k = K % (DROP if kind == "view" else "")
    if field:
        k = k.replace("  v: ?String", f"  {field}\n  v: ?String").replace("v: ?@own", f"v: ?@own, {field.split(':')[0]}: {value}")
    if needs == "Ord":
        k = k.replace(": Keep", ": Keep + Eq + Ord").replace("  fun dup", ORDERED)
    text = HEAD + "".join(re.sub(r"\bK\b", f"K{n}", k) for n, *_ in some)
    text += SHARED.replace("DEEP", "\n".join("  " + l for l in lines))
    text += "".join(layer(number[l], *l) for l in layers)
    calls, given = "", f", {field.split(':')[0]}: {value}" if field else ""
    for n, outer, inner, entry in some:
        o, i = f"L{number[outer]}", f"L{number[inner]}"
        lines, declares = ENTRIES[entry]
        text += re.sub(r"\bEnd\b", f"End{n}", declares).replace("h: H", f"h: {o}[{i}[B[K{n}]]]")
        text += f"# {entry}; {' of '.join(outer)}; {' of '.join(inner)}\nsub cell{n}()\n  print(\"cell {n}\")\n"
        text += f'  h = {o}(b: {i}(b: B(c: K{n}(own: String("a text long enough for the heap, ", 2){given}))))\n'
        text += "".join(f"  {l}\n" for l in lines).replace("End(", f"End{n}(") + "\n"
        calls += f"  cell{n}()\n"
    text += "sub main()\n" + calls
    if needs:
        text = re.sub(r"\[([TV]): (Run|Keep)\]", rf"[\1: \2 + {needs}]", text)
    if needs == "Ord":
        # Each layer is ordered by its field, as is what `deep` is given.
        text = re.sub(r"^(obj (?:L\d+|B)\[[^]]*\])(: Run)?$", lambda m: m[1] + (": Run + Ord" if m[2] else ": Ord"), text, flags=re.M)
    return text

def write(out):
    """Write the programs to `out`; each one's path, its kind, and its cells' names by number."""
    os.makedirs(out, exist_ok=True)
    made = []
    for name, needs, some in cells():
        for kind in KINDS:
            path = os.path.join(out, f"{name}_{kind}.rig")
            with open(path, "w") as f:
                f.write(program(needs, some, kind))
            made.append((path, kind, {n: f"{entry}; {' of '.join(a)}; {' of '.join(b)}" for n, a, b, entry in some}))
    return made

def run(cmd, **env):
    r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", env=dict(os.environ, RIG_NO_CRASH_REPORT="1", **env))
    return r.returncode, r.stdout, r.stderr

def judge(rig, path, kind, names):
    """What is wrong with one program, a line each."""
    file = os.path.basename(path)
    if kind != "safe":
        code, out, err = run([rig, "check", path])
        errors = re.findall(r"^\S+:\d+:\d+: error: (.*)$", out + err, re.M)
        found = [re.match(KINDS[kind][3], e) for e in errors]
        refused = [int(m[1]) for m in found if m]
        bad = [f"{file}: K{n} is not refused ({names[n]})" for n in names if n not in refused]
        bad += [f"{file}: K{n} is refused {refused.count(n)} times ({names[n]})" for n in names if refused.count(n) > 1]
        bad += [f"{file}: {e}" for e, m in zip(errors, found) if not m and not re.search(r"\bK\d+\b", e)]
        return bad or ([] if code == 1 else [f"{file}: `rig check` exits {code}"])
    code, out, err = run([rig, "run", path], RIG_SANITIZE="1", RIG_OUT_DIR=path + ".out")
    if code != 0:
        return [f"{file}: `rig run` exits {code}:\n{(err or out)[-3000:]}"]
    ran, n = dict.fromkeys(names, 0), 0
    for line in out.split("\n"):
        if m := re.fullmatch(r"cell (\d+)", line):
            n = int(m[1])
        elif line == "in":
            ran[n] += 1
    # Each cell reaches its body once, and twice for each layer whose method runs twice.
    want = {n: 2 ** names[n].count("recur_two of") for n in names}
    return [f"{file}: `deep[K{n}]` ran {ran[n]} times, not {want[n]} ({names[n]})" for n in names if ran[n] != want[n]]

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
    bad = [line for path, kind, names in made for line in judge(a.rig, path, kind, names)]
    print("\n".join(bad + [f"generic ways: {sum(len(names) for _, kind, names in made if kind == "safe")} cells, {len(bad)} failures"]))
    sys.exit(1 if bad else 0)

main()
