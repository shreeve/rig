#!/usr/bin/env python3
"""offcmp.py corpus CORPUS BASE.res HEAD.res | views DIR SHARDS: ruleoff.sh's comparisons. Each program that differs is
printed with both sides, base first; exit 1 when one does, or when a row or a shard is missing."""
import collections, glob, gzip, json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def said(e):
    """One line for a verdict: chk.py's list of [line:col, message], empty when the program is accepted."""
    if e is None: return 'no verdict'
    return 'accepted' if not e else 'rejected: ' + ' | '.join(f'{x[0]} {" ".join(str(x[1]).split())[:300]}' for x in e)


def corpus(corpus, base, head):
    from cmp import kind, load
    ids = [json.loads(l)['id'] for l in open(corpus)]; B, H = load(base), load(head)
    n = sum(i in B and i in H for i in ids)
    diff = [i for i in ids if kind(B.get(i)) != kind(H.get(i))]
    words = sum(i in B and i in H and i not in set(diff) and B[i] != H[i] for i in ids) if len(diff) < 1000 else '?'
    print(f'  corpus: {n} rows, {len(diff)} verdicts differ ({words} more differ in the message or its place alone)')
    if n != len(ids): print(f'  corpus: {len(ids) - n} rows have no verdict on a side')
    for i in diff: print(f'  CHANGED {i}: {kind(B.get(i))} -> {kind(H.get(i))}\n      base: {said(B.get(i))}\n      head: {said(H.get(i))}')
    return 1 if diff or n != len(ids) else 0


def views(top, want):
    F, P, bad = {}, {}, 0
    for a in ('base', 'head'):
        fs = glob.glob(f'{top}/{a}/out/full/0256-*.json.gz'); F[a] = collections.defaultdict(dict); P[a] = 0
        for f in fs:
            x = json.load(gzip.open(f, 'rt')); P[a] += len(x['domain']['oracle'])
            for c, i, t in x['details']: F[a][i.split(' ')[0]][c, i] = t
        print(f'  views-full {a}: {len(fs)} of {want} shards, {P[a]} programs, {sum(map(len, F[a].values()))} findings')
        bad |= len(fs) != int(want) or not P[a]
    diff = [i for i in sorted(set(F['base']) | set(F['head'])) if set(F['base'].get(i, ())) != set(F['head'].get(i, ()))]
    print(f'  views-full: the findings of {len(diff)} programs or families differ')
    for i in diff:
        print(f'  CHANGED {i}')
        for a in ('base', 'head'):
            f = F[a].get(i, {})
            print(f'      {a}: ' + ('; '.join(f'{c} {k[len(i):].strip()} {t}'.replace('  ', ' ') for (c, k), t in sorted(f.items())) or 'no finding: as wanted'))
    return 1 if bad or diff or P['base'] != P['head'] else 0


if __name__ == '__main__': sys.exit({'corpus': corpus, 'views': views}[sys.argv[1]](*sys.argv[2:]))
