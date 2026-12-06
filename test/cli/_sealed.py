#!/usr/bin/env python3
"""_sealed.py EXE OBJ...: check the ranges of the program's code that bin/rig
wrote into EXE, linked on arm64 macOS from OBJ... (src/macho_seal.zig), apart
from how bin/rig finds them.

The word (src/code_word.zig) is alone in the section __DATA,__rig_word, and
holds at least one range. In each range every symbol EXE's __text defines is
one of the program's functions, a name an object defines in its __rig_text
and in no other section; the range ends where the last of them does, as long
as an object that defines it says (to its next symbol in __rig_text, or the
section's end: units may hold copies of one name of different lengths), and
past it only zeros lie up to EXE's next symbol: the linker's padding, never
code without a name, such as a stub the runtime's code calls through. Each range starts on a 16 KiB
boundary (rt.programSectionAnchor) unless something else cut the run there.
Prints what fails, and exits 1. `_sealed.py --count EXE` prints how many
ranges the word holds, 0 when none were written or there is no word."""
import re, struct, subprocess, sys

count = sys.argv[1] == "--count"
exe, objs = sys.argv[1 + count], sys.argv[2 + count:]


def nm(path):
    out = subprocess.run(["nm", "-n", "-m", path], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        m = re.match(r"^([0-9a-f]+) \(([^,)]+),([^)]+)\) .* (\S+)$", line)
        if m:
            yield int(m[1], 16), m[2], m[3], m[4]


def sections(path):
    b = open(path, "rb").read()
    ncmds = struct.unpack_from("<I", b, 16)[0]
    at, out = 32, {}
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", b, at)
        if cmd == 0x19:
            for k in range(struct.unpack_from("<I", b, at + 64)[0]):
                s = at + 72 + 80 * k
                name = b[s:s + 16].rstrip(b"\0").decode()
                seg = b[s + 16:s + 32].rstrip(b"\0").decode()
                addr, sz, off = struct.unpack_from("<QQI", b, s + 32)
                out[(seg, name)] = (addr, sz, off)
        at += size
    return b, out


program, other, length = set(), set(), {}
for o in objs:
    _, sects = sections(o)
    rig = sects.get(("__TEXT", "__rig_text"))
    syms = list(nm(o))
    mine = sorted((a, n) for a, seg, sect, n in syms if (seg, sect) == ("__TEXT", "__rig_text"))
    for k, (a, n) in enumerate(mine):
        nxt = next((b for b, _ in mine[k + 1:] if b > a), rig[0] + rig[1])
        program.add(n)
        length.setdefault(n, set()).add(nxt - a)
    other |= {n for a, seg, sect, n in syms if seg == "__TEXT" and sect in ("__text",)}
program -= other

b, sects = sections(exe)
word = sects.get(("__DATA", "__rig_word"))
if count:
    print(struct.unpack_from("<Q", b, word[2] + 16)[0] if word else 0)
    sys.exit(0)
if not word:
    sys.exit("no section __DATA,__rig_word")
w = word[2]
if b[w:w + 16] != b"rig-code-ranges!":
    sys.exit("the word does not start with its magic")
n = struct.unpack_from("<Q", b, w + 16)[0]
if n == 0:
    sys.exit("no ranges written")
ranges = [struct.unpack_from("<QQ", b, w + 32 + 16 * k) for k in range(n)]
taddr, tsize, toff = sects[("__TEXT", "__text")]
text = sorted((a, name) for a, seg, sect, name in nm(exe) if (seg, sect) == ("__TEXT", "__text"))
bad = []
for lo, hi in ranges:
    inside = [(a, name) for a, name in text if lo <= a < hi]
    if not inside or inside[0][0] != lo:
        bad.append("range %#x-%#x starts at no program function" % (lo, hi))
        continue
    for a, name in inside:
        if name not in program:
            bad.append("range %#x-%#x holds %s at %#x, not the program's" % (lo, hi, name, a))
    last_at, last = inside[-1]
    nxt = next((a for a, _ in text if a > last_at), taddr + tsize)
    if hi - last_at not in length.get(last, ()) and hi != nxt:
        bad.append("range %#x-%#x ends %#x into %s, none of its lengths %s" % (lo, hi, hi - last_at, last, sorted(length.get(last, ()))))
    if any(b[toff + hi - taddr:toff + nxt - taddr]):
        bad.append("code with no name at %#x-%#x, past range %#x-%#x" % (hi, nxt, lo, hi))
    before = [name for a, name in text if a < lo]
    if lo % 16384 and before and before[-1] in program:
        bad.append("range %#x-%#x starts off a 16 KiB boundary right after the program's %s" % (lo, hi, before[-1]))
print("\n".join(bad))
sys.exit(1 if bad else 0)
