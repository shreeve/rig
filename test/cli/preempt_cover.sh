#!/usr/bin/env bash
# timeout: 300
# builds: shared
# Where preemption by signal is built, a computation of any kind of code
# is stopped for a timer that comes due: on one worker, a task that
# sleeps 20 ms beside a task that computes for 70 to 300 ms wakes
# within 25 ms, in each of 20 runs (a run that wakes later is tried again, up to five times). The computation runs in a closure, a
# sort's comparator, the integer sort's kernel (std/sort.zig), a Map's
# hashing (the runtime's Zig), an iterator's `next`, an actor's method
# (run inline, and from its mailbox by the actor's runner),
# a `par` element function, a `raw` block, a std function written in
# Zig (`text.width`), and the runtime's helpers the program's code
# calls: appends to a String, of text and of an `Int`
# (`String.addValueOf`, which formats through std's writer), `%` and
# `/`, a comparison of text, a HashMap's hash of a long key, and a slice
# passed to a function. The
# program's section, where a signal stops a task, holds them, or calls
# out only to what test/cli/preempt_calls.txt names
# (test/cli/preempt_section.sh). Where preemption is not built, nothing
# runs.
source "$ROOT/test/cli/_lib.sh"
case "$(uname -s)/$(uname -m)" in
    Linux/x86_64 | Darwin/arm64) ;;
    *) exit 0 ;;
esac

cat > cover.rig <<'RIG'
use std.os
use std.par
use std.task
use std.text
use std.time

N = 20000000

obj Wake
  ms: Int
  at: Int

# How long the sleeper slept, and when it woke, in µs since the program
# started.
fun sleeper() -> Wake!
  t = time.Stopwatch.start()
  time.sleep(ms: 20)!
  Wake(ms: Int(t.elapsed().ms()), at: Int(time.since_start().us()))

fun cpu_closure() -> Int
  f = |n: Int|
    s = 0
    for i in 0..n
      s = (s + i * 7) % 1000003
    s
  f(N)

fun cpu_sort() -> Int
  xs: List[Int] = List(capacity: 600000)
  for i in 0..600000
    !xs.push((i *% 2654435761) % 1000003)
  !xs[..].sort_with(|a, b|
    x = 0
    for k in 0..20
      x += (a + k) % 7
    a % 1000 + x * 0 < b % 1000
  )
  xs[0] + 1

fun cpu_intsort() -> Int
  n = 0
  for k in 0..3
    xs: List[Int] = List(capacity: 1 << 22)
    for i in 0..1 << 22
      !xs.push((i *% 6364136223846793005 +% 1442695040888963407 + k) >> 20)
    !xs[..].sort()
    n += xs.len
  n

fun cpu_map() -> Int
  m: Map[Int, Int] = Map()
  for i in 0..25000000
    !m.put(i % 500000, i)
  m.len

obj Steps
  n: Int
  hi: Int

  fun next(!@) -> Int?
    return none if @n >= @hi
    @n += 1
    x = @n
    for k in 0..8
      x = (x * 31 + k) % 1000003
    x

fun cpu_iter() -> Int
  it = Steps(n: 0, hi: N / 2)
  (!it).sum() + 1

obj Calc
  total: Int

  sub run(!@, n: Int)
    for i in 0..n
      @total = (@total + i * 7) % 1000003

  fun get(?@) -> Int
    @total

fun cpu_actor() -> Int
  a = *Actor(Calc(total: 0))
  !a.run(N)
  a.get() + 1

# An actor's method small enough that Rig emits it `inline`, called by a
# task while the actor is busy: the call waits in the mailbox, and the
# actor's runner runs it.
obj Mix
  total: Int

  sub nap(!@)!
    time.sleep(ms: 5)!

  sub run(!@, n: Int)
    for i in 0..n
      @total = (@total +% i *% 7) & 1048575

  fun get(?@) -> Int
    @total

fun nap_on(a: *Actor[Mix]) -> Int!
  !a.nap()!
  1

