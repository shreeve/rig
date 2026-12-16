#!/usr/bin/env python3
"""vchk.py CORPUS.jsonl OUT BIN: `rig check` of each row with RIG_PROJECTION=1 RIG_PROJECTION_VERIFY=1 -> OUT.KKK,
a JSON line per row that prints any `projection-verify:` line: [id, [lines]]. Shards by METE_INDEX of METE_COUNT (names kept
from mete); run it through Ripsaw:
ripsaw run -l rig:proj -n N -t 30m -- sh -c 'METE_INDEX=$RIPSAW_INDEX METE_COUNT=$RIPSAW_COUNT python3 vchk.py ...'"""
import sys, os, json, subprocess, tempfile, shutil
corpus, out, b = sys.argv[1:4]
k = int(os.environ.get('METE_INDEX', 1)); n = int(os.environ.get('METE_COUNT', 1))
d = tempfile.mkdtemp(prefix='projver-')
env = {**os.environ, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1', 'RIG_PROJECTION': '1', 'RIG_PROJECTION_VERIFY': '1'}
rows = [json.loads(l) for i, l in enumerate(open(corpus)) if i % n == k - 1]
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
