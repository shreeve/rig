#!/usr/bin/env python3
"""chk.py CORPUS.jsonl OUT BIN: `rig check` of each row -> OUT.KKK, a JSON line each: [id, errs], errs = [[line, text], ...] or [["CRASH", text]].
Shards by METE_INDEX of METE_COUNT (names kept from mete). Run it through Ripsaw:
ripsaw run -l rig:proj -n N -t 30m -- sh -c 'METE_INDEX=$RIPSAW_INDEX METE_COUNT=$RIPSAW_COUNT python3 chk.py ...'"""
import sys, os, json, subprocess, re, tempfile, shutil
corpus, out, b = sys.argv[1:4]
k = int(os.environ.get('METE_INDEX', 1)); n = int(os.environ.get('METE_COUNT', 1))
d = tempfile.mkdtemp(prefix='projrev-'); env = {**os.environ, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1'}
rows = [json.loads(l) for i, l in enumerate(open(corpus)) if i % n == k - 1]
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
