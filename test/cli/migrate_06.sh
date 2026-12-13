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
  return f.FileError.not_found(path: String("p")) if n == 0
  n

fun first(e: FileError) -> Bool
  e matches f.FileError.not_found

sub main()
  s: task.Stop = .canceled
  n: NetError = .refused(address: String("a"))
  j: json.JsonError? = none
  x = read(0) catch -1
  print(s, n, j, x, first(.not_found(path: String("p"))), Job.late, "FileError")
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
  return f.Error.not_found(path: String("p")) if n == 0
  n

fun first(e: f.Error) -> Bool
  e matches f.Error.not_found

sub main()
  s: task.Error = .canceled
  n: net.Error = .refused(address: String("a"))
  j: json.Error? = none
  x = read(0) catch -1
  print(s, n, j, x, first(.not_found(path: String("p"))), Job.late, "FileError")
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
# Every name the program gives resolves: what it is told since 0.7 is
# that std makes std's errors, which are open (`error.open_made`), at
# each of its four.
(cd r3 && "$RIG" check errs.rig) >run-errs.txt 2>&1 && fail "r3/errs.rig makes std's errors and checks"
expect_eq "$(grep -c "error: .* is made by std" run-errs.txt)" "4" "the migrated error sets program: $(cat run-errs.txt)"
expect_eq "$(grep -c "error: " run-errs.txt)" "4" "the migrated error sets program, no other error: $(cat run-errs.txt)"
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
  e matches time.TimeError.range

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
  e matches time.Error.range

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

# Round six: datetime's names. `datetime.Instant` is `datetime.Timestamp`,
# `datetime.now()` is `datetime.Timestamp.now()`, and `datetime.today(tz)`
# is `datetime.Date.today(tz)`, by the name the `use` binds. A method
# renamed by a name no other type declares, `z.instant()` ->
# `z.timestamp()`, is rewritten on any receiver, except in a program that
# declares a `fun`, a `sub`, or an enum variant of that name (MANUAL at
# each call), and except where the receiver is a module (a function of
# the program's own module) or there is none (an enum variant, `.instant(3)`).
mkdir -p r6
cat >r6/when.rig <<'EOF'
use std.datetime
use std.datetime as dt

fun stamp(z: datetime.ZonedDateTime) -> datetime.Instant
  z.instant()

sub main()
  i: dt.Instant = datetime.now()
  tz = datetime.TimeZone.utc
  d = dt.today(tz)
  z = i.in_zone(tz)
  read: fun() -> datetime.Instant = dt.now
  low = datetime.Instant.min
  print(stamp(z) == i, z.instant() == i, d.year() >= 2026, read() >= i, low < i, "datetime.now()")
  # datetime.Instant in a comment stays
  print(`{dt.Instant.max > z.instant()} z.instant()`)
EOF
cat >want-when.rig <<'EOF'
use std.datetime
use std.datetime as dt

fun stamp(z: datetime.ZonedDateTime) -> datetime.Timestamp
  z.timestamp()

sub main()
  i: dt.Timestamp = datetime.Timestamp.now()
  tz = datetime.TimeZone.utc
  d = dt.Date.today(tz)
  z = i.in_zone(tz)
  read: fun() -> datetime.Timestamp = dt.Timestamp.now
  low = datetime.Timestamp.min
  print(stamp(z) == i, z.timestamp() == i, d.year() >= 2026, read() >= i, low < i, "datetime.now()")
  # datetime.Instant in a comment stays
  print(`{dt.Timestamp.max > z.timestamp()} z.instant()`)
EOF
cat >r6/own.rig <<'EOF'
use std.datetime

obj Clock
  n: Int

  fun instant(?@) -> Int
    @n

sub main()
  c = Clock(n: 1)
  z = datetime.Instant.min.in_zone(datetime.TimeZone.utc)
  print(c.instant(), z.instant())
EOF
cat >want-own.rig <<'EOF'
use std.datetime

obj Clock
  n: Int

  fun instant(?@) -> Int
    @n

sub main()
  c = Clock(n: 1)
  z = datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)
  print(c.instant(), z.instant())
EOF
cat >r6/variant.rig <<'EOF'
enum Event
  instant(Int)
  later

sub main()
  e: Event = .instant(3)
  f = Event.instant(4)
  print(e, f)
EOF
cp r6/variant.rig want-variant.rig
cat >r6/modcall.rig <<'EOF'
use lib

sub main()
  print(lib.instant(1), lib . instant(2))
EOF
cp r6/modcall.rig want-modcall.rig
cat >r6/member.rig <<'EOF'
use std.datetime.Instant

sub main()
  print(Instant.min)
EOF
cat >r6/local.rig <<'EOF'
use std.datetime

fun f(datetime: Int) -> Int
  datetime

sub main()
  t = datetime.now()
  print(f(1), t)
EOF
cat >r6/kept.rig <<'EOF'
use std.datetime

sub main()
  t = datetime.now()
  z = t.in_zone(datetime.TimeZone.utc)
  a = z.instant() # migrate: keep
  b = z.instant()
  c = max(z.instant(),
    b)  # migrate: keep
  print(a == b, c == b)
EOF
cat >want-kept.rig <<'EOF'
use std.datetime

sub main()
  t = datetime.Timestamp.now()
  z = t.in_zone(datetime.TimeZone.utc)
  a = z.instant() # migrate: keep
  b = z.timestamp()
  c = max(z.instant(),
    b)  # migrate: keep
  print(a == b, c == b)
EOF
cat >r6/doc.md <<'EOF'
`datetime.now()` read the wall clock, and `z.instant()` its instant, as prose.