fun run_on(a: *Actor[Mix]) -> Int
  !a.run(N * 4)
  a.get() + 1

fun cpu_mailbox() -> Int
  a = *Actor(Mix(total: 0))
  napping = nap_on(+a)&
  queued = run_on(+a)&
  (>napping catch 0) + >queued

fun heavy(n: Int) -> Int
  s = 0
  for i in 0..n
    s = (s + i * 7) % 1000003
  s + 1

fun cpu_par() -> Int
  xs = [N / 4, N / 4, N / 4, N / 4]
  par.map(?xs, heavy).sum()

fun cpu_raw() -> Int
  s = 0
  raw
    for i in 0..N
      s = (s + i * 7) % 1000003
  s + 1

fun cpu_zig() -> Int
  s = String()
  for 0..4000000
    !s.append("a")
  w = 0
  for 0..20
    w += text.width(?s)
  w

fun cpu_format() -> Int
  s = String()
  for i in 0..3000000
    !s.append(i)
  s.len

fun cpu_divrem() -> Int
  s = 1
  for i in 1..N
    s = (s * 31 + i) % 1000003 + i / 7
  s

fun cpu_strcmp() -> Int
  a = String()
  b = String()
  for 0..200
    !a.append("a")
    !b.append("a")
  !b.append("b")
  n = 0
  for 0..N / 12
    if a == b
      n += 1
    if a < b
      n += 1
  n

fun cpu_hash() -> Int
  m: HashMap[String, Int] = HashMap()
  key = String()
  for 0..100
    !key.append("x")
  !m.put(String(key), 1)
  n = 0
  for 0..N / 2
    n += m.get(?key) ?? 0
  n

fun total(xs: ?[]Int) -> Int
  s = 0
  for x in xs
    s +%= x
  s

fun cpu_slice() -> Int
  xs: List[Int] = List(capacity: 4096)
  for i in 0..4096
    !xs.push(i)
  n = 0
  for k in 0..N / 100
    part = ?xs[k % 100..4000]
    n +%= total(?part)
  n

fun run(which: ?Static) -> Int
  return cpu_closure() if which == "closure"
  return cpu_sort() if which == "sort"
  return cpu_intsort() if which == "intsort"
  return cpu_map() if which == "map"
  return cpu_iter() if which == "iter"
  return cpu_actor() if which == "actor"
  return cpu_mailbox() if which == "mailbox"
  return cpu_par() if which == "par"
  return cpu_raw() if which == "raw"
  return cpu_zig() if which == "zig"
  return cpu_format() if which == "format"
  return cpu_divrem() if which == "divrem"
  return cpu_strcmp() if which == "strcmp"
  return cpu_hash() if which == "hash"
  return cpu_slice() if which == "slice"
  0

# When the computation ended, in µs since the program started, or -1.
fun finish(which: ?Static) -> Int
  r = run(which)
  at = Int(time.since_start().us())
  at if r > 0 else -1

# On one worker the sleeper wakes before the computation ends (`mid`)
# only if the computation was stopped: by a signal, or at a check a
# signal left owed.
sub main()!
  task.set_worker_count(1)
  which = os.args()[1]
  s = sleeper()&
  c = finish(?which)&
  w = >s!
  end = >c
  print("woke", w.ms, end > 0, "mid" if w.at < end else "after")
RIG

