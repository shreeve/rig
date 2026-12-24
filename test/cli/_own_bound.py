#!/usr/bin/env python3
"""A method under a bound of its own (`fun V[T: Mk].asks`) that asks
`$plain` of what the bound names (`T.Item`) means the same in every order
of the program's declarations.

  test/cli/_own_bound.py <rig> --out DIR [--part K/N]
  test/cli/_own_bound.py --write DIR
  test/cli/_own_bound.py --self-test

A program is how the method comes to ask (SHAPES: itself, through a function
it calls, through a method of another type, in a task, in a closure, under
two bounds, ...) at one item: `Int` is plain, `String` and `?String` are not
(ITEMS). A shape of GRID is there without and with a `V[Int]` beside it, a
type that does not meet the bound and has no such answer to give; the others
have theirs built in. A body that asks copies its item twice when told it is
plain, so a wrong answer is a wrong number or, sanitized, a double free.

Each program stands in ORDERS orders of its declarations: as written, in
reverse, and others picked by a fixed count. `rig emit` must accept every
one, and the program must print what it states. Two orders whose Zig holds
the same declarations (`form`) are one program to Zig, which reads those of a
file in any order: that one is built and run once, and each order whose Zig
differs is built and run too. Prints each failure and exits 1 if any.
"""
import argparse, itertools, math, os, re, shutil, subprocess, sys

ORDERS = 24

ITEMS = {
    "Int": ("Int", "@n", True),
    "String": ("String", 'String("a text that lives in the heap ", 5)', False),
    "View": ("?String from @", "?@s", False),
}

# The method each API asks for.
APIS = {"Mk": "item", "Mj": "other"}

def api(name):
    return f"api {name}\n  type Item\n\n  fun {APIS[name]}(?@) -> Item from @"

def gives(name, item):
    returns, value, _ = ITEMS[item]
    return f"\n\n  fun {APIS[name]}(?@) -> {returns}\n    {value}"

def z(item, header="Mk", more=""):
    return f"obj Z: {header}\n  n: Int\n  s: String" + gives("Mk", item) + more

def deep(name="Mk"):
    """A function that asks: 2 where the item is plain, 0 where not."""
    return f"""fun {'deep' if name == 'Mk' else 'deepj'}[M: {name}](m: ?M) -> Int
  q = m.{APIS[name]}()
  if $plain(M.Item)
    l = List[M.Item]()
    !l.push(q)
    !l.push(q)
    return l.len
  _ = ?q
  0"""

V = "obj V[T]\n  x: T"
VMK = "obj V[T: Mk]\n  x: T"
OWN = "\n\n  fun own(?@) -> Int\n    deep(?@x)"
I = "obj I: Mk\n  n: Int\n\n  fun item(?@) -> Int\n    @n"
UP = "api Up: Mk\n  fun up(?@) -> Int"
ONE = "\n\n  fun up(?@) -> Int\n    1"
ASKS = "fun V[T: Mk].asks(?@) -> Int\n  deep(?@x)"
Z = 'Z(n: 1, s: String("kept ", 6))'

def other(item):
    """An item of the other kind, for the second of two APIs."""
    return "String" if item == "Int" else "Int"

def two(item):
    return z(item, "Mk + Mj", gives("Mj", other(item)))

def low(b):
    return str(b).lower()

