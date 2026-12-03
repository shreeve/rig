#!/usr/bin/env python3
"""Check Rig's floats against an exact reference: src/fp (the shortest
printer behind `print` of a float and `math.shortest`, and its parser),
Zig std's parseFloat (behind `text.parse_float` and the compiler's
reading of literals) and `{e}`, for f16, f32, f64, f80, and f128; and
Rig itself: `print` and `math.shortest` of a Float, `print` of an F32,
`text.parse_float`, and float literals.

The reference is exact arithmetic on fractions, written here from the
definitions alone:

  parse     the float nearest the text's value, ties to the even
            mantissa; beyond the largest float (past its half-way point
            to the next power of two) it is infinite, and below half the
            least subnormal it is zero. Text the grammar below does not
            accept is an error. For f64 it is checked in turn against
            Python's float() and C's strtod.
  shortest  the fewest significant digits whose value parses back to the
            float (an end of the rounding interval counts when the
            float's mantissa is even), and of those the one nearest the
            float, ties to even; for f64, Python's repr too.
  print     the shortest digits laid out as STD.md says `print` writes a
            float, which Python's float() must read back as the float;
            `nan` for a NaN of either sign, `inf` and `-inf`.
  literal   Rig programs whose literals are the printed floats and
            decimals near ties, some with `_`: each, as written, negated,
            times 1.0, and as a type parameter's literal (Float and F32),
            must be the float nearest it, and compared with a type
            parameter's value (`x == lit`, `x < lit`) it is of that type; one past the largest float's
            tie must be rejected. A program that does not build is split
            until the literal Rig rejects is found and reported.

The grammar Zig documents for parseFloat: an optional sign, then `inf`,
`infinity`, or `nan` in any case, or decimal digits with an optional
point and fraction (at least one digit in all) and an optional exponent
(`e`, an optional sign, digits), or `0x` hex digits with an optional
point and fraction and an optional `p` exponent; `_` may stand between
two digits of the same run. `text.parse_float`'s (STD.md) allows no `_`
and no hex, and is `ParseError.overflow` past the largest float.

The inputs are generated from a seed, so a run is the same every time:
random bit patterns, each type's edges (zero, the least subnormal, the
least normal, the largest float, the powers of two), the exact
half-way points between neighbours and decimals one unit beside them at
17 to 45 digits, the same half-way points with hundreds of digits and a
last nonzero digit far out, huge and tiny exponents, signs, underscores,
hex floats, and malformed text.

usage: tools/fp-diff.py [zig] [rig] [-n N] [--literals N] [--seed S] [--keep DIR] [--show-known]
  zig, rig       the parts to run (default both): zig builds
                 tools/fp_diff.zig (ReleaseSafe, -j1) on src/fp; rig builds
                 tools/fp_diff.rig with $RIG (default bin/rig, --release)
                 and runs the literal programs with `rig run`
  -n N           random cases per type and kind (default 20000; a twentieth
                 for f80 and f128, whose near-tie parses take ~1 ms)
  --literals N   printed floats read back as literals (default 4000)
  --seed S       the generator's seed (default 1)
  --keep D       leave the drivers' input, output, and programs in D

  --show-known   list the differences that are Zig's alone (below)

It prints each mismatch and a count per part, type, and kind; exit
status 1 when any case differs but those that are Zig's alone:
std.parseFloat for f16 and f80, which Rig never calls (it has no F16 or
F80 and reads text only as f32, f64, and f128). Zig 0.17's rounds some
f16 ties up (`2.98023223876953125e-8`, half the least subnormal, gives 1
where ties to even give 0) and `33662849863649052431e-22` to the
farther f80; src/fp gets them right. They are counted apart. The zig
part's default run takes about 6 minutes on one CPU, the rig part's
about 4.
"""
import argparse, ctypes, os, random, re, struct, subprocess, sys, tempfile
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.set_int_max_str_digits(0)

# width: (precision with the leading bit, exponent bits, explicit leading bit)
FORMATS = {16: (11, 5, False), 32: (24, 8, False), 64: (53, 11, False),
           80: (64, 15, True), 128: (113, 15, False)}

