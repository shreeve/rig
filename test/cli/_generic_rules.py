#!/usr/bin/env python3
"""What a generic body asks of a type is asked of every type a program
uses it at, whatever holds the body and however the program reaches it.

  test/cli/_generic_rules.py <rig> --out DIR check
  test/cli/_generic_rules.py <rig> --out DIR run PART PARTS
  test/cli/_generic_rules.py --write DIR

A cell is a rule (RULES: a `*Frozen` value holds only data that never
changes, a task takes no owned closure, a literal fits, ...), broken in
the body itself, not in a function it calls (`_generic_ways.py` has
those); what holds that body (HOSTS: a type's own method, an addition's,
an API's default, a closure in one, `eq`, a generic method, ...); and how
`main` reaches it (ROUTES: a call, a bound, an API object of each kind,
a `drop` body, ...). Each cell is there twice, at a type that breaks the
rule and at one that keeps it, with declarations of its own, whose names
end in the cell's number.

`check` makes programs of one rule each, and each program once as one
file and once with all but the cells in an imported module. `rig check`
must refuse every cell that breaks its rule, in that rule's words, say
nothing else, and accept every cell that keeps it. `run` builds and runs
the programs that keep the rules, sanitized, part PART of PARTS. Prints
each failure and exits 1 if any.

A rule with an API that states it (`Num`, `Ord`, `Clone`, ...) is a
bound's to ask, and not here: a body without the bound is refused itself.
"""
import argparse, os, re, subprocess, sys

