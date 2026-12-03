# JSON tests

`bench/json/check/compare.py` checks `std.json` (`std/json.rig`) against
Python's `json` module, by hand, when `std.json` changes. The inputs
become generated Rig programs (`driver.rig.tmpl`), each input one string
literal in a table, so a program reads no file when it runs and the
inputs are in its source. Consecutive
groups share a program, since each program compiles the parser afresh; a
program holds at most 6000 inputs and stays under 16 MiB (Rig's largest
source file), counting the inputs as they are written in the program.
Each input is copied into a `String` before it is parsed. The programs
run under `rig run` with `RIG_SANITIZE=1`, so a leak or a use of freed
memory fails the group; a read past an input's end is stopped by Rig's
bounds checks (the sanitizer's guard page lies past the `String`'s
capacity, which is larger than the input).

```sh
bench/json/check/compare.py              # every input of every group (22,561), whole
bench/json/check/compare.py floats       # one group, whole
bench/json/check/compare.py cases scan   # some groups
bench/json/check/compare.py --subset     # a fixed, spread-out part of each group
bench/json/check/compare.py --only num-  # cases whose name contains a string
JSON=path/to/json.rig bench/json/check/compare.py  # another parser, such as an experiment
bench/json/check/compare.py -j 1 --fuzz-seed 2 --fuzz-scale 50 fuzz mutate
                                         # 600,000 random documents, about 4 minutes
```

Every generated group draws from a fixed seed, so each run reads the
same inputs; `--fuzz-seed` moves only `fuzz` and `mutate`.

`--subset` keeps about a tenth of the inputs, in every group, for a
quick run; with no option every input runs.

## Third-party data

The `checker` and `corpus` groups read files from other projects.
`tools/fetch-json-data.sh` downloads them into `bench/json/check/data/`, which
git ignores, each pinned by commit and sha256; `data/README.md` says where
they come from and under what license. The two groups read exactly the files the script
pins, and a group with no cases fails. Without the data those two
groups are skipped. The skip is noted on the run's output, in `-v`, and
in the summary's count of skipped groups. `JSON_REQUIRE_DATA=1` makes a
missing or changed file a failure instead. The `JSON` variable points
`compare.py` at another parser.

## Groups

| Group | Inputs | What decides the expectation |
|---|---|---|
| `cases` | `cases.txt`: 181 cases, 165 of them hand-written, many from serde_json's `tests/test.rs` | `ok` lines: Python; error lines: the exact kind and byte offset written there |
| `scan` | strings of each length to 33 with a quote, escape, control byte, or non-ASCII byte at the edges of the 8- and 16-byte blocks the string scan reads, at two alignments | Python; errors by kind and offset |
| `edges` | the other word-at-a-time paths at all 8 alignments: runs of 3-byte UTF-8 with another sequence, valid or not, at each place; digit runs of 1 to 25 digits, at the end of the input and before a byte just outside `0`-`9`; runs of escapes back to back, and a bad or missing hex digit at each place of a `\u` escape (4192 inputs, 3768 of them errors) | Python; errors by kind and offset |
| `blocks` | a quote, an escape, a control byte, and valid and invalid bytes of 0x80 or more at each offset 0 to 130 from where the string scan starts (a string's first byte, just after an escape, just after a UTF-8 run): through a 16-byte first step and two 64-byte blocks, with whole blocks after the stop and with the input ending at it, and every string as an object key too (3543 inputs, 3144 of them errors) | Python; errors by kind and offset |
| `spaces` | whitespace runs of 0 to 130 bytes, of each of the four whitespace bytes and mixed, everywhere the parser skips them; ended by a byte just outside the four (0x0B, 0x0C, 0x21, 0xA0, ...) in the middle of the input, and by the end of the input (1053 inputs, 786 of them errors) | Python; errors by kind and offset |
| `floats` | 31,987 numbers in 84 arrays (seeded, so the same each run): random doubles printed shortest, `%.17e`, `%.16e` and `%.15g`; exact halfway points between neighbouring doubles and 17- to 19-digit numbers next to them; random 1- to 19-digit decimals with exponents from -345 to 310; powers of ten; integers around 2^50 to 2^64 | Python |
| `signs` | 13,367 negative numbers in 35 arrays (seeded): random doubles shortest and `%.17e`, mantissas of up to 19 digits with `E+` and `e-` exponents, exact half-way points and 17- to 25-digit numbers beside them, each past every fast path; the signed integer and zero edges (`-0`, `-0.0e-5`, `Int.min` and one past it, 2^59 for the tape's small integers, 19 and 20 digits) | Python |
| `long` | 5,603 numbers past 19 digits in 15 arrays (seeded), which std.text reads: integers of 20 to 329 digits, fractions with up to 400 leading zeros, mantissas with up to 400 trailing zeros, exact half-way points with hundreds of digits and a last digit just past them, and exponents of many digits and at the 100000 the parser counts to | Python |
| `fuzz` | 4,000 random documents (seeded; `--fuzz-seed`, and `--fuzz-scale K` for K times as many): nesting, duplicate keys, numbers of every size, escapes, `\u` pairs and lone surrogates, UTF-8 of every length, random whitespace (952 of them errors) | Python: a valid document's dump; an error only as rejected, not its kind or offset |
| `mutate` | 8,000 random documents with one to three byte edits each (a byte deleted, inserted, or replaced from bytes that matter to JSON, a cut, a span repeated; 6,619 of them errors) | Python: a valid document's dump; an error only as rejected, not its kind or offset |
| `checker` | `data/simd-json/{pass,fail,crash}` (JSON_checker and fuzzer inputs; 132 files) | Python |
| `deep` | nesting at, and one past, the depth limit of 1024 | Python, and the depth error's offset |
| `corpus` | every `.json` file in `data/simd-json` and `data/simdjson` (21 files, 17.8 MB) | Python |

## The canonical dump

The driver prints `=== NAME`, then one line per tape entry, in document
order:

| Line | Value |
|---|---|
| `null`, `true`, `false` | the literal |
| `i N` | an integer that fits an `Int` (I64) |
| `f BITS` | a Float, as the decimal value of its 64 bits |
| `s TEXT` | a string or an object key: its UTF-8 bytes, with `\` written `\\` and bytes below 0x20 and 0x7F written `\xHH` |
| `[`, `]`, `{`, `}` | an array or object opening or closing |
| `error KIND OFFSET` | the parse failed; `OFFSET` is a 0-based byte offset |

Floats compare by their bits, so the harness checks rounding to the
last bit and the sign of zero.

## The reference

`json.loads` with these rules, which are the parser's policy:

- The input must be UTF-8 (strict: no surrogates, no overlong forms).
- An integer literal (no `.` or exponent) that fits an `Int` is an
  `Int`. `-0` is the Float -0.0, as in simdjson, serde_json and Zig's
  std.json. Any other number is the nearest Float, and a number whose
  nearest Float is infinite is an error.
- `NaN`, `Infinity` and `-Infinity` are errors.
- A `\u` escape of a lone or unpaired surrogate is an error.
- Nesting deeper than 1024 is an error.
- Duplicate keys are kept, in order.

Where Python rejects an input, the parser must reject it too. Only the
`cases`, `scan`, `edges` and `deep` groups state the error kind and offset,
since Python's positions follow other conventions.

Error offsets point at the first byte that cannot be read: the
unexpected byte, the end of the input for `eof`, the first byte of an
invalid UTF-8 sequence, the backslash of an escape whose surrogate is
unpaired, the bad character of an escape, the first byte of a number
too large (`range`), and the bracket that opens level 1025 (`depth`).
