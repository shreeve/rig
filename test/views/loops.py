#!/usr/bin/env python3
"""The loop family of the generated ownership tests: `for` (and one-pass headers) over a part or a slice of a held view, where the body changes the owner, or something else.
rows(): gen.py's row shape. The verdict is from CORE: a loop reads its source on every pass, so what the source views stays as it is until the loop ends.
want OWN: the body changes what the loop reads. OK: it changes something else, or reads only, or re-points the view the
header read (`point`: the loop read its source once, so it goes on with the old one; the new source holds other values,
which the program must not print, `absent`). LEN: safe by the paths, though today's rules may reject (a view is of the
whole value its `?` names)."""
import json, sys
E = {'Int': ('4', '9', 'i'), 'String': ('mk()', 'mk()', 's'), 'P': ('mkp()', 'mkp()', 'p')}
# What a `point` body's new source holds: values no other list has, and the text of them the program must not print.
Z = {'Int': ('100', '100'), 'String': ('String("zeta eta", " theta iota kappa")', 'zeta'), 'P': ('P(name: String("zeta eta", " theta iota kappa"), n: 8)', 'zeta')}
MKZ = '''fun mkz() -> List[T]
  l = List[T]()
  for _ in 0..5
    !l.push(W)
  <l

'''
HEAD = '''obj P
  name: String
  n: Int

fun mk() -> String
  String("alpha beta", " gamma delta epsilon")

fun mkp() -> P
  P(name: mk(), n: 7)

fun mkl() -> List[T]
  l = List[T]()
  for _ in 0..5
    !l.push(V)
  <l

obj B
  l: List[T]
  m: List[T]
  n: Int

obj VB
  l: ?List[T]
  s: []T

fun mkb() -> B
  B(l: mkl(), m: mkl(), n: 1)

fun pass(x: ?List[T]) -> ?List[T]
  x

fun sl(x: ?List[T]) -> []T
  ?x[0..]

sub re(x: !List[T])
  x = mkl()

sub show(x: ?T)
  print(SHOW)

'''
# source -> (setup, header expression, owner's change, the view's name)
S = {
 'name': ('o = mkl()\nvw = ?o', 'vw', 'o', 'vw', '?o'), 'field': ('b = mkb()\nvw = ?b', 'vw.l', 'b.l', 'vw', '?b'), 'fview': ('b = mkb()\nvw = ?b.l', 'vw', 'b.l', 'vw', '?b.l'),
 'vfield': ('o = mkl()\nh = VB(l: ?o, s: ?o[0..])', 'h.l', 'o', None, None), 'sfield': ('o = mkl()\nh = VB(l: ?o, s: ?o[0..])', 'h.s', 'o', None, None),
 'vvfield': ('o = mkl()\nh = VB(l: ?o, s: ?o[0..])\nvh = ?h', 'vh.l', 'o', None, None), 'vsfield': ('o = mkl()\nh = VB(l: ?o, s: ?o[0..])\nvh = ?h', 'vh.s', 'o', None, None),
 'slice': ('o = mkl()\nvw = ?o[0..]', 'vw', 'o', 'vw', '?o[0..]'), 'pass': ('o = mkl()\nvw = ?o', 'pass(vw)', 'o', None, None), 'sl': ('o = mkl()\nvw = ?o', 'sl(vw)', 'o', None, None),
 'own': ('o = mkl()', 'o', 'o', None, None), 'ofield': ('b = mkb()', 'b.l', 'b.l', None, None), 'elem': ('g = List[List[T]]()\n!g.push(mkl())\nvw = ?g', 'vw[0]', 'g[0]', 'vw', '?g'), 'held': ('o = mkl()\nvw = !o', 'vw', 'vw', None, None),
}
CUT = {'-': '', 's0': '[0..]', 's1': '[1..3]', 'ss': '[0..][1..]'}
BODY = {  # name -> (text with O = the owner's place, want)
 'set': ('O = mkl()', 'OWN'), 'call': ('re(!O)', 'OWN'), 'clear': ('!O.clear()\n!O.push(V)', 'OWN'), 'push': ('!O.push(V)', 'OWN'), 'if': ('if c > 2\n  re(!O)', 'OWN'), 'els': ('!O[0] = V', None),
 'deep': ('for _ in 0..1\n  re(!O)', 'OWN'), 'clos': ('f = |!O| re(!O)\nf()', None), 'defer': ('defer re(!O)\nc += 1', 'OWN'), 'cont': ('if c == 1\n  re(!O)\n  continue', 'OWN'),
 'brk': ('if c == 1\n  re(!O)\n  break', 'BRK'), 'ret': ('if c == 1\n  re(!O)\n  return', 'BRK'), 'none': ('c += 1', 'OK'), 'oth': ('re(!z)', 'OK'), 'othv': ('z = mkl()\nprint(z.len)', 'OK'), 'n': ('b.n += 1', 'SIB'), 'm': ('re(!b.m)', 'SIB'), 'point': ('NAME = NEWV', 'POINT'), 'after': ('c += 1', 'OK')}