# Each gives the declarations but `api Mk`, `Z`, and `deep`; the lines of
# `main` after `v`; and what they print, at an item that is plain or not.
# A shape that needs its own `Z` gives it as `Z`.
GRID = {
    "itself": lambda i, p: dict(d=[V, "fun V[T: Mk].asks(?@) -> Bool\n  $plain(T.Item)"], main=["print(v.asks())"], want=[low(p)]),
    "call": lambda i, p: dict(d=[V, ASKS], main=["print(v.asks())"], want=[2 * p]),
    "by type": lambda i, p: dict(d=[V, ASKS], main=["print(V.asks(v))"], want=[2 * p]),
    "generic": lambda i, p: dict(d=[V, ASKS, "fun via[X: Mk](v: ?V[X]) -> Int\n  v.asks()"], main=["print(via(?v))"], want=[2 * p]),
    "method": lambda i, p: dict(d=[V, ASKS, "fun V[T: Mk].twice(?@) -> Int\n  @asks() + @asks()"], main=["print(v.twice())"], want=[4 * p]),
    "held": lambda i, p: dict(d=[V, "obj Q[M: Mk]\n  m: ?M", "fun Q[M].num(?@) -> Int\n  deep(@m)", "fun V[T: Mk].asks(?@) -> Int\n  q = Q(m: ?@x)\n  q.num()"], main=["print(v.asks())"], want=[2 * p]),
    "task": lambda i, p: dict(d=[V, ASKS], main=["t = ?v.asks()&", "print(>t)"], want=[2 * p]),
    "closure": lambda i, p: dict(d=[V, "fun V[T: Mk].asks(?@) -> Int\n  f = |?@| deep(?@x)\n  f()"], main=["print(v.asks())"], want=[2 * p]),
    "two bounds": lambda i, p: dict(Z=two(i), d=[V, api("Mj"), deep("Mj"), "fun V[T: Mk + Mj].asks(?@) -> Int\n  deep(?@x) * 10 + deepj(?@x)"], main=["print(v.asks())"], want=[2 if not p else 20]),
    "header": lambda i, p: dict(Z=two(i), d=[VMK, api("Mj"), deep("Mj"), "fun V[T: Mj].asks(?@) -> Int\n  deep(?@x) * 10 + deepj(?@x)"], main=["print(v.asks())"], want=[2 if not p else 20], met=True),
    "own parameter": lambda i, p: dict(d=[V, I, "fun V[T: Mk].asks[U: Mk](?@, u: ?U) -> Int\n  deep(?@x) * 10 + deep(u)"], main=["print(v.asks(?I(n: 1)))"], want=[20 * p + 2]),
    "built on": lambda i, p: dict(Z=z(i, "Up", ONE), d=[V, UP, "fun V[T: Up].asks(?@) -> Int\n  deep(?@x) + @x.up() * 100"], main=["print(v.asks())"], want=[2 * p + 100]),
    "wider": lambda i, p: dict(Z=z(i, "Up", ONE), d=[VMK + OWN, UP, "fun V[T: Up].asks(?@) -> Int\n  deep(?@x) + @x.up() * 100"], main=["print(v.asks(), v.own())"], want=[f"{2 * p + 100} {2 * p}"], met=True),
    "one each": lambda i, p: dict(Z=two(i), d=[V, api("Mj"), deep("Mj"), ASKS, "fun V[T: Mj].asksj(?@) -> Int\n  deepj(?@x)", "fun V[T: Mk].none(?@) -> Int\n  _ = @x.item()\n  7"], main=["print(v.asks(), v.asksj(), v.none())"], want=[f"{2 * p} {2 - 2 * p} 7"]),
}

BESIDE = "w = V(x: 3)"
MORE = {
    "a list of it": lambda p: dict(d=[V, "fun V[T: Mk].asks(?@) -> Bool\n  $plain(List[T.Item])"], main=[BESIDE, "print(v.asks(), w.x)"], want=["false 3"]),
    "an optional of it": lambda p: dict(d=[V, "fun V[T: Mk].asks(?@) -> Bool\n  $plain(T.Item?)"], main=[BESIDE, "print(v.asks(), w.x)"], want=[f"{low(p)} 3"]),
    "and of the parameter": lambda p: dict(d=[V + "\n\n  fun own(?@) -> Bool\n    $plain(T)", "fun V[T: Mk].asks(?@) -> Bool\n  $plain(T.Item) and not $plain(T)"], main=[BESIDE, "print(v.asks(), v.own(), w.own())"], want=[f"{low(p)} false true"]),
    "two parameters": lambda p: dict(d=[I, "obj V[A, B]\n  a: A\n  b: B", "fun V[A: Mk, B: Mk].asks(?@) -> Int\n  deep(?@a) * 10 + deep(?@b)", "fun V[A, B: Mk].second(?@) -> Int\n  deep(?@b)"], v=f"V(a: {Z}, b: I(n: 1))", main=[f"w = V(a: 3, b: {Z})", 'u = V(a: 3, b: "x")', "print(v.asks(), v.second(), w.second(), u.a)"], want=[f"{20 * p + 2} 2 {2 * p} 3"]),
    "two instances": lambda p: dict(d=[I, "obj V[A, B]\n  a: A\n  b: B", "fun V[A: Mk, B: Mk].asks(?@) -> Int\n  deep(?@a) * 10 + deep(?@b)"], v=f"V(a: I(n: 1), b: {Z})", main=[f"w = V(a: {Z}, b: I(n: 1))", "print(v.asks(), w.asks())"], want=[f"{20 + 2 * p} {20 * p + 2}"]),
    "a generic of two": lambda p: dict(d=[I, V, ASKS, "fun over[X: Mk, Y: Mk](x: ?V[X], y: ?V[Y]) -> Int\n  x.asks() * 10 + y.asks()"], main=["i = V(x: I(n: 2))", BESIDE, "print(over(?v, ?i), over(?i, ?v), w.x)"], want=[f"{20 * p + 2} {20 + 2 * p} 3"]),
    "and of its own": lambda p: dict(d=[V, "fun V[T: Mk].asks[U](?@, u: ?U) -> Bool\n  $plain(U) and $plain(T.Item)"], main=[BESIDE, 's = String("a", 1)', "print(v.asks(1), v.asks(?s), w.x)"], want=[f"{low(p)} false 3"]),
    "a list made": lambda p: dict(d=[V, "fun V[T: Mk].all(?@) -> List[T.Item]\n  l = List[T.Item]()\n  !l.push(@x.item())\n  !l.push(@x.item())\n  l", "fun V[T: Mk].has(?@) -> Int\n  l = @all()\n  if $plain(T.Item)\n    m = l[0]\n    !l.push(m)\n  l.len"], main=[BESIDE, "print(v.has(), v.all().len, w.x)"], want=[f"{2 + p} 2 3"]),
    "calls itself": lambda p: dict(d=[V, "fun V[T: Mk].asks(?@, n: Int) -> Int\n  if n == 0\n    return deep(?@x)\n  @asks(n - 1) + 1"], main=[BESIDE, "print(v.asks(2), w.x)"], want=[f"{2 * p + 2} 3"]),
    "an enum": lambda p: dict(d=["enum V[T]\n  one(x: T)\n  two", "fun V[T: Mk].asks(?@) -> Int\n  match ?@\n    .one(x) => deep(x)\n    .two => 9"], v=f"V.one(x: {Z})", main=["t: V[Z] = .two", "w = V.one(x: 3)", "_ = ?w", "print(v.asks(), t.asks())"], want=[f"{2 * p} 9"]),
    "an addition": lambda p: dict(d=[V, "api Ask\n  fun asked(?@) -> Int", "add V[T: Mk]: Ask\n  fun asked(?@) -> Int\n    deep(?@x)", "fun go[A: Ask](a: ?A) -> Int\n  a.asked()"], main=[BESIDE, "print(go(?v), w.x)"], want=[f"{2 * p} 3"]),
    "a chain": lambda p: dict(d=[V, "fun V[T: Mk].a(?@) -> Int\n  @b()", "fun V[T: Mk].b(?@) -> Int\n  @c() + 1", "fun V[T: Mk].c(?@) -> Int\n  deep(?@x)"], main=[BESIDE, "print(v.a(), w.x)"], want=[f"{2 * p + 1} 3"]),
    "a type that holds it": lambda p: dict(d=[V, ASKS, "obj W[T]\n  v: V[T]", "fun W[T: Mk].asks(?@) -> Int\n  @v.asks()"], v=f"W(v: V(x: {Z}))", main=["w = W(v: V(x: 3))", "print(v.asks(), w.v.x)"], want=[f"{2 * p} 3"]),
}

