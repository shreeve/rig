#!/usr/bin/env python3
"""sanity.py ALL.jsonl RESULTS OUT.jsonl: the sanity run on v0.7.2. For each row: today's verdict against want_now; for each equiv pair,
the `?` twin's verdict today against the bare row's want_proj. A pair whose twin v0.7.2 rejects for another reason tests nothing:
both rows are written with drop = the reason (and dropped from the builder's judging). Prints the counts for REPORT.md."""
import sys, json, re, collections
sys.path.insert(0, __import__('os').path.dirname(__file__))
corpus, res, out = sys.argv[1:4]
OWN = re.compile(r'still in use|long enough|belongs to this function|outlives|does not outlive|is dropped here|would view|would walk|outlives its statement|ends with the statement|while a (read|write) view')
def kind(e):
    if e is None: return 'GONE'
    if not e: return 'OK'
    if e[0][0] == 'CRASH': return 'CRASH'
    return 'OWN' if all(OWN.search(x[1]) for x in e) else 'MARK'
R = [json.loads(l) for l in open(corpus)]; ix = {r['id']: r for r in R}
V = {}
for l in open(res):
    i, e = json.loads(l); V[i] = e
def holds(w, k):
    if w == 'REF': return True
    if w == 'ANY': return k in ('MARK', 'OWN')
    if w == 'MARK': return k in ('MARK', 'OWN')  # rejected; the message's class is judged on the rule's build
    return w == k
fam = lambda i: i.split('.')[0]
now = collections.Counter(); drops = collections.Counter(); dropfam = collections.Counter(); pairs = collections.Counter(); bad = collections.defaultdict(list)
drop = {}
for r in R:
    t = r.get('twin')
    if not (t and r.get('equiv')) or t not in V: continue
    kt = kind(V[t]); w = r['want_proj']
    if holds(w, kt): pairs[fam(r['id']), 'twin holds'] += 1; continue
    # the twin is rejected (or accepted) against the rule's verdict
    e = V[t]; msg = re.sub(r'`[^`]*`', '_', e[0][1])[:90] if e and e[0][0] != 'CRASH' else 'accepted' if e == [] else 'CRASH'
    if kt == 'OK' and w in ('ANY', 'OWN'):
        pairs[fam(r['id']), 'twin ACCEPTED, the rule wants ' + w] += 1; bad['twin accepted, wants ' + w].append(t); continue  # a finding, kept
    drop[r['id']] = drop[t] = f'twin today: {kt}: {msg}'; drops[msg] += 1; dropfam[fam(r['id'])] += 1
for r in R:
    k = kind(V.get(r['id'])); ok = holds(r['want_now'], k)
    now[fam(r['id']), r['want_now'], 'holds' if ok else 'today ' + k] += 1
    if not ok and r['id'] not in drop: bad[f'want_now {r["want_now"]}, today {k}'].append(r['id'])
with open(out, 'w') as fo:
    for r in R:
        if r['id'] in drop: r['drop'] = drop[r['id']]
        r['today'] = kind(V.get(r['id']))
        fo.write(json.dumps(r) + '\n')
print('rows', len(R), 'equiv pairs', sum(1 for r in R if r.get('twin') and r.get('equiv')))
print('-- want_now against v0.7.2, by family'); [print(f'   {a:7} {b:5} {c}: {n}') for (a, b, c), n in sorted(now.items())]
print('-- equiv pairs: the twin today'); [print(f'   {a:7} {b}: {n}') for (a, b), n in sorted(pairs.items())]
print('-- pairs dropped (twin rejected today for another reason):', sum(drops.values()), dict(dropfam))
for m, n in drops.most_common(25): print(f'   {n:5} {m}')
print('-- left over (not dropped), first of each:')
for k, v in sorted(bad.items()): print(f'   {k}: {len(v)}: {v[:5]}')
