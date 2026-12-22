#!/usr/bin/env python3
"""The temporaries of a part that runs on some paths only: the right side of `and`, `or`, and `??`, a branch of a one-line `if`, a
`catch` handler, and each of those in every place a statement has for one.
rows(): gen.py's row shape. The verdict is from CORE: a temporary drops where its statement ends, the last made first (section 3),
wherever in the statement it was made, and its `drop` body is a last use of what it views (sentence 6).
want OWN: the `drop` body would read a value dropped, moved, or changed before it. OK: nothing the temporary views goes first, or
its type has no `drop` body, or it kept no view. Each `drop` body checks what it reads and stops the program if it is not what was put there:
the sanitizer reports what was freed, not a view of plain data whose storage has ended."""
import json, sys
HEAD = '''error E
  bad

obj T
  t: String
  n: Int

  drop(!@)
    print("drop", @n)

obj H
  vs: List[?String]

  fun keep(!@, v: ?String) -> Int keeps v
    !@vs.push(v)
    @vs.len

  fun look(!@, v: ?String) -> Int
    @vs.len + v.len

  drop(!@)
    for v in ?@vs
      print("holds", v)
      sound(v)

obj N
  vs: List[?String]

  fun keep(!@, v: ?String) -> Int keeps v
    !@vs.push(v)
    @vs.len

obj W
  v: ?String
  n: Int

  drop(!@)
    print("views", @v)
    sound(@v)

obj P
  v: ?String
  n: Int

  fun me(?@) -> ?P
    ?@

  fun same(?@) -> P
    P(v: @v, n: @n)

  fun text(?@) -> ?String
    @v

  fun sum(?@) -> Int
    panic("read what is gone") if @n != 41
    @n

obj I
  n: Int

  fun me(?@) -> ?I
    ?@

obj J
  vs: List[?I]

  fun keep(!@, v: ?I) -> Int keeps v
    !@vs.push(v)
    @vs.len

  drop(!@)
    for v in ?@vs
      panic("read what is gone") if v.n != 41

obj B
  t: String

  fun num(?@) -> I
    I(n: 41)

  fun of(?@, v: ?String) -> P from v
    P(v: v, n: 41)

  fun given(?@, p: ?P) -> ?P from p
    p

  fun own(?@) -> ?String
    ?@t

  drop(!@)
    print("drop b")

obj K
  vs: List[?P]

  fun keep(!@, v: ?P) -> Int keeps v
    !@vs.push(v)
    @vs.len

  drop(!@)
    for v in ?@vs
      whole(v)

obj Q
  p: ?P
  n: Int

  drop(!@)
    whole(@p)

sub sound(v: ?String)
  # What the family's texts share: a view of a slot that has ended reads what is there, and nothing else stops the program.
  panic("read what is gone") if v.len < 30 or not v.starts_with("a ")

sub whole(p: ?P)
  panic("read what is gone") if p.n != 41
  print("holds", p.v)

fun mk(n: Int) -> T
  T(t: String(`a text long enough for the heap {n}`), n: n)

fun mkh() -> H
  H(vs: List[?String]())

fun mkn() -> N
  N(vs: List[?String]())

fun mkw(v: ?String) -> W
  W(v: v, n: 3)

fun mkj() -> J
  J(vs: List[?I]())

fun mkb() -> B
  B(t: String("a text of its own, long enough for the heap"))

fun mkk() -> K
  K(vs: List[?P]())

fun mkp(v: ?String) -> P from v
  P(v: v, n: 41)

fun mkq(p: ?P) -> Q from p
  Q(p: p, n: 3)

fun yes(n: Int) -> Bool
  n > 0

fun opt(n: Int) -> Int?
  return none if n < 0
  n

fun res(n: Int) -> Int!
  return E.bad if n < 0
  n

fun optheld(n: Int) -> Int?
  n

fun both(a: Int, b: Int) -> Int
  a * 100 + b

fun eat(t: T) -> Int
  t.n

fun optt(n: Int) -> T?
  return none if n < 0
  mk(n)

fun change(t: !T) -> Int
  t.t = String("a newer text, long enough for the heap")
  t.n

'''
# What only a handler that reads its error needs: an error with a field, which a pack of programs cannot hold (views.py runs those alone).
TOLD = '''error Told
  told(why: String)

fun tell(e: ?Told) -> Int
  match e
    .told(why) => why.len

fun rest(n: Int) -> Int!Told
  return Told.told(why: String(`a reason long enough for the heap {n}`)) if n < 0
  n

'''
# What the part makes, an `Int`: (text, whether it holds a view of `x`, whether that is bad by itself).
MAKE = {
 'two': ('!mkh().keep(?mk(1).t)', False, True),        # the holder is made first, so dropped last
 'twonodrop': ('!mkn().keep(?mk(1).t)', False, False),
 'twolook': ('!mkh().look(?mk(1).t)', False, False),
 'after': ('mkw(?mk(1).t).n', False, False),           # the holder is made last, so dropped first
 'deep': ('mkw(?mkw(?mk(1).t).v).n', False, False),
 'pick': ('(!mkh() if yes(k) else !mkh()).keep(?mk(1).t)', False, True),
 'plain': ('!mkk().keep(?mkp("p"))', False, True),       # what it views has nothing to drop, and its slot ends all the same
 'joined': ('mkw(?(optt(m) ?? mk(1)).t).n', False, False), # one of two made values, dropped after the holder
 'joinedold': ('!mkh().keep(?(optt(m) ?? mk(1)).t)', False, True),
 'plainlast': ('mkq(?mkp("p")).n', False, False),        # the same, viewed by one made last
 'plainold': ('!mkk().keep(?z)', False, False),         # and one of a name, which lives on
 # A method of what a method gives: `mkb()` and `mkb().of(..)` start at the same character, and are two temporaries.
 'chain': ('mkb().of(?x.t).sum()', False, False),
 'chaintwice': ('mkb().of(?x.t).same().sum()', False, False),
 'chainview': ('mkb().given(?z).sum()', False, False),    # a view, given on: nothing holds it
 'chainname': ('!mkk().keep(mkb().given(?z).me())', False, False),
 'chainheld': ('!mkj().keep(mkb().num().me())', False, True),
 'chainown': ('!mkh().keep(mkb().own())', False, True),
 'chainx': ('!mkh().keep(mkb().of(?x.t).text())', True, False),
 'x': ('!mkh().keep(?x.t)', True, False),
 'xpick': ('(!mkh() if yes(k) else !mkh()).keep(?x.t)', True, False),
 'xmade': ('mkw(?x.t).n', True, False),
 'xnodrop': ('!mkn().keep(?x.t)', False, False),
 'xlook': ('!mkh().look(?x.t)', False, False),
}
# The part, as a part of an `Int`: `E` is what it makes. The names `k` (2) and `m` (-1) say which side runs: the one with `E`.
PART = {
 'and': '(1 if yes(k) and E > 0 else 0)', 'or': '(1 if yes(m) or E > 0 else 0)', 'andand': '(1 if yes(k) and yes(k) and E > 0 else 0)',
 'andor': '(1 if yes(k) and (yes(m) or E > 0) else 0)', 'none': '(opt(m) ?? E)', 'then': '(E if yes(k) else 0)', 'else': '(0 if yes(m) else E)',
 'thenthen': '((E if yes(k) else 0) if yes(k) else 1)', 'elsenone': '(0 if yes(m) else opt(m) ?? E)', 'catch': '(res(m) catch E)',
 'catchif': '(res(m) catch (E if yes(k) else 0))', 'ifcatch': '((res(m) catch E) if yes(k) else 0)', 'asthen': '(E + v if opt(k) as v else 0)',
 'aselse': '(v if opt(m) as v else E)', 'askand': '(1 if opt(k) as v and E > v - 9 else 0)', 'catchas': '(rest(m) catch |err| E + tell(?err) - tell(?err))', 'asas': '((E + w if opt(k) as w else 0) + v if opt(k) as v else 0)', 'askheld': '(v if optheld(E) as v else 0)',
 'skipped': '(E if yes(m) else 0)', 'always': 'E',
}
# Those whose part is the condition of an `if`: a header, a statement of its own, so what it makes drops before anything later runs.
HEADER = {'and', 'or', 'andand', 'andor', 'askand', 'askheld'}
# A part that binds an owner, whose scope ends with the part: `V` is what the part makes of it.
OWNER = {'asown': '(V if optt(k) as v else 0)', 'asowntwo': '(V + n if optt(k) as v and opt(k) as n else 0)', 'elseown': '(0 if yes(m) else (V if optt(k) as v else 0))', 'andown': '(1 if yes(k) and (V if optt(k) as v else 0) > 0 else 0)'}
VIEWER = {'keep': ('!mkh().keep(?v.t)', True), 'made': ('mkw(?v.t).n', True), 'nodrop': ('!mkn().keep(?v.t)', False), 'look': ('!mkh().look(?v.t)', False)}
# The same parts, of a `Bool` that is no header's.
BOOL = {'band': '(yes(k) and E > 0)', 'bor': '(yes(m) or E > 0)', 'bandor': '(yes(k) and (yes(m) or E > 0))', 'bnot': '(not (yes(k) and E > 0))', 'bthen': '((yes(k) and E > 0) if yes(k) else false)'}
# What runs later in the statement, after the part: nothing, or a change of `x`, an `Int`.
LATER = {'-': '0', 'move': 'eat(<x)', 'change': 'change(!x)', 'read': 'x.n', 'other': 'eat(mk(5))'}
# The statement: `P` is `both(part, later)`, an `Int`.
STMT = {
 'print': 'print(P)', 'set': 'r = P\nprint(r)', 'if': 'if P > 0\n  print("in")', 'while': 'c = 0\nwhile c < 1 and P > 0\n  c += 1', 'for': 'for i in 0..P - P + 1\n  print(i)',
 'match': 'match P\n  0 => print("zero")\n  _ => print("more")', 'guard': 'match k\n  2 if P > 0 => print("two")\n  _ => print("more")', 'arm': 'match k\n  2 => print(P)\n  _ => print("more")',
 'text': 'print(`n {P}`)', 'return': 'return P', 'last': 'P', 'returnif': 'return 5 if P > 0', 'fail': 'print(res(P)!)', 'more': 'r = 1\nr += P\nprint(r)',
 'loop': 'for i in 0..2\n  print(i, P)', 'closure': 'g = |+k, +m, ?x| P\nprint(g())', 'spawn': 't = both(P, 1)&\nprint(>t)', 'defer': 'defer print(P)\nprint("first")', 'elem': 'xs = [1, 2]\nxs[P - P] = P\nprint(xs[0])',
}
# A block that is a value, with a `?` or a `+` on each value it may give (SPEC "Block expressions"): the part is in one of them.
SEEN = 'fun seen(n: Int, v: ?String) -> ?String from v\n  print("seen", n)\n  v\n\n'
# A `+` block's value is written as a view where it is one: a bare `y.t` beside a `?String` is one only by the read-view projection.
for name, sigil, own in (('v', '?', 'y.t'), ('c', '+', '?y.t')):
    STMT[name + 'if'] = f'y = mk(8)\nr = {sigil}if yes(k)\n  seen(P, ?y.t)\nelse\n  {own}\nprint(r)'
    STMT[name + 'match'] = f'y = mk(8)\nr = {sigil}match k\n  2 => seen(P, ?y.t)\n  _ => {own}\nprint(r)'
    STMT[name + 'loop'] = f'y = mk(8)\nr = {sigil}loop\n  break seen(P, ?y.t)\nprint(r)'
