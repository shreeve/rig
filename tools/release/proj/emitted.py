#!/usr/bin/env python3
"""emitted.py: the programs of examples/ and bench/ for which `rig emit` writes other Zig than the last release, by name, each with the
exact difference (tools/release/proj/emitted), and the owner's signature on them (emitted.sig). ex.py asks both; proj is red without either.

  emitted.py entry PATH OLD.zig NEW.zig BECAUSE   prints one program's entry, to put into the list
  emitted.py show LIST                            prints what the list names, and how the owner signs it

The list, after the comments at its head:

  base SHA                                        the last release's commit: the list counts against no other, so it ends with this release
  wrote WHO
  read WHO                                        who read every line of it, someone else
  program bench/apis/object.rig
  because one sentence, for the release page
  |12c12
  |< the old line
  |---
  |> the new line

A changed verdict or exit status can't be written there. A line of no form, a program named twice, with no reason, or that no longer
differs so is a fault, and red."""
import os, re, subprocess, sys
NAMESPACE = 'rig-release-emitted'

def read(text, base):
    """The list as {path: (why, difference)}, and what is wrong with it."""
    names, bad, at, head = {}, [], None, {'base': [], 'wrote': [], 'read': []}
    for l in text.split('\n'):
        if not l or l[0] == '#': continue
        if (m := re.fullmatch(r'(base|wrote|read) (\S.*)', l)) and at is None: head[m[1]].append(m[2].strip())
        elif m := re.fullmatch(r'program (\S+)', l):
            at = m[1]
            if at in names: bad.append(f'{at} is named twice')
            names[at] = ['', []]
        elif (m := re.fullmatch(r'because (\S.*)', l)) and at and not names[at][0]: names[at][0] = m[1]
        elif l[0] == '|' and at: names[at][1].append(l[1:])
        else: bad.append(f'not a line of the list: {l[:80]}')
    if names or any(head.values()):
        bad += [f'the list has {len(v)} lines `{k} ...`, not one' for k, v in head.items() if len(v) != 1]
        if head['base'] and head['base'][0] != base: bad.append(f'the list is written against {head["base"][0]}, and the base is {base}')
        if head['wrote'] and head['wrote'][0].lower() in [x.lower() for x in head['read']]: bad.append(f'{head["wrote"][0]} wrote the list and read it: someone else reads it')
    bad += [f'{p} has no reason' for p, (why, _) in names.items() if not why] + [f'{p} has no difference' for p, (_, d) in names.items() if not d]
    return {p: (why, ''.join(x + '\n' for x in d)) for p, (why, d) in names.items()}, bad

def approved(path, signers):
    """Whether the owner signed this very list (PATH.sig), and what to say of it. `signers` is the LAST release's tools/release/owner.signers:
    a key that comes in with this commit approves nothing yet, so whoever writes the list can't bring the key along."""
    if not os.path.exists(signers): return False, 'the last release names no key of the owner (tools/release/owner.signers)'
    if not os.path.exists(path + '.sig'): return False, 'the owner has not signed the list (emitted.sig)'
    with open(path, 'rb') as f: r = subprocess.run(['ssh-keygen', '-Y', 'verify', '-f', signers, '-I', 'owner', '-n', NAMESPACE, '-s', path + '.sig'], stdin=f, capture_output=True, text=True)
    said = (r.stdout + r.stderr).strip().split('\n')
    if r.returncode != 0: return False, 'emitted.sig is no signature of the owner on this list: ' + said[-1]
    return True, 'signed by the owner, ' + (re.findall(r'SHA256:\S+', r.stdout) or ['?'])[0]

def applied(old, diff):
    """`old` with a plain `diff` (no context) applied: each line at its own number, each line that goes checked. None if it does not fit.
    Two diff programs may write one change in two ways, so the texts of the programs are compared, never those of two diffs."""
    a, out, at, L, i = old.split('\n'), [], 0, diff.split('\n'), 0
    while i < len(L) and L[i]:
        m = re.fullmatch(r'(\d+)(?:,(\d+))?([acd])(\d+)(?:,(\d+))?', L[i])
        if not m: return None
        i += 1; b, e, op = int(m[1]), int(m[2] or m[1]), m[3]
        start, end = (b, b) if op == 'a' else (b - 1, e)      # the lines of old that go
        if start < at or end > len(a): return None
        out += a[at:start]
        for k in range(start, end):
            if i >= len(L) or L[i] != '< ' + a[k]: return None
            i += 1
        at = end
        if op == 'c':
            if i >= len(L) or L[i] != '---': return None
            i += 1
        if op != 'd':
            if len(out) != int(m[4]) - 1: return None
            for _ in range(int(m[5] or m[4]) - int(m[4]) + 1):
                if i >= len(L) or L[i][:2] != '> ': return None
                out.append(L[i][2:]); i += 1
    return '\n'.join(out + a[at:]) if i == len(L) - 1 and not L[i] else None

if __name__ == '__main__':
    if sys.argv[1:2] == ['entry'] and len(sys.argv) == 6:
        _, _, path, old, new, why = sys.argv
        d = subprocess.run(['diff', old, new], capture_output=True, text=True).stdout
        if not d or applied(open(old).read(), d) != open(new).read(): sys.exit(f'{path}: no difference that can be listed')
        print(f'program {path}\nbecause {why}\n' + ''.join(f'|{l}\n' for l in d.split('\n')[:-1]), end='')
    elif sys.argv[1:2] == ['show'] and len(sys.argv) == 3:
        text = open(sys.argv[2]).read(); names, bad = read(text, (re.findall(r'(?m)^base (\S+)$', text) or [''])[0])
        for p, (why, d) in names.items(): print(f'{p}: {why}\n{d}')
        if bad: sys.exit('\n'.join(bad))
        print(f'{len(names)} programs. The owner alone signs, with the key of tools/release/owner.signers and its passphrase:\n  ssh-keygen -Y sign -n {NAMESPACE} -f KEY {sys.argv[2]}')
    else: sys.exit(__doc__)
