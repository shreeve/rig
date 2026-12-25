# In a seeded run of `rig run` (`--seed`, RIG_SEED), a loop that never
# waits lets the other tasks run, so it ends when one of them ends it: a
# deterministic run stops no task by signal, so the program is built with
# yield checks, as `rig test` builds one (docs/internals/scheduler.md,
# "Deterministic runs").
# timeout: 300
# disk: 512M
source "$ROOT/test/cli/_lib.sh"

# A loop with no call that could wait.
cat >cell.rig <<'RIG'
sub set(x: *Cell[Int])
  !x.set(1)

sub main()
  x = *Cell[Int](0)
  t = set(+x)&
  while x.get() == 0
    pass
  >t
  print("set")
RIG

# A select whose closed channel is ready at once, every time, while the
# other channel's sender has yet to run.
cat >select.rig <<'RIG'
use std.task

sub feed(ch: *Chan[Int], n: Int)!
  for i in 1..=n
    !ch.send(i)!
  !ch.close()

sub main()!
  a = *Chan[Int](4)
  b = *Chan[Int](4)
  fa = feed(+a, 3)&
  errdefer <fa
  fb = feed(+b, 2)&
  errdefer <fb
  n = 0
  a_open = true
  b_open = true
  while a_open or b_open
    match task.select(add: !a.on_recv(), sub: !b.on_recv())!
      .add(v?) => n += v
      .add(none) => a_open = false
      .sub(v?) => n -= v
      .sub(none) => b_open = false
  >fa!
  >fb!
  print(n)
RIG

# A select that waits for three tasks takes the first to end, wherever its
# arm stands, though all three end before the select's task runs again. Here
# and not in test/rig, whose sanitized runs may switch tasks between a task's
# last step and its end, so that `ended` would not tell the order of the ends.
cat >ends.rig <<'RIG'
use std.task
use std.time

fun gated(go: *Chan[Int], ended: *Cell[Int]) -> Int!
  _ = !go.recv()!
  !ended.add(1)
  ended.get()

sub opens(first: *Chan[Int], second: *Chan[Int], third: *Chan[Int])!
  # Virtual time moves once every task waits: the select does by now.
  time.sleep(ms: 1)!
  !first.send(1)!
  !second.send(1)!
  !third.send(1)!

sub main()!
  wrong = 0
  early = [0, 0, 0]
  for r in 0..90
    ga = *Chan[Int](1)
    gb = *Chan[Int](1)
    gc = *Chan[Int](1)
    ended = *Cell(0)
    a = gated(+ga, +ended)&
    errdefer <a
    b = gated(+gb, +ended)&
    errdefer <b
    c = gated(+gc, +ended)&
    errdefer <c
    g = opens(+ga, +gb, +gc)& if r % 3 == 0 else (opens(+gc, +gb, +ga)& if r % 3 == 1 else opens(+gb, +gc, +ga)&)
    errdefer <g
    won = match task.select(a: ?a.on_end(), b: ?b.on_end(), c: ?c.on_end())!
      .a => 0
      .b => 1
      .c => 2
    at = [>a!, >b!, >c!]
    >g!
    first = 0 if at[0] == 1 else (1 if at[1] == 1 else 2)
    early[first] += 1
    wrong += 1 if won != first
  print(wrong, early[0] > 0 and early[1] > 0 and early[2] > 0)
RIG

for p in cell:set select:3 "ends:0 true"; do
    f=${p%:*}
    for seed in 1 2 3 4 5 6; do
        out=$(RIG_OUT_DIR="$RIG_OUT_DIR/programs/$f" "$TIMEOUT_CMD" 60 "$RIG" run --seed=$seed "$f.rig" 2>&1)
        expect_eq "$out" "${p#*:}" "$f.rig with --seed=$seed"
    done
done
out=$(RIG_OUT_DIR="$RIG_OUT_DIR/programs/cell" RIG_SEED=1 "$TIMEOUT_CMD" 60 "$RIG" run cell.rig 2>&1)
expect_eq "$out" set "cell.rig with RIG_SEED=1"

# A seeded run and an unseeded one build the program differently, and
# neither takes or replaces the other's build: started together in an
# empty cache, then in turns, when nothing is built again. In the cache
# home and in RIG_OUT_DIR, in one unit and in two.
export ZIG_GLOBAL_CACHE_DIR=$("$ZIG" env | sed -n 's/^ *\.global_cache_dir = "\(.*\)",$/\1/p')
[[ -n "$ZIG_GLOBAL_CACHE_DIR" ]] || fail $? "cannot find Zig's global cache"

# both <out file> <rig run options>: one run of cell.rig in the cache
# the case below sets up.
both() {
    local to=$1; shift
    "$TIMEOUT_CMD" 60 "$RIG" run "$@" cell.rig >"$to" 2>&1
}

export RIG_BUILD_STORE=
for where in home out; do
    for units in 1 2; do
        what="$where, --units=$units"
        cache=$PWD/cache-$where-$units
        if [[ $where == home ]]; then
            unset RIG_OUT_DIR; export XDG_CACHE_HOME=$cache
        else
            export RIG_OUT_DIR=$cache
        fi
        both plain.txt --units=$units & plain=$!
        both seeded.txt --units=$units --seed=1 & seeded=$!
        wait $plain; wait $seeded
        expect_eq "$(cat plain.txt)" set "$what: unseeded, started together"
        expect_eq "$(cat seeded.txt)" set "$what: seeded, started together"
        # On arm64 macOS a preempted executable exports this anchor, and
        # one with yield checks does not.
        if [[ $(uname -sm) == "Darwin arm64" ]]; then
            while read -r exe; do
                if [[ ${exe#"$cache"} == *seeded* ]]; then want=0; else want=1; fi
                has=$(nm "$exe" | grep -c __rig_program_section_anchor)
                [[ $((has > 0)) == "$want" ]] || fail $? "$what: the wrong build is in $exe"
            done < <(find "$cache" -name __rig_split -type f -not -path "*.dSYM/*")
        fi
        touch built; sleep 1
        for _ in 1 2; do
            both plain.txt --units=$units
            expect_eq "$(cat plain.txt)" set "$what: unseeded, in turns"
            both seeded.txt --units=$units --seed=1
            expect_eq "$(cat seeded.txt)" set "$what: seeded, in turns"
        done
        again=$(find "$cache" \( -path '*/rig-build/*' -o -path '*/o/*' \) -type f -newer built)
        [[ -z $again ]] || fail $? "$what: built again: $again"
    done
done