# What every program has. A program's values are made of these.
SHARED = """bytes_of: [2]U8 = [1, 2]

obj Name
  n: Int

a_name: Name = Name(n: 1)

fun look[T](x: ?T) -> Int
  1

fun eat[T](x: T) -> Int
  1

fun sq(n: Int) -> Int
  n * n

fun three() -> Int
  3

"""
INT = ("Int", "3", "")
HIDES = """api Any#
  fun any#(?@) -> Int

obj Hides#[Z]: Any#
  l: List[Z]

  fun any#(?@) -> Int
    @l.len

"""
KEEP = """api Keep#
  fun dup#(?@) -> Self from @

obj K#: Keep#
  own: String = ""
  v: ?String = ""

  fun dup#(?@) -> K# from @
    K#(own: String("a", 2), v: VIEWED)
"""
DROP = """
  drop(!@)
    print("drop", @v)

"""
CLOSURE = ("Fu#", "Fu#(f: *|| 4)", "obj Fu#\n  f: *fun() -> Int\n\n")
FAILS = """error E#
  bad

fun fails#() -> Int!
  return E#.bad

"""
# A rule: the bound its body needs of `P`; the body, where `X` is a place
# that holds a `P`; what the error says; and a type that breaks the rule
# and one that keeps it, each a type, a value of it, and declarations.
RULES = {
    "float": ("Num", ["_ = X * 1.5"], "a float literal, which", INT, ("Float", "1.5", "")),
    "fits": ("Num", ["_ = X + 300"], "the literal `300`, which", ("U8", "U8(3)", ""), INT),
    "wide_float": ("Num", ["_ = X * 1e300"], "past `F32`'s range", ("F32", "F32(1.5)", ""), ("Float", "1.5", "")),
    "shift": ("Integer", ["_ = X << 20"], "too narrow for", ("U8", "U8(3)", ""), INT),
    "sized": ("", ["print($size(P))"], "holds a vector", ("Simd[Int, 4]", "Simd[Int, 4].splat(1)", ""), INT),
    "records": ("", ["l: List[P] = List()", '!l.extend_from_bytes("0123456789abcdef")', "print(l.len)"], "not every bit pattern", ("Bool", "true", ""), ("U8", "U8(3)", "")),
    "not_function": ("", ["l: List[*P] = List()", "print(l.len)"], "is a function type", ("Fn#", "sq", "type Fn# = fun(Int) -> Int\n\n"), INT),
    "named": ("", ["print($name(P))"], r"with `\$name`", ("(?Name)?", "none", ""), INT),
    "printable": ("Print", ["print(X)"], r"cannot be printed|is not `Print`|does not|no method", ("Sl#", "?bytes_of[..]", "type Sl# = []U8\n\n"), INT),
    "frozen": ("", ["l: List[P] = List()", "f = *Frozen(<l)", "print(f.len)"], "freezes a value|a frozen value holds only", ("S#", "S#(s: *Cell(List()))", "obj S#\n  s: *Cell[List[Int]]\n\n"), INT),
    "task_shares": ("", ["t = look(?X)&", "print(>t)"], "an owned closure, whose captures", CLOSURE, INT),
    "task_sends": ("", ["l: List[P] = List()", "t = eat(<l)&", "print(>t)"], "an owned closure, whose captures", CLOSURE, INT),
    "no_task": ("", ["l: List[P] = List()", "e: ^{Any#} = ^Hides#(l: <l)", "print(e.any#())"], "task", ("Task[Int]", "three()&", HIDES), ("Int", "3", HIDES)),
    "lost": ("", ["l: List[P] = List()", "if !l.pop() as y", "  if l.len > 3", "    <y"], "so its error would be lost", ("Task[Int!]", "fails#()&", FAILS), ("Task[Int]", "three()&", "")),
    "table": ("", ["t: Table[P, 4] = Table()", "print(t.len)"], "Table", ("K#", 'K#(v: "ab")', "obj K#\n  v: ?String\n\n"), INT),
    "view": ("Keep#", ["ys: List[P] = List()", "new x = X.dup#()", "y = x.dup#()", "!ys.push(<y)", "_ = <x"], "breaks a rule in the generic body|instantiates",
             ("K#", 'K#(own: String("a", 2))', KEEP.replace("VIEWED", "?@own") + DROP), ("K#", 'K#(own: String("a", 2))', KEEP.replace("VIEWED", '"ok"') + "\n")),
}
# The rules a compile-time value `p` breaks: the type's place has a value.
VALUES = {
    "array_len": ("Int", ["y = [P of 1]", "print(y.len)"], "as an array length", ("-1", "3", ""), ("3", "3", "")),
    "lane_count": ("Int", ["v = Simd[Int, P].splat(1)", "print(v[0])"], "as a lane count", ("3", "3", ""), ("4", "3", "")),
    "slot_count": ("Int", ["t = Table[Slot[P], 4]()", "print(t.len)"], "a slot names one of", ("0", "3", ""), ("3", "3", "")),
    "matched_len": ("Int", ["y = [P of 1]", "match y", "  [a, _, _, ..] => print(a)"], "by slice patterns that miss", ("2", "3", ""), ("3", "3", "")),
}
RULES.update(VALUES)
# What breaks a rule as a `Self`, where the type above takes no addition.
SELF = {
    "sized": ("V#", "V#(v: Simd[Int, 4].splat(1))", "obj V#\n  v: Simd[Int, 4]\n\n"),
    # A type is named by its arguments, not its fields: `G[?Name]` holds a view, `obj V` with a `?Name` is `V`.
    "named": ("G#[?Name]", "G#[?Name](v: ?a_name)", "obj G#[T]\n  v: T\n\n"),
    "no_task": ("V#", "V#(t: three()&)", "obj V#\n  t: Task[Int]\n\n" + HIDES),
    "printable": ("V#", "V#(v: ?bytes_of[..])", "obj V#: Print\n  v: []U8\n\n"),
}

# And what keeps one there, where that says more than the type above.
SELF_SAFE = {"named": ("V#", "V#(v: ?a_name)", "obj V#\n  v: ?Name\n\n")}

