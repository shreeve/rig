#!/usr/bin/env python3
"""Generate nested-closure probes: gen.py SHAPE DEPTH OUTDIR -> OUTDIR/main.rig"""
import sys, os
shape, d, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
os.makedirs(out, exist_ok=True)
head = '''fun oi(n: Int) -> Int?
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

'''
def fb(k):    # closure in each ?? fallback, called at once (lm12)
    if k == 0: return "1"
    return f"oi(n) ?? (|+n, a{k}: Int| oi(a{k}) ?? ({fb(k-1)}))(n)"
def fbonly(k):  # nested ?? with no closure (control)
    if k == 0: return "1"
    return f"oi(n) ?? (oi({k}) ?? ({fbonly(k-1)}))"
def iic(k):   # immediately called closures, nested, no ??
    if k == 0: return "1"
    return f"(|+n, a{k}: Int| a{k} + {iic(k-1)})(n)"
def argp(k, o="n"):  # closure as argument to a plain (non-generic) function
    if k == 0: return f"{o} + 1"
    return f"apply(|b{k}| {argp(k-1, f'b{k}')}, {o})"
def argg(k, o="n"):  # closure as argument to a generic function
    if k == 0: return f"{o} + 1"
    return f"ap(|b{k}| {argg(k-1, f'b{k}')}, {o})"
def idg(k):   # nested generic calls, no closure (control)
    if k == 0: return "n"
    return f"id({idg(k-1)})"
def chain(k): # closure in a std chain (map), nested
    if k == 0: return "1"
    return f"[1, 2].map(|x{k}| x{k} + {chain(k-1)}).sum()"
def reduce(k):  # closure as reduce's function, nested
    if k == 0: return "1"
    return f"[1, 2].reduce(0, |a{k}, x{k}| a{k} + x{k} + {reduce(k-1)})"
def failc(k):   # closure whose body may fail (`!`) in a std form: checked plain, then failing
    if k == 0: return "1"
    return f"[1, 2].map(|x{k}| x{k} + {failc(k-1)}).sum()"
def argg2(k, o="n"):  # generic call with two closure arguments, each nested
    if k == 0: return f"{o} + 1"
    return f"ap2(|b{k}| {argg2(k-1, f'b{k}')}, |c{k}| c{k}, {o})"
def fbg(k):   # closure in a ?? fallback, passed to a generic call
    if k == 0: return "1"
    return f"oi(n) ?? ap(|+n, a{k}| oi(a{k}) ?? ({fbg(k-1)}), n)"
def ownedg(k, o="n"):  # owned closure *|x| passed to a generic owned-fn parameter
    if k == 0: return f"{o} + 1"
    return f"apo(*|b{k}| {ownedg(k-1, f'b{k}')}, {o})"
body = {
 "fb":     lambda: f"  print({fb(d)})",
 "fbonly": lambda: f"  print({fbonly(d)})",
 "iic":    lambda: f"  print({iic(d)})",
 "argp":   lambda: f"  print({argp(d)})",
 "argg":   lambda: f"  print({argg(d)})",
 "idg":    lambda: f"  print({idg(d)})",
 "chain":  lambda: f"  print(n + {chain(d)})",
 "reduce": lambda: f"  print(n + {reduce(d)})",
 "failc":  lambda: f"  print(n + {failc(d)})",
 "argg2":  lambda: f"  print({argg2(d)})",
 "fbg":    lambda: f"  print({fbg(d)})",
 "ownedg": lambda: f"  print({ownedg(d)})",
}[shape]()
open(os.path.join(out, "main.rig"), "w").write(head + "sub main()\n  t = String(\"a\")\n  n = t.len\n" + body + "\n")
