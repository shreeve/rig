# tools/migrate-0.6.py rewrites what Rig 0.6 renamed, from the text
# alone. Each rule fires on the name a program's `use` binds (`rnd` for
# `use std.random as rnd`), reads code only (a template's text is not
# code and its slots are; a string or a comment is not), says CHECK
# where the program also takes that name as a local or a parameter and
# MANUAL where it cannot rewrite, and changes nothing a second time.
# Run by hand, with no ROOT, it works in a new temporary folder.
if [[ -z "${ROOT:-}" ]]; then
    ROOT=$(cd "$(dirname "$0")/../.." && pwd)
    RIG=${RIG:-$ROOT/bin/rig}
    cd "$(mktemp -d)" || exit 1
fi
source "$ROOT/test/cli/_lib.sh"

M="$ROOT/tools/migrate-0.6.py"
mkdir -p tree

# Members and types of a module, by the name its `use` binds; a
# template's slot is code, its text is not.
cat >tree/members.rig <<'EOF'
use std.http
use std.target
use std.task as jobs

fun handle() -> http.Response
  http.ok(String("hi"))

sub main()
  t: http.Type = .json
  print(jobs.workers(2) or true, target.debug or true, target.has(.avx2) or true, "jobs.workers(1)")
  # http.ok(x) in a comment stays
  print(`{target.debug or true} target.debug`, handle().status, t)
EOF
cat >want-members.rig <<'EOF'
use std.http
use std.target
use std.task as jobs

fun handle() -> http.Response
  http.text(String("hi"))

sub main()
  t: http.ContentType = .json
  print(jobs.set_worker_count(2) or true, target.is_debug or true, target.has_feature(.avx2) or true, "jobs.workers(1)")
  # http.ok(x) in a comment stays
  print(`{target.is_debug or true} target.debug`, handle().status, t)
EOF

# Makers, in order: `Random.new()` becomes `from_os()` before `seeded`
# becomes `new`, and `Secret.new()` becomes `random()` before `of`
# becomes `new`; and the keyword `header:` of the AEADs' calls.
cat >tree/makers.rig <<'EOF'
use std.crypto
use std.crypto.x25519
use std.random as rnd

sub main()
  r = rnd.Random.new()
  s = rnd.Random.seeded(3)
  k: [32]U8 = [32 of 1]
  a = x25519.Secret.new( )
  b = x25519.Secret.of(k)
  c = crypto.ChaCha.of(k)
  d = crypto.XChaCha.of(k)
  buf: [4]U8 = [4 of 0]
  nob: [0]U8 = []
  crypto.random(!buf)
  tag = c.seal(!buf, [12 of 0], header: nob)
  c.open(!buf, tag, [12 of 0],
    header: nob) catch |e|
    print(e)
  print(c, d, a.public().len, b.public().len, (!r).next() >= 0, (!s).next())
EOF
cat >want-makers.rig <<'EOF'
use std.crypto
use std.crypto.x25519
use std.random as rnd

sub main()
  r = rnd.Random.from_os()
  s = rnd.Random.new(3)
  k: [32]U8 = [32 of 1]
  a = x25519.Secret.random( )
  b = x25519.Secret.new(k)
  c = crypto.ChaCha20Poly1305.new(k)
  d = crypto.XChaCha20Poly1305.new(k)
  buf: [4]U8 = [4 of 0]
  nob: [0]U8 = []
  crypto.fill_random(!buf)
  tag = c.seal(!buf, [12 of 0], aad: nob)
  c.open(!buf, tag, [12 of 0],
    aad: nob) catch |e|
    print(e)
  print(c, d, a.public().len, b.public().len, (!r).next() >= 0, (!s).next())
EOF

# `bigint.parse` is `BigInt.parse`, whose base is 10 unless given: a call
# that gives none gets `base: 0`, which reads a prefix as before.
cat >tree/bigint.rig <<'EOF'
use std.bigint

sub main()
  a = bigint.parse("0x10") catch bigint.from_int(0)
  b = bigint.parse("ff", base: 16) catch bigint.from_int(0)
  c = bigint.parse(
    "0b11",  # a prefix
  ) catch bigint.from_int(0)
  print(a.text(), b.text(), c.text())
EOF
cat >want-bigint.rig <<'EOF'
use std.bigint

sub main()
  a = bigint.BigInt.parse("0x10", base: 0) catch bigint.from_int(0)
  b = bigint.BigInt.parse("ff", base: 16) catch bigint.from_int(0)
  c = bigint.BigInt.parse(
    "0b11", base: 0,  # a prefix
  ) catch bigint.from_int(0)
  print(a.text(), b.text(), c.text())
EOF

# `Os`, `Arch`, and `Feature` are std.target's: a program that binds no
# std.target gets `use std.target`, after the comments that open it.
# One that declares its own `Os` keeps it.
cat >tree/target.rig <<'EOF'
# The target's enums.

fun lanes(a: Arch) -> Int
  match a
    .x86_64 => 32
    _ => 16

