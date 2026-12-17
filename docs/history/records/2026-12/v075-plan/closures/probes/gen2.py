#!/usr/bin/env python3
"""gen2.py SHAPE DEPTH OUTDIR -> OUTDIR/main.rig (nested probes for SITES.md)"""
import sys, os
shape, d, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
os.makedirs(out, exist_ok=True)
head = '''error Bad
  odd

obj Pr
  o: Int?
  xs: [2]Int

fun fl(n: Int) -> Int!
  return Bad.odd if n == 50
  n

fun oi(n: Int) -> Int?
  return none if n > 0
  n

fun apply(f: ?fun(Int) -> Int, x: Int) -> Int
  f(x)

fun ap[T](f: ?fun(Int) -> T, x: Int) -> T
  f(x)

fun ap2[T, U](f: ?fun(Int) -> T, g: ?fun(T) -> U, x: Int) -> U
  g(f(x))

fun apo[T](f: *fun(Int) -> T, x: Int) -> T
  f(x)

fun id[T](v: T) -> T
  v

fun two(x: Int) -> [2]Int
  [x, x]

fun pr(x: Int) -> Pr
  Pr(o: x, xs: [x, x])

fun rf(p: ?Int) -> Int
  p + 0

fun sl(xs: []Int) -> Int
  xs.len

'''
sp = lambda n: " " * n
# ---- one-line expression shapes: E(k) is an Int expression
E = {}
E["parmap"]  = lambda k, r: "1" if k == 0 else f"par.map(?[1, 2], |x{k}| x{k} + {r(k-1, r)}).len"
E["parmapf"] = lambda k, r: "1" if k == 0 else f"par.map(?[1, 2], |x{k}| fl(x{k})! + {r(k-1, r)})!.len"
E["isolate"] = lambda k, r: "1" if k == 0 else f"(task.isolate(|| 1 + {r(k-1, r)}) catch 0)"
E["isolatef"]= lambda k, r: "1" if k == 0 else f"(task.isolate(|| fl(1)! + {r(k-1, r)}) catch 0)"
E["minby"]   = lambda k, r: "1" if k == 0 else f"([1, 2].min_by(|y{k}| y{k} + {r(k-1, r)}) ?? 0)"
E["reducef"] = lambda k, r: "1" if k == 0 else f"[1, 2].reduce(0, |a{k}, x{k}| a{k} + fl(x{k})! + {r(k-1, r)})!"
E["plainarg"]= lambda k, r: "1" if k == 0 else f"rf({r(k-1, r)} if n > 0 else 0)"
E["plainargc"]=lambda k, r: "1" if k == 0 else f"rf(apply(|b{k}| b{k} + {r(k-1, r)}, 1) if 1 > 0 else 0)"
E["slicelit"]= lambda k, r: "1" if k == 0 else f"sl([{r(k-1, r)}, 2])"
E["slicelitc"]=lambda k, r: "1" if k == 0 else f"sl([apply(|b{k}| b{k} + {r(k-1, r)}, 1), 2])"
E["chainroot"]=lambda k, r: "1" if k == 0 else f"[{r(k-1, r)}, 2].map(|x{k}| x{k} + 1).sum()"
E["catchfb"] = lambda k, r: "1" if k == 0 else f"(fl(n) catch (|+n, a{k}: Int| (fl(a{k}) catch {r(k-1, r)}))(n))"
E["ternc"]   = lambda k, r: "1" if k == 0 else f"apply(|b{k}| (b{k} + {r(k-1, r)} if b{k} > 0 else 0), 1)"
E["argg2"]   = lambda k, r: "1" if k == 0 else f"ap2(|b{k}| b{k} + {r(k-1, r)}, |c{k}| c{k}, 1)"
E["ownedg"]  = lambda k, r: "1" if k == 0 else f"apo(*|b{k}| b{k} + {r(k-1, r)}, 1)"
E["fbfb"]    = lambda k, r: "1" if k == 0 else f"(oi(n) ?? (|+n, a{k}: Int| a{k} + {r(k-1, r)})(n))"
E["parmaperr"]=lambda k, r: "true" if k == 0 else f"par.map(?[1, 2], |x{k}| x{k} + {r(k-1, r)}).len"
E["arggerr"]  = lambda k, r: "true" if k == 0 else f"ap(|b{k}| b{k} + {r(k-1, r)}, 1)"
E["reducestart"]=lambda k, r: "1" if k == 0 else f"[1, 2].reduce({r(k-1, r)}, |a{k}, x{k}| a{k} + x{k})"
E["takecount"]= lambda k, r: "1" if k == 0 else f"[1, 2, 3].take({r(k-1, r)}).count()"
E["rangechain"]=lambda k, r: "1" if k == 0 else f"(0..{r(k-1, r)}).map(|x{k}| x{k}).sum()"
E["plainargq"]= lambda k, r: "1" if k == 0 else f"rf(oi({r(k-1, r)}) ?? 0)"
E["plainargm"]= lambda k, r: "1" if k == 0 else f"rf(oi(n) ?? {r(k-1, r)})"
E["tparam"]   = lambda k, r: "1" if k == 0 else f"x.m() + ({r(k-1, r)})"
E["chainrootcall"]=lambda k, r: "1" if k == 0 else f"two({r(k-1, r)}).map(|x{k}| x{k} + 1).sum()"
E["chainbody"]=lambda k, r: "1" if k == 0 else f"[1, 2].map(|x{k}| x{k} + {r(k-1, r)}).sum()"
# ---- statement shapes: S(k, ind) -> lines
def ic(k, ind, S, suffix, last="1"):
    return S(k-1, ind+2) + [sp(ind+2) + last, sp(ind) + ")()" + suffix]