def ind(s, n=1): return ''.join('  ' * n + l + '\n' for l in s.split('\n') if l)
def rows():
    r = []
    for t, (v, _, tn) in E.items():
        h = HEAD.replace('[T]', f'[{t}]').replace('[]T', '[]' + t).replace('?T', '?' + t).replace('V)', v + ')').replace('SHOW', 'x.name' if t == 'P' else 'x')
        for s, (setup, e, own, name, newv) in S.items():
            for cn, cut in CUT.items():
                for q in ('', '?'):
                    for bd, (b, want) in BODY.items():
                        for vn in ('x', '_', 'i, x'):
                            if vn != 'x' and bd not in ('set', 'if', 'none'): continue
                            if want is None: continue
                            if want == 'SIB' and not own.startswith('b.'): continue
                            if want == 'POINT':
                                if not name: continue
                                src2 = newv.replace('?b', '?b2').replace('?o', '?z').replace('?g', '?g2')
                                b = f'{name} = {src2}'
                            b2 = b.replace('O', own) if bd != 'point' else b; b2 = b2.replace('V)', v + ')')
                            if s == 'held': b2 = b2.replace('!vw', '!vw')
                            for ord_ in ('use', 'chg'):
                                use = 'show(?x)' if t != 'Int' else 'show(x)'
                                use = {'x': use, '_': 'c += 1', 'i, x': f'print(i)\n{use}'}[vn]
                                if ord_ == 'chg' and (vn == '_' or bd in ('none', 'after')): continue
                                w = want
                                pt = bd == 'point'
                                pre = setup.replace('[T]', f'[{t}]') + ('\nz = mkz()' if pt else '\nz = mkl()') + '\nc = 0' + ('\nb2 = B(l: mkz(), m: mkz(), n: 2)' if pt and '?b2' in b else '') + (f'\ng2 = List[List[{t}]]()\n!g2.push(mkz())' if pt and '?g2' in b else '')
                                after = f'\nre(!{own})\n' if bd == 'after' else '\n'
                                # What the body reads after its change is its own matter: with `chg` first, an element that views the owner is read after it.
                                body = f'{use}\n{b2}' if ord_ == 'use' else f'{b2}\n{use}'
                                m = 'sub main()\n' + ind(pre) + f'  for {vn} in {q}{e}{cut}\n' + ind('c += 1\n' + body, 2) + ind(after + '\nprint(c, z.len)')
                                fam = f'loop:{t}:{s}:{cn}:{bd}:{vn.replace(", ", "")}:{ord_}'
                                hz = h + MKZ.replace('[T]', f'[{t}]').replace('W)', Z[t][0] + ')') if pt else h
                                r.append(dict(id=f'{fam}:{q or "-"}', fam=fam, mark=(q or '-'), want={'SIB': 'LEN', 'BRK': 'LEN', 'POINT': 'OK'}.get(w, w), line=None, fixes=[], cls='loop', src=hz + m, **({'absent': Z[t][1]} if pt else {})))
    return r
if __name__ == '__main__':
    R = rows()
    with open(sys.argv[1], 'w') as f:
        for x in R: f.write(json.dumps(x) + '\n')
    print(len(R))
