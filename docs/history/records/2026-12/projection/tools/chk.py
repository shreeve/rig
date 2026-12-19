#!/usr/bin/env python3
"""chk.py CORPUS.jsonl OUT BIN: `rig check` of each row -> OUT.KKK, a JSON line each: [id, errs], errs = [[line, text], ...] or [["CRASH", text]].
Shards by RIPSAW_INDEX of RIPSAW_COUNT, which Ripsaw sets. Run it through Ripsaw (tools/proj-corpus does, for two binaries):
ripsaw run -l rig:proj -n N -t 10m -- python3 chk.py ..."""
import sys, os, json, subprocess, re, tempfile, shutil
MIN_ROWS = 1  # the whole corpus (traps.jsonl has 172 rows) is never empty; a slice is empty only when k > rows, as with -n beyond a small file
corpus, out, b = sys.argv[1:4]
if not (os.path.isfile(b) and os.access(b, os.X_OK)): sys.exit(f'chk.py: {b} is not an executable')
k = int(os.environ.get('RIPSAW_INDEX', 1)); n = int(os.environ.get('RIPSAW_COUNT', 1))
d = tempfile.mkdtemp(prefix='projrev-'); env = {**os.environ, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1'}
lines = [l for l in open(corpus) if l.strip()]
rows = [json.loads(l) for i, l in enumerate(lines) if i % n == k - 1]
if len(lines) < MIN_ROWS: sys.exit(f'chk.py: {corpus} has {len(lines)} rows, under {MIN_ROWS}')
try:
    with open(f'{out}.{k:03d}.tmp', 'w') as fo:
        f = f'{d}/p.rig'
        for row in rows:
            open(f, 'w').write(row['src'])
            try: p = subprocess.run([b, 'check', f], capture_output=True, text=True, errors='replace', timeout=120, env=env)
            except subprocess.TimeoutExpired: fo.write(json.dumps([row['id'], [['CRASH', 'timeout']]]) + '\n'); continue
            e = p.stderr + p.stdout
            if p.returncode == 0: fo.write(json.dumps([row['id'], []]) + '\n'); continue
            m = re.findall(r'^[^\n:]*?:(\d+):\d+: error: (.*)$', e, re.M)
            if p.returncode != 1 or 'panic' in e or not m: fo.write(json.dumps([row['id'], [['CRASH', f'{p.returncode} {e[:500]}']]]) + '\n'); continue
            fo.write(json.dumps([row['id'], [[int(a), t] for a, t in m]]) + '\n')
    os.rename(f'{out}.{k:03d}.tmp', f'{out}.{k:03d}')
finally: shutil.rmtree(d, ignore_errors=True)