def programs():
    """Each program's name, declarations, and output."""
    def made(name, item, s, main, want):
        body = "sub main()\n" + "\n".join("  " + l for l in [f"v = {s.get('v', f'V(x: {Z})')}"] + main)
        return name, [api("Mk"), s.get("Z", z(item)), deep()] + s["d"] + [body], "\n".join(map(str, want)) + "\n"
    for (shape, of), item, beside in itertools.product(GRID.items(), ITEMS, (False, True)):
        s = of(item, ITEMS[item][2])
        # Where the header has the bound, no type without it can stand beside.
        extra = beside and ([f"n = V(x: {Z})", "_ = ?n"] if s.get("met") else [BESIDE, "print(w.x)"]) or []
        yield made(f"{shape}, {item}{', beside another' if beside else ''}", item, s, s["main"] + extra, s["want"] + (["3"] if beside and not s.get("met") else []))
    for (shape, of), item in itertools.product(MORE.items(), ("Int", "String")):
        s = of(ITEMS[item][2])
        yield made(f"{shape}, {item}", item, s, s["main"], s["want"])

def order(ds, k):
    """The `k`th order of `ds`, of all there are, counted from the written one."""
    ds, out = list(ds), []
    for n in range(len(ds), 0, -1):
        at, k = divmod(k, math.factorial(n - 1))
        out.append(ds.pop(at))
    return out

