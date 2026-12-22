#!/usr/bin/env python3
"""runcmp.py CORPUS RUNPREFIX: run.py results: failures and pairs that differ"""
import sys, json, glob
R = {}
for l in open(sys.argv[1]): r = json.loads(l); R[r['id']] = r
V = {}
for f in glob.glob(sys.argv[2] + '.[0-9]*'):
    if f.endswith('.tmp'): continue
    for l in open(f): i, v = json.loads(l); V[i] = v
print('rows', len(V))
bad = [(i, m, v) for i, d in V.items() for m, v in d.items() if v[0] != 0]
miss = [i for i, d in V.items() if set(d) != {'debug', 'rel'}]
print('failed (any mode exit!=0/BUILD/ZIG/TIMEOUT):', len(bad), ' missing a mode:', len(miss))
for i, m, v in bad[:200]: print('  FAIL', i, m, v[0], (v[2] or '')[:200].replace('\n', ' | '))
n = dif = 0
for i, d in V.items():
    t = R[i].get('twin')
    if R[i].get('equiv') and t in V:
        n += 1
        if any(d.get(m, [0, 0])[:2] != V[t].get(m, [0, 0])[:2] for m in ('debug', 'rel')):
            dif += 1; print('  DIFF', i, t, {m: (d.get(m, [None])[0], V[t].get(m, [None])[0]) for m in ('debug', 'rel')})
print('pairs', n, 'differ', dif)
