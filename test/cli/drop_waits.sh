# timeout: 900
# builds: shared
# A scope left by an error waits for the tasks in it, and one that waits on
# a channel the scope itself was to empty or to fill waits for ever, unless
# the task can fail, so that it is canceled. `rig test`'s seeds are no proof
# that a program is free of this:
#
#   `mixed` below is such a program. On 24 December 2026, with the compiler
#   of 0.7.11, it ended with the right output under each of the seeds 1 to
#   20, and built in debug and run on x86-64 Linux, on all workers, it stood
#   still in 25 of 26 runs. Its producer sends 1,000 values, and a seeded
#   run lets them all through before the scope is left.
#
# 1. Four programs that certainly wait for ever: under seeds each panics as a
#    deadlock; built, each still waits, using no CPU, and has said nothing
#    more. If one ever ends, the runtime does something new here.
# 2. `mixed`: each run ends right or stands still, and does nothing else.
# 3. The right forms, whose tasks can fail: 200 runs each, and all end.
# 4. A task that catches its cancel and tries again, for ever, runs on.
source "$ROOT/test/cli/_lib.sh"

# How many seconds a program's first line, or its end, may take on a loaded
# machine.
SOON=120
# How many seconds a wait is watched: no CPU used and nothing said.
WATCH=5

BASE='use std.io
use std.time

error Bad
  no

# Says at once that the wait begins: other output is kept to the end.
sub say(s: ?String)
  out = io.stdout()
  (!out).write(s) catch return
  (!out).flush() catch return

sub now()!
  say("before\n")
  return Bad.no

# Takes `k` values, then fails while the producer waits to send.
sub some(ch: *Chan[Int], k: Int)!
  for 0..k
    _ = !ch.recv()!
  time.sleep(ms: 20)!
  now()!

sub main()
  f() catch |e| print("f gave", e)
  print("main ends")
'
QUIET='
sub produce(ch: *Chan[Int], n: Int)
  for i in 0..n
    !ch.send(i) catch return
  !ch.close()
'
FAILS='
sub produce(ch: *Chan[Int], n: Int)!
  for i in 0..n
    !ch.send(i)!
  !ch.close()
'
CONSUME='
fun consume(ch: *Chan[Int]) -> Int!
  n = 0
  while !ch.recv()! as v
    n += v
  n
'
# leaves <the wait>: a scope left with a producer in it.
leaves() {
    echo "
sub f()!
  ch = *Chan[Int](4)
  p = produce(+ch, 1000)&
  errdefer <p
  some(+ch, 3)!
  $1"
}
# mixed <values> <the wait>: one left with a producer and a consumer in it.
mixed() {
    echo "
sub f()!
  ch = *Chan[Int](2)
  p = produce(+ch, $1)&
  errdefer <p
  c = consume(+ch)&
  errdefer <c
  time.sleep(ms: 1)!
  now()!
  $2
  print(>c!)"
}

# A producer that cannot fail, whose consumer is gone.
echo "$BASE$QUIET$(leaves '>p')" >producer.rig
# A consumer that cannot fail, whose producer is gone.
cat >consumer.rig <<EOF
$BASE
sub consume(ch: *Chan[Int])
  while (!ch.recv() catch none) as _
    pass

sub f()!
  ch = *Chan[Int](4)
  c = consume(+ch)&
  !ch.send(1)!
  time.sleep(ms: 20)!
  now()!
  !ch.close()
  >c
EOF
# The task is canceled; the actor's method it asked for is not.
cat >actor.rig <<EOF
$BASE
obj Pump
  n: Int

  fun fill(!@, ch: *Chan[Int]) -> Int!
    for i in 0..1000
      !ch.send(i)!
    @n

fun ask(a: *Actor[Pump], ch: *Chan[Int]) -> Int!
  !a.fill(+ch)!

sub f()!
  ch = *Chan[Int](4)
  a = *Actor(Pump(n: 1))
  p = ask(+a, +ch)&
  errdefer <p
  some(+ch, 3)!
  print(>p!)
EOF
# The consumer can fail and is dropped first; the producer cannot.
echo "$BASE$QUIET$CONSUME$(mixed 1_000_000_000 '>p')" >endless.rig
echo "$BASE$QUIET$CONSUME$(mixed 1000 '>p')" >mixed.rig
echo "$BASE$FAILS$CONSUME$(mixed 1000 '>p!')" >mixed_right.rig
echo "$BASE$FAILS$(leaves '>p!')" >producer_right.rig
cat >stubborn.rig <<EOF
$BASE
sub stubborn(ch: *Chan[Int])!
  loop
    !ch.send(1) catch |_| again()

sub again()
  pass

sub f()!
  ch = *Chan[Int](1)
  p = stubborn(+ch)&
  errdefer <p
  some(+ch, 3)!
  >p!
EOF

STUCK="producer consumer actor endless"
for p in $STUCK mixed mixed_right producer_right stubborn; do
    rig build -o "$p" "$p.rig" >"$p.log" 2>&1 || fail $? "build $p: $(cat "$p.log")"
done

PIDS=()
trap '((${#PIDS[@]})) && kill -9 "${PIDS[@]}" 2>/dev/null' EXIT