class Fmt:
    def __init__(self, width):
        self.width = width
        self.p, self.ebits, self.explicit = FORMATS[width]
        self.bias = (1 << (self.ebits - 1)) - 1
        self.emin = 1 - self.bias
        self.emax = self.bias
        self.mbits = self.p if self.explicit else self.p - 1
        self.inf = ((1 << self.ebits) - 1) << self.mbits | ((1 << 63) if self.explicit else 0)
        self.sign = 1 << (width - 1)

    def encode(self, n, e):
        """The bits of n * 2^(e - p + 1), n < 2^p, normalized or subnormal."""
        if n == 0: return 0
        if n < 1 << (self.p - 1):
            assert e == self.emin
            return n
        field = n if self.explicit else n - (1 << (self.p - 1))
        return (e + self.bias) << self.mbits | field

    def decode(self, bits):
        """(negative, n, e) of a finite float: |f| = n * 2^(e - p + 1)."""
        neg = bool(bits & self.sign)
        biased = (bits >> self.mbits) & ((1 << self.ebits) - 1)
        field = bits & ((1 << self.mbits) - 1)
        if self.explicit: field &= (1 << 63) - 1
        if biased == 0: return neg, field, self.emin
        return neg, field | (1 << (self.p - 1)), biased - self.bias

    def finite(self, bits):
        return (bits >> self.mbits) & ((1 << self.ebits) - 1) != (1 << self.ebits) - 1

    def value(self, n, e):
        return Fraction(n) * pow2(e - self.p + 1)

    def nearest(self, x):
        """The bits of the float nearest x >= 0, ties to even."""
        if x == 0: return 0
        e = max(floor_log2(x), self.emin)
        n = round_even(x / pow2(e - self.p + 1))
        if n == 1 << self.p:
            n >>= 1
            e += 1
        if e > self.emax: return self.inf
        return self.encode(n, e)

def pow2(k):
    return Fraction(1 << k) if k >= 0 else Fraction(1, 1 << -k)

def pow10(k):
    return Fraction(10 ** k) if k >= 0 else Fraction(1, 10 ** -k)

def floor_log2(x):
    a, b = x.numerator, x.denominator
    k = a.bit_length() - b.bit_length()
    if (a << max(0, -k)) < (b << max(0, k)): k -= 1
    return k

def floor_log10(x):
    k = int((floor_log2(x)) * 0.30102999566398) - 2
    while pow10(k + 1) <= x: k += 1
    while pow10(k) > x: k -= 1
    return k

def round_even(x):
    n, r = divmod(x.numerator, x.denominator)
    twice = 2 * r
    if twice > x.denominator or (twice == x.denominator and n & 1): n += 1
    return n