# What holds the body. `BODY(x)` is the rule's body, `x` its place; `[P]`
# has the rule's bound; `T` and `V` are the cell's type and value; and
# `ON` is the API the type provides (an addition names one alone, which
# provides what it builds on).
OWN = ("obj B#[P]: R#ON\n  c: P\n\n", "B#[T]", ["h: B#[T] = B#(c: V)"])
CALLS = OWN[0] + "  sub run#(?@)\n    "
HOSTS = {
    "own": (OWN[0] + "  sub run#(?@)\n    BODY(@c)\n\n", *OWN[1:]),
    "enum": ('enum B#[P]: R#ON\n  empty\n  full(c: P)\n\n  sub run#(?@)\n    match @\n      .empty => print("none")\n      .full(c) =>\n        BODY(c)\n\n', "B#[T]", ["h: B#[T] = .full(c: V)"]),
    "private": (OWN[0] + "  sub run#(?@)\n    @deep#()\n\n  sub deep#(?@)\n    BODY(@c)\n\n", *OWN[1:]),
    "static": ("obj O#[P]\n  c: P\n\n  sub make#(x: ?P)\n    BODY(x)\n\n" + CALLS + "O#[P].make#(?@c)\n\n", *OWN[1:]),
    "closure": (OWN[0] + "  sub run#(?@)\n    f = |?@|\n      BODY(@c)\n    f()\n\n", *OWN[1:]),
    "function": ("sub deep#[P](x: ?P)\n  BODY(x)\n\n" + CALLS + "deep#[P](?@c)\n\n", *OWN[1:]),
    "eq": ("obj O#[P]: Eq\n  c: P\n\n  fun eq(?@, other: ?Self) -> Bool\n    BODY(@c)\n    true\n\n" + CALLS.replace("c: P", "o: O#[P]") + "print(@o == @o)\n\n", "B#[T]", ["h: B#[T] = B#(o: O#(c: V))"]),
    "print": ('obj O#[P]: Print\n  c: P\n\n  sub print(?@, out: !Printer)\n    BODY(@c)\n    !out.text("p")\n\n' + CALLS.replace("c: P", "o: O#[P]") + "print(@o)\n\n", "B#[T]", ["h: B#[T] = B#(o: O#(c: V))"]),
    "next": ("obj O#[P]\n  c: ?P\n  n: Int = 0\n\n  fun next(!@) -> Int?\n    return none if @n > 0\n    @n += 1\n    BODY(@c)\n    @n\n\n" + CALLS + "for x in O#[P](c: ?@c)\n      print(x)\n\n", *OWN[1:]),
    "added": ("obj B#[P]\n  c: P\n\nadd B#[P]: ON\n  sub run#(?@)\n    BODY(@c)\n\n", *OWN[1:]),
    "added_closure": ("obj B#[P]\n  c: P\n\nadd B#[P]: ON\n  sub run#(?@)\n    f = |?@|\n      BODY(@c)\n    f()\n\n", *OWN[1:]),
    "added_list": ("add List[P]: ON\n  sub run#(?@)\n    BODY(@[0])\n\n", "List[T]", ["h: List[T] = List()", "!h.push(V)"]),
    "added_table": ("add Table[E, P]: ON\n  sub run#(?@)\n    BODY(@)\n\n", "Table[Int, T]", ["h: Table[Int, T] = Table()"]),
    "default": ("api R#SUPER\n  sub run#(?@)\n    BODY(@)\n\nadd T: ON\n\n", "T", ["h: T = V"]),
}
# A generic method `go#[U]` of an API, a default's or an addition's.
PASSES = "sub pass#[W: G#, U](w: ?W, u: ?U)\n  w.go#(u)\n\n" + CALLS + "o = VALUE\n    pass#(?o, ?@c)\n\n"
GO = "  sub go#[U](?@, u: ?U)\n"
HOSTS |= {
    "method": ("api G#\n" + GO + "\nobj O#: G#\n  n: Int\n\n" + GO + "    BODY(u)\n\n" + PASSES.replace("VALUE", "O#(n: 1)"), *OWN[1:]),
    "method_default": ("api G#\n" + GO + "    BODY(u)\n\nobj O#: G#\n  n: Int\n\n" + PASSES.replace("VALUE", "O#(n: 1)"), *OWN[1:]),
    "method_added": ("api G#\n" + GO + "\nadd Int: G#\n" + GO + "    BODY(u)\n\n" + PASSES.replace("VALUE", "5"), *OWN[1:]),
}
# The rule is about an associated type, `M.Item`.
SOURCE = "api Src#\n  type Item\n\n  fun give#(?@) -> ?Item from @\n\nobj Q#: Src#\n  q: T\n\n  fun give#(?@) -> ?T from @\n    ?@q\n\n"
HOSTS |= {
    "item": (SOURCE + "obj B#[M: Src#]: R#ON\n  c: M\n\n  sub run#(?@)\n    x = ?@c.give#()\n    _ = x\n    BODY(x)\n\n", "B#[Q#]", ["h: B#[Q#] = B#(c: Q#(q: V))"]),
    "added_item": (SOURCE + "add List[M: Src#]: ON\n  sub run#(?@)\n    x = ?@[0].give#()\n    _ = x\n    BODY(x)\n\n", "List[Q#]", ["h: List[Q#] = List()", "!h.push(Q#(q: V))"]),
}
# A method under bounds, declared outside its type's body: checked over
# parameters of its own, which every use must give its type's arguments.
# `BOUND` is the rule's bound; `E`'s makes the method one with none.
HELD = "obj O#[E, P]\n  e: E\n  c: P\n\n"
VIA = "obj B#[P]: R#ON\n  o: O#[Int, P]\n\n  sub run#(?@)\n    "
UNDER = ("B#[T]", ["h: B#[T] = B#(o: O#(e: 1, c: V))"])
HOSTS |= {
    "bounded": (HELD + "sub O#[E: Clone, P: BOUND].deep#(?@)\n  BODY(@c)\n\n" + VIA + "@o.deep#()\n\n", *UNDER),
    "bounded_static": (HELD + "sub O#[E: Clone, P: BOUND].make#(x: ?P)\n  BODY(x)\n\n" + VIA + "O#[Int, P].make#(?@o.c)\n\n", *UNDER),
    "bounded_by_type": (HELD + "sub O#[E: Clone, P: BOUND].deep#(?@)\n  BODY(@c)\n\n" + VIA + "O#[Int, P].deep#(?@o)\n\n", *UNDER),
    "bounded_closure": (HELD + "sub O#[E: Clone, P: BOUND].deep#(?@)\n  f = |?@|\n    BODY(@c)\n  f()\n\n" + VIA + "@o.deep#()\n\n", *UNDER),
    "bounded_chain": (HELD + "sub O#[E: Clone, P: BOUND].top#(?@)\n  @deep#()\n\nsub O#[E: Clone, P: BOUND].deep#(?@)\n  BODY(@c)\n\n" + VIA + "@o.top#()\n\n", *UNDER),
    "bounded_generic": (HELD + "sub O#[E: Clone, P: BOUND].deep#[U](?@, u: ?U)\n  _ = u\n  BODY(@c)\n\n" + VIA + "@o.deep#(?@o.e)\n\n", *UNDER),
    "bounded_own": ("obj O#[E]\n  e: E\n\nsub O#[E: Clone].deep#[U](?@, u: ?U)\n  BODY(u)\n\n" + CALLS + "o = O#(e: 1)\n    o.deep#(?@c)\n\n", *OWN[1:]),
    "bounded_item": (SOURCE + "obj O#[E, M: Src#]\n  e: E\n  c: M\n\nsub O#[E: Clone, M].deep#(?@)\n  x = ?@c.give#()\n  _ = x\n  BODY(x)\n\nobj B#[M: Src#]: R#ON\n  o: O#[Int, M]\n\n  sub run#(?@)\n    @o.deep#()\n\n", "B#[Q#]", ["h: B#[Q#] = B#(o: O#(e: 1, c: Q#(q: V)))"]),
}
# A method whose own bound gives `M` its `Item`, in what it gives or takes.
GIVEN = SOURCE + "obj O#[E, M]\n  e: E\n  c: M\n\n"
HOSTS |= {
    "bounded_gives_item": (GIVEN + "fun O#[E: Clone, M: Src#].grab#(?@) -> ?M.Item from @\n  ?@c.give#()\n\nobj B#[M: Src#]: R#ON\n  o: O#[Int, M]\n\n  sub run#(?@)\n    x = ?@o.grab#()\n    _ = x\n    BODY(x)\n\n", "B#[Q#]", ["h: B#[Q#] = B#(o: O#(e: 1, c: Q#(q: V)))"]),
    "bounded_takes_item": (GIVEN + "sub O#[E: Clone, M: Src#].deep#(?@, x: ?M.Item)\n  _ = x\n  BODY(x)\n\nobj B#[M: Src#]: R#ON\n  o: O#[Int, M]\n\n  sub run#(?@)\n    @o.deep#(?@o.c.give#())\n\n", "B#[Q#]", ["h: B#[Q#] = B#(o: O#(e: 1, c: Q#(q: V)))"]),
}

