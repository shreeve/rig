#!/usr/bin/env python3
"""projsum.py OUT MODE: one line per projection gate against its mechanical bar (gates.md), then a verdict line.
The judge diffs (OUT/corpus.log, OUT/traps/*.report) still need a reader: "no class worse than the base"."""
import sys, os, re, json, glob
O, mode = sys.argv[1], sys.argv[2]
def rd(p):
    try: return open(p, errors='replace').read()
    except OSError: return ''
OWN = re.compile(r'still in use|long enough|belongs to this function|outlives|does not outlive|is dropped here|would view|would walk|outlives its statement|ends with the statement|while a (read|write) view')
def kind(e):
    if e is None: return 'GONE'
    if not e: return 'OK'
    if e[0][0] == 'CRASH': return 'CRASH'
    return 'OWN' if all(OWN.search(x[1]) for x in e) else 'MARK'
def load(p):
    V = {}
    for f in ([p] if os.path.exists(p) else []):
        for l in open(f):
            if l.strip(): i, e = json.loads(l); V[i] = e
    return V
res = []
# Corpus: every slice written; nothing base accepts is rejected; no crash in head.
c = rd(f'{O}/corpus.log'); B = load(f'{O}/corpus/base.res'); H = load(f'{O}/corpus/head.res')
ids = [i for i in B if i in H]
lost = [i for i in ids if kind(B[i]) == 'OK' and kind(H[i]) != 'OK']
crash = [i for i in ids if kind(H[i]) == 'CRASH']
ok = 'exit 0' in c and len(ids) > 0 and not lost and not crash
res.append(('corpus', ok, f'{len(ids)} rows; base-accepted now rejected {len(lost)}; head crashes {len(crash)}; '
            f'changed {sum(kind(B[i]) != kind(H[i]) for i in ids)} (read the judge diff in corpus.log)'))
# Traps: 0 new rejections.
tl = []; tok = True
for t in ('traps', 'traps-m1'):
    tb = load(f'{O}/traps/{t}.base.res'); th = load(f'{O}/traps/{t}.head.res')
    n = [i for i in tb if i in th and kind(tb[i]) == 'OK' and kind(th[i]) != 'OK']
    tok &= len(tb) > 0 and len(th) == len(tb) and not n
    tl.append(f'{t} {len(th)} rows, new rejections {len(n)}')
res.append(('traps', tok, '; '.join(tl) + ' (judge in traps/*.report)'))
s = rd(f'{O}/shapes.log')
res.append(('shapes', s.rstrip().endswith('exit 0'), (s.strip().splitlines() or ['no log'])[-2][:160] if s.strip() else 'no log'))
e = rd(f'{O}/ex.report'); m = re.search(r'programs (\d+); check verdict changes (\d+); emit diffs base/head (\d+)(; named .*)?', e)
res.append(('examples', bool(m) and m.group(2) == m.group(3) == '0' and int(m.group(1)) > 0, m.group(0) if m else 'no summary'))
v = rd(f'{O}/verify.log'); m = re.search(r'exit (\d+) rows (\d+) reports (\d+)', v)
res.append(('verify', bool(m) and m.group(1) == '0' and m.group(3) == '0' and int(m.group(2)) > 0, m.group(0) if m else 'no summary'))
z = rd(f'{O}/zig.sum'); m = re.search(r'pairs (\d+) same-debug (\d+) same-release (\d+) release-root==emit (\d+)', z)
zd = z.count('\nDIFF') + z.startswith('DIFF')
res.append(('zig', bool(m) and 'exit 0' in rd(f'{O}/zig.log') and int(m.group(1)) > 0 and m.group(1) == m.group(4) and zd <= 135,
            (m.group(0) if m else 'no summary') + f'; {zd} pairs differ (bar: at most the 135 temporary twins)'))
r = rd(f'{O}/run.report'); m1 = re.search(r'failed \(.*?\): (\d+)\s+missing a mode: (\d+)', r); m2 = re.search(r'pairs (\d+) differ (\d+)', r); m0 = re.search(r'rows (\d+)', r)
res.append(('run', bool(m0 and m1 and m2) and 'exit 0' in rd(f'{O}/run.log') and int(m0.group(1)) > 0 and m1.group(1) == m1.group(2) == '0' and m2.group(2) == '0',
            f'rows {m0.group(1) if m0 else "?"}; failed {m1.group(1) if m1 else "?"}, missing {m1.group(2) if m1 else "?"}; pairs {m2.group(1) if m2 else "?"} differ {m2.group(2) if m2 else "?"}'))
for g, ok, why in res: print(f'  {g:9s} {"GREEN" if ok else "RED  "} {why}')
# Told in the gate's own row too, green or not: which programs write other Zig, and when the owner's keys changed.
notes = re.findall(r'(?m)^NAMED (\S+):', e); keys = re.findall(r"(?m)^OWNER'S KEYS: .*", e)
if notes: print(f'note: {len(notes)} programs write other Zig than the last release, by the list: ' + ' '.join(notes))
for k in keys: print('note: ' + k)
bad = [g for g, ok, _ in res if not ok]
print(f'proj {mode} ' + ('GREEN' if not bad else 'RED: ' + ' '.join(bad)))
sys.exit(1 if bad else 0)