def ceil_frac(x):
    return -((-x.numerator) // x.denominator)

# ---- The reference -------------------------------------------------------

DEC = re.compile(r'([0-9](?:_?[0-9])*)?(?:\.([0-9](?:_?[0-9])*)?)?(?:[eE]([+-]?[0-9](?:_?[0-9])*))?\Z')
HEX = re.compile(r'0[xX]([0-9a-fA-F](?:_?[0-9a-fA-F])*)?(?:\.([0-9a-fA-F](?:_?[0-9a-fA-F])*)?)?(?:[pP]([+-]?[0-9](?:_?[0-9])*))?\Z')

def ref_parse(fmt, text):
    """The bits the grammar and exact rounding give, or None for an error."""
    neg = text[:1] == "-"
    body = text[1:] if text[:1] in "+-" else text
    low = body.lower()
    if low in ("inf", "infinity"): return fmt.inf | (fmt.sign if neg else 0)
    if low == "nan": return "nan"
    m = HEX.match(body)
    if m and (m.group(1) or m.group(2)):
        whole, frac, exp = (g.replace("_", "") if g else "" for g in m.groups())
        digits = whole + frac
        n = int(digits, 16) if digits else 0
        shift = int(exp or "0") - 4 * len(frac)
        return signed(fmt, neg, exact(fmt, n, shift, 2))
    if body[:2].lower() == "0x": return None
    m = DEC.match(body)
    if m and (m.group(1) or m.group(2)):
        whole, frac, exp = (g.replace("_", "") if g else "" for g in m.groups())
        n = int((whole + frac) or "0")
        shift = int(exp or "0") - len(frac)
        return signed(fmt, neg, exact(fmt, n, shift, 10))
    return None

def signed(fmt, neg, bits):
    return bits | (fmt.sign if neg else 0)

def exact(fmt, n, shift, base):
    """The float nearest n * base^shift."""
    if n == 0: return 0
    # Out of every type's range by far: skip the huge fraction.
    mag = (len(str(n)) + shift) if base == 10 else (n.bit_length() + shift) * 0.302
    if mag > 5000: return fmt.inf
    if mag < -5100: return 0
    return fmt.nearest(n * (pow10(shift) if base == 10 else pow2(shift)))

def ref_shortest(fmt, bits):
    """(digits, exponent) of the shortest decimal that reads back as the
    finite, nonzero float `bits`: digits * 10^exponent, no trailing zero."""
    _, n, e = fmt.decode(bits)
    v = fmt.value(n, e)
    up = fmt.value(n + 1, e)
    if n == 1 << (fmt.p - 1) and e > fmt.emin:
        down = v - pow2(e - fmt.p)
    else:
        down = fmt.value(n - 1, e)
    lo, hi = (v + down) / 2, (v + up) / 2
    inclusive = n % 2 == 0
    top = floor_log10(hi)
    for nd in range(1, 60):
        k = top - nd + 1
        u = pow10(k)
        clo, chi = ceil_frac(lo / u), (hi / u).__floor__()
        if not inclusive:
            if clo * u == lo: clo += 1
            if chi * u == hi: chi -= 1
        if clo <= chi:
            c = min(max(round_even(v / u), clo), chi)
            while c % 10 == 0:
                c //= 10
                k += 1
            return c, k
    raise AssertionError("no shortest for %x" % bits)

def from_e_text(t):
    """(digits, exponent) of Zig's `{e}` text, `1.2345e3`."""
    mant, _, exp = t.lstrip("-").partition("e")
    whole, _, frac = mant.partition(".")
    c = int(whole + frac)
    k = int(exp) - len(frac)
    while c and c % 10 == 0:
        c //= 10
        k += 1
    return c, k

def from_repr(f):
    """(digits, exponent) of Python's repr of a finite, nonzero float."""
    t = repr(abs(f))
    mant, _, exp = t.partition("e")
    whole, _, frac = mant.partition(".")
    frac = frac.rstrip("0")
    c = int(whole + frac)
    k = int(exp or "0") - len(frac)
    while c % 10 == 0:
        c //= 10
        k += 1
    return c, k

_libc = ctypes.CDLL(None)
_libc.strtod.restype = ctypes.c_double
_libc.strtod.argtypes = (ctypes.c_char_p, ctypes.POINTER(ctypes.c_char_p))

def strtod(t):
    return _libc.strtod(t.encode(), None)

# ---- Inputs --------------------------------------------------------------

def dec_text(x, digits=None):
    """The exact decimal text of the fraction x >= 0, which ends (x is m / 2^k)."""
    if x == 0: return "0"
    d = x.denominator
    k = d.bit_length() - 1
    assert d == 1 << k
    m = x.numerator * 5 ** k  # x = m * 10^-k
    return "%de-%d" % (m, k) if k else "%d" % m

def random_bits(rnd, fmt):
    while True:
        b = rnd.getrandbits(fmt.width)
        if fmt.explicit:
            b = b | (1 << 63) if (b >> 64) & 0x7FFF else b & ~(1 << 63)
        if fmt.finite(b) and b & ~fmt.sign: return b

def edge_bits(fmt):
    out = [1, 2, 3, (1 << fmt.mbits) - 1 if not fmt.explicit else (1 << 63) - 1]
    for e in range(fmt.emin, fmt.emax + 1, max(1, (fmt.emax - fmt.emin) // 300)):
        for n in ((1 << (fmt.p - 1)), (1 << (fmt.p - 1)) + 1, (1 << fmt.p) - 1):
            out.append(fmt.encode(n, e))
    for n in ((1 << (fmt.p - 1)), (1 << fmt.p) - 1, (1 << fmt.p) - 2):
        out.append(fmt.encode(n, fmt.emax))
        out.append(fmt.encode(n, fmt.emin))
    if fmt.width == 64:  # whole numbers and powers of ten
        for k in range(1, 400):
            out.append(fmt.nearest(Fraction(10) ** k) if k < 309 else 1)
            out.append(fmt.nearest(Fraction(1, 10 ** k)))
    return [b for b in out if b and fmt.finite(b)]

def parse_inputs(rnd, fmt, n):
    out = []
    def add(t): out.append(t)
    for b in edge_bits(fmt) + [random_bits(rnd, fmt) for _ in range(n)]:
        _, m, e = fmt.decode(b)
        v = fmt.value(m, e)
        sign = rnd.choice(("", "-", "+")) if rnd.random() < 0.5 else ""
        add(sign + dec_text(v))
        up = fmt.value(m + 1, e)
        half = (v + up) / 2
        h = dec_text(half)
        add(sign + h)
        # Beside the half-way point: cut to k digits, and one unit up.
        digits, _, exp = h.partition("e")
        exp = int(exp or "0")
        for k in (17, 18, 19, 20, 21, 25, 40, 45):
            if len(digits) > k:
                cut = digits[:k]
                e10 = exp + len(digits) - k
                add("%s%se%d" % (sign, cut, e10))
                add("%s%de%d" % (sign, int(cut) + 1, e10))
        # The half-way point with a nonzero digit far out (just above
        # it) or zeros (exactly it), and its digits behind a point.
        if rnd.random() < 0.1:
            z = "0" * rnd.randint(1, 700)
            add("%s%s%s1e%d" % (sign, digits, z, exp - len(z) - 1))
            add("%s%s%s0e%d" % (sign, digits, z, exp - len(z) - 1))
            add("%s0.%s%s" % (sign, "0" * rnd.randint(0, 30), digits) + "e%d" % (exp + len(digits)))
    for t in JUNK + SPECIAL:
        add(t)
    for _ in range(n // 10):
        add(random_text(rnd))
    return out

JUNK = ["", "+", "-", ".", "+.", "-.", "e", "e1", ".e1", "1e", "1e+", "1e-", "1.e", "1..2", "1.2.3",
        "--1", "+-1", "-+1", " 1", "1 ", "1\t", "1x", "1d", "1f", "1e1.5", "1e1e1", "0x", "0x.", "0x.p1",
        "0xp1", "0x1p", "0x1p+", "0x1.8", "0X1P-2", "0x1.8p1", "-0x1p-1074", "0x1.fffffffffffffp1023",
        "0x1.fffffffffffff8p1023", "0x1.fffffffffffff7ffp1023", "0xg", "1_000", "1__000", "_1", "1_",
        "1_.5", "1._5", "1.5_", "1e_5", "1e5_", "1e1_0", "0x1_0p0", "0x_1p0", "in", "infinit", "infinityy",
        "INF", "-Inf", "+iNfInItY", "nan", "NaN", "-nan", "+NAN", "nan(1)", "nanq", "snan", "1e+-1",
        "١", "½", "1 ", "0e", "00", "007", "0.", ".0", "-.5", "+5.", "1e0000000000000000000001",
        "1e-0000000000000000000001", "1e99999999999999999999", "1e-99999999999999999999",
        "0e99999999999999999999", "0.0000000000000000000000000000000000000001e40",
        "123456789012345678901234567890e-30", "1" + "0" * 400 + "e-400", "0." + "0" * 400 + "1e401"]

SPECIAL = ["4.9406564584124654e-324", "2.4703282292062327e-324", "2.4703282292062328e-324",
           "2.47032822920623272088e-324", "2.2250738585072011e-308", "2.2250738585072012e-308",
           "1.7976931348623157e308", "1.7976931348623158e308", "1.7976931348623159e308",
           "179769313486231580793728971405303415079934132710037826936173778980444968292764750946649017977587207096330286416692887910946555547851940402630657488671505820681908902000708383676273854845817711531764475730270069855571366959622842914819860834936475292719074168444365510704342711559699508093042880177904174497791.9999999999",
           "65504", "65519.99999", "65520", "6e-8", "5.960464477539063e-8", "2.9802322387695312e-8",
           "2.98023223876953125e-8", "2.9802322387695313e-8", "3.4028235e38", "3.40282356779733661637539395458142568448e38",
           "3.4028235677973366e38", "1.40129846e-45", "7.00649232e-46", "7.006492321624085354618647916449580656401309709382578858785341419448955413429303e-46",
           "9007199254740993", "9007199254740993.0000000000000000000000001", "9007199254740992.9999999999999999999",
           "0.1", "0.2", "0.3", "1e23", "8.589973e9", "1.18973149535723176502e4932", "1.18973149535723176508575932662800702e4932",
           "3.6451995318824746025e-4951", "6.475175119438025110924438958227646552e-4966"]

def random_text(rnd):
    alphabet = "0123456789" * 3 + ".eE+-_xXpPinfaINFA "
    return "".join(rnd.choice(alphabet) for _ in range(rnd.randint(1, 12)))

# ---- Rig ---------------------------------------------------------------

F64, F32 = Fmt(64), Fmt(32)

def layout(neg, c, k):
    """Rig's text of digits c * 10^k (STD.md, "print"): decimal from 1e-6
    to below 1e21, with at least one digit after the point; else the
    digits with an exponent."""
    d = str(c)
    n = k + len(d)  # the value is 0.d * 10^n
    if len(d) <= n <= 21: t = d + "0" * (n - len(d)) + ".0"
    elif 0 < n <= 21: t = d[:n] + "." + d[n:]
    elif -6 < n <= 0: t = "0." + "0" * -n + d
    else: t = d[0] + ("." + d[1:] if len(d) > 1 else "") + "e%d" % (n - 1)
    return ("-" if neg else "") + t

def ref_print(fmt, bits):
    neg = bool(bits & fmt.sign)
    if not fmt.finite(bits):
        if bits & ((1 << fmt.mbits) - 1) & ~(1 << 63 if fmt.explicit else 0): return "nan"
        return "-inf" if neg else "inf"
    if bits & ~fmt.sign == 0: return "-0.0" if neg else "0.0"
    return layout(neg, *ref_shortest(fmt, bits))

RIG_FLOAT = re.compile(r'[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?\Z')

def ref_parse_float(t):
    """text.parse_float's result (STD.md): bits, "nan", or the error."""
    body = t[1:] if t[:1] in "+-" else t
    if body.lower() in ("inf", "infinity", "nan"):
        return ref_parse(F64, t)
    if not RIG_FLOAT.match(t): return "ParseError.invalid"
    b = ref_parse(F64, t)
    if b & ~F64.sign == F64.inf: return "ParseError.overflow"
    return b

RIG_JUNK = ["0x10", "-0x1p3", "1_0", "1.5_", " 1", "1 ", "\t1", "1e+5", "+.5e-3", "5.", "-5.e2", "infinity",
            "-INFINITY", "Infinity1", "nan", "-NaN", "1e310", "-1e310", "1.8e308", "1.7976931348623158e308",
            "1.7976931348623159e308", "4e-324", "2e-324", "3e-324", "-2.4703282292062328e-324"]

def f64_bits(rnd, n):
    out = edge_bits(F64) + [random_bits(rnd, F64) for _ in range(n)]
    out += [b | F64.sign for b in out[: len(out) // 2]]
    return out + [0, F64.sign, F64.inf, F64.inf | F64.sign, F64.inf | 1, F64.inf | (1 << 51) | F64.sign]

def rig_part(a, tmp, rnd):
    """print and math.shortest of Float and F32, text.parse_float, and
    the printed text read back as a Rig literal."""
    rig = os.environ.get("RIG", os.path.join(ROOT, "bin", "rig"))
    exe = os.path.join(tmp, "fp_diff_rig")
    subprocess.run([rig, "build", "--release", "-o", exe, os.path.join(HERE, "fp_diff.rig")], cwd=tmp, check=True)
    lines, checks = [], []
    for b in f64_bits(rnd, a.n):
        lines.append("w %d" % (b - (1 << 64) if b >> 63 else b))
        checks.append(("print", F64, b))
    f32_special = [F32.inf, F32.inf | 1, F32.inf | (1 << 22), F32.inf | (1 << 22) | 5]
    for b in edge_bits(F32) + f32_special + [random_bits(rnd, F32) for _ in range(a.n)]:
        for x in (b, b | F32.sign):
            lines.append("v %d" % (x - (1 << 32) if x >> 31 else x))
            checks.append(("print", F32, x))
    for t in parse_inputs(rnd, F64, a.n) + RIG_JUNK:
        if "\n" in t or "\r" in t: continue
        lines.append("p " + t)
        checks.append(("parse_float", F64, t))
    inp = os.path.join(tmp, "rig-input.txt")
    with open(inp, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    out = lines_of(subprocess.run([exe, inp], capture_output=True, check=True).stdout)
    assert len(out) == len(checks), (len(out), len(checks))
    results = []
    printed = []
    for (kind, fmt, x), got in zip(checks, out):
        problems = []
        if kind == "print":
            want = ref_print(fmt, x)
            parts = got.split(" ")
            if parts[0] != want: problems.append("print gives %s, want %s" % (parts[0], want))
            if fmt.width == 64:
                if fmt.finite(x):
                    neg = bool(x & fmt.sign)
                    c, k = ref_shortest(fmt, x) if x & ~fmt.sign else (0, 0)
                    w = "%s %d %d" % ("true" if neg else "false", c, k)
                    if " ".join(parts[1:]) != w: problems.append("math.shortest gives %s, want %s" % (" ".join(parts[1:]), w))
                    if struct.unpack("<Q", struct.pack("<d", float(parts[0])))[0] != x:
                        problems.append("Python reads %s back as another float" % parts[0])
                    printed.append((parts[0], x))
                elif parts[1:] != ["none"]:
                    problems.append("math.shortest gives %s, want none" % " ".join(parts[1:]))
            elif fmt.finite(x):
                printed.append((parts[0] + ":F32", x))
        else:
            want = ref_parse_float(x)
            if want == "nan":
                if got.startswith("error") or F64.finite(int(got)): problems.append("gives %s, want a NaN" % got)
            elif isinstance(want, str):
                if got != "error " + want: problems.append("gives %s, want %s" % (got, want))
            elif got != str(want):
                problems.append("gives %s, want %d" % (got, want))
        results.append(("rig " + kind, fmt.width, repr(x) if kind == "parse_float" else "%x" % x, problems))
    # Every printed float, read back as a literal of a Rig program, and
    # decimals near ties: as written, negated, in arithmetic, and as a
    # type parameter's literal.
    lits = [(64 if not t.endswith(":F32") else 32, t.replace(":F32", ""), b) for t, b in printed if not t.startswith("-")]
    rnd.shuffle(lits)
    lits = lits[: a.literals]
    for fmt in (F64, F32):
        for t in parse_inputs(rnd, fmt, 200):
            # Rig's float literal: a point or an exponent, no leading zero,
            # and digits after a point; `_` only between digits.
            if RIG_FLOAT.match(t.replace("_", "")) and t[0] not in "+-" and len(t) < 80 \
                    and re.search("[.eE]", t) and not re.match("0[0-9]", t) \
                    and not re.search(r"\.($|[eE])", t) and not re.search(r"(^|[^0-9])_|_($|[^0-9])", t):
                lits.append((fmt.width, t, ref_parse(fmt, t.replace("_", ""))))
    # Some with `_` between their digits, which Zig's parseFloat misreads.
    for w, t, b in list(lits[-400:]):
        if "_" not in t and "e" not in t and len(t) > 20:
            lits.append((w, re.sub(r"([0-9]{3})(?=[0-9])", r"\1_", t), b))
    big = [(w, t, b) for w, t, b in lits if b & ~FORMATS_BY[w].sign == FORMATS_BY[w].inf]
    lits = [l for l in lits if l not in big]
    for i in range(0, len(lits), 500):
        results += literal_batch(rig, tmp, lits[i:i + 500], "%d" % (i // 500))
    # Past the half-way point beyond the largest float: rejected; and
    # past F32's in a type parameter's F32 instance.
    for w, t, b in big[:40]:
        results.append(literal_rejected(rig, tmp, w, t))
    wide = [t for w, t, b in lits if w == 64 and ref_parse(F32, t.replace("_", "")) & ~F32.sign == F32.inf]
    for t in wide[:20]:
        results.append(literal_rejected(rig, tmp, 32, t, generic=True))
    return results

FORMATS_BY = {64: F64, 32: F32}

def literal_program(lits):
    """A program printing the bits of each literal (width, text, bits) as
    written, negated, times 1.0, and through a type parameter, as Float
    and F32; and the bits it must print."""
    src, want = [], []
    both = [(w, t, b) for w, t, b in lits if w == 64 and ref_parse(F32, t.replace("_", "")) & ~F32.sign != F32.inf]
    if both:
        src.append("fun gen[T](one: T) -> [%d]T" % len(both))
        src.append("  [%s]" % ", ".join("one * " + t for _, t, _ in both))
        # Compared with a `T`, the literal is a `T` too: equal to itself.
        src.append("fun same[T](one: T) -> [%d]Bool" % len(both))
        src.append("  [%s]" % ", ".join("one * %s == %s and not (one * %s < %s)" % (t, t, t, t) for _, t, _ in both))
    src.append("sub main()")
    for w, name in ((64, "Float"), (32, "F32")):
        group = [(t, b) for v, t, b in lits if v == w]
        if not group: continue
        fmt = FORMATS_BY[w]
        for form, value in (("%s", lambda b: b), ("-%s", lambda b: b ^ fmt.sign), ("%s * 1.0", lambda b: b)):
            src.append("  xs%d: [%d]%s = [%s]" % (len(want), len(group), name, ", ".join(form % t for t, _ in group)))
            src.append("  for x in xs%d\n    print(x.to_bits())" % len(want))
            want += [(w, form % t, value(b)) for t, b in group]
    if both:
        src.append("  for g in gen(1.0)\n    print(g.to_bits())")
        want += [(64, "gen[Float] " + t, b) for _, t, b in both]
        src.append("  for g in gen(F32(1.0))\n    print(g.to_bits())")
        want += [(32, "gen[F32] " + t, ref_parse(F32, t.replace("_", ""))) for _, t, _ in both]
        for name, one in (("Float", "1.0"), ("F32", "F32(1.0)")):
            src.append("  for k in same(%s)\n    print(1 if k else 0)" % one)
            want += [(64 if name == "Float" else 32, "same[%s] %s == %s" % (name, t, t), 1) for _, t, _ in both]
    return "\n".join(src) + "\n", want

def literal_batch(rig, tmp, lits, tag):
    """Run `literal_program` of `lits`; when it does not build, split it,
    down to the one literal Rig rejects, which is reported."""
    src, want = literal_program(lits)
    path = os.path.join(tmp, "literals%s.rig" % tag)
    with open(path, "w") as f:
        f.write(src)
    r = subprocess.run([rig, "run", path], capture_output=True, cwd=tmp)
    if r.returncode != 0:
        if len(lits) > 1:
            h = len(lits) // 2
            return literal_batch(rig, tmp, lits[:h], tag + "a") + literal_batch(rig, tmp, lits[h:], tag + "b")
        w, t, _ = lits[0]
        err = [l for l in r.stderr.decode().splitlines() if "error" in l][:1]
        return [("rig literal", w, t, ["rejected: %s" % (err[0] if err else r.stderr.decode()[-300:])])]
    out = lines_of(r.stdout)
    if len(out) != len(want):
        return [("rig literal", 64, path, ["prints %d lines, want %d" % (len(out), len(want))])]
    return [("rig literal", w, t, [] if int(got) == b else ["is false" if t.startswith("same[") else "reads as bits %x, want %x" % (int(got), b)])
            for (w, t, b), got in zip(want, out)]

def literal_rejected(rig, tmp, w, t, generic=False):
    """A literal past the largest float of its type must be rejected, also
    as a type parameter's literal in an F32 instance (`generic`)."""
    path = os.path.join(tmp, "big.rig")
    with open(path, "w") as f:
        if generic:
            f.write("fun g[T](x: T) -> T\n  x + %s\n\nsub main()\n  print(g(F32(1.0)))\n" % t)
        else:
            f.write("sub main()\n  x: %s = %s\n  print(x)\n" % ("Float" if w == 64 else "F32", t))
    r = subprocess.run([rig, "check", path], capture_output=True, cwd=tmp)
    ok = r.returncode != 0 and any(m in r.stderr for m in (b"too large", b"does not fit", b"past `F32`'s range"))
    return ("rig literal range", w, ("g[F32] " if generic else "") + t, [] if ok else ["accepted, though it is past the largest float"])

def lines_of(stdout):
    out = stdout.decode().split("\n")
    return out[:-1] if out and out[-1] == "" else out

# ---- Running -------------------------------------------------------------

def build(tmp):
    exe = os.path.join(tmp, "fp_diff")
    subprocess.run(["zig", "build-exe", "-j1", "-OReleaseSafe", "--dep", "fp",
                    "-Mroot=" + os.path.join(HERE, "fp_diff.zig"),
                    "-Mfp=" + os.path.join(ROOT, "src", "fp", "fp.zig"),
                    "--name", "fp_diff", "--cache-dir", os.path.join(tmp, "cache")],
                   cwd=tmp, check=True)
    return exe

def zig_part(a, tmp, rnd):
    """src/fp and Zig std, for every float type."""
    exe = build(tmp)
    lines, checks = [], []
    for width in FORMATS:
        fmt = Fmt(width)
        n = a.n if width <= 64 else a.n // 20  # their near-tie parses take ~1 ms
        for t in parse_inputs(rnd, fmt, n):
            if "\n" in t: continue
            lines.append("p%d %s" % (width, t))
            checks.append(("parse", fmt, t))
        for b in edge_bits(fmt) + [random_bits(rnd, fmt) for _ in range(n)]:
            lines.append("s%d %x" % (width, b))
            checks.append(("shortest", fmt, b))
    inp = os.path.join(tmp, "input.txt")
    with open(inp, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    out = lines_of(subprocess.run([exe, inp], capture_output=True, check=True).stdout)
    assert len(out) == len(checks), (len(out), len(checks))
    results = []
    for (kind, fmt, x), got in zip(checks, out):
        problems = []
        if kind == "parse":
            want = ref_parse(fmt, x)
            fp_bits, std_bits = got.split(" ")
            for who, g in (("fp.parse", fp_bits), ("std.parseFloat", std_bits)):
                if want is None:
                    if g != "err": problems.append("%s accepts it: %s, the grammar does not" % (who, g))
                elif g == "err":
                    problems.append("%s rejects it; want %x" % (who, want if want != "nan" else 0))
                elif want == "nan":
                    if fmt.finite(int(g, 16)): problems.append("%s gives %s, want a NaN" % (who, g))
                elif int(g, 16) != want:
                    problems.append("%s gives %s, want %x" % (who, g, want))
            if fmt.width == 64 and isinstance(want, int) and DEC.match(x.lstrip("+-")) and "_" not in x:
                # The reference itself, against Python's float() and C's strtod.
                for who, f in (("Python float()", float), ("strtod", strtod)):
                    got_ref = struct.unpack("<Q", struct.pack("<d", f(x)))[0]
                    if got_ref != want: problems.append("%s gives %x, the reference %x" % (who, got_ref, want))
        else:
            m, e, text = got.split(" ")
            want = ref_shortest(fmt, x)
            if (int(m), int(e)) != want:
                problems.append("fp.shortest gives %se%s, want %de%d" % (m, e, want[0], want[1]))
            if from_e_text(text) != want:
                problems.append("std {e} gives %s, want %de%d" % (text, want[0], want[1]))
            if fmt.width == 64:
                f = struct.unpack("<d", struct.pack("<Q", x))[0]
                if from_repr(f) != want:
                    problems.append("Python repr gives %r, the reference %de%d" % (f, want[0], want[1]))
        results.append((kind, fmt.width, repr(x) if kind == "parse" else "%x" % x, problems))
    return results

def zig_only(kind, width, problem):
    """Whether a difference is Zig's alone: std.parseFloat for f16 or f80,
    which Rig never calls (it has no F16 or F80, and reads text only as
    f32, f64, and f128). Zig 0.17's rounds some f16 ties up
    (`2.98023223876953125e-8` gives 1, want 0) and an f80 number to the
    farther float (`33662849863649052431e-22`); src/fp gets them right."""
    return kind == "parse" and width in (16, 80) and problem.startswith("std.parseFloat")

def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("parts", nargs="*", choices=("zig", "rig"), default=[])
    ap.add_argument("-n", type=int, default=20000)
    ap.add_argument("--literals", type=int, default=4000)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--keep")
    ap.add_argument("--max-show", type=int, default=40)
    ap.add_argument("--show-known", action="store_true", help="list the differences that are Zig's alone")
    a = ap.parse_args()
    tmp = a.keep or tempfile.mkdtemp(prefix="fp-diff-")
    os.makedirs(tmp, exist_ok=True)
    results = []
    for part in a.parts or ("zig", "rig"):
        rnd = random.Random("%d-%s" % (a.seed, part))
        results += (zig_part if part == "zig" else rig_part)(a, tmp, rnd)
    counts, bad, known = {}, [], []
    for kind, width, x, problems in results:
        c = counts.setdefault((kind, width), [0, 0, 0])
        c[0] += 1
        mine = [p for p in problems if not zig_only(kind, width, p)]
        theirs = [p for p in problems if zig_only(kind, width, p)]
        if mine:
            c[1] += 1
            bad.append("%s f%d %s: %s" % (kind, width, x, "; ".join(mine)))
        if theirs:
            c[2] += 1
            known.append("%s f%d %s: %s" % (kind, width, x, "; ".join(theirs)))
    for b in bad[:a.max_show]:
        print(b)
    if len(bad) > a.max_show: print("... and %d more" % (len(bad) - a.max_show))
    if a.show_known:
        for k in known: print("known, Zig's alone:", k)
    for (kind, width), (n, k, z) in sorted(counts.items()):
        print("%-18s f%-3d %7d cases, %d differ%s" % (kind, width, n, k, ", %d Zig's alone (--show-known)" % z if z else ""))
    if not a.keep: subprocess.run(["rm", "-rf", tmp])
    sys.exit(1 if bad else 0)

if __name__ == "__main__":
    main()
