"""patch.py: turns the 0.7.2 reviewer's gen.py and twins.py (copied here) into ones that give the projection's verdict when PROJ=1."""
s = open('gen.py').read()
s = s.replace("out = sys.argv[1]; SCALE", "import os\nPROJ = os.environ.get('PROJ') == '1'  # the r073 spec: a place reached through a read view is a read view\nout = sys.argv[1]; SCALE", 1)
s = s.replace("    if X: return '', X, '?' + X, 'PLACE'", "    if X: return '', X, '?' + X, 'VIEW' if PROJ and s in ('self', 'qpar') else 'PLACE'", 1)
s = s.replace("if p[3] == 1 and st == 'VIEW': st = 'PLACE'", "if p[3] == 1 and st == 'VIEW' and not PROJ: st = 'PLACE'", 1)
s = s.replace("elif st == 'PLACE' or p[3] == 1: mark = True", "elif st == 'PLACE' or p[3] == 1 and not PROJ: mark = True", 1)
assert s.count('PROJ') == 5, s.count('PROJ')
open('gen.py', 'w').write(s)
t = open('twins.py').read()
old = """                dec, line, use = x; mark = kind == 'own' and km == '-'
                want = 'MARK' if mark else 'OK'
                if k == 'ret' and nxt != 'none' and not mark and kind != 'plain': want = 'OWN' if kind == 'own' or nxt == 'chgt' else 'REF'"""
new = """                dec, line, use = x
                def wf(mark):
                    want = 'MARK' if mark else 'OK'
                    if k == 'ret' and nxt != 'none' and not mark and kind != 'plain': want = 'OWN' if kind == 'own' or nxt == 'chgt' else 'REF'
                    return want
                mark = kind == 'own' and km == '-'
                if PROJ: want, wtw = wf(mark and hm == '-'), wf(False)  # `v` of `for v in ?s`, and `v: ?R`, are read views, so `v.name` is one
                else: want = wtw = wf(mark)"""
assert old in t; t = t.replace(old, new)
t = t.replace("import itertools", "import itertools, os\nPROJ = os.environ.get('PROJ') == '1'", 1)
old2 = "out.append(dict(id=f'{fam}:{hm}{km}', fam=fam, mark=hm + km, want=want, line=at(h), fixes=fx, cls=kind, src=h, twin=f'{tfam}:{km}'))\n                if hm == '-': out.append(dict(id=f'{tfam}:{km}', fam=tfam, mark=km, want=want, line=at(tw), fixes=fx[:1], cls=kind, src=tw))"
assert old2 in t
t = t.replace(old2, "out.append(dict(id=f'{fam}:{hm}{km}', fam=fam, mark=hm + km, want=want, line=at(h), fixes=fx, cls=kind, src=h, twin=f'{tfam}:{km}' if not PROJ or hm == '?' or kind != 'own' else None))\n                if hm == '-': out.append(dict(id=f'{tfam}:{km}', fam=tfam, mark=km, want=wtw, line=at(tw), fixes=fx[:1], cls=kind, src=tw))")
t = t.replace('  c: (Int, Int)\n', '').replace(', c: (1, 2))', ')')  # 0.7.2 rejects a stored tuple type, which no row reads
open('twins.py', 'w').write(t)
