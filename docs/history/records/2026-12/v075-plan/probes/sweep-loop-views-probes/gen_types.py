# Generates one probe per element type T: array, List, slice loops, recursive, called, through a function value.
import sys
types = {
 "Int":   ("Int", "[10, 11, 12]", "List([10, 11, 12])", "{v}"),
 "Small": ("Small", "[Small(a: 10), Small(a: 11), Small(a: 12)]", "List([Small(a: 10), Small(a: 11), Small(a: 12)])", "{v}.a"),
 "Large": ("Large", "[mkL(10), mkL(11), mkL(12)]", "List([mkL(10), mkL(11), mkL(12)])", "{v}.a, {v}.h"),
 "Arr4":  ("A4", "[[10, 1, 2, 3], [11, 1, 2, 4], [12, 1, 2, 5]]", "List([[10, 1, 2, 3], [11, 1, 2, 4], [12, 1, 2, 5]])", "{v}[0], {v}[3]"),
 "ViewObj": ("VO", "[VO(s: ?t0, n: 10), VO(s: ?t1, n: 11), VO(s: ?t2, n: 12)]", "List([VO(s: ?t0, n: 10), VO(s: ?t1, n: 11), VO(s: ?t2, n: 12)])", "{v}.s, {v}.n"),
 "OptInt": ("Int?", "[ox(10), ox(11), ox(12)]", "List([ox(10), ox(11), ox(12)])", "{v} ?? -1"),
 "OptLarge": ("Large?", "[ol(10), ol(11), ol(12)]", "List([ol(10), ol(11), ol(12)])", "({v} ?? mkL(-1)).h"),
 "Mask": ("Simd[Bool, 32]", "[mk(10), mk(11), mk(12)]", "List([mk(10), mk(11), mk(12)])", "{v}.bits()"),
 "ApiView": ("SV", "[?q0, ?q1, ?q2]", "List([?q0, ?q1, ?q2])", "{v}.area()"),
 "StrView": ("?String", "[?t0, ?t1, ?t2]", "List([?t0, ?t1, ?t2])", "{v}"),
}
prelude = '''obj Small
  a: Int

obj Large
  a: Int
  b: Int
  c: Int
  d: Int
  e: Int
  f: Int
  g: Int
  h: Int

type A4 = [4]Int
type SV = ?{Shape}

obj VO
  s: ?String
  n: Int

api Shape
  fun area(?@) -> Float

obj Sq: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

fun mkL(n: Int) -> Large
  Large(a: n, b: n, c: n, d: n, e: n, f: n, g: n, h: n + 100)

fun ox(n: Int) -> Int?
  n

fun ol(n: Int) -> Large?
  mkL(n)

fun mk(n: Int) -> Simd[Bool, 32]
  w = Simd[Int, 32].splat(n)
  w == 11

# Loops over a view of an array; returns slot 1, recursing d times first.
called fun la[T: Copy](xs: ?[3]T, d: Int) -> ?T
  if d > 0
    return la(xs, d - 1)
  n = 0
  for x in xs
    if n == 1
      return ?x
    n += 1
  ?xs[0]

called fun ll[T: Copy](xs: ?List[T], d: Int) -> ?T
  if d > 0
    return ll(xs, d - 1)
  n = 0
  for x in xs
    if n == 1
      return ?x
    n += 1
  ?xs[0]

called fun ls[T: Copy](xs: ?[3]T, d: Int) -> ?T
  if d > 0
    return ls(xs, d - 1)
  n = 0
  for x in ?xs[..]
    if n == 1
      return ?x
    n += 1
  ?xs[0]

called fun lsp[T: Copy](xs: []T, d: Int) -> ?T
  if d > 0
    return lsp(xs, d - 1)
  n = 0
  for x in xs
    if n == 1
      return ?x
    n += 1
  ?xs[0]

called fun ix[T: Copy](xs: ?[3]T) -> ?T
  ?xs[1]

called fun clobber(n: Int) -> Int
  buf = [n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n, n]
  s = 0
  for v in buf
    s += v
  s + (clobber(n - 1) if n > 0 else 0)
'''
for name, (T, arr, lst, show) in types.items():
    body = prelude + f'''
sub main()
  t0 = String("s10")
  t1 = String("s11")
  t2 = String("s12")
  q0 = Sq(side: 10.0)
  q1 = Sq(side: 11.0)
  q2 = Sq(side: 12.0)
  a: [3]{T} = {arr}
  l = List[{T}]()
  !l.push(a[0])
  !l.push(a[1])
  !l.push(a[2])
  va = la(?a, 3)
  vl = ll(?l, 3)
  vs = ls(?a, 3)
  vp = lsp(?a[..], 3)
  vi = ix(?a)
  k = clobber(20)
  print("{name}", k)
  print({show.format(v="va")})
  print({show.format(v="vl")})
  print({show.format(v="vs")})
  print({show.format(v="vp")})
  print({show.format(v="vi")})
  print(q0.side + q1.side + q2.side, t0, t1, t2)
'''
    open(f"t_{name}.rig", "w").write(body)