```rig
use std.datetime

sub main()
  z = datetime.now().in_zone(datetime.TimeZone.utc)
  print(z.instant() == z.instant())
```
EOF
cat >want-doc.md <<'EOF'
`datetime.now()` read the wall clock, and `z.instant()` its instant, as prose.

```rig
use std.datetime

sub main()
  z = datetime.Timestamp.now().in_zone(datetime.TimeZone.utc)
  print(z.timestamp() == z.timestamp())
```
EOF
cat >r6/cases.rig.test <<'EOF'
use std.datetime

test "today", "true"
  tz = datetime.TimeZone.utc
  print(datetime.today(tz) == datetime.now().in_zone(tz).date())

fail "an instant", "2:3: no"
  i: datetime.Instant = datetime.now()
  i.nope()
EOF
cat >want-cases.rig.test <<'EOF'
use std.datetime

test "today", "true"
  tz = datetime.TimeZone.utc
  print(datetime.Date.today(tz) == datetime.Timestamp.now().in_zone(tz).date())

fail "an instant", "2:3: no"
  i: datetime.Timestamp = datetime.Timestamp.now()
  i.nope()
EOF
out6=$(python3 "$M" --apply r6 2>&1)
for f in when own variant modcall kept; do
    cmp -s r6/$f.rig want-$f.rig || fail "r6/$f.rig: $(diff r6/$f.rig want-$f.rig)"
