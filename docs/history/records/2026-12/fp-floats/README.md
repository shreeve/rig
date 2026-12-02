# Zig's coming fp, vendored (2026-12-02)

Zig's PR #37793 (codeberg.org/ziglang/zig/pulls/37793, head 8cd3c177014e,
merged into master 2026-12-02) replaces 0.17's Ryu (`lib/std/fmt/float.zig`)
and `lib/std/fmt/parse_float/` with `lib/std/fmt/fp.zig`, `fp_bigint.zig`,
`pow10_f64.zig` and `pow10_f128.zig`, on the algorithm of
research.swtch.com/fp (Marc Tiehuis, codeberg.org/tiehuis/zig-fp). It
deletes `std.fmt.float.binaryToDecimal` and its `Backend*_Tables`, which
`writeFloat` (src/runtime.zig) and `shortest_bits` (std/math.zig) called,
so Rig would not build on that Zig. The owner approved bringing it in
ahead of the upgrade.

## What changed

- `src/fp/`: the four files, upstream's text unchanged but for a header
  (the MIT notice, in full at the head of `fp.zig`) and one addition at
  the end of `fp.zig`, marked "Rig:": `pub fn shortest(f)`, the
  `Decimal` (`m`, `e`) that `render`'s shortest path computes before its
  layout (`Engine(F).short(unpack(f), ...)`). The upstream test blocks
  are kept and run in `zig build test`. Written beside the runtime as
  `rig/fp/` (`emit.fp_files`), imported as `rig.fp`.
- `writeFloat` and `shortest_bits` call `fp.shortest`; zero is handled
  before it, as Ryu's mantissa 0 was. `shortest_bits` no longer strips
  trailing zeros: `short` never returns one.
- `std.text.parse_float` stays on Zig 0.17's `parseFloat`. `fp.parse` is
  vendored but unused: it is slower on short integer text (below), and
  it moves over when it is at least as fast as Zig 0.17's `parseFloat` on every row, or at the Zig upgrade, with the integer rows fixed. This was first switched, then put back the same day
  (coordinator, 2026-12-02: no row may get slower).
- std.json keeps its own Eisel-Lemire (below).

## Byte identity

The harnesses hold the old functions (Ryu, Zig 0.17's `parseFloat`) and
the new side by side; `cmp.zig` copies `writeFloat` and `shortest_bits`
both ways and compares the text and the `U128`.

| Check | Inputs | Mismatches |
|---|---:|---:|
| writeFloat, every F32 bit pattern (burst, 64 mete tasks) | 4,294,967,296 | 0 |
| writeFloat and shortest_bits, random F64 (a third raw bits, a third short decimals, a third integers; 64 seeds) | 17,179,869,184 | 0 |
| F64: every exponent's extremes and neighbours of 2^k, every integer to 2^24, 17 neighbours of each 1eN | 16,820,881 | 0 |
| writeFloat, every F16 | 65,536 | 0 |
| parse_float, random text (malformed, 0 to 800 digits, runs of 0s and 9s, exponents to 99999, perturbed halfway points; 64 seeds) | 1,280,000,000 | 0 |
| parse_float, every number in the 17 corpus files | 541,030 | 0 |
| writeFloat, random F128 (not a Rig type) | 100,000,000 | 12 |

The F128 differences are Ryu's: for example `0x407b15756d558d2930f6ca14ce6b4df9`
is exactly 23050366945349879183806443392946114560, whose 35 digits round
to `...6115`; fp writes `...6115`, Ryu `...6114`. Rig has no F128.

Rig's own float tests (types-float, runtime-print, std-text, std-misc,
the doc examples) pass in the core suite. `zig build test` checks
`fp.shortest` against fixed values at the edges (the least subnormal and
normal, the largest finite, trailing zeros, F16 to F128) and against
`render`'s digits for 20,000 random floats of each type.

## Speed (Apple M5, Zig 0.17.0, ReleaseSafe, fastest of 21 interleaved rounds)

`wt.zig`, 100,000 values a set:

| Set | writeFloat old | new | | shortest_bits old | new | |
|---|---:|---:|---|---:|---:|---|
| F64 random bits | 44.83 ns | 43.17 | 3.8% faster | 11.52 | 7.64 | 51% faster |
| F64 short decimals | 37.45 | 28.36 | 32% faster | 22.65 | 9.99 | 127% faster |
| F64 integers | 38.28 | 29.32 | 31% faster | 17.47 | 8.43 | 107% faster |
| F64 in [0,1) | 27.90 | 27.02 | 3.2% faster | 9.90 | 7.45 | 33% faster |
| F32 random bits | 41.19 | 39.00 | 5.6% faster | | | |

End to end, `fbench.rig` (`String.add` of a Float, `--release`, five
alternating runs of each binary, best of 15 rounds inside): random F64
44.4-45.5 ns to 43.1-43.6 (3.7% faster by median), short decimals
38.8-39.5 to 28.7-29.4 (33% faster). Most of writeFloat's time is now
its layout (`bufPrint` of the digits and `floatText`), not the digits.

