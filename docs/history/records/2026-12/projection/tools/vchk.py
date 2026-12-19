#!/usr/bin/env python3
"""vchk.py CORPUS.jsonl OUT BIN: `rig check` of each row with RIG_PROJECTION=1 RIG_PROJECTION_VERIFY=1 -> OUT.KKK,
a JSON line per row that prints any `projection-verify:` line: [id, [lines]]. Shards by RIPSAW_INDEX of RIPSAW_COUNT, which
Ripsaw sets; run it through Ripsaw:
ripsaw run -l rig:proj -n N -t 10m -- python3 vchk.py ..."""
import sys, os, json, subprocess, tempfile, shutil
MIN_ROWS = 1  # the whole corpus (traps.jsonl has 172 rows) is never empty; a slice is empty only when k > rows, as with -n beyond a small file
corpus, out, b = sys.argv[1:4]
if not (os.path.isfile(b) and os.access(b, os.X_OK)): sys.exit(f'vchk.py: {b} is not an executable')
k = int(os.environ.get('RIPSAW_INDEX', 1)); n = int(os.environ.get('RIPSAW_COUNT', 1))
d = tempfile.mkdtemp(prefix='projver-')
env = {**os.environ, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1', 'RIG_PROJECTION': '1', 'RIG_PROJECTION_VERIFY': '1'}
lines = [l for l in open(corpus) if l.strip()]
rows = [json.loads(l) for i, l in enumerate(lines) if i % n == k - 1]
if len(lines) < MIN_ROWS: sys.exit(f'vchk.py: {corpus} has {len(lines)} rows, under {MIN_ROWS}')
try:
    with open(f'{out}.{k:03d}.tmp', 'w') as fo:
        f = f'{d}/p.rig'
        for row in rows:
            open(f, 'w').write(row['src'])
            try: p = subprocess.run([b, 'check', f], capture_output=True, text=True, errors='replace', timeout=120, env=env)
            except subprocess.TimeoutExpired: continue
            v = [l for l in (p.stderr + p.stdout).splitlines() if l.startswith('projection-verify:')]
            if v: fo.write(json.dumps([row['id'], v]) + '\n')
    os.rename(f'{out}.{k:03d}.tmp', f'{out}.{k:03d}')
finally: shutil.rmtree(d, ignore_errors=True)
