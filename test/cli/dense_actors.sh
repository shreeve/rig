#!/usr/bin/env bash
# timeout: 600
# builds: shared
# (Four release builds on the one CPU a case holds: about half of the 95 to
# 140 s on burst alone, and of the 300 to 370 s beside two busy loops, that
# these and dense_actors_ends.sh's took as one script.)
# A panic in an actor's method while tasks it started run on dense stacks
# (#1044's cases). The suite's own builds seal no guard into their
# executables, so they run every task on a large stack: these are release
# builds, whose guard is sealed (`sealDenseGuard`). A dense stack is reused
# without being unmapped, so a late reader of one would see another task's
# data and not fault. A build that sanitizes retires each finished stack
# (`retireDense`), where that read does fault.
# The task's own panic, and a supervised actor made again:
# dense_actors_ends.sh.
source "$ROOT/test/cli/_dense_actors_lib.sh"

cat > stops.rig <<'RIG'
use std.task
use std.time

sub nap(ms: Int)
  time.sleep(ms: ms) catch |_|
    return

sub reader(s: ?[8]Int)
  nap(20)
  print(s[0], s[7])

obj S
  n: Int

  sub slow(!@, held: *Chan[Int])
    # Running, it holds the actor: main, told so, calls it only now.
    !held.send(1) catch |_|
      return
    nap(20)

  fun work(!@) -> Int
    local = [8 of @n + 41]
    t = reader(?local)&
    panic("mid") if @n > 0
    >t
    1

sub first(a: *Actor[S], held: *Chan[Int])
  !a.slow(+held)

fun second(a: *Actor[S]) -> Int
  !a.work()


sub main()
  # The method's stack goes when the panic ends the runner, so the task
  # given a view of a local on it must have ended first: it reads the
  # local after its sleep is canceled, and before the caller learns of
  # the panic.
  a = *Actor(S(n: 1))
  held = *Chan[Int](1)
  t = first(+a, +held)&
  (!held).recv()!
  u = task.isolate(|+a| second(+a)) catch |e|
    print("caught", e)
    -1
  >t
  print(u)
RIG
check stops '42 42/caught task.Error.panicked/-1'

cat > answers.rig <<'RIG'
use std.task
use std.time

sub nap(ms: Int)
  time.sleep(ms: ms) catch |_|
    return

sub reader(s: ?[8]Int)
  nap(20)
  print(s[0], s[7])

obj S
  n: Int

  sub slow(!@, held: *Chan[Int])
    # Running, it holds the actor: main, told so, calls it only now.
    !held.send(1) catch |_|
      return
    nap(20)

  fun work(?@, v: ?[8]Int) -> Int
    t = reader(v)&
    panic("mid") if @n > 0
    >t
    1

sub first(a: *Actor[S], held: *Chan[Int])
  !a.slow(+held)

fun second(a: *Actor[S]) -> Int
  local = [8 of 7]
  a.work(?local)


sub main()
  # A task the method started may view its caller's frames too, so the
  # caller goes on only once the task has ended.
  a = *Actor(S(n: 1))
  held = *Chan[Int](1)
  t = first(+a, +held)&
  (!held).recv()!
  u = task.isolate(|+a| second(+a)) catch |e|
    print("caught", e)
    -1
  >t
  print(u)
RIG
check answers '7 7/caught task.Error.panicked/-1'

echo ok