# The routes that erase the cell's type, which no type that names a task may
# be: `rig check` refuses it there by another rule.
ERASES = ("read_view", "write_view", "box", "shared", "super", "erased_default", "erased_in_generic", "list_of_boxes")

def fits(rule, host, route):
    """Whether the language has such a cell."""
    if rule == "lost":
        return host not in ("added_table", "default") and route not in ERASES  # a table holds no task, and no addition is to `Task[Int!]` alone
    if rule in VALUES:
        # A value is no `Self`, element, or item, and a table has a slot.
        return host in ("own", "enum", "private", "static", "closure", "function", "eq", "print", "next") or host.startswith("bounded") and not host.endswith(("_own", "_item")) or host == "added_table" and rule in ("lane_count", "matched_len")
    if host == "added_table":
        return False
    if rule == "not_function" and host == "default":
        return False  # a function type provides no API of a program's own
    if rule == "view" and host in ("item", "method_default", "bounded_item", "bounded_gives_item"):
        return False  # an API of the program's own bounds no associated type; such a default is refused at every type
    return not (host in ("added_item", "bounded_takes_item") and RULES[rule][0])  # the brackets of an addition or a method bound no associated type

SEE = "sub see#(o: ?{API})\n  o.METHOD#()\n\n"
SUPER = "api Z#: R#\n  sub also#(?@)\n    "
# How `main` reaches the body: what that declares, and the lines, with `h`
# of the cell's type `H`.
ROUTES = {
    "call": ("", ["h.run#()"]),
    "type_name": ("", ["R#.run#(?h)"]),
    "bound": ("sub via#[W: R#](w: ?W)\n  w.run#()\n\n", ["via#(?h)"]),
    "read_view": (SEE.replace("API", "R#").replace("METHOD", "run"), ["see#(?h)"]),
    "write_view": (SEE.replace("?{API}", "!{R#}").replace("METHOD", "run"), ["see#(!h)"]),
    "box": ("", ["o: ^{R#} = ^<h", "o.run#()"]),
    "shared": ("", ["o: *{R#} = *<h", "o.run#()"]),
    "super": (SUPER + 'print("also")\n\n' + SEE.replace("API", "Z#").replace("METHOD", "run"), ["see#(?h)"]),
    "default": (SUPER + "@run#()\n\n", ["h.also#()"]),
    "erased_default": (SUPER + "@run#()\n\n" + SEE.replace("API", "Z#").replace("METHOD", "also"), ["see#(?h)"]),
    "erased_in_generic": (SEE.replace("API", "R#").replace("METHOD", "run") + "sub via#[W: R#](w: ?W)\n  see#(w)\n\n", ["via#(?h)"]),
    "list_of_boxes": ("", ["l: List[^{R#}] = List()", "!l.push(^<h)", "l[0].run#()"]),
    "closure": ("", ["f = |?h| h.run#()", "f()"]),
    "drop": ("obj End#\n  w: H\n\n  drop(!@)\n    @w.run#()\n\n", ["e = End#(w: <h)", "_ = ?e"]),
}

