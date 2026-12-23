#!/usr/bin/env python3
"""A program's meaning never depends on how many types stand before its own:
each module numbers its types in order, so a type of one module and a type
of another may have one number, and a walk that goes from module to module
must tell them apart. The same programs are checked with 0 to N unused types
before those of the imported modules and before the program's own, so that
each pair of their types has one number at some point; every answer must be
the one written here. The accepted twin is run at a few of them.

usage: _same_number.py RIG --out DIR [-j N] [--first]
"""
import argparse, os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

ap = argparse.ArgumentParser()
ap.add_argument("rig")
ap.add_argument("--out", required=True)
ap.add_argument("-j", type=int, default=int(os.environ.get("RIG_TEST_JOBS", 4)))
ap.add_argument("--first", action="store_true", help="check only the first numbering, and print its errors")
args = ap.parse_args()

# How far the numbers are moved each way: past the types of any module here.
N = 40

DEEP = '''{pads}pub obj D
  pub v: ?String
{drop}
pub obj H[T]
  pub t: T
  pub d: D

pub obj Hands[T]
  pub t: T
  pub h: *Cell[List[Int]]
'''

LIB = '''use deep
{pads}
pub obj D
  pub v: ?String
{drop}
pub obj G[T]
  pub t: T
  pub d: D

pub enum E[T]
  none_yet
  some(t: T, d: D)

pub obj R[T]
  pub next: (^R[T])?
  pub t: T
  pub d: D

pub obj V[T]
  pub h: deep.H[T]

pub obj Owner[T]
  pub t: T
  pub s: String

pub obj Counts[T]
  pub t: T
  pub c: Cell[Int]

pub obj Once[T] unique
  pub t: T

pub obj Far[T]
  pub h: deep.Hands[T]

pub obj Sized[T: Copy, n: Int]
  pub xs: [n]T
'''

DROP = '''
  drop(!@)
    print("drop reads", @v)
'''

# The program's types: name, fields, and the value that views `?s`.
G = "lib.G(t: 1, d: lib.D(v: ?s))"
HOLDERS = [
    ("Field", "g: lib.G[Int]", f"Field(g: {G})"),
    ("Nested", "f: Field", f"Nested(f: Field(g: {G}))"),
    ("Payload", "e: lib.E[Int]", "Payload(e: .some(t: 1, d: lib.D(v: ?s)))"),
    ("Items", "l: List[lib.G[Int]]", f"Items(l: listed({G}))"),
    ("Boxed", "b: ^lib.G[Int]", f"Boxed(b: ^{G})"),
    ("Shared", "b: *lib.G[Int]", f"Shared(b: *{G})"),
    ("Maybe", "o: lib.G[Int]?", f"Maybe(o: {G})"),
    ("Chain", "next: (^Chain)?\n  g: lib.G[Int]", f"Chain(next: none, g: {G})"),
    ("Ring", "r: lib.R[Int]", "Ring(r: lib.R(next: none, t: 1, d: lib.D(v: ?s)))"),
    ("Third", "v: lib.V[Int]", "Third(v: lib.V(h: deep.H(t: 1, d: deep.D(v: ?s))))"),
    ("Plain", "d: lib.D", "Plain(d: lib.D(v: ?s))"),
    ("Given", "g: lib.G[Plain]", "Given(g: lib.G(t: Plain(d: lib.D(v: ?s)), d: lib.D(v: \"\")))"),
    ("Own", "d: Mine", "Own(d: Mine(g: lib.G(t: 1, d: lib.D(v: ?s))))"),
]
TYPES = '''fun listed(g: lib.G[Int]) -> List[lib.G[Int]] from g
  l: List[lib.G[Int]] = List()
  !l.push(<g)
  l

''' + "obj Mine\n  g: lib.G[Int]\n\n" + "".join(f"obj {n}\n  {f}\n\n" for n, f, _ in HOLDERS)