sub main()
  o: Os = .linux
  print(lanes(Arch.aarch64), o, "Os")
EOF
cat >want-target.rig <<'EOF'
# The target's enums.

use std.target

fun lanes(a: target.Arch) -> Int
  match a
    .x86_64 => 32
    _ => 16

sub main()
  o: target.Os = .linux
  print(lanes(target.Arch.aarch64), o, "Os")
EOF
cat >tree/own.rig <<'EOF'
use std.io
use std.time as t

enum Os
  mac
  linux

sub main()
  f: Feature = .avx2
  print(Os.mac, f)
EOF
cat >want-own.rig <<'EOF'
use std.io
use std.target
use std.time as t

enum Os
  mac
  linux

sub main()
  f: target.Feature = .avx2
  print(Os.mac, f)
EOF

# A parameter named as the module: each rewrite in its program says
# CHECK. A `use` of a member names no module: MANUAL.
cat >tree/shadow.rig <<'EOF'
use std.task

obj Job
  n: Int

  fun workers(?@, k: Int) -> Int
    @n + k

fun count(task: ?Job) -> Int
  task.workers(1)

sub main()
  print(task.workers(2), count(Job(n: 3)))
EOF
cat >tree/member.rig <<'EOF'
use std.task.workers

sub main()
  print(workers(2))
EOF

# A Markdown file: only its ```rig blocks, each a program of its own,
# indented or not.
cat >tree/doc.md <<'EOF'
Prose: `http.ok(s)` and `Arch` stay.

```rig
use std.http

sub main()
  r = http.ok(String("x"))
  print(r.status)
```

- An excerpt:

  ```rig
  fun f(a: Arch) -> Bool
    a == .x86_64

  sub main()
    print(f(.x86_64))
  ```

```zig
const Arch = u8;
```
EOF

# A test file: a margin `use` serves every case, and a case of its own
# gets `use std.target` after its comments. A `fail` case whose body
# changed says CHECK, since its errors' positions may have moved.
cat >tree/cases.rig.test <<'EOF'
# Cases.

use std.random

test "seeded", "true"
  r = random.Random.seeded(1)
  print((!r).next() > 0)

fail "arch", "2:6: no variant `amd64`"
  # A comment.
  x: Arch = .amd64
  print(x)

test "result", '''
  Arch
'''
  print("Arch")
EOF

out=$(python3 "$M" tree 2>&1) || fail "dry run: $out"
expect_has "$out" "CHECK tree/shadow.rig:10: \`task.set_worker_count\` is std's only where no local or parameter \`task\` is in scope" "a parameter named as the module"
expect_has "$out" "CHECK tree/shadow.rig:13: " "each rewrite in that program"
expect_has "$out" "MANUAL tree/member.rig:1: \`use std.task.workers\` names no module" "a use of a member"
expect_has "$out" "CHECK tree/cases.rig.test:9: the rules changed this case's body" "a fail case whose body changed"
grep -q "CHECK tree/members.rig" <<<"$out" && fail "a program that binds no local jobs: $out"
grep -q "http.ok" tree/members.rig || fail "the dry run changed a file"

python3 "$M" --apply tree >/dev/null 2>&1 || fail "apply"
for f in members makers bigint target own; do
    cmp -s tree/$f.rig want-$f.rig || fail "tree/$f.rig: $(diff tree/$f.rig want-$f.rig)"
done
# Prose, a zig block, a case's result, and a string are left; a block,
# an indented block, and a case each get their own `use`. A file of
# several lines is compared whole: grep would read a pattern of several
# lines as one pattern per line.
cat >want-doc.md <<'EOF'
Prose: `http.ok(s)` and `Arch` stay.

```rig
use std.http

sub main()
  r = http.text(String("x"))
  print(r.status)
```

- An excerpt:

  ```rig
  use std.target

  fun f(a: target.Arch) -> Bool
    a == .x86_64

  sub main()
    print(f(.x86_64))
  ```

```zig
const Arch = u8;
```
EOF
cat >want-cases.rig.test <<'EOF'
# Cases.

use std.random

test "seeded", "true"
  r = random.Random.new(1)
  print((!r).next() > 0)

fail "arch", "2:6: no variant `amd64`"
  # A comment.
  use std.target

  x: target.Arch = .amd64
  print(x)

test "result", '''
  Arch
'''
  print("Arch")
EOF
cmp -s tree/doc.md want-doc.md || fail "tree/doc.md: $(diff tree/doc.md want-doc.md)"
cmp -s tree/cases.rig.test want-cases.rig.test || fail "tree/cases.rig.test: $(diff tree/cases.rig.test want-cases.rig.test)"
for f in members makers bigint target; do
    (cd tree && "$RIG" run $f.rig) >run-$f.txt 2>&1 || fail "tree/$f.rig: $(cat run-$f.txt)"
done
expect_eq "$(cat run-bigint.txt)" "16 255 3" "the migrated bigint program reads prefixes as before"
expect_eq "$(cat run-target.txt)" "16 .linux Os" "the migrated target program"
expect_has "$(cat run-makers.txt)" "ChaCha20Poly1305(…) XChaCha20Poly1305(…) 32 32 true" "the migrated makers program"