def cell(n, rule, host, route, breaks):
    """Cell `n`'s declarations and its function, `cell<n>`."""
    bound, body, _, bad, safe = RULES[rule]
    ty, value, declares = (bad if breaks else safe) if host != "default" else SELF.get(rule, bad) if breaks else SELF_SAFE.get(rule, safe)
    needs, lines = ROUTES[route]
    text, held, make = HOSTS[host]
    if host.startswith("added") and host not in ("added_list", "added_table", "added_item"):
        # A type of the same module takes an addition only for a bound.
        bound = bound or ("Sends" if rule in ("no_task", "lost") else "Clone")
    param = "U" if host.startswith("method") or host == "bounded_own" else "M.Item" if host.endswith("item") else "Self" if host == "default" else "P"

    def expand(m):
        # `@.dup()` is written `@dup()`.
        place = lambda l: (l.replace("X.", "@") if m[2] == "@" else l).replace("X", m[2])
        return "".join(m[1] + place(re.sub(r"\bP\b", param, l)) + "\n" for l in [*body, 'print("reached")'])

    text = re.sub(r"^( *)BODY\((.*)\)\n", expand, text, flags=re.M)
    also = "api Z#" in needs
    text = text.replace("R#ON", "R# + Z#" if also else "R#").replace(": ON\n", ": Z#\n" if also else ": R#\n")
    text = text.replace("R#SUPER", f"R#: {bound}" if bound else "R#")
    text = text.replace("P: BOUND", f"P: {bound}" if bound and rule not in VALUES else "P")
    if rule in VALUES:
        text = re.sub(r"(\b[cx]: \??)P\b", r"\1Int", text).replace("[E, P]", "[E, p]").replace("[P]", "[p]").replace("P]", "p]").replace("[P ", "[p ")
        text = text.replace("obj O#[E, p]", "obj O#[E, p: Int]")
        text = text.replace(".full(c) =>\n", ".full(c) =>\n        _ = c\n")
    if bound:
        # The parameter's bound, where it is declared.
        name = "p" if rule in VALUES else "P"
        text = re.sub(rf"^((?:obj|enum|add|sub) (?:\w|#)+\[{name})\]", rf"\1: {bound}]", text, flags=re.M)
        text = re.sub(r"^((?: *)sub (?:go|pass|O#\[E: Clone\]\.deep)#\[(?:W: G#, )?U)\]", rf"\1: {bound}]", text, flags=re.M)
        text = re.sub(r"\[M: Src#\](: R#.*\n  (?:c: M|o: O))", rf"[M: Src#, M.Item: {bound}]\1", text)
        if host == "bounded_item":
            text = text.replace("M: Src#]", f"M: Src#, M.Item: {bound}]")
    own = ty.split("[")[0]
    if host == "default" and re.search(rf"^obj {own}(?!\w)", declares, re.M):
        # A type of the program names its APIs on its header.
        apis = "R# + Z#" if also else "R#"
        declares = re.sub(rf"^obj {own}(\[T\])?(?:: (.*))?$", lambda m: f"obj {own}{m[1] or ''}: {apis}" + (f" + {m[2]}" if m[2] else ""), declares, flags=re.M)
        text = re.sub(r"^add T: .*\n\n", "", text, flags=re.M)
    fill = lambda t: re.sub(r"\bT\b", lambda _: ty, re.sub(r"\bV\b(?!#)", lambda _: value, t))
    api = "" if host == "default" else "api R#\n  sub run#(?@)\n\n"
    held = fill(held)
    function = f"sub cell#()\n" + "".join(f"  {l}\n" for l in [*map(fill, make), *lines]) + "\n"
    return (declares + api + fill(text) + re.sub(r"\bH\b", lambda _: held, needs) + function).replace("#", str(n))