# A body whose holder is dropped after what it views: the name first, then
# the value; and a generic body that does it with a `T`, asked at each type.
def holders():
    out, errors, calls = [], [], []
    for n, _, v in HOLDERS:
        out.append(f'''sub late_{n.lower()}()
  k: {n}? = none
  s = String("a text long enough for the heap")
  k = {v}
  _ = ?k
  print("set")
''')
        errors.append((f"late_{n.lower()}", "`s` is dropped before `k`, whose `drop` body could still read it through this view"))
        calls.append(f"late_{n.lower()}()")
    out.append('''api Gives
  type Item

  fun make(?@) -> Item from @

sub again[M: Gives](m: M)
  k: List[M.Item] = List()
  x = <m
  !k.push(x.make())
  print("set")
''')
    for n, _, v in HOLDERS:
        out.append(f'''obj To{n}: Gives
  s: String

  fun make(?@) -> {n} from @
    s = ?@s
    {v.replace("?s", "s")}

sub again_{n.lower()}()
  again(To{n}(s: String("a text long enough for the heap")))
''')
        errors.append((f"again_{n.lower()}", f"`again[To{n}]` breaks a rule in the generic body, where `M.Item = {n}` can hold a view: `x` is dropped before `k`, whose `drop` body could still read it through this view"))
        calls.append(f"again_{n.lower()}()")
    return "\n".join(out), errors, calls

# What else is asked of a type through the modules its fields are in.
KINDS = '''obj Moves
  o: lib.Owner[Int]

obj Cells
  c: lib.Counts[Int]

obj One
  u: lib.Once[Int]

obj Views
  g: lib.G[Int]

obj Hands
  f: lib.Far[Int]

sub eat[T](x: T)
  _ = <x

sub syncs[T: Syncs](x: ?T)
  _ = x

sub sends[T: Sends](x: ?T)
  _ = x

sub copies[T: Copy](x: ?T)
  _ = x

sub clones[T: Clone](x: ?T)
  _ = x

sub owned[T: Owned](x: ?T)
  _ = x

'''
KIND_VALUES = {
    "Moves": 'Moves(o: lib.Owner(t: 1, s: String("a")))',
    "One": "One(u: lib.Once(t: 1))",
    "Views": "Views(g: lib.G(t: 1, d: lib.D(v: \"a\")))",
    "Hands": "Hands(f: lib.Far(h: deep.Hands(t: 1, h: *Cell(List([1])))))",
}

def kinds():
    out = [KINDS]
    for n, v in KIND_VALUES.items():
        for ask in ("syncs", "sends", "copies", "clones", "owned"):
            out.append(f"sub {ask}_{n.lower()}()\n  x = {v}\n  {ask}(?x)\n")
    return "\n".join(out)

def twice():
    out = [KINDS]
    for n, v in KIND_VALUES.items():
        out.append(f"sub twice_{n.lower()}()\n  x = {v}\n  eat(x)\n  eat(x)\n")
    return "\n".join(out)

# A type that holds a Cell by value lives only behind `*`.
def cells():
    return KINDS + "sub held()\n  x = Cells(c: lib.Counts(t: 1, c: Cell(1)))\n  _ = ?x\n"

# The message names what each parameter of another module's type takes.
WRONG = '''sub types(x: lib.G[Int, Int])
  _ = x

sub values(x: lib.Sized[Int])
  _ = x
'''

def pads(n):
    return "".join(f"obj Pad{i}\n  x: Int\n\n" for i in range(n))

def write(where, step, body, drop):
    deep, lib, main = step
    os.makedirs(where, exist_ok=True)
    d = DROP if drop else ""
    open(f"{where}/deep.rig", "w").write(DEEP.format(drop=d, pads=pads(deep)))
    open(f"{where}/lib.rig", "w").write(LIB.format(drop=d, pads=pads(lib)))
    open(f"{where}/main.rig", "w").write("use lib\nuse deep\n\n" + pads(main) + body)

