# WTF-8 text: `std.wtf8`

A `String` is always UTF-8. Code in `raw` may write its bytes, but must
leave every String UTF-8 when it is done, as Rust's `unsafe` must keep a
`str` UTF-8; a debug build checks the text that leaves each `raw` block
([Leaving `raw`](#leaving-raw)). Text that is not UTF-8 but is
JavaScript's, UTF-16 that may hold a lone surrogate, is held in its own
type, `wtf8.Wtf8`, as Rust holds it in `OsString` and its `Wtf8`.

[SPEC, Strings](../../SPEC.md#strings) states the rule, and
[STD, std.wtf8](../STD.md#stdwtf8) lists the API. This page is why it is
so, and how Trig, a TypeScript checker and the first user, uses it.

## WTF-8

WTF-8 ([Simon Sapin's spec](https://simonsapin.github.io/wtf-8/)) is
UTF-8 that also encodes the surrogates, U+D800 to U+DFFF, as UTF-8's
scheme would: three bytes, `ED A0 80` to `ED BF BF`. A **code point**
of WTF-8 text is a rune or a lone surrogate. Well-formed WTF-8 never
holds a lead surrogate (U+D800 to U+DBFF) right before a trail one
(U+DC00 to U+DFFF): such a pair is the rune it encodes, four bytes.
So joining two pieces of WTF-8 merges a lead at the end of the first
and a trail at the start of the second into one rune: `"\uD83D"` and
`"\uDE00"` joined are `😀` (`F0 9F 98 80`), as JavaScript's `+` makes
them.

Valid UTF-8 is valid WTF-8, and WTF-8 that holds no lone surrogate is
valid UTF-8: the whole cost of the type is telling the two apart, which
it does with a count kept as it grows.

## The two types

| Type | Holds | Like |
|---|---|---|
| `wtf8.Wtf8` | WTF-8 it owns, and how many lone surrogates it holds | `String` |
| `wtf8.View` | a read view of WTF-8 bytes, and whether they hold a lone surrogate | `?String` |

Each keeps its bytes in a private field typed as text, a `String` of a
Wtf8 and a `?String` of a View, which may hold a lone surrogate's bytes
only because nothing outside std.wtf8 reads them: they leave the module
as text only through `as_string()` and `to_string()`, when they are
text, and as bytes through `to_bytes()`. A field typed `[]U8` would not
do: Rig's view checker follows types, and a `?String` result cannot
view a `[]U8` field, nor a `[]U8` field view a `?String` argument, so
neither free view below could be written.

A View is a value, an object holding a `?String` and a `Bool`, so it is
made for free both ways: `w.view()` and `w.slice(a, b)` of a Wtf8, and
`wtf8.view(s)` of any `?String`, which is valid UTF-8 and so valid
WTF-8. Its read methods are the Wtf8's, which a Wtf8 reads through its
view. A Map keyed by Views (`Map[wtf8.View, V]`), as `Map[?String, V]`,
finds a key without copying it.

The other way is free too: `w.as_string()` is `(?String)?`, the text
itself when it holds no lone surrogate, in one test of the count, and
`none` otherwise. A View made of a `?String` knows it holds none; a
View sliced from a Wtf8 that holds some searches its bytes for the
byte `ED` followed by `A0` or more, 16 bytes at a test.

## API

Text and code points go in; text, units, and code points come out.
Every index and every length is in bytes, as a String's.

| Member | Does |
|---|---|
| `wtf8.Wtf8()` | empty; allocates nothing |
| `wtf8.Wtf8.from_utf16(units: []U16) -> Wtf8` | UTF-16 as JavaScript holds it: each pair a rune, each lone surrogate itself |
| `wtf8.view(s: ?String) -> View from s` | a `?String` as WTF-8, for free |
| `wtf8.is_valid(b: []U8) -> Bool` | whether `b` is well-formed WTF-8 |
| `!w.append(v: View)` | appends `v`, merging a trailing lead and a leading trail into one rune |
| `!w.append_text(s: ?String)` | appends text (no merge is possible: text holds no surrogate) |
| `!w.append_code_point(c: Int)` | appends a rune, or a surrogate (merged as `append` merges); U+FFFD for a negative or past 0x10FFFF |
| `!w.append_unit(u: Int)` | appends a UTF-16 unit, 0 to 0xFFFF, so a pair given one unit at a time becomes its rune; U+FFFD past that |
| `!w.reserve(n)`, `!w.clear()` | as a String's |
| `w.view() -> View from @`, `w.slice(a, b) -> View from @` | the whole, or bytes `a` to `b`; panics unless both are code point boundaries |
| `x.len()` | its length in bytes |
| `x.to_bytes() -> List[U8]` | a copy of its WTF-8 bytes |
| `x.as_string() -> (?String)? from @` | the text itself when `x` holds no lone surrogate, else `none`: O(1) |
| `x.to_string() -> String?` | a copy of the text, or `none` when `x` holds a lone surrogate |
| `x.to_string_lossy() -> String` | a copy, each lone surrogate U+FFFD |
| `x.to_utf16() -> List[U16]` | the units: a rune past U+FFFF two, every other code point one |
| `x.unit_count() -> Int` | how many units: JavaScript's `length` |
| `x.code_points()` | the code points in order, each an `Int`, a lone surrogate itself |
| `x.code_point_at(i: Int) -> utf8.Decoded` | the code point at byte `i`, and its length in bytes; panics unless `i` is a boundary below the length |
| `v.to_wtf8() -> Wtf8` | a View copied into a Wtf8 it owns |
| `==`, `<`, `hash`, `print` | by the bytes; `print` writes each lone surrogate as `\u{d800}`, never its bytes |

`x` is a Wtf8 or a View; each member of a View is a Wtf8's too. The names
follow std's rules: `to_` converts, `as_` views, `append` grows, a count
names its unit (`unit_count`), and a code point is an `Int`, as a rune
is (`utf8.Decoded`, `s.runes()`).

## How Trig uses it

1. **Build.** The scanner cooks a string, template, regular expression,
   or JSX entity into a Wtf8: runs of source with `append_text`, each
   escape with `append_code_point`, so `\uD800` goes in as its three
   bytes and `😀` as one rune.
2. **Join.** Literal types concatenated are `append`ed, which merges
   the halves; `combine_surrogate_pairs` and its search for `ED` go.
3. **Decode.** The printer, template inference, and JavaScript's
   `toUpperCase` walk `code_points()` or `code_point_at(i)`, which give
   a lone surrogate as its value.
4. **Keys.** A cooked value is interned and looked up as a View;
   `==` and `hash` read its bytes.
5. **Output.** A lone surrogate is printed escaped, `\uXXXX`, by the
   printer, which sees it as a code point from 0xD800 to 0xDFFF.

An uncooked token value stays a slice of the source, `wtf8.view(s)` of
it, so the scanner copies only what an escape changes.

## Not WTF-8: bytes

Trig's other `raw` blocks are byte work on valid text, and leave `raw`
by APIs that say so:

- A search for line terminators, `find_any["\n\r\xe2"]` (the lead byte
  of U+2028 and U+2029), is `text.find_any["\n\r\u{2028}\u{2029}"]`:
  a set's runes past ASCII are found whole, so the search stops at
  U+2028 and U+2029 and at no other rune that starts with `E2`.
- A prefix test at an offset, `text[pos..pos + p.len] == p`, is
  `text.starts_with(p, at: pos)`, which compares bytes and needs no
  rune boundary at `pos + p.len`.
- Binary records (Trig's prebuilt AST, `$embed` sections) are a
  `List[U8]`, grown with `resize` and written with `write[T, e]` and
  read with `read[T, e]` in byte order; `!xs.push[T, e](v)` appends one
  number's bytes, with no `resize`.

## Leaving `raw`

A debug build checks text the outermost `raw` block of a function lets
out, and panics naming the block: "text leaving `raw` is not UTF-8 (byte
3)", after the block's `file.rig:line:column`. A release build does not
check. [SPEC, Strings](../../SPEC.md#strings) lists what it sees and
what it does not.

One rule decides that list: the check must never reject, crash, or
change a program whose text is UTF-8 as it leaves. A miss is
acceptable, since the contract is the writer's, as `unsafe`'s is, and
Rig stays memory-safe when it is broken. So:

- **Only named places are read again**, a local or a field path of one,
  and only where the block neither moves, drops, nor hands out a write
  view of it. An index is never evaluated twice: after `!xs[i].push(b)`
  and `i += 1`, `xs[i]` is another element, or none.
- **Views are not read again.** A `?String` assigned in the block may
  view a String the block drops before it ends.
- **A failure checks nothing.** It may stop the block with half a rune
  written, in text its handler throws away. A `return`, `break`, or
  `continue` checks only what the caller keeps, text reached through a
  `!T` parameter: a local may be dropped with its block unfinished.
- **A block that only appends is checked from the end it found**, so a
  byte at a time costs one read of each byte, not one of the whole
  String for each block (400,000 one-byte blocks made 80 billion reads).
- **Text that was already not UTF-8 is not the block's fault**, and the
  block that made it so was told, if it could be seen.

Text std's I/O reads (`file.read`, `os.args`) is not checked until 0.8.