def program(cells, breaks):
    text = SHARED + "".join(cell(n, *c, breaks) for n, c in enumerate(cells, 1))
    return text + "sub main()\n" + "".join(f"  cell{n}()\n" for n in range(1, len(cells) + 1))

def in_modules(text):
    """`text` as `main.rig`, with the cells, and `lib.rig`, with all else."""
    parts = re.split(r"^(?=[a-z])", text, flags=re.M)
    # `End` holds an instance: one refused in lib.rig ends the check before main.rig.
    mine = lambda p: re.match(r"sub (cell\d+|main)\(|obj End\d", p)
    lib = []
    for p in parts:
        if mine(p):
            continue
        what = p.split(" ", 1)[0] if p else ""
        if what in ("obj", "enum"):
            p = re.sub(r"^  (?=(fun|sub) )" if what == "enum" else r"^  (?=[a-z])(?!drop\()", "  pub ", p, flags=re.M)
        lib.append(p if what in ("add", "") else "pub " + p)
    names = set(re.findall(r"^pub (?:(?:obj|enum|api|type|fun|sub) )?(\w+)", "".join(lib), re.M))
    use = re.compile(r"(?<![\w.@])(" + "|".join(sorted(names, key=len, reverse=True)) + r")\b(?!:)")
    return "use lib\n\n" + "".join(use.sub(r"lib.\1", p) for p in parts if mine(p)), "".join(lib)