def errors_of(where):
    r = subprocess.run([args.rig, "check", f"{where}/main.rig"], capture_output=True, text=True, timeout=300)
    text = re.sub(r"\x1b\[[0-9;]*m", "", r.stdout + r.stderr)
    src = open(f"{where}/main.rig").read().split("\n")
    out = []
    for m in re.finditer(r"^(\S*?)(\w+\.rig):(\d+):\d+: error: (.*)$", text, re.M):
        sub = ""
        if m[2] == "main.rig":
            i = int(m[3]) - 1
            while i >= 0 and not re.match(r"(?:sub|fun) (\w+)", src[i]):
                i -= 1
            sub = re.match(r"(?:sub|fun) (\w+)", src[i])[1] if i >= 0 else ""
        out.append((sub, m[4]))
    if r.returncode not in (0, 1) or (r.returncode == 1 and not out):
        out.append(("", f"exit {r.returncode}: {text[:300]}"))
    return sorted(out)

body, late, calls = holders()
main = "\nsub main()\n  "
quiet = main + 'print("checked")\n'
SETS = {
    "views": (TYPES + body + quiet, True),
    "kinds": (kinds() + quiet, True),
    "twice": (twice() + quiet, True),
    "cells": (cells() + quiet, True),
    "wrong": (WRONG + quiet, True),
    "kept": (TYPES + body + main + "\n  ".join(calls) + "\n", False),
}
# The numberings: up to `N` types more in `deep`, in `lib`, or in the program,
# so each module's types pass each other's both ways.
FIRST = (0, 0, 0)
STEPS = [FIRST]
if not args.first:
    for n in range(1, N + 1):
        STEPS += [(n, 0, 0), (0, n, 0), (0, 0, n)]
RUN = [FIRST, (0, 0, 7), (0, 7, 0)]

shutil.rmtree(args.out, ignore_errors=True)
failures = []

def one(job):
    name, step = job
    where = f"{args.out}/{name}-{'-'.join(map(str, step))}"
    src, drop = SETS[name]
    write(where, step, src, drop)
    got = errors_of(where)
    ran = None
    if name == "kept" and step in RUN and not got:
        r = subprocess.run([args.rig, "run", f"{where}/main.rig"], capture_output=True, text=True, timeout=600,
                           env=dict(os.environ, RIG_SANITIZE="1", RIG_OUT_DIR=f"{where}/out"))
        ran = (r.returncode, r.stdout, r.stderr[:300])
    return name, step, got, ran

jobs = [(name, step) for name in SETS for step in STEPS]
with ThreadPoolExecutor(args.j) as pool:
    results = list(pool.map(one, jobs))
base = {name: got for name, step, got, _ in results if step == FIRST}
if args.first:
    for name, got in base.items():
        print(f"== {name}")
        for e in got:
            print(*e, sep=": ")
want = {
    "views": sorted(late),
    "kept": [],
}
cells = 0
for name, step, got, ran in results:
    at = "{}, {} types before those of `deep`, {} of `lib`, {} of the program".format(name, *step)
    right = want.get(name, base[name])
    cells += max(len(right), 1)
    for e in right:
        if e not in got:
            failures.append(f"{at}: not refused: {e[0]}: {e[1]}")
    for e in got:
        if e not in right:
            failures.append(f"{at}: {e[0]}: {e[1]}")
    if ran and ran != (0, "set\n" * len(calls), ""):
        failures.append(f"{at}: ran to {ran}")
for name, least in (("kinds", 9), ("twice", 8), ("cells", 1), ("wrong", 2)):
    if len(base[name]) != least:
        failures.append(f"{name}: {len(base[name])} errors with no types before, not {least}")
for f in failures[:200]:
    print(f)
print(f"same number: {len(STEPS)} numberings, {cells} answers, {len(failures)} failures")
sys.exit(bool(failures))
