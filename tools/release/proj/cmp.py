#!/usr/bin/env python3
"""cmp.py CORPUS BASE.res HEAD.res: verdict changes (proj-corpus's kind)"""
import sys, json, re, collections
OWN = re.compile(r'still in use|long enough|belongs to this function|outlives|does not outlive|is dropped here|would view|would walk|outlives its statement|ends with the statement|while a (read|write) view')
def kind(e):
    if e is None: return 'GONE'
    if not e: return 'OK'
    if e[0][0] == 'CRASH': return 'CRASH'
    return 'OWN' if all(OWN.search(x[1]) for x in e) else 'MARK'
def load(f):
    V = {}
    for l in open(f): i, e = json.loads(l); V[i] = e
    return V


if __name__ == '__main__':
    R = {}
    for l in open(sys.argv[1]): r = json.loads(l); R[r['id']] = r
    B, H = load(sys.argv[2]), load(sys.argv[3])
    ids = [i for i in R if i in B and i in H]
    print(f'rows {len(ids)}')
    for a, V in (('base', B), ('head', H)):
        c = collections.Counter(kind(V[i]) for i in ids); print(a, dict(c))
    tr = collections.Counter(); out = []
    for i in ids:
        kb, kh = kind(B[i]), kind(H[i])
        if kb != kh:
            tr[kb, kh] += 1; e = H[i] or B[i]
            out.append(f"  {i}  {kb} -> {kh}  want {R[i].get('want_proj')}  {e[0][0] if e else ''}: {e[0][1][:140] if e else ''}")
    print('changed', sum(tr.values()), dict(tr)); print('\n'.join(out))