# where BIN: the functions the signals a run of BIN declined found its
# fiber in (`RIG_SCHED_STATS=1`'s "declined at"), each with how
# test/cli/preempt_calls.txt reads it: named there, a function that stays
# outside the program's section for a reason, or a system library;
# otherwise unclassified, a function a signal cannot stop in that should
# be in the section.
where() {
    local name reading
    for a in $(grep -o 'declined at.*' err.txt | sed 's/declined at//' | tr ' ' '\n' | sort -u); do
        case $a in
            0x*) if [[ $(uname -s) == Darwin ]]; then name=$(atos -o "$1" "$a" 2>/dev/null | sed 's/ (in .*//'); else name=$(addr2line -f -e "$1" "$a" 2>/dev/null | head -1); fi ;;
            *) echo "$a (a system library)"; continue ;;
        esac
        name=${name#_}
        reading=unclassified
        while read -r pattern _; do
            [[ -z $pattern || $pattern == \#* ]] && continue
            [[ $name == $pattern ]] && { reading="named in preempt_calls.txt as $pattern"; break; }
        done < "$ROOT/test/cli/preempt_calls.txt"
        echo "$name ($reading)"
    done
}

# A run past 25 ms is run again, up to five runs in all, as the suite's
# load alone can delay a sleeper by a scheduling quantum, while a
# computation that is never preempted delays it every time, by the
# computation's whole length. Five late runs fail, unless the machine is
# what held the timer back: in one of six runs a sleeper is late too
# with no computation beside it (`none`, three runs), or beside a
# computation in `closure` (three runs; in `divrem` for `closure`
# itself), a kind of code whose cover the other kinds are measured
# against, and the median of the five was no more than 5 ms later than
# the slowest of those six, so a slow control excuses only a delay of its
# own size, and one lucky run among four far later ones excuses nothing;
# and the computation was stopped in one of the five: a signal
# stopped it (`RIG_SCHED_STATS=1`'s "preempted"), or the sleeper woke
# before it ended (`mid`), as it can on one worker only once the
# computation yields at a check a signal left owed. A computation never
# stopped shows neither. (On pup, with four busy loops on the program's
# two CPUs, a sleeper alone woke on time, one beside a closure after up
# to 26 ms, and one beside an append to a String, before the runtime's
# appends ran in the section, after up to 74 ms.) Then the run says so
# on stderr and goes on. The last run names where its declined signals were.
# PREEMPT_COVER_STRICT=1, the quiet gate before a release, takes no
# second run and no excuse.
kinds="closure sort intsort map iter actor mailbox par raw zig format divrem strcmp hash slice"
rig build --release -o cover cover.rig >build.txt 2>&1 || fail $? "build cover.rig: $(cat build.txt)"
for k in $kinds; do
    for i in $(seq 1 20); do
        woke=
        stopped=
        for try in 1 2 3 4 5; do
            out=$(RIG_SCHED_STATS=1 "$TIMEOUT_CMD" 60 ./cover "$k" 2>err.txt) || fail $? "$k, run $i (timeout 60 s): $out"
            set -- $out
            [ "$1" = woke ] && [ "$3" = true ] || fail $? "$k, run $i: $out"
            woke="$woke $2"
            [ "$2" -le 25 ] && break
            [ "$4" = mid ] && stopped="in run $try"
            grep -q 'preempted [1-9]' err.txt && stopped="in run $try"
            [ "${PREEMPT_COVER_STRICT:-}" = 1 ] && fail "$k, run $i: the 20 ms sleeper woke after $2 ms, beside a computation in $k"
        done
        [ "$2" -le 25 ] && continue
        median=$(printf '%s\n' $woke | sort -n | sed -n 3p)
        late=
        slowest=0
        other=closure
        [ "$k" = closure ] && other=divrem
        for c in none none none "$other" "$other" "$other"; do
            out=$("$TIMEOUT_CMD" 60 ./cover "$c" 2>/dev/null) || fail $? "$c, run $i (timeout 60 s): $out"
            set -- $out
            [ "$2" -gt 25 ] && late="$late $2 ($c)"
            [ "$2" -gt "$slowest" ] && slowest=$2
        done
        [ -n "$late" ] && [ -n "$stopped" ] && [ "$median" -le $((slowest + 5)) ] || fail 1 "$k, run $i: the 20 ms sleeper woke after$woke ms in five runs, beside a computation in $k (alone or beside $other, late after:${late:- none}, at most $slowest ms, against a median of $median; stopped: ${stopped:-in no run}); its signals were declined in: $(where ./cover | tr '\n' ';')"
        echo "note: $k, run $i: the 20 ms sleeper woke after$woke ms beside a computation that was stopped, and after$late ms: a loaded machine" >&2
    done
done
exit 0
