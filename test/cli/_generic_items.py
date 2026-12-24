#!/usr/bin/env python3
"""A signature that names an associated type, `M.Item`, is read at every
call as the type the instance gives it, wherever the method's bound on `M`
stands: a view the item holds is seen there, and an item that holds none
is an ordinary value.

  test/cli/_generic_items.py <rig> --out DIR
  test/cli/_generic_items.py --write DIR

A cell is where the item stands in the signature (SHAPES: the result, in a
List, in an object's field, a write parameter, a closure's, ...), what
declares it (FORMS: a function, a method of the type, one under bounds of
its own, one with a parameter of its own besides, one called by a generic
body, ...), and the item (ITEMS). Each cell is a function that calls it
with a view of a String, changes that String, and uses what the call gave.

Each form is one program, as one file and with all but the cells in an
imported module. `rig check` must refuse the change in each cell whose
item views, once, and nothing else; without the change it must accept
every cell, and the program must run, sanitizer-clean. Prints each failure
and exits 1 if any.
"""
import argparse, os, re, subprocess, sys

SHARED = """api Mk
  type Item

  fun mk(?@, s: ?String) -> Item from s

obj K
  v: ?String

  drop(!@)
    print("drop", @v)

obj Held[A]
  h: A

obj Of[N: Mk]
  h: N.Item

obj ByObj: Mk
  k: Int

  fun mk(?@, s: ?String) -> K from s
    K(v: s)

obj ByText: Mk
  k: Int

  fun mk(?@, s: ?String) -> ?String from s
    s

obj ByCopy: Mk
  k: Int

  fun mk(?@, s: ?String) -> String
    +s

obj ByInt: Mk
  k: Int

  fun mk(?@, s: ?String) -> Int
    s.len

fun txt(n: Int) -> String
  String("a text long enough for the heap {n}")

"""
# Each type that provides `Mk`: its `Item`, and whether that views.
ITEMS = {"ByObj": ("K", True), "ByText": ("?String", True), "ByCopy": ("String", False), "ByInt": ("Int", False)}
# Each shape: the parameters after `s` and what a call passes there; the
# result, none for a method that stores; the body, `MM` being what makes an
# item; and what a cell declares first. `II` is the item, and `NN` the type
# it is of, so `Of[NN]` holds it in a field declared as an item.
SHAPES = {
    "item": ("", "", "II", ["MM.mk(s)"], []),
    "optional": ("", "", "II?", ["MM.mk(s)"], []),
    "fallible": ("", "", "II!", ["MM.mk(s)"], []),
    "list": ("", "", "List[II]", ["l: List[II] = List()", "!l.push(MM.mk(s))", "<l"], []),
    "map": ("", "", "Map[Int, II]", ["l: Map[Int, II] = Map()", "!l.put(1, MM.mk(s))", "<l"], []),
    "field": ("", "", "Held[II]", ["Held(h: MM.mk(s))"], []),
    "shared": ("", "", "*Held[II]", ["*Held(h: MM.mk(s))"], []),
    "box": ("", "", "^Held[II]", ["^Held(h: MM.mk(s))"], []),
    "pair": ("", "", "(II, Int)", ["x = MM.mk(s)", "return <x, 1"], []),
    "store": (", o: !List[II]", ", !r", None, ["!o.push(MM.mk(s))"], ["r: List[II] = List()"]),
    "store_field": (", o: !Held[List[II]]", ", !r", None, ["!o.h.push(MM.mk(s))"], ["r: Held[List[II]] = Held(h: List())"]),
    "store_map": (", o: !Map[Int, II]", ", !r", None, ["!o.put(1, MM.mk(s))"], ["r: Map[Int, II] = Map()"]),
    "closure": (", o: !List[II], f: ?sub(!List[II], II)", ", !r, |q, z| !q.push(<z)", None, ["f(!o, MM.mk(s))"], ["r: List[II] = List()"]),
    "moved": (", x: II", ", ?a.m.mk(?s)", "II", ["_ = ?s", "<x"], []),
    "item_field": ("", "", "Of[NN]", ["Of[NN](h: MM.mk(s))"], []),
    "item_fields": ("", "", "List[Of[NN]]", ["l: List[Of[NN]] = List()", "!l.push(Of[NN](h: MM.mk(s)))", "<l"], []),
    "store_item_field": (", o: !List[Of[NN]]", ", !r", None, ["!o.push(Of[NN](h: MM.mk(s)))"], ["r: List[Of[NN]] = List()"]),
    "item_field_moved": (", x: Of[NN]", ", Of[NN](h: ?a.m.mk(?s))", "II", ["_ = ?s", "<x.h"], []),
    "item_field_viewed": (", x: ?Of[NN]", ", ?w", "?II", ["_ = ?s", "?x.h"], ["w = Of[NN](h: ?a.m.mk(?s))"]),
    "viewed": (", x: ?II", ", ?w", "?II", ["_ = ?s", "x"], ["w = ?a.m.mk(?s)"]),
}
BAG = "obj B#[M]\n  m: M\n\n"
# What declares the method: the type and all; how a cell calls it, `AA`
# being what the shape passes; and what makes an item in its body. `RRx` is
# what follows the parameters, `x` being what the item is made of.
FORMS = {
    "function": (BAG + "KW go#[M: Mk](m: ?M, s: ?StringPP)RRm\n  BODY\n\n", "go#(?a.m, ?sAA)", "m"),
    "in_type": ("obj B#[M: Mk]\n  m: M\n\n  KW go#(?@, s: ?StringPP)RR@\n    BODY\n\n", "?a.go#(?sAA)", "@m"),
    "outside": ("obj B#[M: Mk]\n  m: M\n\nKW B#[M].go#(?@, s: ?StringPP)RR@\n  BODY\n\n", "?a.go#(?sAA)", "@m"),
    "bounded": (BAG + "KW B#[M: Mk].go#(?@, s: ?StringPP)RR@\n  BODY\n\n", "?a.go#(?sAA)", "@m"),
    "bounded_by_type": (BAG + "KW B#[M: Mk].go#(?@, s: ?StringPP)RR@\n  BODY\n\n", "B#[VV].go#(?a, ?sAA)", "@m"),
    "bounded_static": (BAG + "KW B#[M: Mk].go#(m: ?M, s: ?StringPP)RRm\n  BODY\n\n", "B#[VV].go#(?a.m, ?sAA)", "m"),
    "bounded_inferred": (BAG + "KW B#[M: Mk].go#(m: ?M, s: ?StringPP)RRm\n  BODY\n\n", "B#.go#(?a.m, ?sAA)", "m"),
    "bounded_generic": (BAG + "KW B#[M: Mk].go#[Q](?@, q: Q, s: ?StringPP)RR@\n  _ = ?q\n  BODY\n\n", "?a.go#(7, ?sAA)", "@m"),
    "bounded_own": (BAG + "KW B#[M: Mk].go#[Q: Mk](?@, q: ?Q, s: ?StringPP)RRq\n  BODY\n\n", "a.go#(?a.m, ?sAA)", "q"),
    "bounded_chain": (BAG + "KW B#[M: Mk].to#(?@, s: ?StringPP)RR@\n  BODY\n\nKW B#[M: Mk].go#(?@, s: ?StringPP)RR@\n  ?@to#(sFF)TT\n\n", "?a.go#(?sAA)", "@m"),
    "bounded_by_body": (BAG + "KW B#[M: Mk].to#(?@, s: ?StringPP)RR@\n  BODY\n\nKW go#[M: Mk](b: ?B#[M], s: ?StringPP)RRb\n  ?b.to#(sFF)TT\n\n", "go#(?a, ?sAA)", "@m"),
}