`pf.zig`, `parse_float` with its checks, three runs; the slower row is
citm_catalog's nine-digit integers:

| Input | old | fp | |
|---|---:|---:|---|
| short decimals (`123.4567`) | 13.71-14.27 ns | 12.19-12.27 | 12-17% faster |
| shortest of random F64 | 25.0-25.5 | 23.4-23.8 | 7% faster |
| uniform [0,1) | 14.6-15.1 | 14.4-15.1 | level |
| over 19 digits | 40.2-41.5 | 34.6-35.9 | 13-16% faster |
| canada.json's numbers | 16.4 | 15.2-15.9 | 3-8% faster |
| marine_ik.json | 11.4-11.8 | 10.4-10.7 | 7-11% faster |
| mesh.json | 10.7-11.0 | 9.8-10.1 | 7-12% faster |
| citm_catalog.json | 7.2-7.5 | 7.7-8.0 | 3-9% slower |
| numbers.json | 13.5 | 12.7-13.0 | 4-6% faster |
| twitter.json | 8.5-9.3 | 8.2-8.5 | 3-13% faster |

## std.json

std.json parses a number's digits itself and turns `m * 10^q` into a
Float by Clinger's fast path, yyjson's one-multiply Eisel-Lemire, then
Rust's Eisel-Lemire, then `text.parse_float` for over 19 digits.
`fp.parse` takes text, so the swap is `slow_float` for every float
(`json_fp`), or after Clinger's path (`json_fphybrid`).

Correctness: `json-cmp.rig` compares `json.parse(line).float(0)` with
`text.parse_float(line)` (fp) bit for bit: 306,918 floats of the corpus
and 4,180,928 of `json-gen.py` (plain, near-halfway cut to 15-19 digits,
shortest), no mismatch.

Speed, `bench/json/bench-json`, MB/s, fastest of 20 interleaved runs:

| File | std.json | json_fp | json_fphybrid |
|---|---:|---:|---:|
| canada | 2141 | 886 | 894 |
| citm_catalog | 5626 | 5664 | 5661 |
| twitter | 4549 | 4483 | 4587 |
| mesh | 1478 | 890 | 1465 |
| marine_ik | 1655 | 1008 | 1660 |
| numbers | 2116 | 835 | 2090 |

No swap: std.json's path is 1.6-2.5 times as fast on the float-heavy
files. The change itself leaves std.json level: `bench/json/guard.py`
within 0.1% on all six files, and old against new (built by main's rig
and this branch's), fastest of 20 interleaved: twitter 4649/4661,
twitterescaped 3822/3823, canada 2267/2262, citm 5861/5905, gsoc
8228/8244, github_events 5292/5286, mesh 1498/1503, marine_ik 1683/1695,
numbers 2149/2140, all within 0.8% (measured with `parse_float` on
`fp.parse`, std.json's path past 19 digits; with it put back, the guard
is again within 0.1% on all six).

Noticed on the way: in `number`, when `decimal_to_float` gives `none`,
`slow_float(src[at..i])` reads the sign and `v = -v if negative` negates
again. Mushtak and Lemire (2023) prove Eisel-Lemire decides every input
of 19 digits or fewer, so that `none` is never reached.

## Size

At the final head, on the Mac, `--release`:

| | main | this branch |
|---|---:|---:|
| `bin/rig` | 11,855,968 | 12,004,016 (+148,048: the embedded text; `__text` the same) |
| prints a float, parses one, calls `math.shortest` | 501,608 | 501,608 |
| `fbench.rig` (prints floats only) | 496,224 | 496,216 |
| prints an Int only | 460,328 | 460,328 |

While `parse_float` was on `fp.parse` (d49295967), the first program was
478,280 bytes and std.json's bench programs 22,560 bytes smaller, both
from dropping Zig 0.17's `parse_float`; neither holds now that
`parse_float` is back on it. The time `rig build` takes was not measured;
a package now holds 2,791 more lines of Zig, which Zig caches.

Ryu's choice of its small tables in a `ReleaseSmall` build is gone with
it; Rig builds no `ReleaseSmall`, so it is moot (fp has a compact table
of its own for that mode).

## The other guards

`bench/print/guard.py` 61 bytes a site (bound 78), `bench/text/guard.py`
within 0.1% on every row.

## x86

Every speed above is the Mac's. pup was not used; what to time there is in the PR.

## Files

`cmp.zig` (identity), `wt.zig` (writeFloat timing), `pf.zig`
(parse_float identity and timing), `json-gen.py` and `json-cmp.rig`
(std.json against fp), `fbench.rig` (end to end). Build a harness with
`zig build-exe -OReleaseSafe --dep fp -Mroot=wt.zig -Mfp=src/fp/fp.zig`.