def programs():
    """Each program's name, its rule, and its cells: `(rule, host, route)`."""
    out = []
    for rule in RULES:
        # A type's own default is refused where the type is, in lib.rig,
        # so those cells have a program of their own. `rig check` stops
        # at 100 errors, and a cell may have two.
        for part, hosts in (("", [h for h in HOSTS if h != "default"]), ("_default", ["default"])):
            some = [(rule, h, r) for h in hosts for r in ROUTES if fits(rule, h, r)]
            out += [(f"{rule}{part}{i // 48 + 1}", rule, some[i:i + 48]) for i in range(0, len(some), 48)]
    return out

def write(out, name, cells, breaks):
    """Write one program in both forms; the two root files."""
    text = program(cells, breaks)
    path = os.path.join(out, f"{name}_{'bad' if breaks else 'safe'}")
    os.makedirs(path, exist_ok=True)
    main, lib = in_modules(text)
    for file, body in (("one.rig", text), ("main.rig", main), ("lib.rig", lib)):
        with open(os.path.join(path, file), "w") as f:
            f.write(body)
    return [os.path.join(path, "one.rig"), os.path.join(path, "main.rig")]

def run(cmd, **env):
    r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", env=dict(os.environ, RIG_NO_CRASH_REPORT="1", **env))
    return r.returncode, r.stdout, r.stderr

def owner(path, line):
    """The number of the cell that has this line, which its declarations' names end in; 0 for none."""
    with open(path) as f:
        lines = f.read().split("\n")
    for l in lines[line - 1::-1]:
        if m := re.match(r"(?:pub )?(?:obj|enum|api|sub|fun|type) [A-Za-z]+(\d+)\b|add .*: [A-Z](\d+)$", l):
            return int(m[1] or m[2])
    return 0

def check(rig, path, rule, cells, breaks):
    """What is wrong with one program that is only checked, a line each."""
    code, out, err = run([rig, "check", path])
    shown = os.path.join(*path.split(os.sep)[-2:])
    refused, bad = {}, []
    for file, line, message in re.findall(r"^(\S+\.rig):(\d+):\d+: error: (.*)$", out + err, re.M):
        n = owner(os.path.join(os.path.dirname(path), os.path.basename(file)), int(line))
        if breaks and n and re.search(RULES[rule][2], message):
            refused[n] = message
        else:
            bad.append(f"{shown}: cell {n}: {message}")
    if breaks:
        bad += [f"{shown}: cell {n} is not refused ({', '.join(c)})" for n, c in enumerate(cells, 1) if n not in refused]
    return bad or ([] if code == int(breaks) else [f"{shown}: `rig check` exits {code}:\n{(err or out)[-2000:]}"])

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("rig", nargs="?")
    ap.add_argument("what", nargs="*", default=["check"])
    ap.add_argument("--out")
    ap.add_argument("--write")
    a = ap.parse_args()
    made, bad, count = programs(), [], 0
    if a.write:
        for name, _, cells in made:
            write(a.write, name, cells, True), write(a.write, name, cells, False)
        return
    if a.what[0] == "run":
        part, parts = int(a.what[1]), int(a.what[2])
        for name, rule, cells in made[part - 1::parts]:
            path = write(a.out, name, cells, False)[0]
            code, out, err = run([a.rig, "run", path], RIG_SANITIZE="1", RIG_OUT_DIR=os.path.join(a.out, name + ".out"))
            reached = out.count("reached")
            if code:
                bad.append(f"{name}: `rig run` exits {code}:\n{(err or out)[-3000:]}")
            elif reached != len(cells):
                bad.append(f"{name}: the rules' bodies ran {reached} times for {len(cells)} cells")
            count += len(cells)
    else:
        for name, rule, cells in made:
            for breaks in (True, False):
                for path in write(a.out, name, cells, breaks):
                    bad += check(a.rig, path, rule, cells, breaks)
            count += len(cells)
    print("\n".join(bad + [f"generic rules: {count} cells, {len(bad)} failures"]))
    sys.exit(1 if bad else 0)

main()
