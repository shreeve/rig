# Migrating to Rig 0.6

Rig 0.6.0 renames std's names to their 1.0 spellings, and moves some
std functions to methods of built-in types. Every old spelling is gone,
with no alias, and the error for each names the new one. This page takes
a 0.5 program to 0.6.0. [CHANGELOG](../CHANGELOG.md) ("0.6.0") gives
each change in full, and [the release notes](releases/v0.6.0.md)
summarize them. To come from 0.4, migrate to 0.5 first
([From 0.4 to 0.5](MIGRATING-0.3.md#from-04-to-05)).

Commit first: the script rewrites text in place. Run it from the
checkout of Rig whose `bin/rig` you will use, and run `rig check` on
your program afterward.

## The script, `tools/migrate-0.6.py`

```sh
python3 tools/migrate-0.6.py src/            # the diff of what would change
python3 tools/migrate-0.6.py --apply src/    # rewrite in place
```

It reads `.rig`, `.rig.tmpl`, and `.rig.test` files, and the `rig`
blocks of Markdown. It reads Rig's own tokens, so it never touches a
string, a template's text, or a comment. A second run changes nothing.
It skips `docs/history` and `docs/releases` unless a path names them. A
line that ends with `# migrate: keep` is left as it is, and so is a call
that runs over lines when one of them is kept.

It rewrites a name only where the program binds the std module that
owns it: `m.workers(` for `use std.task as m`. It drops a `use` that
nothing reads any longer (`use std.text` after its last call moved),
with the blank line that set it apart.

It prints a line for each place it needs you:

- `MANUAL path:line: ...`: it did not change the line, because it could
  not tell the meaning. The program declares a function, a method, or a
  variant with an old name of its own (`instant`, `swap_remove`,
  `to_bits`, `put_new`), so a call might be its own; or a function
  value with no call (`f = text.trim`); or a call with an argument
  count it does not know; or a `use` of one name
  (`use std.file.FileError`); or adding a `use` would clash with a name
  the program already has. Write the new form by hand.
- `CHECK path:line: ...`: it changed the line, and the change may need
  a second look. A local or a parameter takes the module's name as well;
  the program uses a module the run does not hold, so a name might be
  that module's own; the line is in a `fail` case of a `.rig.test`
  file, or a `rig reject` or `rig pending` block, where the error's
  position may have moved; or a string or an expected output still
  holds an old name, such as `FileError.not_found` (see "Error names
  print with their module" below).

## Small modules

| 0.5 | 0.6 |
|---|---|
| `http.ok(s)` | `http.text(s)` |
| `http.Type` | `http.ContentType` |
| `crypto.ChaCha`, `crypto.XChaCha` | `crypto.ChaCha20Poly1305`, `crypto.XChaCha20Poly1305` |
| `ChaCha.of(key)`, `XChaCha.of(key)` | `ChaCha20Poly1305.new(key)`, `XChaCha20Poly1305.new(key)` |
| `seal(..., header: h)`, also `open`, `seal_into`, `open_into` | `seal(..., aad: h)` and likewise |
| `crypto.random(!b)` | `crypto.fill_random(!b)` |
| `x25519.Secret.new()` | `x25519.Secret.random()` |
| `x25519.Secret.of(key)` | `x25519.Secret.new(key)` |
| `Random.new()` | `Random.from_os()` |
| `Random.seeded(s)` | `Random.new(s)` |
| `bigint.parse(s)` | `bigint.BigInt.parse(s, base: 0)` |
| `task.workers(n)` | `task.set_worker_count(n)` |
| `target.debug` | `target.is_debug` |
| `target.has(f)` | `target.has_feature(f)` |
| bare `Os`, `Arch`, `Feature` | `target.Os`, `target.Arch`, `target.Feature` |

Notes:

- `http.text` takes a `?String`, so a program that passed an owned
  String to `http.ok` copies it once more until 0.7.
- `Random.new()` and `Secret.new()` change meaning: `new` now takes the
  seed or the key. The script writes `from_os()` and `random()` first,
  then renames the old `seeded` and `of`. An unmigrated `Random.new()`
  is rejected for its arity, and the error names `from_os()`.
- `bigint.parse(s)` read a prefix (`0x`, `0b`) because its base was 0.
  `BigInt.parse(s)` has base 10 unless `base:` says otherwise, so the
  script writes `base: 0`, which keeps what the program did. Drop it
  where a prefix was never meant. A second argument given by position
  is `MANUAL`.
- `header:` is `aad:` in a program that binds std.crypto; it is
  `MANUAL` where the program declares a `fun` or `sub` named `seal`,
  `open`, `seal_into`, or `open_into`.
- `Os`, `Arch`, and `Feature` leave the prelude. The script writes
  `target.Os` and adds `use std.target` where the program has none. A
  program that declares its own `Os` keeps it.

## Error sets and time

| 0.5 | 0.6 |
|---|---|
| `file.FileError` | `file.Error` |
| `net.NetError` | `net.Error` |
| `json.JsonError` | `json.Error` |
| `task.Stop` | `task.Error` |
| `time.TimeError` | `time.Error` |
| `datetime.DateTimeError` | `datetime.Error` |
| `time.monotonic()` | `time.Stopwatch.start()` |
| `time.Monotonic` | `time.Stopwatch` |
| `datetime.Instant` | `datetime.Timestamp` |
| `datetime.now()` | `datetime.Timestamp.now()` |
| `datetime.today(tz)` | `datetime.Date.today(tz)` |
| `z.instant()` | `z.timestamp()` |

Notes:

- A bare `FileError` (and the other sets) becomes `file.Error`, with a
  `use std.file` added where the program binds none. A program that
  declares its own `FileError` keeps it. Inside the module that
  declares a set, it is plain `Error`.
- `use std.file.FileError` is `MANUAL`: write `use std.file` and
  `file.Error`.
- `Stopwatch` has `Monotonic`'s members: `elapsed`, `at`, `since`,
  `add`, and `<`.
- `.instant()` is renamed on any receiver. In a program that declares
  an `instant` of its own, each call is `MANUAL`.

### Error names print with their module

An error from a std module, or from any module but the program's root,
prints with its module's name, whatever alias the program gives it:
`file.Error.not_found` (it printed `FileError.not_found`),
`task.Error.canceled`, `json.Error.eof(at: 5)`, `time.Error.range`, and
`lib.Error.late` for a set named `Error` in a module `lib`. In the
module that declares it, a set prints as plain `Error`. The members are
the same.

The script cannot rewrite text. A string or a test's expected output
that holds an error as 0.5 printed it gets a `CHECK`: change it by hand
to the new print.

## String and bytes

std.text's functions become methods of `String`, with no `use`. They
work on a `String`, a `?String`, a `Static`, and a box of one.

| 0.5 | 0.6 |
|---|---|
| `text.contains(s, x)` | `s.contains(x)` |
| `text.starts_with(s, x)`, `text.ends_with(s, x)` | `s.starts_with(x)`, `s.ends_with(x)` |
| `text.trim(s)`, `trim_start`, `trim_end` | `s.trim()`, `s.trim_start()`, `s.trim_end()` |
| `text.split(s, sep)` | `s.split(sep)` |
| `text.lines(s)`, `text.words(s)` | `s.lines()`, `s.words()` |
| `text.chars(s)`, `text.char_count(s)` | `s.chars()`, `s.char_count()` |
| `text.replace(s, old, new)` | `s.replace(old, new)` |
| `text.replace_first(s, old, new)` | `s.replace_first(old, new)` |
| `text.find(s, x)` | `s.index_of(x)` |
| `text.find_last(s, x)` | `s.last_index_of(x)` |
| `text.upper_case(s)`, `text.lower_case(s)` | `s.ascii_upper()`, `s.ascii_lower()` |
| `text.join(parts, sep)` | `parts.join(sep)` (a List, an array, or a slice) |
| `text.to_upper(b)`, `text.to_lower(b)` | `b.ascii_upper()`, `b.ascii_lower()` (a `U8`) |
| `text.is_digit(b)`, `is_alpha(b)`, `is_space(b)` | `b.is_ascii_digit()`, `b.is_ascii_alpha()`, `b.is_ascii_space()` |
| `utf8.push_rune(!s, r)` | `!s.append_rune(r)` |
| `utf8.runes(s)` | `s.runes()` |
| `text.Split`, `Lines`, `Words`, `Chars`, `utf8.Runes` | gone: walk `s.split(sep)` with `for`; the iterator is not named |

std.text keeps `count`, `cut`, `strip_prefix`, `strip_suffix`,
`chunks`, the char tools, the parsers, `format_int`, `edit_distance`,
and `Interner`; std.utf8 keeps its readers, `len`, and `Decoder`.

How the script moves the first argument to the front:

- A `?` before it stays only where the method's result views the
  receiver, and only before a place or a chain after its root:
  `text.trim(?s)` is `?s.trim()`, and `for w in text.words(?line)` is
  `for w in ?line.words()`. For a method that returns an owned value
  (`contains`, `replace`) the `?` goes: `s.contains(x)`. A `!` stays in
  front: `utf8.push_rune(!s, r)` is `!s.append_rune(r)`.
- A slice of a String is a view only with its `?`, so
  `text.trim(w[1..])` is `?w[1..].trim()`.
- A receiver that is not a name, a literal, or a chain of calls, fields,
  and indexes goes in parentheses: `(a + b).trim()`, and
  `(?a if c else ?b).trim()`. A template goes in `String(...)`, since
  a template cannot be a receiver.
- A literal byte becomes a `U8`, since `'7'` alone is text and `55` an
  `Int`: `text.is_digit('7')` is `U8('7').is_ascii_digit()`.
- `stdtext.trim(s)` moves for `use std.text as stdtext`.
- A function value (`f = text.trim`), a call with the wrong number of
  arguments, and a first argument that holds a comment are `MANUAL`.
  A kept `?` before a chain whose root is a call (`?r.get().split(",")`)
  gets a `CHECK`.

## List and Map

std.slices is gone. The sorts and the rest are methods of a List, an
array, and a slice, with no `use`.

| 0.5 | 0.6 |
|---|---|
| `slices.contains(xs, x)` | `xs.contains(x)` |
| `slices.index_of(xs, x)` | `xs.index_of(x)` |
| `slices.reverse(!xs)` | `!xs.reverse()` |
| `sort.sort(!xs)` | `!xs.sort()` |
| `sort.sort_by(!xs, less)` | `!xs.sort_with(less)` |
| `sort.sort_by_key(!xs, key)` | `!xs.sort_by(key)` |
| `!xs.swap_remove(i)` | `!xs.swap_remove_at(i)` |
| `!m.put_new(k, v)` of a Map, HashMap, or shared.Map | `!m.put_if_absent(k, v)` |

Notes:

- The word `sort_by` changes meaning. 0.5's `sort.sort_by` took a
  comparator, and is now `sort_with`; 0.5's `sort_by_key` took a key,
  and is now `sort_by`. The script rewrites both in one pass, so no call
  is renamed twice. Where you wrote either by hand, check which you
  meant.
- A closure's `|a, b|` is read as one argument.
- std.sort keeps `lower_bound` and `search`. The script drops a
  `use std.slices` or `use std.sort` that nothing reads.
- A float sort is rejected for want of an order: sort with
  `!xs.sort_with(|a, b| a.total_order(?b) == .less)`.
- `sort.sort(!mk())` of a temporary is `MANUAL`.
- `shared.Map`'s `put_if_absent` is atomic, as `put_new` was.
- `swap_remove` and `put_new` are renamed on any receiver, so a program
  that declares one of its own gets `MANUAL` at each call.

## Numbers and runes

| 0.5 | 0.6 |
|---|---|
| `math.abs(x)` | `x.abs()` (a signed integer or a float) |
| `math.floor(x)`, `math.ceil(x)`, `math.trunc(x)` | `x.floor()`, `x.ceil()`, `x.trunc()` (a float) |
| `x.to_bits()` | `x.bits()` |
| `math.PI`, `math.E` | `math.pi`, `math.e` |
| `math.ln(x)` | `math.log(x)` |
| `utf8.rune_after(s, i)` | `utf8.rune_at(s, i)` |
| `utf8.size(r)` | `utf8.len(r)` |
| `utf8.REPLACEMENT` | `utf8.replacement` |
| `utf8.RUNE_SELF` | `0x80` |
| `utf16.size(r)` | `utf16.len(r)` |
| `utf16.rune_from_pair(hi, lo)` | `utf16.decode_rune(hi, lo)` |
| `utf16.pair_from_rune(r)` | `utf16.encode_rune(r)` |
| `unicode.VERSION`, `unicode.ID_VERSION` | `unicode.version`, `unicode.id_version` |

Notes:

- `abs`, `floor`, `ceil`, and `trunc` give self's type and behave as the
  functions did. A float's `abs` clears the sign bit, so `-0.0` gives
  `0.0`. `Int.min.abs()` panics with "integer overflow", as `math.abs`
  did.
- A receiver that is not a name, a literal, or a chain goes in
  parentheses: `(a - b).abs()`, `(-x).abs()`, `(-3).abs()`.
- An integer literal before a float's method becomes a Float:
  `math.floor(3)` is `Float(3).floor()`.
- `RUNE_SELF` was `0x80`: a byte below it is a whole rune, so
  `b < utf8.RUNE_SELF` is `b < 0x80`. `use std.utf8.RUNE_SELF` is
  `MANUAL`.
- A generic body bounded by `Signed` gets no `abs` from the bound:
  `math.abs(x)` of a `T: Signed` moves to `x.abs()`, which is rejected
  there.
- `.to_bits()` is renamed on any receiver, so a program that declares
  a `to_bits` of its own gets `MANUAL` at each call.

## What the script leaves

- Prose, strings, and comments. A string that names an old function
  stays as written.
- An expected output that holds an old error name (`CHECK`).
- Files under `docs/history` and `docs/releases`, unless named.
- Anything `MANUAL` marks, listed above.

After the script, run `rig check`. An old name that remains is
rejected with a message that names its new spelling.
