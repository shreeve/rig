#!/usr/bin/env bash
# timeout: 600
# builds: shared
# dense_actors.sh's cases (that script says what they are) where the task
# panics itself, and where a supervised actor's value is made again.
source "$ROOT/test/cli/_dense_actors_lib.sh"

cat > ends.rig <<'RIG'
use std.task
use std.time

sub nap(ms: Int)
  time.sleep(ms: ms) catch |_|
    return

sub boom()
  panic("in the task")

obj S
  n: Int

  sub slow(!@, held: *Chan[Int])
    # Running, it holds the actor: main, told so, calls it only now.
    !held.send(1) catch |_|
      return
    nap(20)

  fun work(?@) -> Int
    t = boom()&
    >t
    @n

  fun get(?@) -> Int
    @n

sub first(a: *Actor[S], held: *Chan[Int])
  !a.slow(+held)


sub main()
  # The task's panic passes to the method that waits for it, and the
  # actor's own task is the boundary it stops at.
  a = *Actor(S(n: 1))
  held = *Chan[Int](1)
  t = first(+a, +held)&
  (!held).recv()!
  u = task.isolate(|+a| a.work()) catch |e|
    print("caught", e)
    -1
  print(u)
  >t
  v = task.isolate(|+a| a.get()) catch |e|
    print("caught again", e)
    -2
  print(v)
RIG
check ends 'caught task.Error.panicked/-1/caught again task.Error.panicked/-2'

cat > restarts.rig <<'RIG'
use std.task
use std.time

sub nap(ms: Int)
  time.sleep(ms: ms) catch |_|
    return

sub reader(s: ?Int)
  nap(20)
  print("read", s)

obj S
  n: Int

  sub slow(!@, held: *Chan[Int])
    # Running, it holds the actor: main, told so, calls it only now.
    !held.send(1) catch |_|
      return
    nap(20)

  fun work(?@) -> Int
    t = reader(?@n)&
    panic("mid") if @n > 0
    >t
    1

  fun get(?@) -> Int
    @n

fun mk() -> S
  print("made")
  S(n: 5)

sub first(a: *Actor[S], held: *Chan[Int])
  !a.slow(+held)

fun later(a: *Actor[S]) -> Int
  nap(5)
  a.get()


sub main()
  # The task views the value the panic abandoned, in the place the new
  # value is made, so the value is made again only once the task has
  # ended. The first call after the panic makes it, `later`'s or, when
  # `later` came first, the last `get`.
  a = *Actor.supervised(*|| mk())
  held = *Chan[Int](1)
  t = first(+a, +held)&
  (!held).recv()!
  v = later(+a)&
  time.sleep(ms: 2)!
  u = task.isolate(|+a| a.work()) catch -1
  >t
  print(u, >v, a.get())
RIG
check restarts 'made/read 5/made/-1 5 5'

echo ok
