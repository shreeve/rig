"""Parts of a header's name, in every placement, each with a twin: the same body in a function that takes the name as `v: ?R`.
A part is an owned place, an existing view, or plain data; the header-names rule gives the two the same verdict, and test/views/views.py reports one that differs (class 9).
rows(): gen.py's row shape; a `part.*` row names its twin, a `parm.*` row, in `twin`."""
import itertools
R = '''obj P
  name: String
  n: Int

obj R
  name: String
  q: P
  xs: List[String]
  hv: ?String
  n: Int

obj H_text
  hv: ?String

obj H_int
  hv: ?Int

enum ER
  has(r: R)
  no

fun mk() -> String
  String("alpha beta", " gamma delta epsilon")

fun tail(t: ?String) -> ?String
  ?t[1..]

fun mkr(t: ?String) -> R
  x = List[String]()
  !x.push(mk())
  R(name: mk(), q: P(name: mk(), n: 4), xs: <x, hv: t, n: 5)

fun mkrs(t: ?String) -> List[R]
  x = List[R]()
  !x.push(mkr(t))
  !x.push(mkr(t))
  <x

fun mkor(t: ?String) -> R?
  mkr(t)

fun mkm(t: ?String) -> Map[Int, R]
  x = Map[Int, R]()
  !x.put(1, mkr(t))
  <x

sub clr(t: !String)
  t = String("gone gone gone gone gone gone gone")

sub stash(l: !List[?String], v: ?String) keeps v
  !l.push(v)

fun work(v: ?String) -> Int
  v.len

fun worki(v: Int) -> Int
  v

fun yes() -> Bool
  mk().len > 2

'''
# part: (text, marked, kind)
PARTS = {'own': ('v.name', '?v.name', 'own'), 'osl': ('v.name[1..]', '?v.name[1..]', 'own'), 'ocl': ('tail(v.name)', 'tail(?v.name)', 'own'), 'otr': ('v.name.trim()', '?v.name.trim()', 'own'), 'deep': ('v.q.name', '?v.q.name', 'own'),
         'item': ('v.xs[0]', '?v.xs[0]', 'own'), 'view': ('v.hv', '?v.hv', 'view'), 'vsl': ('v.hv[1..]', '?v.hv[1..]', 'view'), 'vcl': ('tail(v.hv)', 'tail(?v.hv)', 'view'), 'vtr': ('v.hv.trim()', '?v.hv.trim()', 'view'),
         'int': ('v.n', '?v.n', 'plain'), 'dint': ('v.q.n', '?v.q.n', 'plain')}
E = '  _ => print("other")\n'
HEAD = {'for': ('mkrs', 'for v in S\n  BODY\n'), 'fori': ('mkrs', 'for i, v in S\n  print(i)\n  BODY\n'), 'find': ('mkrs', 'if S.find(|q| q.n > 2) as v\n  BODY\n'), 'arr': ('mkrs', 'match S\n  [v, ..] =>\n    BODY\n' + E), 'last': ('mkrs', 'match S\n  [_, v] =>\n    BODY\n' + E),
        'if': ('mkor', 'if S as v\n  BODY\n'), 'while': ('mkor', 'while S as v\n  BODY\n  break\n'), 'pay': ('mke', 'match S\n  .has(v) =>\n    BODY\n' + E), 'mat': ('mke', 'if S matches .has(v)\n  BODY\n'), 'vals': ('mkm', 'for v in S.values()\n  BODY\n'), 'get': ('mkm', 'if S.get(1) as v\n  BODY\n'),
        'sli': ('mkrs', 'for v in S[0..]\n  BODY\n'), 'rev': ('mkrs', 'for v in S.reverse()\n  BODY\n')}
