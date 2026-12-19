#!/usr/bin/env python3
"""run.py CORPUS.jsonl IDS OUT BIN: builds the rows IDS names (one id a line) in packs of PACK (30) with `rig batch build`, debug with
RIG_SANITIZE=1 and --release, and runs each -> OUT.KKK, a JSON line each: [id, {mode: [exit code, stdout, stderr]}].
Shards by RIPSAW_INDEX of RIPSAW_COUNT, which Ripsaw sets:
ripsaw run -l rig:proj -n N -t 60m -- python3 run.py ...
The builder's check (spec item 6): every program the rule accepts runs clean in both modes, and prints what its `?` twin prints."""
import sys, os, json, subprocess, re, shutil, tempfile
MIN_ROWS = 1  # a shard of the ids is never empty: 0 rows means IDS or the slicing is wrong
corpus, ids, out, b = sys.argv[1:5]; k = int(os.environ.get('RIPSAW_INDEX', 1)) - 1; n = int(os.environ.get('RIPSAW_COUNT', 1)); N = int(os.environ.get('PACK', 30))
if not (os.path.isfile(b) and os.access(b, os.X_OK)): sys.exit(f'run.py: {b} is not an executable')
want = [l.strip() for l in open(ids) if l.strip()][k::n]; w = set(want); src = {}
for l in open(corpus):
    r = json.loads(l)
    if r['id'] in w: src[r['id']] = r['src']
if len(want) < MIN_ROWS: sys.exit(f'run.py: {len(want)} rows in shard {k + 1} of {n}, under {MIN_ROWS}')
missing = [i for i in want if i not in src]
if missing: sys.exit(f'run.py: {len(missing)} ids are not in {corpus}, first {missing[0]}')
top = tempfile.mkdtemp(prefix=f'projrun{k:03d}-'); res = {i: {} for i in want}
try:
    for mode in ('debug', 'rel'):
        for a in range(0, len(want), N):
            d = f'{top}/{mode}{a}'; os.makedirs(d + '/s'); ids_ = want[a:a + N]; cases = []
            for j, i in enumerate(ids_): open(f'{d}/s/c{j}.rig', 'w').write(src[i]); cases.append(f'{d}/s/c{j}.rig')
            name = {c: i for c, i in zip(cases, ids_)}; env = {**os.environ, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CRASH_REPORT': '1', 'RIG_NO_CPUQ': '1'}
            if mode == 'debug': env['RIG_SANITIZE'] = '1'
            for _ in range(12):
                r = subprocess.run([b, 'batch', 'build'] + (['--release'] if mode == 'rel' else []) + [d] + cases, capture_output=True, text=True, env=env, errors='replace')
                if r.returncode == 0 or 'no program to build' in r.stderr: break
                bad = {int(x) for x in re.findall(r'(?:^|[/\s])p(\d+)/[^\s:]*\.zig:\d+', r.stderr, re.M)}
                bad |= {j for j, c in enumerate(cases) if os.path.basename(c) in r.stderr and re.search(re.escape(os.path.basename(c)) + r':\d+:\d+: error', r.stderr)}
                if not bad:
                    for c in cases: res[name[c]][mode] = ['BUILD', '', r.stderr[-600:]]
                    cases = []; break
                for x in bad:
                    if x < len(cases): res[name[cases[x]]][mode] = ['ZIG', '', '\n'.join(l for l in r.stderr.split('\n') if f'p{x}/' in l or 'error' in l)[:800]]
                cases = [c for x, c in enumerate(cases) if x not in bad]
                if not cases: break
            if cases and os.path.exists(d + '/programs'):
                for l in open(d + '/programs').read().split('\n'):
                    if not l: continue
                    x, f = l.split('\t')
                    try: p = subprocess.run([b, 'batch', 'run', d, x], capture_output=True, text=True, timeout=60, env=env, errors='replace'); v = [p.returncode, p.stdout[:2000], p.stderr[-1200:]]
                    except subprocess.TimeoutExpired: v = ['TIMEOUT', '', '']
                    res[name[f]][mode] = v
            shutil.rmtree(d, ignore_errors=True)
    with open(f'{out}.{k:03d}.tmp', 'w') as fo:
        for i, v in res.items(): fo.write(json.dumps([i, v]) + '\n')
    os.rename(f'{out}.{k:03d}.tmp', f'{out}.{k:03d}')
finally: shutil.rmtree(top, ignore_errors=True)