def orders(ds):
    """ORDERS orders of `ds`, no two the same: the first is as written and the last its reverse."""
    last = math.factorial(len(ds)) - 1
    return [order(ds, last * i // (ORDERS - 1)) for i in range(ORDERS)]

def text(ds):
    return "\n\n".join(ds) + "\n"

# A function of a type, and a run of them.
METHOD = re.compile(r"^( +)pub (?:inline )?fn [^\n]*\n.*?^\1\}\n+", re.M | re.S)
METHODS = re.compile(f"(?:{METHOD.pattern})+", re.M | re.S)

def form(zig):
    """The declarations of a file of Zig, sorted, as are the functions that
    stand together in a type, without the places in the Rig file they name. A generic function's name for what was asked of it
    has its node's number, and is written as that function's: where two are
    then one name, they stay as they are."""
    asked = dict((m[2], m[1]) for m in re.finditer(r'"([^"\n]*)", "(__rig_asked_\w+)"', zig))
    if len(set(asked.values())) == len(asked):
        zig = re.sub(r"__rig_asked_\w+", lambda m: f"asked {asked.get(m[0], m[0])}", zig)
    zig = re.sub(r"\bmain\.rig:\d+:\d+", "main.rig", zig)
    zig = METHODS.sub(lambda m: "\n".join(sorted(f[0].strip("\n") for f in METHOD.finditer(m[0]))) + "\n", zig)
    return "\n".join(sorted(d.strip("\n") for d in re.split(r"\n(?=\S)(?!\})", "\n" + zig) if d.strip()))

def run(argv, **env):
    p = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", env={**os.environ, "RIG_NO_CRASH_REPORT": "1", **env})
    return p.returncode, p.stdout, p.stderr

def judge(rig, out, name, ds, want):
    """What is wrong with one program, a line each; how many orders were asked; and how many were built."""
    d = os.path.join(out, "program")
    path, package = os.path.join(d, "main.rig"), os.path.join(d, "out")
    os.makedirs(d, exist_ok=True)
    bad, built, asked = [], {}, 0
    for k, o in enumerate(orders(ds)):
        with open(path, "w") as f:
            f.write(text(o))
        asked += 1
        code, zig, err = run([rig, "emit", path], RIG_OUT_DIR=package)
        if code or not zig:
            bad.append(f"{name}, order {k}: `rig emit` exits {code}: {next((l for l in err.splitlines() if 'error' in l), err[-500:])}")
            continue
        if (f := form(zig)) in built:
            continue
        built[f] = k
        code, got, err = run([rig, "run", path], RIG_OUT_DIR=package, RIG_SANITIZE="1")
        if code or got != want:
            bad.append(f"{name}, order {k}: `rig run` exits {code} and prints {got!r}, not {want!r}\n{err[-1500:]}")
    shutil.rmtree(d)
    return bad, asked, len(built)

def self_test():
    """`form` tells apart what Zig would, and `orders` gives what it says."""
    m, n = "    pub fn m() void {\n        one();\n    }\n", "    pub inline fn n() void {\n        two();\n    }\n"
    t = f"const T = struct {{\n    a: u8,\n    b: u16,\n\n{m}\n{n}}};\n"
    assert form(t) == form(t.replace(f"{m}\n{n}", f"{n}\n{m}")), "an order of the same functions is another form"
    for old, new in (("a: u8,\n    b: u16", "b: u16,\n    a: u8"), ("one()", "two()"), (m, "")):
        assert old in t and form(t.replace(old, new)) != form(t), f"{old!r} as {new!r} is the same form"
    a = 'const x = 1;\nfn f() void {\n    asked("main.rig:3:1", "f", "__rig_asked_1_9");\n}\nfn g() void {\n    asked("main.rig:9:1", "g", "__rig_asked_1_20");\n}\n'
    b = 'fn g() void {\n    asked("main.rig:2:1", "g", "__rig_asked_1_4");\n}\nconst x = 1;\nfn f() void {\n    asked("main.rig:7:1", "f", "__rig_asked_1_31");\n}\n'
    assert form(a) == form(b), "an order of the same declarations is another form"
    for old, new in (("x = 1", "x = 2"), ("fn f() void {", "fn f() bool {"), ("const x = 1;\n", ""), ("_1_31", "_1_4")):
        assert old in b and form(b.replace(old, new)) != form(a), f"{old!r} as {new!r} is the same form"
    names = [n for n, _, _ in programs()]
    assert len(set(names)) == len(names) == 110, f"{len(set(names))} names of {len(names)} programs"
    for name, ds, _ in programs():
        os_ = orders(ds)
        assert len({text(o) for o in os_}) == ORDERS and os_[0] == ds and os_[-1] == ds[::-1], f"{name}: not {ORDERS} orders"
        assert all(sorted(o) == sorted(ds) for o in os_), f"{name}: an order loses a declaration"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("rig", nargs="?")
    ap.add_argument("--out")
    ap.add_argument("--part", default="1/1")
    ap.add_argument("--write")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if a.write:
        os.makedirs(a.write, exist_ok=True)
        for name, ds, want in programs():
            with open(os.path.join(a.write, name.replace(", ", "-").replace(" ", "_") + ".rig"), "w") as f:
                f.write("".join(f"# {l}\n" for l in want.splitlines()) + "\n" + text(ds))
        return
    k, n = map(int, a.part.split("/"))
    bad, count, asked, built = [], 0, 0, 0
    for name, ds, want in itertools.islice(programs(), k - 1, None, n):
        b, o, r = judge(a.rig, a.out, name, ds, want)
        bad, count, asked, built = bad + b, count + 1, asked + o, built + r
    print("\n".join(bad + [f"built {built}", f"own bound: {count} programs, {asked} orders, {len(bad)} failures"]))
    sys.exit(1 if bad else 0)

main()
