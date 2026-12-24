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

A changed verdict or exit status can't be written there. A line of no form, a character that a terminal does not show, a program named twice, with no reason, or that no longer
differs so is a fault, and red."""
import os, re, subprocess, sys, unicodedata
NAMESPACE, KEYSPACE = 'rig-release-emitted', 'rig-release-owner-key'
# Texts are read as latin-1, a character a byte, so that programs are compared byte for byte; `shown` gives one back as it reads.
shown = lambda s: s.encode('latin-1').decode()

def hidden(raw):
    """The first line of `raw` with what a terminal does not show as it is: whoever signs must see what they sign."""
    try: t = raw.decode()
    except UnicodeDecodeError as e: return f'a byte that is no UTF-8, at {e.start}'
    for k, l in enumerate(t.split('\n'), 1):
        for c in l:
            if c != ' ' and unicodedata.category(c)[0] in 'CZ': return f'line {k} has U+{ord(c):04X}'

def read(raw, base):
    """The list as {path: (why, difference)}, and what is wrong with it."""
    names, bad, at, head = {}, [], None, {'base': [], 'wrote': [], 'read': []}
    if h := hidden(raw): return {}, [f'the list holds what is not seen: {h}']
    text = raw.decode('latin-1')
    for l in text.split('\n'):
        if not l or l[0] == '#': continue
        if (m := re.fullmatch(r'(base|wrote|read) (\S.*)', l)) and at is None: head[m[1]].append(m[2].strip())
        elif m := re.fullmatch(r'program (\S+)', l):
            at = m[1]
            if at in names: bad.append(f'{at} is named twice')
            names[at] = ['', []]
        elif (m := re.fullmatch(r'because (\S.*)', l)) and at and not names[at][0]: names[at][0] = shown(m[1])
        elif l[0] == '|' and at: names[at][1].append(l[1:])
        else: bad.append(f'not a line of the list: {ascii(l[:80])}')
    if names or any(head.values()):
        bad += [f'the list has {len(v)} lines `{k} ...`, not one' for k, v in head.items() if len(v) != 1]
        if head['base'] and head['base'][0] != base: bad.append(f'the list is written against {head["base"][0]}, and the base is {base}')
        if head['wrote'] and head['wrote'][0].lower() in [x.lower() for x in head['read']]: bad.append(f'{head["wrote"][0]} wrote the list and read it: someone else reads it')
    bad += [f'{p} has no reason' for p, (why, _) in names.items() if not why] + [f'{p} has no difference' for p, (_, d) in names.items() if not d]
    return {p: (why, ''.join(x + '\n' for x in d)) for p, (why, d) in names.items()}, bad

def signed(path, signers, space):
    """None where PATH.sig is a signature of `owner` in `signers` on PATH, else what is wrong."""
    with open(path, 'rb') as f: r = subprocess.run(['ssh-keygen', '-Y', 'verify', '-f', signers, '-I', 'owner', '-n', space, '-s', path + '.sig'], stdin=f, capture_output=True, text=True, errors='replace')
    return None if r.returncode == 0 else ascii((r.stdout + r.stderr).strip().split('\n')[-1])[1:-1]

def finger(signers):
    """The fingerprint of the one key in `signers`, or None: the file is one line, `owner ssh-ed25519 KEY`."""
    m = re.fullmatch(rb'owner (ssh-ed25519 [A-Za-z0-9+/=]+)( [\w@.-]+)?\n', open(signers, 'rb').read())
    r = m and subprocess.run(['ssh-keygen', '-l', '-f', '-'], input=m[1] + b'\n', capture_output=True)
    return r.stdout.split()[1].decode() if r and r.returncode == 0 else None

def keys(new, last):
    """Whether this commit's owner.signers may stand, and what to say of it: it is the last release's; or it is the first; or the owner of
    the last release's key signed it (owner.signers.sig). It approves lists from the next release on."""
    a, b = (open(p, 'rb').read() if os.path.exists(p) else None for p in (last, new))
    if a == b: return True, ''
    if b is None: return False, 'tools/release/owner.signers is gone'
    f = finger(new)
    if not f: return False, 'tools/release/owner.signers is not one line, `owner ssh-ed25519 KEY`'
    if a is None: return True, f'the first one, {f}: before the tag the owner says whether it is theirs'
    why = signed(new, last, KEYSPACE) if os.path.exists(new + '.sig') else 'no owner.signers.sig'
    return (False, f'another one, {f}, that the last one has not signed: {why}') if why else (True, f'another one, {f}, signed by the last one')

def approved(path, signers):
    """Whether the owner signed this very list (PATH.sig), and what to say of it. `signers` is the LAST release's tools/release/owner.signers:
    a key that comes in with this commit approves nothing yet, so whoever writes the list can't bring the key along."""
    if not os.path.exists(signers): return False, 'the last release names no key of the owner (tools/release/owner.signers)'
    if not os.path.exists(path + '.sig'): return False, 'the owner has not signed the list (emitted.sig)'
    why = signed(path, signers, NAMESPACE)
    return (False, 'emitted.sig is no signature of the owner on this list: ' + why) if why else (True, f'signed by the owner, {finger(signers)}')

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
        _, _, path, old, new, why = sys.argv; a, b = (open(p, 'rb').read() for p in (old, new))
        d = subprocess.run(['diff', '-a', old, new], capture_output=True).stdout; e = f'program {path}\nbecause {why}\n'.encode() + b''.join(b'|' + l + b'\n' for l in d.split(b'\n')[:-1])
        if not d or applied(a.decode('latin-1'), d.decode('latin-1')) != b.decode('latin-1') or hidden(e): sys.exit(f'{path}: no difference that can be listed')
        sys.stdout.buffer.write(e)
    elif sys.argv[1:2] == ['show'] and len(sys.argv) == 3:
        raw = open(sys.argv[2], 'rb').read(); names, bad = read(raw, (re.findall(r'(?m)^base (\S+)$', raw.decode('latin-1')) or [''])[0])
        if bad: sys.exit('\n'.join(bad))
        print(raw.decode())
        print(f'{len(names)} programs. The owner alone signs, with the key of tools/release/owner.signers and its passphrase:\n  ssh-keygen -Y sign -n {NAMESPACE} -f KEY {sys.argv[2]}')
    else: sys.exit(__doc__)