done
cmp -s r6/doc.md want-doc.md || fail "r6/doc.md: $(diff r6/doc.md want-doc.md)"
cmp -s r6/cases.rig.test want-cases.rig.test || fail "r6/cases.rig.test: $(diff r6/cases.rig.test want-cases.rig.test)"
expect_has "$out6" "MANUAL r6/own.rig:12: \`.instant()\` is \`.timestamp()\` on std's types, and this program declares an \`instant\` of its own: rename it where the call is std's" "a program's own instant"
expect_eq "$(grep -c '^MANUAL r6/own.rig:12:' <<<"$out6")" "2" "MANUAL at each call"
expect_has "$out6" "MANUAL r6/member.rig:1: \`use std.datetime.Instant\` names no module: write \`use std.datetime\`, then \`datetime.Timestamp\`" "a use of Instant"
expect_has "$out6" "CHECK r6/local.rig:7: \`datetime.Timestamp.now\` is std's only where no local or parameter \`datetime\` is in scope" "a parameter named datetime"
expect_has "$(cat r6/local.rig)" "  t = datetime.Timestamp.now()" "rewritten under a CHECK"
expect_has "$out6" "CHECK r6/cases.rig.test:7: the rules changed this case's body: check the positions its errors give" "a fail case whose body changed"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r6/variant' <<<"$out6")" "MANUAL r6/variant.rig:7: \`.instant()\` is \`.timestamp()\` on std's types, and this program declares an \`instant\` of its own: rename it where the call is std's" "a variant of its own: MANUAL where a receiver is written, none without"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r6/\(modcall\|when\|doc\|kept\)' <<<"$out6")" "" "no notes on the module's function or the migrated files"
(cd r6 && "$RIG" run when.rig) >run-when.txt 2>&1 || fail "r6/when.rig: $(cat run-when.txt)"
expect_eq "$(cat run-when.txt)" "true true true true true datetime.now()
true z.instant()" "the migrated datetime program"
again6=$(python3 "$M" r6 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again6" "0 files would change" "a second run over round six changes nothing"

# Round seven: rule 6 finds a receiver on the lines before. A line that
# starts with `.instant(`, deeper than a statement that opens no block,
# continues a chain, and inside brackets the token before it decides; a
# keyword is no receiver (`return .instant(3)`), and a variant as a
# function's last line is none. A method of the old name in another
# module of the run is MANUAL at each call; a module the run does not
# hold gets a CHECK at each rewrite. `z.instant` with no call is a
# CHECK. A bare local `instant` declares nothing.
mkdir -p r7
cat >r7/chain.rig <<'EOF'
use std.datetime

fun g(z: datetime.ZonedDateTime) -> Bool
  instant = 3
  print(z.instant() >= datetime.Timestamp.min)
  instant > 2

sub main()
  n = datetime.now()
    .in_zone(datetime.TimeZone.utc)
    .instant()
    .unix()
  z = datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)
  print(n.ns() > 0, g(z), [z
    .instant()][0] == datetime.Timestamp.min)
EOF
cat >want-chain.rig <<'EOF'
use std.datetime

fun g(z: datetime.ZonedDateTime) -> Bool
  instant = 3
  print(z.timestamp() >= datetime.Timestamp.min)
  instant > 2

sub main()
  n = datetime.Timestamp.now()
    .in_zone(datetime.TimeZone.utc)
    .timestamp()
    .unix()
  z = datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)
  print(n.ns() > 0, g(z), [z
    .timestamp()][0] == datetime.Timestamp.min)
EOF
cat >r7/events.rig <<'EOF'
pub enum Event
  instant(n: Int)
  later
EOF
cat >r7/variants.rig <<'EOF'
use events

fun first() -> events.Event
  return .instant(3)

fun second() -> events.Event
  .instant(4)

sub main()
  print(first(), second(), [.instant(5)], f(
    .instant(6)))
EOF
cp r7/variants.rig want-variants.rig
cat >r7/clock.rig <<'EOF'
pub obj Clock
  n: Int

  pub fun instant(?@) -> Int
    @n
EOF
cat >r7/user.rig <<'EOF'
use clock

sub main()
  c = clock.Clock(n: 1)
  print(c.instant())
EOF
cp r7/user.rig want-user.rig
cat >r7/far.rig.test <<'EOF'
use std.datetime
use faraway

test "a zoned time's moment", "true"
  z = datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)
  print(z.instant() == datetime.Timestamp.min)
EOF
cat >r7/value.rig <<'EOF'
use std.datetime

sub main()
  z = datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)
  f = z.instant
  print(f() == datetime.Timestamp.min)
EOF
cp r7/value.rig want-value.rig
out7=$(python3 "$M" --apply r7 2>&1)
for f in chain variants user value; do
    cmp -s r7/$f.rig want-$f.rig || fail "r7/$f.rig: $(diff r7/$f.rig want-$f.rig)"
done
expect_has "$(cat r7/far.rig.test)" "  print(z.timestamp() == datetime.Timestamp.min)" "a call beside a module the run does not hold"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r7/\(chain\|variants\|events\|clock\)' <<<"$out7")" "" "no notes on chains, variants, or a local"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r7/user' <<<"$out7")" "MANUAL r7/user.rig:5: \`.instant()\` is \`.timestamp()\` on std's types, and module \`clock\` (r7/clock.rig) declares an \`instant\` of its own: rename it where the call is std's" "a method of another module of the run"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r7/far' <<<"$out7")" "CHECK r7/far.rig.test:6: \`.timestamp()\` is std's \`.instant()\` renamed; module \`faraway\` is not among the files migrated, and if it declares an \`instant\` of its own, this call may be its" "a module the run does not hold"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r7/value' <<<"$out7")" "CHECK r7/value.rig:5: \`.instant\` with no call is \`.timestamp\` on std's types: write \`.timestamp\` if the value is std's" "a method value"
(cd r7 && "$RIG" run chain.rig) >run-chain.txt 2>&1 || fail "r7/chain.rig: $(cat run-chain.txt)"
expect_eq "$(cat run-chain.txt)" "true
true true true" "the migrated chain program"
again7=$(python3 "$M" r7 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again7" "0 files would change" "a second run over round seven changes nothing"

# Round eight: Rig's lexer says where a line continues the one above
# (`rig tokens`: no indent before its `.`), so a block's first line is a
# variant whatever opens the block (`y: ev.Ev = if c`), and `match` as a
# method's name or in a string, or `defer`, does not hide a chain. A keep
# marker on a chain's first line keeps the chain. A file of a directory
# module sees the other files' declarations with no `use`: MANUAL.
mkdir -p r8/clock
cat >r8/ev.rig <<'EOF'
pub enum Ev
  instant(n: Int)
  later
EOF
cat >r8/variant.rig <<'EOF'
use ev

fun pick(c: Bool) -> ev.Ev
  y: ev.Ev = if c
    .instant(n: 6)
  else
    .later
  y

sub main()
  print(pick(true))
EOF
cp r8/variant.rig want8-variant.rig
cat >r8/chain.rig <<'EOF'
use std.datetime

obj Re
  n: Int

  fun match(?@, s: Int) -> datetime.ZonedDateTime
    datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)

fun same(s: ?String, z: datetime.ZonedDateTime) -> datetime.ZonedDateTime
  z

sub main()
  re = Re(n: 1)
  z = re.match(1)
  t = re.match(1)
    .instant()
  q = z # migrate: keep
    .instant()
  v = same("match", z)
    .instant()
  defer z
    .instant()
  print(t, q, v)
EOF
cat >want8-chain.rig <<'EOF'
use std.datetime

obj Re
  n: Int

  fun match(?@, s: Int) -> datetime.ZonedDateTime
    datetime.Timestamp.min.in_zone(datetime.TimeZone.utc)

fun same(s: ?String, z: datetime.ZonedDateTime) -> datetime.ZonedDateTime
  z

sub main()
  re = Re(n: 1)
  z = re.match(1)
  t = re.match(1)
    .timestamp()
  q = z # migrate: keep
    .instant()
  v = same("match", z)
    .timestamp()
  defer z
    .timestamp()
  print(t, q, v)
EOF
cat >r8/clock/a.rig <<'EOF'
pub obj Clock
  n: Int

  pub fun instant(?@) -> Int
    @n
EOF
cat >r8/clock/b.rig <<'EOF'
pub fun twice(c: Clock) -> Int
  c.instant() * 2
EOF
cat >r8/clock/b_test.rig <<'EOF'
test "one"
  Clock(n: 1).instant() == 1
EOF
cp r8/clock/b.rig want8-b.rig
cp r8/clock/b_test.rig want8-b_test.rig
out8=$(python3 "$M" --apply r8 2>&1)
cmp -s r8/variant.rig want8-variant.rig || fail "r8/variant.rig: $(diff r8/variant.rig want8-variant.rig)"
cmp -s r8/chain.rig want8-chain.rig || fail "r8/chain.rig: $(diff r8/chain.rig want8-chain.rig)"
cmp -s r8/clock/b.rig want8-b.rig || fail "r8/clock/b.rig: $(diff r8/clock/b.rig want8-b.rig)"
cmp -s r8/clock/b_test.rig want8-b_test.rig || fail "r8/clock/b_test.rig: $(diff r8/clock/b_test.rig want8-b_test.rig)"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r8/\(variant\|chain\|ev\)' <<<"$out8")" "" "no notes on a block's variant or the chains"
expect_eq "$(grep '^\(MANUAL\|CHECK\) r8/clock' <<<"$out8")" "MANUAL r8/clock/b.rig:2: \`.instant()\` is \`.timestamp()\` on std's types, and this file's directory module (r8/clock/a.rig) declares an \`instant\` of its own: rename it where the call is std's
MANUAL r8/clock/b_test.rig:2: \`.instant()\` is \`.timestamp()\` on std's types, and this file's directory module (r8/clock/a.rig) declares an \`instant\` of its own: rename it where the call is std's" "the other files of a directory module"
(cd r8 && "$RIG" run variant.rig) >run-variant.txt 2>&1 || fail "r8/variant.rig: $(cat run-variant.txt)"
expect_eq "$(cat run-variant.txt)" ".instant(n: 6)" "the variant program"
again8=$(python3 "$M" r8 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again8" "0 files would change" "a second run over round eight changes nothing"

# Round nine: text's functions are methods of the text. `text.f(s, x)` is
# `s.f(x)` by the name the `use` binds, its first argument the self: a
# `?` stays in front only on a place before a method whose result views
# it, a receiver that is not a name, a literal, or a chain is put in
# parentheses, calls may span lines, and a call inside another's
# arguments moves too. Trig binds the module as `stdtext` and takes
# `text` as a local: only the bound name moves.
mkdir -p r9
cat >r9/words.rig <<'EOF'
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
cat >r9/trig.rig <<'EOF'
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
cat >r9/both.rig <<'EOF'
use std.text

fun f(text: ?String) -> Bool
  text.contains(",")

sub main()
  print(text.trim(" a "), f("a,b"))
EOF
cat >r9/manual.rig <<'EOF'
use std.text
use std.text.trim

sub main()
  s = String(" a ")
  f = text.trim
  print(text.trim(s, 1), text.trim(<s))
EOF
cat >r9/cases.rig.test <<'EOF'
use std.text

test "trimmed", "a"
  print(text.trim(" a "))

fail "a view kept", "3:7: keeps"
  s = String(" a ")
  t = text.trim(s)
  print(t)
EOF
cat >r9/doc.md <<'EOF'
`text.trim(s)` trims, as prose.

```rig
use std.text

sub main()
  print(text.split("a,b", ",").count())
```
EOF
cat >r9/sigils.rig <<'EOF'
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
cat >r9/chains.rig <<'EOF'
use std.text

obj R
  name: String

  fun get(?@) -> ?String
    ?@name

fun mk() -> String
  String(" abc ")

fun at(r: ?R) -> ?R
  r

sub main()
  r = R(name: String(" x y "))
  t = text.trim(?at(?r).name)
  print(t, text.trim(mk()[1..]), text.trim(?mk()[1..]), text.contains(?r.get(), "x"))
  for p in text.split(?r.get(), " ")
    print(p)
EOF
cat >want-chains.rig <<'EOF'
obj R
  name: String

  fun get(?@) -> ?String
    ?@name

fun mk() -> String
  String(" abc ")

fun at(r: ?R) -> ?R
  r

sub main()
  r = R(name: String(" x y "))
  t = ?at(?r).name.trim()
  print(t, (?mk()[1..]).trim(), (?mk()[1..]).trim(), r.get().contains("x"))
  for p in ?r.get().split(" ")
    print(p)
EOF
cat >r9/options.rig.test <<'EOF'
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
out9=$(python3 "$M" --apply r9 2>&1)
cmp -s r9/words.rig want-words.rig || fail "r9/words.rig: $(diff r9/words.rig want-words.rig)"
cmp -s r9/trig.rig want-trig.rig || fail "r9/trig.rig: $(diff r9/trig.rig want-trig.rig)"
cmp -s r9/sigils.rig want-sigils.rig || fail "r9/sigils.rig: $(diff r9/sigils.rig want-sigils.rig)"
cmp -s r9/chains.rig want-chains.rig || fail "r9/chains.rig: $(diff r9/chains.rig want-chains.rig)"
expect_has "$out9" "CHECK r9/chains.rig:17: \`?at(?r).name.trim(...)\` keeps the \`?\` of a view of what the call gives: drop it if the call's result is a temporary" "a chain from a call keeps its ?"
expect_has "$(cat r9/options.rig.test)" '  print(" a ".trim())' "a case whose header has options after its output"
expect_eq "$(cat r9/both.rig)" "$(printf 'use std.text\n\nfun f(text: ?String) -> Bool\n  text.contains(",")\n\nsub main()\n  print(" a ".trim(), f("a,b"))')" "a local text's own call is left"
expect_has "$out9" "CHECK r9/both.rig:7: \`text.trim(...)\` is std's only where no local or parameter \`text\` is in scope" "a parameter named text"
expect_has "$out9" "MANUAL r9/manual.rig:2: \`use std.text.trim\` names no module: \`trim\` is a method now, \`x.trim(...)\`; drop the \`use\`" "a use of a member"
expect_has "$out9" "MANUAL r9/manual.rig:6: \`text.trim\` is a method of its first argument now, \`x.trim(...)\`: call it so" "a function value"
expect_has "$out9" "MANUAL r9/manual.rig:7: \`text.trim\` is given 2 arguments, and std's takes 1" "a wrong count"
expect_has "$out9" "MANUAL r9/manual.rig:7: \`text.trim\`'s first argument is its self now" "a moved argument"
expect_has "$(cat r9/cases.rig.test)" $'test "trimmed", "a"\n  print(" a ".trim())' "a case under a margin use"
expect_has "$(cat r9/cases.rig.test)" "  t = s.trim()" "a case that is rejected"
expect_has "$out9" "CHECK r9/cases.rig.test:4: the rules changed this case's body" "a fail case's positions"
expect_has "$(cat r9/doc.md)" "\`text.trim(s)\` trims, as prose." "prose left as it is"
expect_has "$(cat r9/doc.md)" $'```rig\nsub main()\n  print("a,b".split(",").count())' "a rig block loses its use"
expect_eq "$(python3 moves.py "$M")" "$(printf 'use std.sort\n\nsub main()\n  !xs.sort()\n  !@items.sort_with(less)\n  print((-3).abs(), (a - b).abs(), xs[0].abs(), sort.sort(!f()))\nMANUAL u.rig:7: `sort.sort` writes its first argument, which is its self now: write `!x.sort(...)` on a place')" "the table moves a write view and wraps what is not a chain"
(cd r9 && "$RIG" run words.rig) >run-words.txt 2>&1 || fail "r9/words.rig: $(cat run-words.txt)"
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
(cd r9 && "$RIG" run trig.rig) >run-trig.txt 2>&1 || fail "r9/trig.rig: $(cat run-trig.txt)"
expect_eq "$(cat run-trig.txt)" "12" "the migrated Trig-like program"
(cd r9 && "$RIG" run sigils.rig) >run-sigils.txt 2>&1 || fail "r9/sigils.rig: $(cat run-sigils.txt)"
expect_eq "$(cat run-sigils.txt)" "aa xy 2
box
0" "the migrated sigils program"
(cd r9 && "$RIG" run chains.rig) >run-chains.txt 2>&1 || fail "r9/chains.rig: $(cat run-chains.txt)"
expect_eq "$(cat run-chains.txt)" "x y abc abc true

x
y" "the migrated chains program"
again9=$(python3 "$M" r9 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again9" "0 files would change" "a second run over round nine changes nothing"

# Round ten: text's other functions and two of utf8's are methods. A
# search is `index_of` and `last_index_of`; the case copies are
# `ascii_upper` and `ascii_lower`, of the text and of a byte, whose
# classes are `is_ascii_digit`, `is_ascii_alpha`, and `is_ascii_space`;
# `text.join(parts, sep)` is `parts.join(sep)`; `utf8.push_rune(!s, r)` is
# `!s.append_rune(r)`, and `utf8.runes(s)` is `s.runes()`. A literal is
# not a byte, so a byte's literal self is made one, `U8(55)`. A `use`
# nothing reads any longer goes, an alias's too; one still read stays.
mkdir -p r10
cat >r10/names.rig <<'EOF'
use std.text
use std.utf8

sub put(out: !String, r: Int)
  utf8.push_rune(!out, r)

sub main()
  s = String("Hello, World")
  v: ?String = "a1 b"
  parts = List[String]()
  !parts.push(String("x"))
  !parts.push(String("y"))
  print(text.find(?s, "o"), text.find_last(s, "o") ?? -1, text.find(`{s}!`, "!"))
  print(text.upper_case(s), text.lower_case(?s[7..]), text.join(?parts, "+"), text.join(["a", "b"], ""))
  print(text.is_digit(v[1]), text.is_alpha(v[0]), text.is_space(' '), text.to_upper('q'), text.to_lower(65), text.to_upper(text.to_lower(81)))
  out = String()
  put(!out, 0x263A)
  utf8.push_rune(!out, 0xE9)
  for r in utf8.runes(?out)
    print(r, utf8.size(r) ?? 0)
  print(text.cut(?s, ",") != none)
EOF
cat >want-names.rig <<'EOF'
use std.text
use std.utf8

sub put(out: !String, r: Int)
  !out.append_rune(r)

sub main()
  s = String("Hello, World")
  v: ?String = "a1 b"
  parts = List[String]()
  !parts.push(String("x"))
  !parts.push(String("y"))
  print(s.index_of("o"), s.last_index_of("o") ?? -1, String(`{s}!`).index_of("!"))
  print(s.ascii_upper(), ?s[7..].ascii_lower(), parts.join("+"), ["a", "b"].join(""))
  print(v[1].is_ascii_digit(), v[0].is_ascii_alpha(), U8(' ').is_ascii_space(), U8('q').ascii_upper(), U8(65).ascii_lower(), U8(81).ascii_lower().ascii_upper())
  out = String()
  put(!out, 0x263A)
  !out.append_rune(0xE9)
  for r in ?out.runes()
    print(r, utf8.len(r) ?? 0)
  print(text.cut(?s, ",") != none)
EOF
cat >r10/drop.rig <<'EOF'
use std.text
use std.utf8 as u

sub main()
  b = String()
  u.push_rune(!b, 97)
  print(text.upper_case(b), text.is_digit('7'))
EOF
cat >want-drop.rig <<'EOF'
sub main()
  b = String()
  !b.append_rune(97)
  print(b.ascii_upper(), U8('7').is_ascii_digit())
EOF
cat >r10/manual.rig <<'EOF'
use std.text
use std.utf8

fun mk() -> String
  String("x")

sub main()
  f = text.join
  utf8.push_rune(!mk(), 97)
  print(text.find("ab"))
EOF
out10=$(python3 "$M" --apply r10 2>&1)
cmp -s r10/names.rig want-names.rig || fail "r10/names.rig: $(diff r10/names.rig want-names.rig)"
cmp -s r10/drop.rig want-drop.rig || fail "r10/drop.rig: $(diff r10/drop.rig want-drop.rig)"
expect_has "$out10" "MANUAL r10/manual.rig:8: \`text.join\` is a method of its first argument now, \`x.join(...)\`: call it so" "a function value"
expect_has "$out10" "MANUAL r10/manual.rig:9: \`utf8.push_rune\` writes its first argument, which is its self now: write \`!x.append_rune(...)\` on a place" "a write view of a temporary"
expect_has "$out10" "MANUAL r10/manual.rig:10: \`text.find\` is given 1 argument, and std's takes 2: write \`x.index_of(...)\`" "a wrong count"
(cd r10 && "$RIG" run names.rig) >run-names.txt 2>&1 || fail "r10/names.rig: $(cat run-names.txt)"
expect_eq "$(cat run-names.txt)" "4 8 12
HELLO, WORLD world x+y ab
true true true 81 97 81
9786 3
233 2
true" "the migrated names program"
(cd r10 && "$RIG" run drop.rig) >run-drop.txt 2>&1 || fail "r10/drop.rig: $(cat run-drop.txt)"
expect_eq "$(cat run-drop.txt)" "A true" "the migrated drop program"
again10=$(python3 "$M" r10 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again10" "0 files would change" "a second run over round ten changes nothing"

# Round eleven: a List's functions are its methods. `slices.contains(xs,
# x)` and `index_of` read their self, `slices.reverse(!xs)` and the sorts
# write it: `sort.sort(!xs)` is `!xs.sort()`, `sort.sort_by(!xs, less)`
# is `!xs.sort_with(less)`, and `sort.sort_by_key(!xs, key)` is
# `!xs.sort_by(key)`, each call rewritten once. `swap_remove` and
# `put_new` are renamed on any receiver, except in a program that
# declares one of its own (MANUAL). A `use std.sort` still read stays;
# `use std.slices` and an unread `use std.sort` go.
mkdir -p r11
cat >r11/lists.rig <<'EOF'
use std.shared
use std.slices
use std.sort

obj P
  k: Int
  id: Int

obj Bag
  items: List[Int]

fun mk() -> List[Int]
  List[Int]([4, 5])

sub main()
  a = [3, 1, 2]
  xs = List[Int]([9, 7, 8, 1])
  v: List[?String] = List()
  !v.push("b")
  !v.push("a")
  slices.reverse(!a)
  print(a, slices.contains(?a, 3), slices.index_of(a, 9), slices.index_of(?v[..], "a"), slices.contains(mk(), 5))
  sort.sort(!xs[1..])
  print(xs, sort.lower_bound(?xs[1..], 8))
  sort.sort(!xs)
  ps = List[P]()
  for i in 0..4
    !ps.push(P(k: i % 2, id: i))
  sort.sort_by(!ps, |x, y|
    x.k > y.k
  )
  print(ps[0].id, ps[1].id)
  sort.sort_by_key(!ps, |p| p.id)
  b = Bag(items: List[Int]([2, 1]))
  sort.sort(!b.items)
  print(ps[3].id, b.items, (!xs).swap_remove(0), xs, "sort.sort(!xs)")
  # sort.sort(!xs) in a comment stays
  m = Map[Int, Int]()
  _ = (!m).put_new(1, 2)
  s = shared.Map[Int, Int].new()
  print((!m).put_new(1, 3), (!s).put_new(1, 2), m.get(1) ?? 0)
EOF
cat >want-lists.rig <<'EOF'
use std.shared
use std.sort

obj P
  k: Int
  id: Int

obj Bag
  items: List[Int]

fun mk() -> List[Int]
  List[Int]([4, 5])

sub main()
  a = [3, 1, 2]
  xs = List[Int]([9, 7, 8, 1])
  v: List[?String] = List()
  !v.push("b")
  !v.push("a")
  !a.reverse()
  print(a, a.contains(3), a.index_of(9), ?v[..].index_of("a"), mk().contains(5))
  !xs[1..].sort()
  print(xs, sort.lower_bound(?xs[1..], 8))
  !xs.sort()
  ps = List[P]()
  for i in 0..4
    !ps.push(P(k: i % 2, id: i))
  !ps.sort_with(|x, y|
    x.k > y.k
  )
  print(ps[0].id, ps[1].id)
  !ps.sort_by(|p| p.id)
  b = Bag(items: List[Int]([2, 1]))
  !b.items.sort()
  print(ps[3].id, b.items, (!xs).swap_remove_at(0), xs, "sort.sort(!xs)")
  # sort.sort(!xs) in a comment stays
  m = Map[Int, Int]()
  _ = (!m).put_if_absent(1, 2)
  s = shared.Map[Int, Int].new()
  print((!m).put_if_absent(1, 3), (!s).put_if_absent(1, 2), m.get(1) ?? 0)
EOF
cat >r11/drop.rig <<'EOF'
use std.slices
use std.sort as so

sub main()
  xs = [2, 1]
  so.sort(!xs)
  print(xs, slices.contains(?xs, 2))
EOF
cat >want-drop11.rig <<'EOF'
sub main()
  xs = [2, 1]
  !xs.sort()
  print(xs, xs.contains(2))
EOF
cat >r11/manual.rig <<'EOF'
use std.sort

obj Pool
  n: Int

  fun put_new(!@, k: Int, v: Int) -> Bool
    @n += k + v
    true

fun mk() -> List[Int]
  List[Int]()

sub main()
  f = sort.sort
  sort.sort(!mk())
  p = Pool(n: 0)
  m = Map[Int, Int]()
  print((!p).put_new(1, 2), (!m).put_new(1, 2))
EOF
out11=$(python3 "$M" --apply r11 2>&1)
cmp -s r11/lists.rig want-lists.rig || fail "r11/lists.rig: $(diff r11/lists.rig want-lists.rig)"
cmp -s r11/drop.rig want-drop11.rig || fail "r11/drop.rig: $(diff r11/drop.rig want-drop11.rig)"
expect_has "$out11" "MANUAL r11/manual.rig:14: \`sort.sort\` is a method of its first argument now, \`x.sort(...)\`: call it so" "a function value"
expect_has "$out11" "MANUAL r11/manual.rig:15: \`sort.sort\` writes its first argument, which is its self now: write \`!x.sort(...)\` on a place" "a write view of a temporary"
expect_has "$out11" "MANUAL r11/manual.rig:18: \`.put_new()\` is \`.put_if_absent()\` on std's types, and this program declares a \`put_new\` of its own" "an own put_new"
expect_eq "$(grep -c "MANUAL r11/manual.rig:18:" <<<"$out11")" "2" "both calls on the line of an own put_new"
(cd r11 && "$RIG" run lists.rig) >run-lists.txt 2>&1 || fail "r11/lists.rig: $(cat run-lists.txt)"
expect_eq "$(cat run-lists.txt)" "[2, 1, 3] true none 1 true
[9, 1, 7, 8] 2
1 3
3 [1, 2] 1 [9, 7, 8] sort.sort(!xs)
false true 2" "the migrated lists program"
(cd r11 && "$RIG" run drop.rig) >run-drop11.txt 2>&1 || fail "r11/drop.rig: $(cat run-drop11.txt)"
expect_eq "$(cat run-drop11.txt)" "[1, 2] true" "the migrated drop program"
again11=$(python3 "$M" r11 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again11" "0 files would change" "a second run over round eleven changes nothing"

# Round twelve: a method of a program's own type written out,
# `fun Pool.put_new(` or `sub Pool.swap_remove(`, is a declaration of
# that name as an indented one is: it is left as it is, and each call of
# the name is MANUAL, in the program and in a program of the run that
# uses its module (rule 6; PR 4's `instant` too).
mkdir -p r12/pool
cat >r12/own.rig <<'EOF'
obj Pool
  n: Int

fun Pool.put_new(!@, k: Int, v: Int) -> Bool
  @n += k + v
  true

fun Pool.swap_remove(!@, i: Int) -> Int
  @n - i

fun Pool.instant(?@) -> Int
  @n

sub main()
  p = Pool(n: 1)
  a = (!p).put_new(1, 2)
  b = (!p).swap_remove(1)
  print(a, b, p.instant())
EOF
cp r12/own.rig want-own12.rig
cat >r12/pool/pool.rig <<'EOF'
pub obj Bin
  n: Int

pub fun Bin.put_new(!@, k: Int, v: Int) -> Bool
  true
EOF
cp r12/pool/pool.rig want-pool12.rig
cat >r12/user.rig <<'EOF'
use pool

sub main()
  b = pool.Bin(n: 0)
  print((!b).put_new(1, 2))
EOF
cp r12/user.rig want-user12.rig
out12=$(python3 "$M" --apply r12 2>&1)
cmp -s r12/own.rig want-own12.rig || fail "r12/own.rig: $(diff r12/own.rig want-own12.rig)"
cmp -s r12/pool/pool.rig want-pool12.rig || fail "r12/pool/pool.rig: $(diff r12/pool/pool.rig want-pool12.rig)"
cmp -s r12/user.rig want-user12.rig || fail "r12/user.rig: $(diff r12/user.rig want-user12.rig)"
expect_has "$out12" "MANUAL r12/own.rig:16: \`.put_new()\` is \`.put_if_absent()\` on std's types, and this program declares a \`put_new\` of its own" "an own put_new written out"
expect_has "$out12" "MANUAL r12/own.rig:17: \`.swap_remove()\` is \`.swap_remove_at()\` on std's types, and this program declares a \`swap_remove\` of its own" "an own swap_remove written out"
expect_has "$out12" "MANUAL r12/own.rig:18: \`.instant()\`" "an own instant written out"
expect_has "$out12" "MANUAL r12/user.rig:5: \`.put_new()\` is \`.put_if_absent()\` on std's types, and module \`pool\`" "a module of the run that declares put_new written out"
expect_eq "$(grep -c "r12/own.rig:\(4\|8\|11\):" <<<"$out12")" "0" "no note at a declaration"
(cd r12 && "$RIG" run own.rig) >run-own12.txt 2>&1 || fail "r12/own.rig: $(cat run-own12.txt)"
expect_eq "$(cat run-own12.txt)" "true 3 4" "the own program runs as written"

# Round thirteen: number and rune names. `math.abs(x)` is `x.abs()`, and
# `math.floor(x)`, `ceil`, and `trunc` are a float's methods, a
# receiver that is not a name, a literal, or a chain put in parentheses
# (`(a - b).abs()`, `(-x).abs()`, `(-3).abs()`) and an integer literal
# made a Float (`Float(3).floor()`); `.to_bits()` is `.bits()` on any
# receiver, MANUAL in a program that declares its own; the members of
# std.math, std.utf8, std.utf16, and std.unicode are renamed, through an
# alias too, and `utf8.RUNE_SELF` is the literal `0x80`. A `use std.math`
# still read stays; one nothing reads goes.
mkdir -p r13
cat >r13/nums.rig <<'EOF'
use std.math
use std.unicode
use std.utf16 as u16
use std.utf8

fun f(x: Float) -> Float
  x * 2.0

sub main()
  x = -2.5
  a = 3
  b = 5
  xs = [-4, 2]
  print(math.abs(a - b), math.abs(-x), math.abs(-3), math.abs(x), math.abs(xs[0]), math.abs(f(x)), -math.abs(x))
  print(math.floor(x), math.ceil(2.5), math.trunc(-3), math.floor(3), math.floor(x * 2.0), math.abs(I8(-3)))
  print(math.floor(
    x), math.gcd(4, 6))
  print(math.PI > 3.14, math.E < 2.72, math.ln(1.0))
  print(x.to_bits(), f(x).to_bits(), (x + 1.0).to_bits(), "math.abs(x)")
  # math.abs(x) in a comment stays
  s = "a\u{e9}"
  d = utf8.rune_after(s, 1)
  print(d.rune, d.size, utf8.size(0xE9), u16.size(0x1F600), utf8.REPLACEMENT, a < utf8.RUNE_SELF)
  p = u16.pair_from_rune(0x1F600)
  print(u16.rune_from_pair(p.hi, p.lo), unicode.VERSION, unicode.ID_VERSION)
EOF
cat >want-nums.rig <<'EOF'
use std.math
use std.unicode
use std.utf16 as u16
use std.utf8

fun f(x: Float) -> Float
  x * 2.0

sub main()
  x = -2.5
  a = 3
  b = 5
  xs = [-4, 2]
  print((a - b).abs(), (-x).abs(), (-3).abs(), x.abs(), xs[0].abs(), f(x).abs(), -x.abs())
  print(x.floor(), 2.5.ceil(), Float(-3).trunc(), Float(3).floor(), (x * 2.0).floor(), I8(-3).abs())
  print(x.floor(), math.gcd(4, 6))
  print(math.pi > 3.14, math.e < 2.72, math.log(1.0))
  print(x.bits(), f(x).bits(), (x + 1.0).bits(), "math.abs(x)")
  # math.abs(x) in a comment stays
  s = "a\u{e9}"
  d = utf8.rune_at(s, 1)
  print(d.rune, d.size, utf8.len(0xE9), u16.len(0x1F600), utf8.replacement, a < 0x80)
  p = u16.encode_rune(0x1F600)
  print(u16.decode_rune(p.hi, p.lo), unicode.version, unicode.id_version)
EOF
cat >r13/keep.rig <<'EOF'
use std.math

sub main()
  x = 1.5
  print(math.PI > 3.14, math.E < 2.72, math.ln(1.0), math.abs(x))  # migrate: keep
EOF
cp r13/keep.rig want-keep13.rig
cat >r13/drop.rig <<'EOF'
use std.math as m

sub main()
  x = 2.5
  print(m.abs(-x), m.floor(x))
EOF
cat >want-drop13.rig <<'EOF'
sub main()
  x = 2.5
  print((-x).abs(), x.floor())
EOF
cat >r13/manual.rig <<'EOF'
use std.math
use std.utf8.RUNE_SELF

obj Cell
  v: Float

  fun to_bits(?@) -> Int
    1

sub main()
  g = math.abs
  c = Cell(v: 1.5)
  print(c.to_bits(), c.v.to_bits())
EOF
cp r13/manual.rig want-manual13.rig
cat >r13/check.rig <<'EOF'
use std.utf8

fun f(utf8: Int) -> Int
  utf8 + 1

sub main()
  print(f(1) < utf8.RUNE_SELF)
EOF
out13=$(python3 "$M" --apply r13 2>&1)
cmp -s r13/nums.rig want-nums.rig || fail "r13/nums.rig: $(diff r13/nums.rig want-nums.rig)"
cmp -s r13/drop.rig want-drop13.rig || fail "r13/drop.rig: $(diff r13/drop.rig want-drop13.rig)"
cmp -s r13/keep.rig want-keep13.rig || fail "r13/keep.rig: $(diff r13/keep.rig want-keep13.rig)"
cmp -s r13/manual.rig want-manual13.rig || fail "r13/manual.rig: $(diff r13/manual.rig want-manual13.rig)"
expect_has "$out13" "MANUAL r13/manual.rig:2: \`use std.utf8.RUNE_SELF\` names no module, and \`RUNE_SELF\` is gone: write \`0x80\`" "a use of RUNE_SELF"
expect_has "$out13" "MANUAL r13/manual.rig:11: \`math.abs\` is a method of its first argument now, \`x.abs(...)\`: call it so" "a function value"
expect_eq "$(grep -c "MANUAL r13/manual.rig:13: \`.to_bits()\` is \`.bits()\` on std's types, and this program declares a \`to_bits\` of its own" <<<"$out13")" "2" "both calls on the line of an own to_bits"
expect_has "$out13" "CHECK r13/check.rig:7: \`0x80\` is std's \`utf8.RUNE_SELF\` only where no local or parameter \`utf8\` is in scope" "a parameter named utf8"
expect_has "$(cat r13/check.rig)" "  print(f(1) < 0x80)" "RUNE_SELF written as its literal"
(cd r13 && "$RIG" run nums.rig) >run-nums13.txt 2>&1 || fail "r13/nums.rig: $(cat run-nums13.txt)"
expect_eq "$(cat run-nums13.txt)" "2 2.5 3 2.5 4 5.0 -2.5
-3.0 3.0 -3.0 3.0 -5.0 3
-3.0 2
true true 0.0
13836183955189006336 13840687554816376832 13832806255468478464 math.abs(x)
233 2 2 2 65533 true
128512 17.0.0 15.1.0" "the migrated numbers program"
(cd r13 && "$RIG" run drop.rig) >run-drop13.txt 2>&1 || fail "r13/drop.rig: $(cat run-drop13.txt)"
expect_eq "$(cat run-drop13.txt)" "2.5 2.0" "the migrated drop program"
again13=$(python3 "$M" r13 2>&1 | grep -v "^MANUAL\|^CHECK")
expect_eq "$again13" "0 files would change" "a second run over round thirteen changes nothing"
