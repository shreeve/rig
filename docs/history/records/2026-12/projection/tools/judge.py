#!/usr/bin/env python3
"""judge.py CORPUS.jsonl RESULTS [--proj] [--out BAD.txt] [--corrections FILE]: each row's verdict against want_now (today's compiler) or, with --proj, want_proj
(a build with the rule on). RESULTS is chk.py's output, cat'ed together.

Classes, worst first:
  0 CRASH
  1 UNSOUND? accepted, wants OWN or ANY
  2 no mark asked for (accepted, wants MARK)
  3 safe, rejected (wants OK)
  4 wants MARK, rejected by the loan check
  5 MARK: not at the keep's line / not one report per keep / the fix not offered / a forbidden fix offered / "implicit" in a message
  9 an equivalent pair (equiv): the bare row's verdict is not its twin's
  T (want_now runs only) a twin the rule makes equivalent is rejected today for another reason: the pair tests nothing
"""
import sys, json, re, collections
args = [a for a in sys.argv[1:] if not a.startswith('--')]
PROJ = '--proj' in sys.argv
OUTF = sys.argv[sys.argv.index('--out') + 1] if '--out' in sys.argv else None
if OUTF: args = [a for a in args if a != OUTF]
# r074: --corrections FILE (corrections.json, confirmed by the reviewer 12-15): want_proj becomes each row's
# `corrected`; a row whose `corrected` is DROP is left out.
CORR = sys.argv[sys.argv.index('--corrections') + 1] if '--corrections' in sys.argv else None
if CORR: args = [a for a in args if a != CORR]
if '--share' in sys.argv: args = [a for a in args if a != sys.argv[sys.argv.index('--share') + 1]]
MIN_SHARE = 0.99  # a run compares at least this share of the corpus rows: less means results are missing or do not match
if '--share' in sys.argv: MIN_SHARE = float(sys.argv[sys.argv.index('--share') + 1])  # a dry run of K slices of N: 0.99 * K / N
corpus, res = args[:2]
OWN = re.compile(r'still in use|long enough|belongs to this function|outlives|does not outlive|is dropped here|would view|would walk|outlives its statement|ends with the statement|while a (read|write) view')
def kind(e):
    if e is None: return 'GONE'
    if not e: return 'OK'
    if e[0][0] == 'CRASH': return 'CRASH'
    return 'OWN' if all(OWN.search(x[1]) for x in e) else 'MARK'  # any error the loan check does not give makes it MARK
R = [json.loads(l) for l in open(corpus)]
if CORR:
    fix = {x['id']: x['corrected'] for x in json.load(open(CORR))['rows']}
    R = [r for r in R if fix.get(r['id']) != 'DROP']
    for r in R:
        if r['id'] in fix: r['want_proj'] = fix[r['id']]
    print(f'corrections: {sum(1 for v in fix.values() if v != "DROP")} relabelled, {sum(1 for v in fix.values() if v == "DROP")} dropped', file=sys.stderr)
ix = {r['id']: r for r in R}
V = {}
for l in open(res):
    i, e = json.loads(l); V[i] = e
key = 'want_proj' if PROJ else 'want_now'
c = collections.Counter(); bad = collections.defaultdict(list); fam_c = collections.Counter()
for r in R:
    e = V.get(r['id']); k = kind(e); w = r[key]
    if k == 'GONE': continue
    c[w, k] += 1
    msgs = ' '.join(x[1] for x in e) if e and e[0][0] != 'CRASH' else ''
    if 'implicit' in msgs: bad['5 a message says "implicit"'].append((r, e))
    if k == 'CRASH': bad['0 CRASH'].append((r, e))
    elif k == 'OK' and w in ('OWN', 'ANY'): bad['1 UNSOUND? accepted, wants ' + w].append((r, e))
    elif k == 'OK' and w == 'MARK': bad['2 no mark asked for'].append((r, e))
    elif k != 'OK' and w == 'OK': bad['3 safe, rejected: ' + re.sub(r'`[^`]*`', '_', e[0][1])[:80]].append((r, e))
    elif w == 'MARK' and k == 'OWN': bad['4 wants MARK, the loan check rejects'].append((r, e))
    if w == 'MARK' and k == 'MARK' and PROJ:
        if r.get('line') and e[0][0] != r['line']: bad['5 error not at the keep'].append((r, e))
        if r.get('nrep') and len(e) != r['nrep']: bad['5 not one report a keep'].append((r, e))
    if r.get('fix') and k in ('MARK', 'OWN') and w in ('MARK', 'ANY') and PROJ and r['fix'] not in msgs: bad['5 the fix is not offered'].append((r, e))
    if r.get('nofix') and k != 'OK' and PROJ and r['nofix'] in msgs: bad['5 a `?` is offered where an owner is expected'].append((r, e))
# pairs
twin_bad = []
for r in R:
    t = r.get('twin')
    if not t or not r.get('equiv') or t not in V or r['id'] not in V: continue
    kt = kind(V[t]); kb = kind(V[r['id']]); w = r['want_proj']
    if PROJ:
        if kt != kb: bad[f'9 not its twin\'s verdict: {kb}, twin {kt}'].append((r, V[r['id']]))
    else:
        tw = ix[t][key]
        ok = kt == w or (w == 'ANY' and kt != 'OK') or w == 'REF'
        if not ok: bad[f'T twin wants {w}, today {kt}'].append((ix[t], V[t])); twin_bad.append(r['id'])
if not R or sum(c.values()) < MIN_SHARE * len(R): sys.exit(f'judge.py: compared {sum(c.values())} of {len(R)} rows in {corpus} against {len(V)} results, under {MIN_SHARE:.0%}')
print('verdicts (want, got):'); print(*sorted(f'  {a}->{b}: {n}' for (a, b), n in c.items()), sep='\n')
lines = []
for k in sorted(bad):
    lines.append(f'-- {k}: {len(bad[k])}')
    for r, e in bad[k][:6]: lines.append(f'     {r["id"]} want {r[key]} {[e[0][0], e[0][1][:150]] if e else e} line {r.get("line")}')
print('\n'.join(lines))
if OUTF:
    with open(OUTF, 'w') as fo:
        for k in sorted(bad):
            for r, e in bad[k]: fo.write(json.dumps([k, r['id'], e]) + '\n')
print('pairs whose twin tests nothing:', len(twin_bad))
