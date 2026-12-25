# The scheduler

How Rig runs tasks fast: the engine under `f(x)&` (docs/design/concurrency.md,
"The engine"), measured against Tokio and Go by `bench/tasks`, whose
`PROGRESS.md` records each step. Every program that makes tasks runs on it, with one worker
per core, or as many as the program asks for with `task.set_worker_count(n)`
before its first task, or else `RIG_WORKERS` of them when that is set;
a program that makes none starts no workers. The workers start as
`main` starts (`rt.start`, `startAhead`; the program's root sets
`Config.start_early`, from typecheck's note that it makes a task and
never names `task.set_worker_count`); else at the first task: in a program that
names `task.set_worker_count`, which may set their number again before its
first task, or make none (Trig asks for its workers as it reads its
command line, long before its checkers' first task), and in a program
of a batch, whose one runtime serves programs that make none. Started ahead,
each takes its heap's first segment as its thread starts
(`takeFirstSegment`), so that page's first fault falls before the work
rather than on a worker's first stolen task, while the other cores stream
memory. That segment keeps small pages for its first 2 MiB and asks for
huge pages for its second (`alloc.startSmall`): a huge page there was
2 MiB zeroed for every worker, which on pup cost a program of two tasks
on twelve workers 22 MiB more at its peak; with small pages an idle
worker holds a few of them. They sleep until
the first task, which then spreads to workers that run
rather than to threads still starting: a process's first parallel pass,
psum over 256 MB on the Mac's 10 workers, takes 2.25 ms where a start at
the first task takes 2.35
([concurrency-startup](../history/records/2026-11/concurrency-startup/README.md)
has where that time goes). A program whose tasks are never reached pays
for the threads' start, about 0.1 ms, and their sleep. To start them
`main` starts worker 1 alone (`startWorkers`), which maps a first reservation
of 16 stacks, untouched, for itself and each worker after it, and then
starts them and the monitor (`startRest`): `main` waits on one thread's start rather than
nine, and the mappings land before the work spreads, where macOS
serializes each on the process's one map of its memory, about 7 µs
alone and 160 in the ramp of ten threads
(docs/history/records/2026-11/concurrency-startup). A reservation the
system refuses is left for the worker to map as it needs one. Once the
program is ending, as `main` returns or `os.exit` tears down, worker 1
maps and starts no more (`programEnding`). A worker given a thread of
its own, every one but worker 0, whose thread is `main`'s and runs from
the start, is marked as waiting until that thread runs, as one in its
poller is (`initWorker`), so a teardown claims it whether its thread has
been started or never will be, and a thread claimed so stops as it
starts (`workerMain`): the
teardown's wait is for the workers that run, not for threads the system
has yet to schedule. `main`'s end, which waits for worker 1 to finish before it stops the
monitor and joins the threads (`waitStarting`), waits on no thread
start. A later `task.set_worker_count(n)`
raises the number and never lowers it (`growWorkers`): the array of
workers is fixed and only its length grows, so a reader takes the
length once for a walk and a worker it finds may not have started.
Under one lock, a raise opens the new pollers, publishes the length, and
starts the threads; `main`'s end and an `os.exit` read the final workers
under that lock, so a raise finishes before they look or makes no
worker after.

## Shape

- **Workers.** One thread per core runs tasks. `main`'s thread is worker
  0, and `main` runs as the first task (`sched.runMain`), so a wait in
  `main` is a task's wait.
- **Fibers.** A task is a fiber: a record and a stack of its own. The
  record is a block of Rig's allocator, from the heap of the thread
  that makes the task, with no lock and no system call, and the thread
  that frees it gives it back to that heap (`sched.createRecord`,
  `alloc.allocRecord`); a debug build, which checks for leaks, takes it
  from Zig's allocator. A fork's record, a task bound by `t = f(x)&` and
  waited for in its maker's frame (the storage fact `task_record`), lies
  in a slot of that frame instead (`sched.frameRecord`, `startAt`): no
  allocation, and nothing to free. A
  switch saves the registers a call keeps on the stack being left and
  restores those of the stack resumed (`sched.switchTo`, written for
  aarch64 and x86_64).
- **The boundary.** `tasks.zig` calls the scheduler directly (`Task`,
  `Control`, `Wakeup`) for everything a task does: start, wait, cancel,
  sleep, and yield. A call that blocks its thread runs on the blocking
  pool (`rig.blocking`) while the task waiting on it parks, so a worker
  never blocks on another process; every `std.file` call that may wait
  does so. A read of a regular file and the calls that only look at a
  path (`exists`, `stat`, `realpath`, `read_dir`) run in the task, on
  its worker: on a local disk each takes less than the pool's two
  wakes, and none can wait on a writer or a device. On Linux the read
  opens the path with O_NONBLOCK and decides by the descriptor's own
  stat: a regular file is read there, a FIFO's descriptor goes to the
  pool, which polls and reads it (`readFifo`), and anything else is
  opened again on the pool. On macOS, whose poll of a FIFO never reports
  its writers gone, the read looks at the path first and opens nothing
  but a regular file in the task; the pool opens a FIFO, waiting for its
  writer, and reads it without blocking, each wait for bytes a poll of
  at most 64 ms (`rig.net.FifoWait`), since a read parked in the kernel
  there can miss a writer that opens and closes, writing nothing, as
  the read begins, and wait for good. Either way no FIFO is opened
  twice, so a writer waiting in its open is the one the read reads. `rig.blockingStop` makes
  such a call a fallible waiting point: a cancel or the task's deadline
  ends the wait, and the call runs on to its end on its thread, which
  drops its result, unless it waits in a system call that its waiter's
  wake ends ("Waiting", below); its arguments live in the call's own
  state, a byte slice among them copied, so nothing it reads is freed
  under it. Any other pointer among them, at any depth of an object, an
  array, or a union, does not compile (`sched.leavable`), since the
  waiter may leave while the call still uses it. What the call writes
  into, it owns: a `String` or a descriptor (`net.Fd`) passed by value
  moves into the call, which gives it back with its answer; a waiter
  that stops before any thread started the call takes it back at once
  (`sched.giveBack`), so a descriptor among them closes then, not when
  a pool thread is free. A `File`'s read, write, and
  sync work on a duplicate of its descriptor, so a task that stops
  waiting and closes its file leaves the call a descriptor of its own;
  a read moves the caller's String in and fills it, and `io.copy` takes
  each file as a view once and moves one buffer through every block. A call that
  runs on its task's thread (no scheduler, or a deterministic run) takes
  the file's own descriptor. `rig.blocking`'s waiter waits for the call, which
  takes its arguments as they are, a buffer to read into among them. On
  Linux a socket is registered with the poller of the worker that makes
  or accepts it, and waits there (`net.zig`): `http.serve`'s
  connections, like those of a server's own accept loop, share the
  acceptor's poller, which it sleeps in while it waits to accept, so
  their events wake it at once rather than wait for a busy worker's next
  look. On the Mac every descriptor waits in worker 0's poller, wherever
  it is registered from (`sched.one_poller`). A thread blocked in a
  kqueue wakes for each event posted to it, so with a poller a worker
  every worker was woken by its own sockets, all stayed in play, and
  each looked at every other's poller as it went to sleep: bench/net's
  echo made 9.0 system calls a round trip, 4.5 of them such looks, about
  3 µs each. With one poller one worker reads 40 to 59 events at a call
  and the others wake only for work: 4.5 calls a round trip, echo 19%
  faster (6% faster than Tokio), ping-pong and connect level. A busy
  worker's turns and checks look at worker 0's poller where they would
  look at their own (`sched.busyPoller`), taking its lock only when it
  is free, so while every worker is busy and worker 0 recurses with no
  check, the sockets are still seen at the others' checks.
  On the Mac, while fewer than a tenth of worker 0's fibers run 20 µs
  or longer (`sched.keeps_short`), worker 0 keeps its sockets' work: a
  worker going to sleep does not look at its poller unless its present
  fiber has run 20 µs, and the fibers one batch of worker 0's own look
  or wait makes ready, past the first, wake no worker and are taken by
  none until they have waited 50 µs. A wake costs the waker a system
  call and the woken worker about 5 µs, often on an efficiency core,
  and worker 0, its fibers each ending sooner, reaches the next itself
  first: bench/http's closed loop serves 14% more requests a second than
  without it, 15% more than hyper, on 40% less of the server's CPU a
  request, and bench/mixed at 100,000 a second, a quarter of its
  requests hashing for 31 µs, runs as before. Another worker's look,
  the watcher's or a busy worker's, keeps nothing: it may run a long
  fiber next while worker 0 sleeps, with no watch to come. A batch kept
  past its time while worker 0 is still in a fiber is taken by the
  watcher, which worker 0, awake with descriptors, always has, at most
  `watch_every` later (`formal/Models/Sleep.lean`, `keep`). Linux keeps
  no batch.
  Other system calls go through a `Threaded` instance of Zig's `std.Io`
  (`rt.io`) on the calling thread, which runs no tasks; a write to a
  full pipe holds its worker until it returns.
- **Pollers and timers.** Each worker sleeps in a poller of its own,
  kqueue on macOS and epoll on Linux, which a waker kicks, and keeps a
  heap of the deadlines its fibers set, as Go keeps one per processor.
  A worker that runs fibers looks at both every 61 turns; one about to
  sleep wakes the fibers whose timers are due on any worker, polls the
  pollers no worker sleeps in, and sleeps until the earliest deadline any
  worker holds. A wait with a deadline puts its timer in the heap and
  takes it out as it wakes; a fiber that waits again and again, each
  time with a later deadline, as `http.serve`'s connection waits for
  each request, no longer than its idle time, holds one deadline that
  moves instead (`sched.Deadline`, `sched.waitReadyBy`). Each wait stores its
  deadline and sets no timer. The deadline's one timer, set at the first
  wait, stays in the heap of the worker that set it, wherever the fiber
  runs since; due, it moves to the latest deadline when that is later,
  ends the latest wait when it is due and the fiber is in it, and is
  otherwise taken out, until the next wait sets it again. So the heap is
  walked once in each idle time rather than twice in each request, and
  the wait reads the clock only once something other than its descriptor
  woke it. A wait and the timer each store, then read what the other
  stored (the deadline and the wait's number; whether the timer is set
  and when it is due), all sequentially consistent, so no wait misses its
  deadline: either the wait finds the timer not set, or due later, and
  sets it, under its timers' lock, or the timer, due, sees the wait.
  The timer may end a wait whose deadline is still ahead; the wait looks
  at the clock and waits on. The connection takes the timer back before
  it closes (`Deadline.stop`). A file descriptor registered with a poller
  (`sched.Registration`) counts each edge, ready to read or to write,
  and a fiber that reads the count before its call (`sched.edges`) waits
  for it to change (`sched.waitReady`). A read that comes back short
  took all there was, so the next read waits for an edge past the count
  read before it, making no call only to be told to wait, as Tokio
  clears a socket's readiness after a short read (`sched.drained`). Once
  the poller has seen the end of reading, or urgent data, at whose mark a
  read stops short with bytes behind it that make no edge, no read on
  that descriptor waits first: the poller sees urgent data on the read
  event that reports its bytes (kqueue's NOTE_OOB, EPOLLPRI on Linux),
  which costs no call of its own, and marks either before it counts that
  edge, which wakes a read already waiting. An end
  is readiness only for the waits it ends: the end of reading (the other
  end's half-close, EOF on kqueue's read filter or RDHUP) wakes the
  reader, the end of writing (this side's half-close, EOF on the write
  filter) the writer, and a hang-up or failure both, so a split stream's
  reader sleeps on after its writer closes. A wait spends from a budget
  of 128 when it need not wait, so a descriptor always ready cannot keep
  it on its worker. On macOS
  every call on a poller is a `kevent64`, and a look passes
  `KEVENT_FLAG_IMMEDIATE`: a `kevent` with a zero timeout that finds no
  event gives up the thread, about 12 µs and a context switch a look
  (macOS 27), where the immediate form takes about 0.16 µs; and a
  kqueue answers only the form it was first called with, so none is
  mixed. A worker going to sleep waits with no deadline of its own. A
  wait of at most 10 µs or more first, which macOS wakes about 2 µs
  sooner than one with no deadline, made bench/net's connections 15%
  faster but its ping-pong 7% slower than Tokio's, and a wait of 5 µs
  or less behaved as none (macOS 27). So only while a task waits for a
  connection it makes to finish does a sleep's first wait end within
  20 µs (`sched.connecting`), which keeps connect as fast and ping-pong
  level with Tokio's.
- **Pinned fibers.** A local task, and the task that makes it, are
  pinned to its worker (`Fiber.home`, `sched.pinHere`). A pinned fiber
  that is ready waits in its worker's pinned queue, never a ring or the
  global queue, so no worker steals it; the worker takes its pinned
  fibers and its ring by turns. A wake from elsewhere queues it at home,
  and kicks the home's poller while that worker sleeps (`Worker.idle`).
  A safe or debug build panics when a pinned fiber resumes on a worker
  other than its home (`sched.checkHome`), a load and a branch per
  switch.
- **Every poller watched.** While a worker that does not sleep holds
  descriptors, one sleeping worker at a time watches every poller
  (`sched.sleepIn`): it sleeps at most 1 ms, and as it wakes looks at
  every worker's poller, so a busy worker's sockets wait no longer than
  that even when its own yield checks do not come (in recursion, say),
  and it passes the watch on as it goes back to work. A worker that
  wakes holding descriptors kicks a sleeper to watch when none does
  (`sched.passWatch`), and so does one that took its first descriptor
  while awake, at its loop's next turn while still busy: one that
  registers and then waits sleeps in its own poller and owes none. On
  the Mac, where the poller is worker 0's, the worker that registers its
  first descriptor owes the watch, not worker 0, which may be computing
  with no turn to pay it at. The
  sleeper kicked may leave its
  sleep before it watches, popped for work or finding some, so every
  worker that leaves its sleep, whatever it holds, kicks another while
  none watches and a worker awake holds descriptors
  (`sched.leaveSleep`): the watch passes from sleeper to sleeper until
  one takes it or none is left asleep. A sleeping worker
  that leaves its wait to trim its heap counts as awake meanwhile, and
  passes the watch on or has another take it, as one going back to work
  does (`sched.leaveWait`); with no other worker asleep to take it, an
  event on its poller waits for the trim to end, since busy workers
  look only at their own pollers. The watcher keeps the watch from one look
  to the next while such a worker is awake or has slept since the
  watch began, and lets it go only once every one has slept
  through a whole watch, so a worker that sleeps and wakes many times a
  millisecond, as one answering a socket does, finds the watch held and
  kicks no one. A look at another worker's poller leaves the kick it
  finds there standing (`Poller.kicked`), which that worker, about to
  sleep, needs: its next wait sees the kick under the poller's lock and
  only looks. A kick while one stands makes no system call, so a kick
  taken by many looks costs one call, not one a look.
- **No flush blocks the sleep path.** A worker about to wait writes what
  stdout takes at once of what `print` has buffered (`rt.flushBeforeWait`,
  from `Poller.poll`), and never waits for the output lock (a try) or
  for stdout: a regular file or `/dev/null` is written in full (epoll
  refuses to watch a regular file); a pipe takes `PIPE_BUF` bytes (512
  on macOS, 4096 on Linux) at a time while it polls writable; a socket
  on Linux takes what fits under `MSG_DONTWAIT`, and on macOS, which
  ignores `MSG_DONTWAIT`, its send low-water mark at a time while it
  polls writable; a terminal is written a line at a time by `print`
  itself, so nothing is left for the sleep path. No flag is set on
  stdout's descriptor, which the shell shares. What stdout does not
  take stays buffered, in order, and stdout is registered once for its
  writability with that worker's poller (`sched.watchStdout`), counted
  with its descriptors, so its edge is seen by whichever worker looks
  there, which writes more the same way; the registration is dropped
  once the buffer is empty. An edge comes once: a worker that reads it
  while another holds the output lock records it (`rt.stdoutRoom`)
  before it tries the lock, and every holder, while bytes are left for
  stdout's room, looks for the record after it lets go and writes for
  it (`unlockOutput`), so an edge read while a worker on its way to
  sleep holds the lock is never lost. A `print` that fills the buffer
  still writes it out in its own call, waiting there, and the final
  flush still writes everything. So a worker going to sleep always
  reaches its wait, and a server whose stdout is a full pipe, whose
  reader waits for its answer on a socket, answers
  (`test/cli/stdout_room.sh`). A program that makes no task does the
  same outside the scheduler (`rt.flushBeforePoll`): its wait on a
  socket and its sleep write what stdout takes at once and also poll
  for stdout's room while bytes are left. Workers stop for good only
  once `main` has ended and the final flush has run, so a registration
  on a stopped worker leaves no byte behind. "Never blocks" holds while
  the program is stdout's only writer: another process writing the
  same pipe or socket can fill it between the poll and the write, and
  the write then waits for the reader. The runtime puts `/dev/null` on
  any of descriptors 0 to 2 the program started without
  (`rt.holdStandardDescriptors`), so no socket takes stdout's number and
  its watch never touches one of `net`'s.
- **The blocking pool** counts a thread busy as it hands it a call, and
  counts a thread on its way back from one (`finishing`), which takes the
  next call queued without sleeping. A call that finds neither starts a
  thread, outside the lock, up to one fewer than the performance cores
  (`soft`: on macOS `hw.perflevel0.physicalcpu`, elsewhere the cores, at
  most 8; at least 2), so a stream of short calls keeps a few threads
  busy rather than waking a sleeping one for each. Past `soft`, a monitor
  thread starts one more each millisecond while the oldest queued call
  has waited that long, up to 64, so calls that block for long (a pipe, a
  slow disk) still run. `RIG_BLOCKING_THREADS` sets both bounds. A thread
  idle 10 s ends; a cancel or a deadline ends a wait on the pool
  (`rig.blockingStop`). A call's thread wakes its waiter before it marks
  the call done, and the waiter that finds it not yet done spins 64
  times, then yields its thread (`sched.poolCall`): on one core the wake
  can preempt the call's thread, and a waiter that only spun would hold
  it off until the kernel took the core back, about 0.6 ms a call.
- **Which cores.** Workers ask for no thread class and no cores. On
  macOS a thread Rig starts runs at the default class, and `main`'s at
  the class its process started with; asking for user-initiated or
  user-interactive measured the same as the default, since macOS moves
  equal threads between its performance and efficiency cores so they
  progress alike. On hybrid x86 Linux the kernel already puts a busy
  thread on the highest-ranked idle core, and a mask would override the
  user's `taskset`
  ([perf-cores.md](../history/records/2026-11/scaling/perf-cores.md)).
  A program that wants a class or given cores sets them for the
  process: `taskpolicy` on macOS, `taskset` on Linux.
- **Where work ran.** With `RIG_SCHED_STATS=1` set, a program prints, as
  `main` ends, what each worker did, to stderr:

  ```
  rig: worker 0: ran 1203, pinned 1, stole 0, slept 4, inlined 0
  ```

  the fibers it ran (by handoff too), of them pinned ones, the fibers it
  stole, the times it slept, and the tasks its fibers ran inline
  (`runHere`), so a test can check where work ran without timing it
  (`test/cli/sched_stats.sh`, `test/cli/fork_inline.sh`).

## Speed

- **One atomic word per task** holds its state and reference count:
  waking is one compare-and-swap, and a task is queued at most once. A
  task is one allocation, and a shared count is ticked only by tasks of
  sets that can fail.
- **Queues.** Each worker owns a ring of 256 ready tasks, pushed with
  one store; other workers steal half with one compare-and-swap. Four
  "run next" slots keep the tasks just woken or made in cache, in a
  circle: a new one takes the slot after the newest, which holds the
  oldest or nothing, by one swap, and the oldest it displaces goes to
  the ring. The worker runs the newest,
  at most 3 in a row. Filling a slot with a fiber woken, or with a fork,
  wakes no worker (`sched.wake`); the task pushed out to the ring does,
  when none is looking. A task made that is not a fork (a fork is a
  task whose record the compiler put in its maker's frame, which waits
  for it there: `t = f(x)&` named after only by `>t`, with a record of
  1 KiB or less, never an actor's method; `Fiber.fork`), its maker
  running on, wakes one sleeping worker when one sleeps and none looks,
  as Go's `newproc` calls `wakep` (`sched.wakeForMade`). The woken worker
  takes the task from the slot after 3 µs (`sched.stealNext`, below), so
  a task made and waited for at once still runs by handoff, and once it
  finds work wakes the next while more waits, so a `par` call's helpers,
  or two tasks made back to back, spread from the first. A worker that
  searches keeps the maker from waking another; if it has already
  looked at the maker's slots, the maker's notice (`sched.made_owed`),
  which the last searcher reads as it stops and a worker reads as it
  goes to sleep, sends it back to look, or the maker, finding no
  searcher, wakes one itself. A maker wakes at most one worker in 1 to
  2 ms by the monitor's clock (`made_wake_every`, `monitor_now`; no
  system call) until it sleeps in a wait: a kick costs it a system
  call, about 3 µs on the Mac, and a wake for every task made cost
  `produce`, whose maker makes a task between stretches of its own
  work, 12%. A maker that took back a task it waits for, not a fork,
  before any worker started it (`handoff`), is quiet until it next
  sleeps in a wait (`Made.quiet`): its tasks wake no one and leave no
  notice, on the guess that it waits for what it makes soon and runs it
  itself, where a look past the fast path for each task cost `wake.rig`'s
  `moved` and `call` loops 3.5% on pup. A quiet maker's task reads one
  byte of its maker, which the take-back wrote in the store that ended the
  maker's burst (`sched.Made`); any other's reads the sleepers' count too,
  and while no worker sleeps no notice is left either.

  So a task made into an empty slot, its maker running on, may wait:
  while no worker sleeps and the searchers missed it; when its maker
  woke a worker within the bound; and when its maker is quiet (in
  `wake.rig`'s `strand`, a maker that runs a task of its own, computes
  300 µs and then makes one, the task waits 3 ms, for its maker's wait).
  It then starts at the first of: its maker's wait; its maker's next
  yield check, in a build with them; or the monitor's stop, in a build
  preempted by signal, about a millisecond after it is made while a
  worker ran at the monitor's last look, and up to about 10 ms just after
  every worker idled. That stop reaches only the program's own code: a
  maker blocked in a foreign call, as a C function that waits, is not
  stopped, and at the second signal in a row with the same task waiting
  the monitor wakes a sleeping worker, which takes the task
  (`sched.watchSlices`). While no worker sleeps, as with one worker, or
  when every other is blocked too, and in a build with yield checks, which
  has no monitor, the task waits until the call returns or another worker
  comes free, and a call that waits for what the task does may never
  return. A quiet maker stays quiet until it
  next sleeps in a wait, a wait in which a task it handed its worker to
  stopped (`handoff`) among them; in a build with yield checks, they
  start its task. A fork run inline (`runHere`) runs on its waiter's
  fiber but is quiet by its own tasks: it begins not quiet, and its
  waiter is as it was once the fork ends (`Made.quiet_below`), or not
  quiet when the fork slept or took a task back. The two share the bound
  on wakes (`Fiber.made_woke`). The two
  fields are a byte each, which fit in the padding a fiber had: every
  task's record holds a fiber, and 16 bytes more was the one change
  found on `chain`'s path as it ran 8.5 to 9% slower on pup's E-cores (a
  unit test holds the size). Without the wake every such task waits so:
  on the Mac a task made by a fiber that computes on for 3 ms starts
  3 ms late (`bench/tasks/wake.rig`; 9 µs with the wake), Trig's early
  bind task 0.1 to 1.8 ms late, and a `par` call on four workers, whose
  helpers all fit in the slots, runs on one worker until its maker waits
  (`wake.rig`'s `par` at four workers, 0.8 ms of work a worker: 3.3 ms,
  0.86 with the wake). A fork, waited for in its maker's frame and most
  often at once, as in `chain` and a fork-join, is left to the monitor,
  which spreads forks over idle workers (Preemption, below), and a fiber
  woken is most often waited for by its waker soon after, as two tasks
  that answer each other are. Of the tasks
  one look at a poller, or one firing of timers, makes ready, only the
  first takes a slot; the rest go to the ring, where a worker woken as
  this one switches to the first (`sched.spread`) steals them at once,
  where in a slot each would wait out the 3 µs below (`sched.Batch`), as
  Tokio keeps only the first task its driver wakes for its LIFO slot. A
  busy worker's yield check puts all it wakes in the ring, and wakes a
  worker for them. A worker runs the task
  next when it woke the task itself: from its poller or a timer as it
  looks for work, at a task's end, or at a yield check, which yields
  to it when no other worker could take it (below). A task that wakes
  another and goes on running either stops soon, as one that sends and
  waits for the answer does, or reaches a yield check, loop or
  recursive, which hands the woken task on (`sched.waiting`). So two
  tasks that answer each other, over a socket or a channel, and wait as
  soon as they send, stay on one worker with no system call to wake
  another. Over a socket the worker that sees the answer runs the side
  it wakes, and another worker's look at the poller, the watcher's or
  one going to sleep, may see it first and take that side; two tasks
  that compute after they send can stay on two workers, each finding
  its answer on its own, as a slow debug build's do. A chain of tasks
  each made and waited for at once runs by handoff on its maker's
  worker; and
  fork-join (`t = f()&; g(); >t`) spreads at `g`'s first yield check,
  which wakes an idle worker for `f` and lets `g` run on, as Go's `go`
  leaves its maker running. A build preempted by signal has no yield
  checks: there a worker that switches to a task, at its loop or by a
  handoff, while others still wait in its slots or ring, wakes an idle
  worker for them when none is looking (`sched.spread`). So tasks made
  in turn and waited for in order, as Trig makes its checkers, start at
  once on the idle workers, where they waited about 1 ms for the
  monitor's stop; a maker that makes one fork and goes on computing
  hands it on at that stop (a task made that is not a fork wakes a
  worker as it is made, above). A worker with nothing else to steal
  also takes the oldest task left in another's slots 3 µs
  (`sched.stealNext`), as Go takes a `runnext`. A task made while
  every slot is full takes the newest's slot and moves the newest to the
  ring, until its maker has made four tasks that so moved one since it
  last slept in a wait; while the slots stay full
  after that, a task it makes goes to the ring's tail, not into a slot
  (`sched.wakeMade`, `Made.spills`), however often the workers
  searching empty a slot meanwhile. So a burst of
  tasks that starts with the slots empty fills them, swaps the newest
  as many times again, and is stolen from the ring. One of up to eight
  keeps its first three and its newest in the slots: a maker that waits
  for the burst in the order it made it, as Trig waits for its
  checkers, finds the first there and runs it by handoff, where with
  the first in the ring a thief took it, and the maker slept while its
  worker ran the burst's newest (at eight checkers on pup's CPUs 0-11,
  two to a core on two of the six, that cost next-packages-next 5-6%). A global queue takes overflow and work from
  outside the workers.
- **Cache lines.** Each worker begins a cache line and fills whole
  lines, so no line holds two workers' fields, and the fields each
  writes at every switch never slow another's (`sched.Worker`). The
  scheduler's shared counters and queues each fill whole lines too
  (`sched.OnLine`, `Global`, `Sleepers`, `Spare`), so what the linker
  places beside them cannot slow them: on Apple's cores, whose lines are
  128 bytes, adding unrelated globals near them cost `spawn` a third of
  its speed.
- **Cheap until it runs.** A task gets its stack when it first runs,
  from the worker that runs it. A waiter whose task has not started and
  is still in one of its worker's slots, or is the newest in its ring,
  hands the worker straight to it, on the task's own stack, and the task
  switches straight back when it ends, past the queues
  (`sched.handoff`). When no cancel can end the waiter's wait, the task
  marks it asleep and awake by plain stores, as its own end is the wait's
  one waker (`movePlain`). The ring's newest is taken back as a Chase-Lev
  owner pops (`Ring.takeLast`): a fork-join's halves made past the four
  slots are waited for in turn, newest first, so its walk stays depth
  first, as Rayon's `join` pops its own deque, where a waiter that parked
  left its stack held and its worker ran the ring's oldest, a bigger
  subtree. The take counts as a fiber started for the monitor
  (`watchSlices`), as the park it replaces did. A thief holds the
  ring's `stealing` flag from its look at the tail to its claim, and
  `takeLast` leaves the fiber while it is held; formal/Models/Ring.lean
  checks that no fiber is then taken twice, and that without the flag
  one is.
- **Inline.** Before a handoff, a waiter whose task has not started and
  is next on its worker runs it on its own stack and fiber when the room
  left there is at least what the task is promised on a stack of its
  own (`sched.runHere`, `roomFor`): a dense stack's for a task that fits
  one (`Fiber.dense`), else the 64 MiB every task is promised,
  `rt.task_stack_promise` (its own large stack gives up to 1 MiB more),
  which a large stack, `main`'s among them, keeps while its fiber has
  used no more than its extra 1 MiB (`rt.task_stack_extra`). Each adds 16 KiB for the frames
  from the wait to the task's own. No stack, no switch, and no fiber of
  its own: the task's state is swapped into the waiter's fiber, all but
  its stack guard (`Inline`, in `runHere`'s frame), and the monitor counts
  the run as it counts a handoff: one taken back from the ring as a fiber
  started, one from a slot on the waiter's count. A wait in the task is the fiber's,
  which whatever ends it wakes; a deadlock's walk sees the innermost
  wait; a signal may stop the task's code, and the fiber may resume on
  another worker unless pinned, so `runHere` reads its worker again after
  the call. Where the room is short the wait hands off as above, so no
  stack runs short: a waiter, `main` too, that has used more than the
  extra hands off a fork that needs a large stack, which then runs its
  own subtree inline. A wait with a deadline, and every
  deterministic run, runs nothing inline. A cancel of a task run inline
  reaches the fiber that runs it (`Fiber.host`), whose bit
  (`cancel_below`) makes its next wait a cancel may end, and a look at
  its task's flag, pass the cancel down from the outermost level in to
  each level whose waiter is canceled (`passCancelDown`); a waiter
  canceled before the run starts it canceled
  ([formal/Models/InlineCancel.lean](../../formal/Models/InlineCancel.lean)).
  A panic ends the levels one at a time, from the innermost out, in one
  frame (`tasks.endInlineLevels`): each that does not stop it ends as a
  task that panicked on a fiber of its own, and its waiter passes it on,
  up to an isolate begun at that level (`Isolate.at`), or ends the
  program where the waiter has no boundary. An inline run is a schedule
  of the task machine's steps
  ([formal/LambdaRig/Inline.lean](../../formal/LambdaRig/Inline.lean)).
- **Idle workers** steal from a random victim, at most half of them
  searching at once; the last searching to find work wakes one more
  when other work waits for it, as Tokio's `notify_if_work_pending`
  does (`sched.workPending`), so a search that took the last fiber wakes
  no one only to find nothing; workers with no
  work sleep in their poller (below). A worker about to sleep lists
  itself as asleep, then, when none searches, looks once more at the
  global queue and every ring; one that finds work there counts itself
  as searching again, so taking it wakes another for the rest
  (`sched.sleep`). formal/Models/Sleep.lean checks these handshakes
  with `sched.spread` and the pollers' batches: no worker sleeps while
  a ring, the global queue, or its pinned queue holds work. A task left
  in a slot beside another, once the searcher that kept `spread` from
  waking anyone has passed it and slept, is seen by no sleeper: `spread`
  also sets `sched.waiting` for it, so the running task's next check,
  loop or recursive, hands it on, and in a build preempted by signal
  the monitor's stop does.

## Stacks

A task that the compiler finds cannot need much stack takes a **dense
stack** (`sched.takeDense`), in a release build made by `rig build`.
Dense stacks lie 1 MiB apart on the Mac and 256 KiB apart on Linux
(`sema.denseStride`) in one 64 GiB reservation, so they share page
tables, and each is made writable as it is first handed out. A sleeping
task then holds 17.6 KB on the Mac where a large stack holds 33.5 KB. A
task may take one when the compiler can see every function it reaches,
none is recursive and none is called through a pointer, and their frames
add up to less than `sema.dense_depth_limit`
(`inlining.Pass.denseDepths`), so the limit is the same on every target
and a program that might not fit takes a large stack instead of
panicking. The connections of `http.serve` take one too
(`net.serve`): a connection's own code is the runtime's and std's HTTP
server, with no recursion and no call of the program's, since the
handler runs on a stack apart (`tasks.isolate`). An idle connection
then holds 17.2 KiB on the Mac and 9.2 KiB on pup, page tables
included, where a large stack held 32.8 and 13.0
(test/cli/http_idle_footprint.sh). Each dense stack sits over a guard twice the largest frame
the executable reserves, a power of two: those frames exist only after
the link, so `bin/rig` reads them (`frames.largestReach`, which reads each
function's whole body and overestimates on purpose) and writes the guard
into the executable. A function is told from the next by the symbol
table and the unwind tables, so a build with no names (`rig build
--strip`) keeps its dense stacks. An executable with no guard written, a debug build,
`rig run`, or a guard too large for the stride, keeps every task on a
large stack. A dense stack's pages go back to the system past what the
workers keep, and its address stays reserved (`sched.trimDense`); a build
that sanitizes makes a finished one inaccessible for good.

A task's stack is 65 MiB of address space, the 64 MiB every task is
promised, since a frame may keep up to 13 MiB of values, and 1 MiB more
(`rt.task_stack_extra`), committed only as the task touches it.
`main`'s stack is mapped the same (`rt.mapStack`). The extra lets a
task, or `main`, that has used no more than it run an actor's method,
or a task it waits for, inline with a whole task's stack left
(`tasks.roomInline`, `sched.roomFor`): with only the 64 MiB, `main`
would never have that room, and each call it makes of a method with no
proven bound would go to the actor's task as a message.
Stacks never move, since views point into them. They are
carved 16 at a time from one reservation, whose stacks stay untouched,
holding no page, until a task runs on each, and ask for small pages
where the system gives huge ones unasked (`enabled=always`), since a
sleeping task touches a page or two. Each worker keeps 32 free stacks
that tasks have ended on for the next, and passes batches of 16 past
that to a spare list all workers share, from which a worker with none
takes a batch before it maps new ones (`sched.Spare`). A burst of tasks
ends with more free stacks than the workers keep, often on other workers
than the ones that mapped them: returning each to the system as its
task ended flushed the TLB of every core running the program, once a
stack (on pup at 8 workers, 3,220 flushes a run of bench-scale's
`alloc` as tasks). The surplus waits on the spare list until a worker
is idle, or until a burst leaves it 1,024 past what it keeps, and then
goes back in address order, each run of neighbouring stacks in one
call and one flush (24 to 58 flushes for the same run), keeping 64
stacks a worker in all (`sched.trimSpare`).
A task that waits on another task or an actor touches little of its
stack: `sched.block` reserves under a page, and its deadlock walk, which
few waits run, runs on the worker's own stack (`walkFrom`, about 16 KiB
of waits, steps and message), below the point the worker switched to
the task, unused while the task runs. So do stdout's flushes and a
panic's report on stderr, whose frames, through the writer's vtable,
are no task's to bound. They all go through `sched.onWorkerStack` (but a flush in a fault's
handler, which stays on the alternate signal stack: INTERNALS, "The
message"), as Go's `systemstack` does, under its rules:
- no signal stops the task while the call runs;
- the call never parks or switches tasks, which a safe build checks;
- a panic in it goes on on the task's own stack;
- a nested call, or one off a worker, runs in place.

A full pipe still blocks the worker's thread, as it blocked it before
([cold-paths.md](../history/records/2026-11/task-memory/cold-paths.md)). Each
thread's alternate signal stack is a
mapping of its own, untouched until a signal runs on it (`rt.AltStack`):
the root turns off Zig's, a 256 KiB thread-local array every worker and
pool thread would keep resident (`test/cli/thread_memory.sh`). Every
handler the runtime installs runs there, not on a task's stack, where
the frame the kernel writes for a signal, up to several KiB, would take
room the task's frames were given; a program that makes tasks installs
again so any handler other code installed before it started
(`rt.handlersOnAltStack`), as Go's runtime does. A thread that cannot set its own stops the program before it runs
anything (`AltStack.attachOrStop`): the main thread, each worker, and
the blocking pool's threads.

Below each stack is a guard that a frame overflowing the stack faults
in. A frame that skipped past its guard would land in another's memory,
so the guard is wider than any frame the program has. The compiler
already bounds each frame it emits (`sema.reach_factor` times its
reach, which `test/cli/frame_reach.sh` checks against the frames Zig
really reserves), so `bin/rig` sizes the guard of each program's tasks
from its largest frame: at least twice it, and at least 16 MiB, room
for sixteen frames under `sema.noinline_reach` merged into one by Zig's
inlining (`sema.taskGuard`, `Config.task_guard`). Most programs take
16 MiB, and one with frames as large as the compiler accepts takes
1 GiB. The runtime's and the Zig library's frames, which the compiler
does not count, stay under half the smallest guard
(`test/cli/task_frames.sh`). A guard costs address space, not memory:
with 16 MiB guards, about 1.6 million tasks fit at once on macOS.

A compiler usually emits *stack probes* instead, touching each page of
a large frame in order so it faults in a small guard. Zig emits none on
aarch64, and a probe Rig emitted would have to know the frame's real
size, which only Zig does: probing the compiler's bound reports an
overflow for frames that fit.

A free stack's link in its worker's list is kept at its top, on the page
the next fiber touches anyway, so a sleeping task holds one page of its
stack and its record: about 17 KiB of resident memory on the Mac, whose
pages are 16 KiB, and 4.7 KiB on pup's Linux (`bench/tasks`, `memory`).
Each large stack's range of address space is far enough from the next
that it also has a page table of its own, so counted as the kernel
counts it a sleeping task on a large stack holds 32.7 KiB on the Mac and
8.9 KiB on pup, and on a dense stack 17.1 KiB on the Mac and 5.2 KiB
on pup, where
Tokio's task holds about 300 bytes and Go's about 3 KiB
([SCALING.md](../../bench/tasks/SCALING.md)).

## The teardown at `os.exit`

A process's exit is the kernel freeing its resident pages and its
page-table pages, all on one core: on the Mac about 13 µs a page-table
page, one for each Table written, each fiber stack touched, and each
32 MiB of segments; on Linux mostly the pages themselves. So a release
build's `os.exit`, after it flushes the output, first has every worker
give the program's memory back in parallel when it can stop them all
(`sched.tearDown`), and the process then ends as before. The
work stays in the process, so its time, CPU time, and peak are counted
as before.

- **When.** The scheduler runs at least two workers, `main` has not
  returned, no other worker runs a task, the blocking pool is idle, and
  there is at least about 0.4 ms of kernel time to save. Otherwise, and
  in debug builds, the process ends at once, as it always did.
- **Stopping.** A worker waiting in its poller is claimed there by a
  compare-and-swap (`Poller.parked`) and stops as it wakes, before it
  reads an event; an awake one stops at the top of its loop, before it
  takes a fiber. A stopped worker never runs a fiber again, so a task
  whose timer comes due is made ready but never runs. Seeing a worker run
  a task, or waiting 2 ms, the exit gives up and ends as before. Then the
  pool's lock is taken and never let go.
- **Unmapping.** Up to four workers, the exiting one first (more gain
  nothing on the Mac's kernel), unmap the free stacks on their own lists
  and the spare list's,
  then take pieces of the segments' region and the Tables' regions, whole
  (`alloc.exitRanges`: the kernel walks even a range never touched),
  from one counter, cut on page-table boundaries. Stacks of parked tasks
  and large blocks are left to the kernel. On Linux each piece's pages
  are dropped (`MADV_DONTNEED`), not unmapped: `munmap` holds the
  address space's lock for writing, so each worker's call would wait for
  the others' to end, where `madvise` holds it for reading; the page
  tables and mappings are left to the process's end.

`RIG_SCHED_STATS=1` prints which path it took (`test/cli/exit_teardown.sh`).
The design and its soundness argument are in
docs/history/records/2026-11/exit/parallel-teardown.md.

## Waiting

Every wait that something else ends (a task's end, a set's count, a
timer, a cancel, a call on the blocking pool) follows one protocol
(`sched.Wait`). The waiting fiber begins a numbered wait, tells its
waker the number, looks once more at what it waits for, and switches
away; only then does its worker mark it asleep. A waker moves the wait
to woken, for its number only, with one compare-and-swap: exactly one
waker wins, a waker that comes before the switch leaves the wait woken
so the fiber goes straight back on a queue, and a stale waker finds a
later number and does nothing. A cancel ends only a wait a cancel may
end, and a task waiting on another passes its cancel on itself, hand
over hand, so no cancel reaches a task through a chain another may free.
A cancel passes only down: a waiter takes none from the task it waits
on, so canceling the tasks it owns (`par.map`'s helpers after a
failure) leaves its own `Control` as it was.

A task's end and an actor call's answer are one kind of thing: done
once, with at most one fiber waiting (`sched.Done`, which `Header` and
`tasks.Message` hold). The waiter records itself and its wait's number,
then marks the record waited with a compare-and-swap; what finishes it
marks it ending, wakes that waiter if one is marked, and only then
marks it ended. The waiter goes on only once it reads ended, so it may
free the record at once: no waker touches it after.

A fork's record in its maker's frame is let go when the frame ends, and
a frame may outlive its function only on a stack a panic left to an
isolate, which gives it back once no task under it is listed. So the
last access of the record by whoever ran the fork is `Done`'s ended:
`Control.finish` leaves a frame record on its isolate's list, and
whoever reads ended takes it off, under the isolate's lock: the maker
at its join or drop (`Task.release`, `Control.leave`), or, once the
maker panicked, the isolate's stopper, which takes off each listed
frame record whose `Done` reads ended (`Isolate.stop`). A listed record
lies in a live frame or a kept stack, so the stopper reads none that was
let go; nothing wakes it as such a fork ends, so it looks again from
every 20 µs, doubling to 1 ms. Taking the record off at the thief's end,
as a heap record is, let the stopper give the stack back between that
and the thief's last writes; taking it off after ended let a live
maker's next frame be written by the removal.
[formal/Models/FrameRecord.lean](../../formal/Models/FrameRecord.lean)
checks both failures and the order kept, and test/cli/frame_record.sh
holds the Zig to it. A deterministic run of a sanitized build may
switch between those steps (`sched.raceStep`), so a test's seeds try
the orders, and a write into a stack given back faults. A set of tasks and
`task.all` wait on a count instead (`tasks.Wakeup`), which each of their
tasks adds to as it ends, and a select on the claim of its first arm,
which the claimer makes under its channel's lock. A select's arm on a
task's end (`?t.on_end()`) is that task's one waiter for a while: it
records the select's fiber and wait (`Done.watch`), renews the wait's
number each time the select waits again (`rewatch`), and looks at the
end once more after each, claiming the select itself when it finds the
task ended. As the select returns, every such arm takes its watch back
(`unwatch`, waiting out a finish under way), so the end, when it comes
later, wakes no one, and the next waiter, on whatever task holds the
task by then, records itself afresh. Only the task's holder waits on
it: a view of a task goes to no other task, so one waiter is enough.

A cancel is a handshake of two steps on each side: the canceler sets the
task's flag and then looks at its wait, and the waiting fiber begins its
wait and then looks at the flag. All four are sequentially consistent,
so at least one side sees the other: a cancel that lands after the
fiber last looked, but before its wait began, finds no wait to end, and
the fiber, looking once more, sees the flag and goes on. Every waiting
point a cancel ends looks so after it begins its wait: a wait on a
task's end, on a set, a select, an actor's answer, a sleep, a
descriptor (`sched.waitReady`), and a handoff to the task waited on.
Where several fibers may wait for one thing (a descriptor, as tasks
that share a listener each wait to accept; a free slot of an actor's
mailbox; the last task of an isolate that a panic stops), each lists
itself, under a lock that also guards what it waits for
(`sched.Waiters`, `sched.sleepOn`). A waker makes the condition true,
then takes fibers off the list under the lock and wakes them: a
descriptor's edge wakes every fiber waiting on it, and each tries its
call again, and a freed slot wakes one. A wait on a descriptor waits
only while the count of edges it read before its call is unchanged, so
an edge after that call reaches it even when another waiter, woken by
the same edge, runs first and takes what came: no waiter consumes
another's readiness. A woken fiber takes the lock
again before it goes on, so no waker touches its entry after it leaves,
and no wait spins: each sleeps until it is woken.

An interrupt is a cancel whose canceler is a signal handler, which may
run between any two instructions of any thread and so may not wake a
fiber. A `main` that can fail has a `Control` of its own
(`rt.cancelOnInterrupt`); the handler sets its flag, which is the
first half of the handshake, sets `rt.interrupt_pending`, and kicks
every worker's poller, one system call each. The worker that next
services its poller and timers, awake or woken by the kick, takes the
pending flag and ends `main`'s wait (`sched.deliverInterrupt`), the
second half. A program without the scheduler has one thread: its
handler is installed without `SA_RESTART`, so the system call `main`
blocks in fails with EINTR, and the waiting points that make their own
calls look at the flag then; Zig's own calls would only restart. Every
retry of a blocking system call in the runtime and std asks one helper,
`rt.checkStop`, whether the task is canceled or past its deadline:
`tasks.sleepHere`, `net.waitFor` and the socket and file reads and
writes, and std.file's opens, reads, and writes, which make their own
system calls for that reason.

A deadline has no handler to wake a system call, so a blocking call
makes one. With no scheduler, `rt.blockingStop` under a deadline sets
an alarm (`ITIMER_REAL`, SIGALRM, whose handler does nothing and is
installed without `SA_RESTART`) to fire at the deadline and every 10 ms
after until the call returns; the repeat wakes a call the first signal
reached just before it entered the kernel. On the scheduler the call
runs on the blocking pool, and a waiter that stops waiting for it, by a
cancel, a deadline, or the interrupt's cancel of `main`, cancels the
call through its thread's `Waker`, a `Control` that thread's task state
points to, and sends that thread SIGALRM (`rt.wakeThread`); the call's
retry loop sees the cancel and ends, its result is dropped, and its
thread goes back to the pool. The thread publishes its waker before it
reads the call's state, and the waiter reads the waker after it marks
the call left, so either the waiter wakes the thread or the call never
runs; the thread does not leave a left call until its waiter has woken
it, so the signal never reaches a thread that has ended. Each retry
loop asks `rt.checkStop` before its first system call too, so a wake
lands unseen only in the few instructions between that check and the
call. As the program ends, before its leak check, `rt.finish` waits
for every left call to end and drop what it holds (`Pool.left_calls`,
`sched.settleLeftCalls`), waking the threads still running one each
millisecond (`Pool.wakers`), for up to a second. The second
signal, or a failure out of `main` with the cancel it sent, ends the
process by the signal itself, its default put back (`rt.endBy`), so a
shell sees it end as by the signal.

## Preemption

A fiber yields only at a waiting point, so a task that computes without
waiting would hold its worker, and the work queued behind it would wait
until it ends. On x86-64 Linux and arm64 macOS, a program that makes
tasks and no local task is preempted by signal, in every build Zig
compiles with LLVM: all of them on the Mac, the optimized ones on Linux
(`sched.preempt_built`, `rt.preempt`):

- **The monitor**, a thread of its own, looks at each worker every
  millisecond, or every 50 µs while a fiber that is not a fork waits
  (`watchSlices`). A fork is a task that has not started and that the
  compiler found stays in its maker's frame and is waited for there:
  bound by `t = f(x)&` and named after only by `>t`, `<t.cancel()`, or
  `?t` (the storage fact `task_record`, `Fiber.fork`). Each fork is
  counted as its maker queues it and as a worker starts it
  (`Worker.queued_forks`, `Worker.started_forks`), and the monitor
  counts the fibers waiting in every worker's "run next" slots and
  ring: more there than forks is a fiber that is not a fork waiting,
  any other task made (one added to a `Tasks` set, returned, stored,
  or moved, and std's connections), one woken from a wait or by an
  event, one that yielded or was stopped, an actor's runner. Only forks
  pay for the count; on pup, counting the others instead made a spawn
  13% slower (141 ns against 125) and an actor's call 10%. A worker
  whose fiber has run a
  slice, 10 ms, while other work waits, forks included, or whose own
  queue held work at two looks in a row with no fiber started between
  (one taken back from its ring by a handoff counts, as the run of the
  waiter's park it replaces did) while a fiber that is not a fork
  waited at both, or a worker slept or searched at both, or whose timer
  or poller is due, gets SIGURG, and again at each look until it stops.
  So forks count as waiting while a worker is idle: one could take
  them, and the stop that moves the maker to the global queue spreads
  the fork-join over the idle workers, as at the start of psum's pass
  on twelve workers, where waking one idle worker a look instead left
  the pass 37-44% slower on pup. Only while every worker is busy are
  forks left to the slice: a fork-join on one worker, or one that keeps
  every worker busy, runs on unstopped, and on one worker the monitor
  looks once a millisecond rather than every 50 µs
  (test/cli/preempt_forks.sh). The bounds, behind a fiber that never
  yields: a fiber that is not a fork waits until the monitor's next
  look, then 50 µs more (a millisecond and 50 µs while a worker runs,
  up to 10 ms after every worker was idle); a fork waits the same while
  a worker is idle, and up to the slice and two looks, about 12 ms,
  while every worker is busy. A
  maker that spins on a flag its fork sets so goes on after one slice.
  A build with yield checks keeps the same rule: a check yields to its
  worker's own queues only when a fiber that is not a fork waits in any
  worker's, as the same counts tell, or pinned or global work waits;
  forks alone it yields to once they have waited a slice
  (`sched.ownWorkWaits`).
  After four in a row that it declined, each signal waits twice as long
  as the one before, up to 1 ms (`resignalAfter`): a worker blocked in a
  system call, as a write to a full pipe blocks, took one every 50 µs,
  each interrupting the call. From the second in a row, when the fiber
  has run nothing since the one before and the same fiber waits in its
  worker's "run next" slots, the monitor also wakes a sleeping worker, if
  there is one, to take it: so a task starts whose maker is blocked in a
  foreign call (test/cli/preempt_foreign.sh). As `main` ends, `runMain` wakes it and
  waits for it to end before it frees the workers (`stopMonitor`).
  After each look, on Linux, the monitor gives the allocator's keeper
  its turn (`alloc.keepTables`, at most once a millisecond, put off up
  to 4 ms while the monitor hurries): it faults each growing Table's
  next pages in ahead of the program and makes each 2 MiB piece past a
  Table's first a huge page just before the program reaches it, while
  free 2 MiB blocks are to be had: the piece asks for huge pages once
  the program has written to 512 KiB before it, which commits no
  memory, and is faulted in, one huge fault on the monitor's thread,
  once the program has written to 32 KiB before it. A worker that
  reaches the piece first faults it in huge itself, as a Table that
  asks would. Where one falls back to small pages, as memory is
  fragmented, the keeper backs off, 4 ms doubling up to 1 s, and
  meanwhile makes each piece the program has wholly written a huge
  page (`MADV_COLLAPSE`), at most one a turn and none within 2 ms of
  the last ([INTERNALS](INTERNALS.md), "The runtime",
  `defaultAllocator`). So the workers seldom fault a huge page in or
  wait on compaction for one. With `RIG_SCHED_STATS=1`, on Linux, the
  keeper's counts print once as the program ends, in every program,
  all zeros where no Table was kept: as `main` returns, before the
  workers' lines (`stopMonitor`), or at `os.exit`, before the exit's
  line (`tearDown`):

  ```
  rig: keeper: turns=N looks=N ahead tries=N huge=N small=N closed=N us=N max_us=N probes=N hints=N late=N reached=N deferred=N collapses=N fill_kb=N
  ```

  its turns and the Tables they looked at in all, the pieces it tried
  to make huge ahead, those made huge and those
  that fell back, the tries a back-off or a reading closed, the time
  the tries took and the longest in microseconds, the reads that found
  the program's writes, the pieces that asked for huge pages, those of
  them the program had begun to fault in as the keeper populated them
  (`late`) and those it faulted in whole before the keeper looked again
  (`reached`, a 2 MiB zeroing fault on the program's thread), the
  pieces left to a later turn as the turn had filled its 2 MiB, the
  collapses, and the KiB filled small.
- **The handler** stops the fiber only where its program counter is in
  the program's own code, the section `rig_text` (`__TEXT,__rig_text` on
  the Mac), and its worker holds no lock: there the fiber is at a point
  the compiler could have put a check, and the handler switches it out.
  On the Mac Zig's linker folds every section of instructions into
  `__text`, each object's functions of the section together after its
  other code, and makes there the stubs that carry a call more than
  128 MiB (`<target>__thunk`). So `bin/rig` links the objects as Zig
  wrote them and then writes where the program's code lies into the
  executable (`linkSealed`, src/macho_seal.zig): a range for each
  object, the functions its `__rig_text` defined, each as long as its
  object says, cut wherever anything else lies among them, and failing,
  to the apart link below, if code with no name follows one. It
  finds them by their names, so a `--strip` build instead links a copy
  of its objects with the section marked as holding no instructions,
  kept apart in the executable, for which the linker makes no stub: past
  the reach (`pastReach`) a debug one is linked again as Zig wrote it,
  with a note, and every signal finds the fiber outside the program's
  code, so a task is never stopped mid-computation but pays the check
  it leaves owed at its next waiting point, as below; a release one is
  rejected (test/cli/preempt_reach.sh).
  On x86-64 the stopped stack pointer may be any address, since a
  function that calls none may move it by any count of bytes; the
  trampoline starts on the 16-byte boundary below the red zone and
  returns to the stack pointer exactly (test/cli/preempt_align.sh).
  Elsewhere, in a system call, the runtime, or a lock's span, it leaves
  the yield check owed, which the fiber's next waiting point pays
  (`atWaitingPoint`), as do the allocator's slow path and the growth of
  a List, a Map, or a HashMap as they return (`settleAt`).
  The runtime reads where that code lies as `main` starts
  (`findCode`): the section's bounds, or the ranges `bin/rig` wrote
  into the executable (`CodeWord`, src/code_word.zig): on the Mac after
  every link, as above, and in an executable BOLT laid out again (`rig
  build --bolt`), where BOLT lays out only the program's functions,
  moving those its profile names into sections of its own, and
  `bin/rig` fails the build if a section of code holds functions of
  both. The word holds 64 ranges: on the Mac one goes to the split
  entry's anchor and one to each unit, and one more to each group of
  stubs that falls among a unit's functions, so a build in 63 units or
  more may not fit; it is then kept apart, with a note.
- **The emitted code** carries the yield checks of the next section, but
  `rig.turn` and `rig.tickCall` compile to nothing, so loops run with no
  check, and the program's functions are placed in `rig_text`.
- **The runtime's helpers the program calls** are in `rig_text` too
  (`rt.program_section`), or inline in the program's code: `%` and `/`,
  a slice's swap, the tables' long-text hash (`rt.wyhash`), and the
  thunks that call a closure through a pointer; comparisons are inline. A Map's probe
  and iteration step past its home group stay beside the table's code,
  where bench/hash's speed depends on them; each runs a few groups at
  most.
  A helper that takes a lock, allocates, enters the scheduler, or reads
  a thread-local stays outside, and pays a check a signal left owed as
  it returns or at the fiber's next waiting point.
  The runtime's functions that run the program's own code keep it in
  `rig_text`: a task's function is called through `rt.callCode`, a call
  never inlined into the runtime's code, and the functions that run an
  actor's method (`callAs` and `actorCall`, inline; the mailbox's
  `Call.run`; `actorSpawn`'s `Run`) lie in `rig_text` themselves, so a
  method Rig emits `inline` is inlined where a signal stops it, at no
  cost to a call.
  `test/cli/preempt_section.sh` checks every call from `rig_text` to a
  function outside it against `test/cli/preempt_calls.txt`, which names
  each one with its reason, and the converse: no function outside
  `rig_text` holds a line of the program's own modules, unless that file
  names it as a program or std function. `test/cli/preempt_cover.sh`
  checks that a 20 ms sleeper wakes within 25 ms beside a loop in each
  kind of code.

Everywhere else the yield checks run: on other targets, in a debug
build for Linux (Zig's own backend, which preemption does not support),
in a program that makes local tasks (`firstLocalTask`), whose tasks take
turns on one thread at the checks, in the seeded runs of `rig test` and
`rig run`, which start no monitor, and in the test runner's packs of
seeded cases, whose root's `Config` sets no `preempt`, so a seed chooses
among the same yields as `rig test` does. The runner's other packs are
preempted, as each program would be built alone (`rig batch build
--preempt`, docs/internals/tests.md). How the design was measured, and
what it costs on Trig, is in
[records/2026-11/preempt/](../history/records/2026-11/preempt/design.md).

## Yield checks

Where a program is not preempted by signal (above), the compiler adds
yield checks where a computation can run long without waiting. A check
never fails, and yields only when other work waits.

- **Loops.** Each outermost loop keeps a count of turns, a local of its
  own, which it and every loop inside it count down, and every 1,024
  turns of any of them calls the scheduler (`rig.turn`, `sched.tick`).
  So an inner loop that runs long between its outer loop's turns still
  yields. A turn is counted as it ends and the next begins, in a Zig
  `while`'s continue expression, so a turn that leaves its loop counts
  nothing: a probe of a `Map` that finds its key at once, or a scan
  that returns at its first element, pays no check. Zig's own `for`,
  which has no continue expression, counts as each turn's body starts. The task yields when work waits for its worker (in its "run
  next" slot, its ring, or the global queue) or for another busy one
  (the flag below), unless a worker with nothing to do could take it:
  while one is asleep or looking, its ring is empty and no pinned task
  waits, the work is left to that worker, woken for it, and the task
  runs on (`sched.leftToIdle`). So a task that makes tasks between its
  own work, as a serial loader starting a parse for each file it finds
  does, keeps its worker while idle workers take what it makes, as
  idle processors take a Go program's goroutines; a burst of tasks that
  fills its ring, which its maker then waits for, runs where it was
  made, cheaper than spread over cores; and a task waits behind a
  computing one only while every worker is busy. A woken worker that
  finds the work gone sleeps again; the next check wakes one again or
  yields.
- **Recursion.** Every cycle of calls passes through a function that
  starts by reading one flag, `sched.waiting`, on a cache line of its
  own. The compiler picks those functions once, as a feedback vertex
  set of the program's calls (`inlining.Pass.cutCycles`): every
  function that calls itself, then, while cycles remain among the
  rest, the largest function on one, since a large body runs longest
  each call and so checks least often; a function picked whose cycles
  the others' checks already cover is dropped. Each instance of a
  function whose compile-time parameters are all values is a function
  of its own there, calling what its values leave it: a call in an
  `if` branch its values rule out is no call (the condition folded
  as any constant is, in the evaluator's partial mode, where a side
  of `and` or `or` decides it alone: `cteval.CheckedNames`), so `at[true]` calling
  `at[false]`, whose own call of `at` is under `if t`, is no cycle and
  `at` does not check. A function with an instance picked checks in
  all of them, since Zig writes one function for them all; one whose
  instances are not all known (a compile-time argument the compiler
  does not compute, a call by name) is one function, as before. So a task that
  recurses reaches a check on every turn of any cycle, and between
  two checks it makes at most one chain of calls that repeats no
  function. In Trig's checker 387 of the 2,812 functions on cycles
  check, and they take under a third of the calls a check in every
  one of them did. Work woken or made while every worker is busy sets it, and so
  does a fiber that fills one of its worker's "run next" slots and runs on,
  and a worker that switches to a task while another waits in its slots,
  filled as no task ran, from a poller, a timer, or a task's end
  (`sched.spread`). The
  first check to see it clears it and yields to that work: its own
  worker's, or half of another busy worker's ring, stolen; or, when a
  worker with nothing to do could take it, wakes that worker and sets
  the flag again, so the notice stands until a worker takes the work. A worker
  that finds no work and sleeps clears it too. The flag is one bit for
  many notices, and a fiber in a slot is seen by no sleeper and by its
  maker's recursive checks only through it, so whoever clears it, a
  check or a sleeper, sets it again while any other worker's slot holds
  a fiber (`sched.takeWaiting`). Four accesses make that handshake, all
  sequentially consistent: the clearer's swap of the flag to 0 and its
  reads of the slots after it, and the maker's swap into its slot and
  its read of the flag after that. So the clearer sees the fiber, or
  the maker sees the flag clear and sets it (the stores that set it
  need no stronger order). A task that yields only puts itself back in
  line, so it never sets the flag, and busy tasks do not keep yielding
  to each other.

- **std's integer sort.** `!xs.sort()` of an integer type runs a
  kernel written in Zig (std/sort.zig, `unstable_int`), which computes
  long without waiting as a loop does, and keeps a loop's rules: its
  code lies in the program's section, where a signal stops it, and
  where checks run it counts the elements it handles and checks every
  16,384 (`check_every`, `Budget`), tens of microseconds of partitioning;
  a sort of 32 elements and a heap's sift run whole between checks.

**A check costs the code around it no registers.** In an optimized
build for x86_64 (System V) or aarch64, both checks call the scheduler
through a function that saves every register a call may change,
calls it, and restores them (`rig.callKeeping`, `Keeping`): the
integer registers, and every vector register the target has. A plain
call, rare as it is, made the code around it keep each value live
across the check in a register a call preserves, saved on entry and
restored on return, or on the stack: a small function with a search
loop saved and restored four registers on every call on x86_64, six on
aarch64, and saves none. The `asm` that
makes the call steps over the red zone and still tells LLVM that the
call may read and write any memory, as it may, since other tasks run;
it changes only which registers survive it. A debug build, and any
other target, calls the scheduler plainly.

A loop's check also keeps its worker's timers and descriptors going
while it computes (`sched.serviceBusy`): it wakes the fibers whose
timers are due on its worker, and looks at its worker's poller at most
every 250 µs, a system call. It reads the clock only when its worker
holds a timer or a descriptor, and when one is due it stops the fiber
first and does the work on the worker's stack (`sched.afterTick`), as a
preemption stop does: `Poller.poll`'s frame, about 2 KiB, would
otherwise be the deepest a task's stack needs. A 10 ms sleep of a task whose worker
spins in `main` takes 10 ms, with one worker or eight, not the whole
spin, and a round trip on a socket registered with that worker about
1 ms. A recursive call's check
reads only its flag, so a worker deep in recursion leaves its timers to
the workers that sleep. A timer set earlier than any sleeping worker
wakes kicks one (`sched.kickForTimer`): the timer's worker publishes the
deadline, then reads when each sleeper wakes, and a worker about to
sleep notes that it may sleep for good, then reads the deadlines, all
sequentially consistent, so one of the two sees the other. The sleeper
that wakes by the deadline may leave its sleep before it, popped for
work or finding some, and the others may sleep with no deadline: so a
worker that leaves its sleep marks itself awake, then reads the
deadlines, and kicks a sleeper for the earliest unless one wakes by
then (`sched.passTimers`), by the same pair. A timer a connection
sets in another worker's heap (`sched.Deadline`) is covered the same
way, as a sleeper's deadline and its firing span every heap. A 10 ms
sleep while every other worker computes without a loop check, one
running the fiber an earlier timer woke, takes 10 ms, not the
computation.

The loop check costs a decrement and a branch per turn of any loop
after its first: within noise on `bench/tasks`. The recursion check is
a load and a branch per call of a function that checks: free in any
function that does work, but a function as small as `fib` runs about
1.5x slower with it. On Trig (ts-pattern, one checker, on pup) the two
take 5% fewer instructions than a check in every turn and every
function on a cycle did, and the run is 2% faster.

With every core busy with long loops, a task queued behind one on its
worker waits for one slice of that loop, not all of it (`bench/tasks`
`hog`): under 0.1 ms on the Mac and on pup, where Tokio and Go wait 2
to 3 ms, the whole loop. Go stops a goroutine after 10 ms, by a
signal; Tokio never does.

## Deterministic runs

A program started with `RIG_SEED` set, as `rig test` starts one, runs
deterministically (`sched.deterministic`, SPEC §3 "Tests"):

- **One thread.** No other worker starts, and no timer or pool thread:
  a blocking call runs in place. The ready fibers sit in one list, and
  the seed (splitmix64, then xorshift64*) picks the next to run, and
  whether a yield check yields. `par` still splits its elements among
  four tasks, so the seed tries their interleavings.
- **A virtual clock.** `sched.nowNs` reads it. Before each pick, the
  timers it has reached wake their fibers; when none is ready, it jumps
  to the earliest timer. Each yield check and `task.check()` moves it
  1 µs, so a fiber that computes without waiting still reaches its
  deadline, and fibers waiting on a timer behind it still wake.
- **Descriptors.** A fiber waiting on a file descriptor wakes once it
  is ready, at whatever virtual time. With no fiber ready, the poller is
  looked at first. Before the clock jumps to a timer, a run with
  descriptors registered waits, in real time, while any registered
  socket still has bytes its other end has not taken (`SO_NWRITE` on
  macOS, `SIOCOUTQ` on Linux) and they move, then 1 ms more: bytes
  written to a socket may still be on their way, which macOS delivers on
  loopback later, the busier the machine the later, and a jump past a
  wait's deadline would end it spuriously. Bytes that stand still for
  half a second, in a buffer whose reader waits on the clock, do not
  hold it.
- **Deadlock.** With no fiber ready and no timer set, every task waits
  on another, and the program panics. A wait for an actor's mailbox slot
  blocks on the actor as a call does (`Actor.takeSlot`), so the walk
  finds a method waiting for a slot in its own actor's mailbox. A wait
  on channels alone that nothing can end is reported in deterministic
  runs only: elsewhere an interrupt may still end it.
  A deterministic run that ends proves nothing of the others: a program
  whose scope is left with a producer in it passed 20 seeds and stood
  still in 25 of 26 runs of its own (test/cli/drop_waits.sh).

The same seed makes the same choices, so a run prints the same thing
every time; the suite runs each concurrency case again under seeds 1 to
20 (`seeds: 20`, docs/internals/tests.md).

## Measuring

A change is held to the gate in `bench/tasks/README.md`
(`bench-tasks --gate`), which fails a benchmark more than 1.5 times
slower than the last recorded row. The numbers against Tokio and Go are
in [docs/launch/benchmarks.md](../launch/benchmarks.md), and
`bench/tasks/PROGRESS.md` has a row for each step.
