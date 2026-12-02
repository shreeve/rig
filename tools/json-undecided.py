#!/usr/bin/env python3
"""Every JSON number of 19 digits or fewer, m * 10^q, that std.json's two
Eisel-Lemire forms (normal_float_bits, eisel_lemire in std/json.rig) both
leave undecided, so that `decimal_to_float` gives `none`; exact, not
sampled. eisel_lemire gives up only for q outside [-27, 55], when its low
word is all ones, so with w = m << lz (normalized) and P the 128-bit table
value of 5^q, either
  A. its high word's low 9 bits are all ones and the next 64 bits of the
     product too: w*P mod 2^137 >= 2^137 - 2^64. For each q and lz the
     least such m is found by the Euclid-like search for the least x with
     (A*x + B) mod M in [L, R] (`first`), checked against brute force by
     --check; or
  B. the first product's low word alone is all ones: w * HI mod 2^64 ==
     2^64 - 1, which fixes w as -1/HI mod 2^64 (HI odd).
Each candidate is then run through a direct port of both functions.

usage: tools/json-undecided.py [--check]    (from the repository root)
"""
import re, sys
import os
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'std', 'json.rig')).read()
def table(name):
    body = src[src.index(name + ': [651]U64 = ['):]
    body = body[:body.index(']\n')]
    return [int(h, 16) for h in re.findall(r'0x[0-9a-fA-F]+', body)]
HI, LO = table('POW5_HI'), table('POW5_LO')
assert len(HI) == len(LO) == 651
M64 = (1 << 64) - 1

def g(A, M, l, r):
    """Least x >= 0 with l <= A*x mod M <= r (0 <= l <= r < M), or None."""
    if l == 0: return 0
    A %= M
    if A == 0: return None
    x = (l + A - 1) // A
    if A * x <= r: return x
    y = g(M % A, A, (-r) % A, (-l) % A)
    if y is None: return None
    return (l + M * y + A - 1) // A

def first(A, B, M, L, R):
    """Least x >= 0 with L <= (A*x + B) mod M <= R."""
    lo, hi = (L - B) % M, (R - B) % M
    if lo <= hi: return g(A, M, lo, hi)
    c = [v for v in (g(A, M, lo, M - 1), g(A, M, 0, hi)) if v is not None]
    return min(c) if c else None

def clz(x): return 64 - x.bit_length()

def eisel_lemire(m, q):
    if m == 0 or q < -342: return 0
    if q > 308: return 'inf'
    lz = clz(m); w = (m << lz) & M64; i = q + 342
    first_ = w * HI[i]; hi = first_ >> 64; lo = first_ & M64
    if hi & 0x1FF == 0x1FF:
        second = (w * LO[i]) >> 64
        lo2 = (lo + second) & M64
        if second > lo2: hi += 1
        lo = lo2
    if lo == M64 and (q < -27 or q > 55): return None
    return 'bits'

def normal_none(m, q):
    if not (m != 0 and -307 < q < 288): return True   # not tried: goes on to eisel_lemire
    lz = clz(m); w = (m << lz) & M64; i = q + 342
    p = w * HI[i]; hi = p >> 64
    if (hi + 1) & 0x1FE == 0:
        lo = p & M64
        nxt = (lo + ((w * LO[i]) >> 64)) & M64
        if nxt == 0 or nxt == M64: return True
    return False

M = 1 << 137
L, R = M - (1 << 64), M - 1
hits = []
for q in list(range(-342, -27)) + list(range(56, 309)):
    P = (HI[q + 342] << 64) | LO[q + 342]
    for lz in range(64):
        mlo = 1 << (63 - lz)
        mhi = min((1 << (64 - lz)) - 1, 10**19 - 1)
        if mlo > mhi: continue
        A = (P << lz) % M
        x = first(A, A * mlo % M, M, L, R)
        if x is not None and mlo + x <= mhi:
            m = mlo + x
            ok = eisel_lemire(m, q) is None and normal_none(m, q)
            hits.append((q, lz, m, ok))
print("case A: %d m found" % len(hits))
for h in hits: print("  q=%d lz=%d m=%d reaches the fallback: %s" % h)

# Case B: eisel_lemire also gives up when hi's low 9 bits are not all ones
# but the first product's low word is: w * HI mod 2^64 == 2^64 - 1. That
# needs w odd (so lz = 0, w = m) and HI odd, and then w is the one value
# -1/HI mod 2^64. Check each such w directly.
b = 0
for q in list(range(-342, -27)) + list(range(56, 309)):
    H = HI[q + 342]
    if H % 2 == 0: continue
    w = (-pow(H, -1, 1 << 64)) % (1 << 64)
    if (1 << 63) <= w <= 10**19 - 1:
        b += 1
        r = (eisel_lemire(w, q), normal_none(w, q))
        if r[0] is None and r[1]: hits.append((q, 0, w, True))
print("case B: %d w in range" % b)
reach = [h for h in hits if h[3]]
print("reach the fallback: %d" % len(reach))
for q, lz, m, _ in reach: print("  %de%d" % (m, q))

if "--check" in sys.argv[1:]:
    import random
    r = random.Random(1)
    for t in range(200000):
        Mm = r.randint(2, 3000); A = r.randrange(Mm); B = r.randrange(Mm)
        L0 = r.randrange(Mm); R0 = r.randrange(L0, Mm)
        want = next((x for x in range(2 * Mm) if L0 <= (A * x + B) % Mm <= R0), None)
        assert first(A, B, Mm, L0, R0) == want
    print("check: `first` agrees with brute force on 200000 cases")