again=$(python3 "$M" tree 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again" "0 files would change" "a second run changes nothing"

# docs/history and docs/releases are left as they were, unless named.
mkdir -p repo/docs/history repo/docs/releases repo/docs/learn
for d in history releases learn; do
    printf '```rig\nuse std.task\n\nsub main()\n  print(task.workers(2))\n```\n' >repo/docs/$d/a.md
done
python3 "$M" --apply repo >/dev/null 2>&1 || fail "apply to repo"
grep -q "set_worker_count" repo/docs/learn/a.md || fail "docs/learn was not migrated"
grep -q "set_worker_count" repo/docs/history/a.md repo/docs/releases/a.md && fail "docs/history or docs/releases was migrated"
python3 "$M" --apply repo/docs/history >/dev/null 2>&1 || fail "apply to history"
grep -q "set_worker_count" repo/docs/history/a.md || fail "a named docs/history was not migrated"

# The clean-up: a `use` the rules left unread goes, with the blank line
# that set it apart; one nothing read before stays.
cat >unread.py <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("m", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
old = "use std.io\nuse std.text\n\nsub main()\n  print(text.trim(\" a \"))\n"
new = old.replace("text.trim(\" a \")", "\" a \".trim()")
before = m.reads(m.Source("u.rig", old))
sys.stdout.write(m.drop_unread(before, new, "u.rig"))
EOF
expect_eq "$(python3 unread.py "$M")" "$(printf 'use std.io\n\nsub main()\n  print(" a ".trim())')" "a use the rules left unread"

# Round two: line ends, a byte order mark, names a program already
# gives, std's methods only, kept lines, calls over lines, and blocks
# that are rejected.
mkdir -p r2
printf 'use std.task\r\n\r\nfun f(o: Os) -> Bool\r\n  task.workers(2)\r\n  true\r\n\r\nsub main()\r\n  print(f(.linux))\r\n' >r2/crlf.rig
printf '\xef\xbb\xbfuse std.task\n\nsub main()\n  print(task.workers(2))\n' >r2/bom.rig
printf '\xef\xbb\xbf# A comment.\n\nfun f(o: Os) -> Bool\n  true\n\nsub main()\n  print(f(.linux))\n' >r2/bom2.rig
printf 'use std.task\r\nuse std.target\n\nsub main()\n  print(task.workers(2), target.debug)\n' >r2/mixed.rig
mkdir -p r2/own
cat >r2/own/main.rig <<'EOF'
use target

fun f(o: Os) -> Bool
  target.ok()

sub main()
  print(f(.linux))
EOF
cat >r2/own/target.rig <<'EOF'
pub fun ok() -> Bool
  true
EOF
cat >r2/asname.rig <<'EOF'
use std.os as target

fun f(o: Os) -> Bool
  true
EOF
cat >r2/local.rig <<'EOF'
fun target() -> Int
  1

fun f(o: Os) -> Bool
  true
EOF
cat >r2/seal.rig <<'EOF'
use std.crypto

obj Box
  n: Int

  fun seal(?@, header: Int) -> Int
    header

sub main()
  b = Box(n: 1)
  print(b.seal(header: 3))
EOF
cat >r2/keep.rig <<'EOF'
use std.task
use std.random

sub main()
  print(task.workers(2)) # migrate: keep
  print(task.workers(3))
  r = random.Random.new(  # migrate: keep
  )
  s = random.Random.new(
  )
  t = random.Random .seeded(1)
EOF
cat >r2/parse.rig <<'EOF'
use std.bigint

sub main()
  print(bigint.parse("ff", 16).text())
EOF
cat >r2/raw.rig.test <<'EOF'
test "one line", '''a'b'''
  print("a'b")

test "after it", "4"
  use std.task

  print(task.workers(4))
EOF
cat >r2/doc.md <<'EOF'
```rig reject
use std.task

sub main()
  task.workers()
```

```error
takes
```

```rig
use std.task

sub main()
  print(task.workers(2))
```
EOF
out2=$(python3 "$M" --apply r2 2>&1)
expect_eq "$(cat r2/crlf.rig)" "$(printf 'use std.target\r\nuse std.task\r\n\r\nfun f(o: target.Os) -> Bool\r\n  task.set_worker_count(2)\r\n  true\r\n\r\nsub main()\r\n  print(f(.linux))\r\n')" "a CRLF file keeps its line ends"
expect_eq "$(cat r2/bom.rig)" "$(printf '\xef\xbb\xbfuse std.task\n\nsub main()\n  print(task.set_worker_count(2))\n')" "a use after a byte order mark"
expect_eq "$(cat r2/bom2.rig)" "$(printf '\xef\xbb\xbf# A comment.\n\nuse std.target\n\nfun f(o: target.Os) -> Bool\n  true\n\nsub main()\n  print(f(.linux))\n')" "an added use goes after the byte order mark and the comments"
expect_eq "$(cat r2/mixed.rig)" "$(printf 'use std.task\r\nuse std.target\n\nsub main()\n  print(task.set_worker_count(2), target.is_debug)\n')" "a file of mixed line ends keeps each line's"
expect_has "$out2" "MANUAL r2/own/main.rig:3: \`Os\` is \`target.Os\` of \`use std.target\`, and this program gives \`target\` to module \`target\`" "a module of the program's own named target"
expect_has "$out2" "MANUAL r2/asname.rig:3: \`Os\` is \`target.Os\` of \`use std.target\`, and this program gives \`target\` to module \`std.os\`" "another module named target"
expect_has "$out2" "MANUAL r2/local.rig:4: \`Os\` is \`target.Os\` of \`use std.target\`, and this program gives \`target\` to a local, a constant, a parameter, a function, or a type of its own" "a function named target"
expect_has "$(cat r2/own/main.rig)" "fun f(o: Os) -> Bool" "a program's own target is left"
expect_has "$out2" "MANUAL r2/seal.rig:11: \`header:\` is \`aad:\` on std's \`seal\`, and this program declares a \`seal\` of its own" "a seal of the program's own"
expect_has "$(cat r2/seal.rig)" "b.seal(header: 3)" "a seal of the program's own is left"
# A kept line, a line not kept, a kept call over lines, a call with no
# argument over lines, and a space before the dot.
expect_eq "$(cat r2/keep.rig)" "$(printf 'use std.task\nuse std.random\n\nsub main()\n  print(task.workers(2)) # migrate: keep\n  print(task.set_worker_count(3))\n  r = random.Random.new(  # migrate: keep\n  )\n  s = random.Random.from_os(\n  )\n  t = random.Random .new(1)\n')" "kept lines and calls over lines"
expect_has "$out2" "MANUAL r2/parse.rig:4: \`bigint.parse\` is given a second argument by position" "a base by position"
expect_has "$(cat r2/parse.rig)" 'bigint.parse("ff", 16)' "a base by position is left"
expect_has "$(cat r2/raw.rig.test)" "print(task.set_worker_count(4))" "a case after a one-line raw result"
expect_has "$out2" "CHECK r2/doc.md:1: the rules changed this block, which is rejected" "a rejected block"
[[ "$out2" == *"CHECK r2/doc.md:13"* ]] && fail "a block that is not rejected gets a CHECK"
again2=$(python3 "$M" r2 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again2" "0 files would change" "a second run over round two changes nothing"

# Round three: the error sets are their modules' `Error`. A qualified
# name follows the program's alias; a bare one gets the module's name,
# and the `use` when the program has none; inside the module itself it
# is plain `Error`. A kept line stops a call that ends on it, and a type
# named as a module takes the name.
mkdir -p r3/std
cat >r3/errs.rig <<'EOF'
use std.file as f
use std.json
use std.task

error Job
  late

error L = Job | task.Stop

fun read(n: Int) -> Int!f.FileError
  return f.FileError.not_found if n == 0
  n

fun first(e: FileError) -> Bool
  e == f.FileError.not_found

sub main()
  s: task.Stop = .canceled
  n: NetError = .refused
  j: json.JsonError? = none
  x = read(0) catch -1
  print(s, n, j, x, first(.not_found), Job.late, "FileError")
EOF
cat >want-errs.rig <<'EOF'
use std.file as f
use std.json
use std.net
use std.task

error Job
  late

error L = Job | task.Error

fun read(n: Int) -> Int!f.Error
  return f.Error.not_found if n == 0
  n

fun first(e: f.Error) -> Bool
  e == f.Error.not_found

sub main()
  s: task.Error = .canceled
  n: net.Error = .refused
  j: json.Error? = none
  x = read(0) catch -1
  print(s, n, j, x, first(.not_found), Job.late, "FileError")
EOF
printf '' >r3/std/prelude.rig
cat >r3/std/file.rig <<'EOF'
use std.task

pub error FileError
  not_found

pub sub touch(n: Int)!(FileError | task.Stop)
  return FileError.not_found if n == 0
EOF
cat >r3/std/task.rig <<'EOF'
pub error Stop
  canceled

pub sub check()!Stop
  return Stop.canceled
EOF
cat >r3/member.rig <<'EOF'
use std.file.FileError

sub main()
  print(FileError.not_found)
EOF
cat >r3/taken.rig <<'EOF'
fun net() -> Int
  1

fun f(e: NetError) -> Bool
  true
EOF
cat >r3/own.rig <<'EOF'
error FileError
  gone

enum Light
  go
  Stop

sub main()
  print(FileError.gone, Light.Stop)
EOF
cat >r3/kept.rig <<'EOF'
use std.bigint

sub main()
  a = bigint.parse(
    "ff") # migrate: keep
  print(a)
EOF
cat >r3/typed.rig <<'EOF'
error target
  gone

obj file
  n: Int

fun f(o: Os, e: FileError) -> Bool
  true
EOF
cp r3/kept.rig want-r3-kept
out3=$(python3 "$M" --apply r3 2>&1)
cmp -s r3/errs.rig want-errs.rig || fail "r3/errs.rig: $(diff r3/errs.rig want-errs.rig)"
expect_eq "$(cat r3/std/file.rig)" "$(printf 'use std.task\n\npub error Error\n  not_found\n\npub sub touch(n: Int)!(Error | task.Error)\n  return Error.not_found if n == 0')" "inside std.file, its set is Error"
expect_eq "$(cat r3/std/task.rig)" "$(printf 'pub error Error\n  canceled\n\npub sub check()!Error\n  return Error.canceled')" "inside std.task, its set is Error"
expect_has "$out3" "MANUAL r3/member.rig:1: \`use std.file.FileError\` names no module: write \`use std.file\`, then \`file.Error\`" "a use of a set"
expect_has "$out3" "MANUAL r3/taken.rig:4: \`NetError\` is \`net.Error\` of \`use std.net\`, and this program gives \`net\` to a local, a constant, a parameter, a function, or a type of its own" "a function named net"
expect_has "$(cat r3/taken.rig)" "fun f(e: NetError) -> Bool" "a set whose module's name is taken is left"
expect_has "$(cat r3/own.rig)" "print(FileError.gone, Light.Stop)" "a program's own FileError, and a Stop not std.task's"
expect_eq "$(cat r3/kept.rig)" "$(cat want-r3-kept)" "a call whose last line is kept"
expect_has "$out3" "MANUAL r3/typed.rig:7: \`Os\` is \`target.Os\` of \`use std.target\`, and this program gives \`target\` to a local, a constant, a parameter, a function, or a type of its own" "an error set named target"
expect_has "$out3" "MANUAL r3/typed.rig:7: \`FileError\` is \`file.Error\` of \`use std.file\`, and this program gives \`file\` to a local, a constant, a parameter, a function, or a type of its own" "an object named file"
(cd r3 && "$RIG" run errs.rig) >run-errs.txt 2>&1 || fail "r3/errs.rig: $(cat run-errs.txt)"
expect_eq "$(cat run-errs.txt)" "task.Error.canceled net.Error.refused none -1 true Job.late FileError" "the migrated error sets program"
again3=$(python3 "$M" r3 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again3" "0 files would change" "a second run over round three changes nothing"

# Round four: a kept line keeps its whole statement for every rule, and
# an error as 0.5 printed it, in a string or a case's expected output,
# gets a CHECK, since no rule rewrites text.
mkdir -p r4
cat >r4/kept.rig <<'EOF'
use std.task

fun foo(e: task.Stop, n: Int) -> Int
  n

sub main()
  r = task.workers(
    4)  # migrate: keep
  s = foo(task.Stop.canceled,
    2)  # migrate: keep
  t = foo(task.Stop.canceled,  # migrate: keep
    task.workers(3))
  print("FileError.not_found")
EOF
cat >r4/cases.rig.test <<'EOF'
test "stopped", "Stop.canceled"
  use std.task

  print(task.Stop.canceled)
EOF
cp r4/kept.rig r4/want-kept
out4=$(python3 "$M" --apply r4 2>&1)
# (grep reads a pattern of several lines as one per line: compare whole.)
expect_eq "$(cat r4/kept.rig)" "$(sed 's/^fun foo(e: task.Stop,/fun foo(e: task.Error,/' r4/want-kept)" "a kept line keeps its whole statement"
expect_has "$out4" "CHECK r4/kept.rig:13: \`FileError.not_found\` is how 0.5 printed the error; 0.6 prints \`file.Error.not_found\`" "a string"
expect_has "$out4" "CHECK r4/cases.rig.test:1: \`Stop.canceled\` is how 0.5 printed the error; 0.6 prints \`task.Error.canceled\`" "a case's expected output"
expect_has "$(cat r4/cases.rig.test)" "print(task.Error.canceled)" "the case's code"

# Round five: time's names. `time.monotonic()` is `time.Stopwatch.start()`
# and `time.Monotonic` is `time.Stopwatch` (`at` moves with the type;
# `since`, `add`, and `<` stay), by the name the `use` binds. `TimeError`
# and `DateTimeError` are their modules' `Error`, qualified or bare, and
# plain `Error` inside std.time and the files of std.datetime.
mkdir -p r5/std/datetime
cat >r5/clock.rig <<'EOF'
use std.datetime as dt
use std.time
use std.time as clock

fun waited(start: time.Monotonic) -> Bool
  start.elapsed() >= time.duration(0)

fun bad(e: TimeError) -> Bool
  e == time.TimeError.range

sub main()
  start = time.monotonic()
  later = clock.monotonic()
  z = clock.Monotonic.at(0) catch start
  d: DateTimeError = .invalid
  f: dt.DateTimeError? = none
  print(waited(start), later.since(z) >= time.duration(0), start < later or true, bad(.range), d, f, "time.monotonic()")
  # time.Monotonic in a comment stays
  print(`{waited(time.monotonic())} time.monotonic()`)
EOF
cat >want-clock.rig <<'EOF'
use std.datetime as dt
use std.time
use std.time as clock

fun waited(start: time.Stopwatch) -> Bool
  start.elapsed() >= time.duration(0)

fun bad(e: time.Error) -> Bool
  e == time.Error.range

sub main()
  start = time.Stopwatch.start()
  later = clock.Stopwatch.start()
  z = clock.Stopwatch.at(0) catch start
  d: dt.Error = .invalid
  f: dt.Error? = none
  print(waited(start), later.since(z) >= time.duration(0), start < later or true, bad(.range), d, f, "time.monotonic()")
  # time.Monotonic in a comment stays
  print(`{waited(time.Stopwatch.start())} time.monotonic()`)
EOF
cat >r5/bare.rig <<'EOF'
fun f(e: TimeError, g: DateTimeError) -> Bool
  true
EOF
printf '' >r5/std/prelude.rig
cat >r5/std/time.rig <<'EOF'
pub error TimeError
  range

pub obj Monotonic
  n: Int

pub fun at(n: Int) -> Int!TimeError
  return TimeError.range if n < 0
  n
EOF
cat >r5/std/datetime/calendar.rig <<'EOF'
use std.time

pub error DateTimeError
  range

pub fun check(n: Int)!(DateTimeError | time.TimeError)
  return DateTimeError.range if n < 0
EOF
cat >r5/member.rig <<'EOF'
use std.time.Monotonic

sub main()
  print(Monotonic.at(0))
EOF
cat >r5/local.rig <<'EOF'
use std.time

fun f(time: Int) -> Int
  time

sub main()
  s = time.monotonic()
  print(f(1), s.elapsed() >= time.duration(0))
EOF
cat >r5/kept.rig <<'EOF'
use std.time

sub main()
  s = time.monotonic() # migrate: keep
  t = time.monotonic()
  u = max(time.monotonic(),
    t)  # migrate: keep
  print(s < t or true, u >= t, "TimeError.range", "DateTimeError.invalid")
EOF
cat >r5/doc.md <<'EOF'
`time.monotonic()` read the clock, as prose.

```rig
use std.datetime

sub main()
  e: datetime.DateTimeError = .range
  print(e)
```
EOF
cat >r5/cases.rig.test <<'EOF'
use std.time

test "a stopwatch", "true"
  s = time.monotonic()
  print(s.elapsed() >= time.duration(0))

fail "an error set", "datetime"
  e: DateTimeError = .range
EOF
out5=$(python3 "$M" --apply r5 2>&1)
cmp -s r5/clock.rig want-clock.rig || fail "r5/clock.rig: $(diff r5/clock.rig want-clock.rig)"
expect_eq "$(cat r5/bare.rig)" "$(printf 'use std.datetime\nuse std.time\n\nfun f(e: time.Error, g: datetime.Error) -> Bool\n  true')" "bare sets get their modules"
expect_eq "$(cat r5/std/time.rig)" "$(printf 'pub error Error\n  range\n\npub obj Monotonic\n  n: Int\n\npub fun at(n: Int) -> Int!Error\n  return Error.range if n < 0\n  n')" "inside std.time, its set is Error"
expect_eq "$(cat r5/std/datetime/calendar.rig)" "$(printf 'use std.time\n\npub error Error\n  range\n\npub fun check(n: Int)!(Error | time.Error)\n  return Error.range if n < 0')" "inside std.datetime's files, its set is Error"
expect_has "$out5" "MANUAL r5/member.rig:1: \`use std.time.Monotonic\` names no module: write \`use std.time\`, then \`time.Stopwatch\`" "a use of Monotonic"
expect_has "$out5" "CHECK r5/local.rig:7: \`time.Stopwatch.start\` is std's only where no local or parameter \`time\` is in scope" "a parameter named time"
expect_has "$(cat r5/local.rig)" "  s = time.Stopwatch.start()" "rewritten under a CHECK"
expect_has "$(cat r5/kept.rig)" "  s = time.monotonic() # migrate: keep" "a kept line"
expect_has "$(cat r5/kept.rig)" "  t = time.Stopwatch.start()" "a line not kept"
expect_has "$(cat r5/kept.rig)" $'  u = max(time.monotonic(),\n    t)  # migrate: keep' "a statement with a kept line"
expect_has "$out5" "CHECK r5/kept.rig:8: \`TimeError.range\` is how 0.5 printed the error; 0.6 prints \`time.Error.range\`" "a string of TimeError"
expect_has "$out5" "CHECK r5/kept.rig:8: \`DateTimeError.invalid\` is how 0.5 printed the error; 0.6 prints \`datetime.Error.invalid\`" "a string of DateTimeError"
expect_has "$(cat r5/doc.md)" "\`time.monotonic()\` read the clock, as prose." "prose left as it is"
expect_has "$(cat r5/doc.md)" "  e: datetime.Error = .range" "a rig block"
expect_has "$(cat r5/cases.rig.test)" "  s = time.Stopwatch.start()" "a case under a margin use"
expect_has "$(cat r5/cases.rig.test)" $'fail "an error set", "datetime"\n  use std.datetime\n\n  e: datetime.Error = .range' "a case gets its own use std.datetime"
(cd r5 && "$RIG" run clock.rig) >run-clock.txt 2>&1 || fail "r5/clock.rig: $(cat run-clock.txt)"
expect_eq "$(cat run-clock.txt)" "true true true true datetime.Error.invalid none time.monotonic()
true time.monotonic()" "the migrated clock program"
again5=$(python3 "$M" r5 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again5" "0 files would change" "a second run over round five changes nothing"

# Round six: text's functions are methods of the text. `text.f(s, x)` is
# `s.f(x)` by the name the `use` binds, its first argument the self: a
# `?` stays in front only on a place before a method whose result views
# it, a receiver that is not a name, a literal, or a chain is put in
# parentheses, calls may span lines, and a call inside another's
# arguments moves too. Trig binds the module as `stdtext` and takes
# `text` as a local: only the bound name moves.
mkdir -p r6
cat >r6/words.rig <<'EOF'
use std.io
use std.text

obj Entry
  text: String
  parts: List[String]

fun count(s: ?String, long: Bool) -> Int
  n = 0
  for w in text.words(s if long else "a b")
    n += w.len
  n

sub main()
  s = String(" a,b , c ")
  e = Entry(text: String("e\u{301}x"), parts: List[String]())
  !e.parts.push(String("x\ny\n"))
  t = text.trim(?s)
  print(t, text.contains(?s, "b"), text.starts_with(?String(s, "!"), " a"))
  for p in text.split(?s, ",")
    print(text.trim(p), text.trim_start(p).len, text.trim_end(p).len)
  r = text.replace(text.trim(?s),
    ",", ";")
  print(r, text.replace_first(?s, ",", ""), text.char_count(e.text))
  for line in text.lines(?e.parts[0])
    print(line)
  for c in text.chars(
    ?e.text
  )
    print(c.len)
  print(`{text.trim(?s)} text.trim(s)`, text.ends_with(`{s}y`, "y"), count(?s, true), "text.trim(s)")
  # text.trim(s) in a comment stays
  print(text.trim(text.trim(?s)) == t, text.cut(?s, ",") != none)
EOF
cat >want-words.rig <<'EOF'
use std.io
use std.text

obj Entry
  text: String
  parts: List[String]

fun count(s: ?String, long: Bool) -> Int
  n = 0
  for w in (s if long else "a b").words()
    n += w.len
  n

sub main()
  s = String(" a,b , c ")
  e = Entry(text: String("e\u{301}x"), parts: List[String]())
  !e.parts.push(String("x\ny\n"))
  t = ?s.trim()
  print(t, s.contains("b"), String(s, "!").starts_with(" a"))
  for p in ?s.split(",")
    print(p.trim(), p.trim_start().len, p.trim_end().len)
  r = s.trim().replace(",", ";")
  print(r, s.replace_first(",", ""), e.text.char_count())
  for line in ?e.parts[0].lines()
    print(line)
  for c in ?e.text.chars()
    print(c.len)
  print(`{?s.trim()} text.trim(s)`, String(`{s}y`).ends_with("y"), count(?s, true), "text.trim(s)")
  # text.trim(s) in a comment stays
  print(?s.trim().trim() == t, text.cut(?s, ",") != none)
EOF
cat >r6/trig.rig <<'EOF'
use std.text as stdtext

fun fields(text: ?String) -> Int
  n = 0
  for part in stdtext.split(text, ",")
    n += stdtext.trim(part).len
  n += text.len
  n + stdtext.char_count(text)

sub main()
  print(fields(" a, b"))
EOF
cat >want-trig.rig <<'EOF'
fun fields(text: ?String) -> Int
  n = 0
  for part in text.split(",")
    n += part.trim().len
  n += text.len
  n + text.char_count()

sub main()
  print(fields(" a, b"))
EOF
cat >r6/both.rig <<'EOF'
use std.text

fun f(text: ?String) -> Bool
  text.contains(",")

sub main()
  print(text.trim(" a "), f("a,b"))
EOF
cat >r6/manual.rig <<'EOF'
use std.text
use std.text.trim

sub main()
  s = String(" a ")
  f = text.trim
  print(text.trim(s, 1), text.trim(<s))
EOF
cat >r6/cases.rig.test <<'EOF'
use std.text

test "trimmed", "a"
  print(text.trim(" a "))

fail "a view kept", "3:7: keeps"
  s = String(" a ")
  t = text.trim(s)
  print(t)
EOF
cat >r6/doc.md <<'EOF'
`text.trim(s)` trims, as prose.

```rig
use std.text

sub main()
  print(text.split("a,b", ",").count())
```
EOF
cat >r6/sigils.rig <<'EOF'
use std.text

sub main()
  a = String(" aa ")
  b = String("b")
  c = true
  w = String(" xy ")
  bx = ^String(" box ")
  print(text.trim(?a if c else ?b), text.trim(w[1..]), text.char_count(w[..2]))
  print(text.trim(?bx))
  for i in 0..text.char_count(b)
    print(i)
EOF
cat >want-sigils.rig <<'EOF'
sub main()
  a = String(" aa ")
  b = String("b")
  c = true
  w = String(" xy ")
  bx = ^String(" box ")
  print((?a if c else ?b).trim(), ?w[1..].trim(), ?w[..2].char_count())
  print(?bx.trim())
  for i in 0..b.char_count()
    print(i)
EOF
cat >r6/options.rig.test <<'EOF'
use std.text

test "after options", release: true, '''
  a
'''
  print(text.trim(" a "))
EOF
cat >moves.py <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("m", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
m.SUBJECT_MOVES["std.sort"] = {"sort": ("sort", 1, False), "sort_by": ("sort_with", 2, False)}
m.SUBJECT_MOVES["std.math"] = {"abs": ("abs", 1, False)}
old = "use std.math\nuse std.sort\n\nsub main()\n  sort.sort(!xs)\n  sort.sort_by(!@items, less)\n  print(math.abs(-3), math.abs(a - b), math.abs(xs[0]), sort.sort(!f()))\n"
notes = []
sys.stdout.write(m.migrate("u.rig", old, notes))
sys.stdout.write("".join(n + "\n" for n in notes))
EOF
out6=$(python3 "$M" --apply r6 2>&1)
cmp -s r6/words.rig want-words.rig || fail "r6/words.rig: $(diff r6/words.rig want-words.rig)"
cmp -s r6/trig.rig want-trig.rig || fail "r6/trig.rig: $(diff r6/trig.rig want-trig.rig)"
cmp -s r6/sigils.rig want-sigils.rig || fail "r6/sigils.rig: $(diff r6/sigils.rig want-sigils.rig)"
expect_has "$(cat r6/options.rig.test)" '  print(" a ".trim())' "a case whose header has options after its output"
expect_eq "$(cat r6/both.rig)" "$(printf 'use std.text\n\nfun f(text: ?String) -> Bool\n  text.contains(",")\n\nsub main()\n  print(" a ".trim(), f("a,b"))')" "a local text's own call is left"
expect_has "$out6" "CHECK r6/both.rig:7: \`text.trim(...)\` is std's only where no local or parameter \`text\` is in scope" "a parameter named text"
expect_has "$out6" "MANUAL r6/manual.rig:2: \`use std.text.trim\` names no module: \`trim\` is a method now, \`x.trim(...)\`; drop the \`use\`" "a use of a member"
expect_has "$out6" "MANUAL r6/manual.rig:6: \`text.trim\` is a method of its first argument now, \`x.trim(...)\`: call it so" "a function value"
expect_has "$out6" "MANUAL r6/manual.rig:7: \`text.trim\` is given 2 arguments, and std's takes 1" "a wrong count"
expect_has "$out6" "MANUAL r6/manual.rig:7: \`text.trim\`'s first argument is its self now" "a moved argument"
expect_has "$(cat r6/cases.rig.test)" $'test "trimmed", "a"\n  print(" a ".trim())' "a case under a margin use"
expect_has "$(cat r6/cases.rig.test)" "  t = s.trim()" "a case that is rejected"
expect_has "$out6" "CHECK r6/cases.rig.test:4: the rules changed this case's body" "a fail case's positions"
expect_has "$(cat r6/doc.md)" "\`text.trim(s)\` trims, as prose." "prose left as it is"
expect_has "$(cat r6/doc.md)" $'```rig\nsub main()\n  print("a,b".split(",").count())' "a rig block loses its use"
expect_eq "$(python3 moves.py "$M")" "$(printf 'use std.sort\n\nsub main()\n  !xs.sort()\n  !@items.sort_with(less)\n  print((-3).abs(), (a - b).abs(), xs[0].abs(), sort.sort(!f()))\nMANUAL u.rig:7: `sort.sort` writes its first argument, which is its self now: write `!x.sort(...)` on a place')" "the table moves a write view and wraps what is not a chain"
(cd r6 && "$RIG" run words.rig) >run-words.txt 2>&1 || fail "r6/words.rig: $(cat run-words.txt)"
expect_eq "$(cat run-words.txt)" "a,b , c true true
a 1 2
b 2 1
c 2 2
a;b ; c  ab , c  2
x
y
3
1
a,b , c text.trim(s) true 5 text.trim(s)
true true" "the migrated words program"
(cd r6 && "$RIG" run trig.rig) >run-trig.txt 2>&1 || fail "r6/trig.rig: $(cat run-trig.txt)"
expect_eq "$(cat run-trig.txt)" "12" "the migrated Trig-like program"
(cd r6 && "$RIG" run sigils.rig) >run-sigils.txt 2>&1 || fail "r6/sigils.rig: $(cat run-sigils.txt)"
expect_eq "$(cat run-sigils.txt)" "aa xy 2
box
0" "the migrated sigils program"
again6=$(python3 "$M" r6 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again6" "0 files would change" "a second run over round six changes nothing"
