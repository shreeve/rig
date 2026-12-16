"""PROJ=1 wants for test/views (the r073 proj-review patch, plus 81ca860fb's clarification-1 line)."""
s = open('gen.py').read()
s = s.replace("import itertools, json, random, re, sys", "import itertools, json, random, re, sys, os\nPROJ = os.environ.get('PROJ') == '1'", 1)
s = s.replace("    if X: return '', X, '?' + X, 'PLACE'", "    if X: return '', X, '?' + X, 'VIEW' if PROJ and s in ('self', 'qpar') else 'PLACE'", 1)
s = s.replace("if p[3] == 1 and st == 'VIEW': st = 'PLACE'", "if p[3] == 1 and st == 'VIEW' and not PROJ: st = 'PLACE'", 1)
s = s.replace("elif st == 'PLACE' or p[3] == 1: mark = True", "elif st == 'PLACE' or p[3] == 1 and not PROJ: mark = True", 1)
s = s.replace("    elif levels[0][0] in ('mx', 'pn') and src in VWS: st = 'PLACE'", "    elif levels[0][0] in ('mx', 'pn') and src in VWS and not PROJ: st = 'PLACE'", 1)
assert s.count('PROJ') == 6, s.count('PROJ')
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
                if PROJ: want, wtw = wf(mark and hm == '-'), wf(False)
                else: want = wtw = wf(mark)"""
assert old in t; t = t.replace(old, new)
t = t.replace("import itertools", "import itertools, os\nPROJ = os.environ.get('PROJ') == '1'", 1)
old2 = "if hm == '-': out.append(dict(id=f'{tfam}:{km}', fam=tfam, mark=km, want=want,"
assert old2 in t; t = t.replace(old2, "if hm == '-': out.append(dict(id=f'{tfam}:{km}', fam=tfam, mark=km, want=wtw,")
open('twins.py', 'w').write(t)