# cpu <pid>: the CPU time process <pid> has used, in hundredths of a second.
cpu() {
    if [[ -r /proc/$1/stat ]]; then
        awk '{ sub(/.*\) /, ""); print $12 + $13 }' "/proc/$1/stat"
    else
        ps -o time= -p "$1" | awk -F'[:.]' '{ print ($1 * 60 + $2) * 100 + $3 }'
    fi
}

alive() { kill -0 "$1" 2>/dev/null; }

# said <pid> <program>: wait until the program has said that its wait begins.
said() {
    local till=$((SECONDS + SOON))
    until grep -qx before "$2.out"; do
        alive "$1" || grep -qx before "$2.out" || fail 1 "$2 ended before its first line: $(cat "$2.out" "$2.err")"
        ((SECONDS < till)) || fail 1 "$2 gave no line in $SOON s"
        sleep 0.1
    done
}

# 1. The deadlocks that are certain. `endless` never sleeps before its scope is
# left, so under a seed only its yield checks move the clock to that, which
# `rig test` builds in and `rig build` need not.
{ sed 's/^sub main()/sub body()/' endless.rig; printf '\ntest "endless"\n  body()\n'; } >endless_test.rig
out=$(RIG_OUT_DIR="$RIG_OUT_DIR/programs/endless_test" "$TIMEOUT_CMD" $((2 * SOON)) "$RIG" test --seeds=3 endless_test.rig 2>&1) && fail 1 "endless passed as a test: $out"
expect_has "$out" "every task is waiting on another, and none can run: a deadlock" "endless as a test"
for p in ${STUCK% endless}; do
    for seed in 1 2 3; do
        out=$(RIG_SEED=$seed quiet "$TIMEOUT_CMD" $SOON "./$p" 2>&1); rc=$?
        expect_rc $rc 134 "$p, seed $seed"
        expect_has "$out" "every task is waiting on another, and none can run: a deadlock" "$p, seed $seed"
    done
done
i=0
for p in $STUCK stubborn; do
    if [[ $p == stubborn ]]; then
        RIG_WORKERS=1 "./$p" >"$p.out" 2>"$p.err" &
    else
        "./$p" >"$p.out" 2>"$p.err" &
    fi
    PIDS[i++]=$!
done
i=0
for p in $STUCK stubborn; do said "${PIDS[i++]}" "$p"; done
sleep 1
used=()
for ((i = 0; i < ${#PIDS[@]}; i++)); do used[i]=$(cpu "${PIDS[i]}"); done
sleep $WATCH
i=0
for p in $STUCK stubborn; do
    pid=${PIDS[i]}
    alive "$pid" || fail 1 "$p ended, which waited for ever: $(cat "$p.out" "$p.err")"
    more=$(($(cpu "$pid") - used[i]))
    if [[ $p == stubborn ]]; then
        # 4. It computes, however little it is given.
        ((more > 0)) || fail 1 "$p is to run on, and used no CPU in $WATCH s"
    else
        # A waiting program's workers look around now and then.
        ((more <= 5)) || fail 1 "$p is to wait, and used $more hundredths of a second of CPU in $WATCH s"
    fi
    expect_eq "$(cat "$p.out")" "before" "$p's output"
    expect_eq "$(cat "$p.err")" "" "$p's errors"
    ((++i))
done
kill -9 "${PIDS[@]}"; wait "${PIDS[@]}" 2>/dev/null
PIDS=()

RIGHT=$'before\nf gave Bad.no\nmain ends'

# 2. `mixed`: ten runs at once, each watched until it ends or stands still.
for ((i = 0; i < 10; i++)); do ./mixed >"mixed$i.out" 2>"mixed$i.err" & PIDS[i]=$!; done
for ((i = 0; i < 10; i++)); do said "${PIDS[i]}" "mixed$i"; done
ended=0 still=0
till=$((SECONDS + SOON))
for ((i = 0; i < 10; i++)); do
    pid=${PIDS[i]}
    while alive "$pid"; do
        a=$(cpu "$pid"); sleep 2; b=$(cpu "$pid")
        alive "$pid" && [[ -n $a && -n $b ]] && ((b - a <= 2)) && break
        ((SECONDS < till)) || fail 1 "mixed neither ends nor stands still in $SOON s"
    done
    if alive "$pid"; then
        ((++still))
        expect_eq "$(cat "mixed$i.out")" "before" "mixed, standing still"
        kill -9 "$pid"; wait "$pid" 2>/dev/null
    else
        ((++ended))
        wait "$pid"; expect_rc $? 0 "mixed, ended"
        expect_eq "$(cat "mixed$i.out")" "$RIGHT" "mixed, ended"
    fi
    expect_eq "$(cat "mixed$i.err")" "" "mixed's errors"
done
PIDS=()
echo "mixed: $ended ended, $still stood still"

# 3. The right forms: a run that does not end in $SOON s, or ends any other
# way, fails the test; none is tried again.
export RIGHT TIMEOUT_CMD SOON
for p in mixed_right producer_right; do
    seq 200 | xargs -P 8 -I{} bash -c '
        out=$("$TIMEOUT_CMD" "$SOON" "./$1" 2>&1); rc=$?
        [[ $rc -eq 0 && $out == "$RIGHT" ]] || echo "run $2: exit $rc: $out"
    ' _ "$p" {} >"$p.bad" 2>&1
    [[ ! -s $p.bad ]] || fail 1 "$p: $(grep -c "^run" "$p.bad") of 200 runs were not right: $(head -c 2000 "$p.bad")"
done
exit 0