def fits(form, shape):
    """Whether the language has such a cell: a body that passes another's result on cannot say it views less than the call may."""
    return form not in ("bounded_chain", "bounded_by_body") or shape not in ("pair", "moved", "viewed", "item_field_moved", "item_field_viewed")

def declared(n, form, shape):
    """What cell `n`'s form declares, over the item `M.Item`."""
    params, _, result, body, _ = SHAPES[shape]
    text, _, maker = FORMS[form]
    item = "Q.Item" if form == "bounded_own" else "M.Item"
    views = lambda m: "x" if shape.endswith(("moved", "viewed")) else f"{m[1]}, s"
    text = re.sub("RR(.)", lambda m: (f" -> {result} from " if result else " keeps ") + views(m), text)
    text = re.sub(r"^( *)BODY\n", lambda m: "".join(f"{m[1]}{l}\n" for l in body), text, flags=re.M)
    passed = "".join({"o": ", !o", "f": ", f"}.get(p, "") for p in re.findall(r", (\w): ", params))
    for a, b in (("KW", "fun" if result else "sub"), ("PP", params), ("FF", passed), ("TT", "!" if shape == "fallible" else ""), ("MM", maker), ("II", item), ("NN", item[0]), ("#", str(n))):
        text = text.replace(a, b)
    return text