TYP = {'mkrs': 'List[R]', 'mkor': '(R?)', 'mke': 'ER', 'mkm': 'Map[Int, R]'}
ind = lambda s, n: ''.join('  ' * n + l + '\n' for l in s.split('\n') if l)
def put(t, b):
    import re
    m = re.search(r'^( *)BODY\n', t, re.M); return t[:m.start()] + ind(b, len(m[1]) // 2) + t[m.end():]
def keep(k, e, plain, q):
    """(declaration, the keep's line, the use) of a keep of e"""
    T, d, pre = ('?String', '"none"', '') if not plain else ('?Int', '?zero', 'zero = 0\n') if q else ('Int', '0', '')
    if k == 'new': return pre, f'k = {e}', 'print(k)\n'
    if k == 'asg': return pre + f'k: {T} = {d}\n', f'k = {e}', 'print(k)\n'
    if k == 'psh': return f'l = List[{T}]()\n', f'!l.push({e})', 'for z in l\n  print(z)\n'
    if k == 'opt': return f'k: ({T})? = none\n', f'k = {e}', 'if k as z\n  print(z)\n'
    if k == 'fld' and (q or not plain): H = 'H_int' if plain else 'H_text'; return pre + f'h = {H}(hv: {d})\n', f'h.hv = {e}', 'print(h.hv)\n'
    if k == 'ctr' and (q or not plain): H = 'H_int' if plain else 'H_text'; return pre + f'h = {H}(hv: {d})\n', f'h = {H}(hv: {e})', 'print(h.hv)\n'
    if k == 'stf' and not plain: return 'l = List[?String]()\n', f'stash(!l, {e})', 'for z in l\n  print(z)\n'
    if k == 'tsk' and not (plain and q): return '', f'j = work{"i" if plain else ""}({e})&', 'print(>j)\n'
    if k == 'ret' and not (plain and q): return T, f'return {e}', d
def rows():
    out = []
    MKE = 'fun mke(t: ?String) -> ER\n  ER.has(r: mkr(t))\n\n'
    for (hn, (mk, text)), (pn, (b, q, kind)), k in itertools.product(HEAD.items(), PARTS.items(), ('new', 'asg', 'fld', 'ctr', 'psh', 'stf', 'opt', 'tsk', 'ret')):
        for nxt in ('none', 'chgo', 'chgt') if k == 'ret' else ('none',):
            for hm, km in itertools.product('-?', '-?'):
                e = q if km == '?' else b; x = keep(k, e, kind == 'plain', km == '?')
                if not x: continue
                # An owned part of a name a bare header binds over a local owner is for use; over a read view (the
                # twin's `v: ?R`, or `ret`'s `s: ?…`) it is a read view (the projection, CORE §2).
                dec, line, use = x; mark = kind == 'own' and km == '-' and hm == '-' and k != 'ret'
                def wf(mark):
                    want = 'MARK' if mark else 'OK'
                    if k == 'ret' and nxt != 'none' and not mark and kind != 'plain': want = 'OWN' if kind == 'own' or nxt == 'chgt' else 'REF'
                    return want
                want, wtw = wf(mark), wf(False)
                # A `return` leaves the loop, so `while`'s `break` after it would be unreachable code (gen.py drops it too).
                ht = text.replace('  BODY\n  break\n', '  BODY\n') if k == 'ret' else text
                hd = lambda s: ht.replace('S', ('?' if hm == '?' else '') + s, 1)
                act = {'none': '', 'chgo': f's = {mk}(?t)\n', 'chgt': 'clr(!t)\n'}[nxt]; pre = R + (MKE if mk == 'mke' else '')
                if k == 'ret':
                    T, d = dec, use; d = {'"none"': '"none"', '0': '0'}[d]
                    h = pre + f'fun f(s: ?{TYP[mk]}) -> {T}\n' + ind(put(hd('s'), line), 1) + f'  {d}\n\nsub main()\n  t = mk()\n  s = {mk}(?t)\n  r = f(?s)\n' + ind(act, 1) + '  print(r)\n'
                    tw = pre + f'fun g(v: ?R) -> {T}\n  {line}\n\nsub main()\n  t = mk()\n  s = mkr(?t)\n  r = g(?s)\n' + ind(act.replace(mk, 'mkr'), 1) + '  print(r)\n'
                else:
                    inner = line + '\n' + (use if k in ('new', 'tsk') else '')
                    h = pre + f'sub main()\n  t = mk()\n  s = {mk}(?t)\n' + ind(dec + put(hd('s'), inner) + ('' if k in ('new', 'tsk') else use), 1)
                    tw = pre + 'sub g(v: ?R)\n' + ind(dec + line + '\n' + use, 1) + f'\nsub main()\n  t = mk()\n  s = {mk}(?t)\n' + ind(put(text.replace('S', '?s', 1), 'g(v)\n'), 1)
                at = lambda s: next(i for i, l in enumerate(s.split('\n'), 1) if l.strip() == line)
                fam = f'part.{hn}:own:{pn}:{k}:{nxt}'; tfam = f'parm.{hn}:own:{pn}:{k}:{nxt}'; fx = [q, '?s']
                out.append(dict(id=f'{fam}:{hm}{km}', fam=fam, mark=hm + km, want=want, line=at(h), fixes=fx, cls=kind, src=h, twin=f'{tfam}:{km}'))
                if hm == '-': out.append(dict(id=f'{tfam}:{km}', fam=tfam, mark=km, want=wtw, line=at(tw), fixes=fx[:1], cls=kind, src=tw))
    return out
