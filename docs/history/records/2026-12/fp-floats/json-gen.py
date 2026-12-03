# JSON number texts for comparing std.json's floats with fp.parse.
# usage: gen.py SEED COUNT > file
import random, struct, sys
from decimal import Decimal, getcontext
getcontext().prec = 1200
seed, count = int(sys.argv[1]), int(sys.argv[2])
r = random.Random(seed)

def bits_to_f(u): return struct.unpack('<d', struct.pack('<Q', u))[0]

def digits(n):
    return str(r.randint(1, 9)) + ''.join(r.choice('0123456789') for _ in range(n - 1)) if n > 0 else '0'

def plain():
    sign = '-' if r.random() < 0.5 else ''
    k = r.choice([1, 2, 3, 5, 8, 12, 15, 16, 17, 18, 19, 19, 19, 20, 25, 40])
    d = digits(k)
    if r.random() < 0.6 and k > 1:
        p = r.randint(1, k - 1)
        num = d[:p] + '.' + d[p:]
    elif r.random() < 0.3:
        num = '0.' + '0' * r.randint(0, 20) + d
    else:
        num = d
    if r.random() < 0.6:
        e = r.choice([r.randint(-30, 30), r.randint(-350, 330), r.randint(-400, 400), r.randint(-27, 55)])
        num += r.choice('eE') + r.choice(['', '+', '-'] if e >= 0 else ['-']) + str(abs(e))
    return sign + num

def near_half():
    # a double's halfway point to its neighbour, cut to 15-19 significant
    # digits, and its neighbours in the last digit: the cases Eisel-Lemire
    # may not decide
    u = r.getrandbits(63)
    if (u >> 52) == 0x7ff: u &= ~(1 << 62)
    x = bits_to_f(u)
    y = bits_to_f(u + 1)
    mid = (Decimal(x) + Decimal(y)) / 2
    if mid == 0: return '0'
    s = '{:.{}e}'.format(mid, r.randint(14, 18))
    mant, exp = s.split('e')
    mant = mant.replace('.', '')
    last = int(mant[-1]) + r.choice([-1, 0, 0, 1])
    if 0 <= last <= 9: mant = mant[:-1] + str(last)
    e = int(exp) - (len(mant) - 1)
    sign = '-' if r.random() < 0.5 else ''
    return sign + mant.lstrip('0') + 'e' + str(e) if mant.lstrip('0') else '0'

def shortest():
    u = r.getrandbits(64)
    if (u >> 52) & 0x7ff == 0x7ff: u &= ~(1 << 62)
    return repr(bits_to_f(u)).replace('inf', '1e400')

out = sys.stdout
for i in range(count):
    k = i % 4
    t = plain() if k < 2 else near_half() if k == 2 else shortest()
    out.write(t + '\n')