def cell(n, form, shape, by, change):
    """The function of cell `n`'s form at the item of `by`; `change`, where it changes the String its item may view."""
    _, passed, result, _, first = SHAPES[shape]
    call = FORMS[form][1].replace("AA", passed)
    lines = [f"a = B#(m: {by}(k: 1))", "s = txt(1)", *first]
    if result:
        lines += ["r, n = " + call, "_ = n"] if shape == "pair" else [f"r = {call}" + (" catch return" if shape == "fallible" else "")]
    else:
        lines += [call]
    lines += ["s = txt(2)"] if change else []
    text = f"sub cell#_{by}()\n" + "".join(f"  {l}\n" for l in [*lines, "_ = ?r", 'print("used")']) + "\n"
    return text.replace("VV", by).replace("NN", by).replace("II", ITEMS[by][0]).replace("#", str(n))

def program(form, change):
    """The program of `form`: what it declares, its cells, and their names."""
    shapes = [(n, s) for n, s in enumerate(SHAPES, 1) if fits(form, s)]
    names = [(n, s, by) for n, s in shapes for by in ITEMS]
    lib = SHARED + "".join(declared(n, form, s) for n, s in shapes)
    cells = "".join(cell(n, form, s, by, change) for n, s, by in names)
    return lib, cells + "sub main()\n" + "".join(f"  cell{n}_{by}()\n" for n, _, by in names), names

def in_modules(lib, cells):
    """`cells` as `main.rig`, and `lib` as the module it imports."""
    parts = re.split(r"^(?=[a-z])", lib, flags=re.M)
    lib = "".join("pub " + (re.sub(r"^  (?=[a-z])(?!drop\()", "  pub ", p, flags=re.M) if p.startswith("obj") else p) for p in parts if p)
    names = re.findall(r"^pub (?:obj|fun|sub) (\w+)", lib, re.M)
    return "use lib\n\n" + re.sub(r"(?<![\w.@])(" + "|".join(sorted(set(names), key=len, reverse=True)) + r")\b(?!:)", r"lib.\1", cells), lib

def write(out):
    """Write the programs to `out`; each one's path, whether its cells change their String, and their names."""
    made = []
    for form in FORMS:
        for change in (True, False):
            path = os.path.join(out, f"{form}_{'changed' if change else 'kept'}")
            os.makedirs(path, exist_ok=True)
            lib, cells, names = program(form, change)
            main, module = in_modules(lib, cells)
            for file, body in (("one.rig", lib + cells), ("main.rig", main), ("lib.rig", module)):
                with open(os.path.join(path, file), "w") as f:
                    f.write(body)
            made += [(os.path.join(path, file), change, names) for file in ("one.rig", "main.rig")]
    return made

def run(cmd, **env):
    r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", env=dict(os.environ, RIG_NO_CRASH_REPORT="1", **env))
    return r.returncode, r.stdout, r.stderr

def judge(rig, path, change, names):
    """What is wrong with one program, a line each."""
    shown = os.path.join(*path.split(os.sep)[-2:])
    code, out, err = run([rig, "check", path])
    with open(path) as f:
        lines = f.read().split("\n")
    refused, bad = [], []
    for file, line, message in re.findall(r"^(\S+\.rig):(\d+):\d+: error: (.*)$", out + err, re.M):
        inside = next((m for l in lines[int(line) - 1::-1] if (m := re.match(r"sub cell(\d+)_(\w+)\(", l))), None) if os.path.basename(file) == os.path.basename(path) else None
        if inside and message.startswith("cannot reassign `s` while a read view of it is still in use"):
            refused.append((int(inside[1]), inside[2]))
        else:
            bad.append(f"{shown}:{line}: {message}")
    want = [(n, by) for n, _, by in names if change and ITEMS[by][1]]
    shape = {n: s for n, s, _ in names}
    bad += [f"{shown}: {shape[n]} at {by} is not refused" for n, by in want if (n, by) not in refused]
    bad += [f"{shown}: {shape[n]} at {by} is refused" for n, by in refused if (n, by) not in want]
    if bad or code != (1 if want else 0):
        return bad or [f"{shown}: `rig check` exits {code}:\n{(err or out)[-2000:]}"]
    if not change and path.endswith("one.rig"):
        code, out, err = run([rig, "run", path], RIG_SANITIZE="1", RIG_OUT_DIR=os.path.dirname(path) + ".out")
        used = out.split("\n").count("used")
        if code or used != len(names):
            return [f"{shown}: `rig run` exits {code}, and {used} of {len(names)} cells end:\n{(err or out)[-3000:]}"]
    return []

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
    bad = [line for path, change, names in made for line in judge(a.rig, path, change, names)]
    print("\n".join(bad + [f"generic items: {sum(len(names) for _, _, names in made)} cells, {len(bad)} failures"]))
    sys.exit(1 if bad else 0)

main()
