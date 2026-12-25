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

for p in cell:set select:3; do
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
