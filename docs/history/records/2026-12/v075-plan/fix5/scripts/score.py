#!/usr/bin/env python3
# score.py RUNS... : per cell (project, checkers), each arm's median wall ms and peak RSS MB over scored rounds
# (r1..), and the ratio of medians against a reference arm with a 95% bootstrap interval, paired by round.
# Arms: B base, A base again (A/A), 4 fix4, 5 fix5, H half. Ratios: X/B for A,4,5,H; 5/4 and H/4.
import sys, collections, random, statistics as st
random.seed(int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 1)
files = [a for a in sys.argv[1:] if not a.isdigit()]
d = collections.defaultdict(dict)   # (proj,c) -> arm -> {round: (wall, rss, md5, rc)}
for fn in files:
    for l in open(fn):
        if l.startswith('#'): continue
        f = l.split()
        proj, c, a, tag = f[0], f[1], f[2], f[3]
        if not tag.startswith('r') or tag == 'r0': continue
        r = int(tag[1:]); rc = f[4]
        wall = float([x for x in f if x.startswith('wall_ms=')][0][8:])
        rss = int(f[8]) / 1024.0  # KB -> MiB
        md5 = [x for x in f if x.startswith('md5=')][0]
        d[(proj, c)].setdefault(a, {})[r] = (wall, rss, md5, rc)
def ratio_ci(x, y, k, n=4000):
    # median(x)/median(y) over rounds both have; bootstrap rounds
    rounds = sorted(set(x) & set(y))
    xv = [x[r][k] for r in rounds]; yv = [y[r][k] for r in rounds]
    point = st.median(xv) / st.median(yv)
    bs = []
    for _ in range(n):
        idx = [random.randrange(len(rounds)) for _ in rounds]
        bs.append(st.median([xv[i] for i in idx]) / st.median([yv[i] for i in idx]))
    bs.sort()
    return point, bs[int(0.025 * n)], bs[int(0.975 * n) - 1], len(rounds)
def pct(p): return f"{abs(p-1)*100:.1f}% {'slower' if p > 1 else 'faster'}" if abs(p-1) >= 0.0005 else "level"
def pctm(p): return f"{abs(p-1)*100:.1f}% {'more' if p > 1 else 'less'}" if abs(p-1) >= 0.0005 else "level"
def ci(lo, hi): return f"[{(lo-1)*100:.1f}, {(hi-1)*100:.1f}]"
order = [(p, c) for p in ['Compiler', 'date-fns', 'supabase-studio', 'mikro-orm'] for c in ['c1', 'c4', 'c8']]
pairs = [('A', 'B'), ('4', 'B'), ('5', 'B'), ('H', 'B'), ('5', '4'), ('H', '4')]
name = {'B': 'base', 'A': 'base (A/A)', '4': 'fix4', '5': 'fix5', 'H': 'half'}
print('## Absolute medians (wall ms / peak RSS MiB)\n')
print('| project | c | n | ' + ' | '.join(name[a] for a in 'BA45H') + ' | outputs |')
print('|---|---|---|' + '---|' * 6)
for cell in order:
    if cell not in d: continue
    arms = d[cell]
    n = min(len(v) for v in arms.values())
    cells = []
    for a in 'BA45H':
        if a not in arms: cells.append('-'); continue
        v = arms[a].values()
        cells.append(f"{st.median([x[0] for x in v]):.0f} / {st.median([x[1] for x in v]):.1f}")
    outs = {(x[2], x[3]) for v in arms.values() for x in v.values()}
    print(f"| {cell[0]} | {cell[1]} | {n} | " + ' | '.join(cells) + f" | {'same' if len(outs) == 1 else 'DIFFER ' + str(outs)} |")
for k, what, fmt in [(0, 'Wall time', pct), (1, 'Peak RSS', pctm)]:
    print(f'\n## {what}: ratio of medians, 95% bootstrap CI (paired by round), in % of the reference\n')
    print('| project | c | ' + ' | '.join(f"{name[x]} vs {name[y]}" for x, y in pairs) + ' |')
    print('|---|---|' + '---|' * len(pairs))
    for cell in order:
        if cell not in d: continue
        arms = d[cell]; row = []
        for x, y in pairs:
            if x not in arms or y not in arms: row.append('-'); continue
            p, lo, hi, n = ratio_ci(arms[x], arms[y], k)
            row.append(f"{fmt(p)} {ci(lo, hi)}")
        print(f"| {cell[0]} | {cell[1]} | " + ' | '.join(row) + ' |')
print('\n## Bar: no median more than 1.5% slower, and the CI excludes a 2% loss (upper bound < +2.0%)\n')
for x, y in pairs:
    worst_med = None; worst_hi = None; fails = []
    for cell in order:
        if cell not in d or x not in d[cell] or y not in d[cell]: continue
        p, lo, hi, n = ratio_ci(d[cell][x], d[cell][y], 0)
        if worst_med is None or p > worst_med[0]: worst_med = (p, cell)
        if worst_hi is None or hi > worst_hi[0]: worst_hi = (hi, cell)
        if p > 1.015 or hi >= 1.02: fails.append(f"{cell[0]} {cell[1]} {pct(p)} {ci(lo, hi)}")
    if worst_med is None: continue
    print(f"- {name[x]} vs {name[y]}: worst median {pct(worst_med[0])} ({' '.join(worst_med[1])}), highest upper bound {(worst_hi[0]-1)*100:+.1f}% ({' '.join(worst_hi[1])}); {'CLEARS' if not fails else 'FAILS: ' + '; '.join(fails)}")