def ind(s, n=1): return ''.join('  ' * n + l + '\n' for l in s.split('\n') if l)
def program(st, sn):
    if '?z' in st: st = 'z = mkp("p")\n' + st.replace('?x|', '?x, ?z|')
    return HEAD + (TOLD if 'rest(' in st else '') + (SEEN if 'seen(' in st else '') + 'fun bit(b: Bool) -> Int\n  return 1 if b\n  0\n\n' + f'fun go(k: Int, m: Int) -> Int!\n  x = mk(7)\n' + ind(st) + ('' if sn in ('return', 'last') else '  9\n') + '\nsub main()\n  print(go(2, -1) catch -5)\n'
def rows():
    r = []
    for mn, (e, views, bad) in MAKE.items():
        for pn, part in {**PART, **BOOL}.items():
            for ln, later in LATER.items():
                for sn, st in STMT.items():
                    # Every part in one statement, and every statement with a few parts.
                    if sn != 'print' and pn not in ('then', 'none', 'band', 'catch', 'always'): continue
                    if ln != '-' and mn not in ('two', 'chain', 'chainx', 'x', 'xpick', 'xmade', 'xnodrop', 'xlook'): continue
                    # What moves `x` runs once, in no guard and no `defer`, and a closure takes `x` as a view: it neither moves nor changes it.
                    if ln == 'move' and (sn in ('while', 'loop', 'guard', 'defer') or st.count('P') > 1): continue
                    if sn == 'closure' and (ln in ('move', 'change') or mn == 'deep'): continue
                    # Both sides of a one-line `if` given as a write view hold what is kept in either (a known limit): only what must be
                    # rejected is asked of them.
                    if mn == 'xpick' and not (views and ln in ('move', 'change') and pn not in HEADER) and pn != 'catch': continue
                    b = part.replace('E', e)
                    p = f'both({b}, {later})' if pn not in BOOL else f'both(bit({b}), {later})'
                    gone = ln in ('move', 'change') and pn not in HEADER
                    own = bad or (views and gone)
                    src = program(st.replace('P', p), sn)
                    fam = f'maybe:{mn}:{pn}:{ln}:{sn}'
                    r.append(dict(id=f'{fam}:-', fam=fam, mark='-', want='OWN' if own else 'OK', line=None, fixes=[], cls='maybe', src=src))
    for pn, part in OWNER.items():
        for vn, (e, bad) in VIEWER.items():
            for sn in ('print', 'set', 'if', 'while', 'return', 'text', 'loop', 'arm', 'fail', 'vif', 'cmatch', 'vloop'):
                src = program(STMT[sn].replace('P', f"both({part.replace('V', e)}, 0)"), sn)
                fam = f'maybe:{vn}:{pn}:-:{sn}'
                r.append(dict(id=f'{fam}:-', fam=fam, mark='-', want='OWN' if bad else 'OK', line=None, fixes=[], cls='maybe', src=src))
    return r
if __name__ == '__main__':
    R = rows()
    with open(sys.argv[1], 'w') as f:
        for x in R: f.write(json.dumps(x) + '\n')
    print(len(R))
