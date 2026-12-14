# The Rig standard library

The standard library ships with the compiler. A program imports one of
its modules with `use std.NAME`, which names it `NAME`
([SPEC §14](../SPEC.md#14-modules)):

```rig
use std.math

sub main()
  print(math.gcd(12, 18))
```

```output
6
```

Its modules are Rig code, under `std/` in the repository, checked like
any other module. What Rig cannot do itself, a module declares in an
`extern zig` block: functions with full Rig signatures, implemented by
a small Zig file beside the module on Zig's standard library
([SPEC §15](../SPEC.md#zig-backed-declarations)). A call to one is
checked like any call. This page lists everything it has.

Built in, with no import: `print`, `String`, `List`, `Map`, `Set`,
`Table`, `Slot`, `Cell`, `Signal`, `Actor`, `Frozen`, `Chan`, and
`Tasks`.

`RIG_STD=dir` makes `rig` read the standard library from `dir` in
place of the copy built into it. It is a setting for developing the
library, whose modules may bind Zig files; a program's own modules are
never read as the library's.

| Module | What it offers |
|---|---|
| [`std.math`](#stdmath) | number helpers, and Float functions |
| [`std.bigint`](#stdbigint) | integers of any size: parsing, printing, arithmetic, shifts, powers, and the nearest Float |
| [`std.os`](#stdos) | the program's arguments and environment, and ending it now |
| [`std.file`](#stdfile) | reading and writing files, whole or open, making, moving, and removing them, and asking what is at a path |
| [`std.io`](#stdio) | the standard streams and copying bytes between files and sockets: `stdin`, `stdout`, `stderr`, `copy` |
| [`std.time`](#stdtime) | the monotonic clock, durations, and waiting |
| [`std.datetime`](#stddatetime) | the calendar, the clock face, and zones: `Date`, `Time`, `DateTime`, `Weekday`, `Timestamp`, `TimeZone`, `ZonedDateTime`, their sums, counts, rounding, and ISO 8601 and RFC 9557 text |
| [`std.task`](#stdtask) | stopping a task, waiting for several, and isolating a panic: `Error`, `check`, `all`, `isolate`, `set_worker_count` |
| [`std.par`](#stdpar) | calling a function on each element on several tasks: `map`, `each`, `workers` |
| [`std.shared`](#stdshared) | a map several tasks fill and read at once: `shared.Map` |
| [`std.net`](#stdnet) | TCP connections: listening, accepting, connecting, reading, and writing; IP addresses and ports as data |
| [`std.http`](#stdhttp) | an HTTP/1.1 server: `serve`, requests, and responses |
| [`std.target`](#stdtarget) | the target the program is compiled for: its architecture, system, and CPU features, and whether the build is a debug build |
| [`std.hint`](#stdhint) | what the optimizer must not see through, for benchmarks: `keep` |
| [`std.random`](#stdrandom) | a seedable pseudorandom generator |
| [`std.crypto`](#stdcrypto) | WireGuard's cryptography, in constant time: ChaCha20-Poly1305 and XChaCha20-Poly1305, X25519, BLAKE2s and HMAC-BLAKE2s, `wipe`, `equal` |
| [`std.sort`](#stdsort) | searching sorted slices: `lower_bound`, `search` |
| [`std.text`](#stdtext) | searching, slicing, splitting, and parsing text |
| [`std.utf8`](#stdutf8) | runes: reading, writing, counting, and checking UTF-8 |
| [`std.utf16`](#stdutf16) | units: UTF-16 lengths and positions, and surrogate pairs |
| [`std.wtf8`](#stdwtf8) | WTF-8: text that may hold lone surrogates, as JavaScript's does, and its views to and from text |
| [`std.unicode`](#stdunicode) | rune properties: widths, white space, and identifier classes |
| [`std.json`](#stdjson) | a JSON parser (experimental) |
| [`std.terminal`](#stdterminal) | a terminal emulator as a library: bytes in, screen out (experimental) |

## std.math

Number helpers, written in Rig. Like the operators, they panic on
overflow. A number's magnitude, an integer's exact power, and a float's
whole parts are the number's own methods, with no `use`: `x.abs()`,
`n.pow(k)`, `x.floor()`, `x.ceil()`, and `x.trunc()` (below). The larger and the smaller of two values,
and a value held between bounds, are the built-in functions `max(a, b)`,
`min(a, b)`, and `clamp(x, lo, hi)`, which need no `use`
([SPEC](../SPEC.md#max-min-and-clamp)).

| Function | Result |
|---|---|
| `gcd(a: Int, b: Int) -> Int` | the greatest common divisor, never negative; `gcd(0, 0)` is 0; panics when `a` or `b` is `Int.min` |
| `mod(a: Int, b: Int) -> Int` | the floored remainder, with the sign of `b`; panics when `b` is 0 |
| `pi`, `e` | the Float constants |

```rig
use std.math

sub main()
  print((-7).abs(), (-0.5).abs(), clamp(15, 0, 10), clamp(-3, 0, 10))
  print(min(4, 2), max(1.5, 2.5), min("pear", "fig"))
  print(math.gcd(-12, 18), math.gcd(0, 0))
  print(3.pow(4), (-2).pow(3), math.pow(2, -1), math.pow(2, 10))
  print(-7 % 3, math.mod(-7, 3), math.mod(7, -3))
  print(math.pi > 3.14, math.e < 2.72)
```

```output
7 0.5 10 0
2 2.5 fig
6 0
81 -8 0.5 1024.0
-1 2 -2
true true
```

The Float constants NaN and infinity, and `frexp` (`fraction` and `exponent`), are methods of the number types, not of this module: `Float.nan`, `Float.inf`, `x.fraction()`, `x.exponent()` ([SPEC](../SPEC.md#numeric-conversions)).
A float's comparisons are its own methods too, since a float provides
no `Ord`: `x.min(y)` and `x.max(y)`, where a NaN loses to a number, as
it does in the built-ins `min(a, b)` and `max(a, b)`, `x.clamp(lo,
hi)`, and `x.total_order(?y)`, IEEE 754's total order, which places
every float, NaN too ([SPEC](../SPEC.md#floats-in-order)). A number's
magnitude, an integer's exact power, a float's whole parts, and its bits are its own methods:

| Method | Result |
|---|---|
| `x.abs()` | `x` without its sign, of a signed integer type or a float: a float's `-0.0` gives `0.0` and a NaN stays one; an integer type's minimum (`Int.min`) panics, its magnitude past the type's range |
| `n.pow(k)` | of an integer: `n` to the power `k`, exact, of `n`'s type, found by squaring; `k` is an integer of any type. It panics on overflow as `*` does, and on a negative `k`, which has no integer answer. A power of constants is checked at compile time, as constant `*` is: a constant negative `k` is rejected where it is written, and so is a constant power that does not fit (`2.pow(64)`). `math.pow(Float(n), Float(k))` gives the fraction |
| `x.floor()`, `x.ceil()` | of a float: the largest whole number not above `x`, and the smallest not below it |
| `x.trunc()` | of a float: `x` rounded toward zero, keeping its sign (`(-0.5).trunc()` is `-0.0`) |
| `x.bits()` | of a float: its IEEE 754 bits, a `U64` (a `U32` for an `F32`); `Float.from_bits(u)` reads them back |

Float functions, from Zig's. They follow IEEE 754: a result out of
range is an infinity, and an undefined one (the square root of a
negative number) is NaN, which equals nothing, itself included.

| Function | Result |
|---|---|
| `sqrt(x: Float) -> Float` | the square root |
| `copysign(x: Float, sign: Float) -> Float` | the magnitude of `x` with the sign of `sign`, a zero's or a NaN's included |
| `exp(x: Float) -> Float` | e to the power `x` |
| `log(x: Float) -> Float` | the natural logarithm |
| `log2(x: Float) -> Float` | the base-2 logarithm |
| `sin(x: Float) -> Float`, `cos(x: Float) -> Float` | the sine and cosine of `x` radians |
| `pow(base: Float, power: Float) -> Float` | `base` to the power `power`: Zig's `std.math.pow`, not libc's `pow`. Its answers match C's for zeros, infinities, and NaN: 1 for a `power` of 0, even for a NaN `base`; an infinity for a zero `base` and a negative `power`; NaN for a negative `base` and a `power` with a fraction. Elsewhere its accuracy can differ from libc's, by more than the last digit: `pow(1.0000001, 1e9)` differs from libc's in its 9th digit, and `pow(2, -1075)` is 5e-324 where libc's is 0. An integer literal is a Float here, so `pow(2, -1)` is 0.5; an `Int` or an `F32` is not, and the error names `pow(Float(x), y)`, and for integers `n.pow(k)`, the exact power |

```rig
use std.math

sub main()
  print(math.sqrt(2.0) > 1.414, (-2.5).floor(), (-2.5).ceil())
  print(math.exp(0.0), math.log(math.e))
  print(math.cos(math.pi), math.pow(2.0, 0.5) == math.sqrt(2.0))
  print(Int(7.9.floor()))
  print((-0.0).abs(), (-2.7).trunc(), math.copysign(3.0, -1.0), math.log2(8.0))
```

```output
true -3.0 -2.0
1.0 1.0
-1.0 true
7
0.0 -2.0 -3.0 3.0
```

`shortest(f: Float) -> Decimal?` is the shortest decimal that reads back
as exactly `f`: a `Decimal` with `neg` (the sign bit), `digits: U64`
without a trailing zero (0 for a zero), and `exp: Int`, so that `|f|` is
`digits * 10^exp`. It is `none` for NaN and the infinities, and allocates
nothing. Formatting, such as an exponent form, is built above it.

```rig
use std.math

sub show(f: Float)
  if math.shortest(f) as d
    print(d.neg, d.digits, d.exp)
  else
    print("none")

sub main()
  show(5e-324)
  show(-0.1)
  show(123.45)
  show(0.0)
  show(math.sqrt(-1.0))
```

```output
false 5 -324
true 1 -1
false 12345 -2
false 0 0
none
```

## std.bigint

`BigInt` is an integer of any size, written in Rig: a sign and a
magnitude of 64-bit limbs on the heap, kept normalized, so zero has no
limbs and is never negative. A BigInt owns its limbs, so it moves
(`b = <a`) and `+a` makes a second one. Its fields are private: a
BigInt is made by `parse` or a type call, `bigint.BigInt(n)`, or by an
operation on others.

Every operation that makes a BigInt allocates one List for its limbs,
sized before they are filled, but none for a result of zero, and `pow`
one more List of the result's size while it works. Printing one,
`print(a)` or `String(a)`, allocates the String of its digits,
and for a number of more than 8 limbs (about 154 digits) a copy of the
limbs to divide and a List of the 19-digit groups. `==`, `<` and its
kin, `order`, hashing, `sign`, `bit_len`, and `Float(a)` only read, and
allocate nothing.

A BigInt provides `Eq`, `Ord`, `Hash`, and `Print` ([SPEC, Own
meanings](../SPEC.md#own-meanings)): `==` compares two by value, `<`,
`a.order(?b)`, and `sort` order them by value, and a `Map` or a `Set`
keys on one. Each compares the signs first, then the limb counts, and
walks the limbs only when both agree, as `==` of two Strings walks
their bytes. It prints in base 10, with a `-` when it is negative and
no leading zeros.

| Member | Result |
|---|---|
| `bigint.BigInt.parse(s: ?String, base: Int = 10) -> BigInt!` | the integer `s` writes in base `base`, or `ParseError.invalid`; base 0 reads a prefix; panics unless `base` is 0 or from 2 to 36 |
| `bigint.BigInt(n: Int) -> BigInt` | `n` as a BigInt |
| `String(a)`, `print(a)` | the number in base 10: a `-` when it is negative, no leading zeros |
| `+a` | a second BigInt of the same value |
| `a == b`, `a < b`, `a.order(?b) -> Order` | whether the two are equal; their order by value, `.less`, `.equal`, or `.greater` |
| `a.sign() -> Int` | -1, 0, or 1 |
| `a.bit_len() -> Int` | the bits of the magnitude: 0 for zero, 64 for 2^63 |
| `a.add(b)`, `a.sub(b)`, `a.mul(b)` | the sum, difference, and product |
| `a.shl(n: Int) -> BigInt` | `a` times 2^n; panics when `n` is negative |
| `a.shr(n: Int) -> BigInt` | `a` divided by 2^n, rounded toward minus infinity as `>>` rounds, so -1 at the least for a negative number; panics when `n` is negative |
| `a.pow(e: Int) -> BigInt` | `a` to the power `e`, 1 when `e` is 0; panics when `e` is negative |
| `Float(a)` | the nearest `Float`, ties to even, and infinite past the largest |

`parse` reads Go's `Int.SetString` syntax: an optional sign, then
digits in `base`, upper or lower case. Base 0 reads the base from a
prefix, `0x`, `0o`, `0b`, or a bare `0` for octal, else 10, and allows
one `_` after the prefix or a digit; any other base reads no prefix
and no `_`. Anything else, an empty text or a space included, is
`invalid`.

```rig
use std.bigint

sub main()!
  a = bigint.BigInt.parse("123456789012345678901234567890")!
  b = bigint.BigInt(-42)
  print(String(a.mul(b)))
  print(String(a.add(b)), String(a.sub(b)), a.order(?b), a == +a, b < a)
  print(String(bigint.BigInt.parse("0xffff_ffff_ffff_ffff", base: 0)!.add(bigint.BigInt(1))))
  print(String(bigint.BigInt(1).shl(100)), String(b.shr(4)))
  print(String(bigint.BigInt(3).pow(50)), Float(bigint.BigInt(10).pow(400)))
  print(Float(bigint.BigInt.parse("9007199254740993")!), String(bigint.BigInt.parse("1_000", base: 10) catch bigint.BigInt(-1)))
```

```output
-5185185138518518513851851851380
123456789012345678901234567848 123456789012345678901234567932 .greater true true
18446744073709551616
1267650600228229401496703205376 -3
717897987691852588770249 inf
9007199254740992.0 -1
```

`9007199254740993` is 2^53 + 1, halfway between two `Float`s, and
rounds to the even one, 2^53; `"1_000"` in base 10 is `invalid`, as a
set base reads no `_`.

## std.os

The arguments and environment the program started with, what its
allocations come to, ending it now, and writing out every file system.
Their text
lives as long as the program, as a literal's does, and views no `String`,
so both are a `Static` ([SPEC §2](../SPEC.md#static)). They hold the
bytes the operating system gave, which are not checked to be UTF-8.
A `Static` carries no view, so a result can be kept, returned, and
stored anywhere, in a `Cell` too, whatever `name` is.

| Function | Result |
|---|---|
| `args() -> []Static` | every argument, the program's name first |
| `env(name: ?String) -> Static?` | the value of the environment variable `name`, or `none` when it is not set |
| `cwd() -> String!` | the working directory, as an absolute path, its links resolved; fails with a `file.Error` ([std.file](#stdfile)) when it was removed or cannot be read |
| `memory() -> Memory` | what the program's allocations come to now: `live`, the bytes of its live allocations; `peak`, the most `live` has been; and `allocs`, how many it has made |
| `exit(code: Int)` | ends the program now, with exit status `code` |
| `on_broken_pipe(how: BrokenPipe)` | what a write to stdout does once its reader has closed the pipe: `.exit`, the default, ends the program with status 0; `.die` kills it by SIGPIPE; `.inherit` is `.die`, or `.exit` when the program's parent ignored SIGPIPE |
| `sync()` | writes out everything every file system holds for its devices, as sync(2) does; it runs on the blocking pool, so only its task waits, and cannot fail. `File.sync_fs` ([std.file](#stdfile)) writes out one file system |

`rig run file.rig -- a b` passes `a` and `b` to the program, and a
built executable takes its arguments as usual. The first argument is
the path the program was started by: under `rig run`, that of the
executable `rig` built in its cache. With `fun main() -> Int`
([SPEC §1](../SPEC.md#1-programs)), a program also reports an exit
status:

```rig
use std.os

fun main() -> Int
  args = os.args()
  if args.len < 2
    print("usage: greet NAME")
    return 0
  for name in args[1..]
    print("hello", name)
  0
```

```output
usage: greet NAME
```

```rig
use std.os

sub main()
  home = os.env("RIG_EXAMPLE_UNSET") ?? "nowhere"
  print(home)
```

```output
nowhere
```

`exit(code)` ends the program now, from `main` or from any task, with
exit status `code`, from 0 to 255 (another value panics). Drops and
`defer`s don't run; output written through std's `print` and `warn` is
flushed. The program's other tasks end with it, wherever they are, and
a debug build runs no leak check, since the memory goes with the
process. To end with every drop and `defer` run, return from `main`:
`fun main() -> Int` gives the status.

```rig
use std.os

sub main()
  defer print("not printed")
  print("done early")
  os.exit(0)
  print("not reached")
```

```output
done early
```

When stdout is a pipe whose reader has closed it (`prog | head -1`),
the program ends quietly with status 0 by default ([SPEC
§17](../SPEC.md#output)). `on_broken_pipe(.die)` makes it die
by SIGPIPE there instead, as a C program and Go's do, so a shell sees
status 141 and a script under `set -o pipefail` sees the program was
cut off; `on_broken_pipe(.exit)` puts the default back.
`on_broken_pipe(.inherit)` follows the program's parent, as uutils'
coreutils do: it is `.die`, unless the program started with SIGPIPE
ignored (`trap '' PIPE` in the shell that ran it), when it is `.exit`,
so a write of `io.stdout()` fails and the program can say `write
error` and exit 1. The choice is
the program's, from `main` or any task, and covers both ways of writing
stdout: a `print`, and a write or flush of `io.stdout()`
([std.io](#stdio)), which by default fails with
`file.Error.broken_pipe` and with `.die` ends the program the same
way. It covers stdout alone: a failed write to stderr is still dropped
or failed, and a socket whose other end closes still fails the write
with `net.Error.closed`. `yes` calls
`os.on_broken_pipe(.die)`, so `yes | head -1` ends it with status 141,
as it ends GNU's.

```rig
use std.os

sub main()
  os.on_broken_pipe(.die)
  for 0..3
    print("y")
```

```output
y
y
y
```

`memory()` reads the totals the allocator keeps as it goes, for a
report such as "Memory used". A debug build counts each allocation's
own length. A release build counts each block at the size its
allocator keeps for it, and adds each thread's count to the totals
every 64 KiB or 1,024 allocations, so with tasks on several threads a
reading may trail by that much for each; the calling thread's own count
is always in, and a program on one thread reads them exactly. Only a
program that names `os.memory` counts; any other's allocator does not.

```rig
use std.os

sub main()
  before = os.memory()
  v = List[Int]()
  for i in 0..100_000
    !v.push(i)
  held = os.memory()
  <v
  after = os.memory()
  print(held.live - before.live >= 800_000, held.allocs > before.allocs)
  print(after.live < held.live, after.peak >= held.live)
```

```output
true true
true true
```

## std.file

Files, and what is at a path. A relative `path` starts at the working
directory.

| Function | Result |
|---|---|
| `read(path: ?String) -> String?!` | the file at `path` as a fresh `String` of exactly its bytes; `none` when nothing is there. A regular file is read up to the size it has when opened: bytes another writer adds while it is read are left out, as if they came after. One that reports no size (a pipe, a device, a Linux `/proc` file) is read to its end |
| `write(path: ?String, data: ?String, parents: Bool = false)!` | writes `data` as the whole file at `path`, creating it or replacing what it holds |
| `append(path: ?String, data: ?String, parents: Bool = false)!` | writes `data` at the end of the file at `path`, creating it when it is not there |
| `exists(path: ?String) -> Bool!` | whether anything is at `path`, following symbolic links: a link that names nothing is not |
| `stat(path: ?String) -> Stat?!` | what is at `path`: its `kind`, whether it is a `link`, its `size`, and when it was `modified`; `none` when nothing is there |
| `read_dir(path: ?String) -> List[Entry]?!` | the entries of the directory at `path`, sorted by name, each with its `name`, `kind`, and `link`; `none` when nothing is there |
| `realpath(path: ?String) -> String?!` | the absolute path `path` names, every symbolic link in it resolved; `none` when nothing is there |
| `read_link(path: ?String) -> String?!` | what the symbolic link at `path` holds, the path it names as written in the link, not resolved, so it may be relative to the link's directory; `none` when nothing is there, and `file.Error.invalid` when `path` is not a link |
| `mkdir(path: ?String, parents: Bool = false)!` | makes the directory `path`; a directory there already is fine |
| `rename(from: ?String, to: ?String)!` | moves what is at `from` to `to`, replacing a file there |
| `remove(path: ?String) -> Bool!` | removes the file, or empty directory, at `path`, whichever is there, as C's `remove` does: `true`, or `false` when nothing was there |
| `unlink(path: ?String) -> Bool!` | removes what is at `path` but a directory, a symbolic link itself and never what it names: `true`, or `false` when nothing was there. A directory fails with the system's reason: `is_directory` on Linux, `not_permitted` on macOS |
| `rmdir(path: ?String) -> Bool!` | removes the empty directory at `path`: `true`, or `false` when nothing was there. A file fails with `not_directory`, a directory that holds entries with `not_empty` |
| `open(path: ?String, wait: Bool = true) -> File?!` | the file at `path`, to read; `none` when nothing is there. With `wait: false` the open does not wait for a FIFO's writer or a device to be ready, and the reads after it wait as any read does |
| `create(path: ?String, parents: Bool = false) -> File!` | the file at `path`, created or emptied, to write |

**`rmdir` removes an empty directory, as `mkdir` makes one; `unlink`
removes anything else.** Each is one system call, so a program that must
not remove the other kind needs no `stat` first, which another process
could make wrong before the removal, and each failure is the system's
own: `rmdir` of a file is `not_directory`, as `rmdir(1)` reports it.
Where the systems differ, each call gives its system's answer: macOS
follows a link named with a trailing `/` (`rmdir("link/")` removes the
directory the link names), where Linux fails with `not_directory`.
`remove` stays either, as C's `remove` and Go's `os.Remove` are.

```rig
use std.file

sub main()!
  file.write("out/rm/f", "x", parents: true)!
  _ = file.rmdir("out/rm/f") catch |e|
    print(e)
    false
  print(file.unlink("out/rm/f")!, file.rmdir("out/rm")!, file.rmdir("out/rm")!)
```

```output
file.Error.not_directory(path: "out/rm/f")
true true false
```

**`parents: true` makes the missing directories on the way.** `write`,
`append`, `create`, and `mkdir` take it, with one default everywhere,
as Python's `Path.mkdir(parents=False)` does: without it, a directory
on the way that is missing fails with `file.Error.not_found`, so a typo
in a path is reported rather than made into a directory.

**`none` means nothing is there; every other failure is an error.** A
call that looks for something gives `none` only when nothing is at the
path (nothing by its name, or a file where a directory on the way to it
would be), and fails with a `file.Error` for anything else: a path that may
not be read, a directory where a file is wanted, an I/O error. So
`file.read(p)! ?? String()` treats a missing file as empty and still
reports a file it may not read.

| Error | When | `reason` |
|---|---|---|
| `not_found` | nothing is at the path, or at a directory on the way to it (an empty path), for a call that needs something there; a missing directory on the way without `parents: true` | No such file or directory |
| `already_exists` | something is at the path already: `mkdir` where a file is | File exists |
| `denied` | the permissions do not allow it | Permission denied |
| `not_permitted` | the system does not allow it whatever the permissions: removing a device, another user's file in a sticky directory | Operation not permitted |
| `read_only` | the file system is read-only | Read-only file system |
| `not_directory` | the path given `read_dir` or `rmdir` names a file, or a file stands where a call needs a directory on the way | Not a directory |
| `is_directory` | the path names a directory, where a file is wanted | Is a directory |
| `not_empty` | `remove` or `rmdir` of a directory that holds entries | Directory not empty |
| `link_loop` | symbolic links on the path name one another, or too many of them | Too many levels of symbolic links |
| `name_too_long` | the path, or a name in it, is longer than the system takes | File name too long |
| `busy` | what the call needs is in use: a mount point | Resource busy (macOS), Device or resource busy (glibc) |
| `cross_device` | `rename` across file systems | Cross-device link (macOS), Invalid cross-device link (glibc) |
| `no_space` | no space is left on the device | No space left on device |
| `invalid` | the system rejects an argument: a directory moved into itself, a path with a 0 byte | Invalid argument |
| `bad_descriptor` | the file is not open for this: a write to a file opened to read, a read of stdout, a standard stream the program was started without | Bad file descriptor |
| `broken_pipe` | a write to a pipe or a socket whose reader has closed it | Broken pipe |
| `io` | the device failed to read or write | Input/output error |
| `failed` | anything else: too many open files, a file too large, a quota | Unknown error |

Each member is one reason the system gives (an `errno`), and carries
`path: String`, the path the call was given (`from` for `rename`), or
for a `File`'s method the path the system gives for its descriptor
(`/dev/stdin`, `/dev/stdout`, `/dev/stderr` for 0 to 2; on Linux a
pipe's is `pipe:[N]`; "" when it gives none). The set is `open error`:
a later version may add members and fields, each field it adds with a
default, so a `match` on it ends with `_`, binds the path by name,
`.not_found(:path)`, and a program builds one by name too,
`file.Error.not_found(path: root)`, which no later field breaks. Each call
fails with `file.Failure`, `file.Error | task.Error`, since each is a
waiting point. `file.reason(e) -> Static` is the system's own words
for a member, as `strerror` gives them, so a program reports a failure
as the system's tools do: `cat: f: No such file or directory`.

```rig
use std.file

sub main()
  _ = file.create("no/such/dir/f") catch |e|
    match e
      .not_found(:path) => print(String(path, ": ", file.reason(e)))
      _ => print(e)
    return
```

```output
no/such/dir/f: No such file or directory
```

**Each call is a fallible waiting point.** One that may wait runs on
the blocking pool while its task waits, so other tasks go on: a read of
anything but a regular file (a FIFO, a device), every open of a `File`,
and every write, rename, `mkdir`, and removal. A read of a regular file,
and `exists`, `stat`, `realpath`, `read_link`, and `read_dir`, which
only look at a path, run in the task, as Go's and Rust's do: on a local disk the call
takes less time than a trip to the pool and back, and none of them
waits on another process. To do several at once, make them tasks and
wait with `>`, as for any call. Like a socket's calls
([std.net](#stdnet)), it fails with `task.Error.canceled` in a canceled
task and with `task.Error.timeout` past the task's deadline
(`time.within`): before it starts, and while it waits, so a cancel or a
deadline ends the wait for a call that blocks (a read of a pipe no one
writes), with or without tasks. A call waiting on another process (an
open of a FIFO, a read of an empty pipe, a write to a full one) stops
there; one still to start never starts; one under way on the disk runs
on to its end, and what it gives is dropped: a write may still happen,
and a file it opened is closed. A call in the task runs to its end
before its task stops: on a slow disk, or a network file system, it
holds its worker as long as the system takes.

A `File` reads and writes from where its last read or write ended, with
the methods a `net.Stream` has, and closes when it is dropped. The
standard streams are `File`s too ([std.io](#stdio)), which stay open:

| Method | Result |
|---|---|
| `f.read(!@, into: !String, max: Int) -> Int!` | reads up to `max` bytes onto the end of `into`, into its own buffer: how many, or 0 at the end of the file |
| `f.write(!@, bytes: ?String)!` | writes all of `bytes`, with nothing added |
| `f.flush(!@)!` | writes out what `print` has buffered, when `f` is stdout; nothing for any other file, whose writes are not buffered |
| `f.sync(!@)!` | writes the file's bytes and what the file system records of it (its size, its times) out to the device, and waits until the device has them: fsync, or on macOS `F_FULLFSYNC`, which also asks the drive to empty its cache. On stdout, what `print` buffered goes first |
| `f.sync_data(!@)!` | the same for the bytes and what reading them back needs (the size), not the times: fdatasync; on macOS, `sync` |
| `f.sync_fs(!@)!` | writes out everything waiting for the file system that holds the file: Linux's syncfs; other systems have no such call, and write out every file system, as `os.sync()` does |
| `f.is_terminal(?@) -> Bool` | whether the file is a terminal (isatty); for a standard stream, the stream the program was started with; a closed one is not |

**`sync` makes a write last.** A write is done when the system has the
bytes, before its device does; `sync` waits until the device has them,
so a crash or power loss after it keeps them, which `dd conv=fsync` and
`shred` need. It is a fallible waiting point on the blocking pool, as a
read is, and a file open to read can be synced too. A pipe or a socket
cannot be (`file.Error.invalid`); a terminal can on macOS, not on Linux.
`is_terminal` is one question to the system, asked on the task's own
thread, so it is no waiting point and cannot fail: `ls` prints columns
when `io.stdout().is_terminal()`.

**`wait: false` opens a FIFO without its writer.** An open of a FIFO to
read waits until something opens it to write; with `wait: false` it
returns at once, as `sync` and `tail --pid` need, and a read with no
writer gives the end of the file, 0 bytes. The File waits on its reads
as any File does, on the blocking pool, since concurrency comes from
tasks. On macOS a FIFO's descriptor is left nonblocking, whether the
open waited or not, and a read that finds no bytes waits in a poll of
at most 64 ms and reads again: a read parked in the kernel there can
miss a writer that opens the FIFO and closes it, writing nothing, and
wait for good, and its poll never reports the writers gone. A whole
read (`file.read`) of a FIFO waits the same way.

```rig
use std.file
use std.io

sub main()!
  file.write("out/sync/f", "kept\n", parents: true)!
  if file.open("out/sync/f", wait: false)! as f
    !f.sync_data()!
    print(f.is_terminal())
  print(io.stdout().is_terminal())
  _ = file.remove("out/sync/f")!
  _ = file.remove("out/sync")!
```

```output
false
false
```

**A read goes into the caller's buffer.** When `into` has room for `max`
more bytes, the read fills that room and allocates nothing, so one
buffer, cleared with `!buf.clear()` and read into again, carries a whole
file through: `!buf.reserve(n)` makes the room once. A buffer without
room grows first, and a `String` with no buffer at all gets one cut to
what came, so a small read keeps no room for `max`. A read that a cancel
or a deadline ends before it starts leaves `into` as it was; one on the
blocking pool that it ends while the read is under way leaves `into`
empty, its buffer kept by the read, which drops it as it ends.

```rig
use std.file

# Copy the file at `from` to `to`, a block at a time, through one buffer.
sub copy(from: ?String, to: ?String)!
  if file.open(from)! as src
    dst = file.create(to, parents: true)!
    buf = String()
    while !src.read(!buf, 65536)! > 0
      !dst.write(buf)!
      !buf.clear()

sub main()!
  copy("examples/hello.rig", "out/hello.rig")!
```

A `kind` is `Kind.file`, `Kind.directory`, or `Kind.other` (a device,
a pipe, a socket). `stat` and `read_dir` follow a symbolic link to give
the kind of what it names, and say with `link` that the path itself is
one; a link that names nothing is a link of kind `other`, so
`file.stat(p)! != none` asks whether anything is at `p`, a broken link
included, as Go's `os.Lstat` does, and `file.exists(p)!` whether what
is there leads anywhere, a broken link not, as Python's
`os.path.exists` and Go's `os.Stat` do. A `kind` of `Kind.file` asks
whether a file is there to read. `modified` is when the contents last
changed, in nanoseconds since 1970-01-01 00:00 UTC, of what a link
names. `read_dir` leaves out `.` and `..`, and sorts by the names'
bytes.

```rig
use std.file

sub main()!
  if file.stat("examples")! as s
    print(s.kind, s.is_link, s.modified > 0)
  if file.read_dir("examples")! as entries
    print(entries.len > 0, entries[0].kind)
  print(file.stat("no/such/file")! == none, file.realpath("no/such/file")! == none)
```

```output
.directory false true
true .file
true true
```

`read`'s bytes are the file's as they are: none added, and none checked
to be UTF-8, so a binary file reads as well as text. The `String` is
the caller's, like any other, and its buffer holds exactly the file's
bytes, with no spare room past them. A pipe or a device, which has no
size, is read to its end, so one that never ends (`/dev/zero`) is read
until memory runs out, and a pipe with no writer waits, as Go's
`os.ReadFile` does. A file too large for memory panics as any
allocation that fails does.

```rig
use std.file

sub main()!
  if file.read("examples/hello.rig")! as source
    end = source.index_of("\n") ?? source.len
    print(source[..end])
  print(file.read("no/such/file")! == none)
  _ = file.read("examples") catch |e|
    print(e)
    none
```

```output
# The smallest meaningful Rig program.
true
file.Error.is_directory(path: "examples")
```

The suite runs these examples from the repository's root, where
`examples/hello.rig` is.

`write` creates the file, or replaces what it holds; with
`parents: true` it first makes each directory on the way to it that is
missing, as Go's `os.MkdirAll` and `os.WriteFile` do together. None of
`write`, `append`, and `create` is atomic: a reader at the same time may see part of the bytes.
To replace a file whole, write another beside it and `rename` it over
the first.

```rig
use std.file

sub main()
  file.write("out/gen/main.zig.tmp", "pub fn main() void {}\n", parents: true) catch |e|
    print("cannot write:", e)
    return
  file.rename("out/gen/main.zig.tmp", "out/gen/main.zig") catch |e|
    print("cannot rename:", e)
```

## std.io

The standard streams, and moving bytes between what reads and what
writes. A `file.File` ([std.file](#stdfile)) and a `net.Stream`
([std.net](#stdnet)) read and write with the same two methods,
`read(!@, into, max) -> Int!` and `write(!@, bytes)!`, and `io.copy`
takes either at each end.

| Function | Result |
|---|---|
| `stdin() -> file.File` | standard input, descriptor 0, to read |
| `stdout() -> file.File` | standard output, descriptor 1, to write through `print`'s buffer |
| `stderr() -> file.File` | standard error, descriptor 2, to write after what `print` buffered |
| `copy(!from, !to) -> Int!` | reads `from` to its end, writing all of it to `to`, 64 KiB at a time through one buffer, with no allocation or copy for each block: how many bytes |

**The standard streams are `File`s**, so a function that takes a
`file.File` takes one, and `io.copy` copies to or from one: `cat` is
`io.copy(!f, !out)` for each file, with standard input for `-`. Each call
gives a handle on the same stream, and dropping one leaves the stream
open. A write takes bytes as they are, with no newline added.

**stdout and `print` share one buffer**, so what each writes comes out
in the order written ([SPEC §17](../SPEC.md#output)): a write goes into
the buffer, which is written out when it fills, when stdout is a
terminal, before anything goes to stderr, at `!out.flush()`, and as
the program ends. A write to stderr first writes out that buffer, as
`warn` does, then goes straight to the stream, so a prompt with no
newline shows at once. A write to a standard stream runs on the task's
own thread, as `print` does, so it is not a waiting point.

**A write that fails is an error**, a `file.Error`
(`broken_pipe`, `no_space`, `bad_descriptor`), and the program goes on;
the bytes it could not write are dropped. A program that calls
`os.on_broken_pipe(.die)` ([std.os](#stdos)) dies by SIGPIPE instead of
seeing `broken_pipe` on stdout, as one that calls
`os.on_broken_pipe(.inherit)` does unless it started with SIGPIPE
ignored. What a `print` buffered after
a write is written out as `print`'s own are, and a failure then ends the
program as `print`'s does: a program that must report its own failures,
as the system's tools do, ends with `!out.flush()!`.

```rig
use std.io

sub main()!
  out = io.stdout()
  err = io.stderr()
  !out.write("1 + 1 = ")!
  print(1 + 1)
  !err.write("checked\n")!
  !out.write("done")!
  !out.write("\n")!
  !out.flush()!
```

```output
1 + 1 = 2
done
```

```stderr
checked
```

It fails as the reads and writes fail, with a `file.Error`, a
`net.Error`, or a `task.Error`, once what it read before has been
written. Rig has no interfaces, so the checker types the call, as it
does `http.serve`: each end must be a `file.File` (a standard stream
among them) or a `net.Stream`, passed as a write view.

```rig
use std.file
use std.io
use std.net

# Send the file at `path` to the next client of `l`.
fun send_file(l: ?net.Listener, path: ?String) -> Int!
  c = l.accept()!
  if file.open(path)! as f
    return io.copy(!f, !c)!
  0
```

## std.time

The monotonic clock, lengths of time, and waiting. A length of time is
a `Duration`: an exact, signed length, its whole seconds, an `Int`, and
the nanoseconds after them, so about 292 billion years either way; the
range is symmetric, so negating a duration never leaves it. A call
gives one wherever a parameter is typed `Duration`, in any module, in a
duration form ([SPEC §18](../SPEC.md#durations)): bare, a number of
seconds, an `Int` or a `Float`, `time.sleep(2)`, `time.sleep(0.5)`;
units' keywords and their numbers, from `ns:` to `hours:`,
`time.sleep(ms: 40)`, which add up, each unit at most once,
`time.sleep(hours: 1, minutes: 30)`; or a `Duration`, `time.sleep(d)`.
A `Float` is rounded to the nearest whole nanosecond, a half away from
zero (`ns: 2.5` is 3 nanoseconds), before the parts are added. A
duration takes no `days:` or `weeks:`, since a day is not always 24
hours. Every parameter below typed *duration* takes these forms.

Every call of std.time is total or returns `!`; none panics on any
value, and nothing saturates. A constant form beyond the range, or not
finite, is a compile error. A number known only as the program runs
always fits when it is an `Int` of `ns:`, `us:` or `ms:`; any other (a
`Float`, an `Int` of seconds or more, several units summed) can leave
the range, so it joins the failure of a call that returns `!`
(`i.add(minutes: n)!`, failing with the callee's `range`, or `invalid`
for a `Float` that is not finite), a wait clamps it (below), and
anywhere else it is a compile error whose fix makes the conversion
visible: `time.duration(minutes: n)!`. A reading of the monotonic clock
is a `Stopwatch`, started by `Stopwatch.start()`, which only gives the
time between readings (`sw.elapsed()`, the time since), so it cannot be
mixed up with the wall clock; a reading is never negative and
stays within 146 years of the clock's zero, so the time between two
cannot fail.

| Member | Result |
|---|---|
| `Stopwatch.start() -> Stopwatch` | a stopwatch started now: the monotonic clock's reading, which never goes back |
| `duration(`*duration*`) -> Duration` | a duration form as a value: `time.duration(ms: 250)`, `time.duration(5)`. A form that cannot fail gives a `Duration`; one that can, given a number known only as the program runs, a `Duration!`: `time.duration(minutes: n)!` |
| `Stopwatch.at(`*duration*`) -> Stopwatch!` | the reading a duration after the monotonic clock's zero, for a test or code handed the time rather than reading it: `Stopwatch.at(0)!`. Fails with `time.Error.range` when that is negative or past 146 years |
| `m.add(`*duration*`) -> Stopwatch!` | the reading a duration after `m`, a deadline, `m.add(120)!`; before it when the duration is negative. Fails as `at` does |
| `m.since(earlier: Stopwatch) -> Duration` | the time from `earlier` to `m`; negative when `earlier` is the later one |
| `m.elapsed() -> Duration` | the time from `m` to now |
| `sleep(`*duration*`)!task.Error` | wait at least a duration, `time.sleep(ms: 40)`; not at all when it is not positive. In a canceled task it fails with `task.Error.canceled` ([std.task](#stdtask)), and past a deadline with `task.Error.timeout`, sleeping only until the deadline |
| `after(`*duration*`)` | a deadline arm of `task.select`, `late: time.after(ms: 50)`, which completes once the duration has passed since the select made it; it stands only in a select ([SPEC §18](../SPEC.md#channels)) |
| `within[R](`*duration*`, f: once ?fun() -> R!) -> R!` | run `f` with a deadline a duration from now, `time.within(ms: 50, \|\| work()!)`, and give what it gives: every fallible waiting point `f` reaches after the deadline fails with `task.Error.timeout`, and the tasks it starts keep the deadline. `f` is called once, so it may move in a task, or a set, started before it and wait for it: `time.within(2, \|<t\| >t!)`. Inside another deadline, the earlier one holds ([SPEC §18](../SPEC.md#deadlines)) |
| `since_start() -> Duration` | the time since the program started, which a function value can read with no `Stopwatch` to hold. Only a program that names it reads the clock as it starts |

A negative constant given to `sleep`, `within`, `after`, or `per:` (of
`task.supervise` and `*Actor.supervised`, which takes seconds or a
`Duration` by its own name) is rejected. A wait never fails on its
duration: a negative value as the program runs counts as zero, and one
longer than the scheduler holds, about 292 years, waits as long as it
can; a `Float` known only as the program runs is refused, with the fix
`time.duration(x)!`, so a number that is not finite never reaches a
wait. Under the deterministic scheduler every clock here is virtual.

```rig
use std.time

sub main()!
  start = time.Stopwatch.start()
  time.sleep(ms: 5)!
  print(start.elapsed() >= time.duration(ms: 5))
  print(time.Stopwatch.start().since(start) > time.duration(0))
  print(time.since_start() >= time.duration(ms: 5))
```

```output
true
true
true
```

Readings order by time, so `<`, `max`, and a `Map`'s keys take
them. Code handed the time, a protocol's timers or a test, names
readings with `Stopwatch.at` and moves them with `add`:

```rig
use std.time

sub main()
  start = time.Stopwatch.at(0)!
  rekey = start.add(120)!
  reject = start.add(180)!
  now = start.add(150)!
  print(now >= rekey, now >= reject, max(rekey, reject) == reject)
  print(reject.since(now))
```

```output
true false true
30s
```

### Duration

A `Duration` compares with `==`, orders with `<`, and keys a `Map`. It
has no operators: its arithmetic can leave the range, so each call
that can returns `!`, failing with `time.Error.range` past either end,
and `div(0)` with `time.Error.invalid`. A method that takes a `Duration`
takes a duration form: `d.add(ms: 5)!`. A total kept over a loop is
`total = total.add(d)!`, and a mean `total.div(n)!`.

| Member | Result |
|---|---|
| `d.hours()`, `d.minutes()`, `d.seconds()` | the whole total in each unit, an `Int`, truncated toward zero: -1.5 seconds has `seconds()` of -1 |
| `d.ms()`, `d.us()`, `d.ns()` | the whole total in each unit, an `I128`, exact: 292 billion years of nanoseconds do not fit an `Int`; `Int(d.ns())` where an `Int` is wanted and the duration is short, as a monotonic clock's are |
| `d.float_seconds() -> Float` | the seconds, with their fraction |
| `d.subsec_ns() -> Int` | the part below a whole second, with the duration's sign: not a total |
| `Duration.from_parts(seconds: Int, ns: Int) -> Duration!` | the duration of `seconds` and `ns` more nanoseconds, which agree in sign and `ns` within ±999,999,999, or it fails with `time.Error.invalid`, and with `time.Error.range` for `Int.min` seconds, past the range; with constant arguments it is checked as Rig compiles and takes no `!` |
| `Duration.min`, `Duration.max` | the shortest and the longest duration: ±(2^63 - 1) seconds and 999,999,999 nanoseconds |
| `d.add(`*duration*`)!`, `d.sub(`*duration*`)!` | the sum and the difference; fail with `time.Error.range` beyond the range |
| `d.mul(n: Int)!`, `d.div(n: Int)!` | the duration `n` times over, failing with `time.Error.range` beyond the range; and divided by `n`, truncated toward zero, failing with `time.Error.invalid` for 0 and only then |
| `d.neg()`, `d.abs()` | the duration negated, and without its sign; they do not fail, the range being symmetric |
| `d.round(`*unit*`: n)!`, `d.floor(`*unit*`: n)!` | the nearest multiple of `n` of one unit, from `ns:` to `hours:`, a half away from zero, and the one at or before it, toward negative infinity: `d.round(minutes: 15)!`. A call names exactly one unit by its keyword, never a duration's several, and an increment from 1 to 1,000,000,000, checked where it is called when it is a constant, and failing with `time.Error.invalid` when it is not; a result beyond the range fails with `time.Error.range`; neither is taken as a value |
| `print(d)`, `String(d)` | the friendly form: each unit that is not zero, from the hour down, `2h 30m`, `1ms 234us 567ns`, `-1s 500ms`, `0s`, `9600h` |
| `d.iso() -> String` | ISO 8601: `PT2H30M`, `PT0.001234567S`, `-PT1.5S`, `PT0S`, `PT9600H` |
| `Duration.parse(s: ?String) -> Duration!` | ISO 8601, or the friendly form as Jiff reads it: `1.5h`, `1h30m`, `1 hour, 30 minutes`, `01:30:00`, `2h 30m ago`, `1500ms`, `+1h`, `µs` as well as `us`, and a leading `-` for the whole. Units run from the hour down, each once, a fraction only on the last; a unit of a day or more is refused. Fails with `time.Error.invalid`, also beyond the range |

```rig
use std.time

sub main()!
  d = time.duration(minutes: 90)
  print(d.hours(), d, d.iso())
  print(d.add(ms: 1500)!, d.round(hours: 1)!, time.duration(-1.5).floor(seconds: 1)!)
  print(time.Duration.parse("1 hour, 30 minutes")! == d, time.Duration.parse("PT1.5H")!)
  late = time.Duration.max.add(1) catch time.Duration.max
  print(late)
```

```output
1 1h 30m PT1H30M
1h 30m 1s 500ms 2h -2s
true 1h 30m
2562047788015215h 30m 7s 999ms 999us 999ns
```

## std.datetime

The calendar, the clock face, and the wall clock: a `Date` is a day on
the proleptic Gregorian calendar, from -9999-01-01 to 9999-12-31, with a
year 0 (1 BCE, as in ISO 8601); a `Time` a time of day on the clock
face, to the nanosecond; a `DateTime` a date and a time of day with no
zone, as a Postgres `timestamp` or an HTML `datetime-local` holds one,
every day of it 24 hours; a `Weekday` a day of the week, `.monday` to
`.sunday`; a `Timestamp` an exact point on the shared timeline, the
same everywhere, from -9999-01-02T01:59:59Z to
9999-12-30T22:00:00.999999999Z; a `TimeZone` a named zone or a fixed
offset ([Zones](#zones)); and a `ZonedDateTime` an instant in a zone
([Zoned values](#zoned-values)). Each is plain data: `==` compares two,
`<` orders them (not zones), a `Map` keys on one, and `print` writes ISO 8601, an
`Timestamp` RFC 3339 in UTC, a zone its name, and a zoned value RFC 9557. Nothing here allocates but a zone's `name()`,
a zoned value's `offset_text()`, `format` and `try_format`, and `local()`. The calendar
math is Jiff 1.0.0's ([design/datetime.md](design/datetime.md)), and a
program that only sleeps or times, using `std.time` alone, loads none of
it.

A value is made from parts or text by a fallible function, which fails
with `datetime.Error.range` when the parts are not a real value in the
range and `datetime.Error.invalid` when the text is not the type's form.
A maker from parts whose every argument is a constant is checked as Rig
compiles and gives the plain type, with no `!`, and a constant it
refuses is a compile error ([SPEC §13](../SPEC.md#13-errors)):
`Date.new(2026, 1, 31)` is a `Date`, and `Date.new(y, 1, 31)!` with a
`y` known only as the program runs is fallible.
Every call is total or returns `!`, and none panics on any value
([design/datetime.md](design/datetime.md), "Total or visible"):
arithmetic that walks past the range, `add`, `round`, and `floor` of a
`Date`, a `DateTime`, a `Timestamp`, and a `ZonedDateTime`, and a zoned
value's `start_of_day()`, fails with `datetime.Error.range`,
and a computed increment `round` does not take with
`datetime.Error.invalid`. A program that wants the end of a range asks
for it by name, `d.add(days: n) catch datetime.Date.max`, never with a
value that gives a wrong date without a word, as `?? d` would.

| Member | Result |
|---|---|
| `Date.new(year: Int, month: Int, day: Int) -> Date!` | the date, failing with `range` when it is not a real one; with every argument a constant, a `Date` checked as Rig compiles: `Date.new(2024, 2, 29)`, and `Date.new(2023, 2, 29)` is refused |
| `Time.new(hour: Int, minute: Int, second: Int, ns: Int = 0) -> Time!` | the time of day, as `Date.new`: `Time.new(8, 30, 0)`, `Time.new(8, 7, 3, ns: 500)`, and `Time.new(23, 59, 60)` is refused |
| `DateTime.new(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0, ns: Int = 0) -> DateTime!` | the date and time, as `Date.new`: the date by position and the clock by name, each part 0 when left out, `DateTime.new(2026, 11, 17, hour: 8, minute: 30)` |
| `Date.min`, `Date.max`, and the same of `Time`, `DateTime`, and `Timestamp` | the ends of each range: -9999-01-01 and 9999-12-31; 00:00 and 23:59:59.999999999; the two joined; and the first and last instant |
| `d.at(t: Time) -> DateTime`, `dt.date()`, `dt.time()` | a date and a time joined, and taken apart |
| `year()`, `month()`, `day()`, `weekday()`, `day_of_year()`, `days_in_month()`, `iso_week()`, `iso_week_year()` | a `Date`'s and a `DateTime`'s readers, each an `Int` but `weekday()`: the month is 1 to 12, the day of the year 1 to 366; 2025-12-29 is in ISO week 1 of 2026 |
| `hour()`, `minute()`, `second()`, `nanosecond()` | a `Time`'s and a `DateTime`'s readers; `nanosecond()` is the whole part below the second, 0 to 999,999,999 |
| `d.add(..period: Period) -> Date!` | the date the calendar amounts later, the fields of the group `period` (`years:`, `months:`, `weeks:`, `days:`, each 0 when left out), each by name and of either sign: years and months first, together as months, a day past the month's end becoming its last day (Jan 31 and a month is Feb 28, or 29); then weeks and days (Jan 31, a month and a day, is Mar 1). Fails with `range` when a step leaves the range, also for amounts too large to sum. `d.add(hours: 1)` is a compile error |
| `dt.add(duration: time.Duration? = none, ..period: Period) -> DateTime!` | the same, then a duration, every day 24 hours: by units' keywords, `dt.add(days: 1, hours: 2)!`, or by its name in a duration form ([std.time](#stdtime)), `dt.add(duration: span)!`, where a bare number is seconds, never a day; a duration form with a number known only as the program runs fails within the same `!` |
| `t.add(`*duration*`) -> Time` | the time a duration later, wrapping past midnight: 23:00 and two hours is 01:00. It is the sum on the clock face, exact for any duration, so it does not fail; a sum that must not pass midnight is a `DateTime`'s, whose date shows whether it did |
| `with(…)!` | the value with the fields given by name replaced, `d.with(day: 1)!`: a `Date`'s are the group `..date: DateFields` (`year:`, `month:`, `day:`), a `Time`'s the group `..clock: ClockFields` (`hour:`, `minute:`, `second:`, `ns:`), and a `DateTime`'s both; fails when that is not a real value |
| `Period`, `DateFields`, `ClockFields` | the groups of `add` and `with` ([design/options.md](design/options.md), section 2): objects whose fields are the options, `Period(months: 1)`, each `Int` field 0 and each `Int?` field `none` when left out, kept as values and given with a spread, `d.add(..monthly)!`, a field named beside the spread winning |
| `days_since(other)`, `weeks_since(other)`, `months_since(other)`, `years_since(other)` | the whole units from `other`, on a `Date` and a `DateTime`: positive when the value is the later, and `a.days_since(b)` is `-b.days_since(a)`. A count walks forward from the earlier value, so Jan 31 to Feb 28 is 0 months, and someone born on Feb 29 is a year older on Mar 1 in a common year |
| `since(other) -> time.Duration` | the time from `other`, on a `Time` (on the clock face, so 01:00 since 23:00 is -22 hours) and a `DateTime` (every day 24 hours), exact for any two values |
| `d.first_of_month()`, `d.last_of_month()` | the first and last day of the date's month |
| `d.nth_weekday(n, w: Weekday)!` | the `n`-th weekday `w` after the date, before it when `n` is negative, never the date itself; fails for an `n` of 0 or beyond the range |
| `d.nth_weekday_of_month(n, w: Weekday)!` | the `n`-th `w` of the date's month, from its end when `n` is negative: `n` is 1 to 5 or -1 to -5; fails when the month has no such day |
| `round(`*unit*`: n)`, `floor(`*unit*`: n)` | on a `Time` and a `DateTime`, the nearest multiple of one unit's increment, a half going to the later, and the one at or before it: `t.round(minutes: 15)`, `dt.round(minutes: 15)!`. The unit is `ns:` to `hours:`, with an increment that divides the next larger unit and is smaller than it, or on a `DateTime` `days: 1`; checked where it is called when it is a constant. A `Time` wraps past midnight and does not fail, so its increment is a constant; a `DateTime` carries into the next day, and fails with `range` past 9999-12-31 and with `invalid` for a computed increment it does not take |
| `parse(s)!` | a `Date`, `Time`, or `DateTime` from ISO 8601 as Jiff reads it, in the type's own form only: `2026-11-17`, `08:07:03.5`, `2026-11-17T08:07`, or a date alone for a `DateTime` at midnight; no offset, `Z`, or zone, and no date with a `Time` or time with a `Date`. A second of 60 is read as 59, and a year below 0 is written `-000001` |
| `w.iso_number()` | a `Weekday`'s number, Monday 1 to Sunday 7 |
| `Timestamp.now() -> Timestamp` | the wall clock: the system's idea of the current instant, which can be set, so it may jump; to time something, `time.Stopwatch.start()`. It is the real clock under the deterministic scheduler too |
| `Timestamp.from_unix_s(s: Int, ns: Int = 0) -> Timestamp!` | the instant `s` seconds and `ns` nanoseconds after 1970-01-01T00:00Z, as Unix tools count; the two may differ in sign and are summed: `from_unix_s(0, ns: -1)` is 1969-12-31T23:59:59.999999999Z. Fails with `range` beyond the range and for an `ns` outside ±999,999,999; with constant arguments it is checked as Rig compiles and takes no `!` |
| `Timestamp.from_unix_ms(ms: Int) -> Timestamp!`, `Timestamp.from_unix_us(us: Int) -> Timestamp!` | a JavaScript or Java time, and a count of microseconds; each fails with `range` beyond the range, and takes no `!` with a constant |
| `Timestamp.from_unix_ns(ns: Int) -> Timestamp` | an `Int` of nanoseconds, which reaches the years 1677 to 2262, inside the range, so it does not fail: Go's `UnixNano` read back |
| `Timestamp.from_unix_float(s: Float) -> Timestamp!` | a `Float` of seconds, as Python's `time.time()` writes it, from its exact value to the nearest nanosecond, a half away from zero; fails with `invalid` for a NaN and `range` for an infinity or beyond the range. A `Float` near 1.7e9 resolves only about 240 ns |
| `i.unix() -> time.Duration` | the time since 1970-01-01T00:00Z, negative before it, exact at any instant: `i.unix().seconds()`, which truncates, so half a second before 1970 is 0, or `i.unix().ns()`, an `I128` |
| `i.unix_s()`, `i.unix_ms()`, `i.unix_us()` | the whole seconds, milliseconds, and microseconds since 1970, each an `Int`, floored, as Unix tools count them: half a second before 1970 is -1 second. Exact at any instant, and each the inverse of its maker |
| `i.add(`*duration*`) -> Timestamp!` | the instant a duration later: `i.add(90)!`, `i.add(hours: 1, minutes: 30)!`; fails with `range` beyond the range. An instant has no calendar, so `i.add(days: 1)` is a compile error: a day on the clock is a zone's |
| `i.since(other: Timestamp) -> time.Duration` | the time from `other`, exact for any two instants |
| `i.round(`*unit*`: n)!`, `i.floor(`*unit*`: n)!` | the nearest multiple of one unit's increment counted from 1970, a half going to the later, before 1970 too, and the one at or before it: `i.round(seconds: 1)!` prints without a fraction. The unit is `ns:` to `hours:`, with an increment that divides a day; fails with `range` past either end, and with `invalid` for a computed increment it does not take |
| `Timestamp.parse(s)!` | an instant from RFC 3339 with any offset, as Jiff reads it: `2026-11-17T15:07:03.5Z`, `2026-11-17 08:07:03,5-07:00`, `t` and `z` in small letters. A zone in brackets after the offset is read and not used; text with no offset fails |

Every argument of `add` of a `Date`, a `DateTime`, and a `ZonedDateTime`, every `with`,
`round`, and `floor` is an option, given by
name ([SPEC "Functions"](../SPEC.md#functions)), so none is taken as a
value; a closure passes one. A recurrence anchors to its start: the k-th of a monthly
series is `start.add(months: k)!`, since stepping from the previous one
drifts (Jan 31, Feb 28, Mar 28). A period kept as a value is applied with
a spread, `start.add(..monthly)!`; `round` and `floor` name exactly one
unit, so they take no group and no spread.

```rig
use std.datetime

sub main()!
  due = datetime.Date.new(2027, 1, 31).add(months: 1)!
  print(due, due.weekday(), due.add(days: 1)!)
  print(datetime.Date.new(2024, 2, 29).add(years: 1)!, datetime.Date.new(2026, 11, 1).add(months: 1, days: -1)!)
  born = datetime.Date.new(2024, 2, 29)
  print(datetime.Date.new(2025, 2, 28).years_since(born), datetime.Date.new(2025, 3, 1).years_since(born))
  print(datetime.Date.new(2026, 11, 1).nth_weekday_of_month(4, .thursday)!, datetime.Date.new(2025, 12, 29).iso_week())
  quarterly = datetime.Period(months: 3)
  first = datetime.DateFields(day: 1)
  print(due.add(..quarterly)!, due.add(..quarterly, days: -1)!, due.with(..first)!)
```

```output
2027-02-28 Sunday 2027-03-01
2025-02-28 2026-11-30
0 1
2026-11-26 1
2027-05-28 2027-05-27 2027-02-01
```

```rig
use std.datetime

sub main()!
  dt = datetime.DateTime.parse("2026-03-08T02:30")!
  print(dt.add(days: 1)!, dt.add(duration: 0.5)!, dt.add(days: 1, hours: -1)!)
  print(dt.round(hours: 1)!, dt.floor(days: 1)!, dt.time().add(hours: 23))
  late = datetime.Time.new(23, 0, 0)
  print(datetime.Time.new(1, 0, 0).since(late), late.add(hours: 2))
  _ = datetime.Date.parse("2026-03-08T02:30") catch |e| print(e)
  datetime.Date.max.add(days: 1) catch |e| print(e)
  print(datetime.Date.max.add(days: 1) catch datetime.Date.max)
```

```output
2026-03-09T02:30:00 2026-03-08T02:30:00.5 2026-03-09T01:30:00
2026-03-08T03:00:00 2026-03-08T00:00:00 01:30:00
-22h 01:00:00
datetime.Error.invalid
datetime.Error.range
9999-12-31
```

An instant prints in UTC, and reads any offset:

```rig
use std.datetime

sub main()!
  i = datetime.Timestamp.parse("2026-11-17T08:07:03.512094-07:00[America/Denver]")!
  print(i, i.unix_s(), i.round(seconds: 1)!, i.floor(hours: 1)!)
  print(i.add(minutes: 90)!, i.add(minutes: 90)!.since(i), datetime.Timestamp.from_unix_ms(-1500))
  half = datetime.Timestamp.from_unix_s(0, ns: -500_000_000)
  print(half.unix().seconds(), half.unix_s(), half.unix_ms(), datetime.Timestamp.from_unix_ns(-1))
  print(datetime.Timestamp.max.since(datetime.Timestamp.min).hours(), datetime.Timestamp.max.unix().ns())
  print(datetime.Timestamp.now() > i)
```

```output
2026-11-17T15:07:03.512094Z 1794928023 2026-11-17T15:07:04Z 2026-11-17T15:00:00Z
2026-11-17T16:37:03.512094Z 1h 30m 1969-12-31T23:59:58.5Z
0 -1 -500 1969-12-31T23:59:59.999999999Z
175307564 253402207200999999999
true
```

### Zones

A `TimeZone` is a named zone of the zone data compiled into the
program, which carries every offset its place has had, historic seconds
included, or a fixed offset from UTC in whole minutes. It is plain data,
four bytes, and never allocates. The data is the IANA Time Zone Database
as Jiff 1.0.0 bundles it, `2026f`, and is never read from the system, so
a program gives the same answer on every machine; a program that uses no
zone carries none of it, and one that does carries about 100 KB of
tables ([design/datetime.md](design/datetime.md) §7.4 to §7.7).

| Member | Result |
|---|---|
| `TimeZone.named(name: ?String) -> TimeZone!` | the zone the data names `name`, in any ASCII case: `named("america/denver")` is `America/Denver`, and `UTC`, in any case, is `TimeZone.utc`. Fails with `unknown_zone` for a name the data does not hold; nothing falls back to UTC. A string literal is checked as Rig compiles and takes no `!`, `TimeZone.named("America/Denver")`, and one that names no zone is a compile error offering the nearest name |
| `TimeZone.fixed(hours: Int = 0, minutes: Int = 0) -> TimeZone!` | the fixed offset `hours` × 60 + `minutes` east of UTC, whole minutes within ±25:59, given by name and of one sign: -05:30 is `fixed(hours: -5, minutes: -30)`, and `fixed(minutes: 330)` is +05:30. Fails with `invalid` for two signs and `range` beyond ±25:59; with constant arguments it is checked as Rig compiles and takes no `!`. `fixed(hours: 0)` is `TimeZone.utc` |
| `TimeZone.utc` | UTC, the fixed zone of offset 0 |
| `TimeZone.parse(text: ?String) -> TimeZone!` | a name, as `named` reads one, or an offset of whole minutes, `+05:30`, `+0530`, or `+05`; `Z`, `z`, `+00:00`, and `-00:00` are `TimeZone.utc`. An offset with seconds, with one digit (`-7`), or beyond ±25:59 fails with `invalid`, and a name the data does not hold, `UTC+5` among them, with `unknown_zone`. `TimeZone.parse(tz.name())!` is `tz` |
| `tz.name() -> String` | a named zone's name as the data spells it, the one asked for, so `named("Asia/Calcutta")` stays `Asia/Calcutta`; a fixed zone's offset, `-07:00`; `UTC` for `TimeZone.utc` |
| `print(tz)`, `String(tz)`, `` `{tz}` `` | the zone's name, as `name()` gives it, written with no allocation |
| `tz.offset_at(i: Timestamp) -> time.Duration` | the zone's offset from UTC at the instant, east positive, `-7h` in Denver's winter, with a historic offset's seconds, `-44m 30s` in Monrovia before 1972 |
| `==`, `Hash` | two names of one zone are one zone: `Asia/Calcutta` equals `Asia/Kolkata`, the same primary identifier, but `Africa/Accra` does not equal `Africa/Abidjan`, whose rules are the same. A named zone never equals a fixed one (`Etc/GMT+7` and `fixed(hours: -7)`), and `TimeZone.utc`, `fixed(hours: 0)`, and `named("UTC")` are one value, apart from `named("Etc/UTC")` |
| `zone_names() -> []Static` | every name of the data, 598, in the order of their ASCII-lowercase bytes |
| `tzdb_version() -> Static` | the data's version, `2026f` |
| `local() -> TimeZone!` | the system's own zone, read each time it is called and never kept. `TZ`, when it is set: empty is `TimeZone.utc`; a zone's name, a leading `:` dropped and a path cut to what follows `zoneinfo/`; an absolute path with no `zoneinfo/`, read as a link and what it names, followed through up to eight links, cut the same way; or, not after a `:`, a rule with no daylight-saving part, `UTC0`, `EST5`, `<+08>-8`, as a fixed zone. Anything else fails with `unknown_zone`, and a set `TZ` never falls through. Otherwise the name the link `/etc/localtime` names, followed and cut the same way, and otherwise the name in `/etc/timezone`. A name the data does not hold fails with `unknown_zone`, and no zone to be found with `no_system_zone`: where `/etc/localtime` is a copy and not a link, as in some container images, and on Windows, set `TZ` to the zone's name. It reads the environment and the file system, so it allocates and may wait |

```rig
use std.datetime

sub main()!
  denver = datetime.TimeZone.named("America/Denver")
  winter = datetime.Timestamp.parse("2026-01-15T12:00:00Z")!
  summer = datetime.Timestamp.parse("2026-07-15T12:00:00Z")!
  print(denver, denver.offset_at(winter), denver.offset_at(summer))
  print(datetime.TimeZone.named("asia/calcutta").name(), datetime.TimeZone.named("Asia/Calcutta") == datetime.TimeZone.named("Asia/Kolkata"))
  india = datetime.TimeZone.fixed(hours: 5, minutes: 30)
  print(india.name(), india == datetime.TimeZone.parse("+05:30")!, datetime.TimeZone.fixed(hours: 0) == datetime.TimeZone.utc)
  monrovia = datetime.TimeZone.named("Africa/Monrovia")
  print(monrovia.offset_at(datetime.Timestamp.parse("1968-02-01T23:59:30Z")!))
  _ = datetime.TimeZone.parse("Mars/Base") catch |e| print(e)
  print(datetime.tzdb_version(), datetime.zone_names().len)
```

```output
America/Denver -7h -6h
Asia/Calcutta true
+05:30 true true
-44m 30s
datetime.Error.unknown_zone
2026f 598
```

### Zoned values

A `ZonedDateTime` is an instant in a time zone: the instant, the zone,
and the zone's offset at that instant, which give its date and time of
day on the zone's clock. It is plain data, 24 bytes. `==`, `<`, and
`Hash` take the instant alone, so noon in New York and 18:00 in Paris of
one instant are equal and one key in a `Map`, and `a.zone() == b.zone()`
compares the zones. It prints in RFC 9557, the offset rounded to the
minute and the zone's name in brackets,
`2026-11-17T08:07:03.512094-07:00[America/Denver]`, and `String(z)` read
back by `ZonedDateTime.parse` gives the same instant in the same zone,
except at a historic repeated time whose offsets have seconds, before
1972, where the offset written rounded to the minute is the one read:
New York's 12:01:58 on 1883-11-18, which local mean time (-04:56:02)
repeated, reads back 2 seconds off, as in Jiff
([design/datetime.md](design/datetime.md) §6.3 to §6.8, §8.1 to §8.3).

A time on the clock can be one a zone skips, as 02:30 when Denver's
clocks go from 02:00 to 03:00, or repeats, as 01:30 when they go back.
Where a date and time become an instant, `resolve:` chooses, by a
`Resolve`: `.compatible`, the default, takes a skipped time forward by
the length of the gap (02:30 is 03:30) and a repeated time's first;
`.earlier` and `.later` take a repeated time's first and second, and a
skipped time as the gap's length before it and after it (01:30-07:00
and 03:30-06:00); `.reject` fails with
`datetime.Error.skipped_or_repeated`. Gaps and repeats are found by
comparing offsets, so a zone whose data flags its winter as daylight
saving, as Dublin's does, gives the same answers.

| Member | Result |
|---|---|
| `i.in_zone(tz: TimeZone) -> ZonedDateTime` | the instant shown in `tz`; also on a zoned value, keeping its instant |
| `dt.in_zone(tz: TimeZone, resolve: Resolve = .compatible) -> ZonedDateTime!` | the instant a `DateTime` shows on `tz`'s clock, a skipped or repeated time as `resolve` says; fails with `range` beyond the range of instants |
| `d.in_zone(tz: TimeZone) -> ZonedDateTime!` | the first instant of a `Date` in `tz`: 00:00, or where the zone skips it the first time after (01:00 in São Paulo on 2015-10-18), and where it repeats it the first 00:00. A date skipped whole gives the next one's start (2011-12-30 in Apia is 2011-12-31T00:00). Fails with `range` beyond the range of instants: 9999-12-31 fails in UTC and not in Tokyo |
| `z.timestamp()`, `z.datetime()`, `z.date()`, `z.time()`, `z.zone()` | its parts |
| `z.offset() -> time.Duration`, `z.offset_text() -> String` | the zone's offset at the instant, `-7h`, and as text, `-07:00`, each with a historic offset's seconds, `-00:44:30` (Monrovia before 1972) |
| `year()` to `iso_week_year()`, `hour()` to `nanosecond()` | the readers of the date and time on the zone's clock |
| `z.add(duration: time.Duration? = none, ..period: Period) -> ZonedDateTime!` | years and months, then weeks and days, the group `period`, on the clock, as a `DateTime` adds them, a stored `Period` given whole, `z.add(..monthly, days: 3)!`; that time on the clock becomes an instant by `.compatible`; then the duration on the timeline. So `z.add(days: 1)!` is the same time tomorrow and `z.add(hours: 24)!` exactly 24 hours later, an hour apart across a change. When the months and the days each come to zero the instant is kept, so `add(days: 0)` on the second of a repeated time stays on it. The groups may differ in sign. Fails with `range` when a step leaves the range |
| `z.with(..date: DateFields, ..clock: ClockFields, resolve: Resolve = .compatible) -> ZonedDateTime!` | the fields given by name replaced, on the clock, as `DateTime.with` takes them, `z.with(hour: 12)!`: where the new time is repeated, the value's own offset is kept when it is one of the two, so the second 01:30 in Denver on 2026-11-01 with the minute set to 45 is 01:45-07:00; otherwise as `resolve` says. Fails with `range` when that is not a real value |
| `z.start_of_day() -> ZonedDateTime!` | the start of the value's date, as `d.in_zone(z.zone())!`; fails with `range` on the first date of the range |
| `z.round(`*unit*`: n)!`, `z.floor(`*unit*`: n)!` | as a `DateTime`'s, on the zone's clock, keeping the value's offset where the result is repeated and moving a skipped one past the gap: the first 01:50 in Denver on 2026-11-01 rounded to 30 minutes is 02:00-07:00. To `days: 1`, the multiples are the starts of days: `floor` is the latest start at or before the value, and `round` chooses it or the next day's start by the day's real length, so noon on Denver's 23-hour day rounds down; a day at either end of the range is measured too. Fails with `range` only for a result beyond the range and `invalid` for a computed increment it does not take |
| `z.since(other) -> time.Duration` | the time from `other`, exact for any two, in any two zones |
| `days_since(other)`, `weeks_since(other)`, `months_since(other)`, `years_since(other)` | the whole units, counted on the calendar of the earlier of the two, the later shown in its zone: the days are the most `earlier.add(days: n)` reaches without passing the later, so 24 hours 10 minutes across a repeated hour is 0 days; months and years as for two dates, from the earlier's date to that date and the whole days |
| `ZonedDateTime.parse(text: ?String, default_zone: TimeZone? = none, resolve: Resolve = .compatible, conflict: Conflict = .reject) -> ZonedDateTime!` | RFC 9557 as Jiff reads it: a date, a time of day (midnight when there is none), an offset, and a zone in brackets, a name or an offset. Text with no offset is placed as `resolve` says; `Z` is that instant, shown in the zone. An offset the zone does not give that time on the clock, as in text stored before the zone's rules changed, is as `conflict` says: `.reject` fails with `offset_conflict`, `.keep_instant` keeps the instant the offset gives, `.keep_clock` the time on the clock. Text with no zone in brackets is placed in `default_zone`, its offset agreeing with it, and fails without one. Fails with `invalid` for other text and an instant beyond the range, and `unknown_zone` for a name the data does not hold |
| `Date.today(tz: TimeZone) -> Date` | the date in `tz` now, `Timestamp.now().in_zone(tz).date()` |

A day's range runs from its start to the next date's start, taken
through the date, `d.in_zone(tz)!` to `d.add(days: 1)!.in_zone(tz)!`: in
Nuuk, from 2026-03-27T23:30, `z.add(days: 1)!.start_of_day()!` gives the
29th, since 23:30 on the 28th is skipped. In RFC 9557 text an offset is
rounded to the minute, and that rounded offset agrees with the zone's,
but `Timestamp.parse` uses it and ignores the zone, so Monrovia's
`1968-02-01T23:15:00-00:45[Africa/Monrovia]` reads 30 seconds off as an
instant and exactly as a zoned value.

```rig
use std.datetime

sub main()!
  i = datetime.Timestamp.parse("2026-03-07T12:00:00Z")!
  denver = datetime.TimeZone.named("America/Denver")
  z = i.in_zone(denver)
  print(z, z.add(days: 1)!, z.add(hours: 24)!)
  print(z.date(), z.weekday(), z.offset(), z.offset_text())
  dt = datetime.DateTime.parse("2026-03-08T02:30")!
  print(dt.in_zone(denver)!, dt.in_zone(denver, resolve: .earlier)!)
  dt.in_zone(denver, resolve: .reject) catch |e| print(e)
  second = datetime.ZonedDateTime.parse("2026-11-01T01:30:00-07:00[America/Denver]")!
  print(second.with(minute: 45)!, second.round(hours: 1)!)
  monthly = datetime.Period(months: 1)
  print(z.add(..monthly, days: 3)!)
  print(datetime.Date.new(2015, 10, 18).in_zone(datetime.TimeZone.named("America/Sao_Paulo"))!)
  stored = "2030-12-01T12:00-02:00[America/Sao_Paulo]"
  datetime.ZonedDateTime.parse(stored) catch |e| print(e)
  print(datetime.ZonedDateTime.parse(stored, conflict: .keep_instant)!)
  print(datetime.ZonedDateTime.parse("2026-11-17T08:07:03", default_zone: denver)!)
  launch = datetime.ZonedDateTime.parse("2027-01-01T00:00:00+00:00[UTC]")!
  print(launch.since(z).hours(), launch.days_since(z), launch == launch.in_zone(denver))
```

```output
2026-03-07T05:00:00-07:00[America/Denver] 2026-03-08T05:00:00-06:00[America/Denver] 2026-03-08T06:00:00-06:00[America/Denver]
2026-03-07 Saturday -7h -07:00
2026-03-08T03:30:00-06:00[America/Denver] 2026-03-08T01:30:00-07:00[America/Denver]
datetime.Error.skipped_or_repeated
2026-11-01T01:45:00-07:00[America/Denver] 2026-11-01T02:00:00-07:00[America/Denver]
2026-04-10T05:00:00-06:00[America/Denver]
2015-10-18T01:00:00-02:00[America/Sao_Paulo]
datetime.Error.offset_conflict
2030-12-01T11:00:00-03:00[America/Sao_Paulo]
2026-11-17T08:07:03-07:00[America/Denver]
7188 299 true
```

### Writing by a format string

`format` writes a `Date`, a `Time`, a `DateTime`, or a `ZonedDateTime`
by a small strftime, with Jiff's meaning for each directive
([design/datetime.md](design/datetime.md) §8.4). Its string is known as
Rig compiles, a string literal or a module constant bound to one, and
is checked against the type where it is called, so a directive the type
lacks or one `format` does not take is a compile error naming both, and
the call cannot fail: it gives a `String` and takes no `!`. A string
made as the program runs is `try_format`'s, which fails with
`datetime.Error.invalid` exactly where `format` would not compile.

| Member | Result |
|---|---|
| `x.format(pattern: ?String) -> String` | the value written by `pattern`, a string literal or a module constant bound to one, each directive checked against the type as Rig compiles: `d.format("%A, %B %-d, %Y")` is `Tuesday, November 17, 2026`. A string made as the program runs is refused, with `try_format` as the fix |
| `x.try_format(pattern: ?String) -> String!` | the same for a string made as the program runs; fails with `invalid` at a directive `format` would refuse |

| Directive | Writes | `Date` | `Time` | `DateTime` | `ZonedDateTime` |
|---|---|---|---|---|---|
| `%Y`, `%G` | the year, the ISO week year: four digits, below 0 a sign and three or more, `-001` | yes | | yes | yes |
| `%m`, `%d`, `%e`, `%j`, `%V` | the month, the day (`%e` padded with a space, ` 8`), the day of the year (three digits), the ISO week | yes | | yes | yes |
| `%A`, `%a`, `%B`, `%b` | the weekday and the month in English, whole and in three letters | yes | | yes | yes |
| `%F`, `%u` | `%Y-%m-%d` with four digits after a sign, `-0001-01-01`; the ISO weekday, Monday 1 | yes | | yes | yes |
| `%H`, `%M`, `%S`, `%I`, `%p` | the hour, minute, and second, two digits; the hour on a clock of 12; `AM` or `PM` | | yes | yes | yes |
| `%T`, `%R` | `%H:%M:%S`, `%H:%M` | | yes | yes | yes |
| `%f`, `%.f`, `%.3f` | the fraction of a second without its trailing zeros (`0` for none); the same after `.`, nothing for none; `.` and that many digits, 1 to 9, cut and not rounded | | yes | yes | yes |
| `%z`, `%:z` | the offset, `-0700` and `-07:00`, with its seconds where it has them, `-00:44:30` | | | | yes |
| `%Z` | the zone's abbreviation at the instant, in capitals, `MST`; a fixed zone's offset, `+05:30` or `-07`; `UTC` | | | | yes |
| `%s` | the whole seconds since 1970, toward zero | | | | yes |
| `%%` | `%` | yes | yes | yes | yes |

`-` after the `%` drops a number's padding: `%-d` is `8`, `%-H` is `9`.
It is the one flag, and takes only a directive that pads. Nothing else
is taken: no locale forms (`%c`, `%x`), no two-digit years (`%y`), no
other flags (`%_d`, `%^B`), and no widths (`%05d`, `%3f`); the one number
is the precision `%.3f`. A fixed width comes from a precision: a
fraction of zero prints nothing by `%.f` and `.000` by `%.3f`. Text
outside the directives is written as it is.

```rig
use std.datetime

STAMP = "%Y-%m-%dT%H:%M:%S%.3f%:z"

sub main()!
  denver = datetime.TimeZone.named("America/Denver")
  z = datetime.DateTime.new(2026, 3, 8, hour: 9, minute: 5).in_zone(denver)!
  print(z.format("%A, %B %-d, %Y at %-I:%M %p %Z"))
  print(z.format(STAMP), z.date().format("%G-W%V-%u"), z.time().format("%T%.f"))
  print(datetime.Date.new(-1, 12, 31).format("%Y %F"))
  pattern = String("%d.%m.%Y")
  print(z.date().try_format(pattern)!)
  _ = z.date().try_format(String("%H:%M")) catch |e| print(e)
```

```output
Sunday, March 8, 2026 at 9:05 AM MDT
2026-03-08T09:05:00.000-06:00 2026-W10-7 09:05:00
-001 -0001-12-31
08.03.2026
datetime.Error.invalid
```

A directive the type lacks is a compile error:

```rig reject
use std.datetime

sub main()
  print(datetime.Date.new(2026, 3, 8).format("%d %H"))
```

```error
4:46: `datetime.Date.new(2026, 3, 8).format("%d %H")`: `%H` in the format string does not suit a `Date`: a `Date` has no time of day
```

The whole surface, in one program:

```rig
use std.time
use std.datetime

sub main()!
  start = time.Stopwatch.start()
  time.sleep(ms: 20)!
  print(start.elapsed() < time.duration(ms: 50))
  d = time.duration(minutes: 90)
  print(d.hours(), d)

  denver = datetime.TimeZone.named("America/Denver")
  z = datetime.Timestamp.now().in_zone(denver)
  print(z.date(), z.weekday())
  print(z.add(days: 1)!)
  print(z.add(hours: 24)!)
  due = datetime.Date.new(2027, 1, 31).add(months: 1)!
  print(due.days_since(z.date()))
  dt = datetime.DateTime.parse("2026-03-08T02:30")!
  print(dt.in_zone(denver)!)
  launch = datetime.ZonedDateTime.parse("2027-01-01T00:00:00+00:00[UTC]")!
  print(launch.since(z).hours())
  print(z.format("%A, %B %-d, %Y"))
```

## std.task

Canceling a task ([SPEC §18](../SPEC.md#18-tasks)) asks it to stop. The
request reaches it as `task.Error.canceled` at its next fallible waiting
point: `task.check()`, `time.sleep`, a wait on a task or a set that can
fail, a channel's send, receive, or select, a call of an actor's method
that can fail, or a call of `std.net` or `std.file` that waits.
It stays: every fallible waiting point the task reaches after it fails
too, so a `catch` cannot swallow it and carry on. Everything else the
task does finishes as it would. Past a deadline (`time.within`), the
same waiting points fail with `task.Error.timeout`.

| Member | Result |
|---|---|
| `error Error` | `canceled`, the request to stop, `timeout`, and `panicked` |
| `check()!Error` | a waiting point that waits for nothing: fail with `task.Error.canceled` when this task is canceled, or `task.Error.timeout` past its deadline, and otherwise give other tasks a turn |
| `set_worker_count(n: Int) -> Bool` | run tasks on `n` workers, at most 64, in place of one per core or `RIG_WORKERS`: a program sets it from its own arguments, say. Before the program makes its first task, which starts the workers, it sets how many start; after, it can only raise the number, and gives false for fewer than run. It gives whether it took effect. A program that names `set_worker_count` starts its workers at its first task, not as `main` starts; a deterministic run (`rig test`) runs on one thread whatever it asks |
| `worker_count() -> Int` | the number of workers tasks run on: one per core, `RIG_WORKERS`, or what `set_worker_count(n)` set, before the first task starts them or after; 1 in a deterministic run and in a program that makes no task. A program sizes its own work by it, as one task per worker |
| `cpus() -> Cpus` | the CPUs the program may run on, as counts of threads, cores, and fast cores, worked out at the first call and kept ([below](#the-cpus)) |
| `all(a, b, ...)` | wait for two tasks or more, of any types, and give each one's value as several results, or nothing when no task gives a value (a `sub`'s); one call does not mix the two. It can fail when any task can, and then the first to fail cancels the others |
| `isolate(f)` | run `f`, which takes nothing, and give what it gives; a panic in it, or in a task it started, stops here: its tasks are canceled, and it fails with `task.Error.panicked` ([SPEC §18](../SPEC.md#isolating-a-panic)) |
| `supervise(f, restarts: n, per: s)` | run `f` isolated, and again each time it fails or panics, at most `n` times within `s` seconds, an `Int` or a `Float` (`per: 0.5`); past that, fail as its last run failed ([SPEC §18](../SPEC.md#isolating-a-panic)) |
| `select(name: arm, ...)` | wait until one arm, `name: !ch.on_recv()`, `name: !ch.on_send(<v)`, `name: ?t.on_end()`, or `name: time.after(ms: 50)`, can complete, commit it alone, and give a value whose variant is the winner's name, matched by `match`: a receive's carries the value as `T?`, none once the channel is closed and empty; a task's end carries nothing, and the body takes the task's result with `>t`, at once ([SPEC §18](../SPEC.md#channels)) |
| `poll(name: arm, ...)` | a select's arms, but never waiting: commit whichever arm can complete now and give the select's value as an optional, `none` when no arm can, taken out with `if task.poll(...) as r` and matched; a send arm that does not complete drops its value. It is no waiting point, so it cannot fail, and takes no deadline arm ([SPEC §18](../SPEC.md#channels)) |

A long computation calls `task.check()!` where stopping is safe:

```rig
use std.task
use std.time

fun count() -> Int!
  n = 0
  loop
    task.check()!
    n += 1
  n

sub main()!
  t = count()&
  time.sleep(ms: 1)!
  n = <t.cancel() catch |e|
    print(e)
    -1
  print(n)
```

```output
task.Error.canceled
-1
```

### The CPUs

`task.cpus()` gives a `task.Cpus`, five read-only fields that say what
the program may run on, for sizing its work:

| Field | Meaning | Mac M5 | Core Ultra 9 185H | EPYC 9B45 VM |
|---|---|---:|---:|---:|
| `threads: Int` | the hardware threads: logical CPUs, one per thread of each core | 10 | 22 | 96 |
| `cores: Int` | the physical cores, the threads of one core counted once | 10 | 16 | 48 |
| `fast_cores: Int` | the cores of the fastest kind it may run on; every core on a machine of one kind | 4 | 6 | 48 |
| `fast_threads: Int` | the threads of those fast cores | 4 | 12 | 96 |
| `quota: Float?` | the container's CPU quota in CPUs, `none` outside one | none | none | none |

Every count is within the process's affinity mask, capped at the quota
rounded up, and at least 1, so `fast_cores <= cores <= threads` and
`fast_cores <= fast_threads <= threads`. A core counts when any of its
threads may be used. On macOS the counts are `hw.logicalcpu`,
`hw.physicalcpu`, and performance level 0's (`hw.perflevel0.physicalcpu`,
`hw.perflevel0.logicalcpu`), or every core on a machine without
performance levels; macOS has no masks or quotas. On Linux they are the
affinity mask's CPUs, each core's `thread_siblings_list`, and the fast
set of a hybrid Intel chip (`/sys/devices/cpu_core/cpus`). When the mask
holds no fast core the cores it does hold are the fast ones, so
`taskset -c 12-19` on the 185H's E-cores gives 8, 8, 8, 8, never a 0.
A machine that names no fast set (AMD, ARM's big.LITTLE) has every core
fast. The quota is the smallest that the cgroups on the process's path
set, cgroup v2's `cpu.max` or v1's `cpu.cfs_quota_us` over
`cpu.cfs_period_us`: under `docker --cpus=2.5` every count is 3. If a
file it needs cannot be read, and on other systems, every count is the
logical CPUs the process may use.

It is worked out at the first call and kept; a program that never calls
it pays nothing. The workers do not follow it: there is one per logical
CPU unless `task.set_worker_count(n)` or `RIG_WORKERS` says otherwise. On Linux,
while there are no more workers than fast cores, they run on one thread
of each fast core, and while no more than cores, on one thread of each
core, so two workers never share a core while one is free. Which count
to size by is the program's own rule, as one checker per core where no
two may share a core's threads:

```rig
use std.task

fun checkers() -> Int
  c = task.cpus()
  c.fast_cores if c.fast_threads > c.fast_cores else c.cores

sub main()
  c = task.cpus()
  print(c.cores >= c.fast_cores, c.threads >= c.cores)
  print(c.fast_threads >= c.fast_cores, checkers() >= 1)
```

```output
true true
true true
```

## std.par

Calling a function on each element of a List, an array, or a slice, on
several tasks at once ([SPEC §18](../SPEC.md#each-element-on-several-tasks)).
The tasks of `map` and `each` take chunks of the elements in turn, and
those of `push` chunks of the runs. `f` is a closure written
in the call, whose captures must sync, or a function's name.
`workers` (below) is timed against hand-built forms in
[bench/par](../bench/par/README.md).

| Member | Result |
|---|---|
| `map(?xs, f, cost: c, limit: n)` | a `List` of `f(x)` for each element, in the order of `xs`; `f` takes each as `?T` |
| `each(!xs, f, cost: c, limit: n)` | call `f` on each element, as `!T`, which it may write |
| `workers(!states, ?items, f, cost: c)` | one task for each state; each calls `f(!s, x)` with its own state on the next item it takes, in the order of `items`, until none is left: a `List` of the values in the order of the items, or nothing when `f` gives nothing |
| `push(!t, ?sizes, f, cost: c, limit: n)` | push `sizes.sum()` slots onto the Table `t` at once, then call `f(!run, k)` for each run `k`, the next `sizes[k]` of those slots in order, as a `![]T` it writes |

`limit`, of `map`, `each`, and `push`, is how many tasks run at once,
by default one per worker; it comes after `f`, or before a closure
written last. When
`f` can fail, so can the call: the first failure cancels the rest, and
the call fails with its error.

`cost`, of all four, says what each element costs, an `Int`, so the
tasks take the costliest first and finish together: a closure,
`cost: |f| f.text.len`, or a function's name, called on each element
before the tasks start (on each run's index for `push`), or the costs
themselves, `cost: ?weights`, one for each element, computed once and
given to several calls. A negative cost counts as 0, and costs of
another length panic. Each task takes its share of the cost left, so
the costliest elements go out one at a time and cheap ones together at
the end. The results stay in the order of the elements, and each
element is still written by one task; without `cost:`, the tasks take
chunks of the same size. A few giants among many small elements is
where it helps: timed in [bench/par](../bench/par/README.md).

`workers` is for work whose tasks each keep something of their own, a
cache or a checker, that the calls build on. The items are taken one at
a time, so a caller that puts the heaviest first gets an even load, as
`cost:` does without reordering them. The
states stay the caller's, so it reads them afterwards; each goes to one
task, so it must be sendable.

Taking an item costs far more than a small item's work: a task that
counts the users of a log line by line spends its time taking lines.
Hand out runs of items instead, a few for each task, and let each call
walk its run. `text.chunks` cuts text into runs of whole lines:

```rig
use std.par
use std.text

sub tally(seen: !Map[String, Int], lines: ?String)
  for line in lines.lines()
    (!seen).ensure_by(line, |s| +s, 0) += 1

sub main()
  log = String()
  for i in 0..1000
    !log.append("user", i % 3, "\n")
  states = List[Map[String, Int]]()
  for _ in 0..2
    !states.push(Map[String, Int]())
  runs = text.chunks(?log, 8)
  par.workers(!states, ?runs, |seen, run| tally(!seen, run))
  total = Map[String, Int]()
  for seen in ?states
    for e in seen
      (!total).ensure_by(e.key, |s| +s, 0) += e.value
  print(runs.len, total.len, total.get("user0"), total.get("user2"))
```

```output
8 3 334 333
```

```rig
use std.par

sub main()
  xs = List([1, 2, 3, 4])
  print(par.map(?xs, |x| x * x, limit: 2))
  par.each(!xs, limit: 2, |x| x *= 10)
  print(xs.sum())
```

```output
[1, 4, 9, 16]
100
```

```rig
use std.par

sub main()
  files = List(["a", "bbbbbbbb", "cc", "dddd"])
  print(par.map(?files, |f| f.len, cost: |f| f.len))
  sizes = par.map(?files, |f| f.len * 100)
  lens = List([0, 0, 0, 0])
  par.each(!lens, cost: ?sizes, |n| n = 1)
  print(lens)
```

```output
[1, 8, 2, 4]
[1, 1, 1, 1]
```

```rig
use std.par

obj Seen
  count: Int = 0

sub main()
  states = List([Seen(), Seen()])
  words = List(["tasks", "share", "a", "queue"])
  print(par.workers(!states, ?words, |s, w|
    s.count += 1
    w.len
  ))
  print(states[0].count + states[1].count)
```

```output
[5, 5, 1, 5]
4
```

`push` fills a Table whose records come in runs of uneven sizes, a run
for each file, say, on several tasks. Run `k` is always the same slots,
so the table ends as a serial loop of `!t.push(x)` leaves it, whichever
task wrote each run. The sizes and the room are tested before any task
starts; the slots of a reserved table are first touched by the task
that writes them. It is timed against a serial loop of pushes in
[bench/par-push](../bench/par-push/README.md).

```rig
use std.par

sub main()
  t: Table[Int, 1024] = Table()
  sizes = List([2, 0, 3, 1])
  par.push(!t, ?sizes, limit: 2, |run, k|
    for i, x in !run
      x = k * 10 + i
  )
  print(t)
```

```output
[0, 1, 20, 21, 22, 30]
```

## std.shared

A map several tasks fill and read at once. A key keeps the first value
put under it: nothing is replaced or taken, so a value stays where it
was put, and `get` gives a view of it there with no lock, no count
changed, and nothing written that another task reads. Putting a new key
locks one of the map's 64 shards, chosen by the key's hash, so tasks
putting keys of different shards never wait for one another. It is
timed against actors holding Maps in [bench/shared](../bench/shared/README.md).

A `shared.Map` lives behind a handle, `*shared.Map[K, V]`, and each
task holds one of its own, `+m`. It is a word-Cell object (Core
sentence 9) whatever its keys and values: its only field is a Cell of
one word that holds its table's address, so its handles are counted
atomically and go to other tasks, as a `*Cell[Int]`'s do. Its keys are what a Map's are (`K: Hash`); its keys and
values hold no view and go to any task (`Owned + Sends + Syncs`): text,
numbers, Lists and objects of such, and frozen values, but no `*T` whose
count is not atomic.

| Member | Signature | Ownership |
|---|---|---|
| `*shared.Map[K, V]()`, `*shared.Map[K, V](capacity: n)` | a type call under `*` | an empty map behind a new handle, with room for `n` entries before a shard grows |
| `m.get(k)` | `pub fun get(?@, k: ?K) -> (?V)? from @` | the value of `k`, viewed where the map holds it, or `none` |
| `m.contains(k)` | `pub fun contains(?@, k: ?K) -> Bool` | whether the map holds `k` |
| `(!m).put_if_absent(k, v)` | `pub fun put_if_absent(!@, k: K, v: V) -> Bool` | put `v` under `k` only when `k` is new: true if it did; otherwise `k` and `v` are dropped |
| `!m.ensure(k, v)` | `pub fun ensure(!@, k: K, v: V) -> ?V from @, k, v` | put `v` under `k` when `k` is new, and view the value under `k`: `v`, or the one another task put first |
| `m.len()` | `pub fun len(?@) -> Int` | how many entries it holds: exact when no task is putting one |

A view from `get` or `ensure` leaves the handle it came through
read-only while it lives, so the map cannot be dropped under it, and a put
while it lives goes through another handle. No put moves or changes a
value another task views. A lookup that may put asks first, so a hit
takes no lock:

```rig
use std.shared

fun id_of(ids: *shared.Map[String, Int], path: ?String, next: Int) -> Int
  if ids.get(path) as id
    return id
  !ids.ensure(String(path), next)

sub load(ids: *shared.Map[String, Int], w: Int)
  for i in 0..100
    _ = id_of(+ids, String("/src/file", i % 50, ".ts"), w * 1000 + i)

sub main()
  ids = *shared.Map[String, Int](capacity: 1000)
  ts = Tasks[Void]()
  for w in 0..4
    !ts.add(load(+ids, w)&)
  >ts
  first = ids.get("/src/file7.ts") ?? -1
  print(ids.len(), first % 1000, ids.contains("/src/file50.ts"))
```

```output
50 7 false
```

A value is read in place, never copied, and a value of several parts
goes in once and is read by every task:

```rig
use std.shared

obj Package
  name: String
  main: String

sub main()
  pkgs = *shared.Map[String, Package]()
  h = +pkgs
  p = !h.ensure("/a/package.json", Package(name: "a", main: "index.js"))
  q = !pkgs.ensure("/a/package.json", Package(name: "b", main: "b.js"))
  print(p.name, q.main, pkgs.len())
```

```output
a index.js 1
```

## std.net

TCP connections. `listen` takes connections on an address, and
`connect` makes one; a `Stream` reads and writes bytes. Accepting,
connecting, reading, and writing are fallible waiting points
([SPEC §18](../SPEC.md#18-tasks)): a task waiting on one lets its
worker run others, and in a canceled task they fail with
`task.Error.canceled`, past a deadline (`time.within`) with
`task.Error.timeout`. A program that makes no tasks waits on its own
thread.

An address is `host:port`. The host is an IPv4 address, an IPv6
address in brackets (`[::1]:8080`), `localhost`, or nothing for every
address of the machine (`:8080`); port 0 lets the system choose one.
Host names are not looked up yet.

`Ip` is an IPv4 or IPv6 address and `Addr` one with a port, as plain
data: `==` compares two, a `Map` or a `Set` keys on one, and `print`
writes the usual text, IPv6 as RFC 5952 says (lowercase, no leading
zeros, the first longest run of zero groups as `::`, an IPv4-mapped
address as `::ffff:a.b.c.d`). `String(a)` is that text, which
`connect` and `listen` take.

| Member | Result |
|---|---|
| `enum Ip`, `.v4(bits: U32)`, `.v6(bits: U128)` | an IPv4 address, `a.b.c.d` held as `a << 24 \| b << 16 \| c << 8 \| d`, or an IPv6 one, its first group the top 16 bits |
| `Ip.parse(s)!` | the address `s` writes, `10.0.0.1`, `::1`, or `::ffff:10.0.0.1`, without brackets or a zone; fails with `net.Error.invalid(address: s)` |
| `ip.prefix(n)` | the address with all but its first `n` bits zero, the network of an `/n` prefix; `n` past its width keeps all of it, and a negative `n` panics |
| `obj Addr`, `Addr(ip: ip, port: p)` | an `Ip` and a `U16` port, its fields `ip` and `port` |
| `Addr.parse(s)!` | the address and port `s` writes, `10.0.0.1:51820` or `[::1]:51820`; fails with `net.Error.invalid(address: s)` |

A limit by sender keys on an IPv4 address whole and on an IPv6
address's /64, which one host may hold all of:

```rig
use std.net

fun key(a: ?net.Addr) -> net.Ip
  match a.ip
    .v4 => a.ip
    .v6 => a.ip.prefix(64)

sub main()!
  seen = Map[net.Ip, Int]()
  for s in ["10.0.0.1:51820", "[2001:db8::1]:1", "[2001:db8::2]:2", "10.0.0.1:9"]
    a = net.Addr.parse(s)!
    (!seen).ensure(key(?a), 0) += 1
  for e in seen
    print(e.key, e.value)
  print(net.Addr(ip: .v6(1), port: 51820))
```

```output
10.0.0.1 2
2001:db8:: 2
[::1]:51820
```

| Member | Result |
|---|---|
| `open error Error` | `invalid` (it does not parse, or names no host this can reach), `in_use`, `refused`, `reset`, `closed`, and `failed` (anything else the system reports), each with `address: String`: the address the call was given (`listen`, `connect`, `Ip.parse`, `Addr.parse`), or a socket's, the other end's for a `Stream`'s reads and writes and a `Listener`'s own for `accept` ("" once the system gives none, as after a reset). A `match` on it ends with `_`, and binds the address by name, `.refused(:address)` |
| `error Failure` | `Error \| task.Error`, the set the socket calls fail with, as waiting points |
| `listen(addr)!` | a `Listener` taking connections on `addr` |
| `connect(addr)!` | a `Stream` connected to `addr`, once the connection is made |
| `l.accept()!` | the next connection, a `Stream`, once one comes; tasks that share the listener may each wait for one |
| `l.port() -> U16` | the port it listens on, the one the system chose for port 0 |
| `!s.read(!into, max)!` | read up to `max` bytes onto the end of the String `into`, once any come: how many, or 0 once the other end has closed |
| `!s.write(bytes)!` | write all of `bytes`, a `?String` |
| `!s.set_no_delay(on)` | with `on`, as a stream begins, each write is sent at once (`TCP_NODELAY`); with `on` false, the system may hold small writes and send them together |
| `r, w = <s.split()` | the stream in two halves, a `Reader` and a `Writer`, which two tasks may own |
| `!r.read(!into, max)!` | a `Reader`'s read, as a stream's |
| `!w.write(bytes)!`, `!w.set_no_delay(on)` | a `Writer`'s write and `set_no_delay`, as a stream's |
| `<w.close()` | end this side's writing (a half-close): the other end reads the end of the connection, while the `Reader` still reads |

A `Stream`, accepted or connected, sends each write at once
(`TCP_NODELAY`): a small write is never held back to join the next, so
a request written in pieces, or one that follows another not yet
answered, waits for no acknowledgment of the one before.
`set_no_delay(false)` lets the system hold small writes and send them together, which saves
packets where nothing waits for an answer to each.

`split` gives a stream's reading and its writing to two owners: a task
may wait to read on the `Reader` while another writes through the
`Writer`. A `Writer` closed or dropped ends this side's writing, so
the other end reads the end of the connection; the connection closes
when both halves are gone, whichever goes first.

A task waiting to read holds no buffer for what it waits for: a read
into a String without room for `max` more takes the bytes through a
block of its worker's, and `into` grows by only the bytes that came.
A String with room is read into directly.

A `Listener` or `Stream` closes when it is dropped. Each connection is
usually a task of its own:

```rig
use std.net

fun echo(l: net.Listener) -> Int!
  c = l.accept()!
  buf = String()
  total = 0
  loop
    n = !c.read(!buf, 4096)!
    if n == 0
      break
    total += n
    !c.write(?buf)!
    buf = String()
  total

sub main()!
  l = net.listen("127.0.0.1:0")!
  port = l.port()
  t = echo(<l)&
  c = net.connect(String("127.0.0.1:", port))!
  !c.write("hello")!
  got = String()
  while got.len < 5
    _ = !c.read(!got, 100)!
  print(got)
  _ = <c
  print(>t!)
```

```output
hello
5
```

A split stream, its writer closed when the request is sent, reads the
answer to its end:

```rig
use std.net

fun answer(l: net.Listener) -> Int!
  s = l.accept()!
  got = String()
  loop
    if !s.read(!got, 64)! == 0
      break
  !s.write(String("got ", got.len))!
  got.len

fun send(w: net.Writer) -> Int!
  new w = <w
  !w.write("ping")!
  <w.close()
  4

sub main()!
  l = net.listen("127.0.0.1:0")!
  port = l.port()
  t = answer(<l)&
  c = net.connect(String("127.0.0.1:", port))!
  r, w = <c.split()
  s = send(<w)&
  back = String()
  loop
    if !r.read(!back, 64)! == 0
      break
  print(back, >s!, >t!)
```

```output
got 4 4 4
```

## std.http

An HTTP/1.1 server. `http.serve(<listener, f)` takes connections on a
`net.Listener` ([std.net](#stdnet)), which it takes, each a task of its
own, and answers each request on them with the `Response` that `f`
gives for it, keeping a connection open between requests unless the
client asks to close it. It runs until its task is canceled, or the
listener fails, and fails then; the connections' tasks end before it
returns. The checker types it, as it does `par.map`: `f` is a closure
written in the call, or a function's name, of type
`fun(?http.Request) -> http.Response`, and every connection's task
calls it, so each capture must sync, and none is a write view. Each
request runs isolated (`task.isolate`): a panic in `f` answers 500, and
the server goes on.

| Member | Result |
|---|---|
| `serve(<l, f)!` | serve `f`'s answers on the listener `l`, until canceled |
| `Request` | `method`, `path` (the target before any `?`), `query` (after it), `head` (the request line and headers as they came), and `body` |
| `req.arg(name)` | the value of query parameter `name`, as written, or `none` |
| `req.header(name)` | the value of header `name`, any case, or `none` |
| `Response` | `status`, `type` (its content type, an `http.ContentType`), and `body` |
| `ContentType` | `.text`, `.html`, `.json`, `.css`, `.js`, `.csv`, `.xml`, `.svg`, `.png`, `.jpeg`, `.gif`, `.webp`, `.pdf`, `.wasm`, `.bytes`, or `.other(text)`, a `Static` written as given (none when empty) |
| `text(body)`, `json(body)`, `html(body)` | a 200 response of plain text, JSON written already, or HTML |
| `status(code, body)` | a response of status `code` and plain text `body` |
| `not_found()` | 404 |

```rig
use std.http
use std.net

fun serve(l: net.Listener) -> Int!
  http.serve(<l, |req|
    match req.path
      "/" => http.text("Hello from Rig!")
      _ => http.not_found()
  )!
  0

sub main()!
  l = net.listen("127.0.0.1:0")!
  port = l.port()
  t = serve(<l)&
  c = net.connect(String("127.0.0.1:", port))!
  !c.write("GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")!
  got = String()
  loop
    n = !c.read(!got, 4096)!
    if n == 0
      break
  print(?got[..15])
  _ = <t.cancel() catch -1
```

```output
HTTP/1.1 200 OK
```

A response's type is an `http.ContentType`, `.json`, which the server
writes as its full content type; `.other(text)` writes any other.
`text`, `json`, `html`, and `status` copy the body they read.

```rig
use std.http

fun count(n: Int) -> http.Response
  http.text(String("count: ", n))

fun image(png: ?String) -> http.Response
  http.Response(status: 200, content_type: .png, body: String(png))

fun icon(ico: ?String) -> http.Response
  http.Response(status: 200, content_type: .other("image/x-icon"), body: String(ico))

sub main()
  r = count(3)
  i = image("PNG")
  print(r.status, r.content_type, r.body)
  print(i.content_type, i.body.len, icon("ICO").content_type)
```

```output
200 .text count: 3
.png 3 .other(text: "image/x-icon")
```

The server guards itself against clients that send too much, too
slowly, or too many at once, with limits read from the environment
when `serve` starts:

| Limit | Default | Setting |
|---|---|---|
| A connection waiting for its next request, or for a read of a body or a write of a response to make progress, is closed after | 60 s | `RIG_HTTP_IDLE_MS` |
| A request's head must arrive whole, from its first byte, within | 10 s | `RIG_HTTP_HEAD_MS` |
| A request's body must arrive whole, from the end of its head, within | 5 min | `RIG_HTTP_BODY_MS` |
| A body larger than this is answered 413, and its connection closed | 16 MiB | `RIG_HTTP_MAX_BODY` (bytes) |

A body over the limit is refused before any of it is read when its
`Content-Length` says so, and once the limit is passed when it comes
chunked. A body not whole by its deadline gets no answer, and its
connection is closed, however steadily its bytes come. A client that sends `Expect: 100-continue` is asked for the
body (`100 Continue`) only once its length is within the limit; any
other expectation is answered 417. Once the process has run out of
file descriptors, `serve` pauses, from 5 ms doubling to 1 s, and
accepts again, as Go's server does, so the connections it holds can
close; the listener stays open. In a deterministic run (`RIG_SEED`,
`rig test`) the timeouts count on its virtual clock, so a test of one
takes no time. Arguments to `http.serve` that set
these limits per server are *(planned)* ([ROADMAP](ROADMAP.md)); the environment sets them for the
whole process.

A request's body is framed as RFC 9112 says: by
`Transfer-Encoding: chunked`, which must be its last coding, named in
any case, or by a
`Content-Length` of digits alone; a request with neither has no body,
whatever its method, and one with both is read as chunked and its
connection closed after the answer, since a proxy in front may have
framed it by its length. A body is read whatever the request's method.
Chunks are read as RFC 9112 §7.1 writes them, and no other way: a size
of 1 to 16 hex digits, then nothing or `;` and extensions, each line
ended by CRLF, the data followed by CRLF, and trailers that are header
lines, read and dropped; any other form is answered 400, a size or
extensions past the limit 413, and a body that ends before its length
or its last chunk gets no answer. A head that does not parse, holds a CR, LF,
or NUL that ends no line, a header line with no colon or a name that
is no token (as one with a space before its colon), or names a
Transfer-Encoding not ending in `chunked` or a length not digits, is
answered 400 and its connection closed; up to two empty lines before a
request line are skipped. An HTTP/1.1 request names its host once
(RFC 9112 §3.2): one with no `Host` line, and a request of either
version with more than one, is answered 400 and its connection closed;
an HTTP/1.0 request needs none. `CONNECT` asks for a tunnel, which the
server is not (RFC 9110 §9.3.6): it is answered 405,
`method not allowed`, before the handler runs, and its connection
closed. A handler's status below 200, which would be
an interim answer or none, and an `.other` type holding a CR, LF, or
NUL, are answered 500. A 204 or a 304 is sent as its status line
alone, with no length, type, or body, whatever the handler gave: a
client reads no body after either.

`Connection` is a list of options (RFC 9110 §7.6.1), each named in any
case, on every line of it. An HTTP/1.1 connection stays open after a
request unless one of its options is `close`. An HTTP/1.0 connection
stays open only when one is `keep-alive` and none is `close` (RFC 9112
§9.3), and the answer then says `connection: keep-alive`; an answer
after which the server closes says `connection: close`.

## std.target

The target, the machine the program is compiled for, as compile-time
facts. `target.arch` is its processor architecture, a `target.Arch`,
whose variants are Zig's names for every architecture it compiles for:
`.x86_64`, `.aarch64`, `.wasm32`, `.wasm64`, `.riscv64`, and the rest.
`target.os` is the operating system the program is compiled for, a
`target.Os`, whose variants are Zig's names for every system it
compiles for: `.macos`, `.linux`, `.freebsd`, `.windows`, `.wasi`, and
the rest. `target.has_feature(f)` is whether the CPU the program is
compiled for has feature `f`, a `target.Feature`, whose variants are
Zig's names for the features of x86-64 and arm64, merged: `.avx2`,
`.bmi2`, `.adx`, `.sse4_2`, `.avx512f`, `.pclmul`, `.sha`, `.aes`,
`.neon`, `.sha2`, `.sha3`, `.crc`, `.dotprod`, `.sve`, `.dit`, `.lse`,
and the rest. The three enums are named through the module alone: a
program writes `target.Os`, and may declare an `Os` of its own.

| Member | Value |
|---|---|
| `arch: Arch` | the target's processor architecture |
| `os: Os` | the operating system the program is compiled for |
| `has_feature(f: Feature) -> Bool` | whether the target's CPU has feature `f`; false when its architecture has no feature by that name |
| `is_debug: Bool` | whether the build is a debug build, which checks for leaks |
| `Arch`, `Os`, `Feature` | the enums of a processor architecture, an operating system, and a CPU feature, whose variants are Zig's names |

Rig knows each one's type, never its value: Zig sets it when it
compiles the program, so `rig check` gives the same verdict on every
machine, and a choice on it is Zig's, made when it compiles. A constant
that branches on it serves code tuned per target; a place that needs a
value when Rig checks the program, such as an array length, rejects
one ([SPEC §3](../SPEC.md#the-target)).

```rig
use std.target

TIER = 0 if target.arch == .x86_64 else 16

sub main()
  print(TIER < 32)
```

```output
true
```

A number the systems differ in, such as a signal's, is a constant
that branches on `target.os`; `.linux` is Linux with glibc or musl
alike:

```rig
use std.target

SIGBUS = 7 if target.os == .linux else 10

sub main()
  print(target.os == .macos or target.os == .linux, SIGBUS == 7 or SIGBUS == 10)
```

```output
true true
```

`rig build` compiles for the CPU it runs on, so `target.has_feature`
answers for that machine's CPU: `target.has_feature(.avx2)` is true on
an x86-64 machine with AVX2, and false on arm64, which has no feature
by that name, as `target.has_feature(.neon)` is false on x86-64. A name
both architectures have, such as `.aes`, is each one's own feature.
Called on a variant, `target.has_feature` is a constant, which a choice
branches on as it does on `target.arch`:

```rig
use std.target

# A constant per CPU: Zig keeps the branch the target's CPU takes.
LANES = 8 if target.has_feature(.avx2) or target.arch == .aarch64 else 4

sub main()
  print(LANES == 8 or LANES == 4)
```

```output
true
```

A branch the target does not take is never compiled, so a function
called only in it, such as an `extern fun` of one system's C library,
is never linked where the system lacks it.

`target.is_debug` is whether the build is a debug build: what `rig run`,
`rig test`, and `rig build` without `--release` make, which checks for
leaks when the program ends. It is false in a release build. A program
that ends once its work is written out can leave its memory to the
operating system in a release build, and still have the leak check in a
debug one:

```rig
use std.os
use std.target

sub main()
  results: List[String] = List()
  !results.push("done")
  print(results[0])
  # A release build ends here, without freeing `results`; a debug
  # build goes on to drop it and check that nothing leaked.
  os.exit(0) if not target.is_debug
```

```output
done
```

## std.hint

What the optimizer must not see through, for benchmarks. `keep` is
Rust's `std::hint::black_box`: an empty `asm volatile` that takes the
address of what it is passed and clobbers memory. The optimizer must
compute the value, hold it in memory, and assume the call read it and
read and wrote any other memory, so no load or store moves across it.

| Member | Result |
|---|---|
| `keep[T](x: ?T)` | nothing; makes a read view of `x` for the call, and costs no instruction beyond holding `x` in memory |
| `opaque[T](x: T) -> T` | `x` itself, which the optimizer must treat as any value of its type; an owned value moves in and out |

A benchmark keeps each round's result, so the round's work is done
however little else reads it, and since any memory may have changed,
work that reads memory (a List's elements, an object's fields) is done
again each round rather than once before the loop:

```rig
use std.hint

fun total(xs: ?List[Int]) -> Int
  s = 0
  for x in xs
    s += x
  s

sub main()
  xs = List[Int]()
  for i in 1..101
    !xs.push(i)
  last = 0
  for _ in 0..1000
    last = total(?xs)
    hint.keep(?last)
  print(last)
```

```output
5050
```

`keep` gives nothing back, so it hides nothing about a value from the
code after it: an input the optimizer could fold, a constant or a value
in registers, is held in memory first, a List's element or an object's
field, which the clobber makes it read again. `opaque` hides an input:
what it gives back comes through the same empty assembly, so the code
after it is compiled for any value, not specialized for the one written.
Rust's benchmarks write `black_box(n)` for this:

```rig
use std.hint

fun spin(n: Int) -> Int
  m = hint.opaque(n)
  total = 0
  for i in 0..m
    total = (total + i * 7) % 1000003
  total

sub main()
  print(spin(10000))
```

```output
963953
```

## std.random

`Random` is a small, fast pseudorandom generator (splitmix64), written in
Rig. Its state is one `U64`, which its methods change, so they take
`!@`. A `Random` is unique (`obj Random unique`): it moves (`a = <r`)
and is never copied, since a copy would draw the same numbers as the
original; `fork` makes a second generator on purpose. A seeded `Random` gives the same sequence on every
platform. It is not for cryptography.

| Member | Result |
|---|---|
| `Random.new(seed: U64) -> Random` | a generator whose sequence `seed` fixes |
| `Random.from_os() -> Random` | a generator seeded from the operating system's entropy, different on each run |
| `!r.u64() -> U64` | the next 64 random bits |
| `!r.fork() -> Random` | a new generator, seeded from `r`'s next number |
| `!r.int(lo: Int, hi: Int) -> Int` | an `Int` from `lo` up to but not including `hi`, each equally likely, for any range up to `Int.min` to `Int.max`, by Lemire's method: the top 64 bits of the next 64 bits times the range's size, one multiply, drawing again for the few values that would make some results likelier; panics unless `lo < hi` |
| `!r.float() -> Float` | a `Float` from 0 up to but not including 1 |
| `!r.shuffle(!xs)` | put the elements of the slice `xs` in a random order, each order equally likely |

```rig
use std.random

sub main()
  r = random.Random.new(2024)
  again = random.Random.new(2024)
  print(!r.u64() == !again.u64())
  roll = !r.int(1, 7)
  print(roll >= 1 and roll <= 6, !r.float() < 1.0)
  deck = [1, 2, 3, 4, 5]
  !r.shuffle(!deck)
  total = 0
  for card in deck
    total += card
  print(total)
```

```output
true
true true
15
```

## std.crypto

`std.crypto` is the cryptography WireGuard uses: ChaCha20-Poly1305 and
XChaCha20-Poly1305 (RFC 8439 and draft-irtf-cfrg-xchacha), X25519 (RFC
7748), and BLAKE2s, keyed BLAKE2s, and HMAC-BLAKE2s (RFC 7693 and RFC
2104). It is Rig, with a small Zig file for what Rig cannot say: Arm's
data-independent timing bit (DIT), a wipe the optimizer keeps, a value
barrier, a compare that is never a branch, and the operating system's
entropy. It is three
modules: `use std.crypto` for the AEADs, `wipe`, `equal`, and `fill_random`; `use std.crypto.x25519`, named
`x25519`; and `use std.crypto.blake2s`, named `blake2s`.

Each runs in constant time: no branch and no index depends on a key, a
message, or a tag, and a tag is compared by all its bits at once. A
key object (`ChaCha20Poly1305`, `XChaCha20Poly1305`, `x25519.Secret`,
`blake2s.Hmac`) is made from its key (`new(key)`, and `Hmac.of(key)`),
keeps its key private, prints as `ChaCha20Poly1305(…)` and the like,
and has a `drop` body that wipes it, so it moves and is never
copied; copies the arithmetic leaves in registers are not wiped. X25519 sets DIT around its arithmetic on an Arm core
that has it, and restores it after. The AEADs and BLAKE2s do not set it:
their adds, xors, shifts, and multiplies take the same time whatever
their operands on the cores Rig has run on, but Arm promises that only
while DIT is set, so on Arm their constant time rests on today's cores,
not on the architecture. Setting DIT around a seal and an open of 64
bytes made them 38% slower on an Apple M5.

| Member of `crypto` | Result |
|---|---|
| `ChaCha20Poly1305.new(key: [32]U8) -> ChaCha20Poly1305` | a ChaCha20-Poly1305 key, wiped when it drops |
| `c.seal(!buf, nonce: [12]U8, aad: []U8) -> [16]U8` | encrypts `buf` where it lies and gives the tag of it and `aad`, the additional data the tag covers and the message does not carry; a message holds at most 274,877,906,880 bytes (RFC 8439), and each of the four panics past that |
| `c.open(!buf, tag: [16]U8, nonce: [12]U8, aad: []U8)!Error` | decrypts `buf` where it lies when `tag` is its tag; otherwise zeroes it and fails with `Error.forged` |
| `c.seal_into(!dst, src: []U8, nonce, aad)` | encrypts `src`, then zeros up to 16 bytes from the end of `dst`, into `dst`, and writes the tag in its last 16 bytes; panics unless `dst.len >= src.len + 16` |
| `c.open_into(!dst, src: []U8, nonce, aad)!Error` | decrypts `src`, a message and its 16-byte tag, into the first `src.len - 16` bytes of `dst`; when the tag is wrong, zeroes them and fails with `Error.forged`, as it does when `src` is shorter than a tag; panics unless `src.len <= dst.len + 16` |
| `XChaCha20Poly1305.new(key: [32]U8) -> XChaCha20Poly1305` | an XChaCha20-Poly1305 key: the same four methods, with a 24-byte nonce, enough to draw at random for each message with `fill_random` |
| `Error` | why a call failed: `forged`, a message that fails to open, or `low_order`, a peer's key that would make a zero secret (`x25519.Secret.share`) |
| `wipe(b: ![]U8)` | zeroes `b` with stores the optimizer keeps |
| `equal(a: []U8, b: []U8) -> Bool` | whether `a` and `b` hold the same bytes, in a time that depends on their lengths alone |
| `fill_random(b: ![]U8)` | fills `b` from the operating system's entropy, for keys and nonces; panics when the system has none |

| Member of `x25519` | Result |
|---|---|
| `Secret.new(key: [32]U8) -> Secret` | a secret key, wiped when it drops |
| `Secret.random() -> Secret` | a secret drawn from the operating system's entropy |
| `s.public() -> [32]U8` | its public key, the secret times the base point |
| `s.share(peer: [32]U8) -> ([32]U8)!crypto.Error` | the secret shared with the holder of the public key `peer`; fails with `crypto.Error.low_order` when `peer` has low order, so the shared secret would be zero |

| Member of `blake2s` | Result |
|---|---|
| `hash(data: []U8) -> [32]U8` | the BLAKE2s hash of `data` |
| `mac[n](key: []U8, data: []U8) -> [n]U8` | keyed BLAKE2s of `n` bytes, 1 to 32, with a key of up to 32 bytes (the unkeyed hash of `n` bytes when the key is empty); panics when either is out of range |
| `Hasher()` | an incremental hash: `!h.update(data)` adds bytes, and `<h.finalize() -> [32]U8` gives the hash of all of them |
| `hmac(key: []U8, data: []U8) -> [32]U8` | HMAC-BLAKE2s; a key longer than 64 bytes is hashed first |
| `Hmac.of(key: []U8) -> Hmac` | HMAC-BLAKE2s with the key's pads compressed once: `m.mac(data) -> [32]U8` costs half what `hmac` does on a short message; wiped when it drops |

```rig
use std.crypto
use std.crypto.x25519
use std.crypto.blake2s

sub main()!
  alice = x25519.Secret.random()
  bob = x25519.Secret.random()
  shared = alice.share(bob.public())!
  print(crypto.equal(shared, bob.share(alice.public())!))

  c = crypto.ChaCha20Poly1305.new(blake2s.hash(shared))
  nonce: [12]U8 = [12 of 0]
  aad: [4]U8 = [1, 2, 3, 4]
  hello: [5]U8 = [104, 101, 108, 108, 111]
  packet = hello
  tag = c.seal(!packet, nonce, aad)
  print(crypto.equal(packet, hello))
  c.open(!packet, tag, nonce, aad)!
  print(crypto.equal(packet, hello))

  tag[0] ^= 1
  c.open(!packet, tag, nonce, aad) catch |e|
    print(e, packet[0])
```

```output
true
false
true
crypto.Error.forged 0
```

A low-order key fails rather than give a zero secret:

```rig
use std.crypto.x25519

sub main()
  s = x25519.Secret.new([32 of 7])
  zero: [32]U8 = [32 of 0]
  _ = s.share(zero) catch |e|
    print(e)
    zero
```

```output
crypto.Error.low_order
```

## std.sort

Searching slices sorted by `<`, written in Rig over slices, so they work
on arrays and on Lists alike (`?a`, `?v`). Both take `T: Ord` and order
elements with `<` ([SPEC, Bounds](../SPEC.md#bounds)), which a float is
not, and a view of what they look for, `x: ?T`, so a List of Strings is
searched without giving up or cloning the String sought; a literal or a
bare name is passed as a view. A List, an array, or a slice sorts itself
([List](#list)): `!xs.sort()`.

| Function | Result |
|---|---|
| `lower_bound[T: Ord](xs: []T, x: ?T) -> Int` | in `xs` sorted by `<`, the index where `x` belongs: the first element not less than `x`, or `xs.len` |
| `search[T: Ord](xs: []T, x: ?T) -> Int?` | in `xs` sorted by `<`, the index of the first element equal to `x`, by binary search; `none` when there is none |

```rig
use std.sort

sub main()
  scores = [30, 10, 20, 10]
  !scores.sort()
  print(scores, sort.search(?scores, 20), sort.search(?scores, 5))
  print(sort.lower_bound(?scores, 15), sort.lower_bound(?scores, 99))
```

```output
[10, 10, 20, 30] 2 none
2 4
```

## Map and Set

`Map[K: Hash, V]` and `Set[K: Hash]` are built in, named with no
import: hash tables declared in Rig (std/prelude.rig) whose entries
the compiler's own ordered table holds, as the runtime holds a List's.
Iteration is in the order keys were first put in, as in Python,
Ruby, and JavaScript: `put` on a key already there keeps its place, and
`take` keeps the rest in order. A key is any value `x.hash()` takes
([SPEC §5](../SPEC.md#operators)): what `==` compares, less a `Float`
and what holds one. Text hashes and compares by its bytes, so a
`Map[String, V]` finds `m.get("x")` and `m.get(?t)` alike, and a
`Map[?String, V]` holds views. Each instance is checked for its key
type, as any generic is. `+m` is a new Map holding a clone of each key
and value, when they clone ([SPEC §7](../SPEC.md#clone)); so is `+s` of
a Set.

| Member | Signature | Ownership |
|---|---|---|
| `Map[K, V]()`, `Map[K, V](capacity: n)` | a type call | an empty Map, which allocates nothing until the first `put`, or with room for `n` entries |
| `!m.reserve(n)` | `sub reserve(!@, n: Int)` | makes room for `n` more entries at once, sizing the entries and the table for them rather than growing as they are put |
| `m.len` | `pub ?len: Int` | the number of entries: a field any code reads and only the Map's own methods write |
| `m.contains(k)` | `fun contains(?@, k: ?K) -> Bool` | reads |
| `m.get(k)` | `fun get(?@, k: ?K) -> (?V)? from @` | the view leaves `m` read-only, not `k` |
| `!m.edit(k)` | `fun edit(!@, k: ?K) -> (!V)? from @` | leaves `m` unusable |
| `!m.put(k, v)` | `sub put(!@, k: K, v: V)` | puts `v` under `k`, inserting or overwriting; the old value is dropped, and a key already there keeps its place and `k` is dropped |
| `!m.replace(k, v)` | `fun replace(!@, k: K, v: V) -> V?` | puts `v` under `k`, inserting or overwriting, and hands back the old value, or `none` when `k` is new |
| `(!m).put_if_absent(k, v)` | `fun put_if_absent(!@, k: K, v: V) -> Bool` | puts `v` under `k` only when `k` is new: true if it did; otherwise `k` and `v` are dropped |
| `!m.ensure(k, v)` | `fun ensure(!@, k: K, v: V) -> !V from @, k, v` | puts `v` under `k` when `k` is new, and gives a write view of the value under `k`; otherwise `k` and `v` are dropped. The view leaves `m` unusable |
| `!m.ensure_with(k, make)` | `fun ensure_with(!@, k: K, make: ?fun(?K) -> V) -> !V from @, k` | as `ensure`, with the value `make(k)` made only when `k` is new; when `k` is there, `make` is not called and `k` is dropped. The value `make` gives may view the key or what `make` captured, so a `V` that can hold a view (`(?String)?`, `List[?String]`) is refused ([SPEC "Generic bodies"](../SPEC.md#generic-bodies)): use a `V` that owns what it holds, or `edit` and `put`; the Map keeps nothing of `make` |
| `!m.ensure_by(k, key, v)` | `fun ensure_by(!@, k: ?K, key: ?fun(?K) -> K, v: V) -> !V from @, k, key, v keeps k, key` | as `ensure`, with the key viewed: `key(k)` makes the key to put only when `k` is new, so a count by a viewed key, `(!m).ensure_by(word, \|w\| +w, 0) += 1`, makes no key for a word already there; otherwise `key` is not called and `v` is dropped. The key `key(k)` makes must equal `k`: one that differs panics, since the Map would hold it where `k` was looked up. Where a key may view memory (`Map[?String, V]`), the Map keeps a view of `k`; a key that owns its memory, a String or an Int, keeps nothing, though a named `k` is written `?k` |
| `w, added = !m.ensure_added(k, v)` | `fun ensure_added(!@, k: K, v: V) -> (!V, Bool) from @, k, v` | as `ensure`, and also whether `k` was new; `w` leaves `m` unusable, `added` keeps nothing |
| `if m.entry_at(i) as k, v` | `fun entry_at(?@, i: Int) -> (?K, ?V)? from @` | the entry at index `i` in order, its key and value viewed where the Map holds them, or `none` past the end; both views leave `m` read-only. One step while no entry is gone since the entries were last compacted; else it counts the live entries before it, 64 at a time |
| `!m.remove(k)` | `fun remove(!@, k: ?K) -> V?` | the value back, owned; the key dropped at once |
| `!m.clear()` | `sub clear(!@)` | drops every entry |
| `?m.items()` | `fun items(?@) -> Items[K, V] from @` | the iterator leaves `m` read-only; each `Item[?K, ?V]` (`e.key`, `e.value`) views `m` (`next(!@) -> Item[?K, ?V]? from @map`), and leaves it read-only while it lives |
| `?m.keys()`, `?m.values()` | `fun keys(?@) -> Keys[K, V] from @` | likewise, each a `?K` or a `?V` |
| `!m.update(f)` | `sub update(!@, f: ?sub(?K, !V))` | writes each value in place; keys stay read-only. `f` could store the key's view in the value, so a `V` that can hold it is refused, whatever `f` does ([SPEC "Generic bodies"](../SPEC.md#generic-bodies)): use a `V` that owns what it holds, or walk `items` |
| `!m.retain(f)` | `sub retain(!@, f: ?fun(?K, !V) -> Bool)` | keeps the entries `f` is true for, in order; `f` reads each key and may write its value, in order, and cannot reach `m`; an entry it rejects is dropped then. A `V` that can hold the key's view is refused, as for `update` |

`Set[K]` has `Set[K]()` and `Set[K](capacity: n)`, `reserve(n)`,
the field `len`, `contains(k: ?K)`, `(!s).add(k: K) -> Bool` (true when `k`
is new; otherwise `k` is dropped), `!s.remove(k: ?K) -> Bool` (true when
it held `k`, which is dropped),
`!s.retain(f)` with `f: ?fun(?K) -> Bool`, `clear()`, and
`?s.items()`, each key a `?K`.

A `for` walks a Map or a Set by its `items()`: `for k, v in m` binds
each key and value, `for e in m` each entry, and `for x in s` each
member (SPEC "for"); a chain on one, `m.filter(|e| e.value > 1)`,
walks the same items.

`print` writes a Map as `{"a": 1, "b": 2}` and a Set as `{1, 2}`, `{}`
when empty: the entries in the order their keys were first put in, each
key and value as an element of a List prints, text quoted
([SPEC §17](../SPEC.md#17-printing-and-stopping)). `String(m)` writes
the same text.

```rig
sub main()
  ages = Map[String, Int]()
  !ages.put("ada", 36)
  !ages.put("bo", 5)
  !ages.put("cy", 2)
  _ = !ages.remove("bo")
  seen = Set[String]()
  _ = !seen.add("x")
  print(ages, seen, Map[Int, Int]())
  print(String("ages: ", ages))
```

```output
{"ada": 36, "cy": 2} {"x"} {}
ages: {"ada": 36, "cy": 2}
```

`ensure` takes the value to put even when the key is there, and drops
it then. To make an expensive value only for a new key, use
`ensure_with`, whose `make` runs only then; `edit` first and `put` when
it finds nothing does the same:

```rig

fun twice(k: ?String) -> String
  String(k, k)

sub main()
  made = Map[String, String]()
  for w in ["ab", "cd", "ab"]
    s = !made.ensure_with(String(w), twice)
    !s.append("+")
  again = Map[String, String]()
  for w in ["ab", "cd", "ab"]
    if !again.edit(w) as s
      !s.append("+")
    else
      !again.put(String(w), String(w, w, "+"))
  counts = Map[String, Int]()
  for w in ["to", "be", "to"]
    (!counts).ensure(String(w), 0) += 1
  print(made.get("ab"), made.get("cd"), again.get("ab"), counts.get("to"), counts.get("be"))
```

```output
abab++ cdcd+ abab++ 2 1
```

`ensure_added` also says whether the key was new, which `ensure` cannot,
and `at` reads the entries by index, in the order they were put in:

```rig

sub main()
  counts = Map[String, Int]()
  for w in ["to", "be", "to"]
    c, added = !counts.ensure_added(String(w), 0)
    c += 1
    print(w, "is new") if added
  i = 0
  while counts.entry_at(i) as k, n
    print(i, k, n)
    i += 1
```

```output
to is new
be is new
0 to 2
1 be 1
```

A compound key is an object of its parts. A key object that owns its
text is looked up with one built the same way, its text owned too: a
lookup takes a view of the Map's own key type, and an object with the
same parts holding a `?String` is another type. A key object that
holds a `?String` looks up with no copy, and its Map holds views, as a
`Map[?String, V]` does.

A view an iterator gives views the Map or Set, not the iterator: each
`next` says `from @map` (`from @set`), which names the iterator's field
holding a view of it (Core sentence 7). An item may be kept past its
step of the loop, `keep = e.value`, and leaves the Map read-only
while it lives, so `!m.put(...)` waits until it is last used. To keep a
value while the Map changes, clone it (`+e.value`).

```rig

sub main()
  ages = Map[String, Int]()
  !ages.put("ada", 36)
  !ages.put("bob", 41)
  !ages.put("ada", 37)
  print(ages.len, ages.get("ada"), ages.get("cy"))
  if !ages.edit("bob") as a
    a += 1
  print(!ages.remove("bob"), ages.contains("bob"))
  name = String("cy")
  !ages.put(<name, 5)
  for e in ages
    print(e.key, e.value)
  seen = Set[?String]()
  for w in ["b", "a", "b"]
    if (!seen).add(w)
      print("new", w)
  print(seen.len, seen.contains("a"))
```

```output
2 37 none
42 false
ada 37
cy 5
new b
new a
2 true
```

The view `get` returns leaves the Map read-only, so the Map is not
changed while it lives:

```rig reject

sub main()
  m = Map[String, Int]()
  !m.put(String("a"), 1)
  r = ?m.get("a")
  !m.put(String("b"), 2)
  print(r)
```

```error
cannot change `m` while a read view of it is still in use
```

Where the value copies, `?? v` with a value `v` gives a copy of it
instead of the view ([SPEC §12](../SPEC.md#the-fallback-of-)), which
keeps no view:

```rig

sub main()
  m = Map[String, Int]()
  for w in ["a", "b", "a"]
    n = m.get(w) ?? 0
    !m.put(String(w), n + 1)
  print(m.get("a") ?? 0, m.get("c") ?? 0)
```

```output
2 0
```

A key needs `.hash()`, which a `Float` does not have:

```rig reject

sub main()
  m = Map[Float, Int]()
  print(m.len)
```

```error
`Map[Float, Int]` cannot use `K = Float`: `Float` cannot be hashed
```

The entries are kept in one block of memory, in the order their keys
were first put in. An entry whose key is of 8 bytes or fewer, or is
plain data of at most four words, is the key and the value and nothing
else (16 bytes for a `Map[Int, Int]`), and its key is hashed again
where the index is rebuilt; any other entry also keeps its key's hash,
so a String is hashed once. Taking an entry drops its key at once,
hands back its value, and marks the entry gone in a bit set, so the
rest keep their order; the gone entries are dropped from the block
only when it is full and a quarter of it is gone, when the index grows,
or when the last entry is taken, and a walk passes them by runs. Up to 16 entries a Map or Set has no
index: a tag byte for each entry, kept in the Map itself, finds a key by
one 16-byte compare. Past that, an index of groups of 16 tag bytes (15
tags and a byte of overflow marks) and beside them 16 32-bit entry
indexes a group finds it: a lookup compares its key's tag with a whole
group at once and compares a key only where a tag matches, and a key
that is not there is found missing from the tags alone, nearly always
in one group. A Map or Set holds at most 4,294,967,295 entries. The seed
of `.hash()` is fixed, so a program that lets others choose its keys
(from the network, or a JSON object's keys) can be made slow by keys
that collide.

## HashMap and HashSet

`HashMap[K: Hash, V]` and `HashSet[K: Hash]` are built in beside `Map`
and `Set`, named with no import: hash tables declared in Rig
(std/prelude.rig) whose entries the compiler's own unordered table
holds. **Their iteration order is unspecified**: a walk gives each
entry once, in an order that depends on the keys, the target (it
differs between arm64 and x86-64), and what was put and taken before,
and that a program must not rely on. Where order is not needed they
are faster than a `Map`, most at takes, at a Map turned over, at misses,
and at large sizes; a `Map` stays the default, and walks faster.

A HashMap has every member of a Map, each declared as the Map's is,
with the same ownership, but `entry_at`, which reads entries by an order a
HashMap does not keep: `HashMap[K, V]()` and `new(capacity: n)`,
`reserve(n)`, the field `len`, `contains`, `get`, `edit`, `put`, `replace`,
`put_if_absent`, `ensure`, `ensure_added`, `ensure_with`, `ensure_by` (whose
`key(k)` must equal `k`, or it panics), `remove`, `clear`, `items` (each
an `Item[?K, ?V]`, from a `HashItems[K, V]`), `keys` (`HashKeys`),
`values` (`HashValues`), `update`, and `retain`, which keeps the
entries `f` is true for. A HashSet has every member of a Set: `new`,
`reserve`, `len`, `contains`, `add`, `remove`, `retain`, `clear`, and `items`
(`HashMembers[K]`). Keys are what a Map takes, and hash and compare
alike; `+m` clones each key and value. `print` writes a HashMap as
`{"a": 1}` and a HashSet as `{1}`, the entries in the table's order.

```rig

sub main()
  ages = HashMap[String, Int]()
  !ages.put(String("ada"), 36)
  !ages.put(String("bo"), 5)
  !ages.put(String("ada"), 37)
  _ = !ages.remove("bo")
  if !ages.edit("ada") as a
    a += 1
  print(ages.len, ages.get("ada"), ages.get("bo"), ages)
  seen = HashSet[Int]()
  for n in [3, 1, 3, 2]
    _ = !seen.add(n)
  order: List[Int] = List()
  for n in seen
    !order.push(n)
  !order.sort()
  print(seen.len, order)
```

```output
1 38 none {"ada": 38}
3 [1, 2, 3]
```

HashMap and HashSet have no `entry_at`, since an unordered table has no
stable position:

```rig reject

sub main()
  m = HashMap[String, Int]()
  print(m.entry_at(0))
```

```error
no method `entry_at` on type `HashMap`
```

A HashMap's entries sit in slots, in groups of 7 on arm64 and 15 on
x86-64, each group with a word of one tag byte a slot and a byte of
overflow marks: a lookup compares its key's tag with the whole group
at once, compares a key only where a tag matches, and finds a key that
is not there missing from the tags, nearly always in its first group.
Taking an entry frees its slot, so a turnover leaves nothing behind; a
table that drifts from turnover is rebuilt at most half full (0.6 on
x86-64). An `Int`
key is hashed by one multiply, text by folded multiplies up to 32
bytes, and any other key as `.hash()` hashes it; a key over 8 bytes
keeps its hash in its slot, so growth hashes no key again. The first
`put` makes room for 21 entries (29 on x86-64), and the table doubles
when it is four fifths full (seven eighths on x86-64). A HashMap or
HashSet holds at most 4,294,967,295 entries. No hash has a seed that
varies: an `Int` key's multiply is one an attacker can invert, and
`.hash()`'s seed is fixed, as a Map's is, so a program that lets others
choose its keys can be made slow by keys that share one group and one
tag, where every lookup compares every key.

## Order, Hasher, and Printer

Three built-in types serve a type's own ordering, hashing, and printing
([SPEC, Own meanings](../SPEC.md#own-meanings)), named with no import.
`Order` is an enum, `.less`, `.equal`, `.greater`: `a.then(b)` is `a`
unless it is `.equal`, then `b`, and `x.order(?y)` gives the `Order` of
two values of a type that provides `Ord`. `Hasher` is what a type's own
`hash_into` adds the parts of its hash to, and `Printer` where a type's
own `print` writes:

| Member | Signature | Ownership |
|---|---|---|
| `!h.add(x)` | `sub add(!@, x)`, any value that provides `Hash` | mixes `x`'s hash into what was added, in order; reads `x` |
| `!out.text(s)` | `sub text(!@, s: ?String)` | writes `s` as it is |
| `!out.value(x)` | `sub value(!@, x)`, any value `print` takes | writes `x` as `print` shows a part of another value, text in quotes; reads `x` |

## print, warn, and panic

`print`, `warn`, and `panic` are built in
([SPEC §17](../SPEC.md#17-printing-and-stopping)), and need no `use`.
`print(a, b)` writes a line to stdout, `warn(a, b)` the same line to
stderr, and `panic(a, b)` the line to stderr after the file, line, and
column it stands at, then ends the program with status 134. Each writes
out what `print` buffered first, so the two streams read in order.
Each value prints as [SPEC §17](../SPEC.md#17-printing-and-stopping)'s
table says: an object by its fields, a handle as the value it holds,
and a channel and an actor as `<chan>` and `<actor>`, with nothing of
what they hold.

```rig
obj Counter
  n: Int

sub main()
  ch = *Chan[Int](2)
  a = *Actor(Counter(n: 0))
  h = *Counter(n: 3)
  print(ch, a, h)
```

```output
<chan> <actor> Counter(n: 3)
```

```rig
sub main()
  print("total", 3)
  warn("slow:", 2.5, "s")
  panic("lost", ["a\tb"])
```

```output
total 3
```

```stderr exit=134
slow: 2.5 s
main.rig:4:3: panic: lost ["a\tb"]
```

## List

`List[T]` is built in ([SPEC §10](../SPEC.md)). `!v.reserve(n)` makes room
for `n` more elements without changing the length, so the next `n`
pushes allocate nothing; a negative `n` panics. `!v.truncate(n)` keeps the
first `n` elements and drops the rest, so a List can be rewound to a
length saved earlier. `!v.shrink_to_fit()` gives back the room past the elements,
so a List built by pushes into a large buffer is kept at its length
without a copy: the allocator cuts a large buffer where it lies and
copies only a small one.

`!v.extend(?ys[a..b])` appends a copy of each element of a slice, an
array, or a List, growing once and copying them with one `@memcpy`: the
fast way to append a run, where a loop of `push` tests the room for
each. `T` is plain data, a type that copies and holds no view, as for
`List(a)`; an owning `T` is cloned element by element with
`!xs.push(+y)`, which shows each clone ([SPEC, List](../SPEC.md#list)).

```rig
obj P
  x: Int
  y: Float

sub main()
  xs: List[Int] = List(capacity: 2)
  ys = List([1, 2, 3, 4])
  !xs.extend(?ys[1..3])
  !xs.extend(ys)
  ps: List[P] = List()
  !ps.extend([P(x: 1, y: 0.5), P(x: 2, y: 1.5)])
  print(xs, ps.len, ps[1].y)
```

```output
[2, 3, 1, 2, 3, 4] 2 1.5
```

`!v.extend_from_bytes(s)` appends the records the bytes of `s` hold, a
`?String` or a `Static` such as an embedded file
([SPEC, Builtins](../SPEC.md#builtins)), with one copy, the List growing
once: the fast way to load a table a program writes ahead of time. `T`
is an integer, a float, or an `exact` object (`obj Span exact`) or
array of them with no named none ([SPEC, List](../SPEC.md#list)); each
element is its fields' bytes in declaration order, in the machine's own
byte order, so a file written on a machine of the other order reads
differently, and the bytes are copied whole. A length that is not
a whole number of `$size(T)` panics. Bytes written `$embed(path)` at
the call may also make `Bool`s and plain enums, since the compiler
reads the file and checks each record's values, rejecting the program
at the first that no `Bool` or variant holds. In a Linux or macOS release build,
64 KiB or more of an embedded file added to an empty List is mapped from
the program's file instead of copied: each page is read when first
touched and copied for the List when first written, so a large table
the program loads and only reads costs neither the copy nor the memory
of the pages it never touches.

`xs.prefetch(i)` asks for element `i` of a List, an array, or a slice,
or for byte `i` of a `String`, a `?String`, or a `Static`, ahead of its
read, and does nothing a program can see: an `i` out of
range is no error ([SPEC](../SPEC.md#slices)). It pays where the core
cannot overlap the misses on its own, as when each lookup ends in a
branch on what it read: bench/prefetch measures it.

`xs.contains(x)` says whether some element equals `x`, and
`xs.index_of(x)` is the index of the first element equal to `x`, or
`none`; `!xs.reverse()` reverses the elements in place. `==` compares
them, a type's own `eq` included, so `T` is a type `==` takes, and each
reads a view of what it looks for, `x: ?T`, so a List of Strings is
searched without giving up or cloning the String sought. Each is a
method of a List, an array, and a slice, std's, from the prelude, with
no `use`. A search by a test is a chain, `xs.find(|x| x > 3)`, which
gives the element.

```rig
sub main()
  xs = List[Int]([3, 8, 1, 8])
  print(xs.index_of(8) ?? -1, xs.index_of(7) ?? -1, xs.find(|x| x > 5) ?? -1)
  names = ["cy", "ann", "bob"]
  !names.reverse()
  print(names, names.index_of("ann"), names.contains("dee"))
  owned = [String("cy"), String("ann")]
  sought = String("ann")
  print(owned.index_of(?sought), sought)
```

```output
1 -1 8
["bob", "ann", "cy"] 1 false
1 ann
```

`parts.join(sep)` is the parts of a List, an array, or a slice with
`sep` between each pair, as a new String, `""` for no parts: the inverse
of `s.split(sep)`. The parts may be `String`s, `?String`s, or any values
that print, each as `print` writes it (`T: Print`), so the String grows
as they are added. It is std's, from the prelude, and needs no `use`.

```rig
sub main()
  names = [String("Ada"), String("Grace")]
  print(names.join(" and "), [1, 2, 3].join("+"), String("[", List[Int]().join(","), "]"))
```

```output
Ada and Grace 1+2+3 []
```

`List.filled(n, x)` makes a List of `n` copies of `x`, and
`!v.resize(n, x)` grows a List to `n` elements with copies of `x`, or
shrinks it to `n` as `keep` does; a negative `n` panics. Each copies
one value into many elements, so the element must copy: plain data,
or a read view, whose copies view the same place. A List of owners is grown
by a loop whose `+x` makes each element.

A `List[U8]` is where binary data is built: `!v.push[T, e](x)` appends
the bytes of a number `x`, an integer, a float, or a vector, in byte
order `e`, as `!v.write[T, e](at, x)` stores them in place and
`v.read[T, e](at)` reads them back ([SPEC §2](../SPEC.md#bytes)).

```rig
sub main()
  v: List[U8] = List()
  !v.push[U32, .big](0x52696721)
  !v.push[U16, .little](513)
  !v.push[U8](7)
  print(v, v.read[U16, .little](4))
```

```output
[82, 105, 103, 33, 1, 2, 7] 513
```

```rig
sub main()
  v: List[Int] = List()
  !v.reserve(3)
  for i in 0..3
    !v.push(i * i)
  print(v.len, v)
  !v.truncate(1)
  print(v)
```

```output
3 [0, 1, 4]
[0]
```

```rig
sub main()
  marks = List.filled(3, 0)
  !marks.resize(5, 1)
  print(marks)
  !marks.resize(1, 0)
  print(marks)
```

```output
[0, 0, 0, 1, 1]
[0]
```

```rig reject
sub main()
  v: List[List[Int]] = List()
  !v.resize(2, List())
```

```error
`resize` copies its value into every element it adds, and a `List[Int]` owns a resource, so it cannot be copied
```

### Sorting

A List, an array, or a write slice sorts itself in place: `!xs.sort()`
in the order of `<`, for a `T: Ord` ([SPEC, Bounds](../SPEC.md#bounds)),
which a float is not; `!xs.sort_by(key)` in the order of the keys `key`
gives, by `<`, for a key that provides `Ord`, `key` called twice for
each comparison; and `!xs.sort_with(less)` in the order a comparator
gives, `less(a, b)` saying whether `a` belongs before `b`, for any `T`.
Each is std's, from the prelude, with no `use`; std.sort searches what
they sorted.

Every sort is stable in meaning: elements the order finds equal keep
the order they had wherever a program could tell them apart. Where
equal elements are the same value, nothing can tell them apart, and
`sort` uses a quicksort, which does not keep their order. Integers sort
by ipnsort (as Rust's `sort_unstable`: a branchless partition on a
recursive pseudomedian, the elements equal to an earlier pivot split
off, and sorting networks with insertion for 32 elements or fewer).
`Bool`, text, plain enums, and the optionals, arrays, objects, and
enums made only of these whose header derives `Ord` (`obj Point: Ord`
with no `order` of its own) sort by pattern-defeating quicksort (as
Zig's `std.sort.pdq`). Each compares with `<` inline, takes
O(n log n) comparisons at worst (a heapsort past too many unbalanced
partitions), O(n) on sorted or reversed input, and O(log n) stack, and
allocates nothing. A long sort of integers lets other tasks run as a
long loop does: preempted where loops are, and elsewhere checking
every 16,384 elements (docs/internals/scheduler.md, "Yield checks").

Otherwise, for a type with an `order` of its own (two keys it calls
equal may still differ) or one holding a handle, and for `sort_by` and
`sort_with` always, it sorts stably, as Rust's `sort` does
(driftsort, by Orson Peters and Lukas Bergdoll): natural runs of
sqrt(n) elements or more (64 up to 4,096 elements) are kept, a
strictly falling one reversed, and merged in powersort's order; input without such runs is
sorted by a stable quicksort, which partitions through a room in
pieces as large as the room and splits off the elements equal to a
pivot, so input of few distinct values sorts in a few passes; 32
elements or fewer are sorted by sorting networks and insertion, and
20 or fewer by insertion alone. That is O(n log n) comparisons, O(n)
on input in order or in reverse, O(n log k) on input of k distinct
values, and one allocation, of room for half of the elements or, while it
takes at most 8 MB, all of it, freed before the sort returns. It
allocates nothing for 20 elements or fewer, or for input already in
order or strictly in reverse; when memory runs out, the program
panics, as at any allocation. `sort_by` and `sort_with` are
compiled into each call, where the comparator is known, so it can be
inlined into the sort. A comparator that is no order (`less(a, b)`
and `less(b, a)` both true, say) sorts nothing in particular, but the
List still holds each of its elements once.

```rig
obj Player
  name: ?String
  score: Int

sub main()
  scores = [30, 10, 20, 10]
  !scores.sort()
  print(scores)

  v: List[Player] = List()
  !v.push(Player(name: "ann", score: 7))
  !v.push(Player(name: "bob", score: 9))
  !v.push(Player(name: "cy", score: 7))
  !v.sort_with(|a, b| a.score > b.score)
  for p in ?v
    print(p.name, p.score)
  !v.sort_by(|p| p.name)
  print(v[0].name)
```

```output
[10, 10, 20, 30]
bob 9
ann 7
cy 7
ann
```

An `order` of its own may call two different values equal, and `sort`
keeps those in the order they had:

```rig
obj Chore: Ord
  priority: Int
  name: ?String

  fun order(?@, other: ?Chore) -> Order
    @priority.order(?other.priority)

sub main()
  chores = [Chore(priority: 2, name: "mail"), Chore(priority: 1, name: "fix"), Chore(priority: 2, name: "lunch"), Chore(priority: 1, name: "ship")]
  !chores.sort()
  for t in ?chores
    print(t.priority, t.name)
```

```output
1 fix
1 ship
2 mail
2 lunch
```

A float provides no `Ord`: a NaN is neither below nor above a number,
so `<` cannot sort floats, and `sort` takes none (nor do std.sort's
`lower_bound` and `search`). Sort them with `sort_with` and a float's
`total_order`, IEEE 754's
total order, which places every float and a NaN last
([SPEC](../SPEC.md#floats-in-order)):

```rig
sub main()
  xs = [2.0, Float.nan, -0.0, 1.0, 0.0]
  !xs.sort_with(|a, b| a.total_order(?b) == .less)
  print(xs)
```

```output
[-0.0, 0.0, 1.0, 2.0, nan]
```

```rig reject
sub main()
  xs = [2.0, 1.0]
  !xs.sort()
```

```error
`sort[Float]` cannot use `T = Float`: `Float` cannot be ordered: a NaN is neither below nor above a number; order floats by `x.total_order(?y)`, which places every float, a NaN too; sort floats with `!xs.sort_with(|a, b| a.total_order(?b) == .less)`
```

`sort` takes `T: Ord`, so its elements must be ordered:

```rig reject
obj Player
  name: ?String
  score: Int

sub main()
  team = [Player(name: "ann", score: 7)]
  !team.sort()
```

```error
`sort[Player]` cannot use `T = Player`: `Player` cannot be ordered; name `Ord` on its header: `obj Player: Ord`
```

## Table and Slot

`Table[T, n]` and `Slot[n]` are built in ([SPEC §10](../SPEC.md#table)):
a table of `n` slots from the start, each `T()` until written, and a
number below `n` that names one, which indexes any table of `n` with
no test. A store of records that only grows, with ids into it, is a
table and its slots: `push` gives each record's id, and an id read
from data enters with `Slot[n].of(i)`, its one test.

```rig
TYPES = 1 << 20

type TypeId = Slot[TYPES]

obj Type
  flags: U32 = 0
  base: TypeId = 0

obj Store
  types: Table[Type, TYPES]

  fun new() -> Store
    Store(types: Table())

  fun add(!@, flags: U32, base: TypeId) -> TypeId
    !@types.push(Type(flags: flags, base: base))

sub main()
  st = Store.new()
  nil = !st.add(0, 0)
  int = !st.add(1, nil)
  list = !st.add(2, int)
  print(st.types[st.types[list].base].flags, st.types.len, Int(nil))
```

```output
1 3 0
```

A store may hold several Tables of one `n`, one for each kind of
record kept per id. One Table gives the id, by `push`, and the others
are written at it. A slot of any Table of `n` reads with no test, and
since every slot exists from the start, no two Tables' lengths need to
agree: a slot nothing wrote reads `T()`. The ids are objects with a
slot field, so different kinds of id stay different types. A store
that is done growing moves behind `*Frozen`, and tasks read it with no
copy.

```rig
NODES = 1 << 27

obj Node
  id: Slot[NODES] = 0

obj NodeRec
  kind: U32 = 0

obj NodeLoc
  pos: I32 = 0

obj Nodes
  recs: Table[NodeRec, NODES]
  locs: Table[NodeLoc, NODES]

  fun add(!@, kind: U32, pos: I32) -> Node
    s = !@recs.push(NodeRec(kind: kind))
    @locs[s] = NodeLoc(pos: pos)
    Node(id: s)

sub main()
  ns = Nodes(recs: Table(), locs: Table())
  _ = !ns.add(0, -1)
  a = !ns.add(7, 42)
  nodes = *Frozen(<ns)
  print(nodes.recs[a.id].kind, nodes.locs[a.id].pos, nodes.recs.len)
```

```output
7 42 2
```

A Table read by id before it is written, such as an index kept beside
the store that gives the ids, is grown first: `!t.grow(k)` pushes `k`
slots at once, each `T()`, and on Linux a reserved table takes their
pages for writing then, so a read of one finds a page of its own and
never the system's shared page of zeros, whose first write copies it.

```rig
NODES = 1 << 20

sub main()
  parent: Table[Slot[NODES], NODES] = Table()
  !parent.grow(4)
  parent[3] = 1
  print(parent.len, parent[2], parent[3])
```

```output
4 0 1
```

Keep one store per owner of many records, such as a parser or a
program, not one per small unit such as each file: each Table touched
takes at least a page of memory, so a store per file of a hundred
records would hold far more memory than its records. A unit that
needs its own records is a range of its owner's store. An id used on
another store of the same `n` reads a record that exists there, never
memory past its end, so the ids of one store belong with it.

A count that only goes up needs no type of its own: `+%=` wraps
rather than fails, and a 64-bit count that adds 1 cannot wrap in any
program's life (2^63 additions take 292 years at one a nanosecond), so
`@count +%= 1` makes no test.

## Frozen

`*Frozen(x)` is built in ([SPEC §18](../SPEC.md#frozen-values)): it
moves `x` behind a handle counted atomically, and nothing changes it
again. Many tasks read one value this way with no copy, where a plain
`*T` stays with its task. A table read by every task of a program,
such as a dictionary or a configuration, is built as usual and then
frozen:

```rig
fun hits(words: *Frozen[Map[String, Int]], w: Static) -> Int
  words.get(w) ?? 0

sub main()
  m = Map[String, Int]()
  !m.put(String("rig"), 3)
  !m.put(String("zig"), 2)
  words = *Frozen(<m)
  a = hits(+words, "rig")&
  b = hits(+words, "zig")&
  print(>a, >b, words.len)
```

```output
3 2 2
```

| Member | Meaning |
|---|---|
| `*Frozen(x)` | moves `x`, which holds only data that never changes (no `Cell`, `Signal`, actor, channel, other handle, task, closure, or view), behind a new handle |
| `f.field`, `f.m()`, `f[i]` | reads through the handle, as through any `*T`; nothing writes through it |
| `?f` | makes a read view of the frozen value, a `?T` |
| `+f` | another handle, in one atomic step; the last one dropped, on any task, drops the value |
| `f == g`, `f < g`, hashing | compare, order, and hash the values the handles reach, so `*Frozen[String]` keys a Map and sorts |

## reduce

`xs.reduce(start, f)` folds the elements of a slice, an array, or a
List into one value. It passes the running value, `start` first, and
each element in order, as a `?T` view, to `f`, and keeps what `f` gives;
it gives the last, or `start` when there are no elements. A `start` of
type `A` takes an `f` of type `?fun(A, ?T) -> A`: a closure written in
the call, or a function's name. It only reads the elements.

The running value moves through each call, so it may own what it
holds: a `String` built up a piece at a time is moved into `f` and back
out, never copied. When `f` can fail, so can `reduce`: the first
failure ends it, the running value `f` took is dropped, and the call
fails with that error.

```rig
obj Shape
  w: Float
  h: Float

  fun area(?@) -> Float
    @w * @h

sub main()
  shapes = [Shape(w: 2.0, h: 3.0), Shape(w: 1.5, h: 4.0)]
  print(shapes.reduce(0.0, |sum, s| sum + s.area()))
  scores = [72, 95, 88]
  print(scores.reduce(0, |best, x| x if x > best else best))
  names = ["ann", "bob", "cy"]
  print(names.reduce(String(), |s, n| String(s, n, " ")))
```

```output
12.0
95
ann bob cy 
```

In a generic body, `xs.reduce(0.0, |sum, x| sum + x.area())` on a
`[]T` calls the `area` that each instance's type gives through its
APIs, its result a `Float` from the other operand, `sum`. A closure
written at the call is inlined in a release build: the loop is as fast
as one written out, with no call through a function pointer per
element.

## Text: bytes, runes, units, chars

Every text API is described in four words, each with one meaning: a
**byte**, what a `String` stores; a **rune**, one Unicode scalar value;
a **unit**, one UTF-16 code unit; and a **char**, what a reader sees as
one character. The units, the table of one char at 1, 2, 3, 8, and 18
bytes, how a measure is spelled, and each unit's module are in
[TEXT](design/text.md#four-units-four-words).

Counting chars, runes, and units scans the text, so each is a call
that names its unit:

```rig
use std.utf8
use std.utf16

sub main()
  s = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}"
  print(s.char_count(), utf8.rune_count(s), utf16.unit_count(s), s.len)
```

```output
1 5 8 18
```

## String

`String` is built in ([SPEC §10](../SPEC.md#string)), and holds UTF-8.
`String.from_utf8(bytes)` makes text of bytes, a `[]U8`: a new String of
a copy of them, or the error `TextError.utf8` when they are not UTF-8,
the one way bytes become text (a String takes no byte alone, `push(b)`).
A `?String`, a `Static`, or a String passes where a `[]U8` argument
goes, to a call that keeps no view of it.

```rig
fun high(b: []U8) -> Int
  n = 0
  for x in b
    n += 1 if x > 0x7f else 0
  n

sub main()
  bytes = List[U8]()
  !bytes.extend([0x63, 0x61, 0x66, 0xc3, 0xa9])
  s = String.from_utf8(?bytes)!
  print(s, s.len, high(s))
  !bytes.push(0xff)
  t = String.from_utf8(?bytes) catch |e|
    print(e)
    String()
  print(t.len)
```

```output
café 5 2
TextError.utf8
0
```

Besides `append`, it takes two methods for building binary text: `!t.reserve(n)`
makes room for `n` more bytes without changing the length, and, in
`raw`, where code keeps the String UTF-8 itself, `!t.push[T, e](v)`
appends the bytes of the integer `v` in byte order `e` in one write, as
`bytes.read[T, e](at)` reads them back (outside `raw` a `push` is
rejected: bytes go in a `List[U8]`).
`!t.push(v, keep: k)` appends only the first `k` bytes of a `Simd[U8, n]`
(or `!t.push[T, e](w, keep: k)` of an integer's bytes), `0 <= k <= n`:
it stores the whole block after the length in one write, and keeps `k`
bytes, so text is copied a block at a time while it is scanned
([SPEC §10](../SPEC.md#string)).

```rig
sub main()
  t = String()
  !t.reserve(8)
  raw
    !t.push[U32, .big](0x52696721)
    !t.push[U16, .little](0x2121)
  print(t, t.len)
```

```output
Rig!!! 6
```

### Methods of text

std writes these methods of text in Rig, in its prelude
(std/prelude.rig), beside those the compiler implements: each reads its
self as a `?String`, UTF-8 bytes by convention, so a `String`, a
`?String`, and a `Static` take them, and none needs a `use`. Every index
is a byte index, and whitespace and case are ASCII's. One that returns a
`?String` returns a view of its self; `replace`, `replace_first`,
`ascii_upper`, and `ascii_lower` return a new String, which the caller
owns; and `append_rune` grows its self.

| Method | Result |
|---|---|
| `s.contains(pat: ?String) -> Bool` | whether `pat` occurs in `s`; every text contains `""` |
| `s.starts_with(prefix: ?String, at: Int = 0) -> Bool`, `s.ends_with(suffix: ?String) -> Bool` | whether `s` begins with `prefix`, or ends with `suffix`; given `at`, whether the bytes of `s` from `at` are `prefix`'s (panics unless `0 <= at <= s.len`) |
| `s.trim() -> ?String` | `s` without its leading and trailing ASCII whitespace |
| `s.trim_start() -> ?String`, `s.trim_end() -> ?String` | `s` without its leading, or its trailing, ASCII whitespace |
| `s.trim_prefix(p: ?String) -> ?String`, `s.trim_suffix(x: ?String) -> ?String` | `s` after `p`, or before `x`, removed once, or `s` unchanged when it does not start with `p`, or end with `x` |
| `s.split_once(sep: ?String) -> (?String, ?String)?` | the parts of `s` before and after the first `sep`, two results, or `none` when it holds no `sep`: `if s.split_once("=") as k, v`; panics when `sep` is `""` |
| `s.split(sep: ?String)` | the parts of `s` between the occurrences of `sep`, one more than `text.count(s, sep)`, some perhaps empty; panics when `sep` is `""` |
| `s.lines()` | the lines of `s`, without their endings, `\n` or `\r\n`; a line ending at the end of `s` adds no empty line, so `""` has none |
| `s.words()` | the words of `s`: the nonempty runs of bytes between ASCII whitespace |
| `s.chars()` | the chars of `s`, each a `?String` viewing its bytes in `s` ([Chars](#chars)) |
| `s.char_count() -> Int` | how many chars `s` holds |
| `s.replace(old: ?String, new: ?String) -> String` | `s` with every occurrence of `old` replaced by `new`, found from the left without overlaps (`"aaa".replace("aa", "b")` is `"ba"`), a new String; an empty `old` occurs at every rune boundary, before the first rune and after the last (`"abc".replace("", "-")` is `"-a-b-c-"`), a byte that is not UTF-8 being one rune |
| `s.replace_first(old: ?String, new: ?String) -> String` | `s` with its first occurrence of `old` replaced by `new`, or a copy of `s` when there is none; an empty `old` puts `new` in front |
| `s.index_of(x: ?String) -> Int?` | the byte offset of the first occurrence of `x` in `s`, or `none`; 0 for `""`; an `x` of two bytes or more is found by testing 16 places at once for two of its bytes, then comparing the whole of `x` at each place both match |
| `s.last_index_of(x: ?String) -> Int?` | the byte offset of the last occurrence, or `none`; `s.len` for `""` |
| `s.ascii_upper() -> String`, `s.ascii_lower() -> String` | a copy of `s` with its ASCII letters in upper, or lower, case and every other byte as it is: case is ASCII's only (`"é"` stays `"é"`) |
| `s.runes()` | the runes of `s`, each an `Int`, in order, a byte that is not UTF-8 one U+FFFD, as `utf8.rune_at` reads them ([std.utf8](#stdutf8)) |
| `!s.append_rune(r: Int)` | appends the UTF-8 bytes of the rune `r`, one to four, or of U+FFFD when `r` is not a rune: a negative, a surrogate, or past 0x10FFFF |

The compiler implements `!s.truncate(n)`, which keeps the first `n`
bytes and panics unless `0 <= n <= s.len` and byte `n` starts a char.

A number is read from text by its type, failing with the prelude's
error set `ParseError`, whose members are `invalid` and `overflow`, and
which a program names with no `use`:

| Function | Result |
|---|---|
| `Int.parse(s: ?String, base: Int = 10) -> Int!ParseError` | `s` as an `Int` in base `base`, 2 to 36: an optional sign, `+` or `-`, then digits (letters `a` to `z`, in either case, are 10 to 35), and nothing else: no `0x`, no `_`; panics for another base |
| `Float.parse(s: ?String) -> Float!ParseError` | `s` as a `Float`: an optional sign, then digits with an optional `.` and fraction and an optional exponent (`2.5`, `.5`, `1e-3`), or `inf`, `infinity`, or `nan` in any case; the nearest `Float` to the number |

A view a method returns keeps its self read-only while it lives, as
any method's view of its self does: of an owned String, the call that
keeps one takes a read view, `t = ?s.trim()`, and one used within its
statement needs none, `print(s.trim())`.

`split`, `lines`, `words`, `chars`, and `runes` give an iterator, an
object holding the rest of the text, whose `next` gives each part in turn, and
`none` after the last. A program walks one and does not name its type.
A `for` walks one ([SPEC §6](../SPEC.md#for)): a call's result is held
for the loop, and a name is advanced in place, so a loop that `break`s
leaves the rest to resume. The same loop is `while !fields.next() as
field`.

```rig
sub main()
  for field in "ann,,bob".split(",")
    print("[", field, "]")
  rows = "x 1\r\ny  2\n".lines()
  for row in !rows
    for w in row.words()
      print(w, w[0] >= '0' and w[0] <= '9')
  s = String("  banana  ")
  t = ?s.trim()
  print(t.starts_with("ban"), t.contains("nab"), t.replace("an", "AN"), t.replace_first("an", "AN"), "abc".replace("", "."))
```

```output
[ ann ]
[  ]
[ bob ]
x false
1 true
y false
2 true
true false bANANa bANana .a.b.c.
```

`ascii_upper` and `ascii_lower` build a new String, which the caller
owns, and a List's `join` ([List](#list)) undoes `s.split(sep)`:

```rig
sub main()
  s = "banana"
  print(s.index_of("an") ?? -1, s.last_index_of("an") ?? -1, s.index_of("x") ?? -1)
  parts = "ann,bob,,cy".split(",").collect()
  print(parts.join(" | "), parts.join(",") == "ann,bob,,cy")
  print("Ünïcode stays, ascii goes: abc".ascii_upper(), "ÀB C".ascii_lower())
```

```output
1 3 -1
ann | bob |  | cy true
ÜNïCODE STAYS, ASCII GOES: ABC Àb c
```

### Methods of a byte

A `U8`'s methods, in the prelude too, are its ASCII classes and case.
A literal is not a byte where no byte is written, so a literal self is
made one: `U8(' ').is_ascii_space()`.

| Method | Result |
|---|---|
| `b.is_ascii_digit() -> Bool` | whether `b` is `0` to `9` |
| `b.is_ascii_alpha() -> Bool` | whether `b` is `a` to `z` or `A` to `Z` |
| `b.is_ascii_space() -> Bool` | whether `b` is a space, tab, line feed, vertical tab, form feed, or carriage return |
| `b.ascii_upper() -> U8`, `b.ascii_lower() -> U8` | `b` in upper, or lower, case when it is an ASCII letter, else `b` |

```rig
sub main()
  digits = 0
  s = "a1 B22"
  for i in 0..s.len
    digits += 1 if s[i].is_ascii_digit() else 0
  print(digits, U8('q').ascii_upper(), U8(65).ascii_lower(), U8(' ').is_ascii_space())
```

```output
3 81 97 true
```

## Enum names

A plain enum's names are built in ([SPEC, Enums](../SPEC.md#enums)):
`e.text` is the name of `e`'s variant, a `Static`, and
`E.from_text(word)` is the variant named `word`, or `none`. Neither
allocates, so a word read from input becomes a value as `Int.parse`
makes a number, and a value prints back as text. For names that are
not an enum's, known only when the program runs, `text.Interner` gives
each one a dense id ([Interner](#interner)).

```rig
enum Level
  debug
  info
  warn

sub main()
  for w in "warn info trace debug".words()
    if Level.from_text(w) as l
      print(l.text, Int(l))
    else
      print("unknown level", w)
```

```output
warn 2
info 1
unknown level trace
debug 0
```

## Symbol names

A symbol, `:width`, is a value of the builtin type `Symbol`
([SPEC, Symbols](../SPEC.md#symbols)), and needs no `use`. `s.text` is
its name, a `Static`, and `Symbol.from_text(word)` is the program's
symbol spelled `word`, or `none`; neither allocates. The symbols are
exactly the names the program writes, so `from_text` finds a name
written anywhere in the program, std included: a word read from input
is checked by a `match` whose `_ =>` arm rejects it. A symbol is a key
of a `Map` or a `Set` ([Map and Set](#map-and-set)). A name known
only when the program runs is no symbol; `text.Interner` gives it a
dense id.

```rig
sub main()
  counts = Map[Symbol, Int]()
  for w in "get put get drop".words()
    s = Symbol.from_text(w) ?? :other
    k = :other
    match s
      :get, :put => k = s
      _ => pass
    n = !counts.ensure(k, 0)
    n += 1
  for e in counts
    print(e.key, e.key.text, e.value)
```

```output
:get get 2
:put put 1
:other other 1
```

## std.text

Searching, slicing, cutting, and parsing text, which every function
reads as a `?String`: UTF-8 bytes by convention, and nothing here checks
that it is. Every index is a byte index; a count names its unit; and
whitespace and case are ASCII's. A function that returns a `?String`
returns a part of the `?String` it was given, a view of the same bytes,
so nothing here allocates but `chunks`, which returns a new List,
`edit_distance`, which grows the `row` it is given, and an `Interner`,
which holds its strings' text and its table. A `?String` taken from a `String` ([SPEC §10](../SPEC.md#string)) keeps it
read-only through every part these functions return. The methods of
text itself, `s.contains(x)`, `s.trim()`, `s.split(sep)`, `s.lines()`,
`s.chars()`, `s.replace(old, new)`, `s.index_of(x)`, `s.ascii_upper()`,
and the rest, a byte's, `b.is_ascii_digit()` and its kin, and a List's
`parts.join(sep)` need no `use` ([String](#string), [List](#list)).

| Function | Result |
|---|---|
| `count(s: ?String, pat: ?String) -> Int` | how many times `pat` occurs, counted from the left without overlaps (`count("aaaa", "aa")` is 2); `s.len + 1` for `""` |
| `find_any[set: ?String](s: ?String, i: Int) -> Int?` | the first index at or after `i` where one of `set`'s runes starts, or `none`; `set` is a compile-time string, the first byte of each rune one compare per 16 bytes of `s`, a rune past ASCII then matched whole, so a lone continuation byte (`raw`'s `"\xa9"`) starts no rune and never matches, and `""` holds no rune; panics unless `0 <= i <= s.len` |
| `class_end(s: ?String, i: Int, table: ?[256]U8, mask: U8) -> Int` | the first index at or after `i` whose byte's class, `table[b]`, has no bit of `mask`, or `s.len`; the caller's table gives each byte its class bits; panics unless `0 <= i <= s.len` |
| `strip_prefix(s: ?String, prefix: ?String) -> (?String)? from s` | `s` after `prefix`, or `none` when `s` does not begin with it |
| `strip_suffix(s: ?String, suffix: ?String) -> (?String)? from s` | `s` before `suffix`, or `none` when `s` does not end with it |
| `chunks(s: ?String, n: Int) -> List[?String] from s` | `s` cut into at most `n` runs of whole lines, in order, each about `s.len / n` bytes and ending with its line's ending, to hand out to tasks ([std.par](#stdpar)); together they are `s`, a line longer than a run's share makes its run longer and the runs fewer, and `""` has none; panics unless `n` is positive |
| `first_chars(s: ?String, n: Int) -> ?String`, `last_chars(s: ?String, n: Int) -> ?String` | the first, or last, `n` chars of `s`, or all of `s` if it has fewer; panics when `n` is negative |
| `char_boundary(s: ?String, i: Int) -> Int` | the char boundary at or before byte `i`: `i` where a char starts and at `s.len`, else the start of the char `i` is inside; panics unless `0 <= i <= s.len` |
| `char_width(c: ?String) -> Int` | the terminal columns the first char of `c` takes, 0, 1, or 2 ([below](#chars)); 0 for `""` |
| `CharBreak.new(tailored: Bool = false) -> CharBreak` | where chars start in text that comes a rune at a time: `!b.next(r) -> Bool` is whether a char starts at rune `r`, then reads it; `!b.reset()`. With `tailored`, Ghostty's rules ([below](#chars)) |
| `width(s: ?String) -> Int` | the terminal columns `s` takes: `char_width` summed over its chars |
| `parse_bool(s: ?String) -> Bool!` | `true` for `"true"` and `false` for `"false"` |
| `edit_distance(a: ?String, b: ?String, row: !List[Int], max: Int = -1) -> Int` | the Levenshtein distance between `a` and `b` over runes (insert, delete, and substitute cost 1); `row` is the caller's scratch; with `max >= 0`, `max + 1` once the distance passes `max` |

```rig
use std.text

sub main()
  line = "  name = Ada Lovelace  "
  if line.trim().split_once(" = ") as before, after
    print(before, "is", after)
  print("banana".index_of("an"), "banana".last_index_of("an"), text.count("banana", "a"))
  print("main.rig".starts_with("main"), text.strip_suffix("main.rig", ".rig") ?? "?")
  print("banana".contains("nab"), text.strip_prefix("banana", "x") ?? "no prefix")
  print(text.find_any[",;"]("a b;c,d", 0) ?? -1, text.find_any[",;"]("a b;c,d", 4) ?? -1, text.find_any[",;"]("a b", 0) ?? -1)
  # U+2026 shares U+2028's first byte, E2, and is passed by.
  s = "a\u{2026}b\u{2028}c"
  print(text.find_any["\n\u{2028}"](s, 0) ?? -1, s.starts_with("b", at: 4), s.starts_with("\u{2028}", at: 5))
  digits: [256]U8 = [256 of 0]
  for b in 0x30..0x3A
    digits[b] = 1
  print(text.class_end("2026-10-13", 0, digits, 1), text.class_end("2026-10-13", 5, digits, 1))
```

```output
name is Ada Lovelace
1 3 3
true main
false no prefix
3 5 -1
5 true true
4 7
```

A parser fails with the module's error set, `ParseError`: `invalid`
when the `?String` is not written as the table says (including when it
has whitespace around it, which `trim` removes), and `range` when
the number is too large for its type: an `Int` outside `Int.min` to
`Int.max`, or a `Float` whose magnitude is beyond `Float.max`. A
`Float` too small to hold is 0.

```rig

fun total(xs: []?String) -> Int!
  sum = 0
  for x in xs
    sum += Int.parse(x.trim())!
  sum

sub main()
  print(total(["12", " -3 ", "+4"]) catch -1, total(["1", "one"]) catch -1)
  print(Float.parse("-2.5e3") catch 0.0, Bool.parse("false") catch true)
  n = Int.parse("9223372036854775808") catch |err|
    print(err, err matches ParseError.range)
    0
  print(n)
```

```output
13 -1
-2500.0 false
ParseError.range true
0
```

Text orders by its bytes, as `<` orders it, and `a.order(?b)` gives
the `Order` of two texts in one pass over their bytes ([Order, Hasher,
and Printer](#order-hasher-and-printer)), for a sort by a key that is a
`?String`:

```rig
obj City
  name: ?String
  pop: Int

sub main()
  cities = [City(name: "Oslo", pop: 7), City(name: "Bern", pop: 1), City(name: "Lima", pop: 10)]
  !cities.sort_with(|a, b| a.name.order(?b.name) == .less)
  for c in cities
    print(c.name, c.pop)
```

```output
Bern 1
Lima 10
Oslo 7
```

`Int.parse` takes a base from 2 to 36 (a template writes an integer in base 16,
8, or 2 by its slot's format spec, `{n:x}`, [SPEC](../SPEC.md#format-specs)), and `edit_distance` counts
the edits between two names over a scratch `row` the caller reuses, so the loop
that compares one name with many candidates allocates once:

```rig
use std.text

sub main()
  print(Int.parse("ff", base: 16)!, Int.parse("-101", base: 2)!, Int.parse("zz", base: 36)!)
  print(Int.parse("12", base: 2) catch -1)
  n = 255
  m = -8
  print(`{n:x} {n:X} {m:o}`)
  row: List[Int] = List()
  print(text.edit_distance("kitten", "sitting", !row), text.edit_distance("", "abc", !row))
  print(text.edit_distance("\u{e9}a", "ea", !row), text.edit_distance("kitten", "sitting", !row, max: 2))
```

```output
255 -5 1295
-1
ff FF -10
3 3
1 3
```

### Chars

A char is an extended grapheme cluster of Unicode's text segmentation
([UAX #29](https://unicode.org/reports/tr29/), rules GB1 to GB13 and
GB999) by the tables of Unicode 17.0.0, the version of `std.unicode`:
one character as a reader sees it, of one rune or several. Text that is
not UTF-8 is read as Go reads it: each byte that starts no well-formed
sequence is one rune, U+FFFD, of one byte. So every byte is in exactly
one char, and the chars of a `?String` tile it: their sizes add up to
`s.len`.

`chars`, `char_count`, and `first_chars` read from the start of the
text; `last_chars` and `char_boundary` read back from the end, or from
`i`, only as far as they need. Each is one pass, and a run of ASCII is
read 32 bytes at a time: two ASCII bytes are two chars, unless they are
CR LF.

```rig
use std.text

sub main()
  s = "cafe\u{301}-\u{1f44b}\u{1f3fd}-\u{1f1eb}\u{1f1f7}!"
  print(s.len, s.char_count())
  for c in s.chars()
    print(c, c.len)
  print(text.first_chars(s, 4), text.last_chars(s, 2))
  raw
    print(s[..text.char_boundary(s, 5)], "\xff\xfe\r\n".char_count())
```

```output
25 9
c 1
a 1
f 1
é 3
- 1
👋🏽 8
- 1
🇫🇷 8
! 1
café 🇫🇷!
caf 3
```

The tables are generated: `tools/gen-unicode.py` reads the pinned
GraphemeBreakProperty.txt, emoji-data.txt (Extended_Pictographic), and
DerivedCoreProperties.txt (Indic_Conjunct_Break, for GB9c) and writes
`std/char_tables.zig`, a two-level table of four bits a code point,
20 KB, whose levels each fill the range of the type that indexes them,
so no lookup needs a bounds check. It also writes two tests: every line of Unicode's
GraphemeBreakTest.txt, through each char tool at every byte, and a
census that puts every code point in texts whose char counts tell its
class apart.

A char's width is the terminal columns it takes, as Ghostty counts
them: `char_width(c)` is the `unicode.width` of its first rune; then a
later rune that takes a column of its own (a spacing mark, say) makes it
2, and a variation selector after a rune that may take one makes it 2
(U+FE0F, emoji style) or 1 (U+FE0E, text style). `width(s)` sums the
widths of its chars.

```rig
use std.text

sub main()
  print(text.char_width("e\u{301}"), text.char_width("\u{2764}"), text.char_width("\u{2764}\u{fe0f}"), text.char_width("\u{1f44b}\u{1f3fd}"))
  print(text.width("h\u{e9}llo"), text.width("\u{65e5}\u{672c}\u{8a9e}"), text.width("\u{1f1fa}\u{1f1f8}!"), text.width(""))
```

```output
1 1 2 2
5 6 3 0
```

`CharBreak` finds the same chars a rune at a time, for text that comes
in pieces, as a terminal reads it. With `tailored` its rules are
Ghostty's, which tailor UAX #29 two ways: as UTS #51 has emoji modifier
sequences, a skin tone joins only an emoji modifier base just before it;
and a rune of class Control other than CR and LF (DEL, the soft hyphen,
the zero-width space) joins as any rune does, since a terminal acts on
the controls before they reach a char.

```rig
use std.text

fun starts(tailored: Bool, s: ?String) -> Int
  b = text.CharBreak.new(tailored: tailored)
  n = 0
  for r in s.runes()
    n += 1 if (!b).next(r) else 0
  n

sub main()
  print(starts(false, "a\u{1f3fd}"), starts(true, "a\u{1f3fd}"))
  print(starts(false, "\u{1f44d}\u{1f3fd}"), starts(true, "\u{1f44d}\u{1f3fd}"))
```

```output
1 2
1 1
```

### Interner

`text.Interner` holds a set of strings, each with a dense `U32` id from
0 in the order it was first interned: names known only when the program
runs. A `Symbol` (`:width`, [SPEC, Symbols](../SPEC.md#symbols)) is a
name the program writes, numbered when it is compiled; an Interner
numbers the names it meets while it runs. Their text lives in one
String, end to end, so an id costs four bytes and a new string is
copied once. It finds a string as a Map finds a key.

| Member | Signature | Ownership |
|---|---|---|
| `text.Interner()` | | an empty one |
| `!names.intern(s)` | `fun intern(!@, s: ?String) -> U32` | the id of `s`, a new one when `s` is new, whose text is then copied in; nothing is copied otherwise |
| `names.id(s)` | `fun id(?@, s: ?String) -> U32?` | the id of `s`, or `none`; adds nothing |
| `names.text(id)` | `fun text(?@, id: U32) -> ?String from @` | the text of `id`, viewed where the table holds it |
| `names.len` | `pub ?len: Int` | how many strings it holds |
| `!names.reserve(n, bytes: b)` | `sub reserve(!@, n: Int, bytes: Int = 0)` | room for `n` more strings of `b` bytes in all |

```rig
use std.text

sub main()
  names = text.Interner()
  a = !names.intern("width")
  b = !names.intern("height")
  w = String("wid", "th")
  print(a, b, !names.intern(?w), names.id("depth"), names.text(b), names.len)
```

```output
0 1 0 none height 2
```

## std.utf8

Runes in UTF-8 (RFC 3629). A rune is one Unicode scalar value, an `Int`
from 0 to 0xD7FF or 0xE000 to 0x10FFFF, which UTF-8 writes as one to
four bytes; a valid sequence has no overlong form, encodes no surrogate,
and nothing past U+10FFFF. Every index and size is in bytes, and each
function takes a `?String` and allocates nothing; a String's own methods
read its runes, `s.runes()`, and write one, `!s.append_rune(r)`
([String](#string)). Each function with a twin in Go's `unicode/utf8` reads every
input, valid or not, as that twin does, so a Go port is a rename; [TEXT](design/text.md) says
how runes fit with bytes, units, and chars. Text in Rig is UTF-8, so the
examples here that show what a reader does with bytes that are not
write them in `raw`, the one place text may hold them.

| Name | Meaning | Go |
|---|---|---|
| `Decoded` | a rune read from a `?String`: its `rune: Int`, and the `len: Int` in bytes it took there | |
| `replacement` | 0xFFFD, read in place of a byte that is not UTF-8, and written in place of a value that is not a rune; a byte below 0x80 is a whole rune (Go's `RuneSelf`) | `RuneError` |
| `rune_at(s: ?String, i: Int) -> Decoded` | the rune just after the cursor `i`, whose sequence starts at `i` | `DecodeRuneInString(s[i:])` |
| `rune_before(s: ?String, i: Int) -> Decoded` | the rune just before the cursor `i`, whose sequence ends at `i` | `DecodeLastRuneInString(s[:i])` |
| `len(r: Int) -> Int?` | the bytes, 1 to 4, that `r` takes in UTF-8, or `none` when `r` is not a rune: a negative, a surrogate, or past 0x10FFFF | `RuneLen` |
| `rune_count(s: ?String) -> Int` | the runes of `s`, each bad byte counted as one | `RuneCountInString` |
| `is_valid(s: ?String) -> Bool` | whether `s` is well-formed UTF-8 | `ValidString` |
| `is_ascii(s: ?String) -> Bool` | whether every byte of `s` is below 0x80 | |
| `ascii_end(s: ?String, i: Int) -> Int` | the index of the first byte at or after the cursor `i` that is 0x80 or more, or `s.len`: `s[i..ascii_end(s, i)]` is the run of ASCII from `i`, each byte a whole rune | |
| `Decoder.new() -> Decoder` | a streaming decoder, fed a byte at a time, for text that arrives in pieces; an ill-formed sequence reads as one `replacement` per maximal subpart, as Unicode recommends and terminals do (Ghostty's DFA), where `rune_at` reads one per bad byte, as Go does | |
| `!d.next(b: U8) -> Int?` | the rune byte `b` completes, `replacement` where a sequence is ill-formed, or `none` while one is under way; after a `replacement` with `d.retry` true, feed `b` again, as the start of what follows | |
| `d.pending() -> Bool` | whether a sequence is under way | |

**Building blocks.** Two functions serve the text modules, which share
them rather than keep copies; a program counts with `rune_count` and
`utf16.unit_count` and checks with `is_valid`:

| Name | Meaning |
|---|---|
| `weighted_count[four: Int](s: ?String) -> Int` | the runes of `s` as `rune_count` counts them, but each rune of four bytes counted as `four`, 1 to 4: `rune_count` is `weighted_count[1]`, and `utf16.unit_count` is `weighted_count[2]` |
| `block_errors(cur: Simd[U8, 16], prev: Simd[U8, 16]) -> Simd[U8, 16]` | nonzero in each lane where `cur`, after the 16 bytes `prev`, breaks UTF-8 (Keiser and Lemire's check, which `is_valid`, the counts, and std.json use); a sequence that runs past `cur` is flagged by the block after it |

The case `utf8 go` of `test/rig/std-misc.rig.test` runs Go's own test tables, and
`test/rig/std-text-go.rig.test` compares every function with Go's answers
on generated text, recorded by `tools/text_go.py` (`TEXT_GO_FULL=1
test/cli/text_go.sh` asks Go again, when it is installed).

- **Size 1:** where the bytes are not valid UTF-8 (a stray continuation
  byte, a truncated or overlong sequence, an encoded surrogate, or
  anything past U+10FFFF), the result is `Decoded(rune: 0xFFFD, len: 1)`,
  so a reader steps over one byte.
- **Size 0:** where there is nothing to read, `rune_at(s, s.len)`
  and `rune_before(s, 0)`, the empty `?String` included, the result is
  `Decoded(rune: 0xFFFD, len: 0)`.
- `rune_before` gives size 1 when the bytes behind `i` do not form one
  valid rune ending at `i`.
- An index outside 0 to `s.len` panics, as indexing does.

A valid U+FFFD in the text reads with its size, 3, so the size tells it
from an error, while `utf8.len(utf8.replacement)` is always 3:

```rig
use std.utf8

sub main()
  raw
    for s in ["", "\u{fffd}", "\xe2\x82", "\xed\xa0\x80", "\x80\x80\x80\x80\x80"]
      a = utf8.rune_at(s, 0)
      b = utf8.rune_before(s, s.len)
      print(s.len, a.rune, a.len, b.rune, b.len, utf8.rune_count(s), utf8.is_valid(s))
```

```output
0 65533 0 65533 0 0 true
3 65533 3 65533 3 1 true
2 65533 1 65533 1 2 false
3 65533 1 65533 1 3 false
5 65533 1 65533 1 5 false
```

`rune_at` and `rune_before` read in either direction. Bad bytes read
one at a time, so a reader always moves; here reading back from the end
gives the runes read forward:

```rig
use std.utf8

sub main()
  raw
    s = "a\u{e9}\u{20ac}\xff\u{1f600}"
    i = 0
    while i < s.len
      d = utf8.rune_at(s, i)
      print(d.rune, d.len)
      i += d.len
    while i > 0
      d = utf8.rune_before(s, i)
      print(d.rune, d.len)
      i -= d.len
    print(utf8.rune_at(s, s.len).len, utf8.rune_at(s, 1).len, utf8.rune_at(s, 2).len, utf8.rune_at(s, 6).len)
```

```output
97 1
233 2
8364 3
65533 1
128512 4
128512 4
65533 1
8364 3
233 2
97 1
0 2 1 1
```

`ascii_end` finds where a run of ASCII ends, testing many bytes at
once, so a reader can take the whole run and decode only the runes
after it. `rune_count` and `utf16.unit_count` count in blocks: valid
UTF-8 holds one rune for each byte that is not a continuation byte,
and one more unit for each first byte of a rune of four, so whole
blocks of 64 and then 16 bytes are counted by their bytes, each checked
valid as it is counted. The rest is read rune by rune: everything from
the first block that is not valid, a sequence the last valid block cut
short (from its first byte), and the 15 or fewer bytes after the last
whole block. Either way each bad byte is one rune of one unit, as in
Go. `is_valid` checks blocks of 64 bytes the same way.

```rig
use std.utf8
use std.utf16

sub main()
  s = "let caf\u{e9} = 1"
  i = 0
  while i < s.len
    j = utf8.ascii_end(s, i)
    print(i, j, s[i..j])
    i = j + utf8.rune_at(s, j).len if j < s.len else j
  raw
    t = "a\u{e9}\u{1f600}\xff"
    print(utf8.rune_count(t), utf16.unit_count(t), utf8.ascii_end(s, s.len))
```

```output
0 7 let caf
9 13  = 1
4 5 13
```

`s.runes()` gives each rune of a String, as `rune_at` reads them
(Go's `for _, r := range s`), and `!s.append_rune(r)` writes runes back,
a value that is not a rune as U+FFFD (Go's `AppendRune`):

```rig
use std.utf8

sub main()
  out = String()
  raw
    for r in "\u{e9}t\u{e9}\x80".runes()
      !out.append_rune(r)
  !out.append_rune(0xD800)
  print(out, out.len, ?out == "\u{e9}t\u{e9}\u{fffd}\u{fffd}", utf8.is_ascii(?out))
  for r in [0x41, 0xe9, 0x20ac, 0x1f600, 0xd800, 0x110000, -1]
    print(r, utf8.len(r) ?? -1)
```

```output
été�� 11 true false
65 1
233 2
8364 3
128512 4
55296 -1
1114112 -1
-1 -1
```

## std.utf16

Units: the 16-bit code units of UTF-16, for code that must agree with
JavaScript and the languages built on it, whose string `length` and
positions count units. A rune below U+10000 is one unit; a rune from
U+10000 up is two, a high surrogate (0xD800 to 0xDBFF) and then a low one
(0xDC00 to 0xDFFF). Surrogates are units, never runes, so their
parameters are named `u`, `hi`, and `lo`. Text is UTF-8, as a `String`
holds it, and each byte that is not UTF-8 counts as one unit (U+FFFD),
as Go reads it; a JavaScript decoder may merge a run of bad bytes into
one U+FFFD.

| Name | Meaning | Go |
|---|---|---|
| `Pair` | the two units of a rune from U+10000 up: `hi: Int` and `lo: Int` | |
| `len(r: Int) -> Int?` | the units `r` takes, 1 or 2, or `none` when `r` is not a rune | `utf16.RuneLen` |
| `unit_count(s: ?String) -> Int` | the units of the UTF-8 text `s`: JavaScript's `length` of the same text | |
| `byte_index(s: ?String, units: Int) -> Int` | the byte where `units` units into `s` falls; a unit inside a pair lands after its rune, 0 or less gives 0, and a count past the end gives `s.len` | |
| `is_surrogate(u: Int) -> Bool` | whether `0xD800 <= u < 0xE000` | `utf16.IsSurrogate` |
| `is_high_surrogate(u: Int) -> Bool` | whether `0xD800 <= u < 0xDC00`, the first unit of a pair | |
| `is_low_surrogate(u: Int) -> Bool` | whether `0xDC00 <= u < 0xE000`, the second unit of a pair | |
| `decode_rune(hi: Int, lo: Int) -> Int` | the rune a pair encodes, or 0xFFFD when `hi` is not a high surrogate or `lo` not a low one | `utf16.DecodeRune` |
| `encode_rune(r: Int) -> Pair` | the pair that encodes `r`, or `Pair(hi: 0xFFFD, lo: 0xFFFD)` when `r` needs none | `utf16.EncodeRune` |

`byte_index` undoes `unit_count`: at each rune boundary `i`,
`byte_index(s, unit_count(s[..i]))` is `i`.

```rig
use std.utf16

sub main()
  s = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}"
  raw
    print(s.len, utf16.unit_count(s), utf16.unit_count("a\xffb"))
  for u in [0, 1, 2, 3, 8, 20]
    print(u, utf16.byte_index(s, u))
  print(utf16.len(0x41) ?? 0, utf16.len(0x1f600) ?? 0, utf16.len(0xd800) ?? 0)
  p = utf16.encode_rune(0x1f600)
  q = utf16.encode_rune(0x41)
  print(p.hi, p.lo, q.hi, q.lo, utf16.is_surrogate(p.hi))
  print(utf16.is_high_surrogate(p.hi), utf16.is_low_surrogate(p.hi), utf16.is_low_surrogate(p.lo))
  print(utf16.decode_rune(0xd83d, 0xde00), utf16.decode_rune(0xde00, 0xd83d))
```

```output
18 8 3
0 0
1 4
2 4
3 7
8 18
20 18
1 2 0
55357 56832 65533 65533 true
true false true
128512 65533
```

The case `utf16 go` of `test/rig/std-misc.rig.test` runs Go's `unicode/utf16` test tables.

## std.wtf8

WTF-8 text ([the spec](https://simonsapin.github.io/wtf-8/)): UTF-8
that may also hold lone surrogates, U+D800 to U+DFFF, each as its
three bytes, `ED A0 80` to `ED BF BF`, as JavaScript's and Windows's
strings may. A `String` is always UTF-8; text that may not be is a
`wtf8.Wtf8`, as Rust has `Wtf8` beside `String`. A surrogate pair is
never two surrogates in WTF-8 but the rune it encodes, so joining a
text that ends with a lead surrogate (U+D800 to U+DBFF) to one that
starts with a trail (U+DC00 to U+DFFF) makes one 4-byte rune of the
two, and every way a Wtf8 grows does that.

Text and WTF-8 view each other with no copy: UTF-8 is WTF-8, so
`wtf8.view(s)` is a `View` of any `?String`, and a Wtf8 or a View with
no lone surrogate is UTF-8, so its `as_string()` is a `?String` of the
same bytes, in O(1): a Wtf8 counts its lone surrogates and a View
flags them. A Wtf8 keeps its bytes to itself and lets them out only
when they are text, so every String stays UTF-8.

| Name | Meaning |
|---|---|
| `Wtf8()`, `Wtf8.from_utf16(units: []U16) -> Wtf8` | empty, or the text of UTF-16 units, lone surrogates and all |
| `view(s: ?String) -> View` | a View of the text `s`, which views it |
| `is_valid(b: []U8) -> Bool` | whether `b` is well-formed WTF-8: UTF-8, but that a surrogate may stand alone, and never a lead just before a trail |
| `w.append(v: View)`, `w.append_text(s: ?String)` | adds `v` or `s`, joining a lead at the end of `w` and a trail at the start of `v` into one rune |
| `w.append_code_point(c: Int)` | adds `c`: a surrogate as its three bytes (joined to a lead before it), any other value not a rune as U+FFFD |
| `w.append_unit(u: Int)` | adds one UTF-16 unit, as `append_code_point`; a value past 0xFFFF is U+FFFD |
| `w.reserve(n: Int)`, `w.clear()` | room for `n` more bytes; empties it |
| `w.view() -> View`, `w.slice(a: Int, b: Int) -> View` | a View of the whole, or of the bytes from `a` to `b`, which must not fall inside a code point (it panics, "slice of WTF-8 text at byte N, inside a code point") |
| `v.to_wtf8() -> Wtf8` | a Wtf8 of a copy of a View's bytes |
| `x.len() -> Int` | its bytes |
| `x.as_string() -> ?String?` | its text, no copy, or `none` when it holds a lone surrogate |
| `x.to_string() -> String?`, `x.to_string_lossy() -> String` | a copy of its text, or `none`; or of its text with each lone surrogate U+FFFD |
| `x.to_bytes() -> List[U8]` | a copy of its bytes |
| `x.to_utf16() -> List[U16]`, `x.unit_count() -> Int` | its UTF-16 units, a lone surrogate one; how many |
| `x.code_points() -> CodePoints`, `x.code_point_at(i: Int) -> utf8.Decoded` | each code point, a lone surrogate's its own; the one at byte `i` and its length in bytes |

`x` is a `Wtf8` or a `View`. Both are `Eq`, `Ord`, and `Hash` by their
bytes, and a Wtf8 and a View of the same bytes hash alike, so a
`Map[wtf8.View, T]` is found by a View of a slice of other text with no
copy. Both print their text with each lone surrogate escaped,
`\u{d800}`.

```rig
use std.wtf8

sub main()
  w = wtf8.Wtf8()
  !w.append_text("a")
  !w.append_code_point(0xD83D)
  print(w, w.len(), w.as_string() == none, w.to_string_lossy())
  !w.append_unit(0xDE00)
  print(w, w.len(), w.as_string() ?? "none", w.unit_count())
  s = String("héllo")
  v = wtf8.view(?s)
  print(v.slice(1, 3), v.as_string() ?? "none", v == w.view())
```

```output
a\u{d83d} 4 true a�
a😀 5 a😀 3
é héllo false
```

A Wtf8 cannot hold a lead and the trail after it apart; a program that
must needs its own form. docs/design/wtf8.md is the design, and says
when not to use it; `test/rig/std-wtf8.rig.test` holds the spec's cases.

## std.unicode

Properties of one rune, from the Unicode Character Database of the
version in `unicode.version`, 17.0.0. `width(r)` is the columns `r`
takes in a terminal, by the rules of Ghostty's tables: 0 for a control,
a line or paragraph separator, a surrogate, a nonspacing or enclosing
mark, a Hangul vowel or trailing consonant, and a default-ignorable rune
but the soft hyphen; 2 for an East Asian Wide or Fullwidth rune
([UAX #11](https://unicode.org/reports/tr11/)), a regional indicator,
and the two- and three-em dashes; else 1. The identifier classes are of
`unicode.id_version`, 15.1.0, the version of TypeScript's scanner, so a
scanner built on them reads the identifiers tsc reads. They are those of
[UAX #31](https://unicode.org/reports/tr31/): `is_id_start(r)` is
ID_Start (letters, letter numbers, and Other_ID_Start) and
`is_id_continue(r)` is ID_Continue (ID_Start, marks, decimal digits,
connector punctuation, and Other_ID_Continue). They are exactly the
Unicode classes: a language that begins identifiers with `$` or `_` adds
those itself. (Unicode 15.1 put the joiners U+200C and U+200D into
ID_Continue, as Other_ID_Continue.) White space is the White_Space
property of `PropList.txt`, which is Go's `unicode.IsSpace`; it is not
JavaScript's white space, which adds U+FEFF. A value that is not a rune
has no property.

| Name | Meaning |
|---|---|
| `version` | the Unicode version of every property but the identifier classes, `"17.0.0"` |
| `id_version` | the Unicode version of the identifier classes, `"15.1.0"` |
| `width(r: Int) -> Int` | the columns `r` takes in a terminal, 0, 1, or 2; 0 for a value that is not a rune |
| `is_id_start(r: Int) -> Bool`, `is_id_continue(r: Int) -> Bool` | whether `r` may begin an identifier, or continue one |
| `is_space(r: Int) -> Bool` | whether `r` is one of the 25 runes of White_Space |

```rig
use std.unicode

sub main()
  print(unicode.is_id_start(0x61), unicode.is_id_start(0x30), unicode.is_id_continue(0x30))
  print(unicode.is_id_start(0x2118), unicode.is_id_start(0xB7), unicode.is_id_continue(0xB7))
  print(unicode.is_id_start(0x2E2F), unicode.is_id_continue(0x200C), unicode.is_id_start(0x4E00))
  print(unicode.is_space(0x20), unicode.is_space(0x85), unicode.is_space(0x3000), unicode.is_space(0xFEFF))
  print(unicode.width(0x61), unicode.width(0x4E00), unicode.width(0x301), unicode.width(0x1F600), unicode.width(0x200B))
  print(unicode.version, unicode.id_version)
```

```output
true false true
true false true
false true true
true true true false
1 2 0 2 0
17.0.0 15.1.0
```

The tables are generated: `tools/gen-unicode.py` reads the pinned files
of the Unicode Character Database (checking each one's sha256, and
fetching it when absent) and writes `std/unicode_tables.zig`, a
two-level bitmap of about 11 KB with an ASCII fast path, and
`std/width_tables.zig`, a two-level table of a byte a code point,
36 KB, in the shape of the char table, which holds each code point's
char class beside its width so a terminal finds both in one lookup. To
move to a newer Unicode, change the pinned version and hashes, run the
generator, and review the diff of the census tests it also writes. `tools/verify-unicode.py`
compares every code point with the database and with Python's
`unicodedata`, the identifier classes and White_Space both; run both
with `RIG_UCD` naming a directory that holds a directory of each
version's files (the default is `~/.cache/rig-ucd`).

## std.terminal

A terminal emulator as a library, experimental and growing: bytes a
program writes go in through `feed`, and the screen and cursor come out.
It reads and writes nothing itself; a caller owns the pty, the keyboard,
and the drawing. Its behavior is xterm's, as Ghostty implements it: the
cases of `test/rig/std-terminal-ghostty.rig.test` are Ghostty's answers,
recorded by `tools/terminal_ghostty.py`; its design, and how a change
is checked, are in [docs/design/terminal.md](design/terminal.md). So
far it takes printable ASCII, autowrap with a pending wrap, and the C0
controls BS, HT, LF, VT, FF, and CR; escape and control sequences,
parsed by the DEC state machine
(https://vt100.net/emu/dec_ansi_parser), for cursor movement (CUU, CUD,
CUF, CUB, CNL, CPL, CHA, HPA, HPR, VPA, VPR, CUP, HVP), tab stops (HT,
CHT, CBT, HTS, TBC), IND, NEL, RI, DECSC/DECRC, scroll margins (DECSTBM,
SU, SD), erasing (ED, EL, ECH, DECALN, and the selective DECSED and
DECSEL, which with SPA, EPA, and DECSCA leave protected cells as
Ghostty does), inserting and deleting lines and
cells (IL, DL, ICH, DCH), styles (SGR: the flags, underline styles, 16,
256, and RGB colors, and underline colors; an erased cell keeps the
background), the modes IRM, LNM, DECOM, DECAWM, and DECTCEM (and XTSAVE
and XTRESTORE of the private ones), REP, `CSI s` and `CSI u`, RIS, and
character sets (SCS into G0 to G3 of ASCII, British, and DEC Special
Graphics, with SO, SI, SS2, SS3, LS2, and LS3), and the alternate screen
(modes 47, 1047, and 1049, as xterm switches them). `dump` shows the
history, then the screen in use. It answers DA (primary, secondary, tertiary, and DECID),
DSR 5 and 6, DECRQM of every mode Ghostty knows (which SM, RM, DECSET,
DECRST, XTSAVE, and XTRESTORE keep), XTVERSION, and the kitty keyboard
flags (pushed, popped, and set per screen). In the ground state bytes
are UTF-8, read by `utf8.Decoder`, so a rune may be cut between two feeds
and each ill-formed subpart shows as one U+FFFD; in a sequence a byte from
0x80 to 0x9F is a C1 control. Strings (OSC, DCS, SOS, PM, and APC) are
read to their end and ignored. A rune takes the columns `unicode.width`
gives it: a wide one takes a cell and a spacer after it, wraps whole
(leaving a spacer at the end of the row it leaves), and is emptied whole
when a write or an edit cuts it. A cell holds a whole char: a rune of
width 0 joins the char before it, as Ghostty adds it (a variation
selector only after an emoji), and the char's runes move, scroll, and
erase with its cell. A char keeps at most 64 runes after its first, as
Ghostty does, and drops the rest. In mode 2027 runes join as Ghostty clusters them (a
tailored `text.CharBreak`): an emoji ZWJ sequence, a flag, or a Hangul
syllable is one char, and a char's width is its runes' together, so
VS16 or a spacing mark makes it wide and VS15 narrow; a wide char at the
last column wraps whole.

The primary screen keeps a history (scrollback) of up to `scrollback`
rows, as Ghostty does: a row goes into it when it scrolls off the top
of the screen, by a line feed, IND, NEL, a wrap, or SU, while the scroll
region starts at the top row. The row keeps its text, styles, wide
runes, joined runes, and wrap. When the history is full, its oldest row
is dropped for each new one. The alternate screen keeps none. ED 3
(`CSI 3 J`) erases the history; ED 22 (`CSI 22 J`) scrolls the screen,
down to its last row that is not empty, into it; RIS erases it. A
scroll costs the same with history as without: rows are not copied.

A program's output is untrusted input, and what it makes a terminal
hold is bounded by the terminal's size, not by how much was fed. Besides
the cells, the history, and a char's runes, a terminal keeps the styles
its cells use: once the styles it holds pass 4,096 and a quarter of its
cells (history included), it drops those no cell uses, so output that
sets a new color for every rune keeps no more than that, or twice the
styles in use.

| Member | Result |
|---|---|
| `Terminal.new(cols: Int, rows: Int, scrollback: Int = 10000) -> Terminal` | an empty terminal, the cursor at the top left, keeping up to `scrollback` rows of history (0 for none) |
| `!t.feed(bytes: ?String)` | take `bytes` as a program's output, in order |
| `t.replies` | a `String`: the bytes the terminal answers with (DA, DSR and CPR, DECRQM, XTVERSION, the kitty keyboard flags), in order, for the caller to send to the program and then `!t.replies.clear()` |
| `t.history_len() -> Int` | the rows in the history |
| `t.history_row(i: Int) -> String` | row `i` of the history, from 0 (the oldest) to `history_len() - 1`, as `dump` shows its text; empty for any other `i` |
| `t.dump(history: Bool = true) -> String` | a line per row of the history, oldest first, `^` and its text (left out without `history`); a line per row of the screen, `\|` and its text, with trailing blanks dropped and the spacer of each wide rune left out; a line `~ROW FIRST-LAST STYLE` per run of cells with the same style other than the plain one (its flags, then `ul=`, `fg=`, `bg=`, `ulc=`, a color a palette index or `#rrggbb`), the history's rows numbered from -1, the newest, up; a line `reply BYTES` when there are replies (ESC as `\e`, other controls as `\xNN`); then `cursor ROW COL`, with ` wrap` when the next rune wraps first |

```rig
use std.terminal

sub main()
  t = terminal.Terminal.new(8, 3)
  !t.feed("hello,\r\nterminal!")
  print(t.dump())
```

```output
|hello,
|terminal
|!
cursor 2 1
```

```rig
use std.terminal

sub main()
  t = terminal.Terminal.new(8, 2, scrollback: 2)
  !t.feed("one\r\ntwo\r\nthree\r\nfour\r\nfive")
  print(t.history_len(), t.history_row(0), t.history_row(1))
  print(t.dump())
  !t.feed("\x1b[3J")
  print(t.history_len())
```

```output
2 two three
^two
^three
|four
|five
cursor 1 4
0
```

## std.json

A JSON parser (RFC 8259) in safe Rig, written for speed: it validates
the whole document in one pass and builds a tape, a flat list with one
entry for each value in document order. On Apple silicon it runs at 1.9 to 7.0 GB/s on the standard
benchmark files ([docs/history/records/2026-10/json/json-results.md](history/records/2026-10/json/json-results.md)), 3 to 11 times Zig's `std.json`, with
every bounds and overflow check kept in `--release`. Nothing is lazy:
`parse` decodes every escape, checks all UTF-8, and converts every number
before it returns.

| Name | Meaning |
|---|---|
| `json.parse(src: ?String) -> Doc!Error` | the document `src` holds, read whole into a new Doc's tape; fails with the first error |
| `json.Doc() -> Doc` | an empty Doc, for `load` to fill again and again |
| `!doc.load(src: ?String)!Error keeps src` | read all of `src` into `doc`'s tape, reusing its lists, so a load allocates only when a list must grow; fails with the first error, leaving the tape empty |
| `doc.len: Int` | the number of tape entries, a field only std.json writes |
| `doc.kind(i: Int) -> Kind` | the entry at `i`: `null`, `bool`, `int`, `float`, `string`, `array`, `array_end`, `object`, or `object_end` |
| `doc.bool(i: Int) -> Bool`, `doc.int(i: Int) -> Int`, `doc.float(i: Int) -> Float` | the value of a `bool`, `int`, or `float` entry |
| `doc.string(i: Int) -> ?String` | a `string` entry, an object's key included: its decoded UTF-8 bytes |
| `doc.after(i: Int) -> Int` | the index just past the value at `i`, past its closing entry for an array or object, to skip it |

A failure is a member of `json.Error` naming the reason, each with `at`,
the byte offset of the byte that cannot be read, and its `line` and
`column`, from 1, lines ending at `\n` and the column in bytes, counted
only when a read fails:
`empty` (only whitespace), `unexpected`, `eof`, `number`, `range`,
`escape`, `surrogate`, `control`, `utf8`, `trailing`, `depth`, or
`too_large`. It prints as `json.Error.eof(at: 5, line: 1, column: 6)`,
and a `match` takes it apart.

An object's entries are its keys and values, alternating, between its
`object` and `object_end` entries. A string without escapes is a view of
`src`, so a `Doc` keeps `src` read-only while it is in use. An integer literal
that fits an `Int` is an `int`; any other number is the nearest `Float`
(`-0` is a `Float`), and one beyond `Float.max` is a `range` error.
`NaN` and `Infinity` are errors, as are an unpaired surrogate in a `\u`
escape, bytes that are not UTF-8, and nesting deeper than 1024.
Duplicate keys are kept, in order. A parse reads the whole document or
fails; a failed `load` leaves an empty tape. An input over 4 GiB, or a
string longer than 2^27 - 1 bytes, is a `too_large` error (no test
reaches these sizes).

Every reader takes an index `0 <= i < doc.len`, and each value getter
an entry of its own kind: out of range a reader panics, and on another
kind a getter returns an unspecified value or panics.

```rig
use std.json

sub main()
  src = "{\"name\": \"Ada\", \"langs\": [\"en\", \"fr\"], \"born\": 1815, \"pi\": 3.5}"
  doc = json.parse(?src) catch |e|
    print("error", e)
    return
  for i in 0..doc.len
    match doc.kind(i)
      .object => print("{")
      .object_end => print("}")
      .array => print("[")
      .array_end => print("]")
      .string => print("string", doc.string(i))
      .int => print("int", doc.int(i))
      .float => print("float", doc.float(i))
      _ => print("other")
```

```output
{
string name
string Ada
string langs
[
string en
string fr
]
string born
int 1815
string pi
float 3.5
}
```

The error passes on with `!` and is caught as any failure is. A
program that reads many documents makes one Doc and `load`s each into
it, so its lists are reused:

```rig
use std.json

fun count(src: ?String) -> Int!json.Error
  doc = json.parse(src)!
  doc.len

sub main()
  print(count("[1, 2, 3]") catch -1)
  n = count("[1, 2") catch |e|
    print(e)
    match e
      .eof(:at) => print("cut short at byte", at)
      _ => print("not JSON")
    -1
  print(n)
  doc = json.Doc()
  total = 0
  for src in ["[1]", "{\"a\": [true, null]}", "[1,]"]
    !doc.load(src) catch |e|
      print(e)
      continue
    total += doc.len
  print(total)
```

```output
5
json.Error.eof(at: 5, line: 1, column: 6)
cut short at byte 5
-1
json.Error.unexpected(at: 3, line: 1, column: 4)
10
```

`bench/json/check/compare.py` checks it against Python's `json` module on 22,561
inputs, sanitizer-clean (`bench/json/check/README.md`); the design and the
measurements are in [docs/design/json.md](design/json.md) and
[docs/history/records/2026-10/json/json-results.md](history/records/2026-10/json/json-results.md).
