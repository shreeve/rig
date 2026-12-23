#!/usr/bin/env python3
"""ex.py ROOT OUT BASE HEAD [off]: check+emit every .rig under ROOT/examples and ROOT/bench with base and head.
With `off`, HEAD runs with the read-view projection off (ruleoff.sh gives one self-check build as both, so the rule on
is held against the rule off; any other rig has no off mode and would be compared with itself)."""
import sys, os, re, subprocess, hashlib, glob, tempfile
# The emit guard's own lines, and the blank line after a declaration: the only ones the comparison leaves out, and
# only against a base that has no guard in that program: where the base has one, a guard line lost or changed is a
# difference. A program that differs by them alone is named and counted, never silent.
GUARD = re.compile(r'^ *comptime rig\.asked\(__rig_module, "[^"\n]*", "[^"\n]*", "__rig_asked_\d+_\d+", \.\{[^;\n]*\}\);\n'
                   r'|^pub const __rig_asked_\d+_\d+ = \.\{[^;\n]*\};\n\n?|^const __rig_module = @This\(\);\n\n?', re.M)
root, out, B, H = sys.argv[1:5]
off = ('RIG_SELF_CHECK_PROJECTION', 'RIG_PROJECTION')
plain = {k: v for k, v in os.environ.items() if k not in off}
files = sorted(glob.glob(root + '/examples/**/*.rig', recursive=True) + glob.glob(root + '/bench/**/*.rig', recursive=True))
arms = [('base', B, {}), ('head', H, dict.fromkeys(off, '0') if sys.argv[5:] == ['off'] else {})]
d = tempfile.mkdtemp(prefix='projex-'); res = {}; bare = {}
with open(out, 'w') as fo:
    for f in files:
        rel = os.path.relpath(f, root)
        for a, b, x in arms:
            env = {**plain, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1', **x}
            c = subprocess.run([b, 'check', f], capture_output=True, text=True, errors='replace', env=env, cwd=root)
            e = subprocess.run([b, 'emit', f], capture_output=True, text=True, errors='replace', env=env, cwd=root)
            h = hashlib.sha256(e.stdout.encode()).hexdigest()[:16]
            res[rel, a] = (c.returncode, e.returncode, h)
            guarded = '__rig_asked_' in (e.stdout if a == 'base' else bare[rel, 'base'])
            bare[rel, a] = e.stdout if guarded or sys.argv[5:] == ['off'] else GUARD.sub('', e.stdout).rstrip('\n')
            fo.write(f'{rel} {a} check {c.returncode} emit {e.returncode} {h}\n'); fo.flush()
n = len(files); cv = ev = gv = 0
for f in files:
    rel = os.path.relpath(f, root)
    b, h = res[rel, 'base'], res[rel, 'head']
    if b[0] != h[0]: cv += 1; print('CHECK VERDICT CHANGE', rel, b[0], '->', h[0])
    if b[0] == h[0] and b[1:] != h[1:]:
        if b[1] == h[1] and bare[rel, 'base'] == bare[rel, 'head']: gv += 1; print('guard lines only', rel)
        else: ev += 1; print('EMIT DIFF base/head', rel)
print(f'guard lines only {gv}')
print(f'programs {n}; check verdict changes {cv}; emit diffs base/head {ev}')