S = {}
def inferarr(k, ind):
    if k == 0: return []
    return [sp(ind) + f"a{k}: [_]Int = two((||"] + ic(k, ind, inferarr, ")") + [sp(ind) + f"print(a{k}[0])"]
def catchblk(k, ind):
    if k == 0: return []
    return [sp(ind) + f"fl(1) catch |e{k}|"] + catchblk(k-1, ind+2) + [sp(ind+2) + f"print(e{k})"]
def matchic(k, ind):
    if k == 0: return []
    return [sp(ind) + f"v{k} = match two(1)[0]", sp(ind+2) + "0 => (||"] + matchic(k-1, ind+4) + [sp(ind+4) + "1", sp(ind+2) + ")()", sp(ind+2) + "_ => 2", sp(ind) + f"print(v{k})"]
def ifas(k, ind):
    if k == 0: return []
    return [sp(ind) + "if pr((||"] + ic(k, ind, ifas, f").o as y{k}") + [sp(ind+2) + f"print(y{k})"]
def forpart(k, ind):
    if k == 0: return []
    return [sp(ind) + "for w in pr((||"] + ic(k, ind, forpart, f").xs") + [sp(ind+2) + "print(w)"]
def nestfor(k, ind):
    if k == 0: return [sp(ind) + "s = String(\"b\")", sp(ind) + "print(s)"]
    return [sp(ind) + "for _ in 0..2"] + nestfor(k-1, ind+2)
def nestwhile(k, ind):
    if k == 0: return [sp(ind) + "s = String(\"b\")", sp(ind) + "u = <s", sp(ind) + "s = String(\"c\")", sp(ind) + "print(u)"]
    return [sp(ind) + f"j{k} = 0", sp(ind) + f"while j{k} < 2", sp(ind+2) + f"j{k} += 1"] + nestwhile(k-1, ind+2)
def deferfor(k, ind):
    if k == 0: return [sp(ind) + "print(s)"]
    return [sp(ind) + f"for i{k} in 0..2", sp(ind+2) + f"defer print(i{k})", sp(ind+2) + f"continue if i{k} == 0"] + deferfor(k-1, ind+2) + [sp(ind+2) + f"break if i{k} == 1"]
def deferic(k, ind):
    if k == 0: return []
    return [sp(ind) + "defer (|+n|"] + deferic(k-1, ind+2) + [sp(ind+2) + "print(1)", sp(ind+2) + "return if n == 7", sp(ind+2) + "print(2)", sp(ind) + ")()", sp(ind) + "return if n == 8"]
def forclos(k, ind):  # nested for with a closure in each body (ownership + closures)
    if k == 0: return [sp(ind) + "print(apply(|q| q + 1, 1))"]
    return [sp(ind) + f"for i{k} in 0..2", sp(ind+2) + f"print(apply(|+i{k}, q{k}| q{k} + i{k}, 1))"] + forclos(k-1, ind+2)
def deferblk(k, ind):  # defer blocks nested, each with a loop with exits inside
    if k == 0: return [sp(ind) + "print(1)"]
    return [sp(ind) + "defer", sp(ind+2) + f"for i{k} in 0..2", sp(ind+4) + f"continue if i{k} == 0"] + deferblk(k-1, ind+4) + [sp(ind+4) + f"break if i{k} == 1"] + ([sp(ind) + f"return if n == {k}"] if ind == 2 else [])
def deferplain(k, ind):  # nested blocks (if) each with a defer and an exit, no closure
    if k == 0: return [sp(ind) + "print(1)"]
    return [sp(ind) + f"if n > {k}", sp(ind+2) + f"defer print({k})", sp(ind+2) + f"return if n == {k}"] + deferplain(k-1, ind+2)
def forslice(k, ind):
    if k == 0: return []
    return [sp(ind) + "for w in pr((||"] + ic(k, ind, forslice, ").xs[0..2]") + [sp(ind+2) + "print(w)"]
def deferdefer(k, ind):  # defer blocks directly nested, no loop, no closure
    if k == 0: return [sp(ind) + "print(0)"]
    return [sp(ind) + "defer"] + deferdefer(k-1, ind+2) + [sp(ind+2) + f"print({k})"]
for name, fn in [("deferdefer", deferdefer), ("deferblk", deferblk), ("deferplain", deferplain), ("forslice", forslice), ("inferarr", inferarr), ("catchblk", catchblk), ("matchic", matchic), ("ifas", ifas), ("forpart", forpart), ("nestfor", nestfor), ("nestwhile", nestwhile), ("deferfor", deferfor), ("deferic", deferic), ("forclos", forclos)]:
    S[name] = fn
fallible = {"parmapf", "reducef"}
pre = "sub main()\n  t = String(\"a\")\n  n = t.len\n  print(n)\n  s = String(\"s\")\n"
uses = ("use std.par\n" if shape.startswith("par") else "") + ("use std.task\n" if shape.startswith("isolate") else "")
head = uses + "\n" + head if uses else head
if shape in E:
    ex = E[shape](d, E[shape])
    if shape == "tparam":
        text = head + f"obj Q\n  v: Int\n\nfun m(@) -> Int\n  @v\n\nfun gm[T](x: T) -> Int\n  {ex}\n\n" + pre + "  print(gm(Q(v: n)))\n"
    elif shape in fallible:
        text = head + f"fun go(n: Int) -> Int!\n  {ex}\n\n" + pre + "  print(go(n) catch 0)\n"
    else:
        text = head + pre + f"  print({ex})\n"
else:
    text = head + pre + "\n".join(S[shape](d, 2)) + "\n  print(t, s)\n"
open(os.path.join(out, "main.rig"), "w").write(text)
