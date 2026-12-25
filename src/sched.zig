//! The scheduler: Rig's tasks run as fibers, each on a stack of its own,
//! switched by saving and restoring the registers a call keeps
//! (`switchTo`), not by the operating system. One worker thread per core
//! runs them; the thread that runs `main` is worker 0, and `main` is the
//! first fiber (`runMain`). Every program that makes tasks runs on it;
//! `bin/rig` writes this file beside the runtime as `rig/sched.zig`.
//!
//! Each worker owns a ring of fibers ready to run, which it takes from in
//! order; a worker with none takes from the global queue, or steals half
//! of another's ring. A worker with nothing to do sleeps until woken, and
//! work made where no worker searches for it wakes one, which wakes
//! another if it finds more. A fiber that stops (to yield, or to wait) is
//! queued, or recorded as waiting, only once it has switched away, by
//! the worker it left (`After`), so no other worker resumes it while its
//! registers are still being saved.
//!
//! A program started with `RIG_SEED` set runs deterministically instead
//! (`deterministic`): on one thread, with a virtual clock, and with the
//! seed choosing which ready fiber runs next.

const std = @import("std");
const builtin = @import("builtin");
const rt = @import("runtime.zig");
const split = rt.split;

// Unit 0 of a split build defines every cell of this file
// (`split.cell`).
comptime {
    if (split.on and split.main) _ = .{
        workers_len,
        placed_for,
        connecting,
        zva_64,
        workers_override,
        global,
        sleepers,
        searching,
        stopping,
        waiting,
        deterministic,
        seed_value,
        rng_state,
        virtual_now,
        ready,
        timers,
        watcher,
        stdout_poller,
        registered,
        kicking,
        retire_after,
        pool,
        spare,
        dense_spare,
        dense,
        dense_lists,
        home_lost,
        all_workers,
        grow_lock,
        started,
        started_ahead,
        starting,
        workers_asked,
        graph,
        preempt_states,
        code_ranges,
        owing,
        watch_thread,
        watch_word,
        monitor_looks,
        monitor_now,
        made_owed,
        exit_state,
    };
}

/// A fiber: a task's own stack, and the stack pointer it left when it
/// last switched away, below the registers it saved there.
pub const Fiber = struct {
    sp: usize = 0,
    run: *const fn (*Fiber) void,
    stack: ?Stack = null,
    /// What the runtime keeps for the task (`rt.task`).
    state: rt.TaskState = .{},
    /// Set by the fiber as its last act, before it switches away for good.
    finished: bool = false,
    /// It runs on a dense stack when one can be had (`takeDense`): the
    /// compiler found nothing in it that needs a large one.
    dense: bool = false,
    /// It is a fork: a task made by `t = f(x)&` that the compiler found
    /// stays in its maker's frame and is waited for there
    /// (`storage.taskStaysInFrame`, `tasks.Task(T).frame`). The
    /// preemption monitor leaves it to the slice (`watchSlices`).
    fork: bool = false,
    /// What its next task made does (`Made`). A byte, as `made_woke` is,
    /// so the two fit in the padding between the fields around them (a
    /// unit test holds the fiber's size). Only the fiber's own thread
    /// reads or writes it. A fork run inline has no fiber that runs, so
    /// its byte holds what its waiter's was (`runHere`).
    made: Made = .{},
    /// When a task it made last woke a sleeping worker (`wakeForMade`),
    /// by the monitor's clock in about milliseconds, wrapping
    /// (`madeWakeStamp`), never 0; 0 when none has since it last slept in
    /// a wait. A fork run inline (`runHere`) shares it with its waiter,
    /// whose fiber it runs on. Only the fiber's own thread reads or
    /// writes it.
    made_woke: u8 = 0,
    /// Unused. It keeps the fields after it where a fork's making and
    /// start run fastest: a byte lower, `bench/tasks/wake.rig`'s `chain`
    /// took 6 more instructions a fork on the Mac and ran 1% slower.
    spare: u8 = 0,
    /// What its worker does once it has switched away for good: publish
    /// its end (`Header`), or nothing for `main`.
    done: ?*const fn (*Fiber) void = null,
    /// The next fiber in the global queue.
    next: ?*Fiber = null,
    /// The fiber that handed this one its worker (`handoff`), to switch
    /// back to when this one ends without stopping first.
    handoff: ?*Fiber = null,
    /// The epoch of that fiber's wait as it handed its worker over.
    handoff_epoch: u32 = 0,
    /// Its wait for what another fiber or thread does (`Wait`).
    wait: Wait = .{},
    /// What it waits on while it blocks (`block`), for a deadlock's walk.
    blocked: std.atomic.Value(?*const Blocked) = .init(null),
    /// The actors it runs a method of, newest first (`Held`).
    held: ?*Held = null,
    /// Waits that end at once it may still make before it yields
    /// (`spendBudget`), so a socket that is always ready cannot keep it
    /// on its worker.
    budget: u8 = budget_size,
    /// It is a fork counted as it was queued on a worker's "run next"
    /// slots or ring (`Worker.queued_forks`); cleared as a worker starts
    /// it, which counts it started.
    counted: bool = false,
    /// The worker it runs on and no other, once pinned (`pinHere`): a
    /// local task, and the task that made one. It waits in that worker's
    /// `pinned` queue, never in a ring or the global queue, so no other
    /// worker takes it.
    home: ?*Worker = null,
    /// Of a task run on its waiter's stack (`runHere`): the fiber that
    /// runs it, whose wait a cancel of the task ends
    /// (`interruptForCancel`); null otherwise.
    host: std.atomic.Value(?*Fiber) = .init(null),
    /// The innermost of the tasks this fiber runs on its own stack for
    /// the waits it is in (`Inline`), or null.
    inline_top: ?*Inline = null,
    /// Set by a cancel of this fiber's task or of a task it runs inline:
    /// its next wait a cancel may end passes the cancel down the tasks it
    /// runs inline first (`passCancelDown`).
    cancel_below: std.atomic.Value(bool) = .init(false),
};

/// What a fiber's next task made does, by what became of those it made
/// since it last slept in a wait. One byte, so a wait that hands its
/// worker to the task waited for ends one burst and turns the fiber quiet
/// by one store (`handoff`), and a sleep ends all of it by another
/// (`commitWaitIn`).
const Made = packed struct(u8) {
    /// It took back a task it waits for that is not a fork, before any
    /// other worker started it (`handoff`): a task it makes then wakes no
    /// worker (`wakeForMade`), on the guess that it waits for what it
    /// makes soon and runs it itself.
    quiet: bool = false,
    /// It runs a fork inline (`runHere`), and was quiet as it began to, or
    /// had this set by a fork around it: what it was lies in the fork's own
    /// record (`Fiber.made`), and it is so again once the fork ends
    /// (`endInline`), unless it slept, or took a task back, meanwhile.
    quiet_below: bool = false,
    /// How many tasks took a full "run next" slot and moved the slot's
    /// newest fiber to the ring: at most `run_next_slots`, past which a
    /// task it makes while the slots are full goes to the ring's tail
    /// (`wakeMade`). The top bits, so comparing the count compares the
    /// byte.
    spills: u6 = 0,
};

/// Give back a stack a task that panicked left to its boundary
/// (`abandon`, `tasks.Isolate`), to the running worker.
pub const giveStack = if (preempt) giveStackApart else giveStackIn;

/// `giveStack` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn giveStackApart(s: Stack) void {
    return giveStackIn(s);
}

fn giveStackIn(s: Stack) void {
    releaseStack(me().?, s);
}

/// What a worker does with the fiber that just switched away, once it has:
/// queue it again (`yield`), or record it as waiting (`park`).
const After = struct {
    run: *const fn (*Fiber, ?*anyopaque) void,
    ctx: ?*anyopaque = null,
};

/// A worker: its own stack pointer while a fiber runs, the fiber
/// running, its ring of ready fibers, its stacks to reuse, and the word it
/// sleeps on.
///
/// A worker begins a cache line and fills whole lines (`thread`'s
/// alignment), so no line holds two workers' fields: the fields each
/// writes at every switch never slow the other's.
const Worker = struct {
    sp: usize = 0,
    current: ?*Fiber = null,
    after: ?After = null,
    /// The running fiber's code runs on this worker's own stack now
    /// (`onWorkerStack`), and the fiber's stack pointer where it left.
    on_own_stack: bool = false,
    back_sp: usize = 0,
    ring: Ring = .{},
    /// The fibers to run next: the ones this worker's fibers last made
    /// ready, still in cache, in a circle whose newest is at `lifo_head`.
    /// A fiber made ready takes the slot after the newest, which holds
    /// the oldest or nothing, by one swap; the oldest it displaces goes to
    /// the ring. This worker takes the newest, at most `lifo_limit` times
    /// in a row; a worker with nothing else to steal takes the oldest
    /// once it has waited there a while (`stealNext`), as Go's `runnext`.
    /// A task made and waited for runs at once while it is still in a
    /// slot (`handoff`), so a fiber that makes several and waits for each
    /// in turn waits behind none of the ring's. Whoever moves a slot from
    /// a fiber to null by one atomic step owns that fiber, as with one
    /// slot.
    lifo: [run_next_slots]std.atomic.Value(?*Fiber) = @splat(.init(null)),
    /// The slot of the newest fiber in `lifo`. Only this worker writes
    /// it; another reads it only to find the oldest, which its
    /// compare-and-swap on the slot then confirms.
    lifo_head: std.atomic.Value(u8) = .init(0),
    lifo_streak: u8 = 0,
    /// The large stacks it keeps free and has yet to run a fiber on.
    stacks: StackList = .{},
    /// Blocks to reuse (`takeBlock`).
    blocks: ?*FreeBlock = null,
    block_count: u32 = 0,
    /// A fiber handed this worker that ended and switched straight back
    /// to the fiber that handed it over, which finishes it (`handoff`).
    returned: ?*Fiber = null,
    /// Turns since it last looked at the global queue first.
    tick: u32 = 0,
    /// When its yield checks first found forks alone waiting in its own
    /// queues, or 0 (`ownWorkWaits`).
    forks_since: i96 = 0,
    /// 1 once woken from its sleep, in its poller (`sleep`).
    woken: std.atomic.Value(u32) = .init(0),
    /// The kernel's queue of events it sleeps in (`Poller`), and the
    /// timers set on it: the deadlines of waits, and those that move
    /// (`Timers`).
    poller: Poller = .{},
    timers: Timers = .{},
    /// Its pinned fibers that are ready (`Fiber.home`), which only it runs;
    /// other workers and threads add to it.
    pinned: Global = .{},
    /// 1 while it sleeps, so a thread that adds to `pinned` kicks its
    /// poller.
    idle: std.atomic.Value(u32) = .init(0),
    /// When its sleep in its poller ends: the earliest deadline any
    /// worker held as it went to sleep, `no_due` for none, or `awake`.
    /// A timer set earlier kicks it (`kickForTimer`).
    sleep_due: std.atomic.Value(i64) = .init(awake),
    /// When its yield checks last looked at its poller (`serviceBusy`).
    polled_at: i96 = 0,
    /// Set while a yield check wakes the fibers its timers and poller
    /// make ready, which it then yields to (`wake`).
    servicing: bool = false,
    /// Set as it takes its first descriptor while awake (`registerIn`):
    /// it has a sleeper watch at its loop's next turn while it stays busy
    /// (`payWatch`), and forgets it as it sleeps.
    watch_owed: bool = false,
    /// Where the fibers its poller's events and its timers make ready go
    /// while it hands them out (`Batch`).
    batch: Batch = .none,
    /// A fiber took one of its "run next" slots as it ran none, which
    /// told no one (`wakeIn`): the next switch that finds a slot held
    /// sets `waiting` for it (`spread`). Only this worker reads or
    /// writes it.
    quiet_fill: bool = false,
    /// The next worker asleep (`Sleepers`).
    next_sleeper: ?*Worker = null,
    searching: bool = false,
    rng: u32 = 1,
    /// Its thread's id on Linux once it runs, for `placeWorkers`; 0 before.
    tid: std.atomic.Value(i32) = .init(0),
    /// What it did, which `RIG_SCHED_STATS=1` prints as `main` ends
    /// (`printStats`): fibers it ran, of them pinned ones, fibers it
    /// stole, times it slept, and tasks run inline (`inlined`). The
    /// watcher reads `slept` too (`watchWanted`), and the monitor `ran`
    /// and `inlined`, to tell a fiber that has run nothing since its last
    /// signal (`watchSlices`), so their owner stores them atomically.
    ran: u64 = 0,
    ran_pinned: u64 = 0,
    /// Tasks its fibers ran on their own stacks (`runHere`).
    inlined: u64 = 0,
    stole: u64 = 0,
    slept: std.atomic.Value(u64) = .init(0),
    /// How many forks it has queued on its own "run next" slots and ring
    /// as it made them (`noteFork`), and how many counted forks it has
    /// started, wherever they were queued (`noteStarted`). A fork is a
    /// task the compiler found stays in its maker's frame and is waited
    /// for there (`Fiber.fork`). The sums over every worker differ by the
    /// forks waiting in some worker's slots or rings; every other fiber
    /// waiting there (woken, yielded, stopped, an actor's runner, any
    /// other task made) is what the preemption monitor's two looks hurry
    /// (`watchSlices`) and a yield check yields to (`ownWorkWaits`), and
    /// only forks pay for the count.
    queued_forks: std.atomic.Value(u32) = .init(0),
    started_forks: std.atomic.Value(u32) = .init(0),
    /// Its `slept` as the watcher began its last watch.
    watch_mark: std.atomic.Value(u64) = .init(0),
    /// How long it sleeps before it gives back what its heap holds free
    /// (`trimIdle`).
    trim_wait: i96 = trim_first,
    thread: ?std.Thread align(std.atomic.cache_line) = null,
    /// On the Mac, its fibers' lengths and the batch it keeps
    /// (`keeps_short`); nothing on Linux, whose workers keep none.
    short: if (keeps_short) Short else void = if (keeps_short) .{} else {},
};

/// What a worker on the Mac keeps for `keeps_short`.
const Short = struct {
    /// The share, in 65536ths, of the fibers it ran while its poller held
    /// descriptors that ran `long_run` or longer, each fiber moving it a
    /// 32nd of the way (`runFiber`).
    long_share: std.atomic.Value(u32) = .init(0),
    /// When it switched to the fiber it runs, while its poller holds
    /// descriptors; 0 while it runs none.
    run_since: std.atomic.Value(i64) = .init(0),
    /// Since when its ring has held the rest of a batch of its own
    /// poller's events while its fibers run short (`runsShort`), which it
    /// keeps for `help_after`; 0 while it holds none, or other work has
    /// joined it.
    held_since: std.atomic.Value(i64) = .init(0),
    /// Whether its present look or wait reads its own poller while its
    /// fibers run short (`Poller.pollEvents`).
    batch_short: bool = false,
    /// Whether it looks at the pollers as the watcher (`sleepIn`), which
    /// looks at every one (`serviceAll`).
    watch_look: bool = false,
};

/// On the Mac, a worker that holds descriptors (worker 0, `one_poller`)
/// and whose fibers are short, fewer than a tenth of them running
/// `long_run` or longer, keeps its events' work: (1) a worker going to
/// sleep does not look at its poller, unless its present fiber has run
/// `long_run` (the watcher still looks at every poller each
/// `watch_every`); (2) the fibers one batch of its own look or wait
/// makes ready, past the first, wake no worker, and none takes them,
/// until they have waited `help_after` (`held_since`). A wake costs the
/// waker a system call and the woken worker about 5 µs before it runs,
/// and on a machine with efficiency cores it often runs there; a worker
/// whose fibers each end sooner than that reaches the next itself first:
/// bench/http's closed loop serves 14% more requests a second, on 40%
/// less of the server's CPU a request (macOS 27). While a tenth or more
/// of its fibers run long, as a server's whose requests compute do,
/// every rule is as without this. A batch kept past its time, its holder
/// still in a fiber, is taken by the watcher, which the holder, awake
/// and holding descriptors, always has (`sleep`). Linux keeps none: its
/// pollers are a worker's own, and its wakes cheaper.
const keeps_short = builtin.os.tag.isDarwin();
const long_run: i64 = 20 * std.time.ns_per_us;
const help_after: i64 = 50 * std.time.ns_per_us;
const long_most: u32 = 65536 / 10;

/// Whether `v`'s fibers are short (`keeps_short`).
inline fn runsShort(v: *Worker) bool {
    return v.short.long_share.load(.monotonic) < long_most;
}

/// Whether `v`'s ring holds a batch it still keeps (`held_since`).
inline fn keepsBatch(v: *Worker) bool {
    if (keeps_short) {
        const since = v.short.held_since.load(.monotonic);
        return since != 0 and @as(i64, @intCast(nowNs())) - since < help_after;
    } else return false;
}

/// Whether a ring still holds a batch kept past `help_after`, which its
/// worker has not come back to (`sleep`).
fn keptLate() bool {
    for (workersNow()) |*v| {
        const since = v.short.held_since.load(.monotonic);
        if (since != 0 and !v.ring.isEmpty() and @as(i64, @intCast(nowNs())) - since >= help_after) return true;
    }
    return false;
}

/// How many of `all_workers` run tasks; set by `runMain`, and raised by
/// `task.set_worker_count` (`growWorkers`).
var workers_len_var: std.atomic.Value(usize) = .init(0);
const workers_len = split.cell(&workers_len_var, "sched.workers_len");

/// The workers, worker 0 first. Their number can grow under a reader, so
/// a reader calls this once and keeps the slice for its whole walk. A
/// worker in it may not have started: its ring and slots are empty, and
/// its poller is open.
inline fn workersNow() []Worker {
    return all_workers.*[0..workers_len.load(.acquire)];
}
threadlocal var me_slot_var: ?*Worker = null;
inline fn me_slot() *?*Worker {
    return split.local(&me_slot_var, "sched.me_slot");
}

/// This thread's worker. A fiber may resume on another thread after any
/// switch, and a compiler may reuse a thread-local's address within a
/// function, so every read goes through this call, which is never inlined.
noinline fn me() ?*Worker {
    if (preempt) mustNotBeInCode(@returnAddress());
    return me_slot().*;
}

/// `me` for `fiberMain`, which only a switch enters, so the program's own
/// code never holds a copy of it, and the check `me` makes of that is left
/// out of every task's end. A call too, never inlined: the fiber may have
/// moved to another thread since it last looked.
noinline fn meAtEnd() ?*Worker {
    return me_slot().*;
}

/// Test only: how many workers `runMain` starts, in place of
/// `RIG_WORKERS` or the core count.
var workers_override_var: ?usize = null;
const workers_override = split.cell(&workers_override_var, "sched.workers_override");
var global_var: Global = .{};
const global = split.cell(&global_var, "sched.global");
var sleepers_var: Sleepers = .{};
const sleepers = split.cell(&sleepers_var, "sched.sleepers");
/// Workers looking for work to steal: a worker that makes work wakes a
/// sleeping one only when none is looking.
var searching_var: Flag = .{};
const searching = split.cell(&searching_var, "sched.searching");
var stopping_var: OnLine(bool) = .{};
const stopping = split.cell(&stopping_var, "sched.stopping");
/// Set when work is made while every worker is busy, or a fiber that
/// goes on running fills its worker's "run next" slot (`wake`), or a
/// worker switches to a fiber while another, made ready as it ran none,
/// waits in its slots (`spread`); the first
/// yield check to see it clears it and takes that work (`claimWaiting`),
/// and a worker that finds no work and sleeps clears it too; either sets
/// it again while another worker's "run next" slot holds a fiber
/// (`takeWaiting`). A recursive call only reads it (`rt.tickCall`), on a
/// cache line of its own, so what the scheduler writes beside it never
/// slows those reads.
var waiting_var: Flag = .{};
pub const waiting = split.cell(&waiting_var, "sched.waiting");

/// An atomic the scheduler's workers write, or read at every step, on a
/// cache line of its own: what any other thread writes beside it never
/// slows it, wherever the linker puts it (the size of a type with an
/// aligned field is a multiple of that alignment, so nothing follows it on
/// its line).
fn OnLine(comptime T: type) type {
    return struct {
        value: std.atomic.Value(T) align(std.atomic.cache_line) = .init(std.mem.zeroes(T)),

        const Self = @This();

        pub fn load(f: *const Self, comptime order: std.builtin.AtomicOrder) T {
            return f.value.load(order);
        }
        fn store(f: *Self, v: T, comptime order: std.builtin.AtomicOrder) void {
            f.value.store(v, order);
        }
        fn swap(f: *Self, v: T, comptime order: std.builtin.AtomicOrder) T {
            return f.value.swap(v, order);
        }
        fn fetchAdd(f: *Self, v: T, comptime order: std.builtin.AtomicOrder) T {
            return f.value.fetchAdd(v, order);
        }
        fn fetchSub(f: *Self, v: T, comptime order: std.builtin.AtomicOrder) T {
            return f.value.fetchSub(v, order);
        }
    };
}
const Flag = OnLine(u32);

/// The fiber running on this thread, or none outside every fiber.
pub inline fn current() ?*Fiber {
    if (preempt) return @call(.never_inline, currentOf, .{});
    return currentOf();
}

fn currentOf() ?*Fiber {
    // Under preemption its own read of the slot, with no check: this call
    // is never inlined into the program's code.
    const w = (if (preempt) me_slot().* else me()) orelse return null;
    return w.current;
}

/// Make `f` ready to run, next on this worker: in its "run next" slot,
/// whose fiber before it moves to the ring, where it waits behind `f`,
/// so a worker asleep is woken for that one when none is looking
/// (`notifyNew`). Filling the slot wakes no worker, but for a task made
/// that is not a fork (`wakeForMade`): this one runs `f`
/// next when it woke `f` itself, from its poller or a timer as it looks
/// for work, at a task's end, or at a yield check, which yields to it
/// when no idle worker could take it (`servicing`, `leftToIdle`); and a
/// fiber that woke `f` and goes on running either stops soon, as one that
/// sends and then waits for the answer does, or reaches a yield check,
/// which hands `f` on, so a worker woken for it at once would mostly find
/// it gone. So two tasks that answer each other and wait as soon as they
/// send stay on one worker, the one whose look at the poller sees each
/// answer; another worker's look (`serviceAll`, the watcher's) may see
/// one first and take that side, and two that compute after they send
/// may stay on two workers, each finding its answer on its own. And
/// fork-join (`t = f()&; g(); >t`) spreads at `g`'s first yield check,
/// loop or recursive (`waiting`), which wakes an idle worker for `f` and
/// lets `g` run on. In a build preempted by signal, which has no yield
/// checks, a worker that switches to a fiber while others wait in its
/// slots wakes one (`spread`), and a maker that goes on computing hands
/// `f` on at the monitor's stop (`afterPreempt`). A worker that
/// searches also takes a fiber left in a busy worker's slot a while
/// (`stealNext`). Of the fibers one batch of a poller's events or of
/// timers makes ready, only the first takes the slot; the others go to
/// the ring (`Batch`). Outside the workers, `f` goes to the global queue.
pub const wake = if (preempt) wakeApart else wakeIn;

/// `wake` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn wakeApart(f: *Fiber) void {
    return wakeIn(f);
}

fn wakeIn(f: *Fiber) void {
    return wakeQueued(f, .woken);
}

/// `wakeIn` for a task just made that is not a fork (`spawn`). It
/// takes an empty slot as every fiber made ready does; when the slots
/// are full it takes the newest's slot and moves the newest to the
/// ring, until its maker has made `run_next_slots` tasks that so moved
/// one since the maker last slept in a wait (`Made.spills`);
/// after that, while every slot is full, it goes to the ring's tail
/// instead. A burst of tasks (`Tasks.add` in a loop) that starts with
/// the slots empty so fills them, swaps the newest as many times again,
/// and fills the ring after: past its eighth
/// task, one locked store a task where each took two, the slot's swap
/// and the push of the fiber it moved (the slot's line is pulled to and
/// fro by the workers searching), however often the workers searching
/// empty a slot meanwhile; and the workers woken for the burst steal
/// half the ring at once. Such a burst of up to eight tasks keeps its
/// first three and its newest in the slots, the rest in the ring: a
/// maker that waits for the burst in the order it made it, as Trig
/// waits for its checkers, finds the first in a slot and runs it on its
/// own worker (`handoff`), where thieves take a slot's fiber only once
/// every ring is empty (`stealNext`); when its first went to the ring,
/// a thief took it first, and the maker slept while its worker ran the
/// burst's newest. The newest is still in a slot, where a wait for it
/// takes it back (`Header.waitEnd`).
fn wakeMade(f: *Fiber) void {
    return wakeQueued(f, .made);
}

/// `wakeIn` for `f`: a fiber `woken`, a task just `made`, or a `fork`
/// just made (`Fiber.fork`, `spawn`), which is counted
/// (`Worker.queued_forks`) so the monitor can leave it to the slice.
inline fn wakeQueued(f: *Fiber, comptime kind: enum { woken, made, fork }) void {
    if (deterministic.*) return ready.append(std.heap.smp_allocator, f) catch rt.oom();
    countWake(f);
    defer if (builtin.is_test) {
        test_waking = .no;
    };
    const here = me();
    // A task just made is pinned here or nowhere (`pinHereIn`), and only
    // the running fiber makes one: never as this worker services its
    // timers and poller, or hands out what a batch made ready.
    if (kind != .woken and (builtin.is_test or builtin.optimize == .debug)) {
        std.debug.assert(f.home == null or f.home == here);
        if (here) |w| std.debug.assert(w.batch == .none and !w.servicing);
    }
    if (kind == .woken) if (f.home) |home| if (home != here) return wakeHome(f, home);
    const w = here orelse {
        global.push(f);
        return notifyNew();
    };
    if (kind == .fork) noteFork(w, f);
    // Read before a slot holds `f`: a worker may take it from there, run
    // it, and free it, as an actor's runner frees itself at its end.
    const pinned = f.home != null;
    if (kind == .woken and w.batch != .none and !pinned) {
        if (w.batch == .rest) {
            _ = w.ring.push(f);
            if (w.servicing) return notifyNew();
            if (keeps_short) {
                if (!w.short.batch_short) {
                    if (w.short.held_since.raw != 0) w.short.held_since.store(0, .monotonic);
                } else if (w.short.held_since.raw == 0) w.short.held_since.store(@intCast(nowNs()), .monotonic);
            }
            return countQuiet();
        }
        w.batch = .rest;
    }
    // Into the slot after the newest, which holds the oldest or nothing:
    // the oldest goes to the ring.
    var i = (w.lifo_head.raw +% 1) % run_next_slots;
    // Read on its owner's thread, which alone fills a slot: a fiber seen
    // here that a worker took meanwhile only sends this one to the ring.
    if (kind == .made and !pinned and w.lifo[i].raw != null) if (w.current) |maker| {
        if (maker.made.spills >= run_next_slots) {
            _ = w.ring.push(f);
            if (keeps_short and w.short.held_since.raw != 0) w.short.held_since.store(0, .monotonic);
            return notifyNew();
        }
        maker.made.spills += 1;
        // Into the newest's slot, which goes to the ring: the burst's
        // first tasks stay in the slots, where a maker that waits for
        // the burst in the order it made it finds the first and runs it
        // on its own worker (`handoff`), past the thieves, who take a
        // slot's fiber only once every ring is empty (`stealNext`).
        i = w.lifo_head.raw;
    };
    w.lifo_head.store(i, .monotonic);
    if (w.lifo[i].swap(f, .seq_cst)) |b| {
        if (b.home != null) w.pinned.push(b) else {
            _ = w.ring.push(b);
            if (keeps_short and w.short.held_since.raw != 0) w.short.held_since.store(0, .monotonic);
            return notifyNew();
        }
    }
    if (pinned or w.current == null or (kind == .woken and w.servicing)) {
        if (w.current == null) w.quiet_fill = true;
        return countQuiet();
    }
    // A task made into an empty slot, its maker running on, wakes a
    // sleeping worker when none looks, which takes it from the slot
    // (`stealNext`), as Go's `newproc` calls `wakep` (`wakeForMade`).
    if (kind == .made) wakeForMade(w.current.?);
    // After the slot is filled, so a worker that cleared `waiting` either
    // sees the slot full or sees the flag clear here (`takeWaiting`).
    if (waiting.load(.seq_cst) == 0) waiting.store(1, .monotonic);
}

/// For a task just made into an empty "run next" slot by `maker`, which
/// runs on (`wakeQueued`): wake one sleeping worker, as Go's `newproc`
/// calls `wakep`, unless no worker sleeps, `maker` woke one lately
/// (`made_wake_every`), or `maker` ran a task of its own itself since it
/// last slept in a wait (`Made.quiet`). The woken worker takes the
/// task from the slot after `steal_next_after`, so a task made and waited
/// for at once still runs on its maker's worker by handoff, and, once it
/// finds work, wakes the next while more waits (`loop`, `workPending`): a `par` call's
/// helpers, a burst of `Tasks.add`, or two tasks made back to back
/// (`wake.rig`'s `pair`, the second 16 µs after its making on the Mac)
/// spread from the first. Without it the task waits for its maker to
/// wait or reach a yield check, or for the monitor's stop, which, the
/// workers having slept, comes late or never: on the Mac a task made by
/// a fiber that computes on 3 ms starts as its maker waits, 3 ms late
/// (bench/tasks/wake.rig; 9 µs with the wake), Trig's early bind task
/// 0.1 to 1.8 ms late, and `par` on four workers, its helpers all in the
/// slots, runs on one worker until then (3.3 ms against 0.86).
///
/// A worker that searches keeps a maker from waking another, as in Go,
/// but it may have looked at the maker's slots already: the maker then
/// leaves a notice (`made_owed`) that the last searcher, once it stops
/// counting itself, and a worker about to sleep, read, and either finds
/// it and searches again (`loop`, `sleep`), or the maker sees no searcher
/// and wakes one itself; each side writes, then reads what the other
/// wrote, all sequentially consistent. The notice is left whether or not
/// `made_wake_every` lets the maker wake one, but not on the two paths
/// that never reach `wakeForMadeIdle`: while no worker sleeps, and for a
/// quiet maker.
///
/// So a task made into an empty slot, its maker running on, may wait
/// when no worker sleeps and the searchers missed it; when its maker
/// woke one within `made_wake_every`; or when its maker is quiet. It
/// then starts at the first of: its maker's wait (any wait frees the
/// worker, whose loop runs the slot); its maker's next yield check, in a
/// build with them (`claimWaiting`, `leftToIdle`); or the monitor's
/// stop, in a build preempted by signal, about a millisecond after the
/// task is made while a worker ran at the monitor's last look, up to
/// about 10 ms just after every worker idled (the monitor's period is
/// back to 1 ms only after a look, and its stop takes two). That stop
/// reaches only the program's own code: for a maker blocked in a foreign
/// call the monitor wakes a sleeping worker instead (`watchSlices`), and
/// while none sleeps, as with one worker, the task waits on.
/// `wake.rig`'s `strand` (a maker that runs a task of its own, computes
/// 300 µs, then makes one) shows the wait: 3 ms, its maker's.
///
/// One wake per `made_wake_every`, by the monitor's clock
/// (`madeWakeStamp`): a kick costs the maker a system call,
/// about 3 µs on the Mac, and a maker that makes a task between
/// stretches of its own work, each taken by a worker that sleeps in
/// between (bench/tasks `produce`), woke one a task and ran 12% slower.
/// Once it sleeps in a wait (`commitWaitIn`) its next task may wake one
/// at once; a wait by handoff or inline, as a task made and waited for at
/// once takes, does not count, so such a loop kicks at most once in
/// `made_wake_every`.
///
/// A maker that took back a task it waits for, not a fork, before any
/// worker started it (`handoff`), is quiet until it next sleeps in a wait
/// (`commitWaitIn`, or `handoff` when the task it runs stops): its tasks
/// wake no worker and leave no notice, checked inline (`Made.quiet`), on
/// the guess that it waits for what it makes soon and runs it itself.
/// Where the guess is wrong, the task waits as above. In `wake.rig`'s
/// `moved` and `call` loops only the first task after each sleep calls
/// `wakeForMadeIdle`; with every task calling it they ran 3.5% slower on
/// pup. A quiet maker's task reads its maker's byte and no more, and the
/// take-back writes that byte in the store that ends the maker's burst
/// (`Made`). Any other maker's reads the sleepers' count too.
///
/// Forks (`Fiber.fork`: a task whose record the compiler put in its
/// maker's frame, waited for there, never an actor's method) are left
/// out, as `chain`'s are: the monitor spreads forks over idle workers
/// (`watchSlices`). So is a fiber woken into a slot, which its waker most
/// often waits for soon after, as two tasks that answer each other do
/// (`wake`).
inline fn wakeForMade(maker: *Fiber) void {
    if (maker.made.quiet) return;
    if (sleepers.count.load(.seq_cst) == 0) return;
    @call(.never_inline, wakeForMadeIdle, .{maker});
}

fn wakeForMadeIdle(maker: *Fiber) void {
    // The notice first, whatever the bound: it costs no system call, and a
    // searcher that passed the slot, the one woken last among them, must
    // look again.
    if (made_owed.load(.seq_cst) == 0) made_owed.store(1, .seq_cst);
    if (searching.load(.seq_cst) != 0) return;
    if (maker.made_woke != 0) {
        if (madeWakeStamp() -% maker.made_woke < made_wake_every) return;
        maker.made_woke = 0;
    }
    if (wakeOne()) maker.made_woke = madeWakeStamp();
}

/// The unit of `Fiber.made_woke`: 2^20 ns, about 1 ms. A byte of them
/// wraps every 268 ms, when a maker whose last wake was that long ago is
/// held back again, for `made_wake_every` units, or 3 where its stamp is
/// 1, which stands for 0 too.
const made_wake_shift = 20;

/// How many units after a maker's wake its next task made may wake
/// another: 2, so 1 to 2 ms by the monitor's clock, which may lag.
const made_wake_every: u8 = 2;

/// The time for `Fiber.made_woke`, never 0: the monitor's clock as it
/// last looked (`monitor_now`), one load and no system call, where a
/// read of the clock on every task made while a worker slept made
/// `wake.rig`'s `moved` and `call` loops 11% slower. With no monitor (a
/// build with yield checks, whose checks wake a worker for the task
/// instead) it stands still, and only a wait lets a maker wake again.
fn madeWakeStamp() u8 {
    const t: u8 = @truncate(@as(u64, @bitCast(monitor_now.load(.monotonic))) >> made_wake_shift);
    return @max(t, 1);
}

/// The monotonic clock as the monitor last looked (`watchSlices`): every
/// millisecond while a worker runs.
var monitor_now_var: OnLine(i64) = .{};
const monitor_now = split.cell(&monitor_now_var, "sched.monitor_now");

/// Set by a maker whose task, made into a slot, woke no worker because one
/// searched (`wakeForMade`); taken by the last searcher as it stops, and
/// by a worker about to sleep, which then search again (`takeMadeOwed`).
var made_owed_var: Flag = .{};
const made_owed = split.cell(&made_owed_var, "sched.made_owed");

/// Whether a made task's notice stood, clearing it, and a fiber still
/// waits in some worker's "run next" slots: read after the reader stopped
/// counting itself as searching, or listed itself asleep. A maker that
/// makes tasks and waits for each at once, as an actor's calls made as
/// tasks do, leaves a notice at each while a worker searches, and the
/// task is gone by the time the notice is read: a reader that searched
/// again for each never slept, and on one CPU held it from the maker.
/// A notice outlives the wake its maker then made, since it is written
/// before the maker reads `searching`, as the handshake needs: the woken
/// worker, the last searcher, takes it and may search once more while a
/// slot holds a fiber, even one unrelated, about 3 µs. A test's
/// `runMain` leaves it as the last run left it, which costs one look.
fn takeMadeOwed() bool {
    if (made_owed.load(.seq_cst) == 0 or made_owed.swap(0, .seq_cst) == 0) return false;
    for (workersNow()) |*v| if (nextHeld(v, .seq_cst)) return true;
    return false;
}

/// Where a worker puts the fibers one batch makes ready: the events of
/// a look or a wait in a poller, or the timers it fires, as it looks for
/// work or at a task's end. The first goes to its "run next" slot, which
/// it runs next; the others go to its ring, which a worker woken for them
/// steals from at once, where in a slot each would wait out
/// `stealNext`'s 3 µs. They wake no worker as they are queued: the worker
/// wakes one as it switches to the first (`spread`), once it is off the
/// sleepers' list, so it does not wake itself, as Go readies a poll's
/// list and starts idle processors for it, and Tokio keeps the first task
/// its driver wakes for its LIFO slot. A busy worker's batch, at a yield
/// check or a preemption stop (`serviceBusy`), goes to its ring whole,
/// and wakes a worker for it at once (`notifyNew`), since the fiber it
/// stopped may run on. A batch opened
/// within another (`service`'s look within its timers', a look at each
/// poller as a worker goes to sleep) is part of it. A fiber that another
/// makes ready, or that a single event wakes, takes the slot as before.
const Batch = enum(u8) { none, first, rest };

/// Open a batch on `w`, unless one is open: whether this opened it, so
/// that the call that opened it closes it (`endBatch`).
inline fn beginBatch(w: ?*Worker) bool {
    const v = w orelse return false;
    if (v.batch != .none) return false;
    v.batch = if (v.servicing) .rest else .first;
    return true;
}

inline fn endBatch(w: ?*Worker, opened: bool) void {
    if (opened) w.?.batch = .none;
}

/// Make `f` ready to run after the fibers already ready on this worker,
/// waking a sleeping worker only when other work waits here, ahead of
/// `f`, which one could take meanwhile: a fiber alone, as a lone task's
/// `task.check()` yields, runs again next.
const wakeLast = if (preempt) wakeLastApart else wakeLastIn;

/// `wakeLast` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn wakeLastApart(f: *Fiber) void {
    return wakeLastIn(f);
}

fn wakeLastIn(f: *Fiber) void {
    if (deterministic.*) return wakeIn(f);
    if (f.home) |home| return wakeHome(f, home);
    const w = me() orelse {
        global.push(f);
        return notify();
    };
    // Only these could another worker take: pinned fibers stay, and the
    // global queue's push wakes one itself.
    if (keeps_short and w.short.held_since.raw != 0) w.short.held_since.store(0, .monotonic);
    if (w.ring.push(f) or nextHeld(w, .monotonic)) notify();
}

/// Queue the pinned fiber `f` on its worker, and wake that worker if it
/// sleeps: it looks at its queue after it marks itself idle, and before
/// it sleeps in its poller (`sleep`).
fn wakeHome(f: *Fiber, home: *Worker) void {
    home.pinned.push(f);
    if (home != me() and home.idle.load(.seq_cst) != 0) home.poller.kick();
}

/// Pin the running fiber to its worker, and give the worker to pin a
/// task it makes to (`spawn`): what makes a task local. A local task
/// shares handles whose counts are not atomic with the task that made it,
/// so both stay on one thread from then on.
pub const pinHere = if (preempt) pinHereApart else pinHereIn;

/// `pinHere` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn pinHereApart() ?*Worker {
    return pinHereIn();
}

fn pinHereIn() ?*Worker {
    if (deterministic.*) return null;
    const w = me() orelse return null;
    w.current.?.home = w;
    return w;
}

/// Let other fibers run, then go on.
pub const yield = if (preempt) yieldApart else yieldIn;

noinline fn yieldApart() void {
    yieldIn();
}

fn yieldIn() void {
    stopIn(.{ .run = requeue });
}

fn requeue(f: *Fiber, _: ?*anyopaque) void {
    wakeLastIn(f);
}

/// In a deterministic run (`RIG_SEED`) of a build that sanitizes, let the
/// seed switch to another ready fiber here: between the last accesses of
/// a task's record that lies in its maker's frame (`tasks.Control.finish`,
/// `leave`). So a test's seeds try the orders of
/// formal/Models/FrameRecord.lean, and a write into a stack given back
/// faults (`releaseStack`). Nothing in any other build.
pub inline fn raceStep() void {
    if (comptime !rt.sanitize) return;
    if (!deterministic.* or current() == null) return;
    if (ready.items.len > 0 and random(2) == 0) yield();
}

/// A yield check of a loop (`rt.turn`): yield when other work waits
/// for this worker, in its "run next" slot or ring, or in the global
/// queue, or take work that waits for a busy one (`claimWaiting`). Work
/// a sleeping or searching worker can take is left to it. Its own forks
/// alone wait a slice, as the monitor leaves them (`ownWorkWaits`).
pub noinline fn tick() void {
    const w = me() orelse return;
    // Deterministic: computing costs virtual time, which wakes the fibers
    // whose timers it reaches, as a busy worker's check does, and the
    // seed decides whether to yield to ready work.
    if (deterministic.*) {
        computed();
        fireDue();
        if (ready.items.len > 0 and random(2) == 0) yield();
        return;
    }
    // Timers and the poller are serviced on the worker's stack, after a
    // stop, as a preempted fiber's are (`afterTick`): `Poller.poll`'s
    // frame is a task's deepest, and a check reaches it at most every
    // `poll_interval`.
    if (serviceNow(w)) return stopIn(.{ .run = afterTick });
    if (hasOwnWork(w)) {
        if (leftToIdle(w)) return;
        if (ownWorkWaits(w)) return yield();
        return;
    }
    if (waiting.load(.monotonic) != 0) claimWaiting(w);
}

/// Whether the work in `w`'s own queues waits for its running fiber, as a
/// yield check sees it: pinned fibers or the global queue's, a fiber in
/// any worker's slots or ring that is not a fork (`nonForkWaits`), or any
/// work while a worker sleeps or searches (`workersIdle`). Forks alone,
/// with every worker busy, wait for the slice, as the monitor leaves them
/// (`watchSlices`): a fork-join, whose own forks wait in its queues all
/// the time it runs, goes on depth first, and its waits take them back.
fn ownWorkWaits(w: *Worker) bool {
    if (w.pinned.count.load(.seq_cst) != 0 or global.count.load(.monotonic) != 0) return true;
    if (!nextHeld(w, .monotonic) and w.ring.isEmpty()) {
        w.forks_since = 0;
        return false;
    }
    if (workersIdle() or nonForkWaits()) return true;
    const now = nowNs();
    if (w.forks_since == 0) {
        w.forks_since = now;
        return false;
    }
    if (now - w.forks_since < fork_slice) return false;
    w.forks_since = 0;
    return true;
}

/// How long forks alone wait in a worker's queues before its yield checks
/// yield to them: the monitor's slice.
const fork_slice: i96 = 10 * std.time.ns_per_ms;

/// Whether a fiber that is not a fork waits in some worker's slots or
/// ring: more fibers wait there than forks do (`Worker.queued_forks`). A
/// fork stolen before it starts is counted queued where it was made and
/// started where it runs. Every count queued is read before every count
/// started, so a fork queued and started between the reads counts as
/// waiting at least, and the fibers are counted last, so one stolen
/// meanwhile is counted at most once.
fn nonForkWaits() bool {
    const ws = workersNow();
    var forks_queued: u32 = 0;
    var forks_started: u32 = 0;
    var fibers: u32 = 0;
    for (ws) |*v| forks_queued +%= v.queued_forks.load(.monotonic);
    for (ws) |*v| forks_started +%= v.started_forks.load(.monotonic);
    for (ws) |*v| fibers += queuedCount(v);
    const forks_waiting: i64 = @as(i32, @bitCast(forks_queued -% forks_started));
    return @as(i64, fibers) > forks_waiting;
}

/// Whether a worker sleeps or searches: one could take the work that
/// waits, forks included, so a fiber is hurried for them as for any
/// work (`watchSlices`, `ownWorkWaits`).
fn workersIdle() bool {
    return sleepers.count.load(.seq_cst) != 0 or searching.load(.seq_cst) != 0;
}

/// On the worker's stack, after a yield check's stop (`tick`): service
/// the worker's timers and poller (`serviceBusy`), then go on as the
/// check would: behind the work that waits (`yield`), or else run `f`
/// again next, from the worker's newest "run next" slot (`wakeIn`).
fn afterTick(f: *Fiber, _: ?*anyopaque) void {
    const w = me().?;
    serviceBusy(w);
    if (yieldsAfterService(w)) wakeLastIn(f) else wakeIn(f);
}

/// Whether a check of the busy worker `w` has timers due or its poller to
/// look at (`serviceBusy`). It reads the clock only when `w` holds a timer
/// or a descriptor, so a loop that holds neither pays two loads.
fn serviceNow(w: *Worker) bool {
    const due = w.timers.due.load(.monotonic);
    const polls = busyPoller(w).count.load(.monotonic) != 0;
    if (due == no_due and !polls) return false;
    const now = nowNs();
    return due <= now or (polls and now - w.polled_at >= poll_interval);
}

/// What a check decides on the worker's stack once it has serviced the
/// worker (`afterTick`, `afterPreempt`): whether the stopped fiber goes
/// behind the work that waits, for this worker or for another busy one,
/// taken into this worker's ring (`stealWaiting`), as `tick` and
/// `claimWaiting` decide on the fiber's stack.
fn yieldsAfterService(w: *Worker) bool {
    if (hasOwnWork(w)) return !leftToIdle(w);
    if (waiting.load(.monotonic) == 0 or !takeWaiting(w) or !othersWait(w)) return false;
    if (leftToIdle(w)) {
        waiting.store(1, .monotonic);
        return false;
    }
    return stealWaiting(w);
}

/// Whether work that waits on the busy worker `w`, or for any busy one
/// (`claimWaiting`), is left to a worker with nothing to do, which is woken for it, rather
/// than displacing the fiber running here: so a task that makes tasks
/// goes on running while idle workers take them, as Go's `go` leaves its
/// maker running and wakes an idle processor. Only while they keep up,
/// with no more than the fiber in `w`'s "run next" slot waiting here: a
/// burst of tasks that fills its ring runs here, where its maker waits
/// for it, cheaper than spread over cores. Not when every worker is busy,
/// nor for pinned work, which only `w` may run. A worker woken or looking
/// may miss a fiber in a "run next" slot, which no sleeper looks in
/// (`takeWaiting`): a loop's next check sees it still there, and a check
/// that took `waiting`'s notice to leave it sets the notice again, so the
/// next check wakes one again or yields to it.
fn leftToIdle(w: *Worker) bool {
    if (w.pinned.count.load(.seq_cst) != 0 or !w.ring.isEmpty()) return false;
    if (searching.load(.seq_cst) != 0) return true;
    if (sleepers.count.load(.seq_cst) == 0) return false;
    notify();
    return true;
}

/// How often at most a busy worker's yield checks look at its poller: a
/// look is a system call, and a descriptor's readiness waits this long
/// at worst while every worker computes.
const poll_interval: i96 = 250 * std.time.ns_per_us;

/// The service of the busy worker `w` at a yield check or a preemption
/// stop, on the worker's stack (`afterTick`, `afterPreempt`): wake the
/// fibers whose timers are due on it, and those its poller's events make
/// ready, looking at the poller at most every `poll_interval`.
fn serviceBusy(w: *Worker) void {
    const due = w.timers.due.load(.monotonic);
    const p = busyPoller(w);
    const polls = p.count.load(.monotonic) != 0;
    if (due == no_due and !polls) return;
    w.servicing = true;
    defer w.servicing = false;
    const opened = beginBatch(w);
    defer endBatch(w, opened);
    const now = nowNs();
    if (due <= now) _ = w.timers.fire(now);
    if (polls and now - w.polled_at >= poll_interval) {
        w.polled_at = now;
        _ = p.poll(0);
    }
}

/// The poller a busy worker's turns look at (`service`, `serviceBusy`):
/// its own, or on the Mac worker 0's, which holds every descriptor
/// (`one_poller`). So while every worker is busy, each one's checks look
/// at the descriptors as they looked at its own, and worker 0 computing
/// without a check, in a recursion, holds none of them back. A look
/// takes the poller's lock only when it is free (`Poller.pollEvents`),
/// so it never waits on another's.
inline fn busyPoller(w: *Worker) *Poller {
    return if (one_poller) &all_workers.*[0].poller else &w.poller;
}

/// A waiting point of the running fiber (`rt.checkStop`), in a build with
/// signal preemption: if a signal found the fiber outside the program's
/// code or under a lock since its last one (`Pre.owed`), run the yield
/// check that signal asked for. A task that spends its time in system
/// calls and the runtime, as a loop of `file.read` does, is rarely
/// stopped in its own code, and without this held its worker, and the
/// timers due on it, for seconds. Every call that reaches the file
/// system or a socket begins at a waiting point.
pub noinline fn atWaitingPoint() void {
    if (!preempt) return;
    const w = me() orelse return;
    const p = preOf(w);
    if (p.no_preempt != 0 or !p.owed.swap(false, .monotonic)) return;
    _ = owing.fetchSub(1, .monotonic);
    tick();
}

/// A slow path of the runtime's, the allocator's or a List's growth, about
/// to return to `at`, in a build with signal preemption: if `at` is in
/// the program's code, where a signal may stop the fiber at any
/// instruction, run the yield check a signal left owed there
/// (`atWaitingPoint`). A loop that allocates spends its time in the
/// runtime, where signals stop nothing. Anywhere else the caller may hold
/// the worker's state, so nothing runs. Called only on those rare paths.
pub noinline fn settleAt(at: usize) void {
    if (!preempt or owing.load(.monotonic) == 0 or !inCode(at)) return;
    atWaitingPoint();
}

/// A recursive call that saw `waiting` set (`rt.tickCall`).
pub noinline fn tickCall() void {
    @branchHint(.cold);
    const w = me() orelse return;
    claimWaiting(w);
}

/// Clear `waiting`, if no other check has, and yield to the work that
/// waits: this worker's own, or half of another's ring, stolen as a
/// searching worker would.
fn claimWaiting(w: *Worker) void {
    if (!takeWaiting(w)) return;
    // Left to an idle worker, the notice stands: the fiber waits in a
    // slot no sleeper looks in, and only `waiting` keeps it in sight
    // (`takeWaiting`) until a worker takes it. A notice of work already
    // gone, as a task made and handed its worker at once leaves, ends
    // here.
    if (!hasOwnWork(w) and !othersWait(w)) return;
    if (leftToIdle(w)) return waiting.store(1, .monotonic);
    if (hasOwnWork(w)) {
        if (ownWorkWaits(w)) yield();
    } else if (stealWaiting(w)) yield();
}

/// Take into `w`'s ring work that waits for another busy worker, as
/// `claimWaiting` does: half of another's ring, or the fiber in another's
/// "run next" slot; whether any was taken. A preempted fiber's
/// (`afterPreempt`), which then holds the fiber rather than yield.
fn stealWaiting(w: *Worker) bool {
    const ws = workersNow();
    if (ws.len < 2) return false;
    for (ws) |*v| {
        if (v == w) continue;
        if (w.ring.stealFrom(&v.ring)) |f| {
            w.stole += 1;
            _ = w.ring.push(f);
            return true;
        }
    }
    for (ws) |*v| {
        if (v == w) continue;
        if (takeNext(v)) |f| {
            _ = w.ring.push(f);
            return true;
        }
    }
    return false;
}

/// Whether work waits in a busy worker's queues other than `w`'s: its
/// "run next" slot or its ring.
fn othersWait(w: *Worker) bool {
    for (workersNow()) |*v| {
        if (v != w and (nextHeld(v, .monotonic) or !v.ring.isEmpty())) return true;
    }
    return false;
}

fn hasOwnWork(w: *Worker) bool {
    return nextHeld(w, .monotonic) or !w.ring.isEmpty() or w.pinned.count.load(.seq_cst) != 0 or global.count.load(.monotonic) != 0;
}

// -----------------------------------------------------------------------------
// Preemption
// -----------------------------------------------------------------------------
//
// A program built to be preempted has no yield checks
// (`rt.preempt`): a monitor thread looks at the workers every `Monitor`
// period, and one that has run the same fiber for a slice while other
// work waits for it, or whose timers are due or whose poller holds
// events, gets SIGURG. Its handler stops the fiber only where that is
// safe: the program counter in the program's own code (`preempt_section`,
// which the compiler puts every function of Rig source in), on a stack
// with room for the trampoline. It then makes the fiber return into
// `preemptEntry`, as if called there: the trampoline saves every
// register the interrupted code may hold, the flags, and the vector and
// x87 state, and switches to the worker's own stack (`preemptSwitch`),
// where `afterPreempt` runs what `tick` would and puts the fiber in the
// global queue, or runs it again next; when the fiber runs again, the
// trampoline returns to the instruction it stopped at with all of them
// restored. So a stop needs only the trampoline's save on the fiber's
// stack (`preempt_room`).
//
// Any worker may take a fiber stopped so: the program's own code keeps
// nothing of its worker in a register, since the scheduler's code that
// reads its worker is never inlined into it (`current`,
// `mustNotBeInCode`), and the thread-local it reads (`rt.task`'s) is used
// only outside every fiber. A program that makes a local task is not
// built to be preempted (`bin/rig` keeps its yield checks): local tasks
// share counts that are not atomic and take turns at their waits and
// yield checks, where none is half-changed.

/// Whether this build can be preempted by signal:
/// a target whose signal context and trampoline are written here, and
/// LLVM's backend, whose assembler takes the trampoline (Zig's own x86_64
/// backend, which a debug build for Linux uses, takes neither `xsave`
/// nor `ret $n`): Linux on x86-64, and macOS on arm64 with x15 reserved
/// (`+reserve_x15`, which `bin/rig` passes), the register the trampoline
/// returns by, since no arm64 instruction branches to an address in
/// memory. Elsewhere a program built so keeps its yield checks.
pub const preempt_built = builtin.zig_backend == .stage2_llvm and switch (builtin.cpu.arch) {
    .x86_64 => builtin.os.tag == .linux,
    .aarch64 => builtin.os.tag == .macos and std.Target.aarch64.featureSetHas(builtin.cpu.features, .reserve_x15),
    else => false,
};

/// The section of the program's own code, the only code a signal stops a
/// task in.
pub const preempt_section = if (builtin.object_format == .macho) "__TEXT,__rig_text" else "rig_text";

const preempt = rt.preempt;
/// Whether the program is built to be preempted, for alloc.zig's locks.
pub const preempting = preempt;

/// The bounds of `preempt_section` as the linker left it, on ELF: the
/// symbols it defines, weak, since a program all of whose code the
/// optimizer inlined into the runtime's has no such section, and is
/// never stopped. Mach-O's linker defines none.
const code_start = if (preempt and !macho) @extern(?*const u8, .{ .name = "__start_rig_text", .linkage = .weak }) else {};
const code_end = if (preempt and !macho) @extern(?*const u8, .{ .name = "__stop_rig_text", .linkage = .weak }) else {};
const macho = builtin.object_format == .macho;

/// Where the program's own code lies in the loaded image, which
/// `findCode` reads before any other thread starts: one range, the
/// section, unless BOLT laid the executable out again, which moves the
/// program's functions into sections of its own, or, on the Mac, Zig's
/// linker folded the section into `__text`, a run for each object
/// (`CodeWord`).
const CodeRanges = struct { n: usize = 0, at: [max_code_ranges][2]usize = @splat(.{ 0, 0 }) };
const code_word_file = @import("code_word.zig");
const max_code_ranges = code_word_file.max_ranges;
var code_ranges_var: CodeRanges = .{};
const code_ranges = split.cell(&code_ranges_var, "sched.code_ranges");

inline fn inCode(pc: usize) bool {
    const c = code_ranges;
    for (c.at[0..@min(c.n, max_code_ranges)]) |r| {
        if (pc >= r[0] and pc < r[1]) return true;
    }
    return false;
}

/// The ranges of the program's own code that `bin/rig` writes after the
/// link (code_word.zig), in an executable BOLT laid out again
/// (src/bolt.zig, `seal`) or one linked on the Mac (src/macho_seal.zig).
/// BOLT moves the functions it lays out into new sections, `.text` and
/// `.text.cold`, leaves the rest where they were, and rewrites the
/// linker's bounds of `preempt_section` as if they named functions; it
/// lays out only the program's functions, so the new sections hold
/// nothing else. Zig's Mach-O linker folds `preempt_section` into
/// `__text`, where each object's functions of the section lie together
/// after its other code: a range for each object, cut wherever another
/// symbol lies among them. On ELF `bin/rig` finds the word by its magic;
/// on Mach-O it is alone in a section of its own. `n` of zero, as it is
/// built, means the linker's bounds, or the Mach-O section, stand.
const CodeWord = code_word_file.CodeWord;
const code_word: *CodeWord = if (macho) &MachoWord.word else &ElfWord.word;
const word_built: CodeWord = .{ .magic = code_word_file.magic.*, .n = 0, .self = 0, .at = @splat(.{ 0, 0 }) };
const MachoWord = struct {
    var word: CodeWord linksection(code_word_file.macho_segment ++ "," ++ code_word_file.macho_section) = word_built;
};
const ElfWord = struct {
    var word: CodeWord = word_built;
};

extern "c" fn getsectiondata(header: *const anyopaque, segment: [*:0]const u8, section: [*:0]const u8, size: *c_ulong) ?[*]const u8;
extern "c" fn _dyld_get_image_header(image: u32) ?*const anyopaque;

/// Read where the loaded image holds the program's own code: the ranges
/// `bin/rig` wrote after the link (`CodeWord`), else, on ELF, the
/// linker's bounds of `preempt_section`, and on Mach-O, where the
/// executable, dyld's first image, holds the section. It runs as `main` starts (`runMain`),
/// before any other thread: the bounds are words, and a worker that read
/// them as they were written could see an old low bound of 0 with a new
/// high one, and take every address below the section, the scheduler's
/// own, for the program's (`mustNotBeInCode`).
fn findCode() void {
    if (std.debug.runtime_safety and started.*) @panic("rig: the program's code section was looked for after the workers started");
    if (macho) findSection() else findRanges();
}

fn findSection() void {
    const c = code_ranges;
    c.n = 0;
    // Read through a volatile pointer: the word is written after the link.
    const word: *volatile CodeWord = code_word;
    if (word.n != 0) return fromWord(word);
    const header = _dyld_get_image_header(0) orelse return;
    var size: c_ulong = 0;
    const at = getsectiondata(header, "__TEXT", "__rig_text", &size) orelse return;
    c.at[0] = .{ @intFromPtr(at), @intFromPtr(at) + size };
    c.n = 1;
}

fn findRanges() void {
    const c = code_ranges;
    c.n = 0;
    // Read through a volatile pointer: the word is written after the link.
    const word: *volatile CodeWord = code_word;
    const n: usize = @intCast(@min(word.n, max_code_ranges + 1));
    if (n == 0) {
        if (@intFromPtr(code_start) >= @intFromPtr(code_end)) return;
        c.at[0] = .{ @intFromPtr(code_start), @intFromPtr(code_end) };
        c.n = 1;
        return;
    }
    fromWord(word);
}

/// The ranges `bin/rig` wrote (`CodeWord`), each moved by as much as the
/// word was where the executable is loaded.
fn fromWord(word: *volatile CodeWord) void {
    const c = code_ranges;
    const n: usize = @intCast(@min(word.n, max_code_ranges + 1));
    // A word no `bin/rig` wrote, from any other tool's hands, stops nothing.
    if (n > max_code_ranges or word.self == 0) return;
    const moved = @intFromPtr(word) -% @as(usize, @intCast(word.self));
    for (0..n) |i| {
        const lo: usize = @intCast(word.at[i][0]);
        const hi: usize = @intCast(word.at[i][1]);
        if (lo >= hi) return;
        c.at[i] = .{ lo +% moved, hi +% moved };
    }
    c.n = n;
}

/// What preemption keeps for each worker, beside its `Worker`, which
/// stays as it is in a program not built to be preempted.
var preempt_states_var: [max_workers]Preempt = @splat(.{});
const preempt_states = split.cell(&preempt_states_var, "sched.preempt_states");

/// How many workers owe a yield check (`Preempt.owed`): what `settleAt`
/// reads first, one load of a word no worker writes until a signal leaves
/// a check owed, so a slow path that finds none owed pays nothing more.
var owing_var: Flag = .{};
const owing = split.cell(&owing_var, "sched.owing");

/// A signal left the yield check it asked for owed on `w`.
fn owe(w: *Worker) void {
    // A flag the worker's own thread sets and clears, not a lock:
    // uncounted for preemption.
    if (!preOf(w).owed.swap(true, .monotonic)) _ = owing.fetchAdd(1, .monotonic);
}

inline fn preOf(w: *const Worker) *Preempt {
    return &preempt_states[(@intFromPtr(w) - @intFromPtr(all_workers.*.ptr)) / @sizeOf(Worker)];
}

/// What preemption keeps for a worker.
const Preempt = struct {
    /// Its thread, to signal (`rt.threadId`). Each worker's begins a
    /// cache line, as a `Worker` does.
    tid: usize align(std.atomic.cache_line) = 0,
    /// How many fibers it has started running: the monitor sees it run
    /// one fiber for as long as this stays the same.
    runs: std.atomic.Value(u32) = .init(0),
    /// Fibers it preempted, and the signals the monitor sent it.
    preempts: u64 = 0,
    signals: std.atomic.Value(u64) = .init(0),
    /// Signals that found the program counter outside the program's code,
    /// or too little stack for the trampoline.
    outside: u64 = 0,
    cramped: u64 = 0,
    /// Signals that found the stack pointer off the alignment the
    /// trampoline keeps (`onPreempt`): stopped on x86-64, declined on
    /// arm64.
    unaligned: u64 = 0,
    /// The stack pointer the last signal stopped a fiber at, and the most
    /// any stop then took of the fiber's stack, from there to the switch
    /// to the worker's stack: what `preempt_room` has to hold
    /// (test/cli/preempt.sh).
    stopped_sp: usize = 0,
    deepest: usize = 0,
    /// Held while the monitor signals its thread, and as the thread
    /// leaves, which clears `tid` (`leavePreempt`): a thread is never
    /// signaled once it has ended.
    signaling: SpinLock = .{},
    /// Locks it holds (`holdOff`): while any is held, no signal stops
    /// the fiber holding it.
    no_preempt: u32 = 0,
    held_off: u64 = 0,
    /// A signal found the fiber outside the program's code or under a
    /// lock, so the yield check it asked for is owed: the fiber's next
    /// waiting point runs it (`atWaitingPoint`). Set and cleared on the
    /// worker's own thread, by the handler and by the fiber.
    owed: std.atomic.Value(bool) = .init(false),
    /// Where the last signals it declined found the fiber, in turn, for
    /// `RIG_SCHED_STATS=1` to name: a long wait for a stop is traced to
    /// the function that held it (test/cli/preempt_cover.sh).
    declined_at: [8]usize = @splat(0),
    declined_n: u32 = 0,
};

/// Note that `w`, on its own thread, queues on its own slots or ring the
/// fork `f` it just made (`Worker.queued_forks`). A fork is queued once
/// before it starts.
inline fn noteFork(w: *Worker, f: *Fiber) void {
    f.counted = true;
    w.queued_forks.store(w.queued_forks.raw +% 1, .monotonic);
}

/// Note that `w`, on its own thread, starts `f`: if it is a fork counted
/// queued (`noteFork`), count it started. Any other fiber pays one load.
inline fn noteStarted(w: *Worker, f: *Fiber) void {
    if (!f.counted) return;
    f.counted = false;
    w.started_forks.store(w.started_forks.raw +% 1, .monotonic);
}

/// How many fibers wait in `w`'s "run next" slots and ring, as the
/// monitor reads them from its own thread (`watchSlices`): a moment's
/// count, which a steal under way may leave a few off.
fn queuedCount(w: *Worker) u32 {
    var n: u32 = @min(w.ring.tail.load(.monotonic) -% w.ring.head.load(.monotonic), Ring.size);
    inline for (&w.lifo) |*slot| n += @intFromBool(slot.load(.monotonic) != null);
    return n;
}

/// Note that a signal to `w` was declined at `pc`.
fn declined(w: *Worker, pc: usize) void {
    const pre = preOf(w);
    pre.declined_at[pre.declined_n % pre.declined_at.len] = pc;
    pre.declined_n +%= 1;
}

/// A lock is taken on this thread: no signal stops its fiber until it is
/// let go (`holdOn`). Every spin lock and the output lock count. The
/// optimizer may inline a lock's code into the program's own
/// (`preempt_section`); the count goes through this call, never inlined,
/// to this thread's worker, and a lock is never held across a switch, so
/// it is taken and let go on one thread.
pub noinline fn holdOff() void {
    if (!preempt) return;
    if (me_slot().*) |w| preOf(w).no_preempt += 1;
}

/// A lock `holdOff` counted is let go.
pub noinline fn holdOn() void {
    if (!preempt) return;
    if (me_slot().*) |w| preOf(w).no_preempt -|= 1;
}

/// The signal the monitor stops a fiber by. SIGURG, as Go's: the system
/// sends it only to a process that asks for out-of-band data, and a
/// program that does not handle it ignores it.
const preempt_signal: std.posix.SIG = .URG;

/// The room below the stack pointer a stop needs on the fiber's stack:
/// the red zone, the stopped instruction's address and, on x86-64, the
/// 16-byte boundary below it that the trampoline starts at with its two
/// words (`onPreempt`), the trampoline's save of the registers, and the few
/// frames that switch to the worker's stack (`preemptSwitch`, `stopIn`,
/// `switchTo`), which decides there (`afterPreempt`). A debug build's
/// frames are larger, and `RIG_PREEMPT_TRACE`'s walk runs on the fiber's
/// stack, so those keep the old 32 KiB.
const trampoline_room: usize = switch (builtin.cpu.arch) {
    .x86_64 => 136 + 32 + 96 + 64 + std.mem.alignForward(usize, vector_state.size, 64),
    .aarch64 => 144 + 720,
    else => 0,
};
const preempt_room: usize = if (builtin.mode == .debug) 32 << 10 else trampoline_room + (2 << 10);

fn installPreempt() void {
    const act: std.posix.Sigaction = .{
        .handler = .{ .sigaction = onPreempt },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.SIGINFO | std.posix.SA.ONSTACK | std.posix.SA.RESTART,
    };
    std.posix.sigaction(preempt_signal, &act, null);
}

/// Linux x86-64's `ucontext_t`, as far as its registers: the general
/// registers start at byte 40, the stack pointer 15th and the program
/// counter 16th of them (`REG_RSP`, `REG_RIP`).
const linux_rsp = 40 + 15 * 8;
const linux_rip = 40 + 16 * 8;

/// macOS arm64's `ucontext_t`: a pointer to its machine context at byte
/// 48, whose registers x0-x28, fp, lr and sp start at byte 16 and whose
/// pc follows them, at 272 (<sys/_types/_ucontext.h>,
/// <mach/arm/_structs.h>). The target is arm64, not arm64e: the pc and
/// sp there are plain addresses, unsigned.
const darwin_mcontext = 48;
const darwin_fp = 16 + 29 * 8;
const darwin_sp = 16 + 31 * 8;
const darwin_pc = 16 + 32 * 8;

/// The red zone below the stack pointer, which the code a signal stops
/// may use and the trampoline steps over: 128 bytes on both targets.
const red_zone = 128;

/// SIGURG: stop the running fiber where it is, if it is safe to, by
/// making it call `preemptEntry`. Async-signal-safe: it reads this
/// thread's worker and the fiber's stack bounds, and writes one word on
/// the fiber's stack below its red zone.
fn onPreempt(_: std.posix.SIG, _: *const std.posix.siginfo_t, ctx: ?*anyopaque) callconv(.c) void {
    const uc: [*]u8 = @ptrCast(ctx orelse return);
    const w = me_slot().* orelse return;
    const f = w.current orelse return;
    const regs: [*]u8 = if (macho) @as(*const [*]u8, @ptrCast(@alignCast(uc + darwin_mcontext))).* else uc;
    const pc_at: *usize = @ptrCast(@alignCast(regs + if (macho) darwin_pc else linux_rip));
    const sp_at: *usize = @ptrCast(@alignCast(regs + if (macho) darwin_sp else linux_rsp));
    const pc = pc_at.*;
    const sp = sp_at.*;
    if (!inCode(pc)) {
        preOf(w).outside += 1;
        declined(w, pc);
        owe(w);
        return;
    }
    if (preOf(w).no_preempt != 0) {
        preOf(w).held_off += 1;
        declined(w, pc);
        owe(w);
        return;
    }
    // Room for the trampoline above the guard, and this handler on its
    // own stack, not below the fiber's stack pointer.
    const guard = f.state.stack_guard;
    const here = @frameAddress();
    const room: usize = if (preempt_trace) 32 << 10 else preempt_room;
    if ((guard.hi != 0 and sp < guard.hi + room) or (here < sp and here > sp -| (8 << 20))) {
        preOf(w).cramped += 1;
        return;
    }
    // The stopped instruction's address below the red zone, as a call
    // would leave it. On arm64, a frame record just below the stack
    // pointer, the stopped frame pointer then the stopped pc, as if the
    // stopped instruction had called the trampoline; the 16 bytes of the
    // red zone it covers are kept in a slot below the red zone, which the
    // trampoline puts back as it returns (`preemptEntryArm`). The stack
    // pointer there is a multiple of 16 wherever code uses it; a stop at
    // one that is not is declined.
    //
    // On x86-64 the stopped stack pointer may be any address: a function
    // that calls none may move it by any count of bytes (a debug build's
    // `sub $20, %rsp` for five 4-byte locals). The address goes at
    // `ret`, 136 bytes below it and as aligned as it is, where the
    // trampoline's last `retq $128` takes it and leaves the stack pointer
    // exactly where it was stopped. The trampoline itself starts at the
    // 16-byte boundary below, on two words: `ret`, which it pops into the
    // stack pointer before that return, and the address again, aligned,
    // where an unwinder reads it (`preemptEntryX86`).
    if (builtin.cpu.arch == .aarch64) {
        if (sp % 16 != 0) {
            preOf(w).unaligned += 1;
            declined(w, pc);
            owe(w);
            return;
        }
        const ret = sp - red_zone - 16;
        const record: *[2]usize = @ptrFromInt(sp - 16);
        @as(*[2]usize, @ptrFromInt(ret)).* = record.*;
        record.* = .{ @as(*const usize, @ptrCast(@alignCast(regs + darwin_fp))).*, pc };
        sp_at.* = ret;
    } else {
        const ret = sp - red_zone - 8;
        const entry = std.mem.alignBackward(usize, ret, 16) - 16;
        if (sp % 8 != 0) preOf(w).unaligned += 1;
        @as(*align(1) usize, @ptrFromInt(ret)).* = pc;
        @as(*[2]usize, @ptrFromInt(entry)).* = .{ ret, pc };
        sp_at.* = entry;
    }
    pc_at.* = @intFromPtr(&preemptEntry);
    preOf(w).stopped_sp = sp;
}

/// The vector and x87 state the trampoline saves: by `xsave`, x87, SSE,
/// and, as the target has them, AVX's upper halves and AVX-512's masks
/// and registers (components 0, 1, 2, 5, 6, 7, at their standard
/// offsets); by `fxsave`, x87 and SSE alone.
const vector_state: struct { size: usize, mask: u32, save: []const u8, restore: []const u8 } = blk: {
    if (!preempt) break :blk .{ .size = 0, .mask = 0, .save = "", .restore = "" };
    const has = std.Target.x86.featureSetHas;
    const fs = builtin.cpu.features;
    if (!has(fs, .xsave)) break :blk .{ .size = 512, .mask = 0, .save = "fxsave64 (%%rsp)", .restore = "fxrstor64 (%%rsp)" };
    const avx512 = has(fs, .avx512f);
    const avx = has(fs, .avx);
    break :blk .{
        .size = if (avx512) 2688 else if (avx) 832 else 576,
        .mask = if (avx512) 0xe7 else if (avx) 0x7 else 0x3,
        .save = "xsave64 (%%rsp)",
        .restore = "xrstor64 (%%rsp)",
    };
};

/// Where a preempted fiber resumes, below the red zone of the stack it
/// stopped on. On x86-64 it is entered on a 16-byte boundary holding two
/// words (`onPreempt`): where the stopped program counter lies, 136 bytes
/// below where the stack pointer was, as unaligned as that was, and the
/// program counter itself. It pushes the frame pointer, making the frame
/// record a call would leave, saves the flags and the registers a call may
/// change, clears the direction flag, saves the vector state on a 64-byte
/// boundary (its header zeroed, as `xrstor` needs), calls `preemptSwitch`,
/// restores all of it, pops the first word into the stack pointer, and
/// returns past the red zone, to the stopped stack pointer exactly. A
/// walk of frame pointers, and one by its unwind information, goes on
/// from it into the stopped code: its frame's canonical address is the
/// stopped stack pointer, the first word and 136 (`DW_CFA_def_cfa_expression`),
/// and its return address the aligned second word (`DW_CFA_expression`),
/// so an unwinder reads no unaligned word. The frame is a signal frame
/// (`.cfi_signal_frame`): its return address is the stopped instruction
/// itself, not one after a call, so an unwinder looks it up as it is
/// rather than one byte before, which can belong to another line or an
/// inlined function.
fn preemptEntry() callconv(.naked) void {
    switch (builtin.cpu.arch) {
        .x86_64 => preemptEntryX86(),
        .aarch64 => preemptEntryArm(),
        else => comptime unreachable,
    }
}

inline fn preemptEntryX86() void {
    const size = comptime std.mem.alignForward(usize, vector_state.size, 64);
    const header = if (vector_state.mask == 0) "" else std.fmt.comptimePrint(
        \\ movq $0, {0d}(%%rsp)
        \\ movq $0, {1d}(%%rsp)
        \\ movq $0, {2d}(%%rsp)
        \\ movq $0, {3d}(%%rsp)
        \\ movq $0, {4d}(%%rsp)
        \\ movq $0, {5d}(%%rsp)
        \\ movq $0, {6d}(%%rsp)
        \\ movq $0, {7d}(%%rsp)
        \\ movl ${8d}, %%eax
        \\ xorl %%edx, %%edx
        \\
    , .{ 512, 520, 528, 536, 544, 552, 560, 568, vector_state.mask });
    const mask = if (vector_state.mask == 0) "" else std.fmt.comptimePrint(
        \\ movl ${d}, %%eax
        \\ xorl %%edx, %%edx
        \\
    , .{vector_state.mask});
    asm volatile (std.fmt.comptimePrint(
            \\ .cfi_signal_frame
            \\ .cfi_escape 0x0f, 0x06, 0x77, 0x00, 0x06, 0x23, 0x88, 0x01
            \\ .cfi_escape 0x10, 0x10, 0x02, 0x77, 0x08
            \\ pushq %%rbp
            \\ .cfi_escape 0x0f, 0x06, 0x77, 0x08, 0x06, 0x23, 0x88, 0x01
            \\ .cfi_escape 0x10, 0x10, 0x02, 0x77, 0x10
            \\ .cfi_escape 0x10, 0x06, 0x02, 0x77, 0x00
            \\ movq %%rsp, %%rbp
            \\ .cfi_escape 0x0f, 0x06, 0x76, 0x08, 0x06, 0x23, 0x88, 0x01
            \\ .cfi_escape 0x10, 0x10, 0x02, 0x76, 0x10
            \\ .cfi_escape 0x10, 0x06, 0x02, 0x76, 0x00
            \\ pushfq
            \\ pushq %%rax
            \\ pushq %%rcx
            \\ pushq %%rdx
            \\ pushq %%rsi
            \\ pushq %%rdi
            \\ pushq %%r8
            \\ pushq %%r9
            \\ pushq %%r10
            \\ pushq %%r11
            \\ cld
            \\ andq $-64, %%rsp
            \\ subq ${d}, %%rsp
            \\
        , .{size}) ++ header ++ vector_state.save ++ "\n" ++
            \\ callq %[f:P]
            \\
        ++ mask ++ vector_state.restore ++ "\n" ++
            \\ leaq -80(%%rbp), %%rsp
            \\ popq %%r11
            \\ popq %%r10
            \\ popq %%r9
            \\ popq %%r8
            \\ popq %%rdi
            \\ popq %%rsi
            \\ popq %%rdx
            \\ popq %%rcx
            \\ popq %%rax
            \\ popfq
            \\ popq %%rbp
            \\ .cfi_escape 0x0f, 0x06, 0x77, 0x00, 0x06, 0x23, 0x88, 0x01
            \\ .cfi_escape 0x10, 0x10, 0x02, 0x77, 0x08
            \\ .cfi_same_value %%rbp
            \\ popq %%rsp
            \\ .cfi_def_cfa %%rsp, 136
            \\ .cfi_offset %%rip, -136
            \\ retq $128
        :
        : [f] "X" (&preemptedC),
    );
}

/// The arm64 trampoline, entered with the stack pointer 144 bytes below
/// where it was stopped, at the 16 bytes of the red zone the handler
/// moved there, which a frame record replaced (`onPreempt`): the stopped
/// frame pointer, then the stopped instruction's address. It saves the
/// registers a call may change (x0-x17 but x15, x18 being Darwin's), the
/// frame pointer and link register, the flags, the floating-point status
/// and control, and all of q0-q31, points the frame pointer at the
/// record, calls `preemptSwitch`, restores them and the red zone, and returns
/// by x15, which code built to be preempted never uses (`+reserve_x15`).
/// A walk of frame pointers, and one by its unwind information, goes on
/// from it into the stopped code: its frame's canonical address is the
/// stopped stack pointer, and its return address is the record's, in
/// x15's column, so the stopped code's own link register stays its own.
/// Like x86-64's, it is a signal frame, so the stopped instruction is
/// looked up as it is.
inline fn preemptEntryArm() void {
    asm volatile (
        \\ .cfi_def_cfa sp, 144
        \\ .cfi_signal_frame
        \\ .cfi_return_column x15
        \\ .cfi_offset x15, -8
        \\ .cfi_offset x29, -16
        \\ sub sp, sp, #720
        \\ .cfi_def_cfa_offset 864
        \\ stp x0, x1, [sp, #0]
        \\ stp x2, x3, [sp, #16]
        \\ stp x4, x5, [sp, #32]
        \\ stp x6, x7, [sp, #48]
        \\ stp x8, x9, [sp, #64]
        \\ stp x10, x11, [sp, #80]
        \\ stp x12, x13, [sp, #96]
        \\ stp x14, x16, [sp, #112]
        \\ stp x17, x29, [sp, #128]
        \\ str x30, [sp, #144]
        \\ .cfi_offset x30, -720
        \\ mrs x0, nzcv
        \\ mrs x1, fpsr
        \\ stp x0, x1, [sp, #152]
        \\ mrs x0, fpcr
        \\ str x0, [sp, #168]
        \\ stp q0, q1, [sp, #176]
        \\ stp q2, q3, [sp, #208]
        \\ stp q4, q5, [sp, #240]
        \\ stp q6, q7, [sp, #272]
        \\ stp q8, q9, [sp, #304]
        \\ stp q10, q11, [sp, #336]
        \\ stp q12, q13, [sp, #368]
        \\ stp q14, q15, [sp, #400]
        \\ stp q16, q17, [sp, #432]
        \\ stp q18, q19, [sp, #464]
        \\ stp q20, q21, [sp, #496]
        \\ stp q22, q23, [sp, #528]
        \\ stp q24, q25, [sp, #560]
        \\ stp q26, q27, [sp, #592]
        \\ stp q28, q29, [sp, #624]
        \\ stp q30, q31, [sp, #656]
        \\ add x29, sp, #848
        \\ bl %[f]
        \\ ldp q0, q1, [sp, #176]
        \\ ldp q2, q3, [sp, #208]
        \\ ldp q4, q5, [sp, #240]
        \\ ldp q6, q7, [sp, #272]
        \\ ldp q8, q9, [sp, #304]
        \\ ldp q10, q11, [sp, #336]
        \\ ldp q12, q13, [sp, #368]
        \\ ldp q14, q15, [sp, #400]
        \\ ldp q16, q17, [sp, #432]
        \\ ldp q18, q19, [sp, #464]
        \\ ldp q20, q21, [sp, #496]
        \\ ldp q22, q23, [sp, #528]
        \\ ldp q24, q25, [sp, #560]
        \\ ldp q26, q27, [sp, #592]
        \\ ldp q28, q29, [sp, #624]
        \\ ldp q30, q31, [sp, #656]
        \\ ldr x0, [sp, #168]
        \\ msr fpcr, x0
        \\ ldp x0, x1, [sp, #152]
        \\ msr nzcv, x0
        \\ msr fpsr, x1
        \\ ldr x30, [sp, #144]
        \\ ldp x17, x29, [sp, #128]
        \\ ldp x14, x16, [sp, #112]
        \\ ldp x12, x13, [sp, #96]
        \\ ldp x10, x11, [sp, #80]
        \\ ldp x8, x9, [sp, #64]
        \\ ldp x6, x7, [sp, #48]
        \\ ldp x4, x5, [sp, #32]
        \\ ldp x2, x3, [sp, #16]
        \\ ldr x15, [sp, #856]
        \\ ldr x0, [sp, #720]
        \\ ldr x1, [sp, #728]
        \\ str x0, [sp, #848]
        \\ str x1, [sp, #856]
        \\ ldp x0, x1, [sp, #0]
        \\ add sp, sp, #864
        \\ .cfi_def_cfa_offset 0
        \\ br x15
        :
        : [f] "X" (&preemptedC),
    );
}

fn preemptedC() callconv(.c) void {
    preemptSwitch();
}

/// A fiber the monitor's signal stopped (`preemptEntry`): do what a loop's
/// yield check does (`tick`), wake what its worker's timers and poller
/// make ready, and if work waits, for this worker or for another busy
/// one, go back in line behind it, in the global queue.
fn preemptSwitch() void {
    const w = me() orelse return;
    // A flag set once, not a lock: uncounted for preemption.
    if (preempt_trace and !preempt_traced.swap(true, .monotonic)) std.debug.dumpCurrentStackTrace(.{ .allow_unsafe_unwind = true });
    // A program built to be preempted makes no local task (`bin/rig`
    // keeps the yield checks of one that does), so no fiber is pinned;
    // one that were is never stopped, since its siblings share counts
    // that are not atomic and may run only at its waiting points.
    if (w.current.?.home != null) return;
    stopIn(.{ .run = afterPreempt });
}

/// On the worker's stack, after the stop (`preemptSwitch`): do what a
/// loop's yield check does (`tick`), wake what the worker's timers and
/// poller make ready, and if work waits, for this worker or for another
/// busy one, queue `f` behind it (`behind`); else run `f` again next,
/// from the worker's newest "run next" slot (`wakeIn`), where its
/// trampoline returns into the stopped code.
fn afterPreempt(f: *Fiber, _: ?*anyopaque) void {
    const w = me().?;
    preOf(w).deepest = @max(preOf(w).deepest, preOf(w).stopped_sp -| f.sp);
    serviceBusy(w);
    // Nothing to yield to: the fiber runs again next, from the newest of
    // the worker's "run next" slots, as one just woken would.
    if (!yieldsAfterService(w)) return wakeIn(f);
    preOf(w).preempts += 1;
    behind(f, null);
}

/// Queue the fiber `f` just preempted in the global queue, as Go does:
/// behind the fibers made or woken on any worker, which each worker runs
/// first, and the other preempted ones; a worker looks there every 61
/// turns and when its own queues are empty.
fn behind(f: *Fiber, _: ?*anyopaque) void {
    global.push(f);
    notify();
}

/// What `me` does when it is called from the program's own code, which
/// a signal may stop anywhere: such code could keep the worker it gave in
/// a register, and after a stop resume on another worker with it. The
/// scheduler's code that reads its worker is never inlined there
/// (`current`); a call that is panics, the first time it runs.
fn mustNotBeInCode(ret: usize) void {
    if (inCode(ret)) {
        @branchHint(.cold);
        @panic("rig: the scheduler's code was inlined into the program's, where a signal may stop it");
    }
}

// The monitor: a thread of its own, started with the workers.

/// The slice a fiber runs while other work waits before it is
/// preempted: 10 ms, as Go's, or `RIG_PREEMPT_SLICE_US` microseconds.
fn sliceNs() i96 {
    return envUs("RIG_PREEMPT_SLICE_US", 10_000);
}

/// The microseconds the environment variable `name` gives, else `default`,
/// in nanoseconds: the prototype's knobs.
fn envUs(comptime name: []const u8, default: u32) i96 {
    if (rt.process.*) |p| if (p.environ.getPosix(name)) |v| {
        const n = std.fmt.parseInt(u32, v, 10) catch 0;
        if (n > 0) return @as(i96, n) * std.time.ns_per_us;
    };
    return @as(i96, default) * std.time.ns_per_us;
}

/// `RIG_PREEMPT_TRACE=1`: the first fiber preempted prints the stack it
/// was stopped on, from `preemptSwitch` through the trampoline.
var preempt_trace = false;
var preempt_traced: std.atomic.Value(bool) = .init(false);

/// The monitor's thread, which `stopMonitor` joins as `main` ends,
/// before `runMain` frees the workers it reads; and the word it sleeps
/// on between looks, which `stopMonitor` changes to wake it.
var watch_thread_var: ?std.Thread = null;
const watch_thread = split.cell(&watch_thread_var, "sched.watch_thread");
var watch_word_var: std.atomic.Value(u32) = .init(0);
const watch_word = split.cell(&watch_word_var, "sched.watch_word");

fn startMonitor() void {
    if (rt.process.*) |p| preempt_trace = if (p.environ.getPosix("RIG_PREEMPT_TRACE")) |v| std.mem.eql(u8, v, "1") else false;
    installPreempt();
    watch_thread.* = std.Thread.spawn(.{ .stack_size = 64 << 10 }, watchSlices, .{ sliceNs(), envUs("RIG_PREEMPT_WAIT_US", 50) }) catch {
        rt.fast_alloc.stopKeeper();
        return;
    };
}

/// As `main` ends, once `stopping` is set: wake the monitor and wait for
/// it to end, so it reads no worker after `runMain` frees them, and the
/// next run, in a test, starts a monitor of its own.
fn stopMonitor() void {
    rt.fast_alloc.stopKeeper();
    if (statsWanted()) rt.fast_alloc.keepReport();
    const t = watch_thread.* orelse return;
    _ = watch_word.fetchAdd(1, .seq_cst);
    rt.io().futexWake(u32, &watch_word.raw, 1);
    t.join();
    watch_thread.* = null;
}

/// Every period: signal each worker that has run one fiber since the
/// last look while work waited in its own queues all that time, work it
/// had then and has still, having started none since (so the work waits
/// no more than about two periods, as a yield check's turns let it),
/// when a fiber that is not a fork waited at both looks: in some
/// worker's slots or ring (more fibers there than forks, `Worker.queued_forks`), or pinned to this one;
/// or when a worker slept or searched at both, forks included, since one
/// could then run the forks and the stop that moves the maker spreads the
/// fork-join over the idle workers. Or signal one that has run a fiber
/// for a slice while any work waits (`workWaits`), forks included; or
/// whose timers are due or whose poller holds events. So forks alone are
/// left to the slice only while every worker is busy, when no other could
/// take them: a fork-join on one worker, or one that keeps every worker
/// busy, runs on unstopped. A fiber in a foreign call is stopped by no
/// signal: from its second in a row, a sleeping worker, if there is one,
/// is woken to take what has waited in the worker's slots since the one
/// before, the fiber having run nothing meanwhile. The period is the wait
/// (`RIG_PREEMPT_WAIT_US`, 50 µs) while a busy worker's queues hold work
/// that the rule above hurries; 1 ms while any worker runs a fiber; and
/// twice as long each period every worker spends without, up to 10 ms.
/// After its look it gives the allocator's keeper its turn
/// (`fast_alloc.keepTables`), which fills kept Tables ahead, makes each
/// growing one's next piece a huge page before the program reaches it,
/// and, where it cannot, collapses its whole pieces into huge pages, a
/// millisecond's work at most, put off while it hurries. It ends as `main` ends (`stopMonitor`).
fn watchSlices(slice: i96, wait: i96) void {
    var seen: [max_workers]u32 = @splat(0);
    var since: [max_workers]i96 = @splat(0);
    var had: [max_workers]bool = @splat(false);
    // Whether a fiber that is not a fork waited at the last look, and
    // whether a worker slept or searched then.
    var woken_had = false;
    var idle_had = false;
    // Signals sent to each worker since it last switched, and when it is
    // signaled next once it has declined `resignal_free` of them.
    var tries: [max_workers]u32 = @splat(0);
    var next_at: [max_workers]i96 = @splat(0);
    // At each worker's last signal, the oldest fiber its slots held and
    // how many it had run, those its fibers ran inline among them.
    var held_at: [max_workers]?*Fiber = @splat(null);
    var ran_at: [max_workers]u64 = @splat(0);
    var period: i96 = std.time.ns_per_ms;
    while (true) {
        const word = watch_word.load(.seq_cst);
        if (stopping.load(.seq_cst)) return;
        rt.io().futexWaitTimeout(u32, &watch_word.raw, word, .{ .duration = .{ .raw = .{ .nanoseconds = period }, .clock = .awake } }) catch {};
        if (stopping.load(.seq_cst)) return;
        monitor_looks.store(monitor_looks.raw +% 1, .monotonic);
        const now = nowReal();
        monitor_now.store(@intCast(now), .monotonic);
        const ws = workersNow();
        const woken = nonForkWaits();
        defer woken_had = woken;
        // A worker sleeps or searches: a fork waiting at a busy worker could
        // run there, so forks count as waiting, as every task does, and
        // the stop that moves the maker spreads the fork-join over the
        // idle workers. Only while every worker is busy, when no other
        // could take them, are forks left to the slice.
        const idle = workersIdle();
        defer idle_had = idle;
        var busy = false;
        var hurry = false;
        for (ws, 0..) |*w, i| {
            const pre = preOf(w);
            const runs = pre.runs.load(.monotonic);
            const running = @atomicLoad(?*Fiber, &w.current, .monotonic) != null;
            const work = queuedHere(w);
            const pinned = w.pinned.count.load(.monotonic) != 0;
            defer had[i] = work;
            if (running and work) {
                if (woken or pinned or idle) hurry = true;
            }
            if (!running or runs != seen[i]) {
                seen[i] = runs;
                since[i] = now;
                tries[i] = 0;
                busy = busy or running;
                continue;
            }
            busy = true;
            const waited = work and had[i] and ((woken and woken_had) or pinned or (idle and idle_had));
            if (!waited and !serviceDue(w, now) and (now - since[i] < slice or !workWaits(w))) continue;
            // Again until it stops: a signal that finds the fiber outside
            // the program's code does nothing. After `resignal_free` in a
            // row, each waits twice as long as the one before, up to
            // `resignal_most`, so a worker in a long system call, or in
            // the runtime's code, is not interrupted every period.
            if (tries[i] >= resignal_free and now < next_at[i]) continue;
            tries[i] += 1;
            if (tries[i] >= resignal_free) next_at[i] = now + resignalAfter(tries[i], wait);
            _ = pre.signals.fetchAdd(1, .monotonic);
            pre.signaling.lockApart();
            signalThread(pre.tid);
            pre.signaling.unlockApart();
            // The second signal in a row, or a later one, its fiber having
            // run nothing since the one before, with the same fiber waiting
            // in its slots: it may be in a foreign call, which no signal
            // stops, so a sleeping worker, if any, is woken to take what
            // waits. The count tells a task made and waited for
            // at once from the one before, whose record it may reuse.
            const held = if (oldestNext(w)) |slot| slot.load(.monotonic) else null;
            const ran = @atomicLoad(u64, &w.ran, .monotonic) +% @atomicLoad(u64, &w.inlined, .monotonic);
            if (tries[i] > 1 and held != null and held == held_at[i] and ran == ran_at[i]) notify();
            held_at[i] = held;
            ran_at[i] = ran;
        }
        period = if (hurry) wait else if (busy) std.time.ns_per_ms else @min(2 * period, 10 * std.time.ns_per_ms);
        // Not while `os.exit` gives the Tables' pages back.
        if (!tears_down or exit_state.phase.load(.monotonic) == .idle) rt.fast_alloc.keepTables(now, hurry);
    }
}

/// How many times the monitor has looked at the workers, for
/// `RIG_SCHED_STATS=1`.
var monitor_looks_var: std.atomic.Value(u64) = .init(0);
const monitor_looks = split.cell(&monitor_looks_var, "sched.monitor_looks");

/// How many signals in a row the monitor sends a worker that declines
/// them, one a period, before it backs off (`watchSlices`).
const resignal_free = 4;

/// The longest the monitor waits between signals to a worker that keeps
/// declining them: a computation stopped late waits this long at most
/// past its slice, well inside what `test/cli/preempt_cover.sh` allows.
const resignal_most: i96 = std.time.ns_per_ms;

/// The wait before the signal after the `tries`th in a row to a worker
/// that declines them: `wait` doubled for each past `resignal_free`, up
/// to `resignal_most`.
fn resignalAfter(tries: u32, wait: i96) i96 {
    const shift: u6 = @intCast(@min(tries - resignal_free + 1, 16));
    return @min(wait << shift, resignal_most);
}

/// Whether work waits in `w`'s own queues: its "run next" slot, its
/// ring, and its pinned fibers, where fibers made or woken wait. Fibers
/// that were preempted wait in the global queue, which only the slice
/// hurries (`afterPreempt`).
fn queuedHere(w: *Worker) bool {
    return nextHeld(w, .monotonic) or !w.ring.isEmpty() or w.pinned.count.load(.monotonic) != 0;
}

/// Whether work waits that a preempted fiber of the busy worker `w` would
/// run: its own, or work that waits for a busy worker (`waiting`).
fn workWaits(w: *Worker) bool {
    return hasOwnWork(w) or waiting.load(.monotonic) != 0;
}

/// Whether the busy worker `w` has a timer due, or descriptors whose
/// poller holds events, which its own yield checks would have seen to.
fn serviceDue(w: *Worker, now: i96) bool {
    if (w.timers.due.load(.monotonic) <= now) return true;
    if (w.poller.count.load(.monotonic) == 0) return false;
    var fds = [1]std.posix.pollfd{.{ .fd = w.poller.fd, .events = std.posix.POLL.IN, .revents = 0 }};
    return (std.posix.poll(&fds, 0) catch 0) > 0;
}

fn sleepNs(ns: i96) void {
    if (builtin.os.tag == .linux) {
        const req: std.os.linux.timespec = .{ .sec = @intCast(@divTrunc(ns, std.time.ns_per_s)), .nsec = @intCast(@mod(ns, std.time.ns_per_s)) };
        _ = std.os.linux.nanosleep(&req, null);
    } else {
        const req: std.c.timespec = .{ .sec = @intCast(@divTrunc(ns, std.time.ns_per_s)), .nsec = @intCast(@mod(ns, std.time.ns_per_s)) };
        _ = std.c.nanosleep(&req, null);
    }
}

/// This thread, a worker, ends: once this returns the monitor no longer
/// signals it (`Preempt.signaling`).
fn leavePreempt(w: *Worker) void {
    if (!preempt) return;
    const pre = preOf(w);
    pre.signaling.lockApart();
    pre.tid = 0;
    pre.signaling.unlockApart();
}

fn signalThread(id: usize) void {
    if (id == 0) return;
    if (builtin.link_libc) {
        _ = std.c.pthread_kill(@ptrFromInt(id), preempt_signal);
    } else {
        _ = std.os.linux.tgkill(std.os.linux.getpid(), @intCast(id), preempt_signal);
    }
}

/// How many times in a row a worker runs its "run next" fiber before it
/// takes one from its ring, so two fibers waking each other cannot keep
/// the others waiting.
const lifo_limit = 3;

/// How many fibers a worker holds to run next (`Worker.lifo`): enough
/// that a fiber that makes a few tasks and waits for each runs them at
/// once, past the ring.
const run_next_slots = 4;

/// Whether any of `w`'s "run next" slots holds a fiber.
inline fn nextHeld(w: *Worker, comptime order: std.builtin.AtomicOrder) bool {
    // All four read, and one test: no branch for each slot.
    var any: usize = 0;
    inline for (&w.lifo) |*slot| any |= @intFromPtr(slot.load(order));
    return any != 0;
}

/// The slot of `w`'s "run next" circle that holds `f`, looked for by
/// plain loads from the newest back, where a task just made sits.
fn nextSlotOf(w: *Worker, f: *Fiber) ?u8 {
    // Most waits find their task elsewhere: one test for all four.
    var hit = false;
    inline for (&w.lifo) |*slot| hit = hit or slot.load(.monotonic) == f;
    if (!hit) return null;
    const head = w.lifo_head.load(.monotonic);
    var k: u8 = 0;
    while (k < run_next_slots) : (k += 1) {
        const i = (head +% run_next_slots -% k) % run_next_slots;
        if (w.lifo[i].load(.monotonic) == f) return i;
    }
    return null;
}

/// Whether `f` is in one of `w`'s "run next" slots.
fn nextHolds(w: *Worker, f: *Fiber) bool {
    return nextSlotOf(w, f) != null;
}

/// Take `f` from the slot of `w`'s that holds it, by one atomic step:
/// whether this took it. Called by `w`'s own fiber: when `f` was the
/// newest, the next made takes the slot it leaves.
fn takeFromNext(w: *Worker, f: *Fiber) bool {
    const i = nextSlotOf(w, f) orelse return false;
    if (w.lifo[i].cmpxchgStrong(f, null, .seq_cst, .monotonic) != null) return false;
    if (w.lifo_head.raw == i) w.lifo_head.store((i +% run_next_slots -% 1) % run_next_slots, .monotonic);
    return true;
}

// -----------------------------------------------------------------------------
// Waiting
// -----------------------------------------------------------------------------

/// How a fiber waits for what another fiber or thread does: a task's end,
/// a set's count, a timer, a cancel, or a call on the blocking pool. Each
/// wait has a number, its epoch. The fiber begins it (`beginWait`), tells
/// its waker the epoch, looks once more at what it waits for, and commits
/// (`commitWait`): it switches away, and its worker marks it asleep. A
/// waker moves the wait from about to sleep, or asleep, to woken, for its
/// epoch only (`interrupt`). So exactly one waker wins; one that comes
/// before the fiber has switched away leaves it woken, and the fiber goes
/// straight back on a queue; and one that comes late finds a later epoch
/// and does nothing.
pub const Wait = struct {
    /// The epoch, whether a cancel may end the wait, and its state.
    word: std.atomic.Value(u64) = .init(0),
    epoch: u32 = 0,
    /// The epoch its timer was set for, and the timer: when it may end
    /// the wait, and its place in a worker's timers while it has one.
    timer_epoch: u32 = 0,
    timer: Timer = .{},

    const about = 0;
    const asleep = 1;
    const woken = 2;
    const cancelable_bit: u64 = 4;
    const states: u64 = 3;

    fn pack(epoch: u32, cancelable: bool, state: u64) u64 {
        return (@as(u64, epoch) << 3) | (if (cancelable) cancelable_bit else 0) | state;
    }

    fn epochOf(w: u64) u32 {
        return @truncate(w >> 3);
    }
};

/// Begin a wait of the running fiber, which a cancel may end when
/// `cancelable`, and give its epoch, for its waker to pass to
/// `interrupt`.
pub fn beginWait(cancelable: bool) u32 {
    const f = current().?;
    f.wait.epoch +%= 1;
    f.wait.word.store(Wait.pack(f.wait.epoch, cancelable, Wait.about), .seq_cst);
    // A cancel of a task this fiber runs inline, or of the one it runs
    // them for, reaches the flags of the tasks inside it first, so the
    // wait's own look at its flag sees it.
    if (cancelable and f.cancel_below.load(.seq_cst)) passCancelDown(f);
    return f.wait.epoch;
}

/// `beginWait` for a wait no cancel can end, of the running fiber `f`.
/// `beginWait` fences its store so that a cancel's flag, read after it,
/// is not read before it; with no flag to read, a release store does, as
/// every waker's read-modify-write of the word sees it or fails.
inline fn beginPlainWait(f: *Fiber) u32 {
    f.wait.epoch +%= 1;
    f.wait.word.store(Wait.pack(f.wait.epoch, false, Wait.about), .release);
    return f.wait.epoch;
}

/// Sleep until the wait `epoch`, which `beginWait` gave, is woken, or
/// `deadline` (the monotonic clock, in nanoseconds) passes.
pub const commitWait = if (preempt) commitWaitApart else commitWaitIn;

/// `commitWait` in a program built to be preempted: never inlined into
/// the program's own code, and one call in all (`mustNotBeInCode`).
noinline fn commitWaitApart(epoch: u32, deadline: ?i96) void {
    commitWaitIn(epoch, deadline);
}

fn commitWaitIn(epoch: u32, deadline: ?i96) void {
    const f = current().?;
    // Its next tasks made are a burst of their own (`wakeMade`), and wake
    // a worker again (`wakeForMade`).
    f.made = .{};
    f.made_woke = 0;
    if (deadline) |d| {
        f.wait.timer.due = d;
        f.wait.timer_epoch = epoch;
    }
    parkIn(.{ .run = fallAsleep, .ctx = if (deadline != null) @ptrFromInt(1) else null });
    // Awake: a timer still set for this wait is taken back, so none
    // touches this fiber once it goes on.
    if (deadline != null) if (f.wait.timer.timers) |t| t.cancel(&f.wait.timer);
}

/// Once the fiber has switched away: set its timer, then mark it asleep,
/// unless a waker has come first, when it goes on.
fn fallAsleep(f: *Fiber, timed: ?*anyopaque) void {
    if (timed != null) hereTimers().add(&f.wait.timer);
    const w = f.wait.word.load(.seq_cst);
    if (Wait.epochOf(w) == f.wait.epoch and w & Wait.states == Wait.about) {
        if (f.wait.word.cmpxchgStrong(w, (w & ~Wait.states) | Wait.asleep, .seq_cst, .seq_cst) == null) return;
    }
    wake(f);
}

/// End the wait `epoch` of `f`, if it is still on, and give whether this
/// call ended it. A cancel passes `cancel`, and ends only a wait that a
/// cancel may end.
pub const interrupt = if (preempt) interruptApart else interruptIn;

/// `interrupt` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn interruptApart(f: *Fiber, epoch: u32, cancel: bool) bool {
    return interruptIn(f, epoch, cancel);
}

fn interruptIn(f: *Fiber, epoch: u32, cancel: bool) bool {
    var w = f.wait.word.load(.seq_cst);
    while (true) {
        if (Wait.epochOf(w) != epoch) return false;
        const state = w & Wait.states;
        if (state == Wait.woken) return false;
        if (cancel and w & Wait.cancelable_bit == 0) return false;
        w = f.wait.word.cmpxchgWeak(w, (w & ~Wait.states) | Wait.woken, .seq_cst, .seq_cst) orelse {
            if (state == Wait.asleep) wakeIn(f);
            return true;
        };
    }
}

/// Take the wait `epoch` of `f`, asleep, as `interrupt` does, but without
/// queueing `f`: for the fiber `f` handed its worker to, which switches
/// straight back to it (`fiberMain`). False when a waker took it first.
fn claim(f: *Fiber, epoch: u32) bool {
    if (movePlain(f, epoch, Wait.asleep, Wait.woken)) return true;
    var w = f.wait.word.load(.seq_cst);
    while (Wait.epochOf(w) == epoch and w & Wait.states == Wait.asleep) {
        w = f.wait.word.cmpxchgWeak(w, (w & ~Wait.states) | Wait.woken, .seq_cst, .seq_cst) orelse return true;
    }
    return false;
}

/// Move the wait `epoch` of `f` from the state `from` to `to` by a plain
/// store, when it is in that wait and no cancel can end it; whether it did.
/// Called by the fiber `f` handed its worker to (`handoff`), as it starts
/// and as it ends still holding the wait (`Fiber.handoff`). That fiber's
/// end is the wait's one waker, so no one else writes the word meanwhile: a
/// cancel, or a waker of an earlier wait, reads it and writes nothing
/// (`interrupt`, formal/LambdaRig/Wait.lean's `only_waker`), or fails its
/// compare-and-swap, which names an epoch gone by. So a task made and
/// waited for at once, by a maker no cancel reaches, takes no locked
/// instruction here.
///
/// The epoch is compared too. A cancel that ended the wait leaves the
/// calling fiber holding it as it runs on, and `f` may be in a later wait
/// by then, one no cancel can end and for the same task (`Task.waitInto`),
/// which the task's end wakes the usual way (`Done.finish`). No stale read
/// passes for the wait: whether a cancel may end it never changes.
///
/// The store is a release: whoever reads `asleep` and queues `f`, which
/// takes the calling fiber to have stopped and ended elsewhere, sees the
/// stack pointer `f` left, and what it wrote before it switched away
/// (`Fiber.made`). The load needs no order: a word that matches was last
/// written by this fiber, or on this worker before it started.
inline fn movePlain(f: *Fiber, epoch: u32, comptime from: u64, comptime to: u64) bool {
    if (f.wait.word.load(.monotonic) != Wait.pack(epoch, false, from)) return false;
    f.wait.word.store(Wait.pack(epoch, false, to), .release);
    return true;
}

/// A cancel of the task `f` runs: end its present wait, if a cancel may.
pub const interruptForCancel = if (preempt) interruptForCancelApart else interruptForCancelIn;

/// `interruptForCancel` in a program built to be preempted: never
/// inlined into the program's own code (`mustNotBeInCode`).
noinline fn interruptForCancelApart(f: *Fiber) void {
    interruptForCancelIn(f);
}

fn interruptForCancelIn(f: *Fiber) void {
    // A task run inline waits on the fiber that runs it (`Fiber.host`),
    // perhaps in a wait of a task inside it, whose flag the cancel has
    // not set: the bit makes that fiber's next wait pass it down first
    // (`passCancelDown`), and the wait it is in ends. The canceler's flag,
    // then the bit, then the word; the waiter's word, then the bit, then
    // its flag (formal/Models/InlineCancel.lean).
    const p = f.host.load(.seq_cst) orelse f;
    p.cancel_below.store(true, .seq_cst);
    // The inline run ended meanwhile: the wait `p` may be in now is not
    // the task's.
    if (p != f and f.host.load(.seq_cst) != p) return;
    _ = interruptIn(p, Wait.epochOf(p.wait.word.load(.seq_cst)), true);
}

/// The fibers waiting for one condition that another fiber or thread
/// makes true: a slot of an actor's mailbox coming free, the last task
/// of an isolate ending, a descriptor becoming ready. A lock the caller
/// keeps guards the list and the condition. A waiter looks at the
/// condition and lists itself under it (`sleepOn`); a waker makes the
/// condition true, then, under it, takes fibers off the list and wakes
/// them (`wakeOne`, `wakeAll`). A woken fiber takes the lock before it
/// goes on, so no waker touches its entry after, and its entry says
/// whether a waker took it off or a timer or a cancel woke it.
pub const Waiters = struct {
    first: ?*Node = null,
    last: ?*Node = null,

    /// A waiting fiber's entry, in its own frame.
    const Node = struct {
        fiber: *Fiber,
        epoch: u32,
        prev: ?*Node = null,
        next: ?*Node = null,
        listed: bool = true,
    };

    fn remove(ws: *Waiters, n: *Node) void {
        if (!n.listed) return;
        n.listed = false;
        if (n.prev) |p| p.next = n.next else ws.first = n.next;
        if (n.next) |x| x.prev = n.prev else ws.last = n.prev;
    }

    /// Wake the fiber waiting longest, taking it off; whether there was
    /// one whose wait this ended.
    pub const wakeOne = if (preempt) wakeOneApart else wakeOneIn;

    /// `wakeOne` in a program built to be preempted: never inlined into
    /// the program's own code (`mustNotBeInCode`).
    noinline fn wakeOneApart(ws: *Waiters) bool {
        return wakeOneIn(ws);
    }

    fn wakeOneIn(ws: *Waiters) bool {
        while (ws.first) |n| {
            ws.remove(n);
            if (interruptIn(n.fiber, n.epoch, false)) return true;
        }
        return false;
    }

    /// Wake every fiber listed; whether there was one.
    pub const wakeAll = if (preempt) wakeAllApart else wakeAllIn;

    /// `wakeAll` in a program built to be preempted: never inlined into
    /// the program's own code (`mustNotBeInCode`).
    noinline fn wakeAllApart(ws: *Waiters) bool {
        return wakeAllIn(ws);
    }

    fn wakeAllIn(ws: *Waiters) bool {
        var any = false;
        while (wakeOneIn(ws)) any = true;
        return any;
    }
};

/// Sleep on `ws` under `lock`, which the caller holds and holds again
/// when this returns, until a waker takes the running fiber off the list,
/// `deadline` passes, or, when `cancelable`, its task is canceled:
/// whether a waker took it off.
pub const sleepOn = if (preempt) sleepOnApart else sleepOnPlain;

fn sleepOnPlain(ws: *Waiters, lock: *SpinLock, deadline: ?i96, cancelable: bool) bool {
    return sleepOnIn(ws, lock, deadline, cancelable, null);
}

/// `sleepOn` in a program built to be preempted: never inlined into the
/// program's own code (`mustNotBeInCode`).
noinline fn sleepOnApart(ws: *Waiters, lock: *SpinLock, deadline: ?i96, cancelable: bool) bool {
    return sleepOnIn(ws, lock, deadline, cancelable, null);
}

/// `sleepOn`, or, with `moving`, a wait until the deadline `moving`
/// carries, which is `deadline` (`Deadline`).
fn sleepOnIn(ws: *Waiters, lock: *SpinLock, deadline: ?i96, cancelable: bool, moving: ?*Deadline) bool {
    const f = current().?;
    var n: Waiters.Node = .{ .fiber = f, .epoch = beginWait(cancelable), .prev = ws.last };
    if (ws.last) |l| l.next = &n else ws.first = &n;
    ws.last = &n;
    lock.unlock();
    if (moving) |m| {
        // Its timer, set long before, ends the wait once it has passed:
        // no clock is read here.
        m.cover(f, n.epoch, deadline.?);
        if (!(cancelable and isCanceled(f))) commitWaitIn(n.epoch, null);
    } else {
        // A cancel that came before the wait began found no wait to end.
        const over = (cancelable and isCanceled(f)) or (if (deadline) |d| nowNs() >= d else false);
        if (!over) commitWaitIn(n.epoch, deadline);
    }
    lock.lock();
    defer ws.remove(&n);
    return !n.listed;
}

/// The monotonic clock, in nanoseconds: what deadlines count on.
pub fn nowNs() i96 {
    if (deterministic.*) return virtual_now.*;
    return std.Io.Timestamp.now(rt.io(), .awake).nanoseconds;
}

// -----------------------------------------------------------------------------
// The deterministic mode
// -----------------------------------------------------------------------------

/// Whether the program runs deterministically: started with `RIG_SEED`
/// set (`rt.start`, `seed`), as `rig test` starts one. It then runs on
/// one thread, every blocking call in place; the monotonic clock is
/// virtual, starting at 0 and jumping to the earliest timer whenever no
/// fiber is ready (`advanceClock`); and the seed picks which ready fiber
/// runs next and whether a yield check yields (`random`). So a run with
/// the same seed makes the same choices, and a sleep takes no time. Each
/// yield check and `task.check()` moves the clock 1 µs (`computed`), so
/// a computation that never waits reaches its deadline too.
var deterministic_var = false;
pub const deterministic = split.cell(&deterministic_var, "sched.deterministic");
/// The seed it runs with.
var seed_value_var: u64 = 0;
pub const seed_value = split.cell(&seed_value_var, "sched.seed_value");
var rng_state_var: u64 = 1;
const rng_state = split.cell(&rng_state_var, "sched.rng_state");
/// The virtual monotonic clock, in nanoseconds.
var virtual_now_var: i96 = 0;
const virtual_now = split.cell(&virtual_now_var, "sched.virtual_now");
/// The fibers ready to run, in place of the workers' rings.
var ready_var: std.ArrayList(*Fiber) = .empty;
const ready = split.cell(&ready_var, "sched.ready");

/// Run deterministically with seed `s` (`deterministic`).
pub fn seed(s: u64) void {
    deterministic.* = true;
    seed_value.* = s;
    // splitmix64 of the seed, so nearby seeds start far apart, and
    // never 0, which xorshift would keep.
    var z = s +% 0x9e3779b97f4a7c15;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    rng_state.* = (z ^ (z >> 31)) | 1;
}

/// A number below `n` from the seeded generator (xorshift64*).
fn random(n: usize) usize {
    rng_state.* ^= rng_state.* >> 12;
    rng_state.* ^= rng_state.* << 25;
    rng_state.* ^= rng_state.* >> 27;
    return @intCast((rng_state.* *% 0x2545f4914f6cdd1d) % n);
}

/// What a yield check or `task.check()` costs on the virtual clock: so
/// a computation that never waits still reaches its deadline.
const check_cost: i96 = 1_000;

/// A yield check or `task.check()` ran: move the virtual clock on.
pub fn computed() void {
    virtual_now.* += check_cost;
}

/// Move the virtual clock forward to `t`, never back: a program that
/// makes no tasks sleeps so (`rt.taskSleep`).
pub fn advanceTo(t: i96) void {
    if (t > virtual_now.*) virtual_now.* = t;
}

/// What a deterministic run that can never go on panics with: every task
/// waits, and nothing can wake one (`advanceClock`). A run that is not
/// deterministic reports none, since an outside event (an interrupt,
/// which cancels `main`) may still end a wait.
const deadlock_message = "every task is waiting on another, and none can run: a deadlock";

/// No fiber is ready: move the virtual clock to the earliest timer and
/// wake each fiber whose deadline that reaches. With no timer either,
/// every task waits on another, and none can ever run: a deadlock.
/// A fiber waiting on a file descriptor wakes once it is ready, at
/// whatever time: the poller is looked at first, without waiting, and
/// waited on when nothing else can end a wait.
fn advanceClock() void {
    const p = &all_workers.*[0].poller;
    if (p.count.load(.monotonic) != 0 and p.poll(0)) return;
    const due = timers.due.load(.acquire);
    if (due == no_due) {
        if (p.count.load(.monotonic) != 0) {
            _ = p.poll(null);
            return;
        }
        @panic(deadlock_message);
    }
    // Bytes written to a socket may still be on their way to the other
    // end, which macOS delivers on loopback later, the later the busier
    // the machine: while a registered socket has bytes it has not yet
    // seen its other end take (`unsent`), and they move, wait for them,
    // in real time, then a moment more, before the clock jumps past a
    // deadline a wait on them set. Bytes that stop moving, in a buffer
    // its reader leaves full, do not hold the clock.
    if (p.count.load(.monotonic) != 0) {
        var left = unsent();
        var moved = nowReal();
        while (left != 0) {
            if (p.poll(settle_ns)) return;
            const now_left = unsent();
            if (now_left != left) {
                left = now_left;
                moved = nowReal();
            } else if (nowReal() - moved >= stuck_ns) break;
        }
        if (p.poll(settle_ns)) return;
    }
    advanceTo(due);
    fireDue();
}

/// How long, in real time, a deterministic run with descriptors
/// registered waits for their events before its clock jumps to a timer,
/// once no socket has bytes on their way.
const settle_ns: i96 = std.time.ns_per_ms;

/// How long bytes on their way may stand still before a deterministic
/// run's clock jumps anyway: a buffer whose reader waits on the clock.
const stuck_ns: i96 = 500 * std.time.ns_per_ms;

/// The bytes the registered sockets of a deterministic run have sent and
/// not yet seen their other ends take: macOS's `SO_NWRITE`, Linux's
/// `SIOCOUTQ`. A descriptor that is not a socket counts none.
fn unsent() u64 {
    var total: u64 = 0;
    var at = registered.*;
    while (at) |r| : (at = r.next) {
        var n: c_int = 0;
        if (builtin.os.tag.isDarwin()) {
            var len: std.posix.socklen_t = @sizeOf(c_int);
            if (std.c.getsockopt(r.fd, std.c.SOL.SOCKET, 0x1024, @ptrCast(&n), &len) != 0) continue;
        } else if (builtin.os.tag == .linux) {
            if (@as(isize, @bitCast(std.os.linux.ioctl(r.fd, 0x5411, @intFromPtr(&n)))) != 0) continue;
        }
        if (n > 0) total += @intCast(n);
    }
    return total;
}
/// Wake each fiber whose deadline the virtual clock has reached: the
/// clock also moves while fibers compute (`computed`).
fn fireDue() void {
    _ = timers.fire(virtual_now.*);
}

// -----------------------------------------------------------------------------
// Timers
// -----------------------------------------------------------------------------

/// The timers one worker holds, earliest first, as Go keeps one heap per
/// processor: each the deadline of a fiber's wait (`Wait.timer`), or a
/// deadline that moves (`Deadline`). The worker wakes the fibers whose
/// timers are due when it looks (`service`, and its yield checks,
/// `serviceBusy`), and a worker about to sleep wakes those due on any
/// (`serviceAll`), and sleeps no longer than until the earliest
/// (`earliestDue`); a deadline earlier than a sleeping worker's wakes it
/// (`kickForTimer`). Its lock is held while it wakes one, so a fiber
/// that takes its timer back (`cancel`) knows no worker is done with it.
/// In a deterministic run one set serves the virtual clock (`timers`).
const Timers = struct {
    /// Taken uncounted (`lockApart`), as `Global`'s.
    lock: SpinLock = .{},
    heap: std.ArrayList(*Timer) = .empty,
    /// Its earliest deadline, which workers read without the lock, or
    /// `no_due`.
    due: std.atomic.Value(i64) = .init(no_due),

    /// Set the timer `x` of a fiber's wait.
    fn add(t: *Timers, x: *Timer) void {
        t.lock.lockApart();
        defer t.lock.unlockApart();
        t.insert(x);
        x.timers = t;
    }

    /// Put `x` in the heap, under the lock.
    fn insert(t: *Timers, x: *Timer) void {
        t.heap.append(std.heap.smp_allocator, x) catch rt.oom();
        x.index = @intCast(t.heap.items.len - 1);
        if (builtin.is_test) _ = test_heap_work.fetchAdd(1, .monotonic);
        t.up(x.index);
        t.earlier(x);
    }

    /// `x` was set, or set earlier: publish the earliest, and when it is
    /// `x`, a worker asleep until later wakes for it.
    fn earlier(t: *Timers, x: *Timer) void {
        t.publish();
        if (x.index == 0 and !deterministic.*) kickForTimer(t.due.load(.monotonic));
    }

    /// Take back the timer `x` of a fiber's wait.
    fn cancel(t: *Timers, x: *Timer) void {
        t.lock.lockApart();
        defer t.lock.unlockApart();
        if (x.index != Timer.no_index) t.removeAt(x.index);
        x.timers = null;
        t.publish();
    }

    /// Wake each fiber whose deadline `now` has reached; whether any. A
    /// moving deadline due by its timer may have moved past `now`: its
    /// timer moves to it, and wakes no one (`Deadline.come`).
    fn fire(t: *Timers, now: i96) bool {
        if (t.due.load(.acquire) > now) return false;
        const by = me();
        const opened = beginBatch(by);
        defer endBatch(by, opened);
        t.lock.lockApart();
        defer t.lock.unlockApart();
        var any = false;
        while (t.heap.items.len > 0 and t.heap.items[0].due <= now) {
            const x = t.heap.items[0];
            if (x.moving) {
                const d: *Deadline = @fieldParentPtr("timer", x);
                if (d.come(t, now)) any = true;
                continue;
            }
            t.removeAt(0);
            const w: *Wait = @fieldParentPtr("timer", x);
            const f: *Fiber = @fieldParentPtr("wait", w);
            _ = interrupt(f, w.timer_epoch, false);
            any = true;
        }
        t.publish();
        return any;
    }

    fn publish(t: *Timers) void {
        const d: i64 = if (t.heap.items.len > 0) @intCast(@min(t.heap.items[0].due, no_due)) else no_due;
        t.due.store(d, .seq_cst);
    }

    fn less(t: *Timers, i: usize, j: usize) bool {
        return t.heap.items[i].due < t.heap.items[j].due;
    }

    fn swap(t: *Timers, i: usize, j: usize) void {
        const items = t.heap.items;
        std.mem.swap(*Timer, &items[i], &items[j]);
        items[i].index = @intCast(i);
        items[j].index = @intCast(j);
    }

    fn up(t: *Timers, start: usize) void {
        var i = start;
        while (i > 0) {
            const parent = (i - 1) / 2;
            if (!t.less(i, parent)) return;
            t.swap(i, parent);
            i = parent;
        }
    }

    fn down(t: *Timers, start: usize) void {
        var i = start;
        const n = t.heap.items.len;
        while (true) {
            var least = i;
            const l = 2 * i + 1;
            const r = l + 1;
            if (l < n and t.less(l, least)) least = l;
            if (r < n and t.less(r, least)) least = r;
            if (least == i) return;
            t.swap(i, least);
            i = least;
        }
    }

    fn removeAt(t: *Timers, i: usize) void {
        const x = t.heap.items[i];
        const last = t.heap.items.len - 1;
        if (i != last) t.swap(i, last);
        _ = t.heap.pop();
        x.index = Timer.no_index;
        if (builtin.is_test) _ = test_heap_work.fetchAdd(1, .monotonic);
        if (i < t.heap.items.len) {
            t.down(i);
            t.up(i);
        }
    }

    fn clear(t: *Timers) void {
        t.heap.deinit(std.heap.smp_allocator);
        t.heap = .empty;
        t.due.store(no_due, .release);
    }
};

/// A place in a worker's timers (`Timers`): when it comes due, where it
/// sits in their heap while it does, and which worker's they are.
const Timer = struct {
    due: i96 = 0,
    timers: ?*Timers = null,
    index: u32 = no_index,
    /// A `Deadline`'s, which comes due by its own rule; else a wait's
    /// (`Wait.timer`).
    moving: bool = false,

    const no_index = std.math.maxInt(u32);
};

/// The timers of the running worker, or of a deterministic run.
fn hereTimers() *Timers {
    return if (deterministic.*) timers else &me().?.timers;
}

/// Test only: how many timers have been put in a heap or taken out,
/// each a walk of its height. Never compiled outside a test, so never
/// in a split build.
var test_heap_work: std.atomic.Value(u32) = .init(0);

/// One deadline for many waits of one fiber, whose timer moves only
/// when it comes due: an HTTP server's connection, which waits for each
/// request in turn, and for each no longer than its idle time. Each wait stores
/// its deadline (`at`), and sets no timer; the timer, set once, comes
/// due at a deadline some wait stored before, and then moves to the
/// latest, ends the wait it is due for, or, with no wait due, is taken
/// out until the next wait sets it again (`come`). So the heap is
/// walked once in each idle time, not twice in each wait. The fiber
/// takes it back (`stop`) before the deadline goes.
///
/// Its waits and its timer meet in four places, all sequentially
/// consistent. A wait stores its deadline and its epoch, then reads
/// whether the timer is set (`armed`) and when it is due (`key`), and
/// sets it, or sets it earlier, under its timers' lock, when it is not
/// set or due later (`cover`). The timer, due, reads the latest
/// deadline: one later than the clock moves it there, and stores when
/// it is due before it reads the deadline once more, which a wait that
/// stored an earlier one since may have changed; it takes one no later
/// out, marks it not set, then reads the fiber's wait and the epoch
/// the latest wait stored, and ends that wait if it is the latest's.
/// So a wait either finds the timer not set, or due later, and sets it,
/// or its stores are seen by the timer that comes due, which ends the
/// wait or moves to its deadline: no wait misses its deadline. The
/// timer may end a wait whose deadline is still ahead, with the fiber
/// waiting again by then; that wait looks at the clock, and waits on.
pub const Deadline = struct {
    /// The deadline of the latest wait, on the monotonic clock.
    at: std.atomic.Value(i64) = .init(no_due),
    /// The epoch of the latest wait (`Wait`).
    epoch: std.atomic.Value(u32) = .init(0),
    /// Whether the timer is set, and when it is due while it is: written
    /// under its timers' lock, read by a wait without it.
    armed: std.atomic.Value(bool) = .init(false),
    key: std.atomic.Value(i64) = .init(no_due),
    /// The fiber that waits, once the timer is set.
    fiber: ?*Fiber = null,
    timer: Timer = .{ .moving = true },

    /// A wait of `f`, its epoch `epoch`, until `deadline`: see it is
    /// covered by the timer.
    fn cover(d: *Deadline, f: *Fiber, epoch: u32, deadline: i96) void {
        const at: i64 = @intCast(@min(deadline, no_due));
        d.at.store(at, .seq_cst);
        d.epoch.store(epoch, .seq_cst);
        if (d.armed.load(.seq_cst) and d.key.load(.seq_cst) <= at) return;
        // The timers it is first set in hold it until it is taken back,
        // wherever the fiber runs since.
        const t = d.timer.timers orelse hereTimers();
        d.timer.timers = t;
        t.lock.lockApart();
        defer t.lock.unlockApart();
        d.fiber = f;
        const latest = d.at.load(.monotonic);
        if (d.timer.index == Timer.no_index) {
            d.timer.due = latest;
            d.key.store(latest, .seq_cst);
            d.armed.store(true, .seq_cst);
            t.insert(&d.timer);
        } else if (latest < d.timer.due) {
            d.timer.due = latest;
            d.key.store(latest, .seq_cst);
            t.up(d.timer.index);
            t.earlier(&d.timer);
        }
    }

    /// The timer is due by `now`, first in `t`, whose lock is held: move
    /// it to the latest deadline, if that is later, or take it out and
    /// end the latest wait, if the fiber is in it; whether that woke it.
    fn come(d: *Deadline, t: *Timers, now: i96) bool {
        while (true) {
            const at = d.at.load(.seq_cst);
            if (at <= now) break;
            d.timer.due = at;
            d.key.store(at, .seq_cst);
            if (d.at.load(.seq_cst) != at) continue;
            t.down(d.timer.index);
            return false;
        }
        t.removeAt(d.timer.index);
        d.armed.store(false, .seq_cst);
        const f = d.fiber.?;
        comePoint(d);
        const epoch = Wait.epochOf(f.wait.word.load(.seq_cst));
        if (epoch != d.epoch.load(.seq_cst)) return false;
        return interrupt(f, epoch, false);
    }

    /// Take the timer back, before the deadline goes: no worker touches
    /// it, or its fiber, after.
    pub const stop = if (preempt) takeBackApart else takeBack;

    /// `stop` in a program built to be preempted: never inlined into the
    /// program's own code (`mustNotBeInCode`).
    noinline fn takeBackApart(d: *Deadline) void {
        takeBack(d);
    }

    fn takeBack(d: *Deadline) void {
        const t = d.timer.timers orelse return;
        t.lock.lockApart();
        defer t.lock.unlockApart();
        if (d.timer.index != Timer.no_index) t.removeAt(d.timer.index);
        d.armed.store(false, .seq_cst);
        t.publish();
    }
};

/// No deadline.
const no_due = std.math.maxInt(i64);

/// The timers of a deterministic run.
var timers_var: Timers = .{};
const timers = split.cell(&timers_var, "sched.timers");

/// A worker's `sleep_due` while it is not asleep.
const awake = std.math.minInt(i64);

/// The earliest deadline any worker holds, or `no_due`: when a worker
/// about to sleep wakes up.
fn earliestDue() i64 {
    var due: i64 = no_due;
    for (workersNow()) |*v| due = @min(due, v.timers.due.load(.seq_cst));
    return due;
}

/// A timer due at `due` was set, the earliest its worker holds: unless a
/// worker asleep wakes by then, kick one, which sleeps again until the
/// earliest deadline. A worker about to sleep notes that it may sleep
/// for good before it reads the deadlines (`sleep`), and the timer's
/// worker publishes the deadline before it reads those notes, all
/// sequentially consistent: so either the sleeper sees the deadline, or
/// this sees the sleeper. The sleeper that wakes by then may leave its
/// sleep first, and hands the timer on as it does (`passTimers`).
fn kickForTimer(due: i64) void {
    var late: ?*Worker = null;
    for (workersNow()) |*v| {
        const until = v.sleep_due.load(.seq_cst);
        if (until == awake) continue;
        if (until <= due) return;
        if (late == null) late = v;
    }
    if (late) |v| v.poller.kick();
}

// -----------------------------------------------------------------------------
// The poller
// -----------------------------------------------------------------------------

/// A worker's queue of kernel events, kqueue on macOS and epoll on Linux:
/// it sleeps in it (`sleep`), and the file descriptors registered with it
/// (`Registration`) wake the fibers waiting on them when they are ready.
/// A worker that sleeps in it holds its lock, so no other polls it, and a
/// registration is never freed while its events are handled (`close`);
/// a worker that runs fibers polls it every 61 turns, and its yield
/// checks every `poll_interval` (`serviceBusy`), and a worker about to
/// sleep polls the others' (`serviceAll`), so a busy worker's
/// descriptors wait no longer than its next turns.
const Poller = struct {
    fd: i32 = -1,
    /// Linux: the eventfd that wakes it (`kick`).
    kick_fd: i32 = -1,
    lock: SpinLock = .{},
    /// How many descriptors are registered with it.
    count: std.atomic.Value(u32) = .init(0),
    /// Removers waiting for the lock (`remove`): a worker does not block
    /// in the poller again while one waits, so the lock it lets go of
    /// when kicked goes to the remover.
    removers: std.atomic.Value(u32) = .init(0),
    /// A kick its worker has not yet taken: a look that finds the kick's
    /// event leaves this set, and the worker's next wait sees it and only
    /// looks (`poll`); a kick while it is set makes no system call.
    kicked: std.atomic.Value(bool) = .init(false),
    /// On the Mac in a release build: whether its worker waits in it,
    /// and whether `os.exit` claimed it there (`ExitClaim`), so the worker
    /// stops as it wakes, before it reads a single event (`tearDown`).
    parked: std.atomic.Value(ExitClaim) = .init(.awake),
    /// The events a look or a wait reads, which only the holder of `lock`
    /// touches: kept here, as nginx keeps its event list, and not on the
    /// stack, where a safe build would fill them before every call.
    evs: [max_events]Event = undefined,

    const darwin = builtin.os.tag.isDarwin();
    const linux = builtin.os.tag == .linux;
    const max_events = 64;
    /// On the Mac the events are read by `kevent64`, whose
    /// `KEVENT_FLAG_IMMEDIATE` returns at once from a look that finds
    /// none: `kevent` with a zero timeout, or any short one, blocks the
    /// thread about 12 µs and switches it out (macOS 27).
    const Event = if (darwin) std.c.kevent64_s else if (linux) std.os.linux.epoll_event else void;

    fn open(p: *Poller) void {
        if (darwin) {
            p.fd = std.c.kqueue();
            if (p.fd < 0) failed("kqueue", p.fd);
            const ev: std.c.kevent64_s = .{ .ident = 0, .filter = std.c.EVFILT.USER, .flags = std.c.EV.ADD | std.c.EV.CLEAR, .fflags = 0, .data = 0, .udata = 0, .ext = .{ 0, 0 } };
            var none: [1]std.c.kevent64_s = undefined;
            _ = std.c.kevent64(p.fd, @ptrCast(&ev), 1, &none, 0, .{}, null);
        } else if (linux) {
            const linux_ = std.os.linux;
            p.fd = @intCast(@as(isize, @bitCast(linux_.epoll_create1(linux_.EPOLL.CLOEXEC))));
            if (p.fd < 0) failed("epoll_create1", p.fd);
            p.kick_fd = @intCast(@as(isize, @bitCast(linux_.eventfd(0, linux_.EFD.NONBLOCK | linux_.EFD.CLOEXEC))));
            if (p.kick_fd < 0) failed("eventfd", p.kick_fd);
            var ev: linux_.epoll_event = .{ .events = linux_.EPOLL.IN | linux_.EPOLL.ET, .data = .{ .ptr = 0 } };
            _ = linux_.epoll_ctl(p.fd, linux_.EPOLL.CTL_ADD, p.kick_fd, &ev);
        }
    }

    /// A worker's poller could not be made: a panic naming the call and
    /// what the system said (`rc`, the call's result).
    fn failed(comptime call: []const u8, rc: i32) noreturn {
        @branchHint(.cold);
        const e: std.posix.E = if (linux) @fromBackingInt(@intCast(-rc)) else std.posix.errno(rc);
        var buf: [96]u8 = undefined;
        @panic(std.fmt.bufPrint(&buf, "the scheduler's {s} failed: {t}", .{ call, e }) catch call);
    }

    fn close(p: *Poller) void {
        if (p.fd >= 0) _ = std.posix.system.close(p.fd);
        if (p.kick_fd >= 0) _ = std.posix.system.close(p.kick_fd);
        p.* = .{};
    }

    /// Wake the worker sleeping in it, or make its next sleep end at once.
    /// A kick still standing (`kicked`) is enough: while it stands, either
    /// its event waits in the poller, or a look took the event and the
    /// worker, which looks at `kicked` under the lock before it waits, has
    /// not yet waited.
    fn kick(p: *Poller) void {
        if (builtin.is_test and test_waking == .counted) test_waking = .kicked;
        // Not a lock, uncounted: nothing waits for the flag to clear.
        if (p.kicked.swap(true, .seq_cst)) return;
        if (darwin) {
            const ev: std.c.kevent64_s = .{ .ident = 0, .filter = std.c.EVFILT.USER, .flags = 0, .fflags = std.c.NOTE.TRIGGER, .data = 0, .udata = 0, .ext = .{ 0, 0 } };
            var none: [1]std.c.kevent64_s = undefined;
            _ = std.c.kevent64(p.fd, @ptrCast(&ev), 1, &none, 0, .{}, null);
        } else if (linux) {
            const one: u64 = 1;
            _ = std.os.linux.write(p.kick_fd, std.mem.asBytes(&one), 8);
        }
    }

    /// Watch `fd` for both readiness to read and to write, reported to
    /// `r` each time it changes (edge-triggered).
    fn add(p: *Poller, fd: i32, r: *Registration) bool {
        if (darwin) {
            const flags = std.c.EV.ADD | std.c.EV.CLEAR;
            // NOTE_OOB: a socket's read event says urgent data waits
            // (`Registration.short_not_empty`).
            const evs = [2]std.c.kevent64_s{
                .{ .ident = @intCast(fd), .filter = std.c.EVFILT.READ, .flags = flags, .fflags = std.c.NOTE.OOB, .data = 0, .udata = @intFromPtr(r), .ext = .{ 0, 0 } },
                .{ .ident = @intCast(fd), .filter = std.c.EVFILT.WRITE, .flags = flags, .fflags = 0, .data = 0, .udata = @intFromPtr(r), .ext = .{ 0, 0 } },
            };
            var none: [1]std.c.kevent64_s = undefined;
            if (std.c.kevent64(p.fd, &evs, 2, &none, 0, .{}, null) < 0) return false;
        } else if (linux) {
            const linux_ = std.os.linux;
            var ev: linux_.epoll_event = .{ .events = linux_.EPOLL.IN | linux_.EPOLL.OUT | linux_.EPOLL.RDHUP | linux_.EPOLL.PRI | linux_.EPOLL.ET, .data = .{ .ptr = @intFromPtr(r) } };
            if (@as(isize, @bitCast(linux_.epoll_ctl(p.fd, linux_.EPOLL.CTL_ADD, fd, &ev))) < 0) return false;
        } else return false;
        _ = p.count.fetchAdd(1, .seq_cst);
        return true;
    }

    /// Stop watching `fd`. Under the lock, so no event for it is being
    /// handled; a worker holding it, asleep in the poller, is woken to
    /// let go.
    fn remove(p: *Poller, fd: i32) void {
        if (!p.lock.tryLock()) {
            _ = p.removers.fetchAdd(1, .seq_cst);
            p.kick();
            p.lock.lock();
            _ = p.removers.fetchSub(1, .seq_cst);
        }
        defer p.lock.unlock();
        if (darwin) {
            const evs = [2]std.c.kevent64_s{
                .{ .ident = @intCast(fd), .filter = std.c.EVFILT.READ, .flags = std.c.EV.DELETE, .fflags = 0, .data = 0, .udata = 0, .ext = .{ 0, 0 } },
                .{ .ident = @intCast(fd), .filter = std.c.EVFILT.WRITE, .flags = std.c.EV.DELETE, .fflags = 0, .data = 0, .udata = 0, .ext = .{ 0, 0 } },
            };
            var none: [1]std.c.kevent64_s = undefined;
            _ = std.c.kevent64(p.fd, &evs, 2, &none, 0, .{}, null);
        } else if (linux) {
            _ = std.os.linux.epoll_ctl(p.fd, std.os.linux.EPOLL.CTL_DEL, fd, null);
        }
        _ = p.count.fetchSub(1, .monotonic);
    }

    /// What an event for stdout carries in place of a `Registration`
    /// (`watchOut`), which is never at address 1.
    const out_mark = 1;

    /// Watch stdout, a pipe or a socket, for room to write, reported once
    /// each time it comes (edge-triggered); counted with the descriptors,
    /// so a poller holding it is looked at as one holding sockets is.
    /// False when the kernel refuses it.
    fn watchOut(p: *Poller) bool {
        if (darwin) {
            const ev: std.c.kevent64_s = .{ .ident = 1, .filter = std.c.EVFILT.WRITE, .flags = std.c.EV.ADD | std.c.EV.CLEAR, .fflags = 0, .data = 0, .udata = out_mark, .ext = .{ 0, 0 } };
            var none: [1]std.c.kevent64_s = undefined;
            if (std.c.kevent64(p.fd, @ptrCast(&ev), 1, &none, 0, .{}, null) < 0) return false;
        } else if (linux) {
            const linux_ = std.os.linux;
            var ev: linux_.epoll_event = .{ .events = linux_.EPOLL.OUT | linux_.EPOLL.ET, .data = .{ .ptr = out_mark } };
            if (@as(isize, @bitCast(linux_.epoll_ctl(p.fd, linux_.EPOLL.CTL_ADD, 1, &ev))) < 0) return false;
        } else return false;
        _ = p.count.fetchAdd(1, .monotonic);
        return true;
    }

    /// Stop watching stdout (`watchOut`). Without the poller's lock: no
    /// registration is freed, and an event for stdout read after this
    /// only has the next look write what fits again.
    fn unwatchOut(p: *Poller) void {
        if (darwin) {
            const ev: std.c.kevent64_s = .{ .ident = 1, .filter = std.c.EVFILT.WRITE, .flags = std.c.EV.DELETE, .fflags = 0, .data = 0, .udata = 0, .ext = .{ 0, 0 } };
            var none: [1]std.c.kevent64_s = undefined;
            _ = std.c.kevent64(p.fd, @ptrCast(&ev), 1, &none, 0, .{}, null);
        } else if (linux) {
            _ = std.os.linux.epoll_ctl(p.fd, std.os.linux.EPOLL.CTL_DEL, 1, null);
        }
        _ = p.count.fetchSub(1, .monotonic);
    }

    /// Wait up to `timeout` nanoseconds (0: only look; null: until an
    /// event) for events, and wake the fibers waiting on what they make
    /// ready; whether any. One who cannot take the lock does nothing,
    /// unless it means to wait. A look that takes the poller's kick
    /// leaves it standing (`kicked`): a worker looks at the pollers of
    /// others as it goes to sleep (`serviceAll`), and at its own, and one
    /// of them, or itself, may be between its last look for work and its
    /// sleep, when a kick taken from under it would leave it asleep with
    /// work queued for it. A wait takes a standing kick under the lock,
    /// which no look holds while it waits, and then only looks.
    ///
    /// Before a wait it writes what stdout takes at once of what `print`
    /// has buffered (`rt.flushBeforeWait`), which never blocks, so a
    /// worker going to sleep always reaches its wait; and when the events
    /// read say stdout has room again (`watchStdout`), it writes more the
    /// same way, after letting go of the poller's lock, or leaves it to
    /// the output lock's holder (`rt.stdoutRoom`).
    fn poll(p: *Poller, timeout: ?i96) bool {
        if (timeout == null or timeout.? > 0) rt.flushBeforeWait();
        var room = false;
        const any = p.pollEvents(timeout, &room);
        if (room) rt.stdoutRoom();
        return any;
    }

    /// `poll` but for stdout: `room` is set when an event says stdout,
    /// watched here, has room to write.
    fn pollEvents(p: *Poller, timeout: ?i96, room: *bool) bool {
        // A look, which leaves a kick it takes; but a deterministic run,
        // on one thread, has no worker to leave it for, and waits a
        // moment in its poller after a look (`advanceClock`), which a
        // kick left there would end.
        const look = timeout != null and timeout.? == 0 and !deterministic.*;
        if (look) {
            if (!p.lock.tryLock()) return false;
        } else {
            while (p.removers.load(.seq_cst) != 0) std.atomic.spinLoopHint();
            p.lock.lock();
        }
        defer p.lock.unlock();
        const wait: ?i96 = if (!look and p.kicked.swap(false, .seq_cst)) 0 else timeout;
        const by = me();
        const opened = beginBatch(by);
        defer endBatch(by, opened);
        // Its own poller's events, while its fibers run short: the rest
        // of the batch they make is kept (`keeps_short`). Another
        // worker's look, the watcher's or a busy worker's, keeps none:
        // it may run a long fiber next while the owner goes to sleep,
        // and then no watch would come for what it kept.
        if (keeps_short) if (by) |b| {
            const owner: *Worker = @alignCast(@fieldParentPtr("poller", p));
            b.short.batch_short = b == owner and runsShort(owner);
        };
        defer if (keeps_short) if (by) |b| {
            b.short.batch_short = false;
        };
        var any = false;
        if (darwin) {
            const evs = &p.evs;
            var ts: std.c.timespec = undefined;
            const now = wait != null and wait.? == 0;
            const tp: ?*const std.c.timespec = if (wait) |t| blk: {
                if (now) break :blk null;
                ts = .{ .sec = @intCast(@divTrunc(t, std.time.ns_per_s)), .nsec = @intCast(@mod(t, std.time.ns_per_s)) };
                break :blk &ts;
            } else null;
            // A wait, not a look: `os.exit` may claim this worker while it
            // waits, and it then stops before it reads what woke it.
            if (tears_down and !look) p.parked.store(.waiting, .seq_cst);
            const n = std.c.kevent64(p.fd, evs, 0, evs, max_events, .{ .IMMEDIATE = now }, tp);
            if (tears_down and !look and p.parked.swap(.awake, .seq_cst) == .claimed) stopForExit(me().?, true);
            if (n <= 0) return false;
            for (evs[0..@intCast(n)]) |ev| {
                if (ev.udata == 0) {
                    if (!look) p.kicked.store(false, .seq_cst);
                    continue;
                }
                if (ev.udata == out_mark) {
                    room.* = true;
                    continue;
                }
                const r: *Registration = @ptrFromInt(ev.udata);
                // An end (EV_EOF) is its own filter's readiness: the end
                // of reading wakes the reader, the end of writing (this
                // side's shutdown, or the other end's reset) the writer.
                // A read event registered with NOTE_OOB carries it while
                // urgent data waits.
                const reads = ev.filter == std.c.EVFILT.READ;
                const bits: u32 = if (reads) Registration.readable else Registration.writable;
                const unsure = ev.flags & (std.c.EV.EOF | std.c.EV.ERROR) != 0 or ev.fflags & std.c.NOTE.OOB != 0;
                if (r.ready(bits, reads and unsure)) any = true;
            }
        } else if (linux) {
            const linux_ = std.os.linux;
            const evs = &p.evs;
            const ms: i32 = if (wait) |t| @intCast(@min(@divTrunc(t + std.time.ns_per_ms - 1, std.time.ns_per_ms), std.math.maxInt(i32))) else -1;
            // A wait, not a look: `os.exit` may claim this worker while it
            // waits, and it then stops before it reads what woke it.
            if (tears_down and !look) p.parked.store(.waiting, .seq_cst);
            const rc: isize = @bitCast(linux_.epoll_wait(p.fd, evs, max_events, ms));
            if (tears_down and !look and p.parked.swap(.awake, .seq_cst) == .claimed) stopForExit(me().?, true);
            if (rc <= 0) return false;
            for (evs[0..@intCast(rc)]) |ev| {
                if (ev.data.ptr == 0) {
                    if (look) continue;
                    p.kicked.store(false, .seq_cst);
                    var drain: u64 = 0;
                    _ = linux_.read(p.kick_fd, std.mem.asBytes(&drain), 8);
                    continue;
                }
                if (ev.data.ptr == out_mark) {
                    room.* = true;
                    continue;
                }
                const r: *Registration = @ptrFromInt(ev.data.ptr);
                var bits: u32 = 0;
                if (ev.events & (linux_.EPOLL.IN | linux_.EPOLL.PRI | linux_.EPOLL.RDHUP | linux_.EPOLL.HUP | linux_.EPOLL.ERR) != 0) bits |= Registration.readable;
                if (ev.events & (linux_.EPOLL.OUT | linux_.EPOLL.HUP | linux_.EPOLL.ERR) != 0) bits |= Registration.writable;
                if (r.ready(bits, ev.events & (linux_.EPOLL.PRI | linux_.EPOLL.RDHUP | linux_.EPOLL.HUP | linux_.EPOLL.ERR) != 0)) any = true;
            }
        }
        return any;
    }
};

/// The sleeping worker that watches every poller, or none: while a
/// worker that does not sleep holds descriptors, it sleeps no longer than
/// `watch_every`, and as it wakes looks at every poller (`serviceAll`),
/// so a busy worker's descriptors wait no longer than that for a look,
/// even while its own yield checks do not come (`sleepIn`). It keeps the
/// watch from one look to the next while such a worker is awake or has
/// slept since the watch began, so one that sleeps and wakes many times
/// a millisecond, as one answering a socket does, finds the watch held
/// and kicks no one as it wakes (`sleep`). Once every such worker has
/// slept through a whole watch, the watcher lets it go.
var watcher_var: std.atomic.Value(?*Worker) = .init(null);
const watcher = split.cell(&watcher_var, "sched.watcher");

/// How long at most the watching worker sleeps between looks.
const watch_every: i96 = std.time.ns_per_ms;

/// Whether a worker other than `w`, awake, holds descriptors: what the
/// watcher looks at every poller for. A watcher letting go reads the
/// counts sequentially consistent (`counted`), against a worker that
/// took its first descriptor (`payWatch`).
fn busyDescriptors(w: ?*Worker, comptime counted: std.builtin.AtomicOrder) bool {
    for (workersNow()) |*v| {
        if (v == w) continue;
        if (v.poller.count.load(counted) != 0 and v.idle.load(.seq_cst) == 0) return true;
    }
    return false;
}

/// Whether `w` is to watch: a worker other than it that holds
/// descriptors is awake, or has slept since the last watch began, so it
/// woke since.
fn watchWanted(w: *Worker) bool {
    if (busyDescriptors(w, .seq_cst)) return true;
    for (workersNow()) |*v| {
        if (v == w or v.poller.count.load(.monotonic) == 0) continue;
        if (v.slept.load(.monotonic) != v.watch_mark.load(.monotonic)) return true;
    }
    return false;
}

/// Sleep in `w`'s poller up to `timeout`; when a worker that does not
/// sleep holds descriptors and no other worker watches, watch: sleep at
/// most `watch_every`, and look at every poller on waking. A watcher
/// holds the watch until it sleeps without one, goes back to work, or
/// trims its heap (`sleep`). It lets go of the watch before it looks at
/// the other workers: a worker that wakes to run fibers marks itself
/// awake before it looks for a watcher, all sequentially consistent, so
/// either it sees no watcher and kicks a sleeper, or this sees it awake.
fn sleepIn(w: *Worker, timeout: ?i96) void {
    if (workersNow().len >= 2) {
        const held = watcher.load(.monotonic) == w;
        if (held) watcher.store(null, .seq_cst);
        if (watchWanted(w) and watcher.cmpxchgStrong(null, w, .seq_cst, .monotonic) == null) {
            for (workersNow()) |*v| v.watch_mark.store(v.slept.load(.monotonic), .monotonic);
            const wait = if (timeout) |t| @min(t, watch_every) else watch_every;
            if (builtin.is_test) if (watch_hook_for_test) |hook| hook(wait);
            _ = w.poller.poll(wait);
            if (keeps_short) w.short.watch_look = true;
            defer if (keeps_short) {
                w.short.watch_look = false;
            };
            return serviceAll();
        }
    }
    _ = w.poller.poll(timeout);
}

/// A worker, `from`, left its sleep while none watches (`leaveSleep`),
/// or runs on busy after it took its first descriptor (`payWatch`):
/// while a worker that does not sleep holds descriptors, have a sleeping
/// worker look again, and watch (`sleepIn`). Not `from` itself, still
/// listed when it leaves its wait to trim.
fn passWatch(from: *Worker) void {
    if (!busyDescriptors(null, .monotonic)) return;
    sleepers.lock.lock();
    var next_up = sleepers.top;
    if (next_up == from) next_up = from.next_sleeper;
    sleepers.lock.unlock();
    if (next_up) |v| v.poller.kick();
}

/// The poller that watches stdout for room to write, or none: read and
/// written only under the runtime's output lock (`watchStdout`), and
/// forgotten as the workers stop (`runMain`).
var stdout_poller_var: ?*Poller = null;
const stdout_poller = split.cell(&stdout_poller_var, "sched.stdout_poller");

/// Under the output lock, after a write of what stdout takes at once
/// (`rt.flushBeforeWait`): keep stdout registered for its writability
/// with one poller while bytes are left over (`want`), and drop it once
/// none are. It goes to the poller of the worker that left the bytes,
/// worker 0's from outside the workers, and stays there until the buffer
/// is empty, whichever worker's look takes its edges: a busy worker's
/// poller is looked at by the others as it is for its sockets. Workers
/// stop for good only once `main` has ended, after the final flush has
/// written the buffer out, blocking (`rt.finish`, `rt.exitNow`), so a
/// registration on a stopped worker leaves no byte unwritten. When the
/// kernel refuses it, the bytes wait for the next worker going to sleep,
/// a full buffer, or the final flush.
pub fn watchStdout(want: bool) void {
    if (want == (stdout_poller.* != null)) return;
    if (!want) {
        stdout_poller.*.?.unwatchOut();
        stdout_poller.* = null;
        return;
    }
    const w = me() orelse if (workersNow().len != 0) &all_workers.*[0] else return;
    if (w.poller.watchOut()) stdout_poller.* = &w.poller;
}

/// A file descriptor a poller watches: how many times the poller has
/// seen it become ready each way (its edges), and the fibers waiting to
/// read and to write, as many of each as wait, as tasks that share a
/// listener each wait to accept. Readiness is edge-triggered: an edge
/// wakes every fiber waiting on it, and each tries its read, write, or
/// accept, and waits again only once that would block. A caller reads
/// the count before its call (`edges`) and waits only while it is
/// unchanged (`waitReady`), so an edge after the call reaches every such
/// caller, whichever of them runs first, and none takes it from another.
pub const Registration = struct {
    fd: i32,
    poller: *Poller,
    /// The edges seen: to read in the low 32 bits, to write in the high.
    seen: std.atomic.Value(u64) = .init(0),
    /// Guards `readers` and `writers`. `waiting` counts the fibers about
    /// to list themselves or listed: a waiter counts itself, then looks
    /// at `seen`, and the poller counts an edge, then looks at the count,
    /// so it takes the lock only when one may wait.
    lock: SpinLock = .{},
    waiting: std.atomic.Value(u32) = .init(0),
    readers: Waiters = .{},
    writers: Waiters = .{},
    /// The read edges counted before the last read that came back
    /// short, with bit 32 set, or 0: a short read left nothing to read,
    /// so the next read waits for an edge past those before it calls
    /// (`drained`), and makes no call only to be told to wait. Only the
    /// fibers reading touch it.
    drained_at: std.atomic.Value(u64) = .init(0),
    /// Set once the poller sees the end of reading (the other end's
    /// half-close, a hang-up, a failure) or urgent data, before it counts
    /// that edge: after the end a read returns at once, and a read stops
    /// at urgent data's mark, short with bytes behind it that make no
    /// edge, so from then on a short read is not taken to leave nothing.
    short_not_empty: std.atomic.Value(bool) = .init(false),
    /// Its neighbors in the list of every registration, kept in a
    /// deterministic run, which looks at what each still has to send
    /// before its clock jumps (`unsent`).
    prev: ?*Registration = null,
    next: ?*Registration = null,

    /// An end of the descriptor is readiness too, for the waits it ends:
    /// the end of reading (the other end shut down writing, EOF or RDHUP)
    /// is readiness to read, and the end of writing (EOF on macOS's write
    /// filter) readiness to write; a hang-up or a failure (HUP, ERR, a
    /// reset) is both. Each wait then tries its read or write, which
    /// returns at once, 0 or a failure, so none waits on an end again,
    /// and one side's end never wakes the other side's wait.
    pub const readable: u32 = 1;
    pub const writable: u32 = 2;

    /// The edges seen for `interest`, from `seen`'s value `v`.
    fn edgesOf(v: u64, interest: u32) u32 {
        return @truncate(if (interest == readable) v else v >> 32);
    }

    /// The poller saw `bits`, and the end of reading or urgent data when
    /// `unsure`: count an edge each way, then wake who waits on them. The
    /// mark is set before the edge is counted, so a reader that reads the
    /// count sees it (`drained`).
    fn ready(r: *Registration, bits: u32, unsure: bool) bool {
        if (unsure) r.short_not_empty.store(true, .monotonic);
        _ = r.seen.fetchAdd(@as(u64, bits & readable) | @as(u64, bits & writable) << 31, .seq_cst);
        if (r.waiting.load(.seq_cst) == 0) return false;
        r.lock.lock();
        defer r.lock.unlock();
        var any = false;
        if (bits & readable != 0 and r.readers.wakeAll()) any = true;
        if (bits & writable != 0 and r.writers.wakeAll()) any = true;
        return any;
    }
};

/// Watch `fd`, which must not block, with the running worker's poller
/// (worker 0's outside the workers), or on the Mac with worker 0's
/// (`one_poller`); null when the kernel refuses it.
pub const register = if (preempt) registerApart else registerIn;

/// On the Mac every descriptor waits in worker 0's poller, wherever it
/// is registered from, as `http.serve`'s connections wait in their
/// acceptor's. A thread blocked in a kqueue wakes for each event posted
/// to it, so with a poller a worker each worker is woken by its own
/// sockets, every worker stays in play, and each, as it goes to sleep,
/// looks at every other's poller, about 3 µs a look on kqueues the
/// kernel is posting to: bench/net's echo, 200 connections on ten
/// workers, made 9.0 system calls a round trip, 4.5 of them such looks,
/// and ran 16% slower than Tokio. With one poller, one worker reads 40
/// to 59 events at a call, the others are woken only for work, and a
/// round trip makes 4.5 calls: echo is 19% faster, ping-pong and connect
/// level (macOS 27). Linux keeps a poller a worker, which leads Tokio on
/// echo there. While worker 0 computes, its poller is looked at by the
/// others as they go to sleep, each `watch_every` by the watcher
/// (`sleepIn`), and by every busy worker's turns and checks as its own
/// would be (`busyPoller`).
const one_poller = Poller.darwin;

/// `register` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn registerApart(fd: i32) ?*Registration {
    return registerIn(fd);
}

fn registerIn(fd: i32) ?*Registration {
    if (!started.*) startWorkers();
    const w = if (one_poller) &all_workers.*[0] else me() orelse &all_workers.*[0];
    const r = std.heap.smp_allocator.create(Registration) catch rt.oom();
    r.* = .{ .fd = fd, .poller = &w.poller };
    if (!w.poller.add(fd, r)) {
        std.heap.smp_allocator.destroy(r);
        return null;
    }
    if (deterministic.*) {
        r.next = registered.*;
        if (registered.*) |n| n.prev = r;
        registered.* = r;
    }
    // Its first descriptor, taken while it is awake: a watch is owed at
    // its loop's next turn, if it is still busy then (`payWatch`). With
    // one poller the debt is the registering worker's, not worker 0's:
    // worker 0 may be computing, with no turn to pay it at, and the
    // registering worker is awake, and either turns, still busy, and
    // pays, or sleeps and watches itself (`sleepIn`).
    if (one_poller) {
        if (me()) |by| {
            if (w.poller.count.load(.monotonic) == 1) by.watch_owed = true;
        }
    } else if (me() == w and w.poller.count.load(.monotonic) == 1) w.watch_owed = true;
    return r;
}

/// How many connections a task waits to finish making
/// (`net.finish_connect`). On the Mac, while any does, a sleep's first
/// wait ends within `connect_wait`, which macOS wakes about 2 µs sooner
/// than one with no deadline: bench/net's connect takes 51 µs a
/// connection so, where it took 58 with no such wait. Only then: a first
/// wait like it at every sleep of a worker holding descriptors made
/// ping-pong 7% slower than Tokio's (docs/internals/scheduler.md). A wait
/// of 10 µs or more wakes so; one of 5 µs or less does not (macOS 27).
var connecting_var: std.atomic.Value(u32) = .init(0);
pub const connecting = split.cell(&connecting_var, "sched.connecting");
const connect_wait: i96 = 20 * std.time.ns_per_us;

/// Every registration, in a deterministic run, which runs on one thread.
var registered_var: ?*Registration = null;
const registered = split.cell(&registered_var, "sched.registered");

/// Stop watching the descriptor and free `r`, before the descriptor is
/// closed. No fiber may be waiting on it.
pub fn deregister(r: *Registration) void {
    if (deterministic.*) {
        if (r.prev) |p| p.next = r.next else if (registered.* == r) {
            registered.* = r.next;
        }
        if (r.next) |n| n.prev = r.prev;
    }
    r.poller.remove(r.fd);
    std.heap.smp_allocator.destroy(r);
}

/// The edges `r`'s poller has seen for `interest`: what a caller reads
/// before a call that may find the descriptor not ready, to wait on
/// (`waitReady`).
pub fn edges(r: *Registration, interest: u32) u32 {
    return Registration.edgesOf(r.seen.load(.acquire), interest);
}

/// Whether a read on `r` would find nothing: its last read came back
/// short, leaving nothing behind it, and the poller has seen no edge to
/// read since (`seen`, read before the call). A stream's read returns
/// less than it asked when it took all there was, and bytes that come
/// after it make an edge, so the read would only be told to wait: the
/// caller waits for an edge past `seen` (`waitReady`) first. Once the
/// poller has seen the end of reading or urgent data, at whose mark a
/// read stops short with bytes behind it, no read waits first
/// (`Registration.short_not_empty`): the poller sees urgent data on the
/// read event that reports its bytes (kqueue's NOTE_OOB, asked for as
/// the read filter is added) or as EPOLLPRI, neither a call of its own,
/// and marks it before it counts that edge, which wakes a read already
/// waiting.
pub fn drained(r: *Registration, seen: u32) bool {
    return r.drained_at.load(.monotonic) == (@as(u64, seen) | 1 << 32) and !r.short_not_empty.load(.monotonic);
}

/// A read on `r` took bytes, all there were when `short`: the read
/// edges counted before it were `seen` (`drained`).
pub fn readCame(r: *Registration, seen: u32, short: bool) void {
    r.drained_at.store(if (short) @as(u64, seen) | 1 << 32 else 0, .monotonic);
}

/// How a wait on a descriptor ended (`waitReady`).
pub const Readiness = enum { ready, canceled, timeout };

/// Wait for `r` to be ready for `interest` (`Registration.readable` or
/// `.writable`), or for its end, until `deadline`: for an edge past
/// `seen`, the count the caller read before the call that would have
/// blocked (`edges`). A cancel ends the wait when `cancelable`. An edge
/// that came since is taken at once, which spends from the fiber's budget
/// (`spendBudget`).
pub fn waitReady(r: *Registration, interest: u32, seen: u32, deadline: ?i96, cancelable: bool) Readiness {
    return waitReadyIn(r, interest, seen, deadline, cancelable, null);
}

/// `waitReady` until `deadline`, which the deadline `moving` carries to
/// its timer (`Deadline`): a wait that sets no timer of its own, for a
/// connection that waits again and again, each time with a later
/// deadline. The clock is read only once a wake was not for an edge.
pub fn waitReadyBy(r: *Registration, interest: u32, seen: u32, moving: *Deadline, deadline: i96, cancelable: bool) Readiness {
    return waitReadyIn(r, interest, seen, deadline, cancelable, moving);
}

fn waitReadyIn(r: *Registration, interest: u32, seen: u32, deadline: ?i96, cancelable: bool, moving: ?*Deadline) Readiness {
    const f = current().?;
    const ws = if (interest == Registration.readable) &r.readers else &r.writers;
    var looked = false;
    while (true) {
        if (edges(r, interest) != seen) {
            spendBudget();
            return .ready;
        }
        if (cancelable and isCanceled(f)) return .canceled;
        if (moving == null or looked) if (deadline) |d| if (nowNs() >= d) return .timeout;
        looked = true;
        pausePoint();
        // An edge the poller saw before this fiber was listed, under the
        // lock, or one that woke it: it tries its call again.
        r.lock.lock();
        _ = r.waiting.fetchAdd(1, .seq_cst);
        const woken = Registration.edgesOf(r.seen.load(.seq_cst), interest) != seen or
            (if (moving) |m| sleepOnBy(ws, &r.lock, deadline.?, cancelable, m) else sleepOn(ws, &r.lock, deadline, cancelable));
        _ = r.waiting.fetchSub(1, .seq_cst);
        r.lock.unlock();
        if (woken) return .ready;
    }
}

/// `sleepOn` until the deadline `moving` carries (`Deadline`).
const sleepOnBy = if (preempt) sleepOnByApart else sleepOnByIn;

/// `sleepOnBy` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn sleepOnByApart(ws: *Waiters, lock: *SpinLock, deadline: i96, cancelable: bool, moving: *Deadline) bool {
    return sleepOnIn(ws, lock, deadline, cancelable, moving);
}

fn sleepOnByIn(ws: *Waiters, lock: *SpinLock, deadline: i96, cancelable: bool, moving: *Deadline) bool {
    return sleepOnIn(ws, lock, deadline, cancelable, moving);
}

/// Whether the task `f` runs is canceled: a sequentially consistent load,
/// which a canceler's store of the flag, then its load of the wait's
/// word (`interruptForCancel`), pairs with, so of the fiber that begins
/// a wait and then looks, and the canceler, at least one sees the other.
fn isCanceled(f: *Fiber) bool {
    const control = f.state.control orelse return false;
    return control.canceled.load(.seq_cst);
}

/// Test only: a handshake held open at a point a test names
/// (`pausePoint`), until the test lets it go, so the test can land
/// another thread's step there.
pub const Pause = struct {
    reached: std.atomic.Value(bool) = .init(false),
    go: std.atomic.Value(bool) = .init(false),
};

/// The pause the next `pausePoint` holds, set by a test. Test only, so
/// never in a split build, and a plain variable rather than a cell.
var test_pause: std.atomic.Value(?*Pause) = .init(null);

/// The pause the next `stealPoint` holds, set by a test: a thief between
/// copying a victim's fibers and claiming them (`Ring.stealFrom`). Test
/// only, a plain variable rather than a cell.
var test_steal_pause: std.atomic.Value(?*Pause) = .init(null);

inline fn stealPoint() void {
    if (test_steal_pause.load(.monotonic) == null) return;
    const p = test_steal_pause.swap(null, .seq_cst) orelse return;
    p.reached.store(true, .seq_cst);
    while (!p.go.load(.seq_cst)) std.atomic.spinLoopHint();
}

/// In a test that set `test_pause`, hold here until it lets go: between
/// a waiting point's last look at its cancel flag and the wait it begins.
inline fn pausePoint() void {
    if (!builtin.is_test) return;
    if (test_pause.load(.monotonic) == null) return;
    const p = test_pause.swap(null, .seq_cst) orelse return;
    p.reached.store(true, .seq_cst);
    while (!p.go.load(.seq_cst)) std.atomic.spinLoopHint();
}

/// The pause the next `searchedPoint` holds, set by a test. Test only,
/// so never in a split build, and a plain variable rather than a cell.
var test_searched: std.atomic.Value(?*Pause) = .init(null);

/// In a test that set `test_searched`, hold here until it lets go: a
/// worker that searched and found nothing, still counted as searching
/// (`loop`).
inline fn searchedPoint() void {
    if (!builtin.is_test) return;
    if (test_searched.load(.monotonic) == null) return;
    const p = test_searched.swap(null, .seq_cst) orelse return;
    p.reached.store(true, .seq_cst);
    while (!p.go.load(.seq_cst)) std.atomic.spinLoopHint();
}

/// Test only: what the next moving deadline due for a wait calls, set
/// by a test, between its read of the latest deadline and its read of the
/// fiber's wait (`comePoint`), so the test can land a new wait there.
/// Its own, so no other point takes it.
var test_come: std.atomic.Value(?*const fn (*Deadline) void) = .init(null);

/// In a test that set `test_come`, call it: in `Deadline.come`, once the
/// deadline has passed and before the fiber's wait is read.
inline fn comePoint(d: *Deadline) void {
    if (!builtin.is_test) return;
    if (test_come.load(.monotonic) == null) return;
    const hold = test_come.swap(null, .seq_cst) orelse return;
    hold(d);
}

/// Test only: what the wakes of two fibers a test names did (`wakeIn`):
/// how many there were, and how many left the fiber in the waking
/// worker's "run next" slot quietly, displacing no fiber that wakes a
/// worker, telling no busy worker's check (`waiting`), and kicking no
/// worker's poller.
pub const WakeCount = struct {
    fibers: [2]std.atomic.Value(?*Fiber) = .{ .init(null), .init(null) },
    wakes: std.atomic.Value(u32) = .init(0),
    quiet: std.atomic.Value(u32) = .init(0),
};

/// The count the wakes of its fibers go to, set by a test. Test only, so
/// never in a split build, and a plain variable rather than a cell.
var test_wakes: std.atomic.Value(?*WakeCount) = .init(null);

/// Test only: whether this thread is in a wake `test_wakes` counts, and
/// whether it has kicked a poller in it (`Poller.kick`). Never compiled
/// outside a test, so never in a split build.
threadlocal var test_waking: enum { no, counted, kicked } = .no;

/// In a test that set `test_wakes`, count a wake of one of its fibers.
inline fn countWake(f: *Fiber) void {
    if (!builtin.is_test) return;
    const c = test_wakes.load(.monotonic) orelse return;
    if (f != c.fibers[0].load(.monotonic) and f != c.fibers[1].load(.monotonic)) return;
    _ = c.wakes.fetchAdd(1, .monotonic);
    test_waking = .counted;
}

/// The wake `countWake` counted left its fiber in the slot quietly,
/// unless it kicked a poller.
inline fn countQuiet() void {
    if (!builtin.is_test) return;
    if (test_waking == .counted) _ = test_wakes.load(.monotonic).?.quiet.fetchAdd(1, .monotonic);
}

/// How many waits that end at once a fiber makes before it yields.
const budget_size = 128;

/// A wait ended at once: spend from the running fiber's budget, and yield
/// once it is spent, so other work on its worker runs.
pub const spendBudget = if (preempt) spendBudgetApart else spendBudgetIn;

/// `spendBudget` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn spendBudgetApart() void {
    return spendBudgetIn();
}

fn spendBudgetIn() void {
    const f = current() orelse return;
    f.budget -%= 1;
    if (f.budget != 0) return;
    f.budget = budget_size;
    if (!deterministic.*) if (me()) |w| if (hasOwnWork(w)) yield();
}

/// Wake the fibers whose timers are due on worker `w`, and those its
/// poller's events make ready (`busyPoller`), when it holds descriptors:
/// what a worker looks at every 61 turns.
fn service(w: *Worker) void {
    deliverInterrupt();
    const opened = beginBatch(w);
    defer endBatch(w, opened);
    if (w.timers.due.load(.acquire) != no_due) _ = w.timers.fire(nowNs());
    const p = busyPoller(w);
    if (p.count.load(.monotonic) != 0) _ = p.poll(0);
}

/// Before a worker sleeps: wake the fibers whose timers are due on any
/// worker, and those the events of any poller no worker sleeps in make
/// ready.
fn serviceAll() void {
    deliverInterrupt();
    const by = me();
    const opened = beginBatch(by);
    defer endBatch(by, opened);
    const now = nowNs();
    for (workersNow()) |*v| {
        _ = v.timers.fire(now);
        if (v.poller.count.load(.monotonic) != 0 and !(keeps_short and skipsLook(v, by, now))) {
            if (builtin.is_test) if (look_hook_for_test) |hook| hook(v);
            _ = v.poller.poll(0);
        }
    }
}

/// On the Mac, whether `by`, going to sleep, skips `v`'s poller
/// (`keeps_short`): `v`'s fibers are short and its present one has not
/// yet run `long_run`, so it looks at its own soon. The watcher skips
/// none (`Worker.short.watch_look`).
inline fn skipsLook(v: *Worker, by: ?*Worker, now: i96) bool {
    if (v == by or (if (by) |b| b.short.watch_look else false) or !runsShort(v)) return false;
    const since = v.short.run_since.load(.monotonic);
    return since == 0 or @as(i64, @intCast(now)) - since < long_run;
}

/// An interrupt canceled `main` (`rt.onInterrupt`): end its wait, here
/// on a worker, as the handler may not. What a worker looks at as it
/// services its poller and timers.
inline fn deliverInterrupt() void {
    if (rt.interrupt_pending.load(.monotonic)) {
        @branchHint(.unlikely);
        if (rt.interrupt_pending.swap(false, .seq_cst)) rt.cancelMain();
    }
}

/// From the interrupt handler: wake every worker, so one sleeping in its
/// poller, or the next to service it, passes the cancel on. A kick is
/// one system call, which a handler may make. Once `main` has ended
/// there is nothing to cancel: `runMain` closes the pollers only after
/// `stopping` is set and every handler that looked before has left
/// (`kicking`).
pub fn kickForInterrupt() void {
    _ = kicking.fetchAdd(1, .seq_cst);
    defer _ = kicking.fetchSub(1, .seq_cst);
    if (stopping.load(.seq_cst)) return;
    for (workersNow()) |*w| w.poller.kick();
}

/// How many interrupt handlers are kicking the pollers.
var kicking_var: std.atomic.Value(u32) = .init(0);
const kicking = split.cell(&kicking_var, "sched.kicking");

// -----------------------------------------------------------------------------
// The blocking pool
// -----------------------------------------------------------------------------

/// Threads that run calls which block the thread they run on (reading a
/// file, say), so no worker blocks on one: a fiber that makes such a call
/// waits, and the pool thread that ran it wakes it. A call counts a
/// thread busy as it is handed one (`submit`); a thread idle
/// `retire_after` ends.
///
/// A call that finds no thread idle, and more calls queued than threads
/// on their way back from one (`finishing`, which take the next call
/// without sleeping), starts a thread, up to `soft` (one fewer than the
/// performance cores): a stream of short calls (a file read each) keeps a few
/// threads busy, each taking the next call as it ends one, rather than
/// waking a sleeping thread for each, and does not crowd the file
/// system. Past `soft`, the pool grows toward `max` only while its
/// oldest queued call has waited `grow_after` (`monitor`), so calls that
/// block for long (a pipe, a slow disk) still get threads.
/// `RIG_BLOCKING_THREADS` sets both bounds.
const Pool = struct {
    lock: SpinLock = .{},
    head: ?*Call = null,
    tail: ?*Call = null,
    /// Threads waiting for a call: `idle` of them free, and `reserved`
    /// counted busy by a call queued for one, never more than the calls
    /// queued (`queued`).
    idle: u32 = 0,
    reserved: u32 = 0,
    queued: u32 = 0,
    /// Threads that ran a call and woke its fiber, not yet back under the
    /// lock, where each takes the next call queued.
    finishing: std.atomic.Value(u32) = .init(0),
    /// Threads running, idle or not.
    threads: u32 = 0,
    word: std.atomic.Value(u32) = .init(0),
    /// The threads a call starts at once (`soft`), and the most the pool
    /// runs (`max`), read once (`poolBounds`).
    soft: u32 = 0,
    max: u32 = 0,
    /// The monitor's word, which a call moves as it waits for a thread
    /// past `soft`; whether the monitor runs, and whether it looks every
    /// `grow_after` (`ticking`), so a call need not wake it.
    monitor_word: std.atomic.Value(u32) = .init(0),
    monitoring: bool = false,
    ticking: bool = false,
    /// Each running pool thread's waker, under the lock: a thread lists
    /// its own as it starts and takes it off before it ends, so a waker
    /// listed names a live thread (`stop`).
    wakers: ?*Waker = null,
    /// Calls a waiter left that are not yet freed: each still runs, or
    /// waits for a thread, and may hold what its result owns
    /// (`settleLeftCalls`).
    left_calls: std.atomic.Value(u32) = .init(0),
    /// When a thread last ended a call, or the monitor last started one:
    /// the pool grows past `soft` only once no thread has ended one for
    /// `grow_after`, so its threads are blocked, not merely behind.
    progress: i96 = 0,

    const default_max = 64;

    fn submit(p: *Pool, c: *Call) void {
        // The clock is read before the lock is taken, never under it.
        const at = nowReal();
        p.lock.lock();
        if (p.max == 0) poolBounds(p);
        c.next = null;
        c.at = at;
        if (p.tail) |t| t.next = c else p.head = c;
        p.tail = c;
        p.queued += 1;
        // What the call needs: an idle thread woken; a thread started; the
        // monitor started, or woken unless it already looks; or nothing,
        // when a thread on its way back takes it, or every thread is busy
        // and the first to end a call takes it.
        var wake_idle = false;
        var start = false;
        var start_monitor = false;
        var watch = false;
        if (p.idle > 0) {
            p.idle -= 1;
            p.reserved += 1;
            wake_idle = true;
        } else if (p.queued - p.reserved > p.finishing.load(.seq_cst)) {
            if (p.threads < p.soft) {
                p.threads += 1;
                start = true;
            } else if (p.threads < p.max and !stopping.load(.acquire)) {
                if (!p.monitoring) {
                    p.monitoring = true;
                    start_monitor = true;
                } else watch = !p.ticking;
            }
        }
        p.lock.unlock();
        if (start) {
            const th = std.Thread.spawn(.{}, poolMain, .{p}) catch rt.oom();
            th.detach();
        } else if (start_monitor) {
            const th = std.Thread.spawn(.{}, monitor, .{p}) catch rt.oom();
            th.detach();
        } else if (watch) {
            _ = p.monitor_word.fetchAdd(1, .seq_cst);
            rt.io().futexWake(u32, &p.monitor_word.raw, 1);
        } else if (wake_idle) {
            _ = p.word.fetchAdd(1, .seq_cst);
            rt.io().futexWake(u32, &p.word.raw, 1);
        }
    }

    /// Whether no call is queued, running, or on its way back, and none a
    /// waiter left is still out: every thread waits for a call. Under the
    /// lock.
    fn isIdle(p: *Pool) bool {
        return p.head == null and p.queued == 0 and p.reserved == 0 and p.idle == p.threads and
            p.finishing.load(.seq_cst) == 0 and p.left_calls.load(.seq_cst) == 0;
    }

    /// The next call, for a thread that waited for it when `waited`: it
    /// fills a reservation, if there is one, and is otherwise no longer
    /// free.
    fn take(p: *Pool, waited: bool) ?*Call {
        const c = p.head orelse return null;
        p.head = c.next;
        if (p.head == null) p.tail = null;
        p.queued -= 1;
        if (waited) {
            if (p.reserved > 0) p.reserved -= 1 else p.idle -= 1;
        } else if (p.reserved > p.queued) {
            // A busy thread took the call a waiting one was reserved for,
            // which is free again.
            p.reserved -= 1;
            p.idle += 1;
        }
        return c;
    }

    /// As `main` ends: wake the idle threads, which end, and wait for
    /// every thread to end, up to `stop_wait` for one still running a
    /// call a fiber gave up waiting for (`blockingStop`) that its wake
    /// did not end, which may never return: the process then ends under
    /// it.
    fn stop(p: *Pool) void {
        const since = nowReal();
        _ = p.monitor_word.fetchAdd(1, .seq_cst);
        rt.io().futexWake(u32, &p.monitor_word.raw, 1);
        while (true) {
            _ = p.word.fetchAdd(1, .seq_cst);
            rt.io().futexWake(u32, &p.word.raw, std.math.maxInt(u32));
            _ = p.monitor_word.fetchAdd(1, .seq_cst);
            rt.io().futexWake(u32, &p.monitor_word.raw, 1);
            p.lock.lock();
            const left = p.threads + @intFromBool(p.monitoring);
            p.lock.unlock();
            if (left == 0 or nowReal() - since >= stop_wait) return;
            std.Thread.yield() catch {};
        }
    }

    const stop_wait: i96 = std.time.ns_per_s;
    const wake_again: i96 = std.time.ns_per_ms;

    /// Wake each thread whose call was left again: for a wake that came
    /// before the call entered its system call, and so was lost.
    fn wakeLeft(p: *Pool) void {
        p.lock.lock();
        defer p.lock.unlock();
        var w = p.wakers;
        while (w) |k| : (w = k.next) if (k.control.canceled.load(.seq_cst)) rt.wakeThread(k.thread);
    }

    /// List the running thread's waker; under the lock.
    fn listWaker(p: *Pool, w: *Waker) void {
        w.prev = null;
        w.next = p.wakers;
        if (p.wakers) |h| h.prev = w;
        p.wakers = w;
    }

    /// Take the running thread's waker off the list; under the lock.
    fn unlistWaker(p: *Pool, w: *Waker) void {
        if (w.prev) |a| a.next = w.next else p.wakers = w.next;
        if (w.next) |b| b.prev = w.prev;
        w.prev = null;
        w.next = null;
    }

    /// How long the oldest queued call waits before the pool grows past
    /// `soft`, and how often the monitor looks.
    const grow_after: i96 = std.time.ns_per_ms;
};

/// How long a pool thread waits for a call before it ends.
var retire_after_var: i96 = 10 * std.time.ns_per_s;
const retire_after = split.cell(&retire_after_var, "sched.retire_after");

/// The pool's bounds: `RIG_BLOCKING_THREADS` for both, if set; else
/// `soft` one fewer than the performance cores (`performanceCores`),
/// which the workers share, at least 2, and `max` `Pool.default_max`.
/// On a Mac of 4 performance cores, loco read 125,000 files 9% faster
/// with 3 threads than with 4.
fn poolBounds(p: *Pool) void {
    if (rt.process.*) |proc| if (proc.environ.getPosix("RIG_BLOCKING_THREADS")) |v| {
        const n = std.fmt.parseInt(u32, v, 10) catch 0;
        if (n > 0) {
            p.soft = n;
            p.max = n;
            return;
        }
    };
    p.soft = @max(2, @min(performanceCores() -| 1, Pool.default_max));
    p.max = Pool.default_max;
}

/// The cores a thread runs fastest on: on macOS the performance cores
/// (`hw.perflevel0.physicalcpu`), elsewhere every core, at most 8.
fn performanceCores() u32 {
    if (rt.macPerformanceCores()) |n| return n;
    return @intCast(@min(8, std.Thread.getCpuCount() catch 4));
}

/// Grow the pool past `soft` while its threads are blocked: once its
/// oldest queued call has waited `Pool.grow_after`, and no thread has
/// ended a call for as long (`progress`), start one thread, up to `max`,
/// and look again `grow_after` later; sleep while no call waits. It ends
/// as `main` ends (`stop`).
fn monitor(p: *Pool) void {
    defer rt.fast_alloc.threadExit();
    const alt = rt.AltStack.attachOrStop();
    defer alt.detach();
    while (true) {
        const seen = p.monitor_word.load(.seq_cst);
        const now = nowReal();
        p.lock.lock();
        if (stopping.load(.acquire)) {
            p.monitoring = false;
            p.ticking = false;
            p.lock.unlock();
            return;
        }
        const backlog = p.head != null and p.queued - p.reserved > p.finishing.load(.seq_cst);
        var start = false;
        if (backlog and p.threads < p.max and now - p.head.?.at >= Pool.grow_after and now - p.progress >= Pool.grow_after) {
            p.threads += 1;
            p.progress = now;
            start = true;
        }
        p.ticking = backlog;
        p.lock.unlock();
        if (start) {
            const th = std.Thread.spawn(.{}, poolMain, .{p}) catch rt.oom();
            th.detach();
        }
        // While a call waits, look again in `grow_after`; else sleep until
        // a call waits past `soft` (or `retire_after`, to look anyway).
        const wait_for = if (backlog) Pool.grow_after else retire_after.*;
        rt.io().futexWaitTimeout(u32, &p.monitor_word.raw, seen, .{ .duration = .{ .raw = .{ .nanoseconds = wait_for }, .clock = .awake } }) catch {};
    }
}

/// A call for the blocking pool: how to run it, and how to end the wait
/// of the fiber that made it.
const Call = struct {
    run: *const fn (*Call) void,
    next: ?*Call = null,
    /// When it was queued (`submit`), for the monitor.
    at: i96 = 0,
};

var pool_var: Pool = .{};
const pool = split.cell(&pool_var, "sched.pool");

fn poolMain(p: *Pool) void {
    // The thread's heap goes to the next thread as it ends (`alloc.zig`).
    defer rt.fast_alloc.threadExit();
    const alt = rt.AltStack.attachOrStop();
    defer alt.detach();
    waker().thread = rt.threadId();
    rt.task().control = &waker().control;
    p.lock.lock();
    p.listWaker(waker());
    // Started for a call: it is busy, not among the threads waiting.
    var waited = false;
    while (true) {
        if (p.take(waited)) |c| {
            p.lock.unlock();
            c.run(c);
            const ended = nowReal();
            p.lock.lock();
            _ = p.finishing.fetchSub(1, .seq_cst);
            p.progress = ended;
            waited = false;
            continue;
        }
        if (stopping.load(.acquire)) {
            p.threads -= 1;
            p.unlistWaker(waker());
            p.lock.unlock();
            return;
        }
        p.idle += 1;
        waited = true;
        const since = nowReal();
        while (true) {
            const seen = p.word.load(.seq_cst);
            p.lock.unlock();
            rt.io().futexWaitTimeout(u32, &p.word.raw, seen, .{ .duration = .{ .raw = .{ .nanoseconds = retire_after.* }, .clock = .awake } }) catch {};
            p.lock.lock();
            if (p.head != null) break;
            // No call: end once idle long enough, or as `main` ends. With
            // none queued, none is reserved, so this thread is free.
            if (stopping.load(.acquire) or nowReal() - since >= retire_after.*) {
                p.idle -= 1;
                p.threads -= 1;
                p.unlistWaker(waker());
                p.lock.unlock();
                return;
            }
        }
    }
}

/// The real monotonic clock, in nanoseconds, even in a deterministic run.
fn nowReal() i96 {
    return std.Io.Timestamp.now(rt.io(), .awake).nanoseconds;
}

/// `f(args...)`, a call that may block its thread: on the blocking pool,
/// while the fiber making it waits, so its worker runs other fibers.
/// Outside every fiber, and in a deterministic run, it runs here. No
/// cancel or deadline ends the wait (`blockingStop` is the waiting point
/// that does), so the fiber waits until the call is done, and `args` are
/// passed as they are: a call may read into a buffer its caller gives a view of.
pub fn blocking(comptime f: anytype, args: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
    if (!onPool()) return @call(.auto, f, args);
    return switch (poolCall(f, args, false, null)) {
        .done => |r| r,
        .canceled, .timeout => unreachable,
    };
}

/// How a call on the blocking pool ended for the fiber waiting on it.
pub fn PoolResult(comptime R: type) type {
    return union(enum) { done: R, canceled, timeout };
}

/// `f(args...)` on the blocking pool as a waiting point: a cancel of the
/// running task, or its deadline, ends the wait (`.canceled`,
/// `.timeout`) while the call runs on to its end on its thread, which
/// then drops its result (`rt.dropElement`). The waiter that leaves
/// cancels the call and wakes the system call it blocks in (`Waker`),
/// so a call that waits on another process (a FIFO's open, a pipe's
/// read) ends at its next retry (`rt.checkStop`); one not yet started
/// never starts. So the call must not point
/// into the waiter's frame: `args` are copied into the call's own state,
/// a `[]const u8` among them copied with what it points to, and freed
/// once `f` returns. Any other pointer among them, at any depth, is
/// rejected as the program compiles (`leavable`), since the waiter may
/// free what it points to, or the call write through it, after the
/// waiter left. What the call writes into it owns: a `rt.String` or an
/// `rt.net.Fd` passed by value moves into the call, which drops it or
/// returns it. A call that never starts gives it back at once, into
/// `back`, or drops it when `back` is null (`giveBack`): its waiter,
/// stopped before it was queued or while it was, knows it never will.
/// A task canceled, or past its deadline, before the call starts does
/// not make it. Outside every fiber, and in a deterministic run, it
/// runs here.
pub fn blockingStop(comptime f: anytype, args: anytype, back: ?*@TypeOf(args)) PoolResult(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
    if (!onPool()) return .{ .done = @call(.auto, f, args) };
    return poolCall(f, args, true, back);
}

/// Whether a call `blocking` or `blockingStop` makes here goes to the
/// blocking pool, rather than running on this thread.
pub fn onPool() bool {
    return !deterministic.* and current() != null;
}

/// As the program ends, before its leak check (`rt.finish`): wait for
/// each call a waiter left to end and drop what its result owns, up to
/// `Pool.stop_wait` for one its wake does not end, waking the threads of
/// those still running every `Pool.wake_again`. A waiter wakes its call
/// as it leaves, but the call's thread may not have run since.
pub fn settleLeftCalls() void {
    if (pool.left_calls.load(.seq_cst) == 0) return;
    const since = nowReal();
    var woke = since;
    while (pool.left_calls.load(.seq_cst) != 0) {
        const now = nowReal();
        if (now - since >= Pool.stop_wait) return;
        if (now - woke >= Pool.wake_again) {
            woke = now;
            pool.wakeLeft();
        }
        std.Thread.yield() catch {};
    }
}

/// Spins a pool call's waiter makes while the call is `finishing`
/// before it yields its thread (`poolCall`).
const finishing_spins = 64;

/// How a waiter that stops waiting for a pool call stops the call: its
/// thread, to wake the system call it blocks in (`rt.wakeThread`), and
/// the cancel flag that thread's task state points to, which the call's
/// retry loop sees (`rt.checkStop`). Each pool thread has one, cleared
/// as it starts each call, and listed in `Pool.wakers` while it runs.
pub const Waker = struct {
    thread: usize = 0,
    control: rt.Control = .{},
    prev: ?*Waker = null,
    next: ?*Waker = null,
};

threadlocal var waker_var: Waker = .{};
inline fn waker() *Waker {
    return split.local(&waker_var, "sched.waker");
}

fn poolCall(comptime f: anytype, args: anytype, comptime stoppable: bool, back: ?*@TypeOf(args)) PoolResult(@typeInfo(@TypeOf(f)).@"fn".return_type.?) {
    const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    const Args = @TypeOf(args);
    const fiber = current().?;
    const C = struct {
        call: Call = .{ .run = run },
        args: Args,
        result: R = undefined,
        /// `pending` until the call returns, then `finishing` while its
        /// thread wakes the waiter, then `done`; or `abandoned`, once
        /// the waiter gave up, when the thread frees it all.
        state: std.atomic.Value(u8) = .init(pending),
        fiber: *Fiber,
        epoch: std.atomic.Value(u32) = .init(0),
        /// The waker of the pool thread running the call, null before
        /// one starts it; and whether a waiter that gave up has used it,
        /// before which the thread does not leave the call.
        waker: std.atomic.Value(?*Waker) = .init(null),
        left: std.atomic.Value(bool) = .init(false),
        /// Whether the waiter that gave up took the arguments back, as
        /// it does when no thread had started the call; published by
        /// `left`.
        taken: bool = false,

        const pending = 0;
        const finishing = 1;
        const done = 2;
        const abandoned = 3;
        const Self = @This();

        fn run(c: *Call) void {
            const self: *Self = @fieldParentPtr("call", c);
            waker().control.canceled.store(false, .seq_cst);
            if (stoppable) {
                // The waker is published before the state is read, and a
                // waiter that gives up reads it after it marks the state:
                // so either it cancels and wakes this thread, or the call
                // does not run.
                self.waker.store(waker(), .seq_cst);
                if (self.state.load(.seq_cst) == abandoned) {
                    self.waitLeft();
                    if (!self.taken) {
                        freeArgs(&self.args);
                        dropOwned(&self.args);
                    }
                    _ = pool.finishing.fetchAdd(1, .seq_cst);
                    self.free();
                    return;
                }
            }
            self.result = @call(.auto, f, self.args);
            if (stoppable) freeArgs(&self.args);
            // Counted on its way back before the fiber can call again
            // (`Pool.finishing`).
            _ = pool.finishing.fetchAdd(1, .seq_cst);
            if (self.state.cmpxchgStrong(pending, finishing, .seq_cst, .seq_cst) != null) {
                // The waiter gave up: no one takes the result.
                rt.dropElement(R, &self.result);
                self.free();
                return;
            }
            _ = interrupt(self.fiber, self.epoch.load(.seq_cst), false);
            self.state.store(done, .seq_cst);
        }

        /// Free a call its waiter gave up on, once the waiter has woken
        /// this thread: until then the thread stays, so the signal finds
        /// it.
        fn free(self: *Self) void {
            self.waitLeft();
            std.heap.smp_allocator.destroy(self);
            _ = pool.left_calls.fetchSub(1, .seq_cst);
        }

        /// Wait until the waiter that gave up is done with the call.
        fn waitLeft(self: *Self) void {
            var spins: u32 = 0;
            while (!self.left.load(.acquire)) {
                spins += 1;
                if (spins < finishing_spins) std.atomic.spinLoopHint() else std.Thread.yield() catch {};
            }
        }
    };
    const c = std.heap.smp_allocator.create(C) catch rt.oom();
    c.* = .{ .args = args, .fiber = fiber };
    if (stoppable) ownArgs(&c.args);
    if (stoppable) if (stopReason(fiber)) |why| {
        freeArgs(&c.args);
        giveBack(&c.args, back);
        std.heap.smp_allocator.destroy(c);
        return stopped(R, why);
    };
    c.epoch.store(beginWait(stoppable), .seq_cst);
    pool.submit(&c.call);
    const deadline = if (stoppable) fiber.state.deadline else null;
    var spins: u32 = 0;
    while (true) {
        switch (c.state.load(.seq_cst)) {
            C.done => break,
            // The pool's thread has woken this one and has a store left.
            // On another core that takes nanoseconds; on this core (a
            // program pinned to one) the wake may have preempted it, so
            // after a few spins this thread gives the core up.
            C.finishing => {
                spins += 1;
                if (spins < finishing_spins) std.atomic.spinLoopHint() else std.Thread.yield() catch {};
                continue;
            },
            else => {},
        }
        if (stoppable) if (stopReason(fiber)) |why| {
            if (c.state.cmpxchgStrong(C.pending, C.abandoned, .seq_cst, .seq_cst) == null) {
                // Cancel the call and wake the system call it may block
                // in, so it stops (`rt.checkStop`); then the call is its
                // thread's to free.
                // No waker means no thread will start it: a thread
                // publishes its waker before it looks at the state, which
                // this one has marked. So the arguments come back now,
                // and a descriptor among them closes at once, not when a
                // thread is free.
                _ = pool.left_calls.fetchAdd(1, .seq_cst);
                if (c.waker.load(.seq_cst)) |w| {
                    w.control.canceled.store(true, .seq_cst);
                    rt.wakeThread(w.thread);
                } else {
                    freeArgs(&c.args);
                    giveBack(&c.args, back);
                    c.taken = true;
                }
                c.left.store(true, .release);
                return stopped(R, why);
            }
            continue;
        };
        commitWait(c.epoch.load(.monotonic), deadline);
        if (c.state.load(.seq_cst) != C.pending) continue;
        c.epoch.store(beginWait(stoppable), .seq_cst);
    }
    const r = c.result;
    std.heap.smp_allocator.destroy(c);
    return .{ .done = r };
}

/// Why the fiber `f` stops waiting, if it does: its task is canceled, or
/// its deadline has passed.
fn stopReason(f: *Fiber) ?PoolResultTag {
    if (isCanceled(f)) return .canceled;
    if (f.state.deadline) |d| if (nowNs() >= d) return .timeout;
    return null;
}

const PoolResultTag = enum { canceled, timeout };

fn stopped(comptime R: type, why: PoolResultTag) PoolResult(R) {
    return switch (why) {
        .canceled => .canceled,
        .timeout => .timeout,
    };
}

/// Copy each `[]const u8` among `args` into memory of its own, for a call
/// its waiter may leave (`blockingStop`); and reject, as the program
/// compiles, an argument that is not `leavable`.
fn ownArgs(args: anytype) void {
    const info = @typeInfo(@TypeOf(args.*)).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs, 0..) |name, T, a, i| {
        if (a.@"comptime") continue;
        comptime if (!isBytes(T) and !leavable(T)) @compileError(std.fmt.comptimePrint(
            "rig.blockingStop: argument {d} ({s}) holds a pointer, and a canceled waiter goes on while the call may still use it; pass bytes as a []const u8, which is copied, and move what the call writes into in as an rt.String or rt.net.Fd it owns",
            .{ i, @typeName(T) },
        ));
        if (comptime isBytes(T)) {
            const s = @field(args.*, name);
            @field(args.*, name) = std.heap.smp_allocator.dupe(u8, s) catch rt.oom();
        }
    }
}

/// Free the copies `ownArgs` made.
fn freeArgs(args: anytype) void {
    const info = @typeInfo(@TypeOf(args.*)).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, a| {
        if (comptime isBytes(T) and !a.@"comptime") std.heap.smp_allocator.free(@field(args.*, name));
    }
}

/// Give what a call that never runs would have owned back into `back`,
/// or drop it when `back` is null: every argument but a `[]const u8`,
/// which `freeArgs` frees. An argument known as the program compiles is
/// no one's, and needs nothing.
pub fn giveBack(args: anytype, back: ?*@TypeOf(args.*)) void {
    const to = back orelse return dropOwned(args);
    const info = @typeInfo(@TypeOf(args.*)).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, a| {
        if (comptime !isBytes(T) and !a.@"comptime") @field(to.*, name) = @field(args.*, name);
    }
}

fn dropOwned(args: anytype) void {
    const info = @typeInfo(@TypeOf(args.*)).@"struct";
    inline for (info.field_names, info.field_types, info.field_attrs) |name, T, a| {
        if (comptime !isBytes(T) and !a.@"comptime") rt.dropElement(T, &@field(args.*, name));
    }
}

fn isBytes(comptime T: type) bool {
    return T == []const u8;
}

/// Whether a value of `T` may stay with a call its waiter left: it holds
/// no pointer, at any depth, but in what the call owns (`rt.String`,
/// `rt.net.Fd`).
fn leavable(comptime T: type) bool {
    if (T == rt.String or T == rt.net.Fd) return true;
    return switch (@typeInfo(T)) {
        .pointer => false,
        .optional => |o| leavable(o.child),
        .error_union => |e| leavable(e.payload),
        .array => |a| leavable(a.child),
        .vector => |v| leavable(v.child),
        inline .@"struct", .@"union" => |u| for (u.field_types) |F| {
            if (!leavable(F)) break false;
        } else true,
        else => true,
    };
}

/// Stop running until another fiber wakes this one (`wake`). `after`
/// runs on the worker once this fiber has switched away: it records the
/// fiber where the waker will find it, or queues it again when what it
/// waits for has already happened.
pub const park = if (preempt) parkApart else parkIn;

noinline fn parkApart(after: After) void {
    parkIn(after);
}

fn parkIn(after: After) void {
    stopIn(after);
}

const stop = if (preempt) stopApart else stopIn;

/// `stop` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn stopApart(after: After) void {
    return stopIn(after);
}

fn stopIn(after: After) void {
    const w = me().?;
    const f = w.current.?;
    // A fiber that stops goes back to its worker, so whoever handed it
    // over waits for its end the usual way (`Header.wait`).
    f.handoff = null;
    w.after = after;
    checkOffOwnStack(w);
    switchTo(&f.sp, w.sp);
    checkHome(f);
}

/// In a safe build, a pinned fiber that resumes on a worker other than
/// its home panics: the counts it shares with its home's fibers are not
/// atomic (`pinHere`). A load and a branch per switch.
inline fn checkHome(f: *Fiber) void {
    if (!std.debug.runtime_safety) return;
    const home = f.home orelse return;
    if (me() != home) home_lost.*(f);
}

/// What `checkHome` does when a fiber resumes away from home; a test sets
/// it to note so instead.
var home_lost_var: *const fn (*Fiber) void = homeLost;
const home_lost = split.cell(&home_lost_var, "sched.home_lost");

fn homeLost(_: *Fiber) void {
    @branchHint(.cold);
    @panic("rig: a pinned task resumed on a worker other than its own");
}

/// Run fibers until `main`'s ends: `run(arg)` as the first fiber, on the
/// stack whose top is `top`, the one `rt.onOwnStack` mapped. `guard` is
/// that stack's guard, for the overflow handler (`rt.TaskState`). The
/// other workers start here and stop when `main` ends; `RIG_WORKERS`
/// sets how many there are, one per core by default.
pub fn runMain(arg: *anyopaque, run: *const fn (*anyopaque) callconv(.c) void, top: usize, guard: rt.StackGuard) void {
    const Main = struct {
        fiber: Fiber,
        arg: *anyopaque,
        run: *const fn (*anyopaque) callconv(.c) void,
        ended: std.atomic.Value(bool) = .init(false),

        fn start(f: *Fiber) void {
            const m: *@This() = @fieldParentPtr("fiber", f);
            m.run(m.arg);
        }

        fn end(f: *Fiber) void {
            const m: *@This() = @fieldParentPtr("fiber", f);
            m.ended.store(true, .seq_cst);
            stopping.store(true, .seq_cst);
            // A raise under way finishes first, and one after this makes
            // no worker: every worker there will be is woken.
            grow_lock.lock();
            const ws = workersNow();
            grow_lock.unlock();
            for (ws) |*w| wakeWorker(w);
        }
    };
    // Worker 0 runs `main` alone until the workers start (`startWorkers`):
    // as `main` starts, in a program built to start them early
    // (`startAhead`); else as it makes its first task.
    const cap = @max(max_workers, workers_override.* orelse 0);
    // Each worker is written as it starts (`initWorker`), so the pages of
    // those a program never starts are never touched: taken raw, as a
    // safe build's `alloc` would fill the whole array with `undefined`.
    all_workers.* = rawWorkers(cap);
    initWorker(0);
    workers_len.store(1, .release);
    const first = &all_workers.*[0];
    first.poller.open();
    openDense();
    started.* = false;
    started_ahead.* = false;
    if (preempt) findCode();
    stopping.store(false, .seq_cst);
    var m: Main = .{ .fiber = .{ .run = Main.start, .done = Main.end }, .arg = arg, .run = run };
    m.fiber.state.stack_guard = guard;
    m.fiber.sp = initialFrame(&m.fiber, top);
    me_slot().* = first;
    if (builtin.os.tag == .linux) first.tid.store(std.os.linux.gettid(), .seq_cst);
    placed_for.store(0, .seq_cst);
    if (preempt) preOf(first).tid = rt.threadId();
    if (deterministic.*) wake(&m.fiber) else _ = first.ring.push(&m.fiber);
    loop(first);
    waitStarting();
    // `stopping` is set, so past a raise under way the workers are final.
    grow_lock.lock();
    const ws = workersNow();
    grow_lock.unlock();
    stopMonitor();
    while (kicking.load(.seq_cst) != 0) std.atomic.spinLoopHint();
    pool.stop();
    printStats();
    // A worker never started, as the program ended, has no thread.
    for (ws[1..]) |*w| if (w.thread) |t| t.join();
    timers.clear();
    for (ws) |*w| {
        freeStacks(w);
        freeBlocks(w);
        w.timers.clear();
        w.poller.close();
    }
    stdout_poller.* = null;
    freeSpare();
    freeWorkers(all_workers.*);
    workers_len.store(0, .release);
    all_workers.* = &.{};
    me_slot().* = null;
    // Workers stopped asleep are still listed; the next run, in a test,
    // starts with none.
    sleepers.* = .{};
    workers_asked.* = null;
    searching.store(0, .seq_cst);
    waiting.store(0, .monotonic);
    watcher.store(null, .seq_cst);
    ready.clearAndFree(std.heap.smp_allocator);
    registered.* = null;
}

/// Where the last signals `w` declined found its fiber, as addresses in
/// the executable's file (less the slide the loader gave it on macOS),
/// so `atos` or `addr2line` names their functions.
fn printDeclined(w: *Worker, i: usize) void {
    const pre = preOf(w);
    const n = @min(pre.declined_n, pre.declined_at.len);
    if (n == 0) return;
    const slide: usize = if (macho) @bitCast(_dyld_get_image_vmaddr_slide(0)) else 0;
    var buf: [1024]u8 = undefined;
    var len = (std.fmt.bufPrint(&buf, "rig: worker {d}: declined at", .{i}) catch return).len;
    const exe: usize = if (macho) @intFromPtr(_dyld_get_image_header(0)) else 0;
    for (pre.declined_at[0..n]) |pc| {
        // On macOS a library's code, the system's above all, is named by
        // its file.
        if (macho) {
            var info: std.c.dl_info = undefined;
            if (std.c.dladdr(@ptrFromInt(pc), &info) != 0 and @intFromPtr(info.fbase) != exe) {
                const file = std.mem.span(info.fname);
                len += (std.fmt.bufPrint(buf[len .. buf.len - 1], " {s}", .{std.fs.path.basename(file)}) catch return).len;
                continue;
            }
        }
        len += (std.fmt.bufPrint(buf[len .. buf.len - 1], " 0x{x}", .{pc -% slide}) catch return).len;
    }
    buf[len] = '\n';
    _ = std.posix.system.write(2, &buf, len + 1);
}

extern "c" fn _dyld_get_image_vmaddr_slide(image_index: u32) isize;

/// With `RIG_SCHED_STATS=1` set, print what each worker did to stderr,
/// as `main` ends: so a test can check where work ran without timing it.
fn printStats() void {
    const p = rt.process.* orelse return;
    const v = p.environ.getPosix("RIG_SCHED_STATS") orelse return;
    if (!std.mem.eql(u8, v, "1")) return;
    var buf: [384]u8 = undefined;
    if (preempt) if (std.fmt.bufPrint(&buf, "rig: monitor: looked {d} times\n", .{monitor_looks.load(.monotonic)})) |line| {
        _ = std.posix.system.write(2, line.ptr, line.len);
    } else |_| {};
    for (workersNow(), 0..) |*w, i| {
        if (preempt) printDeclined(w, i);
        const line = (if (preempt)
            std.fmt.bufPrint(&buf, "rig: worker {d}: ran {d}, pinned {d}, stole {d}, slept {d}, inlined {d}, preempted {d}, signaled {d} ({d} outside the program's code, {d} under a lock, {d} without room, {d} at an unaligned stack pointer), deepest stop {d} of {d} bytes\n", .{ i, w.ran, w.ran_pinned, w.stole, w.slept.raw, w.inlined, preOf(w).preempts, preOf(w).signals.raw, preOf(w).outside, preOf(w).held_off, preOf(w).cramped, preOf(w).unaligned, preOf(w).deepest, preempt_room })
        else
            std.fmt.bufPrint(&buf, "rig: worker {d}: ran {d}, pinned {d}, stole {d}, slept {d}, inlined {d}\n", .{ i, w.ran, w.ran_pinned, w.stole, w.slept.raw, w.inlined })) catch continue;
        _ = std.posix.system.write(2, line.ptr, line.len);
    }
}

/// Test only: run `run` as `main`, on a stack of its own, with `n`
/// workers.
pub fn runForTest(run: *const fn (*anyopaque) callconv(.c) void, n: usize) void {
    workers_override.* = n;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, run, s.top(), .{});
}

/// The most workers a program runs.
const max_workers = 64;
var all_workers_var: []Worker = &.{};
const all_workers = split.cell(&all_workers_var, "sched.all_workers");
var started_var = false;
const started = split.cell(&started_var, "sched.started");

/// Room for `n` workers, untouched: no `undefined` fill, which a safe
/// build's `alloc` writes over every page.
fn rawWorkers(n: usize) []Worker {
    const bytes = std.math.mul(usize, n, @sizeOf(Worker)) catch rt.oom();
    const p = std.heap.smp_allocator.rawAlloc(bytes, .of(Worker), @returnAddress()) orelse rt.oom();
    return @as([*]Worker, @ptrCast(@alignCast(p)))[0..n];
}

/// Give back what `rawWorkers` took, untouched past the workers that ran.
fn freeWorkers(all: []Worker) void {
    std.heap.smp_allocator.rawFree(std.mem.sliceAsBytes(all), .of(Worker), @returnAddress());
}

/// Write the `i`th worker's fields, before it is published or starts.
/// A worker given a thread of its own, every one but worker 0, is
/// `waiting` until that thread runs, as if in its poller, so `os.exit`
/// can claim it before it starts (`workerMain`); one whose thread is
/// never started stays so. Worker 0 is `main`'s thread, running from the
/// start, which never passes `workerMain`: marked so, it would read as
/// claimable while it runs fibers, and be counted stopped while it ran.
fn initWorker(i: usize) void {
    all_workers.*[i] = .{ .rng = @intCast(i * 2654435761 % 4294967291 + 1) };
    if (tears_down and i != 0) all_workers.*[i].poller.parked.raw = .waiting;
}

/// Start the other workers, when `main` makes its first task: by then
/// the runtime has the program's environment, for `RIG_WORKERS`, and a
/// program that makes none starts none. `main` starts worker 1 alone,
/// which maps the other workers' first stacks and then starts them and
/// the monitor (`startRest`), so `main` waits on one thread's start, not
/// nine, and the stacks are mapped before the work spreads: macOS
/// serializes every mapping on the process's one map of its memory, and
/// made as ten threads start and run, each took about 160 µs, not 7
/// (docs/history/records/2026-11/concurrency-startup).
fn startWorkers() void {
    started.* = true;
    // The monitor starts with the workers, now or on worker 1 (`startRest`),
    // and the Tables reserved from now are kept on its thread.
    if (preempt and !deterministic.*) rt.fast_alloc.startKeeper();
    const n = if (deterministic.*) 1 else @min(workerCount(), all_workers.*.len);
    const ws = all_workers.*[0..n];
    for (1..n) |i| initWorker(i);
    for (ws[1..]) |*w| w.poller.open();
    if (comptime zva_target) zva_64.* = zvaIs64();
    workers_len.store(n, .release);
    if (n == 1) {
        if (preempt and !deterministic.*) startMonitor();
        return;
    }
    placeWorkers(n);
    starting.store(1, .monotonic);
    ws[1].thread = std.Thread.spawn(.{}, workerMain, .{ &ws[1], n }) catch rt.oom();
}

/// Worker 1, before it looks for work: give workers 1 to `n - 1` their
/// first stacks, mapped and untouched, so they hold address space and no
/// memory, then start workers 2 to `n - 1` and the monitor, and tell
/// `main` it is done (`waitStarting`). A worker's fields are written
/// before its thread starts, and no other thread takes its stacks.
/// Worker 0's are left to `main`, which maps them as it needs them: a
/// mapping here would put `posix.mmap` on every task's path to its
/// first spawn, and only `main` may write its stacks.
///
/// Once the program is ending (`programEnding`) it maps and starts no
/// more, and no monitor: `main`'s end then waits on no thread start. An
/// `os.exit` that tears down claims every worker whose thread has not
/// yet run (`initWorker`), started or not, so its wait (`exitStopWait`)
/// is for the workers that run, not for threads still to start.
fn startRest(n: usize) void {
    defer {
        starting.store(0, .release);
        rt.io().futexWake(u32, &starting.raw, 1);
    }
    if (builtin.is_test and hold_start_for_test) while (!stopping.load(.seq_cst)) std.atomic.spinLoopHint();
    const ws = all_workers.*[0..n];
    for (ws[1..]) |*v| {
        if (programEnding()) break;
        mapFirstStacks(v);
    }
    for (ws[2..]) |*v| {
        if (programEnding()) break;
        v.thread = std.Thread.spawn(.{}, workerMain, .{ v, 0 }) catch rt.oom();
        if (builtin.is_test) test_started += 1;
    }
    if (programEnding()) {
        rt.fast_alloc.stopKeeper();
        return;
    }
    // A deterministic run starts no worker 1.
    if (preempt) startMonitor();
}

/// Whether the program is ending: `main` has returned, or `os.exit`
/// tears down.
fn programEnding() bool {
    return stopping.load(.seq_cst) or (tears_down and exit_state.phase.load(.seq_cst) != .idle);
}

/// Test only: worker 1 waits for `main` to end before it starts the
/// rest, and counts the workers it starts.
var hold_start_for_test = false;
var test_started: u32 = 0;

/// Whether worker 1 is still starting the others and the monitor
/// (`startRest`): set as `main` starts it, cleared once it has.
var starting_var: std.atomic.Value(u32) = .init(0);
const starting = split.cell(&starting_var, "sched.starting");

/// Start the workers as `main` starts, in a program built to
/// (`rt.start_early`): called by `rt.start`, the first thing `main` does,
/// once the environment says how many (`RIG_WORKERS`) and whether the run
/// is deterministic, which starts none. Their threads start beside
/// `main`, off its path but for one thread's start (`startRest`), and
/// sleep until its first task: that task then spreads to workers that
/// run, not to threads still starting while it waits. Each takes its
/// heap's first segment as it starts (`workerMain`), so that page's first
/// fault, 2 MiB zeroed where the system gives huge pages, lands before
/// the work and not on its way. Never inlined into the program's own
/// code (`mustNotBeInCode`).
pub noinline fn startAhead() void {
    if (started.* or deterministic.*) return;
    started_ahead.* = true;
    startWorkers();
}

/// The workers were started ahead of the program's first task
/// (`startAhead`): each takes its heap's first segment as it starts.
/// Written before their threads start, which order it before their reads.
var started_ahead_var = false;
const started_ahead = split.cell(&started_ahead_var, "sched.started_ahead");

/// Wait until worker 1 has started the others and the monitor, as
/// `main` ends, so it stops a monitor that has started and joins threads
/// that have.
fn waitStarting() void {
    while (starting.load(.acquire) != 0) rt.io().futexWait(u32, &starting.raw, 1) catch {};
}

/// How many workers the program asked for (`task.set_worker_count`), in place of
/// `RIG_WORKERS` or one per core.
var workers_asked_var: ?usize = null;
const workers_asked = split.cell(&workers_asked_var, "sched.workers_asked");

/// `task.set_worker_count(n)`: run tasks on `n` workers, at most `max_workers`,
/// from when they start, as the program makes its first task, or from
/// now if they have started and `n` is no fewer than run; whether it took
/// effect. It starts no worker: a program that names it starts them at
/// its first task, since it may set the number again before then, and
/// may make no task at all. A deterministic run keeps to one thread.
/// Never inlined into the program's own code (`mustNotBeInCode`, through
/// `onWorkerStack`).
pub noinline fn askWorkers(n: usize) bool {
    const want = @max(1, @min(n, max_workers));
    if (!started.*) {
        workers_asked.* = want;
        return true;
    }
    if (deterministic.*) return false;
    return onWorkerStack(growWorkers, .{want});
}

/// Held across a raise, and as a program's end reads the final workers,
/// so a raise finishes before the end looks, or makes no worker after it.
var grow_lock_var: SpinLock = .{};
const grow_lock = split.cell(&grow_lock_var, "sched.grow_lock");

/// Run `n` workers, if that is no fewer than run and the program is not
/// ending; whether it now runs `n`. The new workers' pollers open before
/// the length is published, for the walks that touch every published
/// poller (`kickForInterrupt`, `wakeWorker`); their threads start after
/// it, so each finds itself among the workers.
fn growWorkers(n: usize) bool {
    grow_lock.lock();
    defer grow_lock.unlock();
    const have = workers_len.load(.monotonic);
    if (n <= have) return n == have;
    if (stopping.load(.seq_cst) or (tears_down and exit_state.phase.load(.seq_cst) != .idle)) return false;
    const fresh = all_workers.*[have..n];
    for (have..n) |i| initWorker(i);
    for (fresh) |*w| w.poller.open();
    workers_len.store(n, .release);
    placeWorkers(n);
    for (fresh) |*w| w.thread = std.Thread.spawn(.{}, workerMain, .{ w, 0 }) catch rt.oom();
    return true;
}

/// How many workers the workers' threads are placed for (`placeWorkers`),
/// 0 before they are.
var placed_for_var: std.atomic.Value(usize) = .init(0);
const placed_for = split.cell(&placed_for_var, "sched.placed_for");

/// On Linux, run every worker's thread on the CPUs `n` workers take
/// (`rt.Placement.cpusFor`): one thread of each fast core while they are
/// no more than the fast cores, else one of each core while no more than
/// the cores, so two workers never share a core's two threads, where the
/// kernel, placing threads as they wake, at times leaves two on one core
/// for a whole run, both slowed. Each may run on any CPU of
/// the set, never one alone, so the kernel still moves a worker off a CPU
/// another program keeps busy. Past the cores, the whole mask, as before.
/// As the workers start (`startWorkers`) and each time their number rises
/// (`growWorkers`); a worker not yet running places itself
/// (`placeSelf`). The set holds a thread of every core, so a program that
/// runs on them all keeps them all: only which thread of each changes.
fn placeWorkers(n: usize) void {
    if (builtin.os.tag != .linux or deterministic.* or n < 2) return;
    const p = rt.workerPlacement() orelse return;
    placed_for.store(n, .seq_cst);
    const set = p.cpusFor(n);
    for (workersNow()) |*w| {
        const tid = w.tid.load(.seq_cst);
        if (tid != 0) rt.runThreadOn(tid, set);
    }
}

/// A worker's thread as it starts: on the CPUs its workers are placed
/// for, again if their number changed meanwhile. It publishes its id
/// before it reads the number and the placer stores the number before it
/// reads the ids, so one of them places it on the latest.
fn placeSelf(w: *Worker) void {
    if (builtin.os.tag != .linux) return;
    w.tid.store(std.os.linux.gettid(), .seq_cst);
    var n = placed_for.load(.seq_cst);
    while (n != 0) {
        const p = rt.workerPlacement() orelse return;
        rt.runThreadOn(0, p.cpusFor(n));
        const now = placed_for.load(.seq_cst);
        if (now == n) return;
        n = now;
    }
}

/// How many workers run tasks, or will once the program makes its first
/// task, without starting them (`startWorkers`): one in a deterministic
/// run.
pub fn workerTotal() usize {
    if (started.*) return workersNow().len;
    if (deterministic.*) return 1;
    return @min(workerCount(), all_workers.*.len);
}

/// How many workers run tasks, starting them first if they have not.
pub fn workersRunning() usize {
    if (!started.*) startWorkers();
    return workersNow().len;
}

fn workerCount() usize {
    if (workers_override.*) |n| return n;
    if (workers_asked.*) |n| return n;
    if (rt.process.*) |p| if (p.environ.getPosix("RIG_WORKERS")) |v| {
        const n = std.fmt.parseInt(usize, v, 10) catch 0;
        if (n > 0) return n;
    };
    return @max(1, std.Thread.getCpuCount() catch 1);
}

/// A worker's thread; worker 1's starts the rest of `n` first, and
/// every other worker's has `n` 0.
fn workerMain(w: *Worker, n: usize) void {
    defer rt.fast_alloc.threadExit();
    const alt = rt.AltStack.attachOrStop();
    defer alt.detach();
    me_slot().* = w;
    if (preempt) preOf(w).tid = rt.threadId();
    defer leavePreempt(w);
    placeSelf(w);
    // Claimed by `os.exit` before it ran (`initWorker`): it stops, as one
    // claimed in its poller does, having touched nothing of the program's.
    // Worker 1 first runs `startRest`, which, the program ending, maps and
    // starts nothing and clears `starting`.
    const claimed = tears_down and w.poller.parked.swap(.awake, .seq_cst) == .claimed;
    if (n > 0) startRest(n);
    if (claimed) stopForExit(w, true);
    if (started_ahead.*) takeFirstSegment();
    loop(w);
}

/// A worker started ahead of the work takes its heap's first segment
/// now, by a record it takes and gives back: the segment's first page is
/// written here, its fault taken while the worker has nothing to do,
/// where it would otherwise fall on the first task it runs. The segment
/// keeps small pages for its first 2 MiB (`fast_alloc.startSmall`), so
/// a worker that never runs a task holds a few of them, not a huge
/// page. A leak-checked build's records are not the heap's, and take
/// none.
fn takeFirstSegment() void {
    if (!own_records) return;
    rt.fast_alloc.startSmall();
    const p = rt.fast_alloc.allocRecord(256, .of(u64)) orelse rt.oom();
    rt.fast_alloc.freeRecord(p, 256, .of(u64));
}

/// A worker's life: run what is ready, look for more, sleep when there
/// is none, until `main` ends.
fn loop(w: *Worker) void {
    while (!stopping.load(.acquire)) {
        if (tears_down and exit_state.phase.load(.acquire) != .idle) stopForExit(w, false);
        if (deterministic.*) {
            const f = next(w) orelse {
                advanceClock();
                continue;
            };
            runFiber(w, f);
            continue;
        }
        const f = next(w) orelse {
            if (w.searching) {
                searchedPoint();
                w.searching = false;
                // The last searcher: a task made meanwhile, whose maker
                // saw it searching and woke no one, sends it back to look
                // (`wakeForMade`).
                if (searching.fetchSub(1, .seq_cst) == 1 and takeMadeOwed()) {
                    _ = searching.fetchAdd(1, .seq_cst);
                    w.searching = true;
                    continue;
                }
            }
            if (spare.count.load(.monotonic) > spareKept()) trimSpare();
            if (dense_spare.count.load(.monotonic) > spareKept()) trimDense();
            sleep(w);
            continue;
        };
        // Work found: stop searching, and if this worker was the last
        // searching and more work waits, wake another to look for it.
        if (w.searching) {
            w.searching = false;
            if (searching.fetchSub(1, .seq_cst) == 1 and workPending(w)) notify();
        }
        if (w.watch_owed) payWatch(w);
        runFiber(w, f);
    }
}

fn runFiber(w: *Worker, f: *Fiber) void {
    @atomicStore(u64, &w.ran, w.ran + 1, .monotonic);
    noteStarted(w, f);
    if (preempt) preOf(w).runs.store(preOf(w).runs.raw +% 1, .monotonic);
    if (f.home != null) w.ran_pinned += 1;
    prepare(w, f);
    spread(w);
    w.current = f;
    const timed = keeps_short and w.poller.count.load(.monotonic) != 0;
    var began: i64 = 0;
    if (timed) {
        began = @intCast(nowNs());
        w.short.run_since.store(began, .monotonic);
    }
    switchTo(&w.sp, f.sp);
    // The fiber that switched away: `f`, or one `f` handed this worker.
    const gone = w.current.?;
    w.current = null;
    if (timed) {
        w.short.run_since.store(0, .monotonic);
        const g = w.short.long_share.raw;
        const x: u32 = if (@as(i64, @intCast(nowNs())) - began >= long_run) 65536 else 0;
        w.short.long_share.store(if (x > g) g + (x - g) / 32 else g - (g - x) / 32, .monotonic);
    }
    if (w.after) |a| {
        w.after = null;
        a.run(gone, a.ctx);
    } else if (gone.finished) {
        endStack(w, gone);
        if (gone.done) |d| d(gone);
    }
}

/// As `w` switches to a fiber, at its loop or by a handoff: when other
/// work still waits in its "run next" slots or its ring while a worker
/// sleeps and none looks for work, wake one for it (`notify`). A fiber
/// woken into a slot, or a fork made there, wakes no worker (`wakeIn`),
/// a task made wakes one only while none looks (`wakeForMade`), and a fiber that
/// makes several tasks and waits for the first, or for anything, leaves
/// the others there as its worker runs on: the woken worker takes them
/// (`stealNext`). A build preempted by signal has no yield check that
/// would hand them on, and without this they waited for the monitor's
/// stop, about 1 ms. A switch with nothing else waiting costs two loads.
/// On the Mac a ring that holds only a batch its worker keeps wakes no
/// one until `help_after` (`keeps_short`), and an empty one ends the
/// keep.
///
/// A fiber in a slot that took it as the worker ran none also sets
/// `waiting`, if it is clear (`Worker.quiet_fill`). Such a fill, from a
/// batch, a task's end, or a wait's end (`wakeIn`), tells no one, and the
/// worker may now run another fiber: when a searcher keeps `notify` from
/// waking anyone, and then finds nothing and sleeps, no sleeper looks in
/// a slot (`hasWork`), so without the flag the fiber waited for the
/// running one to stop, however long it recursed. A slot a running fiber
/// filled set the flag then, and `takeWaiting` keeps it set while the slot
/// holds a fiber, so only a quiet fill pays for this load. The slot's
/// fill and this load are sequentially consistent, as a maker's are
/// (`wakeIn`): a sleeper or check that clears the flag after this load
/// reads the slot after its swap, so it sees the fiber and sets the flag
/// again (`takeWaiting`), or clears it before this load, which sets it.
/// Either way the running fiber's next check, loop or recursive, sees it
/// and hands the fiber on (`claimWaiting`).
inline fn spread(w: *Worker) void {
    const held = nextHeld(w, .monotonic);
    if (!held and w.ring.isEmpty()) {
        if (keeps_short and w.short.held_since.raw != 0) w.short.held_since.store(0, .monotonic);
        return;
    }
    if (held and w.quiet_fill) {
        w.quiet_fill = false;
        if (waiting.load(.seq_cst) == 0) waiting.store(1, .monotonic);
    }
    if (!held and keepsBatch(w)) return;
    if (wakeOne() and builtin.is_test) _ = test_spreads.fetchAdd(1, .monotonic);
}

/// Test only: how many switches found other work waiting and woke a
/// worker for it (`spread`), counting only wakes that woke one. Never
/// compiled outside a test, so never in a split build, and a plain
/// variable rather than a cell.
var test_spreads: std.atomic.Value(u32) = .init(0);

/// The fiber `f` has switched away for good: its stack, unless a panic
/// left it elsewhere (`abandon`), goes back to `w`.
fn endStack(w: *Worker, f: *Fiber) void {
    const s = f.stack orelse return;
    f.stack = null;
    releaseStack(w, s);
}

/// Give a fiber that has not run yet its stack, from this worker, which
/// keeps it for the next when the fiber ends.
fn prepare(w: *Worker, f: *Fiber) void {
    if (f.sp != 0) return;
    const s = (if (f.dense) takeDense(w) else null) orelse takeStackOn(w);
    f.stack = s;
    f.state.stack_guard = .at(s.base, s.guard, s.len);
    f.sp = initialFrame(f, s.top());
}

/// The next fiber to run: the global queue's (first, one turn in 61, so
/// it is never starved), this worker's "run next" fiber, its pinned
/// fibers' and its ring's, the global queue's, or one stolen.
fn next(w: *Worker) ?*Fiber {
    // Deterministic: any ready fiber, as the seed picks, once the timers
    // the clock has reached have woken theirs.
    if (deterministic.*) {
        deliverInterrupt();
        fireDue();
        if (ready.items.len == 0) return null;
        return ready.swapRemove(random(ready.items.len));
    }
    w.tick +%= 1;
    if (w.tick % 61 == 0) {
        service(w);
        if (global.pop()) |f| return f;
    }
    // The newest first; the next made takes the slot it leaves.
    var k: u8 = if (nextHeld(w, .monotonic)) 0 else run_next_slots;
    while (k < run_next_slots) : (k += 1) {
        const i = (w.lifo_head.raw +% run_next_slots -% k) % run_next_slots;
        const slot = &w.lifo[i];
        if (slot.load(.monotonic) == null) continue;
        const f = slot.swap(null, .seq_cst) orelse continue;
        w.lifo_head.store((i +% run_next_slots -% 1) % run_next_slots, .monotonic);
        if (w.lifo_streak < lifo_limit) {
            w.lifo_streak += 1;
            return f;
        }
        // Run a fiber from the ring first, and leave this one to be
        // stolen meanwhile.
        if (f.home != null) w.pinned.push(f) else _ = w.ring.push(f);
        break;
    }
    w.lifo_streak = 0;
    // Pinned fibers and the ring take turns first, so neither keeps the
    // other waiting.
    if (w.tick & 1 == 0) if (w.pinned.pop()) |f| return f;
    if (w.ring.pop()) |f| return f;
    if (w.pinned.pop()) |f| return f;
    if (global.pop()) |f| return f;
    return search(w);
}

/// Steal half of another worker's ring, starting from a random one. At
/// most half the workers search at once; a worker that finds work, and
/// was the last searching, wakes another to look for more while more
/// waits (`workPending`).
fn search(w: *Worker) ?*Fiber {
    const ws = workersNow();
    if (ws.len < 2) return null;
    // A worker woken to look for work is counted as searching already.
    if (!w.searching) {
        if (2 * searching.load(.acquire) >= ws.len) return null;
        _ = searching.fetchAdd(1, .seq_cst);
        w.searching = true;
    }
    w.rng ^= w.rng << 13;
    w.rng ^= w.rng >> 17;
    w.rng ^= w.rng << 5;
    const start = w.rng % ws.len;
    for (0..ws.len) |k| {
        const v = &ws[(start + k) % ws.len];
        if (v == w) continue;
        if (keepsBatch(v)) continue;
        if (w.ring.stealFrom(&v.ring)) |f| {
            w.stole += 1;
            return f;
        }
    }
    if (global.pop()) |f| return f;
    // No ring had any: take a fiber another worker has kept in its "run
    // next" slot a while.
    for (0..ws.len) |k| {
        const v = &ws[(start + k) % ws.len];
        if (v == w) continue;
        if (stealNext(v)) |f| {
            w.stole += 1;
            return f;
        }
    }
    return null;
}

/// How long a fiber waits in a busy worker's "run next" slot before a
/// worker with nothing to do takes it: long enough that a fiber made and
/// waited for at once runs on its maker's worker (`handoff`), as Go waits
/// 3 µs before it takes a `runnext`.
const steal_next_after: i96 = 3 * std.time.ns_per_us;

/// Take the fiber in `v`'s "run next" slot, if it is still there after
/// `steal_next_after`. A pinned one taken so goes back to its home's
/// queue.
fn stealNext(v: *Worker) ?*Fiber {
    const slot = oldestNext(v) orelse return null;
    const f = slot.load(.seq_cst) orelse return null;
    // Wait without reading the slot, whose line its owner writes.
    const until = nowNs() + steal_next_after;
    while (nowNs() < until) std.atomic.spinLoopHint();
    if (slot.cmpxchgStrong(f, null, .seq_cst, .monotonic) != null) return null;
    return unlessPinned(f);
}

/// The oldest of `v`'s "run next" slots that holds a fiber, which a
/// worker from outside takes: the first after the newest, going round.
fn oldestNext(v: *Worker) ?*std.atomic.Value(?*Fiber) {
    const head = v.lifo_head.load(.monotonic);
    var k: u8 = 1;
    while (k <= run_next_slots) : (k += 1) {
        const i = (head +% k) % run_next_slots;
        if (v.lifo[i].load(.seq_cst) != null) return &v.lifo[i];
    }
    return null;
}

/// Take the fiber in `v`'s "run next" slot at once: for a yield check
/// told work waits (`claimWaiting`), as filling a slot tells them
/// (`wake`).
fn takeNext(v: *Worker) ?*Fiber {
    const slot = oldestNext(v) orelse return null;
    const f = slot.load(.seq_cst) orelse return null;
    if (slot.cmpxchgStrong(f, null, .seq_cst, .monotonic) != null) return null;
    return unlessPinned(f);
}

/// A fiber taken from another worker's slot: it, or, when it is pinned,
/// none, as it goes back to its home's queue.
fn unlessPinned(f: *Fiber) ?*Fiber {
    if (f.home) |home| {
        wakeHome(f, home);
        return null;
    }
    return f;
}

/// `notify` for work woken or made, not a fiber that yielded: when no
/// worker is looking or asleep, every one is busy, and their yield
/// checks are told it waits (`waiting`).
fn notifyNew() void {
    if (deterministic.*) return;
    if (searching.load(.seq_cst) == 0 and sleepers.count.load(.seq_cst) == 0) {
        if (waiting.load(.monotonic) == 0) waiting.store(1, .monotonic);
        return;
    }
    notify();
}

/// Wake a sleeping worker when work was made and no worker is looking,
/// counting it as searching from now, so the next work made does not
/// wake another before this one has looked.
fn notify() void {
    _ = wakeOne();
}

/// `notify`: whether it woke a worker.
fn wakeOne() bool {
    if (deterministic.*) return false;
    if (searching.load(.seq_cst) != 0) return false;
    if (sleepers.count.load(.seq_cst) == 0) return false;
    const w = sleepers.pop() orelse return false;
    _ = searching.fetchAdd(1, .seq_cst);
    w.searching = true;
    wakeWorker(w);
    return true;
}

fn wakeWorker(w: *Worker) void {
    w.woken.store(1, .seq_cst);
    w.poller.kick();
}

/// Sleep until woken: listed as asleep first, then, after a last look
/// for work made meanwhile, in its poller. Work a worker searching will
/// find needs no last look: only work made when none searches, which
/// woke no one (`notify`), keeps this worker up. A worker with no work
/// to find clears `waiting` (`takeWaiting`). While it sleeps, it wakes
/// the fibers whose timers come due on any worker, and those its
/// poller's events make ready, and goes back to running them.
fn sleep(w: *Worker) void {
    w.watch_owed = false;
    w.slept.store(w.slept.raw + 1, .monotonic);
    _ = takeWaiting(w);
    w.woken.store(0, .seq_cst);
    w.idle.store(1, .seq_cst);
    defer w.idle.store(0, .seq_cst);
    sleepers.push(w);
    if (stopping.load(.seq_cst) or (tears_down and exit_state.phase.load(.seq_cst) != .idle)) {
        if (!sleepers.remove(w)) waitWoken(w);
        return;
    }
    if (searching.load(.seq_cst) == 0 and (hasWork() or takeMadeOwed())) {
        // Work made while it went to sleep, which woke no one: it looks
        // for it again as a searching worker, so once it finds some, it
        // wakes another for the rest (`loop`), as Go's scheduler does
        // (formal/Models/Sleep.lean).
        if (sleepers.remove(w)) {
            w.searching = true;
            _ = searching.fetchAdd(1, .seq_cst);
        } else waitWoken(w);
        leaveSleep(w);
        return;
    }
    defer leaveWait(w);
    // Once asleep `trim_wait`, it gives back what its heap holds free
    // (`trimIdle`), once a sleep, if its heap has grown since its last
    // trim (`trimWorth`); otherwise it sleeps with no timeout of its own.
    var trim_due = rt.fast_alloc.trimWorth() or (builtin.is_test and trim_worker_for_test.load(.seq_cst) == w);
    const since = if (trim_due) nowReal() else 0;
    var trimmed = false;
    defer if (trimmed) rt.fast_alloc.wakeIdle();
    // What its looks and waits make ready, and the timers it fires, until
    // it leaves: one batch (`Batch`).
    const opened = beginBatch(w);
    defer endBatch(w, opened);
    var first = true;
    while (w.woken.load(.seq_cst) == 0) {
        serviceAll();
        if (!hasOwnWork(w)) {
            w.sleep_due.store(no_due, .seq_cst);
            const due = earliestDue();
            w.sleep_due.store(due, .seq_cst);
            var timeout: ?i96 = if (due == no_due) null else @max(@as(i96, due) - nowNs(), 0);
            if (Poller.darwin and first and connecting.*.load(.monotonic) != 0) timeout = if (timeout) |t| @min(t, connect_wait) else connect_wait;
            first = false;
            if (trim_due) {
                const left = @max(since + w.trim_wait - nowReal(), 0);
                timeout = if (timeout) |t| @min(t, left) else left;
            }
            sleepIn(w, timeout);
            if (builtin.is_test) if (wake_hook_for_test) |hook| hook(w);
            w.sleep_due.store(awake, .seq_cst);
            // On the Mac (`keeps_short`): a batch kept past `help_after`
            // whose worker has not switched since, as one in a long fiber
            // or switched out by the kernel, woke no one (`spread`): a
            // worker that comes out of its wait with nothing to run, as
            // the watcher does every `watch_every`, takes it as a
            // searching worker.
            if (keeps_short and !hasOwnWork(w) and searching.load(.seq_cst) == 0 and keptLate()) {
                if (sleepers.remove(w)) {
                    w.searching = true;
                    _ = searching.fetchAdd(1, .seq_cst);
                } else waitWoken(w);
                return;
            }
            if (trim_due and w.woken.load(.seq_cst) == 0 and nowReal() - since >= w.trim_wait) {
                trim_due = false;
                trimmed = true;
                // Out of its wait while it trims, so watched as an awake
                // worker is; asleep again before its last look for work,
                // which a thread that adds to `pinned` and finds it awake
                // does not kick it for.
                leaveWait(w);
                trimIdle(w);
                w.idle.store(1, .seq_cst);
            }
            if (!hasOwnWork(w)) continue;
        }
        // Fibers made ready here: run them, unless a waker took this
        // worker off the list meanwhile, when it waits for its kick.
        if (!sleepers.remove(w)) waitWoken(w);
        return;
    }
}

/// `w`, asleep, leaves its wait, its `sleep_due` back to `awake`: for
/// fibers to run, a waker that took it off the list (`notify`), or a
/// trim of its heap (`sleep`). It hands on the watch (`leaveSleep`) and
/// the timers it may have covered (`passTimers`).
fn leaveWait(w: *Worker) void {
    leaveSleep(w);
    passTimers();
}

/// `w` leaves its sleep, from its wait (`leaveWait`) or from its last
/// look for work (`sleep`), off the sleepers' list. One that holds the
/// watch lets go of it, and one that holds it or descriptors marks
/// itself awake. Then, whatever it holds, while none watches it has a
/// sleeper watch if a worker awake holds descriptors (`passWatch`). The
/// sleeper a worker kicks to watch may leave its sleep before it
/// watches, popped for work (`notify`), finding some, or at its last
/// look, and without this the watch was lost with it: a worker that
/// woke holding descriptors kicked one sleeper, and the others, having
/// found none awake holding any, slept with no timeout. The kicker
/// marked itself awake, then read the list under its lock and found the
/// sleeper on it, and the sleeper is taken off the list under that lock
/// before this, so it sees the kicker awake, unless that one has slept
/// since; and the sleeper it kicks in turn does the same, until one
/// watches or none is left asleep. A worker that holds
/// descriptors marks itself awake, then reads the watch, and a watcher
/// letting go reads whether it is awake after (`sleepIn`), all
/// sequentially consistent, so either this sees the watch held or the
/// watcher keeps it. While a sleeper watches, the walk is not made.
fn leaveSleep(w: *Worker) void {
    const held = watcher.load(.monotonic) == w;
    if (held) watcher.store(null, .seq_cst);
    if (held or w.poller.count.load(.monotonic) != 0) w.idle.store(0, .seq_cst);
    if (watcher.load(.seq_cst) == null) passWatch(w);
}

/// `w` took its first descriptor while awake (`registerIn`), or on the
/// Mac registered worker 0's first (`one_poller`), and its loop turns to
/// another fiber, still busy: the sleepers, having found
/// no worker awake holding any, sleep with no watch, so have one watch
/// unless one does. Not at the registration: a fiber that registers a
/// descriptor mostly waits on it next, and its worker, with nothing else
/// to run, sleeps in its own poller (`sleep`, which forgets the debt)
/// and, waking, passes the watch as any worker holding descriptors does
/// (`leaveSleep`); a kick at each registration woke a sleeper for each
/// connection made and closed at once (bench/net's connect, 3% slower on
/// two threads of one core). It counted the descriptor,
/// then reads the watch, and a watcher letting go reads the counts after
/// (`sleepIn`), all sequentially consistent: either this sees the watch
/// held, and the watcher sees the count and keeps it, or this has a
/// sleeper watch.
fn payWatch(w: *Worker) void {
    w.watch_owed = false;
    const held = if (one_poller) &all_workers.*[0].poller else &w.poller;
    if (held.count.load(.monotonic) != 0 and watcher.load(.seq_cst) == null) passWatch(w);
}

/// A worker left its wait, its `sleep_due` back to `awake`: unless a
/// worker asleep wakes by the earliest deadline any worker holds, kick
/// one (`kickForTimer`). A timer's worker that found this one asleep
/// until the timer's deadline or sooner kicked no other, and a busy
/// worker fires only its own timers, its recursive calls none, so
/// without this the timer waited for the next worker to sleep, however
/// long it computed. The timer's worker published the deadline before it
/// read this one's `sleep_due`, which this stored `awake` before it reads
/// the deadlines, all sequentially consistent: so either that worker saw
/// this one awake, and kicked another or found one that wakes in time,
/// or this sees the deadline. The worker kicked, or found, hands the
/// timer on the same way when it leaves its own wait, and a timer set in
/// another worker's heap (`Deadline.cover`) is covered as any other, as
/// a sleeper's deadline and its firing (`serviceAll`) span every heap.
fn passTimers() void {
    const due = earliestDue();
    if (due != no_due) kickForTimer(due);
}

/// Clear `waiting`, for `w`'s check that takes its notice (`claimWaiting`)
/// or as `w` goes to sleep, and give whether it was set. The flag is one
/// bit for many notices, and a fiber in another worker's "run next" slot
/// is seen by no sleeper and by its maker's recursive checks only through
/// it, so the flag is set again while any other worker's slot holds a
/// fiber. The clearing swap and the slot reads after it, against a
/// maker's swap into its slot and its read of the flag after that
/// (`wake`), are sequentially consistent, so one side sees the other: the
/// clearer sees the fiber, or the maker sees the flag clear and sets it.
fn takeWaiting(w: *Worker) bool {
    if (waiting.load(.monotonic) == 0) return false;
    if (waiting.swap(0, .seq_cst) == 0) return false;
    for (workersNow()) |*v| {
        if (v != w and nextHeld(v, .seq_cst)) {
            waiting.store(1, .monotonic);
            break;
        }
    }
    return true;
}

/// How long a worker sleeps before it first gives back what its heap
/// holds free (`sleep`), and the longest it waits after trims that gave
/// back little.
const trim_first: i96 = 10 * std.time.ns_per_ms;
const trim_most: i96 = 1 * std.time.ns_per_s;

/// A trim that gives back less than this doubles the worker's wait
/// before the next (`Worker.trim_wait`), so a server's worker whose heap
/// keeps busy pages does not walk its free lists at every pause.
const trim_worth: usize = 1 << 20;

fn trimIdle(w: *Worker) void {
    if (builtin.is_test and trim_worker_for_test.load(.seq_cst) == w) {
        trim_worker_for_test.store(null, .seq_cst);
        return trim_hook_for_test.?();
    }
    const given = rt.fast_alloc.trimIdle();
    w.trim_wait = if (given >= trim_worth) trim_first else @min(w.trim_wait * 2, trim_most);
}

/// Test only: the worker whose next sleep trims, as one whose heap has
/// grown does (`sleep`), and what that trim does in place of trimming
/// its heap. Never in a split build, so plain variables, not cells.
var trim_worker_for_test: std.atomic.Value(?*Worker) = .init(null);
var trim_hook_for_test: ?*const fn () void = null;

/// Test only: called by a worker as it wakes in its sleep (`sleep`), from
/// a kick or an event, before it looks whether it was woken for work.
/// Never in a split build, as the two above.
var wake_hook_for_test: ?*const fn (*Worker) void = null;
/// Test only: called by a worker about to watch, with how long it asks
/// to sleep before it looks (`sleepIn`), and by one about to look at
/// `v`'s poller (`serviceAll`). Never in a split build, either.
var watch_hook_for_test: ?*const fn (i96) void = null;
var look_hook_for_test: ?*const fn (*Worker) void = null;

fn waitWoken(w: *Worker) void {
    while (w.woken.load(.seq_cst) == 0) _ = w.poller.poll(null);
}

/// Whether work waits that a worker woken now could take: in the global
/// queue, or another worker's ring or "run next" slots. Read by the last
/// searcher after it stops counting itself (`loop`), as Tokio's
/// `notify_if_work_pending`: a maker that queued work while it searched
/// woke no one, since one searched, and queued it before it read
/// `searching`, all sequentially consistent, so either the maker sees no
/// searcher and wakes a worker itself, or this sees its work. With none,
/// a woken worker would find nothing and sleep again, a wake and a
/// context switch spent each time a search ends.
fn workPending(w: *Worker) bool {
    if (global.count.load(.seq_cst) != 0) return true;
    for (workersNow()) |*v| {
        if (v != w and ((!v.ring.isEmpty() and !keepsBatch(v)) or nextHeld(v, .seq_cst))) return true;
    }
    return false;
}

fn hasWork() bool {
    if (global.count.load(.seq_cst) != 0) return true;
    for (workersNow()) |*v| if (!v.ring.isEmpty() and !keepsBatch(v)) return true;
    return false;
}

fn freeStacks(w: *Worker) void {
    while (w.stacks.free) |n| {
        w.stacks.free = n.next;
        unmapStack(n.stack);
    }
    w.stacks.free_count = 0;
    if (w.stacks.fresh_left > 0) {
        const span = rt.task_guard + rt.task_stack_size + std.heap.pageSize();
        std.posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(w.stacks.fresh_next))[0 .. span * w.stacks.fresh_left]);
    }
    w.stacks.fresh_left = 0;
}

// -----------------------------------------------------------------------------
// The teardown at `os.exit`
// -----------------------------------------------------------------------------
//
// A process's exit is the kernel freeing its resident pages and its
// page-table pages on one core: on the Mac about 13 µs a page-table page
// (one for each Table, each fiber stack touched, and each 32 MiB of
// segments); on Linux mostly the pages themselves, each folio freed and
// uncharged. When `os.exit` is called while every other worker can be
// stopped, `tearDown` has them all give the program's memory back in
// parallel first, so the kernel is left little, and the process then
// ends as before. The work stays in the process: its time, its CPU time,
// and its peak are counted as before. The design and why it is sound:
// docs/history/records/2026-11/exit/parallel-teardown.md.

/// Whether `os.exit` tears down in parallel: release builds on the Mac
/// and Linux.
const tears_down = (builtin.os.tag.isDarwin() or builtin.os.tag == .linux) and builtin.optimize != .debug;

const ExitPhase = enum(u32) { idle, gathering, go, plain };

/// A worker's state in its poller (`Poller.parked`): awake, waiting in
/// the system's call, or claimed there by `os.exit`. Whichever of the
/// worker's swap as it wakes and `os.exit`'s compare-and-swap comes
/// first decides: a worker claimed never handles what woke it.
const ExitClaim = enum(u32) { awake, waiting, claimed };

/// The teardown's state, on lines of its own: every worker's loop reads
/// `phase` before it takes a fiber.
const Exit = struct {
    phase: std.atomic.Value(ExitPhase) align(std.atomic.cache_line) = .init(.idle),
    /// Workers stopped for it: claimed in their pollers, or stopped at the
    /// top of their loops (`stopForExit`).
    stopped: std.atomic.Value(u32) align(std.atomic.cache_line) = .init(0),
    /// The next piece to unmap, of `total`, and the pieces unmapped.
    next: std.atomic.Value(u32) = .init(0),
    finished: std.atomic.Value(u32) = .init(0),
    total: u32 = 0,
    /// Workers that take pieces, the caller first, up to `helpers`; when
    /// the workers stopped (for `RIG_SCHED_STATS`).
    helping: std.atomic.Value(u32) = .init(1),
    helpers: u32 = 1,
    stopped_at: i96 = 0,
    /// The ranges, the bytes of each piece of each, and the first piece
    /// of each.
    ranges: [rt.fast_alloc.exit_ranges_max]rt.fast_alloc.ExitRange = undefined,
    piece: [rt.fast_alloc.exit_ranges_max]usize = undefined,
    first: [rt.fast_alloc.exit_ranges_max + 1]u32 = undefined,
    count: usize = 0,
};
var exit_var: Exit = .{};
const exit_state = split.cell(&exit_var, "sched.exit");

/// How many threads unmap, the caller among them: on the Mac's kernel
/// more than two gain little (Trig at 8 checkers: 4.6 ms on one, 3.2 on
/// two, 3.3 on four, 3.1 on ten), and each more only spins on its locks.
const exit_helpers = 4;

/// Below this much kernel time to save, `os.exit` does not stop the
/// workers: waking them costs tens of microseconds.
const teardown_min_us = 400;

/// How long `os.exit` waits for the other workers to stop before it ends
/// the process as before: 2 ms. A run that asks for the teardown's report
/// (`RIG_SCHED_STATS=1`) may wait `RIG_EXIT_STOP_US` microseconds, so a
/// test sees the teardown where the system is slow to run the workers.
const exit_stop_wait_us = 2_000;

fn exitStopWait() i96 {
    return if (statsWanted()) envUs("RIG_EXIT_STOP_US", exit_stop_wait_us) else exit_stop_wait_us * std.time.ns_per_us;
}

/// The address space one page-table page maps: 32 MiB with the Mac's
/// 16 KiB pages (2048 entries of 8 bytes), 2 MiB with 4 KiB ones. Pieces
/// unmapped apart are cut on its boundaries, so no two threads free the
/// same page-table page.
fn tableSpan() usize {
    const page = std.heap.pageSize();
    return page * (page / @sizeOf(usize));
}

/// Give back the pages of the `len` bytes at `start`, a range Rig mapped
/// and never gave back, ignoring the result: a call that fails leaves the
/// kernel the work. On the Mac it unmaps them. On Linux it drops their
/// pages (`MADV_DONTNEED`), under the address space's lock held for
/// reading, so the workers free pages at once, where `munmap` takes it
/// for writing and each worker's call would wait for the others' to end;
/// the page tables and the mappings are left to the process's end.
fn unmapForExit(start: usize, len: usize) void {
    if (builtin.os.tag == .linux) {
        _ = std.os.linux.madvise(@ptrFromInt(start), len, std.os.linux.MADV.DONTNEED);
    } else _ = std.c.munmap(@ptrFromInt(start), len);
}

/// `os.exit`, after it has flushed the output: on the Mac and Linux in a
/// release build, give back the program's segments, its Tables' regions
/// and its free fiber stacks on every worker before the process ends, when every other
/// worker can be stopped first; otherwise return at once. With
/// `RIG_SCHED_STATS=1` set it says which it did.
pub noinline fn tearDown() void {
    if (statsWanted()) rt.fast_alloc.keepReport();
    if (!tears_down) return;
    const stats = statsWanted();
    const began = nowReal();
    const why = tearDownAll();
    if (!stats) return;
    var buf: [128]u8 = undefined;
    const line = (if (why) |reason|
        std.fmt.bufPrint(&buf, "rig: exit: plain, {s}\n", .{reason})
    else
        std.fmt.bufPrint(&buf, "rig: exit: torn down on {d} of {d} workers, {d} pieces, in {d} us ({d} us to stop them)\n", .{ exit_state.helpers, workersNow().len, exit_state.total, @divTrunc(nowReal() - began, std.time.ns_per_us), @divTrunc(exit_state.stopped_at - began, std.time.ns_per_us) })) catch return;
    _ = std.posix.system.write(2, line.ptr, line.len);
}

fn statsWanted() bool {
    const p = rt.process.* orelse return false;
    const v = p.environ.getPosix("RIG_SCHED_STATS") orelse return false;
    return std.mem.eql(u8, v, "1");
}

/// The teardown, or why not. Every range it unmaps is unmapped only once
/// every other worker has stopped, never to run a fiber again, and the
/// blocking pool is idle and held, so nothing but the kernel touches it
/// again.
fn tearDownAll() ?[]const u8 {
    if (!started.* or deterministic.*) return "no workers";
    var ws = workersNow();
    if (ws.len < 2) return "one worker";
    if (stopping.load(.seq_cst)) return "main has returned";
    const w = me() orelse return "not on a worker";
    const span = tableSpan();
    const work = rt.fast_alloc.exitWork(span);
    var stacks: usize = 0;
    for (ws) |*v| stacks += @atomicLoad(u32, &v.stacks.free_count, .monotonic);
    stacks += spare.count.load(.monotonic);
    // About 13 µs a page-table page, and 8 µs a MiB of segments.
    if (13 * (work.page_tables + stacks) + 8 * work.segment_mib < teardown_min_us) return "little to free";
    if (othersRun(w, ws)) return "a task runs";
    const ex = exit_state;
    // No signal switches this fiber away from here on.
    holdOff();
    // Under a raise's lock: a raise under way finishes first, and its
    // workers are waited for as the others, and one after this makes none.
    grow_lock.lock();
    const lost = ex.phase.cmpxchgStrong(.idle, .gathering, .seq_cst, .seq_cst) != null;
    ws = workersNow();
    grow_lock.unlock();
    if (lost) return "another exit";
    // A worker waiting in its poller is claimed there and stops as it
    // wakes; one awake stops at the top of its loop. Each is kicked, so
    // it wakes to help.
    var claimed: u32 = 0;
    for (ws) |*v| if (v != w) {
        if (v.poller.parked.cmpxchgStrong(.waiting, .claimed, .seq_cst, .seq_cst) == null) claimed += 1;
        wakeWorker(v);
    };
    _ = ex.stopped.fetchAdd(claimed, .seq_cst);
    const until = nowReal() + exitStopWait();
    while (ex.stopped.load(.seq_cst) < ws.len - 1) {
        if (othersRun(w, ws)) return giveUp("a task runs");
        if (nowReal() > until) return giveUp("the workers did not stop");
        std.atomic.spinLoopHint();
    }
    // No fiber can run now, so none can make a call: held for good, the
    // pool's lock keeps its threads from taking one, or ending.
    pool.lock.lock();
    if (!pool.isIdle()) return giveUp("the pool is busy");
    ex.stopped_at = nowReal();
    ex.helpers = @intCast(@min(ws.len, exit_helpers));
    plan(ex, span, ex.helpers);
    ex.phase.store(.go, .seq_cst);
    unmapShare(w, ex);
    // The pieces others took. A worker past `helpers`, or claimed and not
    // yet awake, takes none, and leaves its free stacks to the kernel.
    while (ex.finished.load(.seq_cst) < ex.total) std.atomic.spinLoopHint();
    return null;
}

/// Whether a worker other than `w` runs a fiber.
fn othersRun(w: *Worker, ws: []Worker) bool {
    for (ws) |*v| if (v != w and @atomicLoad(?*Fiber, &v.current, .seq_cst) != null) return true;
    return false;
}

/// The workers that stopped sleep until the process ends.
fn giveUp(why: []const u8) []const u8 {
    exit_state.phase.store(.plain, .seq_cst);
    return why;
}

/// A worker sees `os.exit` tearing down at the top of its loop, before
/// it takes a fiber, or wakes in its poller claimed by it (`claimed`,
/// counted stopped already): it stops, never to run a fiber again, does
/// its share once told to, and sleeps until the process ends.
noinline fn stopForExit(w: *Worker, claimed: bool) noreturn {
    const ex = exit_state;
    if (!claimed) {
        // Counted once: a worker claimed (in its poller, or before its
        // thread ran) never comes back to its loop, so one stopping there
        // was never claimed. A stale `waiting` mark on a running worker
        // would break this, and count it twice.
        std.debug.assert(w.poller.parked.load(.seq_cst) != .claimed);
        _ = ex.stopped.fetchAdd(1, .seq_cst);
    }
    while (true) switch (ex.phase.load(.seq_cst)) {
        .go => break,
        .plain => sleepForever(),
        else => std.atomic.spinLoopHint(),
    };
    // Past `helpers` more threads only contend for the kernel's locks.
    if (ex.helping.fetchAdd(1, .monotonic) < ex.helpers) unmapShare(w, ex);
    sleepForever();
}

fn sleepForever() noreturn {
    while (true) sleepNs(std.time.ns_per_s);
}

/// Cut the ranges into pieces on page-table boundaries: the segments
/// written, densely, a page-table page's span each; the rest, sparse,
/// into about four pieces a worker in all.
fn plan(ex: *Exit, span: usize, helpers: usize) void {
    const got = rt.fast_alloc.exitRanges(&ex.ranges);
    var sparse: usize = 0;
    for (got.ranges[got.dense..]) |r| sparse += r.len;
    const sparse_piece = @max(span, std.mem.alignForward(usize, sparse / (4 * helpers), span));
    var total: u32 = 0;
    for (got.ranges, 0..) |r, i| {
        const piece = if (i < got.dense) span else sparse_piece;
        ex.piece[i] = piece;
        ex.first[i] = total;
        // A multiple of the span, not always a power of two.
        const lo = r.start - r.start % piece;
        total += @intCast(std.math.divCeil(usize, r.start + r.len - lo, piece) catch unreachable);
    }
    ex.count = got.ranges.len;
    ex.first[ex.count] = total;
    ex.total = total;
}

/// A worker's share: the free stacks on its own list, whose links live in
/// the stacks themselves, then pieces, as many as it takes before none
/// are left.
fn unmapShare(w: *Worker, ex: *Exit) void {
    const stack_span = rt.task_guard + rt.task_stack_size + std.heap.pageSize();
    while (w.stacks.free) |n| {
        w.stacks.free = n.next;
        unmapForExit(n.stack.base, stack_span);
    }
    w.stacks.free_count = 0;
    // The spare list's stacks go with whichever worker takes them first.
    if (spare.lock.tryLock()) {
        defer spare.lock.unlock();
        while (spare.head) |n| {
            spare.head = n.next;
            unmapForExit(n.stack.base, stack_span);
        }
        spare.count.store(0, .monotonic);
    }
    while (true) {
        const k = ex.next.fetchAdd(1, .monotonic);
        if (k >= ex.total) return;
        var i: usize = 0;
        while (ex.first[i + 1] <= k) i += 1;
        const r = ex.ranges[i];
        const piece = ex.piece[i];
        const at = r.start - r.start % piece + (k - ex.first[i]) * piece;
        const lo = @max(at, r.start);
        const hi = @min(at + piece, r.start + r.len);
        unmapForExit(lo, hi - lo);
        _ = ex.finished.fetchAdd(1, .seq_cst);
    }
}

// -----------------------------------------------------------------------------
// Queues
// -----------------------------------------------------------------------------

/// A worker's ring of fibers ready to run. Its owner pushes at `tail`;
/// its owner and thieves take from `head`, by compare-and-swap. A thief
/// copies the fibers it would take, then claims them by moving `head`
/// past them; a slot is written again only once `head` has passed it.
/// A worker's queue of ready fibers: its owner pushes at the tail and
/// takes from the head (`pop`) or, for a fork-join, back from the tail
/// (`takeLast`); thieves take half from the head (`stealFrom`).
///
/// A thief copies the fibers it sees, then claims them by moving the head
/// past them. The claim checks only the head, so the tail it saw may be
/// stale by then: an owner that took back two from the tail meanwhile
/// would run a fiber the thief also claims. So a thief holds `stealing`
/// from before it reads the tail until after its claim, and the owner,
/// having moved the tail back, reads `stealing` and leaves the fiber
/// (restoring the tail) while it is held. The tail store, the flag's
/// read, the flag's take and the thief's tail read are sequentially
/// consistent: either the owner's read comes first in that order, and
/// the thief's later read of the tail sees it moved back, so it never
/// copies what the owner took; or the thief took the flag first, and the
/// owner sees it held, or sees it let go after the claim, whose head the
/// owner's next read then sees. One thief at a time: another finds the
/// flag held and looks elsewhere, as a claim it lost would.
const Ring = struct {
    const size = 256;
    slots: [size]std.atomic.Value(?*Fiber) = @splat(.init(null)),
    head: std.atomic.Value(u32) = .init(0),
    tail: std.atomic.Value(u32) = .init(0),
    /// 1 while a thief copies from this ring and claims what it copied.
    stealing: std.atomic.Value(u32) = .init(0),

    fn isEmpty(r: *Ring) bool {
        return r.head.load(.seq_cst) == r.tail.load(.seq_cst);
    }

    /// Push `f`, and give whether the ring held others; when it is full,
    /// move half of it, and `f`, to the global queue.
    fn push(r: *Ring, f: *Fiber) bool {
        while (true) {
            const t = r.tail.load(.monotonic);
            const h = r.head.load(.acquire);
            if (t -% h < size) {
                r.slots[t % size].store(f, .monotonic);
                r.tail.store(t +% 1, .seq_cst);
                return t != h;
            }
            // Full: claim the older half, then hand it over.
            const half = size / 2;
            if (r.head.cmpxchgWeak(h, h +% half, .acq_rel, .monotonic) != null) continue;
            var batch: ?*Fiber = f;
            f.next = null;
            var i: u32 = 0;
            while (i < half) : (i += 1) {
                const g = r.slots[(h +% i) % size].load(.monotonic).?;
                g.next = batch;
                batch = g;
            }
            global.pushList(batch.?, half + 1);
            return true;
        }
    }

    /// Whether the newest fiber in the ring is `f`; for its owner.
    fn lastIs(r: *Ring, f: *Fiber) bool {
        const t = r.tail.load(.monotonic);
        if (t == r.head.load(.acquire)) return false;
        return r.slots[(t -% 1) % size].load(.monotonic) == f;
    }

    /// Take `f` back from the ring's tail, as a Chase-Lev owner pops:
    /// move the tail back, then read the head. A thief takes half the
    /// fibers it sees, rounded up, so it reaches the newest only when it
    /// sees one alone, which a compare-and-swap of the head settles; a
    /// thief that may have seen the tail before it moved back holds
    /// `stealing`, and the fiber is left to it (see `Ring`). Whether this
    /// took it; for the ring's owner.
    fn takeLast(r: *Ring, f: *Fiber) bool {
        const t = r.tail.load(.monotonic);
        const last = t -% 1;
        if (r.slots[last % size].load(.monotonic) != f) return false;
        r.tail.store(last, .seq_cst);
        if (r.stealing.load(.seq_cst) != 0) {
            r.tail.store(t, .seq_cst);
            return false;
        }
        const h = r.head.load(.seq_cst);
        const left = last -% h;
        if (left != 0 and left <= size) return true;
        // One left, or none: a thief took it, or races for it.
        const won = left == 0 and r.head.cmpxchgStrong(h, h +% 1, .seq_cst, .monotonic) == null;
        r.tail.store(t, .seq_cst);
        return won;
    }

    fn pop(r: *Ring) ?*Fiber {
        while (true) {
            const h = r.head.load(.acquire);
            const t = r.tail.load(.monotonic);
            if (h == t) return null;
            const f = r.slots[h % size].load(.monotonic);
            if (r.head.cmpxchgWeak(h, h +% 1, .acq_rel, .monotonic) == null) return f;
        }
    }

    /// Take half of `victim`'s ring, rounded up, into this one (empty, its
    /// owner's), and give the first to run. As Go's `runqsteal`: the
    /// others are copied past this ring's tail, where no thief reads,
    /// then claimed by moving `victim`'s head past them, then published
    /// by moving this ring's tail, all while holding the victim's
    /// `stealing` (see `Ring`). Nothing is written before the victim is
    /// seen to hold any, so a look at an empty ring costs two loads.
    fn stealFrom(r: *Ring, victim: *Ring) ?*Fiber {
        const own = r.tail.load(.monotonic);
        std.debug.assert(r.head.load(.monotonic) == own);
        {
            const avail = victim.tail.load(.acquire) -% victim.head.load(.acquire);
            if (avail == 0 or avail > size) return null;
        }
        // Uncounted: no signal stops a thief holding the flag (a build
        // preempted by signal has no yield checks, so it steals only in a
        // worker's search, the runtime's own code), and no one waits for it.
        if (victim.stealing.cmpxchgStrong(0, 1, .seq_cst, .monotonic) != null) return null;
        defer victim.stealing.store(0, .release);
        while (true) {
            const h = victim.head.load(.seq_cst);
            const t = victim.tail.load(.seq_cst);
            const avail = t -% h;
            if (avail == 0 or avail > size) return null;
            const n = avail - avail / 2;
            const first = victim.slots[h % size].load(.monotonic) orelse return null;
            var i: u32 = 1;
            while (i < n) : (i += 1) {
                const g = victim.slots[(h +% i) % size].load(.monotonic) orelse return null;
                r.slots[(own +% i -% 1) % size].store(g, .monotonic);
            }
            if (builtin.is_test) stealPoint();
            if (victim.head.cmpxchgWeak(h, h +% n, .acq_rel, .monotonic) != null) continue;
            if (n > 1) r.tail.store(own +% n -% 1, .seq_cst);
            return first;
        }
    }
};

/// The global queue: fibers made outside the workers, and the overflow
/// of full rings. A spin lock guards it; `count` lets a worker see it is
/// empty without taking the lock.
const Global = struct {
    /// Taken uncounted (`lockApart`): the queue is reached only from the
    /// scheduler's entries, its workers, and its monitor. On a cache line
    /// of its own with the fields below, which every worker writes.
    lock: SpinLock align(std.atomic.cache_line) = .{},
    head: ?*Fiber = null,
    tail: ?*Fiber = null,
    count: std.atomic.Value(u32) = .init(0),

    fn push(g: *Global, f: *Fiber) void {
        f.next = null;
        g.pushList(f, 1);
    }

    /// Append `list`, `n` fibers linked through `next`.
    fn pushList(g: *Global, list: *Fiber, n: u32) void {
        var last = list;
        while (last.next) |x| last = x;
        g.lock.lockApart();
        defer g.lock.unlockApart();
        if (g.tail) |t| t.next = list else g.head = list;
        g.tail = last;
        _ = g.count.fetchAdd(n, .seq_cst);
    }

    fn pop(g: *Global) ?*Fiber {
        if (g.count.load(.acquire) == 0) return null;
        g.lock.lockApart();
        defer g.lock.unlockApart();
        const f = g.head orelse return null;
        g.head = f.next;
        if (g.head == null) g.tail = null;
        _ = g.count.fetchSub(1, .seq_cst);
        return f;
    }
};

/// The workers asleep, a stack a spin lock guards.
const Sleepers = struct {
    /// Taken uncounted (`lockApart`), as `Global`'s, and on a cache line
    /// of its own, as `Global`'s.
    lock: SpinLock align(std.atomic.cache_line) = .{},
    top: ?*Worker = null,
    count: std.atomic.Value(u32) = .init(0),

    fn push(s: *Sleepers, w: *Worker) void {
        s.lock.lockApart();
        defer s.lock.unlockApart();
        w.next_sleeper = s.top;
        s.top = w;
        _ = s.count.fetchAdd(1, .seq_cst);
    }

    fn pop(s: *Sleepers) ?*Worker {
        s.lock.lockApart();
        defer s.lock.unlockApart();
        const w = s.top orelse return null;
        s.top = w.next_sleeper;
        _ = s.count.fetchSub(1, .seq_cst);
        return w;
    }

    /// Take `w` off the list; false when a waker took it first.
    fn remove(s: *Sleepers, w: *Worker) bool {
        s.lock.lockApart();
        defer s.lock.unlockApart();
        var at = &s.top;
        while (at.*) |x| : (at = &x.next_sleeper) {
            if (x == w) {
                at.* = x.next_sleeper;
                _ = s.count.fetchSub(1, .seq_cst);
                return true;
            }
        }
        return false;
    }
};

pub const SpinLock = struct {
    held: std.atomic.Value(bool) = .init(false),

    /// Take the lock. A waiter reads until the lock looks free and only
    /// then tries to take it, so waiters do not pass the line between
    /// them while the holder works; it never yields its thread, since a
    /// yield is a system call each time and the pool's lock is held only
    /// between its threads' calls (on loco at one worker, a yield after
    /// 100 reads raises kernel time by 43%).
    pub fn lock(l: *SpinLock) void {
        if (preempt) holdOff();
        while (l.held.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            while (l.held.load(.monotonic)) std.atomic.spinLoopHint();
        }
    }

    pub fn unlock(l: *SpinLock) void {
        l.held.store(false, .release);
        if (preempt) holdOn();
    }

    pub fn tryLock(l: *SpinLock) bool {
        if (preempt) holdOff();
        const took = l.held.cmpxchgStrong(false, true, .acquire, .monotonic) == null;
        if (preempt and !took) holdOn();
        return took;
    }

    /// Take the lock in code apart from the program's, uncounted: a
    /// signal that comes while it is held finds the program counter
    /// outside `preempt_section` and stops nothing, so long as no code
    /// in the section runs before `unlockApart`. Only the scheduler's
    /// own lists and the bodies of entries reached through a call never
    /// inlined (`XApart`) take a lock so; test/cli/preempt_section.sh
    /// checks that none lies in the section, and a safe build checks
    /// where each runs (`mustNotBeInCode`).
    pub inline fn lockApart(l: *SpinLock) void {
        if (preempt and std.debug.runtime_safety) mustNotBeInCode(programCounter());
        // Uncounted: apart from the program's code.
        while (l.held.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            while (l.held.load(.monotonic)) std.atomic.spinLoopHint();
        }
    }

    /// Let go a lock `lockApart` took.
    pub inline fn unlockApart(l: *SpinLock) void {
        l.held.store(false, .release);
    }
};

/// The address of the instruction it is inlined at, in a program built
/// to be preempted (x86-64 or arm64).
inline fn programCounter() usize {
    return switch (builtin.cpu.arch) {
        .x86_64 => asm volatile ("leaq (%%rip), %[at]"
            : [at] "=r" (-> usize),
        ),
        .aarch64 => asm volatile ("adr %[at], ."
            : [at] "=r" (-> usize),
        ),
        else => 0,
    };
}

// -----------------------------------------------------------------------------
// Deadlocks
// -----------------------------------------------------------------------------
//
// A fiber that blocks publishes what it waits on (`block`): a task's end,
// an actor's answer to a call, or the end of any of several tasks. Each
// actor it runs a method of then names that wait too (`Held`), so a call
// waiting on the actor leads on to it. The fiber then walks the chain of
// waits from its own, under one lock (`graph`), and a chain that comes
// back to it is a deadlock: none of its waits can end. The walk that
// closes a cycle finds it, since of two that close it at once the later
// sees the other's wait. A record lives in its fiber's frame until
// `unblock`, which clears it and then waits out a walk in progress, so a
// walk never reads one that has gone; and a record cleared during a walk
// cannot come back before the walk ends, so a cycle whose records are all
// still there at its end held, all at once, then.

/// Whether waits are watched: in a program that makes actors, which
/// every cycle of waits passes through, since the tasks a task waits on
/// are its own.
const watched = rt.config.actors;

/// A method of an actor, as a deadlock names it: `Bank.pay`.
pub const Label = struct {
    actor: []const u8,
    method: []const u8,
    /// Not a method: a free slot in the actor's mailbox, which a call made
    /// with `&` waits for (`tasks.actorSpawn`).
    slot: bool = false,
};

/// What a fiber waits on while it blocks.
pub const Blocked = union(enum) {
    /// A task's end.
    task: *Header,
    /// An actor's answer to a call.
    call: CallWait,
    /// The end of any of several tasks: a set that can fail, or
    /// `task.all`.
    any: AnyWait,

    pub const CallWait = struct {
        /// The method called.
        label: *const Label,
        /// The actor's `held_by`: the method running in it, while the
        /// fiber running it blocks.
        held_by: *const std.atomic.Value(?*Held),
        /// The call, and whether it has been answered.
        msg: *const anyopaque,
        answered: *const fn (*const anyopaque) bool,
    };

    pub const AnyWait = struct {
        ctx: *const anyopaque,
        len: usize,
        /// The record of task `i`, or null once the waiter took it.
        member: *const fn (*const anyopaque, usize) ?*Header,
    };
};

/// An actor a fiber runs a method of, in the fiber's frame, on its list
/// (`Fiber.held`). While the fiber blocks, the actor's `held_by` names
/// it, and so what the fiber waits on.
pub const Held = struct {
    held_by: *std.atomic.Value(?*Held),
    /// The method it runs.
    doing: *const Label,
    /// A panic on the fiber: the actor dies (`tasks.actorsDie`).
    die: *const fn (*Held) void,
    next: ?*Held,
    /// The fiber, and what it waits on, while it blocks (`block`).
    fiber: *Fiber = undefined,
    blocked: *const Blocked = undefined,
};

/// Held while a fiber walks the chain of waits.
var graph_var: std.atomic.Value(bool) = .init(false);
const graph = split.cell(&graph_var, "sched.graph");

fn lockGraph() void {
    if (preempt) holdOff();
    while (graph.cmpxchgWeak(false, true, .seq_cst, .monotonic) != null) std.atomic.spinLoopHint();
}

fn unlockGraph() void {
    graph.store(false, .seq_cst);
    if (preempt) holdOn();
}

/// The running fiber blocks on `b` until `unblock`: publish it, and walk
/// the chain of waits from it. One that can never end, by coming back
/// here or by leading into a cycle of other waits, is a deadlock, which
/// panics naming the calls of its cycle.
pub fn block(b: *const Blocked) void {
    if (!watched) return;
    const f = current() orelse return;
    f.blocked.store(b, .seq_cst);
    var at = f.held;
    while (at) |h| : (at = h.next) {
        h.fiber = f;
        h.blocked = b;
        h.held_by.store(h, .seq_cst);
    }
    if (leadsOn(b)) walkFrom(f, b);
}

/// Call `f(args)` on the running fiber's worker's own stack, below the
/// point it switched to the fiber (`Worker.sp`), unused while the fiber
/// runs, as Go's `systemstack` does: code whose stack the fiber's could
/// not bound runs there instead (docs/history/records/2026-11/task-memory/
/// cold-paths.md). The rules:
///
/// 1. No signal stops the fiber while `f` runs (`holdOff`): a stop would
///    save its context inside the worker's own frames.
/// 2. `f` never parks, yields, or switches fibers: the worker's loop would
///    reuse the stack under it. A safe build panics if it tries
///    (`checkOffOwnStack`).
/// 3. A panic in `f` goes back to the fiber's stack first and panics
///    there (`panicOnFiberStack`).
/// 4. Called from code already on the worker's stack, and off a worker
///    or outside a fiber (an after-hook, `main` before the scheduler),
///    `f` runs where it is.
///
/// Never inlined, so its calls stay in a function of their own, which
/// `tools/stack-census.py` counts as its frame alone: each call it makes
/// runs on a worker's stack or outside any task.
pub noinline fn onWorkerStack(comptime f: anytype, args: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
    const R = @typeInfo(@TypeOf(f)).@"fn".return_type.?;
    const w = me() orelse return @call(.auto, f, args);
    if (w.current == null or w.on_own_stack) return @call(.auto, f, args);
    const OnWorker = struct {
        args: @TypeOf(args),
        result: R = undefined,

        fn run(p: *anyopaque) callconv(.c) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            c.result = @call(.auto, f, c.args);
        }
    };
    var call: OnWorker = .{ .args = args };
    if (preempt) holdOff();
    w.back_sp = (stackPointer() - 256) & ~@as(usize, 15);
    w.on_own_stack = true;
    // Below the worker's saved registers, past a red zone, 16-aligned.
    rt.switchStack(&call, &OnWorker.run, (w.sp - 256) & ~@as(usize, 15));
    w.on_own_stack = false;
    if (preempt) holdOn();
    return call.result;
}

/// The stack pointer here.
inline fn stackPointer() usize {
    return switch (builtin.cpu.arch) {
        .aarch64 => asm volatile ("mov %[sp], sp"
            : [sp] "=r" (-> usize),
        ),
        .x86_64 => asm volatile ("mov %%rsp, %[sp]"
            : [sp] "=r" (-> usize),
        ),
        else => @frameAddress(),
    };
}

/// Rule 2 of `onWorkerStack`: in a safe build, a fiber that would switch
/// away while its code runs on the worker's stack panics.
inline fn checkOffOwnStack(w: *Worker) void {
    if (std.debug.runtime_safety and w.on_own_stack) parkedOnOwnStack();
}

fn parkedOnOwnStack() noreturn {
    @branchHint(.cold);
    @panic("rig: a task waited or switched away while on its worker's stack (sched.onWorkerStack)");
}

/// Rule 3 of `onWorkerStack`: a panic that finds the running fiber's code
/// on its worker's stack calls `f(args)` on the fiber's own stack instead,
/// below where it left, never to come back: the worker's stack under
/// `Worker.sp` is scratch, and the panic goes on as one on the fiber's
/// stack would. Returns when the code is not on the worker's stack.
pub fn panicOnFiberStack(comptime f: anytype, args: anytype) void {
    const w = me() orelse return;
    if (!w.on_own_stack) return;
    w.on_own_stack = false;
    if (preempt) holdOn();
    const Again = struct {
        args: @TypeOf(args),

        fn run(p: *anyopaque) callconv(.c) void {
            const c: *@This() = @ptrCast(@alignCast(p));
            @call(.auto, f, c.args);
        }
    };
    var call: Again = .{ .args = args };
    rt.switchStack(&call, &Again.run, w.back_sp);
    unreachable;
}

/// `block`'s walk, on the worker's own stack (`onWorkerStack`): its
/// 16 KiB of waits, steps and message would otherwise sit on the
/// fiber's. The walk holds the graph's lock, so no signal stops the fiber
/// meanwhile (`lockGraph`).
noinline fn walkFrom(f: *Fiber, b: *const Blocked) void {
    if (onWorkerStack(walkOn, .{ f, b })) |t| {
        unblock();
        @panic(t);
    }
}

/// The walk, on the worker's stack: the deadlock's message, if the walk
/// finds one. The message is copied off that stack, which the worker uses
/// again once the fiber stops, to memory of its own that the panic's
/// report reads and that stays: a deadlock's panic is rare, and its
/// report may wait on the output's lock.
noinline fn walkOn(f: *Fiber, b: *const Blocked) ?[]const u8 {
    var walk: Walk = .{ .me = f };
    var buf: [1024]u8 = undefined;
    lockGraph();
    const text = if (walk.stuck(b, 0) and walk.holds()) walk.describe(&buf) else null;
    unlockGraph();
    const t = text orelse return null;
    return std.heap.page_allocator.dupe(u8, t) catch "deadlock";
}

/// Whether the wait `b` leads to a fiber that blocks too, which a cycle
/// needs: read without the lock, since the waiter keeps what it waits on.
/// A wait whose next fiber runs closes no cycle now, and when that fiber
/// blocks, its own walk finds this wait.
fn leadsOn(b: *const Blocked) bool {
    return switch (b.*) {
        .task => |h| h.fiber.blocked.load(.seq_cst) != null,
        .call => |c| c.held_by.load(.seq_cst) != null,
        .any => |a| for (0..a.len) |i| {
            const h = a.member(a.ctx, i) orelse continue;
            if (h.fiber.blocked.load(.seq_cst) != null) break true;
        } else false,
    };
}

/// The running fiber's wait is over: take back what `block` published,
/// and wait out a walk that may still read it.
pub fn unblock() void {
    if (!watched) return;
    const f = current() orelse return;
    f.blocked.store(null, .seq_cst);
    var at = f.held;
    while (at) |h| : (at = h.next) h.held_by.store(null, .seq_cst);
    if (graph.load(.seq_cst)) {
        lockGraph();
        unlockGraph();
    }
}

/// A walk of the chain of waits from `me`'s.
const Walk = struct {
    me: *Fiber,
    /// The waits on the way from `me`'s, by depth, and where each leads.
    path: [max_steps]*const Blocked = undefined,
    steps: [max_steps]Step = undefined,
    /// The first cycle found, to name: back to `me`, or among the waits
    /// `me`'s leads into.
    cycle: [max_steps]Step = undefined,
    n: usize = 0,
    /// What the walk read, to check it still holds once it is done.
    seen: [max_seen]Seen = undefined,
    n_seen: usize = 0,

    const max_steps = 64;
    const max_seen = 256;

    /// A wait: the call it waits on, or null for a task's end, and the
    /// fiber it leads to, at the method running in the actor called.
    const Step = struct { call: ?*const Label, fiber: *Fiber, at: ?*Held };

    const Seen = union(enum) {
        fiber: struct { f: *Fiber, b: *const Blocked },
        held: struct { held_by: *const std.atomic.Value(?*Held), h: *Held },
        call: Blocked.CallWait,
        task: *Header,
    };

    /// Whether every way the wait `b` can end leads back to `me`, through
    /// fibers that block: then it can never end. A wait already on the
    /// way here counts as one that cannot end, since each way out of it
    /// comes back to it, and every wait on the way blocks.
    fn stuck(w: *Walk, b: *const Blocked, depth: usize) bool {
        if (depth == max_steps) return false;
        for (w.path[0..depth], 0..) |p, i| if (p == b) {
            // The waits from `i` on make a cycle; when it does not pass
            // through `me`, `me` waits on it all the same.
            if (w.n == 0) {
                w.n = depth - i;
                @memcpy(w.cycle[0..w.n], w.steps[i..depth]);
            }
            return true;
        };
        w.path[depth] = b;
        switch (b.*) {
            .task => |h| {
                if (!w.see(.{ .task = h })) return false;
                return w.through(.{ .call = null, .fiber = &h.fiber, .at = null }, depth);
            },
            .call => |c| {
                if (!w.see(.{ .call = c })) return false;
                const h = c.held_by.load(.seq_cst) orelse return false;
                if (!w.see(.{ .held = .{ .held_by = c.held_by, .h = h } })) return false;
                return w.through(.{ .call = c.label, .fiber = h.fiber, .at = h }, depth);
            },
            .any => |a| {
                var pending = false;
                for (0..a.len) |i| {
                    const h = a.member(a.ctx, i) orelse continue;
                    if (!w.see(.{ .task = h })) return false;
                    pending = true;
                    if (!w.through(.{ .call = null, .fiber = &h.fiber, .at = null }, depth)) return false;
                }
                return pending;
            },
        }
    }

    /// Whether the wait at `depth`, which leads as `step` says, comes
    /// back to `me`, or to a fiber that blocks in a wait that does.
    fn through(w: *Walk, step: Step, depth: usize) bool {
        w.steps[depth] = step;
        if (step.fiber == w.me) {
            if (w.n == 0) {
                w.n = depth + 1;
                @memcpy(w.cycle[0..w.n], w.steps[0..w.n]);
            }
            return true;
        }
        // A fiber that runs the method a call waits on blocks in the wait
        // it published as it blocked; a task's fiber, in its own.
        const then = if (step.at) |h| h.blocked else step.fiber.blocked.load(.seq_cst) orelse return false;
        if (!w.see(.{ .fiber = .{ .f = step.fiber, .b = then } })) return false;
        return w.stuck(then, depth + 1);
    }

    /// Note what the walk read, when it still stands: false once the
    /// walk has read too much, or `s` already fails.
    fn see(w: *Walk, s: Seen) bool {
        if (w.n_seen == max_seen or !stands(s)) return false;
        w.seen[w.n_seen] = s;
        w.n_seen += 1;
        return true;
    }

    /// Whether all the walk read still stands.
    fn holds(w: *const Walk) bool {
        for (w.seen[0..w.n_seen]) |s| if (!stands(s)) return false;
        return true;
    }

    fn stands(s: Seen) bool {
        return switch (s) {
            .fiber => |x| x.f.blocked.load(.seq_cst) == x.b,
            .held => |x| x.held_by.load(.seq_cst) == x.h,
            .call => |c| !c.answered(c.msg),
            .task => |h| !h.done.over(),
        };
    }

    /// The cycle, as the methods that make it, from one running in an
    /// actor on it: each fiber's methods, outermost first, then the call
    /// it waits on, as `Bank.pay -> Ledger.post -> Bank.balance`, where
    /// `Bank.balance` waits on `Bank.pay`. A method named just before, as
    /// the call that waits on it, is not named again; a wait on a task is
    /// `a task`.
    fn describe(w: *const Walk, buf: []u8) []const u8 {
        var out: std.Io.Writer = .fixed(buf);
        const steps = w.cycle[0..w.n];
        const k = for (steps, 0..) |s, i| {
            if (s.at != null) break i;
        } else 0;
        out.writeAll("deadlock: these calls wait on each other, and none can go on: ") catch {};
        var names: Names = .{ .out = &out };
        names.methods(steps[k]);
        const start = names.last;
        for (1..steps.len + 1) |i| {
            const s = steps[(k + i) % steps.len];
            if (s.call) |c| {
                if (i < steps.len or !same(c, start)) names.add(c);
            } else names.task();
            if (i < steps.len) names.methods(s);
        }
        return out.buffered();
    }

    /// Names written in turn, with arrows between them.
    const Names = struct {
        out: *std.Io.Writer,
        last: ?*const Label = null,
        first: bool = true,

        /// The methods running on the fiber a step leads to, outermost
        /// first: from the one the step's call waits on, or every one
        /// for a task's. A task the fiber runs inline on the way
        /// (`Inline`) is `a task`, where it began among them, as it is
        /// when it runs on a fiber of its own.
        fn methods(n: *Names, s: Step) void {
            var list: [max_steps]*Held = undefined;
            var count: usize = 0;
            var at = s.fiber.held;
            while (at) |h| : (at = h.next) {
                if (count < list.len) {
                    list[count] = h;
                    count += 1;
                }
                if (h == s.at) break;
            }
            if (s.at == null) n.tasksAfter(s.fiber, null);
            while (count > 0) {
                count -= 1;
                n.add(list[count].doing);
                n.tasksAfter(s.fiber, list[count]);
            }
        }

        /// `a task` for each task `f` runs inline that began right after
        /// it took `held`, or with none held for null.
        fn tasksAfter(n: *Names, f: *Fiber, held: ?*Held) void {
            var k: usize = 0;
            var at = f.inline_top;
            while (at) |in| : (at = in.parent) {
                if (in.held == held) k += 1;
            }
            for (0..k) |_| n.task();
        }

        fn add(n: *Names, l: *const Label) void {
            if (n.last) |last| if (same(last, l)) return;
            n.arrow();
            if (l.slot) {
                n.out.print("a slot in {s}'s mailbox", .{l.actor}) catch {};
            } else n.out.print("{s}.{s}", .{ l.actor, l.method }) catch {};
            n.last = l;
        }

        fn task(n: *Names) void {
            n.arrow();
            n.out.writeAll("a task") catch {};
            n.last = null;
        }

        fn arrow(n: *Names) void {
            if (!n.first) n.out.writeAll(" -> ") catch {};
            n.first = false;
        }
    };

    fn same(a: ?*const Label, b: ?*const Label) bool {
        const x = a orelse return false;
        const y = b orelse return false;
        return x.slot == y.slot and std.mem.eql(u8, x.actor, y.actor) and std.mem.eql(u8, x.method, y.method);
    }
};

// -----------------------------------------------------------------------------
// Tasks
// -----------------------------------------------------------------------------

/// What a select (`tasks.selectArms`) waits on, in its fiber's frame:
/// claimed by the first arm that completes (`state` is its index plus
/// one), and the fiber to wake then.
pub const Select = struct {
    state: std.atomic.Value(u32) = .init(open),
    fiber: *Fiber,
    epoch: std.atomic.Value(u32) = .init(0),

    pub const open = 0;
    /// Claimed by the select itself, as it gives up.
    pub const gave_up = std.math.maxInt(u32);

    pub fn claim(sel: *Select, arm: u32) bool {
        return sel.state.cmpxchgStrong(open, arm + 1, .seq_cst, .seq_cst) == null;
    }

    pub fn wake(sel: *Select) void {
        _ = interrupt(sel.fiber, sel.epoch.load(.seq_cst), false);
    }
};

/// A one-shot completion: a task's end (`Header`), or an actor call's
/// answer (`tasks.Message`). One fiber may wait for it: it records itself
/// and the epoch of its wait, and marks the status `waited`; or, for a
/// select's arm, the select and the arm, and marks it `in_select`. What
/// finishes it marks it `ending`, wakes that waiter, if any, or claims
/// that select for the arm and wakes it, and only then marks it `ended`,
/// and the waiter goes on only once it reads `ended`, so the record it may
/// then free is no longer touched.
pub const Done = struct {
    status: std.atomic.Value(u8) = .init(running),
    /// The `*Fiber` of a wait, or the `*Select` of a watch.
    waiter: std.atomic.Value(?*anyopaque) = .init(null),
    /// The epoch of the wait, or the arm of the watch.
    epoch: std.atomic.Value(u32) = .init(0),

    const running = 0;
    const waited = 1;
    const in_select = 2;
    const ending = 3;
    const ended = 4;

    pub const finish = if (preempt) finishApart else finishIn;

    /// `finish` in a program built to be preempted: never inlined into
    /// the program's own code (`mustNotBeInCode`).
    noinline fn finishApart(d: *Done) void {
        finishIn(d);
    }

    fn finishIn(d: *Done) void {
        const was = d.status.swap(ending, .seq_cst);
        if (was == waited) {
            _ = interruptIn(@ptrCast(@alignCast(d.waiter.load(.seq_cst).?)), d.epoch.load(.seq_cst), false);
        } else if (was == in_select) {
            // The select stays until its `unwatch` reads `ended`.
            const sel: *Select = @ptrCast(@alignCast(d.waiter.load(.seq_cst).?));
            if (sel.claim(d.epoch.load(.seq_cst))) _ = interruptIn(sel.fiber, sel.epoch.load(.seq_cst), false);
        }
        d.status.store(ended, .seq_cst);
    }

    /// Whether it is finished, or finishing: for a deadlock's walk.
    pub fn over(d: *const Done) bool {
        return d.status.load(.seq_cst) >= ending;
    }

    /// Whether it is finished; while it is finishing, wait for that.
    pub fn isDone(d: *Done) bool {
        while (true) {
            const s = d.status.load(.seq_cst);
            if (s == ended) return true;
            if (s != ending) return false;
            std.atomic.spinLoopHint();
        }
    }

    /// Arm `arm` of `sel` waits for it (`tasks.EndArm`): what finishes it
    /// claims the select for that arm. Gives whether it is finished or
    /// finishing already, when it claims nothing. The select's fiber is
    /// its one waiter, for it holds what this is the end of; of two arms
    /// of one select on one end, the first is recorded.
    pub fn watch(d: *Done, sel: *Select, arm: u32) bool {
        const s = d.status.load(.seq_cst);
        if (s == in_select) return false;
        // A wait of the fiber's that a cancel or a deadline ended is still
        // recorded: taken back first, so what finishes it never reads the
        // select as that wait's fiber.
        if (s == waited) _ = d.status.cmpxchgStrong(waited, running, .seq_cst, .seq_cst);
        if (d.over()) return true;
        d.waiter.store(sel, .seq_cst);
        d.epoch.store(arm, .seq_cst);
        return d.status.cmpxchgStrong(running, in_select, .seq_cst, .seq_cst) != null;
    }

    /// Take a watch back, so what finishes it later claims nothing, and the
    /// next waiter, on any fiber, records itself afresh. While it is
    /// finishing, wait for that, so it is done with the select.
    pub fn unwatch(d: *Done) void {
        _ = d.status.cmpxchgStrong(in_select, running, .seq_cst, .seq_cst);
        _ = d.isDone();
    }

    /// Wait for it to finish, or, when `cancel` is given, for that flag
    /// to be set first, or for `deadline` to pass, when this gives false.
    pub const wait = if (preempt) waitApart else waitIn;

    /// `wait` in a program built to be preempted: never inlined into the
    /// program's own code (`mustNotBeInCode`).
    noinline fn waitApart(d: *Done, cancel: ?*const std.atomic.Value(bool), deadline: ?i96) bool {
        return waitIn(d, cancel, deadline);
    }

    inline fn waitIn(d: *Done, cancel: ?*const std.atomic.Value(bool), deadline: ?i96) bool {
        while (!d.isDone()) {
            if (cancel) |c| if (c.load(.seq_cst)) return false;
            if (deadline) |t| if (nowNs() >= t) return false;
            const e = beginWait(cancel != null);
            d.waiter.store(current().?, .seq_cst);
            d.epoch.store(e, .seq_cst);
            if (d.status.cmpxchgStrong(running, waited, .seq_cst, .seq_cst)) |s| {
                if (s != waited) continue;
            }
            if (cancel) |c| if (c.load(.seq_cst)) return false;
            commitWaitIn(e, deadline);
        }
        return true;
    }
};

/// What a task's waiter shares with the fiber that runs it: the task's
/// end (`Done`), whether it panicked, and how to free the record. The end
/// is published by the worker the fiber left for good (`end`), so the
/// record is never freed while the fiber still runs.
pub const Header = struct {
    fiber: Fiber,
    done: Done = .{},
    /// Set when the task panicked and ended where it stood, with no
    /// result (`abandon`).
    panicked: std.atomic.Value(bool) = .init(false),
    destroy: *const fn (*Header) void,

    /// The `destroy` of a record in its maker's frame (`frameRecord`), which
    /// its waiter never frees (`tasks.Task.release`).
    fn inFrame(_: *Header) void {
        unreachable;
    }

    /// Whether the task has ended: `Done`'s `ended`, after which whoever
    /// ran it touches its record no more.
    pub fn endedOf(f: *Fiber) bool {
        const h: *Header = @fieldParentPtr("fiber", f);
        return h.done.status.load(.seq_cst) == Done.ended;
    }

    pub fn end(f: *Fiber) void {
        const h: *Header = @fieldParentPtr("fiber", f);
        h.done.finish();
    }

    /// Wait for the task to end, or, when `cancel` is given, for that
    /// flag to be set first, or for `deadline` to pass, when this gives
    /// false.
    const waitEnd = if (preempt) waitEndApart else waitEndIn;

    noinline fn waitEndApart(h: *Header, cancel: ?*const std.atomic.Value(bool), task_cancel: ?*std.atomic.Value(bool), deadline: ?i96) bool {
        return waitEndIn(h, cancel, task_cancel, deadline);
    }

    fn waitEndIn(h: *Header, cancel: ?*const std.atomic.Value(bool), task_cancel: ?*std.atomic.Value(bool), deadline: ?i96) bool {
        if (h.done.isDone()) return true;
        // Not started, and next on this worker, with room on this stack:
        // run it here, on the waiter's own stack and fiber. A wait with a
        // deadline sleeps on its timer instead.
        if (deadline == null and h.fiber.sp == 0 and runHere(h, cancel, task_cancel)) return true;
        const b: Blocked = .{ .task = h };
        block(&b);
        defer unblock();
        {
            const w = me().?;
            // Not started, and next on this worker: run it now. A fiber in
            // the "run next" slot may also be one woken partway, which
            // goes on where it stopped instead. A wait with a deadline
            // sleeps on its timer instead.
            if (deadline == null and h.fiber.sp == 0) {
                if (nextHolds(w, &h.fiber)) {
                    handoff(w, h, cancel, .next);
                } else if (w.ring.lastIs(&h.fiber)) {
                    // Pushed from the slots to the ring by the tasks made
                    // after it and not stolen, it is the newest there, as
                    // a fork-join's halves are when waited for in turn:
                    // taken back, as Rayon's join pops its own deque.
                    handoff(w, h, cancel, .ring);
                }
            }
        }
        return Done.waitIn(&h.done, cancel, deadline);
    }
};

/// A task's record: its header and, once it has ended, its result.
pub fn Job(comptime T: type) type {
    return struct {
        header: Header,
        result: T = undefined,

        const Self = @This();

        /// Wait for the task to end and give its result. Waiting again
        /// gives the same result; the owner takes it once (`Task`). A
        /// task that panicked gave none: the panic passes to the waiter
        /// (`rt.passPanic`).
        pub fn join(self: *Self) T {
            _ = self.header.waitEnd(null, null, null);
            return self.taken();
        }

        /// The result of the task, which has ended; when it panicked
        /// instead, the panic passes on.
        pub fn taken(self: *Self) T {
            if (self.header.panicked.load(.seq_cst)) rt.passPanic();
            return self.result;
        }

        /// Wait for the task to end, unless the flag `cancel` is set
        /// or `deadline` passes first: whether it has ended. `task_cancel`
        /// is the flag a cancel of the task sets (`tasks.Control.canceled`),
        /// for the waiter's cancel to reach it while it runs on the
        /// waiter's stack (`runHere`, `passCancelDown`).
        pub fn waitEnd(self: *Self, cancel: ?*const std.atomic.Value(bool), task_cancel: ?*std.atomic.Value(bool), deadline: ?i96) bool {
            return self.header.waitEnd(cancel, task_cancel, deadline);
        }

        pub fn free(self: *Self) void {
            self.header.destroy(&self.header);
        }
    };
}

/// Hand this worker to the task of `h`, which has not started and is
/// next on it (in one of its "run next" slots, or the newest in its ring,
/// `from`): switch
/// straight to it, on its own stack, and straight back when it ends,
/// past the queues. The fiber waiting sleeps as it hands its worker over,
/// recorded as the task's waiter, so a task that stops on the way ends
/// the usual way and wakes it. A cancel that came before the wait began,
/// when `cancel` is given, leaves the task where it is.
fn handoff(w: *Worker, h: *Header, cancel: ?*const std.atomic.Value(bool), comptime from: enum { next, ring }) void {
    const waiter = w.current.?;
    const f = &h.fiber;
    pausePoint();
    const e = if (cancel != null) beginWait(true) else beginPlainWait(waiter);
    if (cancel) |c| if (c.load(.seq_cst)) return;
    // Taken by a worker with nothing else to do meanwhile: wait for it the
    // usual way.
    if (!(if (from == .next) takeFromNext(w, f) else w.ring.takeLast(f))) return;
    // Read on this thread, or by the worker that ends the task once it has
    // stopped and been woken elsewhere: every step of that hand-over is a
    // seq_cst read-modify-write or a queue's release and acquire, so these
    // stores need no fence of their own (an `xchg` each on x86).
    h.done.waiter.store(waiter, .monotonic);
    h.done.epoch.store(e, .monotonic);
    h.done.status.store(Done.waited, .release);
    // The waiter is marked asleep by the task, once this switch has saved
    // it (`fiberMain`), so no waker queues it while it still runs.
    f.handoff = waiter;
    f.handoff_epoch = e;
    prepare(w, f);
    spread(w);
    w.current = f;
    @atomicStore(u64, &w.ran, w.ran + 1, .monotonic);
    // A fiber taken back from the ring is one the worker's loop would
    // have run from there, after the waiter parked: the monitor counts
    // it so, and does not stop a fork-join that takes back its own
    // tasks for the work it spilled (`watchSlices`). One from a slot
    // goes on the waiter's count, so a fiber that makes tasks and waits
    // for each at once is stopped as one that computes.
    if (preempt and from == .ring) preOf(w).runs.store(preOf(w).runs.raw +% 1, .monotonic);
    // The waiter sleeps as it hands its worker over, which ends its burst
    // (`commitWaitIn`). Having taken back a task that is not a fork before
    // any other worker started it, it is quiet until it sleeps
    // (`wakeForMade`). The test is `noteStarted`'s: of the fibers queued
    // here and not started, the forks are the counted ones (`noteFork`).
    if (f.counted) {
        noteStarted(w, f);
        waiter.made.spills = 0;
    } else waiter.made = .{ .quiet = true };
    if (f.home != null) w.ran_pinned += 1;
    checkOffOwnStack(w);
    switchTo(&waiter.sp, f.sp);
    // Back: the task ended straight back here, or stopped and later ended
    // the usual way, or a cancel woke this fiber first.
    checkHome(waiter);
    const now = me().?;
    if (now.returned) |done| {
        now.returned = null;
        endStack(now, done);
        h.done.status.store(Done.ended, .release);
    } else {
        // The task stopped, or a cancel woke this fiber: it has slept, as
        // in any wait (`commitWaitIn`).
        waiter.made = .{};
        waiter.made_woke = 0;
        // Its own end then wakes its waiter the usual way, as the end of
        // any fiber that stopped does (`stopIn`): it may be on another
        // worker by then, and its waiter pinned to the one it left.
        waiter.handoff = null;
    }
}

/// One task a fiber runs on its own stack for a wait it is in
/// (`runHere`), in `runHere`'s frame: what the waiter had, given back as
/// the task ends, and the links a cancel passes down
/// (`passCancelDown`) and a panic walks up (`tasks.endInlineLevels`).
/// Only the fiber reads them, over frames live on its stack.
pub const Inline = struct {
    /// The level the waiter itself runs inline, or null for the fiber's
    /// own task; and the level inside this one, while one runs.
    parent: ?*Inline,
    child: ?*Inline = null,
    header: *Header,
    /// The waiter's cancel flag when its wait passes a cancel on to the
    /// task (`tasks.Task.waitInto`), and the task's own.
    waiter_cancel: ?*const std.atomic.Value(bool),
    task_cancel: ?*std.atomic.Value(bool),
    /// The waiter's state, all but its stack guard, which stays: an
    /// overflow faults in the guard of the stack the frames are on.
    state: rt.TaskState,
    held: ?*Held,
    home: ?*Worker,
};

/// Run the task of `h`, which has not started, on the waiter's own stack
/// and fiber, and give true once it has ended; or give false, having
/// claimed nothing, and the wait goes on as ever (`handoff`, or a park).
/// Only the task waited for, only while it is next on this worker (in a
/// "run next" slot, or the newest in the ring), and only when the room
/// left on this stack is at least what the task is promised on a stack of
/// its own (`roomFor`), so no stack runs short of its promise. A waiter canceled before the
/// wait passes the cancel on first, and the task then runs canceled.
///
/// The task's state is swapped into the waiter's fiber, which stays the
/// one running (`current`): a wait in the task is the fiber's, which
/// whatever ends it wakes; a deadlock's walk sees the innermost wait; and
/// the monitor and the pin see one fiber, counted as a handoff counts it. A signal may stop the task's
/// code and the fiber resume on another worker, so nothing read of this
/// worker before the call is used after it. Off in a deterministic run,
/// where the seed picks every fiber.
fn runHere(h: *Header, cancel: ?*const std.atomic.Value(bool), task_cancel: ?*std.atomic.Value(bool)) bool {
    // Only a fork, waited for by its maker (`task_record`): a task held in
    // a set, returned or stored is waited for as a fiber of its own.
    if (!h.fiber.fork) return false;
    if (deterministic.*) return false;
    if (builtin.is_test and test_no_inline) return false;
    if (cancel) |c| if (c.load(.monotonic)) return false;
    const w = me() orelse return false;
    const f = w.current orelse return false;
    if (!roomFor(f, &h.fiber)) return false;
    const from_ring = !takeFromNext(w, &h.fiber);
    if (from_ring and !w.ring.takeLast(&h.fiber)) return false;
    // Counted started, if it was counted queued, as a handoff counts it;
    // and one taken back from the ring as a fiber the worker's loop would
    // have run from there, after the waiter parked, so the monitor does
    // not stop a fork-join that takes back the work it spilled
    // (`watchSlices`). One from a slot stays on the waiter's count.
    noteStarted(w, &h.fiber);
    if (preempt and from_ring) preOf(w).runs.store(preOf(w).runs.raw +% 1, .monotonic);
    var in: Inline = .{ .parent = f.inline_top, .header = h, .waiter_cancel = cancel, .task_cancel = task_cancel, .state = f.state, .held = f.held, .home = f.home };
    h.fiber.host.store(f, .seq_cst);
    if (in.parent) |p| p.child = &in;
    f.inline_top = &in;
    f.state = .{ .stack_guard = in.state.stack_guard };
    // The task makes its own bursts, and wakes workers for what it makes,
    // as one handed the worker does, and the waiter has waited when it
    // ends (`endInline`, `handoff`). Read first, so the common run, with
    // no burst behind it, stores nothing.
    if (f.made != Made{}) {
        @branchHint(.unlikely);
        // In the fork's own record, which runs no fiber of its own.
        h.fiber.made = .{ .quiet = f.made.quiet, .quiet_below = f.made.quiet_below };
        f.made = .{ .quiet_below = h.fiber.made != Made{} };
    }
    // A cancel of the waiter that came after its look above: the task
    // starts canceled, as the waiter's wait would have passed it on.
    if (cancel) |c| if (c.load(.seq_cst)) if (task_cancel) |t| t.store(true, .seq_cst);
    h.fiber.run(&h.fiber);
    endInline(f, &in);
    // Its last access: nothing reads the record after, and the waiter
    // goes on as from a wait that read `ended`.
    h.done.status.store(Done.ended, .release);
    const on = me().?;
    @atomicStore(u64, &on.inlined, on.inlined + 1, .monotonic);
    return true;
}

/// Test only: set, a wait runs nothing inline, so a test reaches the
/// handoff behind it. Never compiled outside a test, so never in a split
/// build, and a plain variable rather than a cell.
var test_no_inline = false;

/// The task of the innermost level `in` of `f`'s inline runs has ended,
/// or panicked: give the waiter back what it had. Inline: a call here costs
/// every fork run so ten instructions (`runHere`).
pub inline fn endInline(f: *Fiber, in: *Inline) void {
    if (f.state.turns != null) {
        @branchHint(.unlikely);
        rt.endTurns(&f.state);
    }
    f.state = in.state;
    f.home = in.home;
    f.held = in.held;
    f.inline_top = in.parent;
    if (f.made != Made{}) {
        @branchHint(.unlikely);
        f.made = if (f.made.quiet_below) in.header.fiber.made else .{};
    }
    if (in.parent) |p| p.child = null;
    in.header.fiber.host.store(null, .seq_cst);
}

/// The task of the innermost level `in` of `f`'s inline runs panicked
/// and did not stop it (`tasks.endInlineLevels`): it ends so, as
/// `abandon` ends a fiber, and its waiter gets back what it had.
pub fn endInlinePanicked(f: *Fiber, in: *Inline) void {
    const h = in.header;
    h.panicked.store(true, .seq_cst);
    endInline(f, in);
    h.done.status.store(Done.ended, .release);
}

/// Whether the room left on `f`'s stack here is at least what the task
/// of `t` is promised on a stack of its own: what a dense stack gives, for
/// one that fits one (`Fiber.dense`), else the 64 MiB every task is
/// promised, `rt.task_stack_promise` (its own large stack gives up to 1
/// MiB more), which a large stack, `main`'s among them, keeps while its
/// fiber has used no more than `rt.task_stack_extra`. Each adds
/// `inline_slack` for the frames from here to the task's own. A stack the
/// runtime did not map, as on a target where code runs on the thread's
/// own stack, has none.
inline fn roomFor(f: *Fiber, t: *const Fiber) bool {
    const own = if (t.dense and dense.guard != 0) rt.dense_stride - dense.guard - std.heap.pageSize() else rt.task_stack_promise;
    const g = f.state.stack_guard;
    const at = @frameAddress();
    if (g.hi == 0 or at < g.hi or at - g.hi > g.len()) return false;
    return at - g.hi >= own + inline_slack;
}

/// The frames from `runHere` to a task's own, which the task's runner
/// has below it on a stack of its own too, at most.
const inline_slack: usize = 16 << 10;

/// Pass a cancel down the tasks `f` runs inline (`Fiber.cancel_below`),
/// from the outermost in: each whose waiter is canceled, and whose wait
/// passes a cancel on, is canceled, as that waiter's wait would have done.
/// Called by the fiber itself at a wait a cancel may end, and by a look at
/// its task's flag (`tasks.canceledHere`).
pub const passCancelDown = if (preempt) passCancelDownApart else passCancelDownIn;

/// `passCancelDown` in a program built to be preempted: never inlined
/// into the program's own code (`mustNotBeInCode`).
noinline fn passCancelDownApart(f: *Fiber) void {
    passCancelDownIn(f);
}

fn passCancelDownIn(f: *Fiber) void {
    f.cancel_below.store(false, .seq_cst);
    var base = f.inline_top orelse return;
    while (base.parent) |p| base = p;
    var at: ?*Inline = base;
    while (at) |in| : (at = in.child) {
        const c = in.waiter_cancel orelse continue;
        if (!c.load(.seq_cst)) continue;
        if (in.task_cancel) |t| t.store(true, .seq_cst);
    }
}

/// A task's record: its `Job`, an `Extra` it holds for the caller
/// (`tasks.zig` keeps a task's `Control` there), which `f` gets first,
/// and `f`'s arguments. On the heap (`spawn`), or in a slot of its
/// maker's frame (`frameRecord`, then `startAt`).
pub fn Record(comptime T: type, comptime Extra: type, comptime f: anytype, comptime Args: type) type {
    return struct {
        job: Job(T),
        extra: Extra = .{},
        args: Args,

        fn start(fiber: *Fiber) void {
            const h: *Header = @fieldParentPtr("fiber", fiber);
            const j: *Job(T) = @fieldParentPtr("header", h);
            const full: *@This() = @fieldParentPtr("job", j);
            j.result = @call(.auto, f, .{&full.extra} ++ full.args);
        }

        fn destroy(h: *Header) void {
            const j: *Job(T) = @fieldParentPtr("header", h);
            const full: *@This() = @fieldParentPtr("job", j);
            destroyRecord(@This(), full);
        }

        /// `destroy` in a program built to be preempted: never inlined
        /// into a task's waiter (`Job.free`), in the program's own code,
        /// since Zig's allocator, a leak-checked build's, takes a lock
        /// of its own, uncounted.
        noinline fn destroyApart(h: *Header) void {
            destroy(h);
        }

        /// The record, filled: `destroy` frees it, unless it lies in its
        /// maker's frame (`in_frame`), whose end lets it go.
        inline fn filled(args: Args, extra: Extra, dense_stack: bool, comptime fork: bool, comptime in_frame: bool) @This() {
            const destroys = if (in_frame) Header.inFrame else if (preempt) destroyApart else destroy;
            return .{ .job = .{ .header = .{ .fiber = .{ .run = start, .done = Header.end, .dense = dense_stack, .fork = fork }, .destroy = destroys } }, .extra = extra, .args = args };
        }
    };
}

/// Start `f(args...)` as a fiber, ready to run, and give its record,
/// and an `Extra` the record holds for the caller (`tasks.zig` keeps a
/// task's `Control` there), which `f` gets first. A `local` task, and the
/// fiber making it, are pinned to this worker (`pinHere`). A `fork` is
/// recorded on the fiber (`Fiber.fork`).
pub const spawn = if (preempt) spawnApart else spawnIn;

/// `spawn` in a program built to be preempted: never inlined into the
/// program's own code, and one call in all (`mustNotBeInCode`).
noinline fn spawnApart(comptime T: type, comptime Extra: type, comptime f: anytype, args: anytype, extra: Extra, local: bool, dense_stack: bool, comptime fork: bool) Spawned(T, Extra) {
    return spawnIn(T, Extra, f, args, extra, local, dense_stack, fork);
}

fn spawnIn(comptime T: type, comptime Extra: type, comptime f: anytype, args: anytype, extra: Extra, local: bool, dense_stack: bool, comptime fork: bool) Spawned(T, Extra) {
    const Full = Record(T, Extra, f, @TypeOf(args));
    if (!started.*) startWorkers();
    const full = createRecord(Full);
    claimRecord(@intFromPtr(full), @sizeOf(Full));
    // Written where it lies, field by field: a record built by a call
    // (`filled`) and then copied in was written twice, through the
    // stack (on pup's x86 a spawn took 5% more instructions and 15% more
    // L1 data misses).
    full.* = .{ .job = .{ .header = .{ .fiber = .{ .run = Full.start, .done = Header.end, .dense = dense_stack, .fork = fork }, .destroy = if (preempt) Full.destroyApart else Full.destroy } }, .extra = extra, .args = args };
    return startIn(Full, full, local, fork);
}

/// On Apple silicon with more than one worker: zero the whole cache lines
/// of a task's record about to be written, `[at, at + len)`, with
/// `dc zva`, which takes each line without reading it. A record comes
/// back from the maker's free list holding the lines the task's runner
/// last wrote, often on a core of the other cluster, and its fill, field
/// by field, read each of them back first, across the clusters: at ten
/// workers on an M5 (four performance cores, six efficiency cores, an L2
/// each), bench/tasks' spawn took 140 to 190 ns a spawn in most runs,
/// where it took 95 before the fill moved in place, and 100 to 120 with
/// this. With one worker the lines are this core's already, and the
/// zeroing would only cost (3 ns a spawn).
inline fn claimRecord(at: usize, len: usize) void {
    if (comptime !zva_target) return;
    if (!zva_64.* or workers_len.load(.monotonic) < 2) return;
    zeroLines(at, len);
}

/// Zero each whole 64-byte line in `[at, at + len)`, and nothing else:
/// only where `dc zva` zeroes 64-byte blocks and may be used (`zva_64`).
inline fn zeroLines(at: usize, len: usize) void {
    var p = std.mem.alignForward(usize, at, 64);
    const end = std.mem.alignBackward(usize, at + len, 64);
    while (p < end) : (p += 64) asm volatile ("dc zva, %[p]"
        :
        : [p] "r" (p),
        : .{ .memory = true });
}

/// Apple silicon, where `dc zva` may zero a task's record (`claimRecord`).
const zva_target = builtin.os.tag.isDarwin() and builtin.cpu.arch == .aarch64;

/// Whether this core's `dc zva` is allowed and zeroes 64 bytes
/// (DCZID_EL0: DZP clear, BS 4), read as the workers start
/// (`startWorkers`). A block of another size would zero past a record's
/// lines, so then none are zeroed.
var zva_64_var: bool = false;
const zva_64 = split.cell(&zva_64_var, "sched.zva_64");

fn zvaIs64() bool {
    if (comptime !zva_target) return false;
    const v = asm volatile ("mrs %[v], dczid_el0"
        : [v] "=r" (-> u64),
    );
    return v & 0x10 == 0 and v & 0xf == 4;
}

/// A record of `f(args...)`, filled and not yet started, for a slot of
/// its maker's frame (the storage fact `task_record`): a fork's. Plain
/// stores, which the slot takes where it lies; `startAt` starts it there.
pub inline fn frameRecord(comptime T: type, comptime Extra: type, comptime f: anytype, args: anytype, extra: Extra, dense_stack: bool) Record(T, Extra, f, @TypeOf(args)) {
    return Record(T, Extra, f, @TypeOf(args)).filled(args, extra, dense_stack, true, true);
}

/// Start the fork whose record `full` lies in its maker's frame
/// (`frameRecord`), as `spawn` starts one on the heap. Its `Job.free` frees
/// nothing (`Header.inFrame`): the frame's end lets it go, once its
/// waiter has read `Done`'s `ended` (`tasks.Task.release`).
pub const startAt = if (preempt) startAtApart else startAtIn;

/// `startAt` in a program built to be preempted: never inlined into the
/// program's own code (`mustNotBeInCode`).
noinline fn startAtApart(full: anytype, local: bool) Spawned(@TypeOf(full.job.result), @TypeOf(full.extra)) {
    return startAtIn(full, local);
}

fn startAtIn(full: anytype, local: bool) Spawned(@TypeOf(full.job.result), @TypeOf(full.extra)) {
    if (!started.*) startWorkers();
    return startIn(@TypeOf(full.*), full, local, true);
}

inline fn startIn(comptime Full: type, full: *Full, local: bool, comptime fork: bool) Spawned(@TypeOf(full.job.result), @TypeOf(full.extra)) {
    const Extra = @TypeOf(full.extra);
    // An `Extra` that names its task's fiber is given it, for a cancel to
    // reach the fiber's wait (`interruptForCancel`), and one that records
    // its task somewhere does so before the task can run (`made`).
    if (@hasField(Extra, "fiber")) full.extra.fiber = &full.job.header.fiber;
    if (@hasDecl(Extra, "made")) full.extra.made();
    if (local) full.job.header.fiber.home = pinHereIn();
    // A task that is not a fork wakes through `wakeMade` called, not pasted
    // in: inlined, the wake made `spawn` five times its size and left the
    // ring's push and `notifyNew` as calls of their own (on pup's x86 a
    // spawn took 5% more instructions).
    if (fork) wakeQueued(&full.job.header.fiber, .fork) else @call(.never_inline, wakeMade, .{&full.job.header.fiber});
    return .{ .job = &full.job, .extra = &full.extra };
}

/// Start `f(args...)` as a fiber no one waits for: its record frees
/// itself once the fiber has ended (an actor's runner, `tasks.Actor`).
pub const spawnDetached = if (preempt) spawnDetachedApart else spawnDetachedIn;

/// `spawnDetached` in a program built to be preempted: never inlined
/// into the program's own code (`mustNotBeInCode`).
noinline fn spawnDetachedApart(comptime f: anytype, args: anytype) void {
    return spawnDetachedIn(f, args);
}

fn spawnDetachedIn(comptime f: anytype, args: anytype) void {
    const Args = @TypeOf(args);
    const Full = struct {
        fiber: Fiber,
        args: Args,

        fn start(fiber: *Fiber) void {
            const full: *@This() = @fieldParentPtr("fiber", fiber);
            @call(.auto, f, full.args);
        }

        fn end(fiber: *Fiber) void {
            const full: *@This() = @fieldParentPtr("fiber", fiber);
            destroyRecord(@This(), full);
        }
    };
    if (!started.*) startWorkers();
    const full = createRecord(Full);
    full.* = .{ .fiber = .{ .run = Full.start, .done = Full.end }, .args = args };
    wakeIn(&full.fiber);
}

/// Whether a task's record is a block of Rig's own allocator
/// (`alloc.zig`), as the program's values are in a build that is not
/// leak-checked: the heap of the thread that makes the task hands it
/// out with no lock and no system call, and the thread that frees it,
/// often another, gives it back to that heap. A leak-checked build, a
/// debug one, takes it from Zig's allocator, outside the checker's
/// count.
const own_records = builtin.optimize != .debug;

/// A new record of a task, an `R`, its bytes unwritten.
inline fn createRecord(comptime R: type) *R {
    if (!own_records) return std.heap.smp_allocator.create(R) catch rt.oom();
    // Aligned as an `R` (`allocRecord`): cast with no check.
    const p = rt.fast_alloc.allocRecord(@sizeOf(R), comptime .of(R)) orelse rt.oom();
    return @ptrCast(p);
}

/// Free `r`, a record `createRecord` made, on any thread.
inline fn destroyRecord(comptime R: type, r: *R) void {
    if (!own_records) return std.heap.smp_allocator.destroy(r);
    rt.fast_alloc.freeRecord(@ptrCast(r), @sizeOf(R), comptime .of(R));
}

/// What `spawn` gives: the task's record, and the `Extra` in it.
pub fn Spawned(comptime T: type, comptime Extra: type) type {
    return struct { job: *Job(T), extra: *Extra };
}

// -----------------------------------------------------------------------------
// Stacks
// -----------------------------------------------------------------------------

/// A fiber's stack: `guard` bytes of inaccessible address space at
/// `base`, then the stack, then one inaccessible page.
pub const Stack = struct {
    base: usize,
    guard: usize,
    len: usize,

    /// Whether it lies in a reservation of dense stacks (`takeDense`):
    /// only those are shorter than a large stack.
    fn isDense(s: Stack) bool {
        return s.len < rt.task_stack_size;
    }

    fn top(s: Stack) usize {
        return s.base + s.guard + s.len - rt.unwind_headroom;
    }
};

/// The size of a block a task holds only while it works, as an HTTP
/// connection holds its buffers while it reads and answers a request
/// (`net.Conn`), and gives back while it waits.
pub const block_size = 16 * 1024;

/// How many blocks a worker keeps for the next; one more goes back to the
/// system, so a burst of work leaves no memory behind once it ends.
const keep_blocks = 64;

const FreeBlock = struct { next: ?*FreeBlock };

/// A block of `block_size` bytes: one this worker kept, or a new one from
/// the system.
pub const takeBlock = if (preempt) takeBlockApart else takeBlockIn;

/// `takeBlock` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn takeBlockApart() *[block_size]u8 {
    return takeBlockIn();
}

fn takeBlockIn() *[block_size]u8 {
    if (me()) |w| if (w.blocks) |b| {
        w.blocks = b.next;
        w.block_count -= 1;
        return @ptrCast(b);
    };
    return std.heap.page_allocator.create([block_size]u8) catch rt.oom();
}

/// Give back a block `takeBlock` gave: this worker keeps it, or the
/// system has it back.
pub const giveBlock = if (preempt) giveBlockApart else giveBlockIn;

/// `giveBlock` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn giveBlockApart(given: *[block_size]u8) void {
    return giveBlockIn(given);
}

fn giveBlockIn(given: *[block_size]u8) void {
    if (me()) |w| if (w.block_count < keep_blocks) {
        const b: *FreeBlock = @ptrCast(@alignCast(given));
        b.next = w.blocks;
        w.blocks = b;
        w.block_count += 1;
        return;
    };
    std.heap.page_allocator.destroy(given);
}

fn freeBlocks(w: *Worker) void {
    while (w.blocks) |b| {
        w.blocks = b.next;
        const kept: *[block_size]u8 = @ptrCast(@alignCast(b));
        std.heap.page_allocator.destroy(kept);
    }
    w.block_count = 0;
}

/// A free stack's link in its worker's list, kept in the stack itself, in
/// the room left at its top (`rt.unwind_headroom`): on the page the next
/// fiber's first frame touches anyway, so a free stack holds no page a
/// fiber would not.
const FreeStack = struct { stack: Stack, next: ?*FreeStack };

/// One class of a worker's stacks: those it keeps free, linked through
/// the stacks themselves, and those of its last reservation no fiber has
/// run on yet, `fresh_left` of them from `fresh_next` up.
const StackList = struct {
    free: ?*FreeStack = null,
    free_count: u32 = 0,
    fresh_next: usize = 0,
    fresh_left: u32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(FreeStack) <= rt.unwind_headroom);
}

/// How many stacks a worker keeps free on its own list. Past that, it
/// moves `spare_batch` of them to the spare list all workers share
/// (`Spare`), from which a worker with none takes a batch back before it
/// maps new ones.
const keep_free = 32;

/// How many free stacks the spare list keeps for each worker once the
/// workers are idle: with `keep_free`, at most 64 a worker, the rest
/// returned to the system (`trimSpare`).
const spare_per_worker = 32;

/// How many stacks past `spare_per_worker` a worker the spare list holds
/// before the worker that gives it more trims it at once, not when it is
/// next idle.
const spare_over = 1024;

/// How many stacks move between a worker's list and the spare list at once.
const spare_batch = 16;

/// The free stacks no worker holds, linked as a worker's are. A burst of
/// tasks ends with more free stacks than any worker keeps, often on other
/// workers than the ones that mapped them. Returning each to the system
/// as its fiber ends flushed the TLB of every core running the program,
/// once a stack. Here they wait until a worker is idle, which returns the
/// surplus in address order, a run of neighbouring stacks (`chunk`) in
/// one call and one flush.
const Spare = struct {
    lock: SpinLock align(std.atomic.cache_line) = .{},
    head: ?*FreeStack = null,
    /// Written under the lock; read without it to skip the lock when the
    /// list has nothing to give or nothing to trim.
    count: std.atomic.Value(u32) = .init(0),
};
var spare_var: Spare = .{};
const spare = split.cell(&spare_var, "sched.spare");
var dense_spare_var: Spare = .{};
const dense_spare = split.cell(&dense_spare_var, "sched.dense_spare");

/// How many stacks one reservation of address space holds.
const chunk = 16;

/// A stack to run a fiber on: one a fiber that ended on this worker
/// left, or the next of its last reservation, or the first of a new
/// one. The stacks of a reservation stay untouched until a fiber runs on
/// each, so they hold no page, nor the table that would map it.
fn takeStack() Stack {
    return takeStackOn(me());
}

/// `takeStack` for a thread whose worker, `w`, is known.
fn takeStackOn(w: ?*Worker) Stack {
    const guard = rt.task_guard;
    const len = rt.task_stack_size;
    const span = guard + len + std.heap.pageSize();
    if (w) |x| {
        if (x.stacks.free == null and spare.count.load(.monotonic) != 0) takeSpare(&x.stacks, spare);
        if (x.stacks.free) |n| {
            x.stacks.free = n.next;
            x.stacks.free_count -= 1;
            return n.stack;
        }
        if (x.stacks.fresh_left > 0) {
            const b = x.stacks.fresh_next;
            x.stacks.fresh_next += span;
            x.stacks.fresh_left -= 1;
            return .{ .base = b, .guard = guard, .len = len };
        }
    }
    const count: usize = if (w != null) chunk else 1;
    const base = mapStacks(count) orelse rt.oom();
    if (w) |x| {
        x.stacks.fresh_next = base + span;
        x.stacks.fresh_left = @intCast(count - 1);
    }
    return .{ .base = base, .guard = guard, .len = len };
}

/// Reserve `count` stacks side by side, each with its guard below it,
/// untouched; the first one's base, or null when the system refuses.
fn mapStacks(count: usize) ?usize {
    const guard = rt.task_guard;
    const len = rt.task_stack_size;
    const span = guard + len + std.heap.pageSize();
    const got = std.posix.mmap(null, span * count, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch return null;
    const base = @intFromPtr(got.ptr);
    rt.fast_alloc.keepSmall(base, span * count);
    for (0..count) |i| {
        const b = base + i * span;
        if (std.posix.errno(std.posix.system.mprotect(@ptrFromInt(b + guard), len, .{ .READ = true, .WRITE = true })) != .SUCCESS) {
            std.posix.munmap(got);
            return null;
        }
    }
    return base;
}

/// Give `v` a first reservation of `chunk` stacks (`mapStacks`) before
/// its first fiber needs one, unless it holds some already. One the
/// system refuses is left for `takeStack` to map as the worker needs it.
fn mapFirstStacks(v: *Worker) void {
    if (v.stacks.free != null or v.stacks.fresh_left != 0) return;
    if (builtin.is_test and map_fails_for_test) return;
    v.stacks.fresh_next = mapStacks(chunk) orelse return;
    v.stacks.fresh_left = chunk;
}

/// Test only: every first reservation (`mapFirstStacks`) fails.
var map_fails_for_test = false;

/// Keep a stack a fiber has finished with, for the next on `w`, or
/// return it to the system when `w` keeps enough, or always in a build
/// that sanitizes (`RIG_SANITIZE=1`), so a late write into it faults.
fn releaseStack(w: *Worker, s: Stack) void {
    if (s.isDense()) return releaseDense(w, s);
    if (rt.sanitize) return unmapStack(s);
    if (w.stacks.free_count >= keep_free and giveSpare(&w.stacks, spare) > spareKept() + spare_over) trimSpare();
    const n: *FreeStack = @ptrFromInt(s.base + s.guard + s.len - @sizeOf(FreeStack));
    n.* = .{ .stack = s, .next = w.stacks.free };
    w.stacks.free = n;
    w.stacks.free_count += 1;
}

/// Move `spare_batch` of the free stacks of `l` to the spare list `sp`,
/// and give how many it then holds.
fn giveSpare(l: *StackList, sp: *Spare) u32 {
    var last = l.free.?;
    for (1..spare_batch) |_| last = last.next.?;
    const first = l.free.?;
    l.free = last.next;
    l.free_count -= spare_batch;
    sp.lock.lock();
    defer sp.lock.unlock();
    last.next = sp.head;
    sp.head = first;
    const n = sp.count.raw + spare_batch;
    sp.count.store(n, .monotonic);
    return n;
}

/// How many free stacks the spare list keeps.
fn spareKept() u32 {
    return @intCast(spare_per_worker * workersNow().len);
}

/// Return the spare list's stacks past `spareKept` to the system, in
/// address order, each run of neighbouring stacks in one call: as a
/// worker goes idle (`loop`), or as a burst passes `spare_over`.
fn trimSpare() void {
    const sp = spare;
    const kept = spareKept();
    sp.lock.lock();
    var list = sp.head;
    const n = sp.count.raw;
    sp.head = null;
    sp.count.store(0, .monotonic);
    sp.lock.unlock();
    if (n <= kept) return putSpare(sp, list, n);
    list = sortStacks(list, n);
    const span = rt.task_guard + rt.task_stack_size + std.heap.pageSize();
    var left = n - kept;
    while (left > 0) {
        const lo = list.?.stack.base;
        var hi = lo + span;
        var taken: u32 = 1;
        var rest = list.?.next;
        // Each link lives in its stack: read before the run is unmapped.
        while (taken < left) : (taken += 1) {
            const r = rest orelse break;
            if (r.stack.base != hi) break;
            hi += span;
            rest = r.next;
        }
        std.posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(lo))[0 .. hi - lo]);
        list = rest;
        left -= taken;
    }
    putSpare(sp, list, kept);
}

/// Put `n` stacks, linked from `list`, back on the spare list.
fn putSpare(sp: *Spare, list: ?*FreeStack, n: u32) void {
    const first = list orelse return;
    var last = first;
    while (last.next) |x| last = x;
    sp.lock.lock();
    defer sp.lock.unlock();
    last.next = sp.head;
    sp.head = first;
    sp.count.store(sp.count.raw + n, .monotonic);
}

/// The `n` free stacks of `list`, in address order: a merge sort of the
/// links in place, bottom up, in runs of 1, 2, 4 and on, so its frame is
/// fixed and the worker's stack it runs on is bounded (no recursion).
fn sortStacks(list: ?*FreeStack, n: u32) ?*FreeStack {
    var head = list;
    var width: usize = 1;
    while (width < n) : (width *= 2) {
        var rest = head;
        var tail: *?*FreeStack = &head;
        while (rest) |a| {
            const b = cutAfter(a, width);
            rest = if (b) |x| cutAfter(x, width) else null;
            tail = mergeStacks(tail, a, b);
        }
    }
    return head;
}

/// End the run of `k` free stacks that starts at `first`, and give the
/// stack after it.
fn cutAfter(first: *FreeStack, k: usize) ?*FreeStack {
    var last = first;
    for (1..k) |_| last = last.next orelse return null;
    const after = last.next;
    last.next = null;
    return after;
}

/// Merge the address-ordered runs `a` and `b` into `tail.*`, and give the
/// link after the merged run's last stack.
fn mergeStacks(tail_in: *?*FreeStack, a_in: ?*FreeStack, b_in: ?*FreeStack) *?*FreeStack {
    var tail = tail_in;
    var a = a_in;
    var b = b_in;
    while (a != null and b != null) {
        const take_a = a.?.stack.base < b.?.stack.base;
        const x = if (take_a) a.? else b.?;
        if (take_a) a = x.next else b = x.next;
        tail.* = x;
        tail = &x.next;
    }
    tail.* = if (a != null) a else b;
    while (tail.*) |x| tail = &x.next;
    return tail;
}

/// Take up to `spare_batch` stacks from the spare list `sp` for `l`, which
/// has none of its own.
fn takeSpare(l: *StackList, sp: *Spare) void {
    sp.lock.lock();
    defer sp.lock.unlock();
    var n: u32 = 0;
    while (n < spare_batch) : (n += 1) {
        const got = sp.head orelse break;
        sp.head = got.next;
        got.next = l.free;
        l.free = got;
    }
    sp.count.store(sp.count.raw - n, .monotonic);
    l.free_count += n;
}

/// Return the spare list's stacks to the system, as the scheduler ends.
fn freeSpare() void {
    const sp = spare;
    while (sp.head) |n| {
        sp.head = n.next;
        unmapStack(n.stack);
    }
    sp.count.store(0, .monotonic);
}

// Dense stacks: tasks with no recursion and no call through a pointer
// (`Fiber.dense`) take a stack close beside the others of its reservation,
// so they share page tables, under a guard sized from the executable's own
// frames (`rt.denseGuard`). A fault in the guard is a stack overflow, as
// on a large stack.

/// How many dense stacks a worker reserves at a time.
const dense_chunk = 32;

/// The address space one mapping of dense stacks holds.
const dense_region: usize = 64 << 30;

/// Where a region's stacks begin: a page table's reach on arm64, so a
/// chunk fills tables whole.
const dense_align: usize = 32 << 20;

const Dense = struct {
    /// On a cache line of its own with the fields below (`OnLine`).
    lock: SpinLock align(std.atomic.cache_line) = .{},
    /// The guard (`rt.denseGuard`), read as the scheduler starts; 0 for
    /// no dense stacks.
    guard: usize = 0,
    /// The part of the current region not yet handed out.
    next: usize = 0,
    end: usize = 0,
    /// The bases of stacks returned to the system whose addresses are
    /// kept, under `lock`. Not linked through the stacks, whose pages are
    /// gone (`trimDense`).
    cold: std.ArrayList(usize) = .empty,
};
var dense_var: Dense = .{};
const dense = split.cell(&dense_var, "sched.dense");

/// A worker's dense stacks, each list on a cache line of its own, and
/// kept out of `Worker`: where its fields fall on their lines is what the
/// scheduler's speed depends on, and Zig lays them out.
const DenseList = struct { list: StackList align(std.atomic.cache_line) = .{} };
var dense_lists_var: [max_workers]DenseList = @splat(.{});
const dense_lists = split.cell(&dense_lists_var, "sched.dense_lists");

/// The dense stacks `w` keeps.
fn denseOf(w: *Worker) *StackList {
    const i = (@intFromPtr(w) - @intFromPtr(all_workers.*.ptr)) / @sizeOf(Worker);
    return &dense_lists[i].list;
}

/// Read the guard the executable holds, as the scheduler starts.
fn openDense() void {
    dense.guard = rt.denseGuard();
}

/// The dense stack at `base`.
fn denseAt(base: usize) Stack {
    return .{ .base = base, .guard = dense.guard, .len = rt.dense_stride - dense.guard - std.heap.pageSize() };
}

/// A dense stack for a fiber on `x`, or null for a large one: in a program
/// with no guard, or out of address space. As `takeStack`,
/// but the reservation is shared and never returned to the system.
fn takeDense(x: *Worker) ?Stack {
    if (dense.guard == 0) return null;
    const l = denseOf(x);
    if (l.free == null and dense_spare.count.load(.monotonic) != 0) takeSpare(l, dense_spare);
    if (l.free) |n| {
        l.free = n.next;
        l.free_count -= 1;
        return n.stack;
    }
    if (l.fresh_left == 0) {
        @branchHint(.unlikely);
        if (takeCold(l)) |s| return s;
        if (!reserveDense(l)) return null;
    }
    const b = l.fresh_next;
    l.fresh_next += rt.dense_stride;
    l.fresh_left -= 1;
    return writableDense(denseAt(b));
}

/// A dense stack whose pages went back (`trimDense`), and up to
/// `spare_batch - 1` more for the list `l`, so workers meet at the lock
/// once a batch and not once a stack. Null when there are none. Linking
/// one touches its top page, which its fiber would touch first anyway.
noinline fn takeCold(l: *StackList) ?Stack {
    var batch: [spare_batch]usize = undefined;
    dense.lock.lock();
    const n = @min(batch.len, dense.cold.items.len);
    const from = dense.cold.items.len - n;
    @memcpy(batch[0..n], dense.cold.items[from..]);
    dense.cold.items.len = from;
    dense.lock.unlock();
    if (n == 0) return null;
    for (batch[1..n]) |base| {
        const s = denseAt(base);
        const n2: *FreeStack = @ptrFromInt(s.base + s.guard + s.len - @sizeOf(FreeStack));
        n2.* = .{ .stack = s, .next = l.free };
        l.free = n2;
        l.free_count += 1;
    }
    return denseAt(batch[0]);
}

/// Give the list `l` a chunk of new dense stacks, mapping a region when the last
/// is used up. False when no region can be reserved.
noinline fn reserveDense(l: *StackList) bool {
    const size = dense_chunk * rt.dense_stride;
    dense.lock.lock();
    if (dense.end - dense.next < size) {
        const got = std.posix.mmap(null, dense_region, .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch {
            dense.lock.unlock();
            return false;
        };
        rt.fast_alloc.keepSmall(@intFromPtr(got.ptr), dense_region);
        dense.next = std.mem.alignForward(usize, @intFromPtr(got.ptr), dense_align);
        dense.end = @intFromPtr(got.ptr) + dense_region;
    }
    const base = dense.next;
    dense.next += size;
    dense.lock.unlock();
    l.fresh_next = base;
    l.fresh_left = dense_chunk;
    return true;
}

/// Make the dense stack `s` writable, as it is first handed out, so a
/// chunk's stacks no task uses take no system call.
fn writableDense(s: Stack) Stack {
    if (std.posix.errno(std.posix.system.mprotect(@ptrFromInt(s.base + s.guard), s.len, .{ .READ = true, .WRITE = true })) != .SUCCESS) rt.oom();
    return s;
}

/// Keep a dense stack a fiber has finished with, as `releaseStack`. A
/// build that sanitizes makes it inaccessible and never uses it again, so
/// a late write into it faults.
fn releaseDense(w: *Worker, s: Stack) void {
    if (rt.sanitize) return retireDense(s);
    const l = denseOf(w);
    if (l.free_count >= keep_free and giveSpare(l, dense_spare) > spareKept() + spare_over) trimDense();
    const n: *FreeStack = @ptrFromInt(s.base + s.guard + s.len - @sizeOf(FreeStack));
    n.* = .{ .stack = s, .next = l.free };
    l.free = n;
    l.free_count += 1;
}

/// Make the dense stack `s` inaccessible for good, so a late write into it
/// faults. Its address is not used again.
fn retireDense(s: Stack) void {
    _ = std.posix.system.mprotect(@ptrFromInt(s.base + s.guard), s.len, .{});
}

/// Return the pages of the dense spare list's stacks past `spareKept` to
/// the system, in address order, each run in one call, as `trimSpare`.
/// Their addresses stay reserved, and wait on `Dense.cold`: their links
/// went with their pages.
noinline fn trimDense() void {
    const sp = dense_spare;
    const kept = spareKept();
    sp.lock.lock();
    const list = sp.head;
    const n = sp.count.raw;
    sp.head = null;
    sp.count.store(0, .monotonic);
    sp.lock.unlock();
    trimDenseList(sp, list, n, kept);
}

/// `trimDense` of the `n` stacks of `list`, keeping `kept`.
fn trimDenseList(sp: *Spare, first: ?*FreeStack, n: u32, kept: u32) void {
    var list = first;
    if (n <= kept) return putSpare(sp, list, n);
    var left = n - kept;
    list = sortStacks(list, n);
    var returned: u32 = 0;
    while (left > 0) {
        const lo = list.?.stack.base;
        var hi = lo + rt.dense_stride;
        var taken: u32 = 1;
        var rest = list.?.next;
        // Each link lives in its stack: read before the run's pages go.
        while (taken < left) : (taken += 1) {
            const r = rest orelse break;
            if (r.stack.base != hi) break;
            hi += rt.dense_stride;
            rest = r.next;
        }
        // The pages go first: the moment an address is on the list another
        // worker may take it and run on it, and Linux wipes what is
        // advised at once. Room and the addresses under one hold of the
        // lock: another worker trims too, and room made apart from them
        // is shared.
        adviseFree(lo, hi - lo);
        dense.lock.lock();
        const room = dense.cold.ensureUnusedCapacity(std.heap.smp_allocator, taken);
        if (room) |_| {
            var b = lo;
            while (b < hi) : (b += rt.dense_stride) dense.cold.appendAssumeCapacity(b);
        } else |_| {}
        dense.lock.unlock();
        room catch rt.oom();
        list = rest;
        left -= taken;
        returned += taken;
    }
    putSpare(sp, list, n - returned);
}

/// Give the pages of `[at, at + len)` back to the system and keep the
/// addresses.
fn adviseFree(at: usize, len: usize) void {
    const advice: u32 = if (builtin.os.tag == .macos) 7 else std.posix.MADV.DONTNEED; // MADV_FREE_REUSABLE
    _ = std.posix.system.madvise(@ptrFromInt(at), len, advice);
}

fn unmapStack(s: Stack) void {
    std.posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(s.base))[0 .. s.guard + s.len + std.heap.pageSize()]);
}

// -----------------------------------------------------------------------------
// Switching
// -----------------------------------------------------------------------------

/// The registers a call keeps, saved on the stack being left: on aarch64
/// x19..x30 and d8..d15, 160 bytes; on x86_64 rbx, rbp and r12..r15
/// under the return address.
const saved_bytes = switch (builtin.target.cpu.arch) {
    .aarch64 => 160,
    .x86_64 => 7 * 8,
    else => @compileError("rig: the scheduler runs on aarch64 and x86_64"),
};

/// Save the registers a call keeps on the stack running, store its
/// stack pointer in `from`, and resume the stack at `to`: the fiber or
/// the worker that saved it there, which returns from its own
/// `switchTo` (or, new, starts at `fiberStartNaked`). An x86_64
/// instruction that writes memory names its size (`movq`), as Zig's own
/// x86_64 assembler, which builds debug code, requires.
fn switchNaked() callconv(.naked) void {
    switch (builtin.target.cpu.arch) {
        .aarch64 => asm volatile (
            \\ sub sp, sp, #160
            \\ stp x19, x20, [sp, #0]
            \\ stp x21, x22, [sp, #16]
            \\ stp x23, x24, [sp, #32]
            \\ stp x25, x26, [sp, #48]
            \\ stp x27, x28, [sp, #64]
            \\ stp x29, x30, [sp, #80]
            \\ stp d8, d9, [sp, #96]
            \\ stp d10, d11, [sp, #112]
            \\ stp d12, d13, [sp, #128]
            \\ stp d14, d15, [sp, #144]
            \\ mov x2, sp
            \\ str x2, [x0]
            \\ mov sp, x1
            \\ ldp x19, x20, [sp, #0]
            \\ ldp x21, x22, [sp, #16]
            \\ ldp x23, x24, [sp, #32]
            \\ ldp x25, x26, [sp, #48]
            \\ ldp x27, x28, [sp, #64]
            \\ ldp x29, x30, [sp, #80]
            \\ ldp d8, d9, [sp, #96]
            \\ ldp d10, d11, [sp, #112]
            \\ ldp d12, d13, [sp, #128]
            \\ ldp d14, d15, [sp, #144]
            \\ add sp, sp, #160
            \\ ret
        ),
        .x86_64 => asm volatile (
            \\ push %%rbp
            \\ push %%rbx
            \\ push %%r12
            \\ push %%r13
            \\ push %%r14
            \\ push %%r15
            \\ movq %%rsp, (%%rdi)
            \\ mov %%rsi, %%rsp
            \\ pop %%r15
            \\ pop %%r14
            \\ pop %%r13
            \\ pop %%r12
            \\ pop %%rbx
            \\ pop %%rbp
            \\ ret
        ),
        else => unreachable,
    }
}

/// Where a new fiber's first switch lands: the registers its frame was
/// made with hold the fiber (x19, rbx) and `fiberMain` (x20, r12). It
/// enters `fiberMain`, which never returns, with no frame and no return
/// address above it, so a stack trace's walk ends there.
fn fiberStartNaked() callconv(.naked) void {
    switch (builtin.target.cpu.arch) {
        .aarch64 => asm volatile (
            \\ mov x0, x19
            \\ mov x29, xzr
            \\ mov x30, xzr
            \\ br x20
        ),
        .x86_64 => asm volatile (
            \\ mov %%rbx, %%rdi
            \\ xorl %%ebp, %%ebp
            \\ andq $-16, %%rsp
            \\ pushq $0
            \\ jmp *%%r12
        ),
        else => unreachable,
    }
}

const SwitchFn = *const fn (from: *usize, to: usize) callconv(.c) void;

/// `switchNaked` as a function to call. The empty `asm` hides which
/// function the pointer names, so no optimizer inlines the naked body,
/// which takes its arguments in registers only a call sets.
fn switchTo(from: *usize, to: usize) void {
    var f: SwitchFn = @ptrCast(&switchNaked);
    asm volatile (""
        : [f] "+r" (f),
    );
    f(from, to);
}

/// A fiber's body: its `run`, then back to its worker for good, which
/// publishes its end (`runFiber`).
fn fiberMain(f: *Fiber) callconv(.c) noreturn {
    // Handed a worker: the fiber that handed it over has switched away, so
    // mark it asleep; when a cancel woke it first, queue it, and end the
    // usual way.
    if (f.handoff) |back| {
        const e = f.handoff_epoch;
        if (!movePlain(back, e, Wait.about, Wait.asleep)) {
            const about = back.wait.word.load(.seq_cst);
            const asleep_now = Wait.epochOf(about) == e and about & Wait.states == Wait.about and
                back.wait.word.cmpxchgStrong(about, (about & ~Wait.states) | Wait.asleep, .seq_cst, .seq_cst) == null;
            if (!asleep_now) {
                f.handoff = null;
                wake(back);
            }
        }
    }
    f.run(f);
    if (f.state.turns != null) {
        @branchHint(.unlikely);
        rt.endTurns(&f.state);
    }
    finishFiber(f, meAtEnd());
}

/// End the running fiber `f` for good: back to its worker, which
/// publishes its end (`runFiber`), or to the fiber that handed it the
/// worker. A fiber that panicked ends so too, its frames left as they
/// were (`abandon`). Inline: a call here costs every task's end several
/// nanoseconds (`bench/tasks` chain).
inline fn finishFiber(f: *Fiber, here: ?*Worker) noreturn {
    f.finished = true;
    const w = here.?;
    // Handed over and never stopped: straight back to the fiber that
    // handed it over, which finishes it (`handoff`), unless a cancel has
    // woken that fiber already, when this one ends the usual way.
    if (f.handoff) |back| {
        f.handoff = null;
        if (claim(back, f.handoff_epoch)) {
            w.returned = f;
            w.current = back;
            switchTo(&f.sp, back.sp);
            unreachable;
        }
    }
    switchTo(&f.sp, w.sp);
    unreachable;
}

/// The stack pointer a new fiber starts from, below `top`: a frame of
/// saved registers whose return address is `fiberStartNaked`.
fn initialFrame(f: *Fiber, top: usize) usize {
    return frameCalling(@intFromPtr(f), @intFromPtr(&fiberMain), top);
}

/// The stack pointer that, switched to, calls `entry(arg)`, which never
/// returns, at `top`, with no frame above it (`fiberStartNaked`).
fn frameCalling(arg: usize, entry: usize, top: usize) usize {
    const sp = (top & ~@as(usize, 15)) - saved_bytes;
    const slots: [*]usize = @ptrFromInt(sp);
    @memset(slots[0 .. saved_bytes / 8], 0);
    switch (builtin.target.cpu.arch) {
        .aarch64 => {
            slots[0] = arg; // x19
            slots[1] = entry; // x20
            slots[11] = @intFromPtr(&fiberStartNaked); // x30
        },
        .x86_64 => {
            slots[3] = entry; // r12
            slots[4] = arg; // rbx
            slots[6] = @intFromPtr(&fiberStartNaked); // the return address
        },
        else => unreachable,
    }
    return sp;
}

/// Run `entry(arg)` on a stack of its own, within the running fiber,
/// which keeps waiting and switching there as anywhere: `task.isolate`.
/// `entry` never returns; it ends with `leaveApart(home.*)`, after its
/// work or after a panic, and the fiber goes on here on its own stack,
/// whose frames the stack apart could not reach. The stack apart is then
/// kept for the next.
pub const runApart = if (preempt) runApartApart else runApartIn;

/// `runApart` in a program built to be preempted: never inlined into
/// the program's own code (`mustNotBeInCode`).
noinline fn runApartApart(home: *usize, arg: *anyopaque, entry: *const fn (*anyopaque) callconv(.c) noreturn) void {
    return runApartIn(home, arg, entry);
}

fn runApartIn(home: *usize, arg: *anyopaque, entry: *const fn (*anyopaque) callconv(.c) noreturn) void {
    if (me()) |w| checkOffOwnStack(w);
    const s = takeStack();
    const state = rt.task();
    const guard = state.stack_guard;
    state.stack_guard = .at(s.base, s.guard, s.len);
    switchTo(home, frameCalling(@intFromPtr(arg), @intFromPtr(entry), s.top()));
    rt.task().stack_guard = guard;
    releaseStack(me().?, s);
}

/// Leave the stack `runApart` made for good, back to the fiber's own
/// stack at `home`.
pub fn leaveApart(home: usize) noreturn {
    var gone: usize = 0;
    switchTo(&gone, home);
    unreachable;
}

/// End the running fiber, one `spawnDetached` started, where it stands,
/// its frames left as they were: an actor's runner whose method panicked.
pub fn abandonDetached() noreturn {
    rt.endTurns(&current().?.state);
    finishFiber(current().?, me());
}

/// End the running fiber where it stands, its frames left as they are:
/// a task that panicked (`tasks.panicked`). Its record is marked
/// `panicked`, so whoever waits for it learns so. Its stack, which the
/// caller has taken (`f.stack` null), is not given back; `ended` runs in
/// place of its end once it has switched off that stack for good, and
/// calls `Header.end` itself. It ends so even when handed its worker.
pub fn abandon(ended: *const fn (*Fiber) void) noreturn {
    const f = current().?;
    rt.endTurns(&f.state);
    f.done = ended;
    f.handoff = null;
    const h: *Header = @fieldParentPtr("fiber", f);
    h.panicked.store(true, .seq_cst);
    finishFiber(f, me());
}

test "a ring's owner takes back its newest fiber, and a thief and the owner never both take one" {
    var fibers: [3]Fiber = undefined;
    for (&fibers) |*f| f.* = .{ .run = undefined };
    var r: Ring = .{};
    var thief: Ring = .{};
    for (&fibers) |*f| _ = r.push(f);
    try std.testing.expect(r.lastIs(&fibers[2]));
    try std.testing.expect(!r.takeLast(&fibers[1]));
    try std.testing.expect(r.takeLast(&fibers[2]));
    try std.testing.expect(r.lastIs(&fibers[1]));
    // A thief takes half of two, rounded up: the older; the newest stays.
    try std.testing.expectEqual(&fibers[0], thief.stealFrom(&r).?);
    try std.testing.expect(r.takeLast(&fibers[1]));
    try std.testing.expect(r.isEmpty());
    try std.testing.expect(!r.lastIs(&fibers[1]));
    // One left, taken by a thief first: the owner finds it gone.
    _ = r.push(&fibers[0]);
    var thief2: Ring = .{};
    try std.testing.expectEqual(&fibers[0], thief2.stealFrom(&r).?);
    try std.testing.expect(!r.takeLast(&fibers[0]));
    try std.testing.expect(r.isEmpty());
}

test "a ring's owner takes back no fiber a thief has copied and is about to claim" {
    // The ring holds A, B, X. A thief sees all three and copies the older
    // two, A and B; before it claims them, the owner takes back X, then B.
    // At most one of the two may end up with B, and the ring stays whole.
    var fibers: [3]Fiber = undefined;
    for (&fibers) |*f| f.* = .{ .run = undefined };
    var r: Ring = .{};
    var thief: Ring = .{};
    for (&fibers) |*f| _ = r.push(f);
    var pause: Pause = .{};
    test_steal_pause.store(&pause, .seq_cst);
    defer test_steal_pause.store(null, .seq_cst);
    const Thief = struct {
        fn run(t: *Ring, v: *Ring, got: *?*Fiber) void {
            got.* = t.stealFrom(v);
        }
    };
    var first: ?*Fiber = null;
    const th = try std.Thread.spawn(.{}, Thief.run, .{ &thief, &r, &first });
    while (!pause.reached.load(.seq_cst)) std.atomic.spinLoopHint();
    const took_x = r.takeLast(&fibers[2]);
    const took_b = r.takeLast(&fibers[1]);
    pause.go.store(true, .seq_cst);
    th.join();
    var thief_b = first == &fibers[1];
    while (thief.pop()) |g| thief_b = thief_b or g == &fibers[1];
    try std.testing.expectEqual(&fibers[0], first.?);
    try std.testing.expect(!(took_b and thief_b));
    // Whatever is left is a ring, its head no further than its tail.
    try std.testing.expect(r.tail.load(.seq_cst) -% r.head.load(.seq_cst) <= Ring.size);
    // The thief held the ring's flag from before its look at the tail:
    // the owner took nothing back meanwhile, X included.
    try std.testing.expect(!took_x);
}

test "a watch on a task's end, taken back, leaves its finish waking no one" {
    // A select's arm records its select as the end's one waiter (`watch`)
    // and takes the watch back when another arm wins (`unwatch`): the
    // finish after, wherever the task went, touches no select.
    var fiber: Fiber = undefined;
    var stale: Select = .{ .fiber = &fiber };
    var d: Done = .{};
    try std.testing.expect(!d.watch(&stale, 7));
    try std.testing.expectEqual(Done.in_select, d.status.load(.seq_cst));
    // A second arm of the same select on the same end leaves the first.
    try std.testing.expect(!d.watch(&stale, 8));
    try std.testing.expectEqual(@as(u32, 7), d.epoch.load(.seq_cst));
    d.unwatch();
    try std.testing.expectEqual(Done.running, d.status.load(.seq_cst));
    // With no waiter left, a finish that tried to wake one would stop
    // at its `.?`.
    d.waiter.store(null, .seq_cst);
    d.finish();
    try std.testing.expect(d.isDone());
    // A watch made once it is over says so, for the arm to claim.
    var e: Done = .{};
    e.finish();
    try std.testing.expect(e.watch(&stale, 1));
    e.unwatch();
    try std.testing.expect(e.isDone());
    try std.testing.expectEqual(Select.open, stale.state.load(.seq_cst));
}

test "a task's end claims the select that waits for it, for its arm, and a select claimed already stays" {
    var fiber: Fiber = .{ .run = undefined };
    var sel: Select = .{ .fiber = &fiber };
    var a: Done = .{};
    var b: Done = .{};
    // A wait on `b` that gave up is still recorded as the select begins.
    b.waiter.store(&fiber, .seq_cst);
    b.status.store(Done.waited, .seq_cst);
    try std.testing.expect(!a.watch(&sel, 0));
    try std.testing.expect(!b.watch(&sel, 1));
    try std.testing.expectEqual(Done.in_select, b.status.load(.seq_cst));
    b.finish();
    a.finish();
    try std.testing.expectEqual(@as(u32, 2), sel.state.load(.seq_cst));
    // `b`'s end woke the fiber, which nothing wakes twice in one wait.
    try std.testing.expect(!interrupt(&fiber, 0, false));
    var fresh: Fiber = .{ .run = undefined };
    try std.testing.expect(interrupt(&fresh, 0, false));
    a.unwatch();
    b.unwatch();
}

test "no cache line holds two workers' fields" {
    try std.testing.expect(@alignOf(Worker) >= std.atomic.cache_line);
    try std.testing.expect(@sizeOf(Worker) % std.atomic.cache_line == 0);
}

test "the scheduler's shared counters each fill whole cache lines" {
    inline for (.{ Flag, OnLine(bool), Global, Sleepers, Spare }) |T| {
        try std.testing.expect(@alignOf(T) >= std.atomic.cache_line);
        try std.testing.expect(@sizeOf(T) % std.atomic.cache_line == 0);
    }
}

test "fibers switch, yield to each other in turn, and finish" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var log: [8]u8 = undefined;
        var n: usize = 0;
        fn note(c: u8) void {
            log[n] = c;
            n += 1;
        }
        fn a(_: *Fiber) void {
            note('a');
            yield();
            note('c');
        }
        fn b(_: *Fiber) void {
            note('b');
            yield();
            note('d');
        }
        fn first(_: *anyopaque) callconv(.c) void {
            var fa: Fiber = .{ .run = a };
            var fb: Fiber = .{ .run = b };
            const sa = takeStack();
            const sb = takeStack();
            fa.sp = initialFrame(&fa, sa.top());
            fb.sp = initialFrame(&fb, sb.top());
            fa.stack = sa;
            fb.stack = sb;
            wake(&fa);
            wake(&fb);
            while (!fa.finished or !fb.finished) yield();
            note('e');
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    // Each fiber's steps happen in order, the two fibers take turns, and
    // `main`, waiting for both, finishes last.
    const log = Run.log[0..Run.n];
    try std.testing.expectEqual(@as(usize, 5), log.len);
    const at = struct {
        fn of(l: []const u8, c: u8) usize {
            return std.mem.indexOfScalar(u8, l, c).?;
        }
    }.of;
    try std.testing.expect(at(log, 'a') < at(log, 'c') and at(log, 'b') < at(log, 'd'));
    try std.testing.expect(at(log, 'c') > at(log, 'b') and at(log, 'd') > at(log, 'a'));
    try std.testing.expectEqual(@as(u8, 'e'), log[4]);
}

test "the other stacks of a new reservation stay untouched until a fiber runs on each" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var looked: usize = 0;
        var resident: usize = 0;
        fn first(_: *anyopaque) callconv(.c) void {
            // The worker has taken no stack yet, so this is the first of
            // a new reservation of `chunk`.
            const s = takeStack();
            defer releaseStack(me().?, s);
            const page = std.heap.pageSize();
            const span = s.guard + s.len + page;
            for (1..chunk) |i| {
                const top = s.base + i * span + s.guard + s.len - page;
                var v: [1]u8 = undefined;
                std.posix.mincore(@ptrFromInt(top), page, &v) catch continue;
                looked += 1;
                if (v[0] & 1 != 0) resident += 1;
            }
        }
    };
    runForTest(Run.first, 1);
    try std.testing.expectEqual(@as(usize, chunk - 1), Run.looked);
    try std.testing.expectEqual(@as(usize, 0), Run.resident);
}

test "a worker's surplus of free stacks waits on the spare list, then goes back to the system but 64 a worker" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        const n = 200;
        var stacks: [n]Stack = undefined;
        var spare_before: u32 = 0;
        var spare_after: u32 = 0;
        var kept: u32 = 0;
        var mapped: usize = 0;
        fn first(_: *anyopaque) callconv(.c) void {
            const w = me().?;
            for (&stacks) |*s| s.* = takeStack();
            // Released out of order, as tasks end.
            var i: usize = 0;
            while (i < n) : (i += 1) releaseStack(w, stacks[(i * 37) % n]);
            spare_before = spare.count.load(.monotonic);
            kept = w.stacks.free_count;
            trimSpare();
            spare_after = spare.count.load(.monotonic);
            const page = std.heap.pageSize();
            for (stacks) |s| {
                const top: [*]align(std.heap.page_size_min) u8 = @ptrFromInt(s.base + s.guard + s.len - page);
                std.posix.msync(top[0..page], std.posix.MSF.ASYNC) catch continue;
                mapped += 1;
            }
        }
    };
    runForTest(Run.first, 1);
    try std.testing.expect(Run.kept <= keep_free);
    try std.testing.expectEqual(@as(u32, Run.n), Run.spare_before + Run.kept);
    try std.testing.expectEqual(@as(u32, spare_per_worker), Run.spare_after);
    try std.testing.expectEqual(@as(usize, Run.kept + spare_per_worker), Run.mapped);
}

test "dense stacks lie one stride apart under their guards, and their pages go back while their addresses stay" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    if (rt.sanitize) return error.SkipZigTest;
    const Run = struct {
        const n = 200;
        var stacks: [n]Stack = undefined;
        var stride_ok = true;
        var writable = true;
        var dense_all = true;
        var spare_after: u32 = 0;
        var cold: usize = 0;
        var again: ?Stack = null;
        var guarded: Stack = undefined;
        fn first(_: *anyopaque) callconv(.c) void {
            const w = me().?;
            dense.guard = 64 << 10;
            for (&stacks) |*s| s.* = takeDense(me().?).?;
            for (stacks[1..dense_chunk], stacks[0 .. dense_chunk - 1]) |b, a| stride_ok = stride_ok and b.base == a.base + rt.dense_stride;
            for (stacks) |s| {
                dense_all = dense_all and s.isDense() and s.guard == dense.guard and s.guard + s.len + std.heap.pageSize() == rt.dense_stride;
                const last: *volatile usize = @ptrFromInt(s.base + s.guard + s.len - @sizeOf(usize));
                last.* = 7;
                const low: *volatile usize = @ptrFromInt(s.base + s.guard);
                low.* = 7;
                writable = writable and last.* == 7 and low.* == 7;
            }
            guarded = stacks[0];
            var i: usize = 0;
            while (i < n) : (i += 1) releaseDense(w, stacks[(i * 37) % n]);
            trimDense();
            spare_after = dense_spare.count.load(.monotonic);
            cold = dense.cold.items.len;
            // With its own list and the spare list used up, a worker takes
            // an address whose pages went back.
            const l = denseOf(w);
            while (l.free) |f| {
                l.free = f.next;
            }
            l.free_count = 0;
            while (dense_spare.head) |f| dense_spare.head = f.next;
            dense_spare.count.store(0, .monotonic);
            l.fresh_left = 0;
            again = takeDense(w);
            dense.guard = 0;
        }
    };
    runForTest(Run.first, 1);
    try std.testing.expect(Run.stride_ok);
    try std.testing.expect(Run.dense_all);
    try std.testing.expect(Run.writable);
    try std.testing.expectEqual(@as(u32, spare_per_worker), Run.spare_after);
    try std.testing.expect(Run.cold > 0);
    const s = Run.again.?;
    try std.testing.expect(s.isDense());
    try std.testing.expectEqual(@as(usize, 0), (s.base - Run.guarded.base) % rt.dense_stride);
}

test "workers that return dense stacks at once do not overrun the list of their addresses" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    if (rt.sanitize) return error.SkipZigTest;
    const Run = struct {
        const Unit = struct {};
        const workers_n = 4;
        const per = 400;
        const rounds = 30;
        var arrived: std.atomic.Value(u32) = .init(0);
        var cleared: std.atomic.Value(u32) = .init(0);
        fn trims(_: *Unit) u64 {
            var stacks: [per]Stack = undefined;
            for (0..rounds) |r| {
                for (&stacks) |*s| s.* = takeDense(me().?).?;
                var list: ?*FreeStack = null;
                for (stacks) |s| {
                    const n: *FreeStack = @ptrFromInt(s.base + s.guard + s.len - @sizeOf(FreeStack));
                    n.* = .{ .stack = s, .next = list };
                    list = n;
                }
                // Together, with the list of addresses at no capacity, so
                // each trim's room is all that holds its own addresses.
                if (arrived.fetchAdd(1, .seq_cst) + 1 == (r + 1) * workers_n) {
                    dense.lock.lock();
                    dense.cold.clearAndFree(std.heap.smp_allocator);
                    dense.lock.unlock();
                    cleared.store(@intCast(r + 1), .seq_cst);
                }
                while (cleared.load(.seq_cst) < r + 1) yield();
                trimDenseList(dense_spare, list, per, 0);
            }
            return 1;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            dense.guard = 64 << 10;
            var jobs: [workers_n]*Job(u64) = undefined;
            for (&jobs) |*j| j.* = spawn(u64, Unit, trims, .{}, .{}, false, false, false).job;
            var total: u64 = 0;
            for (jobs) |j| {
                total += j.join();
                j.free();
            }
            dense.guard = 0;
            done = total;
        }
        var done: u64 = 0;
    };
    runForTest(Run.first, Run.workers_n);
    try std.testing.expectEqual(@as(u64, Run.workers_n), Run.done);
}

test "a dense stack a sanitizing build retires faults at a late write" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var retired: Stack = undefined;
        fn first(_: *anyopaque) callconv(.c) void {
            dense.guard = 64 << 10;
            retired = takeDense(me().?).?;
            const top: *volatile usize = @ptrFromInt(retired.base + retired.guard + retired.len - @sizeOf(usize));
            top.* = 7;
            retireDense(retired);
            dense.guard = 0;
        }
        fn touch() void {
            const top: *volatile usize = @ptrFromInt(retired.base + retired.guard + retired.len - @sizeOf(usize));
            top.* = 8;
        }
    };
    runForTest(Run.first, 1);
    var err: [1024]u8 = undefined;
    const r = try inChild(Run.touch, &err);
    try std.testing.expect(r.signaled);
}

test "a worker whose alternate signal stack cannot be set stops the program" {
    if (builtin.target.os.tag != .linux and builtin.target.os.tag != .macos) return error.SkipZigTest;
    const Run = struct {
        fn main(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
        }
        fn child() void {
            rt.AltStack.fails_for_test = true;
            runForTest(main, 2);
        }
    };
    var buf: [512]u8 = undefined;
    const r = try inChild(Run.child, &buf);
    try std.testing.expect(!r.signaled);
    try std.testing.expectEqual(@as(u8, 1), r.code);
    try std.testing.expect(std.mem.indexOf(u8, r.stderr, "alternate signal stack") != null);
}

test "the workers a program does not start leave their memory untouched" {
    const Run = struct {
        var resident: usize = 0;
        var span: usize = 0;
        fn main(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const all = all_workers.*;
            const pg = std.heap.pageSize();
            const lo = std.mem.alignForward(usize, @intFromPtr(&all[3]), pg);
            const hi = std.mem.alignBackward(usize, @intFromPtr(all.ptr + all.len), pg);
            if (hi <= lo) return;
            span = hi - lo;
            var vec: [512]u8 = undefined;
            const pages = @min(span / pg, vec.len);
            std.posix.mincore(@ptrFromInt(lo), pages * pg, &vec) catch return;
            for (vec[0..pages]) |v| resident += v & 1;
        }
    };
    runForTest(Run.main, 2);
    // Room for more than three workers past a page, all untouched.
    try std.testing.expect(Run.span >= std.heap.pageSize());
    try std.testing.expectEqual(@as(usize, 0), Run.resident);
}

test "worker 1 maps each worker's first stacks and starts the others" {
    const Run = struct {
        const n = 4;
        var mapped: [n]u32 = @splat(0);
        var threads: usize = 0;
        var len: usize = 0;
        fn main(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            waitStarting();
            // Idle with no task made, no worker takes a stack.
            const ws = workersNow();
            len = ws.len;
            for (ws[1..], 1..) |*w, i| mapped[i] = w.stacks.fresh_left;
            for (ws[1..]) |*w| threads += @intFromBool(w.thread != null);
        }
    };
    runForTest(Run.main, Run.n);
    try std.testing.expectEqual(@as(usize, Run.n), Run.len);
    try std.testing.expectEqual(@as(usize, Run.n - 1), Run.threads);
    for (Run.mapped[1..]) |m| try std.testing.expectEqual(@as(u32, chunk), m);
}

test "a worker whose first stacks cannot be mapped maps them as it needs them" {
    const Run = struct {
        const n = 4;
        const Unit = struct {};
        var mapped: u32 = 0;
        var total: u64 = 0;
        fn one(_: *Unit) u64 {
            return 1;
        }
        fn main(_: *anyopaque) callconv(.c) void {
            map_fails_for_test = true;
            _ = workersRunning();
            waitStarting();
            map_fails_for_test = false;
            for (workersNow()[1..]) |*w| mapped += w.stacks.fresh_left;
            var jobs: [64]*Job(u64) = undefined;
            for (&jobs) |*j| j.* = spawn(u64, Unit, one, .{}, .{}, false, false, false).job;
            for (jobs) |j| {
                total += j.join();
                j.free();
            }
        }
    };
    runForTest(Run.main, Run.n);
    try std.testing.expectEqual(@as(u32, 0), Run.mapped);
    try std.testing.expectEqual(@as(u64, 64), Run.total);
}

test "a program that ends while worker 1 starts the rest starts no more" {
    const Run = struct {
        const n = 6;
        fn main(_: *anyopaque) callconv(.c) void {
            hold_start_for_test = true;
            test_started = 0;
            _ = workersRunning();
        }
    };
    runForTest(Run.main, Run.n);
    hold_start_for_test = false;
    // Worker 1 alone ran; the others were never started, nor joined.
    try std.testing.expectEqual(@as(u32, 0), test_started);
}

test "a program built to start early has its workers as main starts, and ends with no task made" {
    const Run = struct {
        const n = 4;
        var was_started = false;
        var len: usize = 0;
        var threads: usize = 0;
        fn main(_: *anyopaque) callconv(.c) void {
            // As `rt.start` does first: no task made, no worker count set.
            startAhead();
            was_started = started.*;
            waitStarting();
            const ws = workersNow();
            len = ws.len;
            for (ws[1..]) |*w| threads += @intFromBool(w.thread != null);
        }
    };
    runForTest(Run.main, Run.n);
    try std.testing.expect(Run.was_started);
    try std.testing.expectEqual(@as(usize, Run.n), Run.len);
    try std.testing.expectEqual(@as(usize, Run.n - 1), Run.threads);
}

test "a program built to start early that ends at once starts no more workers than had begun" {
    const Run = struct {
        const n = 6;
        fn main(_: *anyopaque) callconv(.c) void {
            startAhead();
        }
    };
    hold_start_for_test = true;
    test_started = 0;
    runForTest(Run.main, Run.n);
    hold_start_for_test = false;
    try std.testing.expectEqual(@as(u32, 0), test_started);
}

test "askWorkers before any task starts no worker, and sets how many the first task starts" {
    const Run = struct {
        const Unit = struct {};
        var first = false;
        var again = false;
        var after_ask = true;
        var len: usize = 0;
        var fewer = true;
        var more = false;
        var grown: usize = 0;
        fn one(_: *Unit) u64 {
            return 1;
        }
        fn main(_: *anyopaque) callconv(.c) void {
            first = askWorkers(5);
            again = askWorkers(3);
            after_ask = started.*;
            const j = spawn(u64, Unit, one, .{}, .{}, false, false, false).job;
            _ = j.join();
            j.free();
            waitStarting();
            len = workersNow().len;
            fewer = askWorkers(2);
            more = askWorkers(4);
            grown = workersNow().len;
        }
    };
    // No override (`runForTest`): `workerCount` reads what `askWorkers`
    // recorded.
    workers_asked.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.main, s.top(), .{});
    workers_asked.* = null;
    try std.testing.expect(Run.first);
    try std.testing.expect(Run.again);
    try std.testing.expect(!Run.after_ask);
    try std.testing.expectEqual(@as(usize, 3), Run.len);
    try std.testing.expect(!Run.fewer);
    try std.testing.expect(Run.more);
    try std.testing.expectEqual(@as(usize, 4), Run.grown);
}

test "a dense stack's guard faults" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var guarded: Stack = undefined;
        fn first(_: *anyopaque) callconv(.c) void {
            dense.guard = 64 << 10;
            guarded = takeDense(me().?).?;
            dense.guard = 0;
        }
        fn touch() void {
            const below: *volatile usize = @ptrFromInt(guarded.base + guarded.guard - @sizeOf(usize));
            below.* = 7;
        }
    };
    runForTest(Run.first, 1);
    var err: [1024]u8 = undefined;
    const r = try inChild(Run.touch, &err);
    try std.testing.expect(r.signaled);
}

/// Run `run` in a child process: whether a signal ended it, its exit
/// status, and what it wrote to stderr (into `err`).
fn inChild(comptime run: fn () void, err: []u8) !struct { signaled: bool, code: u8, stderr: []u8 } {
    const sys = std.posix.system;
    var fds: [2]std.posix.fd_t = undefined;
    if (std.posix.errno(sys.pipe(&fds)) != .SUCCESS) return error.PipeFailed;
    const pid = sys.fork();
    if (pid == 0) {
        _ = sys.dup2(fds[1], std.posix.STDERR_FILENO);
        run();
        sys.exit(0);
    }
    _ = sys.close(fds[1]);
    var n: usize = 0;
    while (n < err.len) {
        const got = std.posix.read(fds[0], err[n..]) catch break;
        if (got == 0) break;
        n += got;
    }
    _ = sys.close(fds[0]);
    var status: if (builtin.target.os.tag == .linux) i32 else c_int = 0;
    if (builtin.target.os.tag == .linux) {
        if (std.posix.errno(sys.waitpid(@intCast(pid), &status, 0)) != .SUCCESS) return error.WaitFailed;
    } else if (sys.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    const st: u32 = @bitCast(@as(i32, @intCast(status)));
    return .{ .signaled = st & 0x7f != 0, .code = @truncate(st >> 8), .stderr = err[0..n] };
}

test "free stacks sort into address order, whatever their number and order" {
    var nodes: [100]FreeStack = undefined;
    var prng = std.Random.DefaultPrng.init(7);
    for ([_]u32{ 0, 1, 2, 3, 5, 8, 31, 64, 65, 100 }) |n| {
        var list: ?*FreeStack = null;
        for (nodes[0..n], 0..) |*x, i| {
            x.* = .{ .stack = .{ .base = @as(usize, prng.random().int(u32)) * 128 + i, .guard = 0, .len = 0 }, .next = list };
            list = x;
        }
        var count: u32 = 0;
        var last: usize = 0;
        var it = sortStacks(list, n);
        while (it) |x| : (it = x.next) {
            try std.testing.expect(x.stack.base >= last);
            last = x.stack.base;
            count += 1;
        }
        try std.testing.expectEqual(n, count);
    }
}

test "onWorkerStack runs its function on the worker's stack, and in place when nested or off a worker" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var fiber_at: usize = 0;
        var worker_at: usize = 0;
        var nested_at: usize = 0;
        var off_at: usize = 0;
        fn nested() usize {
            return @frameAddress();
        }
        fn onWorker(k: usize) usize {
            nested_at = onWorkerStack(nested, .{});
            return @frameAddress() + k;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            fiber_at = @frameAddress();
            worker_at = onWorkerStack(onWorker, .{@as(usize, 0)});
        }
        fn here() usize {
            return @frameAddress();
        }
    };
    runForTest(Run.first, 1);
    const apart = struct {
        fn by(a: usize, b: usize) usize {
            return if (a > b) a - b else b - a;
        }
    };
    // A fiber's stack and its worker's are separate mappings, far apart.
    try std.testing.expect(apart.by(Run.worker_at, Run.fiber_at) > 1 << 20);
    try std.testing.expect(apart.by(Run.nested_at, Run.worker_at) < 64 << 10);
    Run.off_at = onWorkerStack(Run.here, .{});
    try std.testing.expect(apart.by(Run.off_at, @frameAddress()) < 64 << 10);
}

test "a task that would wait while on its worker's stack panics, in a safe build" {
    if (!std.debug.runtime_safety) return error.SkipZigTest;
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        fn waits() void {
            yield();
        }
        fn first(_: *anyopaque) callconv(.c) void {
            onWorkerStack(waits, .{});
        }
        fn child() void {
            runForTest(first, 1);
        }
    };
    var buf: [4096]u8 = undefined;
    const got = try inChild(Run.child, &buf);
    try std.testing.expect(got.signaled);
    try std.testing.expect(std.mem.indexOf(u8, got.stderr, "while on its worker's stack") != null);
}

test "a panic on the worker's stack goes on on the fiber's own" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var fiber_at: usize = 0;
        fn goesOn() void {
            const here = @frameAddress();
            const d = if (here > fiber_at) here - fiber_at else fiber_at - here;
            // Back on the fiber's stack, just below where it left; and no
            // longer counted as on the worker's.
            std.posix.system.exit(if (d < 64 << 10 and !me().?.on_own_stack) 42 else 43);
        }
        fn panics() void {
            panicOnFiberStack(goesOn, .{});
        }
        fn first(_: *anyopaque) callconv(.c) void {
            fiber_at = @frameAddress();
            onWorkerStack(panics, .{});
        }
        fn child() void {
            runForTest(first, 1);
        }
    };
    var buf: [256]u8 = undefined;
    const got = try inChild(Run.child, &buf);
    try std.testing.expect(!got.signaled);
    try std.testing.expectEqual(@as(u8, 42), got.code);
}

test "many workers run many fibers, each waited for, and their results add up" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var sum: u64 = 0;
        const Unit = struct {};
        fn leaf(_: *Unit, i: u64) u64 {
            if (i % 7 == 0) yield();
            return i;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            var jobs: [2000]*Job(u64) = undefined;
            for (0..50) |_| {
                for (&jobs, 0..) |*j, i| j.* = spawn(u64, Unit, leaf, .{@as(u64, i)}, .{}, false, false, false).job;
                for (jobs) |j| {
                    sum += j.join();
                    j.free();
                }
            }
        }
    };
    workers_override.* = 4;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u64, 50 * (1999 * 2000 / 2)), Run.sum);
}

test "a task waited for as soon as it is made runs by handoff, and one that stops on the way still ends" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var sum: u64 = 0;
        const Unit = struct {};
        fn leaf(_: *Unit, i: u64) u64 {
            if (i % 3 == 0) yield();
            return i;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            for (0..20000) |i| {
                const j = spawn(u64, Unit, leaf, .{@as(u64, i)}, .{}, false, false, false).job;
                sum += j.join();
                j.free();
            }
        }
    };
    workers_override.* = 4;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u64, 19999 * 20000 / 2), Run.sum);
}

test "local tasks and the fiber that made them stay on its worker, woken there by other workers' tasks" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var sum: u64 = 0;
        var moved = std.atomic.Value(u32).init(0);
        const Unit = struct {};
        fn leaf(_: *Unit, i: u64) u64 {
            var x: u64 = i;
            for (0..200) |k| x +%= k * i;
            if (i % 2 == 0) yield();
            return i;
        }
        /// A local task: it waits on a task free to run anywhere, whose
        /// end wakes it from another worker, and checks it never moved.
        fn local(_: *Unit, home: *Worker, i: u64) u64 {
            var got: u64 = 0;
            for (0..4) |k| {
                const j = spawn(u64, Unit, leaf, .{i * 4 + k}, .{}, false, false, false).job;
                yield();
                if (me().? != home) _ = moved.fetchAdd(1, .seq_cst);
                got += j.join();
                j.free();
                if (me().? != home) _ = moved.fetchAdd(1, .seq_cst);
            }
            return got;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            var jobs: [200]*Job(u64) = undefined;
            const home = me().?;
            for (&jobs, 0..) |*j, i| j.* = spawn(u64, Unit, local, .{ home, @as(u64, i) }, .{}, true, false, false).job;
            for (jobs) |j| {
                sum += j.join();
                j.free();
                if (me().? != home) _ = moved.fetchAdd(1, .seq_cst);
            }
        }
    };
    workers_override.* = 4;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u64, 799 * 800 / 2), Run.sum);
    try std.testing.expectEqual(@as(u32, 0), Run.moved.load(.seq_cst));
}

test "a fiber waiting on a pipe wakes when its other end is written, and a deadline ends such a wait" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: u8 = 0;
        var timed_out = false;
        var waited = std.atomic.Value(bool).init(false);
        const Unit = struct {};

        /// Writes once the reader has found nothing to read, on whichever
        /// worker runs it.
        fn writer(_: *Unit, fd: i32) u8 {
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!waited.load(.seq_cst) and nowNs() < until) testNap(std.time.ns_per_ms / 10);
            _ = std.posix.system.write(fd, "x", 1);
            return 0;
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            const j = spawn(u8, Unit, writer, .{fds[1]}, .{}, false, false, false).job;
            while (true) {
                const seen = edges(r, Registration.readable);
                var b: [1]u8 = undefined;
                const n: isize = @bitCast(std.posix.system.read(fds[0], &b, 1));
                if (n == 1) {
                    got = b[0];
                    break;
                }
                waited.store(true, .seq_cst);
                if (waitReady(r, Registration.readable, seen, null, false) != .ready) return;
            }
            _ = j.join();
            j.free();
            timed_out = waitReady(r, Registration.readable, edges(r, Registration.readable), nowNs() + std.time.ns_per_ms, false) == .timeout;
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.waited.load(.seq_cst));
    try std.testing.expectEqual(@as(u8, 'x'), Run.got);
    try std.testing.expect(Run.timed_out);
}

/// The type of a task's cancel flag and the fiber a cancel wakes
/// (`tasks.Control`), for the tests below.
const TestControl = @typeInfo(@typeInfo(@FieldType(rt.TaskState, "control")).optional.child).pointer.child;

/// A pipe whose ends do not block. A test that opens hundreds needs more
/// open files than some shells allow (256 on macOS), so a refusal names
/// the limit; `zig build test` raises it before it runs the tests.
fn testPipe() [2]i32 {
    var fds: [2]i32 = undefined;
    const linux = builtin.os.tag == .linux;
    const e = std.posix.errno(if (linux) std.os.linux.pipe2(&fds, .{ .NONBLOCK = true }) else std.c.pipe(&fds));
    if (e == .MFILE) @panic("the test needs more open files than the limit allows: raise it (`ulimit -n 1024`)");
    if (e != .SUCCESS) std.debug.panic("pipe failed: {t}", .{e});
    if (!linux) {
        for (fds) |fd| _ = std.c.fcntl(fd, std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true })));
    }
    return fds;
}

test "a moving deadline sets its timer once for many waits, moves it when it comes due, and ends the wait it is due for" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var asked = std.atomic.Value(u32).init(0);
        var done = std.atomic.Value(bool).init(false);
        var waits: u32 = 0;
        var plain_work: u32 = 0;
        var moving_work: u32 = 0;
        var moved = false;
        var all_work: u32 = 0;
        var timed_out = false;
        var late: i96 = -1;
        const Unit = struct {};
        const idle: i96 = 200 * std.time.ns_per_ms;

        /// Writes a byte each time the reader asks for one, setting no
        /// timer of its own.
        fn writer(_: *Unit, fd: i32) u8 {
            var wrote: u32 = 0;
            while (!done.load(.seq_cst)) {
                if (asked.load(.seq_cst) > wrote) {
                    _ = std.posix.system.write(fd, "x", 1);
                    wrote += 1;
                } else yield();
            }
            return 0;
        }

        /// Read a byte, asking the writer for it and waiting once the
        /// pipe is empty, each wait no longer than `idle`, by `moving`'s
        /// timer or, without it, a timer of the wait's own.
        fn request(r: *Registration, moving: ?*Deadline) bool {
            while (true) {
                const seen = edges(r, Registration.readable);
                var b: [1]u8 = undefined;
                if (@as(isize, @bitCast(std.posix.system.read(r.fd, &b, 1))) == 1) return true;
                _ = asked.fetchAdd(1, .seq_cst);
                waits += 1;
                const got = if (moving) |m|
                    waitReadyBy(r, Registration.readable, seen, m, nowNs() + idle, false)
                else
                    waitReady(r, Registration.readable, seen, nowNs() + idle, false);
                if (got != .ready) return false;
            }
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            const j = spawn(u8, Unit, writer, .{fds[1]}, .{}, false, false, false).job;
            // A timer of each wait's own: one put in and one taken out
            // for each wait that sleeps.
            var at = test_heap_work.load(.seq_cst);
            for (0..50) |_| if (!request(r, null)) return;
            plain_work = test_heap_work.load(.seq_cst) - at;
            // The moving deadline, for three idle times of requests: its
            // timer is put in once, and moves when it comes due.
            var d: Deadline = .{};
            waits = 0;
            at = test_heap_work.load(.seq_cst);
            const start = nowNs();
            while (nowNs() - start < 3 * idle) if (!request(r, &d)) return;
            moving_work = test_heap_work.load(.seq_cst) - at;
            moved = d.key.load(.seq_cst) > start + idle;
            // Then nothing comes: the wait, its deadline earlier than the
            // timer's, ends at it, and the timer is taken out.
            const until = nowNs() + 20 * std.time.ns_per_ms;
            timed_out = waitReadyBy(r, Registration.readable, edges(r, Registration.readable), &d, until, false) == .timeout;
            late = nowNs() - until;
            d.stop();
            all_work = test_heap_work.load(.seq_cst) - at;
            done.store(true, .seq_cst);
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.plain_work > 0 and Run.plain_work % 2 == 0);
    try std.testing.expect(Run.waits > 50);
    try std.testing.expectEqual(@as(u32, 1), Run.moving_work);
    try std.testing.expect(Run.moved);
    try std.testing.expect(Run.timed_out);
    try std.testing.expect(Run.late >= 0 and Run.late < std.time.ns_per_s);
    try std.testing.expectEqual(@as(u32, 2), Run.all_work);
}

test "a cancel ends a wait by a moving deadline, which is taken back after" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .ready;
        var took: i96 = 0;
        var ctl: TestControl = .{};
        var began = std.atomic.Value(bool).init(false);
        const Unit = struct {};

        fn reader(_: *Unit, r: *Registration) Readiness {
            const f = current().?;
            f.state.control = &ctl;
            ctl.fiber = f;
            var d: Deadline = .{};
            defer d.stop();
            began.store(true, .seq_cst);
            return waitReadyBy(r, Registration.readable, edges(r, Registration.readable), &d, nowNs() + 2 * std.time.ns_per_s, true);
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            const j = spawn(Readiness, Unit, reader, .{r}, .{}, false, false, false).job;
            while (!began.load(.seq_cst)) yield();
            testNap(5 * std.time.ns_per_ms);
            const start = nowNs();
            ctl.cancel();
            got = j.join();
            took = nowNs() - start;
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.canceled, Run.got);
    try std.testing.expect(Run.took < std.time.ns_per_s);
}

test "a wait begun after a moving deadline's timer read the deadline, which that timer ends, waits on to its own deadline" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var first_got: Readiness = .timeout;
        var got: Readiness = .ready;
        var early: i96 = 0;
        var waits: u32 = 0;
        var reached = std.atomic.Value(bool).init(false);
        var landed = std.atomic.Value(bool).init(false);
        const Unit = struct {};
        const idle: i96 = 100 * std.time.ns_per_ms;

        /// Writes once the reader's first wait has set the timer.
        fn writer(_: *Unit, fd: i32, d: *Deadline) u8 {
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!d.armed.load(.seq_cst) and nowNs() < until) testNap(std.time.ns_per_ms / 10);
            _ = std.posix.system.write(fd, "x", 1);
            return 0;
        }

        /// The timer, due for the first wait, between its two reads
        /// (`comePoint`): hold it until the reader's next wait has stored
        /// its deadline and its epoch.
        fn hold(d: *Deadline) void {
            const before = d.epoch.load(.seq_cst);
            reached.store(true, .seq_cst);
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (d.epoch.load(.seq_cst) == before and nowNs() < until) std.atomic.spinLoopHint();
            landed.store(d.epoch.load(.seq_cst) != before, .seq_cst);
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            var d: Deadline = .{};
            const j = spawn(u8, Unit, writer, .{ fds[1], &d }, .{}, false, false, false).job;
            // The first wait sets the timer, 20 ms ahead, and an edge
            // ends it well before.
            first_got = waitReadyBy(r, Registration.readable, edges(r, Registration.readable), &d, nowNs() + 20 * std.time.ns_per_ms, false);
            var b: [1]u8 = undefined;
            _ = std.posix.system.read(fds[0], &b, 1);
            // Then the reader computes, waiting for nothing, past that
            // deadline, until the other worker's timer comes due and
            // holds between its reads.
            test_come.store(&hold, .seq_cst);
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!reached.load(.seq_cst) and nowNs() < until) std.atomic.spinLoopHint();
            // The next wait lands there: the timer finds its epoch and
            // ends it, 100 ms before its deadline.
            const f = current().?;
            const epoch = f.wait.epoch;
            const deadline = nowNs() + idle;
            got = waitReadyBy(r, Registration.readable, edges(r, Registration.readable), &d, deadline, false);
            early = deadline - nowNs();
            waits = f.wait.epoch -% epoch;
            d.stop();
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    test_come.store(null, .seq_cst);
    defer test_come.store(null, .seq_cst);
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.ready, Run.first_got);
    try std.testing.expect(Run.landed.load(.seq_cst));
    // Ended by the timer at its own deadline, not before: woken early,
    // the wait looked at the clock and waited again.
    try std.testing.expectEqual(Readiness.timeout, Run.got);
    try std.testing.expect(Run.early <= 0);
    try std.testing.expectEqual(@as(u32, 2), Run.waits);
}

test "a cancel that lands after a wait on a descriptor last looked, but before it began, still ends it" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .ready;
        var took: i96 = 0;
        var ctl: TestControl = .{};
        var pause: Pause = .{};
        const Unit = struct {};

        /// Wait to read a pipe no one writes, for up to 2 s: only a
        /// cancel ends the wait sooner.
        fn reader(_: *Unit, r: *Registration) Readiness {
            const f = current().?;
            f.state.control = &ctl;
            ctl.fiber = f;
            return waitReady(r, Registration.readable, edges(r, Registration.readable), nowNs() + 2 * std.time.ns_per_s, true);
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            test_pause.store(&pause, .seq_cst);
            const j = spawn(Readiness, Unit, reader, .{r}, .{}, false, false, false).job;
            while (!pause.reached.load(.seq_cst)) yield();
            ctl.cancel();
            const start = nowNs();
            pause.go.store(true, .seq_cst);
            got = j.join();
            took = nowNs() - start;
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.canceled, Run.got);
    // Ended by the cancel, not by the deadline, after which the wait
    // looks at the flag again.
    try std.testing.expect(Run.took < std.time.ns_per_s);
}

test "an edge after a wait's call would block reaches it, though another waiter woken by the edge runs first" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .timeout;
        var pause: Pause = .{};
        const Unit = struct {};

        /// Read the pipe, find it empty, and wait: held between its last
        /// look and its wait (`pausePoint`) while a byte comes and the
        /// other waiter is woken for it. No read follows that could make
        /// the kernel report the byte again.
        fn reader(_: *Unit, r: *Registration) Readiness {
            const seen = edges(r, Registration.readable);
            var b: [1]u8 = undefined;
            std.debug.assert(@as(isize, @bitCast(std.posix.system.read(r.fd, &b, 1))) < 0);
            return waitReady(r, Registration.readable, seen, nowNs() + 200 * std.time.ns_per_ms, false);
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            test_pause.store(&pause, .seq_cst);
            const j = spawn(Readiness, Unit, reader, .{r}, .{}, false, false, false).job;
            while (!pause.reached.load(.seq_cst)) yield();
            // This fiber waits too, and is woken by the byte, before the
            // reader looks again, whose read came before it.
            const seen = edges(r, Registration.readable);
            _ = std.posix.system.write(fds[1], "x", 1);
            _ = waitReady(r, Registration.readable, seen, null, false);
            pause.go.store(true, .seq_cst);
            got = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.ready, Run.got);
}

test "a cancel that lands as a waiter is about to hand its worker to a task still ends the wait" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var waited: bool = true;
        var got: Readiness = .ready;
        var outer: TestControl = .{};
        var inner: TestControl = .{};
        var pause: Pause = .{};
        const Unit = struct {};

        /// The task waited on: it waits to read a pipe no one writes, for
        /// up to 2 s, unless it is canceled first.
        fn reader(_: *Unit, r: *Registration) Readiness {
            const f = current().?;
            f.state.control = &inner;
            inner.fiber = f;
            return waitReady(r, Registration.readable, edges(r, Registration.readable), nowNs() + 2 * std.time.ns_per_s, true);
        }

        /// The waiter: it makes the reader and waits for it at once, by
        /// handoff, unless its own cancel comes first, when it passes the
        /// cancel on.
        fn waiter(_: *Unit, r: *Registration) u8 {
            const f = current().?;
            f.state.control = &outer;
            outer.fiber = f;
            const j = spawn(Readiness, Unit, reader, .{r}, .{}, false, false, false).job;
            waited = j.waitEnd(&outer.canceled, null, null);
            if (!waited) inner.cancel();
            got = j.join();
            j.free();
            return 0;
        }

        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            test_pause.store(&pause, .seq_cst);
            const j = spawn(u8, Unit, waiter, .{r}, .{}, false, false, false).job;
            while (!pause.reached.load(.seq_cst)) yield();
            outer.cancel();
            pause.go.store(true, .seq_cst);
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    // The handoff's own race: the reader is not run inline.
    test_no_inline = true;
    defer test_no_inline = false;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(!Run.waited);
    try std.testing.expectEqual(Readiness.canceled, Run.got);
}

fn testNap(ns: i96) void {
    const e = beginWait(false);
    commitWait(e, nowNs() + ns);
}

/// Nap until every worker but this one sleeps, or 2 s pass: what a test
/// that leaves work to an idle worker waits for first, as a worker just
/// started may not yet have looked for work and slept, however long a
/// fixed nap.
fn testNapUntilOthersSleep() void {
    const until = nowNs() + 2 * std.time.ns_per_s;
    while (sleepers.count.load(.seq_cst) + 1 < workersNow().len and nowNs() < until) testNap(std.time.ns_per_ms);
}

/// Spin, making no check, until every worker but this one sleeps, or
/// 2 s pass: whether they all sleep. What a test that computes waits for
/// before it gives a sleeping worker something to wake for.
fn testSpinUntilOthersSleep() bool {
    const until = nowNs() + 2 * std.time.ns_per_s;
    while (sleepers.count.load(.seq_cst) + 1 < workersNow().len) {
        if (nowNs() >= until) return false;
        std.atomic.spinLoopHint();
    }
    return true;
}

/// Spin, making no check, until every worker but `up`, when it is
/// given, sleeps unwoken with no deadline and none watches, or until
/// `limit`: whether they do. Then no worker looks at another's poller
/// until one is kicked. What a test of the watch waits for first. It
/// holds for three watches on end, since a watcher that keeps the watch
/// lets go of it a moment at each look (`sleepIn`).
fn testSpinUntilUnwatched(up: ?*Worker, limit: i96) bool {
    var since: ?i96 = null;
    while (true) {
        const now = nowReal();
        if (!testUnwatched(up)) {
            since = null;
        } else if (since) |t| {
            if (now - t >= 3 * watch_every) return true;
        } else since = now;
        if (now >= limit) return false;
        std.atomic.spinLoopHint();
    }
}

fn testUnwatched(up: ?*Worker) bool {
    const ws = workersNow();
    if (sleepers.count.load(.seq_cst) != ws.len - @intFromBool(up != null)) return false;
    if (watcher.load(.seq_cst) != null) return false;
    for (ws) |*v| {
        if (v == up) continue;
        if (v.woken.load(.seq_cst) != 0 or v.sleep_due.load(.seq_cst) != no_due) return false;
    }
    return true;
}

/// Resume the running fiber on the next worker after its own: pinned
/// there for one yield (`wakeHome`), a move that needs no worker to steal.
fn testMove() void {
    const ws = workersNow();
    const i = (@intFromPtr(me().?) - @intFromPtr(ws.ptr)) / @sizeOf(Worker);
    const f = current().?;
    f.home = &ws[(i + 1) % ws.len];
    yield();
    f.home = null;
}

/// Spin, without yielding, until `flag` is set or 2 s pass, and give
/// whether it was set; with `ticks`, make a yield check each turn, as a
/// loop of a program does.
fn testSpinUntil(flag: *const std.atomic.Value(bool), ticks: bool) bool {
    const until = nowNs() + 2 * std.time.ns_per_s;
    while (!flag.load(.seq_cst)) {
        if (nowNs() >= until) return false;
        if (ticks) tick() else std.atomic.spinLoopHint();
    }
    return true;
}

test "a timer set earlier than a sleeping worker's wakes it, though the timer's own worker computes" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var home: ?*Worker = null;
        /// Whether the other worker slept before the timer was set.
        var asleep = false;
        /// The worker the napper ran on once its timer fired.
        var woke_on = std.atomic.Value(?*Worker).init(null);
        const Unit = struct {};
        fn napper(_: *Unit) u8 {
            testNap(10 * std.time.ns_per_ms);
            woke_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // Pinned, so the other worker cannot take it, and asleep
            // until that worker sleeps with no deadline to wake for.
            home = pinHere();
            _ = workersRunning();
            // Up to ten tries for the other worker to sleep, with no
            // check here from its sleep to the timer's.
            var rounds: u32 = 0;
            while (rounds < 10 and !asleep) : (rounds += 1) {
                testNapUntilOthersSleep();
                asleep = testSpinUntilOthersSleep();
            }
            if (!asleep) return;
            const j = spawn(u8, Unit, napper, .{}, .{}, false, false, false).job;
            // The napper runs here, sets its timer on this worker, and
            // this fiber computes without a yield check: only the other
            // worker, woken for the timer, fires it and runs the napper.
            // The limit only ends a run whose kick is broken.
            yield();
            const give_up = nowNs() + 10 * std.time.ns_per_s;
            while (woke_on.load(.seq_cst) == null and nowNs() < give_up) std.atomic.spinLoopHint();
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    const on = Run.woke_on.load(.seq_cst);
    try std.testing.expect(Run.asleep);
    try std.testing.expect(on != null);
    try std.testing.expect(on != Run.home);
}

test "a timer stays covered when the sleeper that woke for an earlier one leaves its sleep" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        /// Whether a round began with one other worker asleep until the
        /// first timer and the other asleep with no deadline.
        var set = false;
        var second_woke = std.atomic.Value(bool).init(false);
        /// How long after its deadline the second napper woke.
        var late: i96 = -1;
        const Unit = struct {};
        fn firstNapper(_: *Unit, until: i96) u8 {
            commitWait(beginWait(false), until);
            // Computes without a check, as recursion does, until the
            // second napper wakes, or half a second passes.
            const give_up = nowNs() + 500 * std.time.ns_per_ms;
            while (!second_woke.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
            return 0;
        }
        fn secondNapper(_: *Unit, until: i96) u8 {
            commitWait(beginWait(false), until);
            late = nowNs() - until;
            second_woke.store(true, .seq_cst);
            return 0;
        }
        /// Whether both other workers sleep, unwoken, one until `due` at
        /// the latest and the other, with `due` null, with no deadline.
        fn sleepUntil(w: *Worker, due: ?i64) bool {
            if (sleepers.count.load(.seq_cst) + 1 != workersNow().len) return false;
            var by: u32 = 0;
            var none: u32 = 0;
            for (workersNow()) |*v| {
                if (v == w) continue;
                if (v.woken.load(.seq_cst) != 0) return false;
                const until = v.sleep_due.load(.seq_cst);
                if (until == no_due) none += 1 else if (due != null and until != awake and until <= due.?) by += 1;
            }
            return if (due == null) none == 2 else by == 1 and none == 1;
        }
        fn spinFor(w: *Worker, due: ?i64, limit: i96) bool {
            while (!sleepUntil(w, due)) {
                if (nowNs() >= limit) return false;
                std.atomic.spinLoopHint();
            }
            return true;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const w = pinHere().?;
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < 10 and !set) : (rounds += 1) {
                second_woke.store(false, .seq_cst);
                testNapUntilOthersSleep();
                // Both others asleep with no deadline: this worker's naps
                // left them none.
                if (!spinFor(w, null, nowNs() + 100 * std.time.ns_per_ms)) continue;
                // Each napper runs here and sets its timer in this
                // worker's heap: the first kicks one sleeper, which sleeps
                // again until it; the second, later, kicks no one. Forks,
                // whose making wakes no sleeper (`wakeForMade`).
                const t0 = nowNs() + 20 * std.time.ns_per_ms;
                const a = spawn(u8, Unit, firstNapper, .{t0}, .{}, false, false, true).job;
                yield();
                const b = spawn(u8, Unit, secondNapper, .{t0 + 20 * std.time.ns_per_ms}, .{}, false, false, true).job;
                yield();
                set = w.timers.heap.items.len == 2 and spinFor(w, @intCast(t0), t0 - 5 * std.time.ns_per_ms);
                // This worker computes without a check: at the first
                // timer its sleeper wakes and runs the first napper, which
                // computes too, and only the other sleeper, covering the
                // second timer once the first sleeper left, wakes it in
                // time. The limit only ends a run whose cover is lost.
                if (set) {
                    const give_up = t0 + 2 * std.time.ns_per_s;
                    while (!second_woke.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
                }
                _ = a.join();
                a.free();
                _ = b.join();
                b.free();
            }
        }
    };
    workers_override.* = 3;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set);
    try std.testing.expect(Run.late >= 0);
    try std.testing.expect(Run.late < 100 * std.time.ns_per_ms);
}

test "a lone worker's yield checks wake the fibers its timers and its poller make ready" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var napped = std.atomic.Value(bool).init(false);
        var read = std.atomic.Value(bool).init(false);
        var napped_in_time = false;
        var read_in_time = false;
        const Unit = struct {};
        fn napper(_: *Unit) u8 {
            testNap(10 * std.time.ns_per_ms);
            napped.store(true, .seq_cst);
            return 0;
        }
        fn reader(_: *Unit, r: *Registration) u8 {
            if (waitReady(r, Registration.readable, edges(r, Registration.readable), null, false) == .ready) read.store(true, .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const a = spawn(u8, Unit, napper, .{}, .{}, false, false, false).job;
            yield();
            napped_in_time = testSpinUntil(&napped, true);
            _ = a.join();
            a.free();
            const fds = testPipe();
            const r = register(fds[0]).?;
            const b = spawn(u8, Unit, reader, .{r}, .{}, false, false, false).job;
            yield();
            _ = std.posix.system.write(fds[1], "x", 1);
            read_in_time = testSpinUntil(&read, true);
            _ = b.join();
            b.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.napped_in_time);
    try std.testing.expect(Run.read_in_time);
}

test "of the fibers one look at a poller or one firing of timers makes ready, the first takes a run-next slot and the rest the ring" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        const k = 3;
        var woke = std.atomic.Value(u32).init(0);
        /// Fibers in the worker's slots and in its ring, after the look
        /// and after the firing.
        var after_look: [2]u32 = .{ 0, 0 };
        var after_fire: [2]u32 = .{ 0, 0 };
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            if (waitReady(r, Registration.readable, edges(r, Registration.readable), null, false) == .ready) _ = woke.fetchAdd(1, .seq_cst);
            return 0;
        }
        fn napper(_: *Unit, until: i96) u8 {
            commitWait(beginWait(false), until);
            _ = woke.fetchAdd(1, .seq_cst);
            return 0;
        }
        fn count(w: *Worker) [2]u32 {
            var held: u32 = 0;
            for (&w.lifo) |*slot| held += @intFromBool(slot.load(.seq_cst) != null);
            return .{ held, w.ring.tail.load(.seq_cst) -% w.ring.head.load(.seq_cst) };
        }
        /// Yield until the fibers made have begun their waits, or 2 s pass.
        fn yieldUntil(done: *const fn () bool) void {
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!done() and nowNs() < until) yield();
        }
        var rs: [k]*Registration = undefined;
        fn readersWait() bool {
            for (rs) |r| if (r.waiting.load(.seq_cst) == 0) return false;
            return true;
        }
        fn nappersWait() bool {
            return me().?.timers.heap.items.len == k;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const w = me().?;
            var fds: [k][2]i32 = undefined;
            var js: [k]*Job(u8) = undefined;
            for (0..k) |i| {
                fds[i] = testPipe();
                rs[i] = register(fds[i][0]).?;
                js[i] = spawn(u8, Unit, reader, .{rs[i]}, .{}, false, false, false).job;
            }
            yieldUntil(readersWait);
            for (fds) |fd| _ = std.posix.system.write(fd[1], "x", 1);
            // This worker is the only one, and makes no check here: the
            // look sees every reader's event.
            _ = w.poller.poll(0);
            after_look = count(w);
            for (js) |j| {
                _ = j.join();
                j.free();
            }
            for (rs, fds) |r, fd| {
                deregister(r);
                _ = std.posix.system.close(fd[0]);
                _ = std.posix.system.close(fd[1]);
            }
            const due = nowNs() + 5 * std.time.ns_per_ms;
            for (0..k) |i| js[i] = spawn(u8, Unit, napper, .{due}, .{}, false, false, false).job;
            yieldUntil(nappersWait);
            while (nowNs() < due) std.atomic.spinLoopHint();
            _ = w.timers.fire(nowNs());
            after_fire = count(w);
            for (js) |j| {
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(2 * Run.k, Run.woke.load(.seq_cst));
    try std.testing.expectEqual([2]u32{ 1, Run.k - 1 }, Run.after_look);
    try std.testing.expectEqual([2]u32{ 1, Run.k - 1 }, Run.after_fire);
}

test "a burst of tasks fills the run-next slots, swaps the newest as many times again, and goes to the ring's tail after" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        const k = 2 * run_next_slots + 3;
        var js: [k]*Job(u8) = undefined;
        /// Each slot's task's index, and the ring's, oldest first.
        var held: [run_next_slots]?usize = @splat(null);
        var ring: [k]usize = undefined;
        var ring_len: u32 = 0;
        const Unit = struct {};
        fn task(_: *Unit) u8 {
            return 1;
        }
        fn indexOf(f: *Fiber) usize {
            for (js, 0..) |j, i| if (&j.header.fiber == f) return i;
            unreachable;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const w = me().?;
            for (0..k) |i| js[i] = spawn(u8, Unit, task, .{}, .{}, false, false, false).job;
            for (&w.lifo, 0..) |*slot, i| if (slot.load(.seq_cst)) |f| {
                held[i] = indexOf(f);
            };
            const h = w.ring.head.load(.seq_cst);
            ring_len = w.ring.tail.load(.seq_cst) -% h;
            for (0..ring_len) |i| ring[i] = indexOf(w.ring.slots[(h +% i) % Ring.size].load(.seq_cst).?);
            for (js) |j| {
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    // The slots hold the first three made and the eighth; the ring the
    // fourth to seventh, each moved there by the next, then the rest.
    var slots: [run_next_slots]usize = undefined;
    for (Run.held, 0..) |i, n| slots[n] = i.?;
    std.mem.sort(usize, &slots, {}, std.sort.asc(usize));
    try std.testing.expectEqual([run_next_slots]usize{ 0, 1, 2, 7 }, slots);
    try std.testing.expectEqual(@as(u32, Run.k - run_next_slots), Run.ring_len);
    try std.testing.expectEqualSlices(usize, &.{ 3, 4, 5, 6, 8, 9, 10 }, Run.ring[0..Run.ring_len]);
}

test "a task handed its waiter's worker after a burst starts its own burst's count at zero" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        const k = 2 * run_next_slots;
        const m = run_next_slots + 2;
        var ts: [k]*Job(u8) = undefined;
        var us: [m]*Job(u8) = undefined;
        /// The slots' fibers after the inner burst, by their index in
        /// `us`, or `m` + their index in `ts`.
        var held: [run_next_slots]?usize = @splat(null);
        var handed = false;
        const Unit = struct {};
        fn leaf(_: *Unit) u8 {
            return 1;
        }
        fn indexOf(f: *Fiber) usize {
            for (us, 0..) |j, i| if (&j.header.fiber == f) return i;
            for (ts, 0..) |j, i| if (&j.header.fiber == f) return m + i;
            unreachable;
        }
        /// The last of the outer burst, which its maker waits for first,
        /// so it runs on its maker's worker, handed over from its slot.
        fn inner(_: *Unit) u8 {
            const w = me().?;
            handed = w.current == &ts[k - 1].header.fiber;
            for (0..m) |i| us[i] = spawn(u8, Unit, leaf, .{}, .{}, false, false, false).job;
            for (&w.lifo, 0..) |*slot, i| if (slot.load(.seq_cst)) |f| {
                held[i] = indexOf(f);
            };
            for (us) |j| {
                _ = j.join();
                j.free();
            }
            return 1;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            for (0..k - 1) |i| ts[i] = spawn(u8, Unit, leaf, .{}, .{}, false, false, false).job;
            ts[k - 1] = spawn(u8, Unit, inner, .{}, .{}, false, false, false).job;
            var i: usize = k;
            while (i > 0) {
                i -= 1;
                _ = ts[i].join();
                ts[i].free();
            }
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.handed);
    // The inner burst's first task takes the slot its maker left; the next
    // four, counted from zero, each take the newest's slot, moving the one
    // before to the ring, so its fifth sits beside the outer burst's first
    // three; the last goes to the ring's tail.
    var slots: [run_next_slots]usize = undefined;
    for (Run.held, 0..) |i, n| slots[n] = i.?;
    std.mem.sort(usize, &slots, {}, std.sort.asc(usize));
    try std.testing.expectEqual([run_next_slots]usize{ 4, Run.m, Run.m + 1, Run.m + 2 }, slots);
}

test "a wait for the first of a burst, kept in a slot as the burst's later tasks swap the newest, hands it the worker" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        const k = 2 * run_next_slots;
        var ts: [k]*Job(u8) = undefined;
        var order: [k]u8 = undefined;
        var ran: u8 = 0;
        var first_in_slot = false;
        var handed = false;
        const Unit = struct { i: u8 = 0 };
        fn task(u: *Unit) u8 {
            if (u.i == 0) handed = me().?.current == &ts[0].header.fiber;
            order[ran] = u.i;
            ran += 1;
            return u.i;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            for (0..k) |i| ts[i] = spawn(u8, Unit, task, .{}, .{ .i = @as(u8, @intCast(i)) }, false, false, false).job;
            first_in_slot = nextHolds(me().?, &ts[0].header.fiber);
            for (ts) |j| {
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    // The burst's later tasks moved its fourth to seventh to the ring, not
    // its first; the wait for the first takes it from its slot and runs
    // it before the newest.
    try std.testing.expect(Run.first_in_slot);
    try std.testing.expect(Run.handed);
    try std.testing.expectEqual(@as(u8, 0), Run.order[0]);
}

test "a maker's count of swaps survives a slot emptied under it, and a wait restarts it" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        const k = 2 * run_next_slots;
        var ts: [k + 2 + run_next_slots + 1]*Job(u8) = undefined;
        var after_burst: u8 = 0;
        var after_emptied: u8 = 0;
        var last_to_tail = false;
        var after_wait: u8 = 0;
        var after_next: u8 = 0;
        const Unit = struct {};
        fn leaf(_: *Unit) u8 {
            return 1;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const w = me().?;
            const f = current().?;
            for (0..k) |i| ts[i] = spawn(u8, Unit, leaf, .{}, .{}, false, false, false).job;
            after_burst = f.made.spills;
            // A worker searching takes the oldest task left in a slot, as
            // `stealNext` does; here it goes to the ring, to run later.
            const oldest = &ts[0].header.fiber;
            if (takeFromNext(w, oldest)) _ = w.ring.push(oldest);
            // The next task takes the emptied slot; the one after finds
            // the slots full and goes to the ring's tail.
            ts[k] = spawn(u8, Unit, leaf, .{}, .{}, false, false, false).job;
            ts[k + 1] = spawn(u8, Unit, leaf, .{}, .{}, false, false, false).job;
            after_emptied = f.made.spills;
            last_to_tail = w.ring.lastIs(&ts[k + 1].header.fiber);
            // A sleep: the worker runs the tasks meanwhile.
            commitWait(beginWait(false), nowNs() + std.time.ns_per_ms);
            after_wait = f.made.spills;
            // The worker ran every task as this one slept: the next four
            // fill the slots, and the fifth swaps, counted from zero.
            for (k + 2..ts.len) |i| ts[i] = spawn(u8, Unit, leaf, .{}, .{}, false, false, false).job;
            after_next = f.made.spills;
            for (ts) |j| {
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u8, run_next_slots), Run.after_burst);
    try std.testing.expectEqual(@as(u8, run_next_slots), Run.after_emptied);
    try std.testing.expect(Run.last_to_tail);
    try std.testing.expectEqual(@as(u8, 0), Run.after_wait);
    try std.testing.expectEqual(@as(u8, 1), Run.after_next);
}

test "a task made while its maker computes runs beside it, from the maker's next yield check" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var maker_on: ?*Worker = null;
        var ran = std.atomic.Value(bool).init(false);
        var turns = std.atomic.Value(u64).init(0);
        var rounds: u32 = 0;
        const Unit = struct {};
        /// Beside its maker only once the maker has turned meanwhile,
        /// which it can only while the two run at once: this one makes
        /// no yield check.
        fn beside(_: *Unit) u8 {
            if (me() == maker_on) return 0;
            const from = turns.load(.seq_cst);
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (turns.load(.seq_cst) < from + 1000 and nowNs() < until) std.atomic.spinLoopHint();
            ran.store(turns.load(.seq_cst) >= from + 1000, .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            // A check may find no worker idle: the other one, between its
            // search and its sleep, counts as busy, so the check yields
            // to the task, which runs here. Rounds go on until one runs
            // beside its maker, or ten have not.
            while (rounds < 10 and !ran.load(.seq_cst)) : (rounds += 1) {
                testNapUntilOthersSleep();
                maker_on = me();
                const j = spawn(u8, Unit, beside, .{}, .{}, false, false, false).job;
                // The task is in this worker's run-next slot, and this one
                // computes, with a yield check each turn.
                const until = nowNs() + 2 * std.time.ns_per_s;
                while (!j.header.done.over() and nowNs() < until) {
                    _ = turns.fetchAdd(1, .seq_cst);
                    tick();
                }
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.ran.load(.seq_cst));
}

test "a task's maker that computes keeps its worker while an idle worker runs what it made" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var child_on = std.atomic.Value(?*Worker).init(null);
        var ok = false;
        const Unit = struct {};
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            // A check may find no worker idle: the other one, between its
            // search and its sleep, counts as busy, so the check yields,
            // and the child runs here or the maker moves. Rounds go on
            // until one keeps the maker on its worker while the other
            // runs the child, or ten have not.
            var rounds: u32 = 0;
            while (rounds < 10 and !ok) : (rounds += 1) {
                testNapUntilOthersSleep();
                const home = me();
                var moved = false;
                child_on.store(null, .seq_cst);
                const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
                // The child waits in this worker's run-next slot while
                // this one computes, checking each turn: the check leaves
                // it to the idle worker, which it wakes, and never yields.
                const until = nowNs() + 2 * std.time.ns_per_s;
                while (child_on.load(.seq_cst) == null and nowNs() < until) {
                    tick();
                    if (me() != home) moved = true;
                }
                const on = child_on.load(.seq_cst);
                ok = on != null and on != home and !moved;
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.ok);
}

test "a task's maker that computes yields to what it made when every other worker is busy" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var holding = std.atomic.Value(bool).init(false);
        var release = std.atomic.Value(bool).init(false);
        var child_on = std.atomic.Value(?*Worker).init(null);
        var ok = false;
        const Unit = struct {};
        /// Holds the other worker, with no yield check.
        fn hold(_: *Unit) u8 {
            holding.store(true, .seq_cst);
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!release.load(.seq_cst) and nowNs() < until) std.atomic.spinLoopHint();
            return 0;
        }
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const h = spawn(u8, Unit, hold, .{}, .{}, false, false, false).job;
            // Hand the holder to the other worker: yield until it runs there.
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!holding.load(.seq_cst) and nowNs() < until) yield();
            const home = me();
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            while (child_on.load(.seq_cst) == null and nowNs() < until) tick();
            ok = child_on.load(.seq_cst) == home;
            release.store(true, .seq_cst);
            _ = j.join();
            j.free();
            _ = h.join();
            h.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.ok);
}

test "a task's maker that computes yields to a local task it made, though a worker is idle" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var ran = std.atomic.Value(bool).init(false);
        var ok = false;
        const Unit = struct {};
        fn child(_: *Unit) u8 {
            ran.store(true, .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            testNapUntilOthersSleep();
            const j = spawn(u8, Unit, child, .{}, .{}, true, false, false).job;
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!ran.load(.seq_cst) and nowNs() < until) tick();
            ok = ran.load(.seq_cst);
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.ok);
}

test "two tasks that answer each other over a socket each wake the other into their own worker's run-next slot, waking no worker" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    // Which worker runs a woken side is a race between pollers, not
    // counted here: the worker that sees the answer wakes the side onto
    // itself, and another's look at that poller, the watcher's or one
    // going to sleep, can see it first. A slow build, or a side that
    // computes after it sends, keeps the two apart, each finding its
    // answer on its own worker. What each wake does with the side holds
    // however the race goes.
    const Run = struct {
        const trips = 2000;
        var count: WakeCount = .{};
        const Unit = struct {};
        fn send(r: *Registration) void {
            _ = std.posix.system.write(r.fd, "x", 1);
        }
        fn receive(r: *Registration) void {
            while (true) {
                const seen = edges(r, Registration.readable);
                var b: [1]u8 = undefined;
                const n: isize = @bitCast(std.posix.system.read(r.fd, &b, 1));
                if (n == 1) return;
                if (waitReady(r, Registration.readable, seen, null, false) != .ready) return;
            }
        }
        fn server(_: *Unit, r: *Registration) u8 {
            count.fibers[1].store(current().?, .seq_cst);
            for (0..trips) |_| {
                receive(r);
                send(r);
            }
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const fds = testTcpPair();
            const rs = [2]*Registration{ register(fds[0]).?, register(fds[1]).? };
            count.fibers[0].store(current().?, .seq_cst);
            const j = spawn(u8, Unit, server, .{rs[1]}, .{}, false, false, false).job;
            for (0..trips) |_| {
                send(rs[0]);
                receive(rs[0]);
            }
            // The server's end wakes this fiber from its own: not a wake
            // by an answer.
            test_wakes.store(null, .seq_cst);
            _ = j.join();
            j.free();
            for (rs, fds) |r, fd| {
                deregister(r);
                _ = std.posix.system.close(fd);
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    test_wakes.store(&Run.count, .seq_cst);
    defer test_wakes.store(null, .seq_cst);
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    const wakes = Run.count.wakes.load(.monotonic);
    try std.testing.expect(wakes != 0);
    try std.testing.expectEqual(wakes, Run.count.quiet.load(.monotonic));
}

/// A connected pair of loopback TCP sockets that do not block.
fn testTcpPair() [2]i32 {
    const posix = std.posix;
    const sys = posix.system;
    const l: i32 = @intCast(sys.socket(posix.AF.INET, posix.SOCK.STREAM, 0));
    var sa: sys.sockaddr.in = .{ .port = 0, .addr = @bitCast([4]u8{ 127, 0, 0, 1 }) };
    var len: posix.socklen_t = @sizeOf(sys.sockaddr.in);
    _ = sys.bind(l, @ptrCast(&sa), len);
    _ = sys.listen(l, 1);
    _ = sys.getsockname(l, @ptrCast(&sa), &len);
    const c: i32 = @intCast(sys.socket(posix.AF.INET, posix.SOCK.STREAM, 0));
    _ = sys.connect(c, @ptrCast(&sa), len);
    const a: i32 = @intCast(sys.accept(l, null, null));
    _ = sys.close(l);
    for ([2]i32{ a, c }) |fd| {
        if (builtin.os.tag == .linux) {
            _ = std.os.linux.fcntl(fd, std.os.linux.F.SETFL, @as(u32, @bitCast(std.os.linux.O{ .NONBLOCK = true })));
        } else {
            _ = std.c.fcntl(fd, std.c.F.SETFL, @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true })));
        }
    }
    return .{ a, c };
}

test "a deterministic run waits for bytes on their way on a socket before its clock jumps past the wait's deadline" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var timeouts: u32 = 0;
        const Unit = struct {};
        fn writer(_: *Unit, fd: i32) u8 {
            _ = std.posix.system.write(fd, "x", 1);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            for (0..200) |_| {
                const fds = testTcpPair();
                const r = register(fds[0]).?;
                const j = spawn(u8, Unit, writer, .{fds[1]}, .{}, false, false, false).job;
                if (waitReady(r, Registration.readable, edges(r, Registration.readable), nowNs() + std.time.ns_per_ms, false) != .ready) timeouts += 1;
                _ = j.join();
                j.free();
                deregister(r);
                _ = std.posix.system.close(fds[0]);
                _ = std.posix.system.close(fds[1]);
            }
        }
    };
    seed(1);
    defer deterministic.* = false;
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 0), Run.timeouts);
}

test "a look at a poller that holds no event returns at once, without giving up its thread" {
    if (!builtin.target.os.tag.isDarwin() and builtin.target.os.tag != .linux) return error.SkipZigTest;
    var p: Poller = .{};
    p.open();
    defer p.close();
    const fds = testPipe();
    defer for (fds) |fd| {
        _ = std.posix.system.close(fd);
    };
    var r: Registration = .{ .fd = fds[0], .poller = &p };
    try std.testing.expect(p.add(fds[0], &r));
    defer p.remove(fds[0]);
    // 2000 looks, as a busy worker makes every 61 turns and a sleeper at
    // each turn: on the Mac a `kevent` with a zero timeout gave up the
    // thread at each, about 12 µs (24 ms in all); the immediate form
    // takes about 0.15 µs. Best of three, against a loaded machine.
    var best: i96 = std.math.maxInt(i64);
    var fewest: isize = std.math.maxInt(isize);
    for (0..3) |_| {
        const before = std.posix.getrusage(std.posix.rusage.SELF);
        const start = nowNs();
        for (0..2000) |_| try std.testing.expect(!p.poll(0));
        best = @min(best, nowNs() - start);
        const after = std.posix.getrusage(std.posix.rusage.SELF);
        fewest = @min(fewest, (after.nvcsw - before.nvcsw) + (after.nivcsw - before.nivcsw));
    }
    try std.testing.expect(best < 4 * std.time.ns_per_ms);
    try std.testing.expect(fewest < 200);
    // And a look that holds one still reports it.
    _ = std.posix.system.write(fds[1], "x", 1);
    const seen = r.seen.load(.seq_cst);
    _ = p.poll(0);
    try std.testing.expect(r.seen.load(.seq_cst) != seen);
}

test "a look at a poller leaves its kick for the worker that sleeps in it" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    var p: Poller = .{};
    p.open();
    defer p.close();
    // A waker kicks the worker about to sleep in `p`; another worker,
    // going to sleep itself, looks at `p` first.
    p.kick();
    _ = p.poll(0);
    // The worker's sleep ends at once, not at its timeout.
    const start = nowNs();
    _ = p.poll(2 * std.time.ns_per_s);
    try std.testing.expect(nowNs() - start < std.time.ns_per_s);
}

test "a maker canceled as it waits, which then waits for the same task in a wait no cancel ends, is woken by the task's end" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var maker = std.atomic.Value(?*Fiber).init(null);
        var home: ?*Worker = null;
        var started_on = std.atomic.Value(?*Worker).init(null);
        var flag = std.atomic.Value(bool).init(false);
        var over = std.atomic.Value(bool).init(false);
        var waits_again = std.atomic.Value(bool).init(false);
        var again = false;
        var canceled = false;
        var got: u8 = 0;
        const Unit = struct {};
        /// Handed its maker's worker, it never stops, and ends only once
        /// its maker sleeps in its second wait (`Task.waitInto`).
        fn child(_: *Unit) u8 {
            started_on.store(me(), .seq_cst);
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!waits_again.load(.seq_cst) and nowNs() < until) std.atomic.spinLoopHint();
            // The maker's worker has nothing else to run once it sleeps.
            again = waits_again.load(.seq_cst) and testSpinUntilOthersSleep();
            return 7;
        }
        /// Cancels the maker once its task runs, and fails the test when
        /// the task's end never wakes it.
        fn canceler() void {
            while (started_on.load(.seq_cst) == null) std.atomic.spinLoopHint();
            flag.store(true, .seq_cst);
            interruptForCancelIn(maker.load(.seq_cst).?);
            const until = nowNs() + 10 * std.time.ns_per_s;
            while (!over.load(.seq_cst)) {
                if (nowNs() > until) @panic("the maker was never woken from its second wait");
                std.Thread.yield() catch {};
            }
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const f = current().?;
            maker.store(f, .seq_cst);
            const th = std.Thread.spawn(.{}, canceler, .{}) catch return;
            testNapUntilOthersSleep();
            home = me();
            // Its making wakes no worker, which could take the task first.
            f.made_woke = madeWakeStamp();
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            canceled = !j.waitEnd(&flag, null, null);
            waits_again.store(true, .seq_cst);
            _ = j.waitEnd(null, null, null);
            got = j.taken();
            j.free();
            over.store(true, .seq_cst);
            th.join();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.started_on.load(.seq_cst) == Run.home);
    try std.testing.expect(Run.canceled);
    try std.testing.expect(Run.again);
    try std.testing.expectEqual(@as(u8, 7), Run.got);
}

test "a cancel that comes while a task its maker handed its worker to runs ends only a wait a cancel may end" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var maker = std.atomic.Value(?*Fiber).init(null);
        var over = std.atomic.Value(bool).init(false);
        var flag = std.atomic.Value(bool).init(false);
        var cancels = std.atomic.Value(u64).init(0);
        var wrong: u32 = 0;
        const rounds = 20_000;
        const Unit = struct {};
        /// It ends straight back at its maker, or stops first, and then
        /// ends on either worker.
        fn leaf(_: *Unit, n: u32) u32 {
            if (n % 7 == 0) yield();
            return n + 1;
        }
        /// It hands its worker on in turn, while its maker waits.
        fn child(_: *Unit, n: u32) u32 {
            const j = spawn(u32, Unit, leaf, .{n}, .{}, false, false, false).job;
            defer j.free();
            return j.join();
        }
        fn canceler() void {
            while (!over.load(.seq_cst)) {
                if (maker.load(.seq_cst)) |f| interruptForCancelIn(f);
                _ = cancels.fetchAdd(1, .monotonic);
            }
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const f = current().?;
            const th = std.Thread.spawn(.{}, canceler, .{}) catch return;
            maker.store(f, .seq_cst);
            // Its thread may be slow to start on a busy machine.
            while (cancels.load(.monotonic) == 0) std.Thread.yield() catch {};
            for (0..rounds) |i| {
                const n: u32 = @intCast(i);
                const j = spawn(u32, Unit, child, .{n}, .{}, false, false, false).job;
                // Every other wait is one a cancel may end, its flag never
                // set, so it waits again; the rest, whose word moves by
                // plain stores (`movePlain`), never notice.
                if (n & 1 == 0) _ = j.join() else _ = j.waitEnd(&flag, null, null);
                if (j.taken() != n + 1) wrong += 1;
                j.free();
            }
            over.store(true, .seq_cst);
            th.join();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 0), Run.wrong);
}

test "a task made into an empty run-next slot wakes a sleeping worker, which runs it beside its maker with no check" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var child_on = std.atomic.Value(?*Worker).init(null);
        var ok = false;
        const Unit = struct {};
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            // The other worker listed asleep: whether it still searches
            // for a moment or sleeps, the making reaches it, by a wake or
            // by the notice it reads before it sleeps (`made_owed`).
            testNapUntilOthersSleep();
            const home = me();
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            // Computing with no yield check, as a build preempted by
            // signal does between the monitor's stops (no monitor stops a
            // test's fiber): the task runs beside it only if its making
            // reached the other worker.
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (child_on.load(.seq_cst) == null and nowNs() < until) std.atomic.spinLoopHint();
            const on = child_on.load(.seq_cst);
            ok = on != null and on != home and me() == home;
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.ok);
}

test "a task made while a searcher that passed its slot holds the count, its maker's wake held back, is taken once the searcher stops" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var pause: Pause = .{};
        var child_on = std.atomic.Value(?*Worker).init(null);
        var ok = false;
        const Unit = struct {};
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            testNapUntilOthersSleep();
            made_owed.store(0, .seq_cst);
            // Wake one other worker to search, and hold it once it has
            // found nothing, still counted as searching; the third sleeps
            // on, so the making looks past the fast path.
            test_searched.store(&pause, .seq_cst);
            notify();
            const give_up = nowNs() + 2 * std.time.ns_per_s;
            while (!pause.reached.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
            const home = me();
            // This maker woke a worker just now, as far as the bound
            // knows: its task's making wakes no one, and a searcher is
            // counted, so it leaves the notice alone.
            current().?.made_woke = madeWakeStamp();
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            pause.go.store(true, .seq_cst);
            // Computing with no yield check: the task runs beside it only
            // if the searcher, as it stops, reads the notice and looks
            // again.
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (child_on.load(.seq_cst) == null and nowNs() < until) std.atomic.spinLoopHint();
            const on = child_on.load(.seq_cst);
            ok = pause.reached.load(.seq_cst) and on != null and on != home and me() == home;
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 3;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.ok);
}

test "a maker that took back its own task makes tasks that wake no worker, one a thief took first leaves it waking, and a wait ends the quiet" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var child_on = std.atomic.Value(?*Worker).init(null);
        var stolen_quiet = true;
        var taken_quiet = false;
        var quiet_stayed = false;
        var quiet_noticed = true;
        var after_wait = true;
        var quiet_later = false;
        var woke_left: u8 = 1;
        var woke_after_wait = false;
        const Unit = struct {};
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        /// Make `child` and compute with no check until it runs elsewhere
        /// or `ms` pass: the worker it ran on, or null.
        fn makeAndSpin(ms: i96) struct { job: @FieldType(Spawned(u8, Unit), "job"), on: ?*Worker } {
            child_on.store(null, .seq_cst);
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            const until = nowNs() + ms * std.time.ns_per_ms;
            while (child_on.load(.seq_cst) == null and nowNs() < until) std.atomic.spinLoopHint();
            return .{ .job = j, .on = child_on.load(.seq_cst) };
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const f = current().?;
            // A task the other worker started first: its wait takes
            // nothing back, and the maker stays one that wakes.
            testNapUntilOthersSleep();
            const a = makeAndSpin(2000);
            _ = a.job.join();
            a.job.free();
            stolen_quiet = f.made.quiet;
            // A task taken back before any worker started it: its making
            // woke no one, as the maker's bound held (`made_woke`).
            testNapUntilOthersSleep();
            f.made_woke = madeWakeStamp();
            const b = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            _ = b.join();
            b.free();
            taken_quiet = f.made.quiet;
            // Quiet: the next task wakes no sleeper and leaves no notice;
            // with no monitor and no check it waits for the maker's wait.
            made_owed.store(0, .seq_cst);
            const c = makeAndSpin(50);
            quiet_stayed = c.on == null and sleepers.count.load(.seq_cst) + 1 == workersNow().len;
            quiet_noticed = made_owed.load(.seq_cst) != 0;
            _ = c.job.join();
            c.job.free();
            // Still quiet once the monitor's clock has moved on, as no
            // wait came between: the quiet is not timed.
            monitor_now.store(monitor_now.load(.monotonic) + (10 << made_wake_shift), .monotonic);
            const c2 = makeAndSpin(50);
            quiet_later = c2.on == null;
            _ = c2.job.join();
            c2.job.free();
            // A wait ends the quiet, and the bound on wakes: the next task
            // wakes the sleeper.
            f.made_woke = madeWakeStamp();
            testNap(std.time.ns_per_ms);
            woke_left = f.made_woke;
            testNapUntilOthersSleep();
            after_wait = f.made.quiet;
            // A wait may resume this fiber on either worker.
            const home = me();
            const d = makeAndSpin(2000);
            woke_after_wait = d.on != null and d.on != home;
            _ = d.job.join();
            d.job.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(!Run.stolen_quiet);
    try std.testing.expect(Run.taken_quiet);
    try std.testing.expect(Run.quiet_stayed);
    try std.testing.expect(!Run.quiet_noticed);
    try std.testing.expect(Run.quiet_later);
    try std.testing.expect(!Run.after_wait);
    try std.testing.expectEqual(@as(u8, 0), Run.woke_left);
    try std.testing.expect(Run.woke_after_wait);
}

test "a fiber stays 304 bytes" {
    // Every task's record holds one. At 320, `bench/tasks/wake.rig`'s
    // `chain` ran 8.5 to 9% slower on pup's E-cores, the one change found
    // on its path: a field that outgrows the padding needs a look there.
    try std.testing.expectEqual(304, @sizeOf(Fiber));
}

test "a maker that slept while a task it handed its worker to waited has slept: its next task wakes a worker" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var home: ?*Worker = null;
        var handed = false;
        var quiet_left = true;
        var woke_left: u8 = 1;
        var child_on = std.atomic.Value(?*Worker).init(null);
        var beside = false;
        const Unit = struct {};
        /// Handed its maker's worker, it starts there; stolen, elsewhere.
        fn napper(_: *Unit) u8 {
            handed = me() == home;
            testNap(5 * std.time.ns_per_ms);
            return 0;
        }
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const f = current().?;
            // The other worker may steal the task first, as it goes to
            // sleep: its maker then waits the usual way, which this does
            // not test, and another round goes on.
            var rounds: u32 = 0;
            while (rounds < 10 and !handed) : (rounds += 1) {
                testNapUntilOthersSleep();
                home = me();
                f.made_woke = madeWakeStamp();
                const n = spawn(u8, Unit, napper, .{}, .{}, false, false, false).job;
                _ = n.join();
                n.free();
                quiet_left = f.made.quiet;
                woke_left = f.made_woke;
            }
            // Computing, with no wait, until the other worker sleeps.
            if (!testSpinUntilOthersSleep()) return;
            const here = me();
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (child_on.load(.seq_cst) == null and nowNs() < until) std.atomic.spinLoopHint();
            const on = child_on.load(.seq_cst);
            beside = on != null and on != here;
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.handed);
    try std.testing.expect(!Run.quiet_left);
    try std.testing.expectEqual(@as(u8, 0), Run.woke_left);
    try std.testing.expect(Run.beside);
}

test "a fork run inline by a quiet maker wakes a worker for what it makes, and each is quiet by its own tasks" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var child_on = std.atomic.Value(?*Worker).init(null);
        var inlined = true;
        var quiet_before = false;
        var quiet_inside = true;
        var quiet_after = false;
        var quiet_nested = false;
        var beside = false;
        var taker_quiet = false;
        var quiet_left = true;
        const Unit = struct {};
        fn child(_: *Unit) u8 {
            child_on.store(me(), .seq_cst);
            return 0;
        }
        fn look(_: *Unit) u8 {
            const f = current().?;
            inlined = inlined and f.inline_top != null;
            quiet_inside = f.made.quiet;
            return 0;
        }
        /// Runs a fork of its own inline.
        fn nest(_: *Unit) u8 {
            fork(look);
            return 0;
        }
        fn maker(_: *Unit) u8 {
            inlined = inlined and current().?.inline_top != null;
            const here = me();
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (child_on.load(.seq_cst) == null and nowNs() < until) std.atomic.spinLoopHint();
            const on = child_on.load(.seq_cst);
            beside = on != null and on != here;
            _ = j.join();
            j.free();
            return 0;
        }
        /// Takes back a task it waits for.
        fn taker(_: *Unit) u8 {
            const f = current().?;
            inlined = inlined and f.inline_top != null;
            const j = spawn(u8, Unit, child, .{}, .{}, false, false, false).job;
            _ = j.join();
            j.free();
            taker_quiet = f.made.quiet;
            return 0;
        }
        fn fork(comptime f: anytype) void {
            const j = spawn(u8, Unit, f, .{}, .{}, false, true, true).job;
            _ = j.join();
            j.free();
        }
        /// On a task's own stack, which has room for a fork's.
        fn outer(_: *Unit) u8 {
            const f = current().?;
            // Quiet: it took back its own task, whose making woke no one.
            testNapUntilOthersSleep();
            f.made_woke = madeWakeStamp();
            _ = taker(&unit);
            quiet_before = f.made.quiet;
            inlined = true;
            fork(look);
            quiet_after = f.made.quiet;
            fork(nest);
            quiet_nested = f.made.quiet;
            // The quiet stays below while the fork makes a task.
            f.made_woke = 0;
            child_on.store(null, .seq_cst);
            fork(maker);
            // The other way: a maker not quiet stays so past a fork that is.
            testNapUntilOthersSleep();
            f.made_woke = madeWakeStamp();
            fork(taker);
            quiet_left = f.made.quiet;
            return 0;
        }
        var unit: Unit = .{};
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            const o = spawn(u8, Unit, outer, .{}, .{}, false, false, false).job;
            _ = o.join();
            o.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.inlined);
    try std.testing.expect(Run.quiet_before);
    try std.testing.expect(!Run.quiet_inside);
    try std.testing.expect(Run.quiet_after);
    try std.testing.expect(Run.quiet_nested);
    try std.testing.expect(Run.beside);
    try std.testing.expect(Run.taker_quiet);
    try std.testing.expect(!Run.quiet_left);
}

test "a run-next fork, which wakes no worker, is handed on at its maker's next recursive check" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var ran = std.atomic.Value(bool).init(false);
        var in_time = false;
        const Unit = struct {};
        fn mark(_: *Unit) u8 {
            ran.store(true, .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            testNapUntilOthersSleep();
            // A fork: a task that is not one wakes the sleeper
            // (`wakeForMade`), which would take it before any check.
            const j = spawn(u8, Unit, mark, .{}, .{}, false, false, true).job;
            // Computing in recursion: each call reads `waiting`, as
            // `rt.tickCall` does.
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (!ran.load(.seq_cst) and nowNs() < until) {
                if (waiting.load(.monotonic) != 0) tickCall();
            }
            in_time = ran.load(.seq_cst);
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.in_time);
}

test "a run-next fiber made as the other worker goes to sleep is handed on at its maker's next recursive check" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var ended = std.atomic.Value(bool).init(false);
        var ran = std.atomic.Value(bool).init(false);
        var misses: u32 = 0;
        const Unit = struct {};
        fn helper(_: *Unit) u8 {
            ended.store(true, .seq_cst);
            return 0;
        }
        fn mark(_: *Unit) u8 {
            ran.store(true, .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            testNapUntilOthersSleep();
            for (0..4000) |round| {
                ended.store(false, .seq_cst);
                ran.store(false, .seq_cst);
                // A task the other worker runs, which ends at once: that
                // worker then looks for work, finds none, and sleeps.
                const h = spawn(u8, Unit, helper, .{}, .{}, false, false, false).job;
                yield();
                while (!ended.load(.seq_cst)) std.atomic.spinLoopHint();
                // Made a little later each round, so some round makes it
                // as that worker goes to sleep.
                const until = nowNs() + @as(i96, @intCast(round % 80)) * 100;
                while (nowNs() < until) std.atomic.spinLoopHint();
                const j = spawn(u8, Unit, mark, .{}, .{}, false, false, false).job;
                // Computing in recursion: each call reads `waiting`, as
                // `rt.tickCall` does. A fiber the checks lose never runs
                // here; one left to the other worker, woken for it, runs
                // once the system gives that worker's thread the CPU,
                // which a loaded machine may take many milliseconds to do.
                const give_up = nowNs() + 2 * std.time.ns_per_s;
                while (!ran.load(.seq_cst) and nowNs() < give_up) {
                    if (waiting.load(.monotonic) != 0) tickCall();
                }
                // One check more, in case this thread lost the CPU past
                // the deadline before it made one.
                if (waiting.load(.monotonic) != 0) tickCall();
                if (!ran.load(.seq_cst)) misses += 1;
                _ = j.join();
                j.free();
                _ = h.join();
                h.free();
                if (misses != 0) break;
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 0), Run.misses);
}

test "a run-next fiber whose notice another worker's check took is handed on at the next recursive check" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var y_ready = std.atomic.Value(bool).init(false);
        var m_filled = std.atomic.Value(bool).init(false);
        var y_claimed = std.atomic.Value(bool).init(false);
        var ran = std.atomic.Value(bool).init(false);
        var in_time = false;
        const Unit = struct {};
        fn tiny(_: *Unit) u8 {
            return 0;
        }
        fn mark(_: *Unit) u8 {
            ran.store(true, .seq_cst);
            return 0;
        }
        /// Spin as recursion does, reading `waiting` each call, until
        /// `mark` has run or 50 ms pass.
        fn recurse() void {
            const until = nowNs() + 50 * std.time.ns_per_ms;
            while (!ran.load(.seq_cst) and nowNs() < until) {
                if (waiting.load(.monotonic) != 0) tickCall();
            }
            // One check more, in case this thread lost the CPU past the
            // deadline before it made one.
            if (waiting.load(.monotonic) != 0) tickCall();
        }
        /// On the other worker: make a task into its own slot, setting
        /// `waiting`; once the maker has filled its slot too, take the
        /// flag at a recursive check, which yields to its own task.
        fn other(_: *Unit) u8 {
            const g = spawn(u8, Unit, tiny, .{}, .{}, false, false, false).job;
            y_ready.store(true, .seq_cst);
            while (!m_filled.load(.seq_cst)) std.atomic.spinLoopHint();
            tickCall();
            y_claimed.store(true, .seq_cst);
            recurse();
            _ = g.join();
            g.free();
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            testNapUntilOthersSleep();
            const y = spawn(u8, Unit, other, .{}, .{}, false, false, false).job;
            // Off to the other worker: this one takes `other` from its
            // slot, and the woken one this fiber from the ring.
            yield();
            while (!y_ready.load(.seq_cst)) std.atomic.spinLoopHint();
            // The flag is set already, so filling the slot leaves it.
            const j = spawn(u8, Unit, mark, .{}, .{}, false, false, false).job;
            m_filled.store(true, .seq_cst);
            while (!y_claimed.load(.seq_cst)) std.atomic.spinLoopHint();
            recurse();
            in_time = ran.load(.seq_cst);
            _ = j.join();
            j.free();
            _ = y.join();
            y.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.in_time);
}

test "a run-next fiber filled as its worker switches, which then runs a fiber from the global queue, is handed on at that fiber's recursive checks" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        /// One hold of the searcher a round, so a round's release never
        /// meets the next round's hold.
        var pauses: [10]Pause = @splat(.{});
        var pause: *Pause = &pauses[0];
        var computer_fiber: ?*Fiber = null;
        var computer_epoch: u32 = 0;
        var napped = std.atomic.Value(bool).init(false);
        /// Whether a round began as the scenario needs: the other worker
        /// held as it ends a search that found nothing, still counted;
        /// no notice set; the computer alone in the global queue; this
        /// worker's slots empty; and the napper's timer due in its heap.
        var set = false;
        var in_time = false;
        const Unit = struct {};
        /// Sets its timer in the heap of the worker it runs on.
        fn napper(_: *Unit, until: i96) u8 {
            commitWait(beginWait(false), until);
            napped.store(true, .seq_cst);
            return 0;
        }
        /// Waits until a thread outside the workers wakes it, as a
        /// blocking call's thread does, which puts it in the global
        /// queue; then lets the searcher go and computes in recursion,
        /// each call reading `waiting`, as `rt.tickCall` does, until the
        /// napper has run or 300 ms pass.
        fn computer(_: *Unit) u8 {
            computer_fiber = current().?;
            computer_epoch = beginWait(false);
            commitWait(computer_epoch, null);
            pause.go.store(true, .seq_cst);
            const until = nowNs() + 300 * std.time.ns_per_ms;
            while (!napped.load(.seq_cst) and nowNs() < until) {
                if (waiting.load(.monotonic) != 0) tickCall();
            }
            // One check more, in case this thread lost the CPU past the
            // deadline before it made one.
            if (waiting.load(.monotonic) != 0) tickCall();
            in_time = napped.load(.seq_cst);
            return 0;
        }
        fn wakeFromOutside() void {
            _ = interrupt(computer_fiber.?, computer_epoch, false);
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // Pinned, so only this worker runs it.
            const w = pinHere().?;
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < pauses.len and !set) : (rounds += 1) {
                pause = &pauses[rounds];
                napped.store(false, .seq_cst);
                testNapUntilOthersSleep();
                // Each runs here, from this worker's slot, and waits: the
                // computer with no timer, the napper on a timer in this
                // worker's heap.
                const g = spawn(u8, Unit, computer, .{}, .{}, false, false, false).job;
                yield();
                const t0 = nowNs() + 50 * std.time.ns_per_ms;
                const f = spawn(u8, Unit, napper, .{t0}, .{}, false, false, false).job;
                yield();
                // Take the notices the two tasks' making left.
                if (waiting.load(.monotonic) != 0) tickCall();
                const asleep = testSpinUntilOthersSleep();
                // Wake the other worker to search, and hold it once it has
                // found nothing, still counted as searching.
                test_searched.store(pause, .seq_cst);
                if (asleep) notify();
                const give_up = nowNs() + std.time.ns_per_s;
                while (!pause.reached.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
                // The computer goes to the global queue, and wakes no
                // worker: one searches.
                if (std.Thread.spawn(.{}, wakeFromOutside, .{})) |th| th.join() else |_| {}
                while (nowNs() <= t0) std.atomic.spinLoopHint();
                set = asleep and pause.reached.load(.seq_cst) and searching.load(.seq_cst) == 1 and
                    waiting.load(.seq_cst) == 0 and global.count.load(.seq_cst) == 1 and !nextHeld(w, .seq_cst) and
                    w.timers.heap.items.len == 1 and !napped.load(.seq_cst);
                test_searched.store(null, .seq_cst);
                // This worker's next turn is a 61st: it services its
                // timers, which fills its slot with the napper as it runs
                // no fiber, and takes the computer from the global queue.
                if (set) w.tick = 60;
                _ = g.join();
                g.free();
                _ = f.join();
                f.free();
                pause.go.store(true, .seq_cst);
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set);
    try std.testing.expect(Run.in_time);
}

test "tasks made in turn and waited for in order start on the idle workers, woken as their maker's worker switches to the first" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var begun = std.atomic.Value(u32).init(0);
        var beside = false;
        var spreads: u32 = 0;
        var slept = false;
        const Unit = struct {};
        /// The first, run by handoff on its maker's worker: it makes no
        /// yield check, as a task in a build preempted by signal makes
        /// none, so the others start only on other workers, and only
        /// once one is woken for them. It computes until they all have,
        /// or 2 s pass.
        fn lead(_: *Unit) u8 {
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (begun.load(.seq_cst) < 3 and nowNs() < until) std.atomic.spinLoopHint();
            beside = begun.load(.seq_cst) == 3;
            return 0;
        }
        fn rest(_: *Unit) u8 {
            _ = begun.fetchAdd(1, .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            // Rounds go on only until one finds every other worker asleep
            // before the tasks are made, or ten have not.
            var rounds: u32 = 0;
            while (rounds < 10 and !slept) : (rounds += 1) {
                testNapUntilOthersSleep();
                if (!testSpinUntilOthersSleep()) continue;
                slept = true;
                begun.store(0, .seq_cst);
                test_spreads.store(0, .seq_cst);
                // All four wait in this worker's "run next" slots, which
                // no sleeper looks in, and, forks, wake no worker as they
                // are made (`wakeForMade`).
                const j1 = spawn(u8, Unit, lead, .{}, .{}, false, false, true).job;
                const j2 = spawn(u8, Unit, rest, .{}, .{}, false, false, true).job;
                const j3 = spawn(u8, Unit, rest, .{}, .{}, false, false, true).job;
                const j4 = spawn(u8, Unit, rest, .{}, .{}, false, false, true).job;
                // The wait hands this worker to the first while the
                // others wait in its slots: the switch wakes a worker for
                // them (`spread`), which takes the oldest (`stealNext`)
                // and, the last searching, wakes the next.
                _ = j1.join();
                spreads = test_spreads.load(.seq_cst);
                _ = j2.join();
                _ = j3.join();
                _ = j4.join();
                j1.free();
                j2.free();
                j3.free();
                j4.free();
            }
        }
    };
    workers_override.* = 4;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.slept);
    try std.testing.expect(Run.spreads >= 1);
    try std.testing.expect(Run.beside);
}

test "an idle worker wakes for the descriptors of a busy one" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var home: ?*Worker = null;
        /// Whether the other worker slept as the byte was written.
        var asleep = false;
        /// The worker the reader ran on once the byte came.
        var read_on = std.atomic.Value(?*Worker).init(null);
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            if (waitReady(r, Registration.readable, edges(r, Registration.readable), null, false) == .ready) read_on.store(me(), .seq_cst);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // Pinned, so this worker stays busy with it, and holds the
            // descriptor, registered here.
            home = pinHere();
            // A round whose other worker is not asleep within 2 s of
            // this one's computing is tried again, up to ten.
            var rounds: u32 = 0;
            while (rounds < 10 and !asleep) : (rounds += 1) round();
        }
        fn round() void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            read_on.store(null, .seq_cst);
            const j = spawn(u8, Unit, reader, .{r}, .{}, false, false, false).job;
            // Nap until the reader waits: this worker runs it, then sleeps
            // holding the descriptor, and wakes, which has a sleeping
            // worker watch (`passWatch`).
            const ready_by = nowNs() + 2 * std.time.ns_per_s;
            testNap(std.time.ns_per_ms);
            while (r.waiting.load(.seq_cst) == 0 and nowNs() < ready_by) testNap(std.time.ns_per_ms);
            testNapUntilOthersSleep();
            // Busy a while, so the other worker, woken for this one's
            // timer, has gone back to sleep with nothing to wake it for.
            const until = nowNs() + 30 * std.time.ns_per_ms;
            while (nowNs() < until) std.atomic.spinLoopHint();
            asleep = testSpinUntilOthersSleep();
            _ = std.posix.system.write(fds[1], "x", 1);
            // This worker makes no check from here, so only the other
            // worker's look at its poller sees the byte, and that worker
            // runs the reader it wakes. The limit only ends a run whose
            // watch is broken.
            if (asleep) {
                const give_up = nowNs() + 10 * std.time.ns_per_s;
                while (read_on.load(.seq_cst) == null and nowNs() < give_up) std.atomic.spinLoopHint();
            }
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    const on = Run.read_on.load(.seq_cst);
    try std.testing.expect(Run.asleep);
    try std.testing.expect(on != null);
    try std.testing.expect(on != Run.home);
}

test "a sleeping worker that leaves its wait to trim its heap has another watch its descriptors" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var home: ?*Worker = null;
        var fds: [2]i32 = .{ -1, -1 };
        /// Whether the other worker slept as the trim began.
        var asleep = false;
        /// Whether the byte was read while the trim went on.
        var in_trim = false;
        /// The worker the reader ran on once the byte came.
        var read_on = std.atomic.Value(?*Worker).init(null);
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            if (waitReady(r, Registration.readable, edges(r, Registration.readable), null, false) == .ready) read_on.store(me(), .seq_cst);
            return 0;
        }
        /// The trim of the home worker, asleep holding the descriptor
        /// with no watch held: the byte comes, and the trim lasts until
        /// another worker's look wakes the reader. The limit only ends a
        /// run whose watch is broken.
        fn trim() void {
            asleep = testSpinUntilOthersSleep();
            _ = std.posix.system.write(fds[1], "x", 1);
            const give_up = nowNs() + 10 * std.time.ns_per_s;
            while (read_on.load(.seq_cst) == null and nowNs() < give_up) std.atomic.spinLoopHint();
            in_trim = read_on.load(.seq_cst) != null;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // Pinned, so the join below puts this worker to sleep holding
            // the descriptor, registered here.
            home = pinHere();
            fds = testPipe();
            const r = register(fds[0]).?;
            const j = spawn(u8, Unit, reader, .{r}, .{}, false, false, false).job;
            const ready_by = nowNs() + 2 * std.time.ns_per_s;
            testNap(std.time.ns_per_ms);
            while (r.waiting.load(.seq_cst) == 0 and nowNs() < ready_by) testNap(std.time.ns_per_ms);
            testNapUntilOthersSleep();
            // Its next sleep trims once asleep `trim_first`, by which time
            // every worker has slept through a whole watch, so none holds
            // it.
            home.?.trim_wait = trim_first;
            trim_worker_for_test.store(home, .seq_cst);
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    trim_hook_for_test = Run.trim;
    defer trim_hook_for_test = null;
    defer trim_worker_for_test.store(null, .seq_cst);
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    const on = Run.read_on.load(.seq_cst);
    try std.testing.expect(Run.asleep);
    try std.testing.expect(Run.in_trim);
    try std.testing.expect(on != null);
    try std.testing.expect(on != Run.home);
}

test "a busy worker's descriptors stay watched when the sleeper kicked to watch them leaves its sleep" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var home: ?*Worker = null;
        /// The pipe whose byte wakes this worker, and its registration.
        var bell: [2]i32 = .{ -1, -1 };
        var rung: ?*Registration = null;
        /// Whether a round began with every worker asleep with no
        /// deadline, none watching, this one holding two descriptors.
        var set = std.atomic.Value(bool).init(false);
        /// The worker the computing task ran on.
        var spun_on = std.atomic.Value(?*Worker).init(null);
        var done = std.atomic.Value(bool).init(false);
        /// Whether another worker's look at this one's poller saw the byte.
        var seen = false;
        /// Set as the bell rings: the next sleeper to wake is held, awake
        /// and still listed, until it is popped for work.
        var holding = std.atomic.Value(bool).init(false);
        /// The sleeper held; whether it was let go, and whether by a pop.
        var held = std.atomic.Value(?*Worker).init(null);
        var let_go = std.atomic.Value(bool).init(false);
        var popped = std.atomic.Value(bool).init(false);
        /// From just after the byte is written: the looks at this
        /// worker's poller that began with the byte unseen.
        var counting = std.atomic.Value(bool).init(false);
        var byte_reg: *Registration = undefined;
        var unseen: u32 = undefined;
        var looks = std.atomic.Value(u32).init(0);
        /// The longest a watcher asked to sleep before a look.
        var longest = std.atomic.Value(i64).init(0);
        /// Ends a run that is stuck, however slowly the system runs these
        /// threads: no check rests on how long anything took.
        const stuck = 20 * std.time.ns_per_s;
        const Unit = struct {};
        /// Waits on the blocking pool for the bell to wake this worker,
        /// then computes without a check.
        fn spinner(_: *Unit) u8 {
            _ = blocking(ringer, .{});
            spun_on.store(me(), .seq_cst);
            const give_up = nowNs() + 3 * stuck;
            while (!done.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
            return 0;
        }
        /// `wake_hook_for_test`: the sleeper this worker kicks to watch
        /// (`passWatch`) goes no further until `notify` has popped it. One
        /// that woke of itself, to trim its heap, may be held instead: the
        /// task then runs on the other, and the round does not count.
        fn hold(w: *Worker) void {
            if (w == home or !holding.swap(false, .seq_cst)) return;
            held.store(w, .seq_cst);
            const give_up = nowNs() + stuck;
            while (w.woken.load(.seq_cst) == 0 and spun_on.load(.seq_cst) == null and nowNs() < give_up) std.atomic.spinLoopHint();
            popped.store(w.woken.load(.seq_cst) != 0, .seq_cst);
            let_go.store(true, .seq_cst);
        }
        /// `watch_hook_for_test`.
        fn asked(wait: i96) void {
            _ = longest.fetchMax(@intCast(wait), .seq_cst);
        }
        /// `look_hook_for_test`.
        fn looking(v: *Worker) void {
            if (v != home or !counting.load(.seq_cst)) return;
            if (edges(byte_reg, Registration.readable) == unseen) _ = looks.fetchAdd(1, .seq_cst);
        }
        /// Off the workers: once every worker sleeps with no deadline and
        /// none watches, ring the bell, which only this worker's own wait
        /// sees. It leaves its wait and kicks a sleeper to watch
        /// (`passWatch`), which is held; then this call returns, and its
        /// task, queued from off the workers, pops that sleeper
        /// (`notify`), still listed, before it can watch.
        fn ringer() u8 {
            const quiet = testSpinUntilUnwatched(null, nowReal() + stuck) and home.?.poller.count.load(.seq_cst) == 2 and rung.?.waiting.load(.seq_cst) != 0;
            set.store(quiet, .seq_cst);
            holding.store(quiet, .seq_cst);
            _ = std.posix.system.write(bell[1], "x", 1);
            const by = nowNs() + stuck;
            while (quiet and held.load(.seq_cst) == null and nowNs() < by) std.atomic.spinLoopHint();
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // Pinned, so it holds the descriptors, registered here.
            home = pinHere();
            _ = workersRunning();
            // Nearly every round sets up: 1 of 20,000 did not on 8 CPUs that
            // 24 busy loops shared.
            var rounds: u32 = 0;
            while (rounds < 100 and !set.load(.seq_cst)) : (rounds += 1) round();
        }
        fn round() void {
            const fds = testPipe();
            const r = register(fds[0]).?;
            bell = testPipe();
            rung = register(bell[0]).?;
            spun_on.store(null, .seq_cst);
            held.store(null, .seq_cst);
            let_go.store(false, .seq_cst);
            popped.store(false, .seq_cst);
            done.store(false, .seq_cst);
            testNapUntilOthersSleep();
            // This worker runs the task, which waits on the pool, then
            // sleeps holding both descriptors; the others watch until it
            // has slept through a whole watch. The bell wakes it, and the
            // sleeper it kicks runs the task instead of watching: that
            // worker computes, and so does this one.
            const j = spawn(u8, Unit, spinner, .{}, .{}, false, false, false).job;
            _ = waitReady(rung.?, Registration.readable, edges(rung.?, Registration.readable), null, false);
            if (set.load(.seq_cst)) {
                const by = nowNs() + stuck;
                while ((spun_on.load(.seq_cst) == null or !let_go.load(.seq_cst)) and nowNs() < by) std.atomic.spinLoopHint();
                if (spun_on.load(.seq_cst) == null or !popped.load(.seq_cst)) set.store(false, .seq_cst);
            }
            if (set.load(.seq_cst)) {
                // Two workers compute, making no check, until the byte
                // is seen: only the third worker's look at this one's
                // poller sees it, and with the watch lost none ever looks.
                byte_reg = r;
                unseen = edges(r, Registration.readable);
                _ = std.posix.system.write(fds[1], "x", 1);
                counting.store(true, .seq_cst);
                const give_up = nowNs() + stuck;
                while (edges(r, Registration.readable) == unseen and nowNs() < give_up) std.atomic.spinLoopHint();
                seen = edges(r, Registration.readable) != unseen;
                counting.store(false, .seq_cst);
            }
            done.store(true, .seq_cst);
            _ = j.join();
            holding.store(false, .seq_cst);
            j.free();
            deregister(r);
            deregister(rung.?);
            for ([_]i32{ fds[0], fds[1], bell[0], bell[1] }) |fd| _ = std.posix.system.close(fd);
        }
    };
    wake_hook_for_test = Run.hold;
    defer wake_hook_for_test = null;
    watch_hook_for_test = Run.asked;
    defer watch_hook_for_test = null;
    look_hook_for_test = Run.looking;
    defer look_hook_for_test = null;
    workers_override.* = 3;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set.load(.seq_cst));
    try std.testing.expect(Run.spun_on.load(.seq_cst) != Run.home);
    try std.testing.expect(Run.seen);
    // How soon it is seen, in what the watcher does and not in time: it
    // asked to sleep a millisecond at most before each look, and few
    // looks began after the byte was written and missed it.
    try std.testing.expect(Run.longest.load(.seq_cst) > 0);
    try std.testing.expect(Run.longest.load(.seq_cst) <= std.time.ns_per_ms);
    try std.testing.expect(Run.looks.load(.seq_cst) <= 2);
}

test "a busy worker that took its first descriptor has a sleeping worker watch it" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        /// Whether a round began with the other worker asleep with no
        /// deadline and no watch, this one holding no descriptor.
        var set = false;
        /// How long after the byte was written the other worker's look
        /// at this one's poller saw it.
        var seen_after: i96 = -1;
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            _ = waitReady(r, Registration.readable, edges(r, Registration.readable), null, false);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const w = pinHere().?;
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < 10 and !set) : (rounds += 1) {
                testNapUntilOthersSleep();
                set = w.poller.count.load(.seq_cst) == 0 and testSpinUntilUnwatched(w, nowReal() + 100 * std.time.ns_per_ms);
                if (!set) continue;
                // Its first descriptor, and a reader that waits on it,
                // which this worker runs and then comes back here (`loop`).
                const fds = testPipe();
                const r = register(fds[0]).?;
                const j = spawn(u8, Unit, reader, .{r}, .{}, false, false, false).job;
                yield();
                // No check from here: only the other worker's look at this
                // one's poller sees the byte. The limit only ends a run
                // whose watch was never taken.
                const before = edges(r, Registration.readable);
                const wrote = nowNs();
                _ = std.posix.system.write(fds[1], "x", 1);
                const give_up = wrote + 300 * std.time.ns_per_ms;
                while (edges(r, Registration.readable) == before and nowNs() < give_up) std.atomic.spinLoopHint();
                if (edges(r, Registration.readable) != before) seen_after = nowNs() - wrote;
                _ = j.join();
                j.free();
                deregister(r);
                _ = std.posix.system.close(fds[0]);
                _ = std.posix.system.close(fds[1]);
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set);
    try std.testing.expect(Run.seen_after >= 0);
    try std.testing.expect(Run.seen_after < 50 * std.time.ns_per_ms);
}

test "a busy worker's first descriptor, taken while worker 0 computes, has a sleeping worker watch it" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        /// Whether a round began with worker 0 computing, worker 1
        /// awake, worker 2 asleep with no deadline and no watch, and no
        /// poller holding a descriptor.
        var set = std.atomic.Value(bool).init(false);
        /// How long after the byte was written a look at the poller that
        /// holds its pipe saw it.
        var seen_after: i96 = -1;
        var on_one = std.atomic.Value(bool).init(false);
        var computing = std.atomic.Value(bool).init(false);
        var done = std.atomic.Value(bool).init(false);
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            _ = waitReady(r, Registration.readable, edges(r, Registration.readable), null, false);
            return 0;
        }
        /// Whether worker 2 alone sleeps, unwoken, with no deadline, and
        /// none watches, three watches on end, by `limit`.
        fn unwatched(limit: i96) bool {
            const ws = workersNow();
            var since: ?i96 = null;
            while (true) {
                const now = nowReal();
                const quiet = sleepers.count.load(.seq_cst) == 1 and ws[2].idle.load(.seq_cst) != 0 and
                    watcher.load(.seq_cst) == null and ws[2].woken.load(.seq_cst) == 0 and
                    ws[2].sleep_due.load(.seq_cst) == no_due;
                if (!quiet) {
                    since = null;
                } else if (since) |t| {
                    if (now - t >= 3 * watch_every) return true;
                } else since = now;
                if (now >= limit) return false;
                std.atomic.spinLoopHint();
            }
        }
        /// Moves to worker 1 and stays; once worker 0 computes and worker
        /// 2 sleeps unwatched, registers a pipe, the first descriptor any
        /// poller holds (worker 0's on the Mac, its own on Linux), runs a
        /// reader that waits on it, and computes.
        fn registrar(_: *Unit) u8 {
            const ws = workersNow();
            while (me() != &ws[1]) testMove();
            _ = pinHere();
            on_one.store(true, .seq_cst);
            const by = nowReal() + 2 * std.time.ns_per_s;
            while (!computing.load(.seq_cst) and nowReal() < by) std.atomic.spinLoopHint();
            const held = ws[0].poller.count.load(.seq_cst) + ws[1].poller.count.load(.seq_cst) + ws[2].poller.count.load(.seq_cst);
            const ok = computing.load(.seq_cst) and held == 0 and unwatched(nowReal() + 200 * std.time.ns_per_ms);
            const fds = testPipe();
            const r = register(fds[0]).?;
            const j = spawn(u8, Unit, reader, .{r}, .{}, false, false, false).job;
            yield();
            // No check from here, on this worker or worker 0: only worker
            // 2's look sees the byte. The limit only ends a run whose
            // watch was never taken.
            if (ok and me() == &ws[1]) {
                set.store(true, .seq_cst);
                const before = edges(r, Registration.readable);
                const wrote = nowNs();
                _ = std.posix.system.write(fds[1], "x", 1);
                const give_up = wrote + 300 * std.time.ns_per_ms;
                while (edges(r, Registration.readable) == before and nowNs() < give_up) std.atomic.spinLoopHint();
                if (edges(r, Registration.readable) != before) seen_after = nowNs() - wrote;
            } else _ = std.posix.system.write(fds[1], "x", 1);
            done.store(true, .seq_cst);
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = pinHere();
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < 10 and !set.load(.seq_cst)) : (rounds += 1) {
                on_one.store(false, .seq_cst);
                computing.store(false, .seq_cst);
                done.store(false, .seq_cst);
                const j = spawn(u8, Unit, registrar, .{}, .{}, false, false, false).job;
                const by = nowNs() + 2 * std.time.ns_per_s;
                while (!on_one.load(.seq_cst) and nowNs() < by) testNap(std.time.ns_per_ms);
                // Computes, making no check, until the registrar is done.
                computing.store(true, .seq_cst);
                const give_up = nowNs() + 2 * std.time.ns_per_s;
                while (!done.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
                _ = j.join();
                j.free();
            }
        }
    };
    workers_override.* = 3;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set.load(.seq_cst));
    try std.testing.expect(Run.seen_after >= 0);
    try std.testing.expect(Run.seen_after < 50 * std.time.ns_per_ms);
}

test "while worker 0 computes, more sockets than a look reads, registered by another worker, wait no longer than a few watches" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const n = 200;
    const Run = struct {
        var fds: [n][2]i32 = undefined;
        var regs: [n]*Registration = undefined;
        /// Whether every reader waited, and every worker but 0 slept, as
        /// the bytes were written.
        var set = false;
        /// How long after the bytes were written the last reader ran.
        var all_after: i96 = -1;
        var started_all = std.atomic.Value(bool).init(false);
        var woke = std.atomic.Value(u32).init(0);
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            if (waitReady(r, Registration.readable, edges(r, Registration.readable), null, false) == .ready) _ = woke.fetchAdd(1, .seq_cst);
            return 0;
        }
        fn waitingNow() u32 {
            var k: u32 = 0;
            for (regs) |r| k += @intFromBool(r.waiting.load(.seq_cst) != 0);
            return k;
        }
        /// Spin, making no check, until every worker but this one has
        /// slept three watches on end, or until `limit`: whether they
        /// have. Then a look that sees the bytes is the watcher's, or a
        /// sleeper's own wait in the poller that holds them.
        fn settled(limit: i96) bool {
            var since: ?i96 = null;
            while (true) {
                const now = nowReal();
                if (sleepers.count.load(.seq_cst) + 1 != workersNow().len) {
                    since = null;
                } else if (since) |t| {
                    if (now - t >= 3 * watch_every) return true;
                } else since = now;
                if (now >= limit) return false;
                std.atomic.spinLoopHint();
            }
        }
        /// On worker 1: registers the pipes (in worker 0's poller on the
        /// Mac, its own on Linux), starts a reader on each, and waits for
        /// them.
        fn registrar(_: *Unit) u8 {
            const ws = workersNow();
            while (me() != &ws[1]) testMove();
            _ = pinHere();
            var jobs: [n]*Job(u8) = undefined;
            for (0..n) |i| {
                fds[i] = testPipe();
                regs[i] = register(fds[i][0]).?;
            }
            for (0..n) |i| jobs[i] = spawn(u8, Unit, reader, .{regs[i]}, .{}, false, false, false).job;
            const by = nowNs() + 2 * std.time.ns_per_s;
            while (waitingNow() < n and nowNs() < by) testNap(std.time.ns_per_ms);
            started_all.store(true, .seq_cst);
            for (jobs) |j| {
                _ = j.join();
                j.free();
            }
            for (0..n) |i| {
                deregister(regs[i]);
                _ = std.posix.system.close(fds[i][0]);
                _ = std.posix.system.close(fds[i][1]);
            }
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = pinHere();
            _ = workersRunning();
            const j = spawn(u8, Unit, registrar, .{}, .{}, false, false, false).job;
            const by = nowNs() + 3 * std.time.ns_per_s;
            while (!started_all.load(.seq_cst) and nowNs() < by) testNap(std.time.ns_per_ms);
            // Computes, making no check, from here until every reader ran.
            set = started_all.load(.seq_cst) and waitingNow() == n and settled(nowReal() + 2 * std.time.ns_per_s);
            const wrote = nowNs();
            for (fds) |p| _ = std.posix.system.write(p[1], "x", 1);
            const give_up = wrote + 2 * std.time.ns_per_s;
            while (woke.load(.seq_cst) < n and nowNs() < give_up) std.atomic.spinLoopHint();
            if (woke.load(.seq_cst) == n) all_after = nowNs() - wrote;
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 3;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set);
    try std.testing.expect(Run.all_after >= 0);
    try std.testing.expect(Run.all_after < 50 * std.time.ns_per_ms);
}

test "a socket's event is seen within a few ms while worker 0 computes and every other worker is busy" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        /// Whether a round began with all three workers busy, none
        /// asleep, and no poller holding a descriptor.
        var set = std.atomic.Value(bool).init(false);
        /// How long after the byte was written a look saw it.
        var seen_after: i96 = -1;
        var on_one = std.atomic.Value(bool).init(false);
        var on_two = std.atomic.Value(bool).init(false);
        var computing = std.atomic.Value(bool).init(false);
        var done = std.atomic.Value(bool).init(false);
        const Unit = struct {};
        fn reader(_: *Unit, r: *Registration) u8 {
            _ = waitReady(r, Registration.readable, edges(r, Registration.readable), null, false);
            return 0;
        }
        /// Moves to the worker `i` and stays there.
        fn moveTo(i: usize) void {
            const ws = workersNow();
            while (me() != &ws[i]) testMove();
            _ = pinHere();
        }
        /// Whether no worker sleeps, 3 ms on end, by `limit`: making
        /// yield checks, as a loop does, while it waits.
        fn allBusy(limit: i96) bool {
            var since: ?i96 = null;
            while (true) {
                const now = nowReal();
                if (sleepers.count.load(.seq_cst) != 0) {
                    since = null;
                } else if (since) |t| {
                    if (now - t >= 3 * std.time.ns_per_ms) return true;
                } else since = now;
                if (now >= limit) return false;
                tick();
            }
        }
        /// On worker 2: computes, making no check, until the round ends.
        fn spinner(_: *Unit) u8 {
            moveTo(2);
            on_two.store(true, .seq_cst);
            const give_up = nowNs() + 2 * std.time.ns_per_s;
            while (!done.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
            return 0;
        }
        /// On worker 1: once worker 0 computes and worker 2 spins,
        /// registers a pipe, the first descriptor any poller holds, runs
        /// a reader that waits on it, and runs a loop that makes yield
        /// checks while a byte is written.
        fn looper(_: *Unit) u8 {
            moveTo(1);
            const ws = workersNow();
            on_one.store(true, .seq_cst);
            const by = nowReal() + 2 * std.time.ns_per_s;
            while (!(computing.load(.seq_cst) and on_two.load(.seq_cst)) and nowReal() < by) tick();
            const held = ws[0].poller.count.load(.seq_cst) + ws[1].poller.count.load(.seq_cst) + ws[2].poller.count.load(.seq_cst);
            const ok = computing.load(.seq_cst) and on_two.load(.seq_cst) and held == 0 and allBusy(nowReal() + 200 * std.time.ns_per_ms);
            const fds = testPipe();
            const r = register(fds[0]).?;
            const j = spawn(u8, Unit, reader, .{r}, .{}, false, false, false).job;
            yield();
            if (ok and me() == &ws[1] and sleepers.count.load(.seq_cst) == 0) {
                set.store(true, .seq_cst);
                const before = edges(r, Registration.readable);
                const wrote = nowNs();
                _ = std.posix.system.write(fds[1], "x", 1);
                // Worker 0 computes 300 ms from here at least; the limit
                // only ends a run whose looks never come.
                const give_up = wrote + 250 * std.time.ns_per_ms;
                while (edges(r, Registration.readable) == before and nowNs() < give_up) tick();
                if (edges(r, Registration.readable) != before) seen_after = nowNs() - wrote;
            } else _ = std.posix.system.write(fds[1], "x", 1);
            done.store(true, .seq_cst);
            _ = j.join();
            j.free();
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            _ = pinHere();
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < 10 and !set.load(.seq_cst)) : (rounds += 1) {
                on_one.store(false, .seq_cst);
                on_two.store(false, .seq_cst);
                computing.store(false, .seq_cst);
                done.store(false, .seq_cst);
                const a = spawn(u8, Unit, looper, .{}, .{}, false, false, false).job;
                const b = spawn(u8, Unit, spinner, .{}, .{}, false, false, false).job;
                const by = nowNs() + 2 * std.time.ns_per_s;
                while (!(on_one.load(.seq_cst) and on_two.load(.seq_cst)) and nowNs() < by) testNap(std.time.ns_per_ms);
                // Computes, making no check, as a recursion without a
                // loop does, until the round ends and for 300 ms at least.
                computing.store(true, .seq_cst);
                const least = nowNs() + 300 * std.time.ns_per_ms;
                const give_up = nowNs() + 2 * std.time.ns_per_s;
                while ((!done.load(.seq_cst) or nowNs() < least) and nowNs() < give_up) std.atomic.spinLoopHint();
                for ([_]*Job(u8){ a, b }) |j| {
                    _ = j.join();
                    j.free();
                }
            }
        }
    };
    workers_override.* = 3;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.set.load(.seq_cst));
    try std.testing.expect(Run.seen_after >= 0);
    try std.testing.expect(Run.seen_after < 20 * std.time.ns_per_ms);
}

test "a batch the watcher reads from a short-fibered worker's poller is not kept from a worker going to sleep" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    // No clock bounds what it checks: the watcher's look, and worker 0's
    // thread, may each wait milliseconds for a CPU on a loaded machine.
    // A batch kept on worker 1 shows as the other reader waiting for
    // the first to end, or for worker 0 to sleep and be woken.
    //
    // So the test leans on no timed path taking the kept reader in worker
    // 0's place while the first fiber computes, up to the 2 s limit, but
    // one that sleeps worker 0 first: that is why `slept` is checked. A
    // kept batch is run today only after worker 0 sleeps and something
    // wakes it (the mutant that keeps every batch: 20 runs of 20, about
    // 10 ms late, each failing on `slept`). The computing fiber makes no
    // yield check, and a signal's stop (`rt.preempt`, off in this build)
    // reaches only a program's own code (`inCode`). A change that lets a
    // timed stop or wake reach worker 0 without a sleep must recheck this
    // test.
    const Run = struct {
        var fds: [2][2]i32 = undefined;
        var regs: [2]*Registration = undefined;
        /// Whether a round began with both readers waiting, worker 0
        /// computing, and worker 1 asleep holding the watch, and the
        /// watcher read both bytes before either reader ran: not when
        /// worker 0's thread stopped between its writes, and its own look
        /// read the second.
        var set = std.atomic.Value(bool).init(false);
        /// Whether the reader that did not compute ran while the other
        /// still computed, on worker 0, which had not slept since it
        /// stopped computing: it took the reader at its first look.
        var other_taken = std.atomic.Value(bool).init(false);
        /// Worker 0's sleeps as it stopped computing.
        var slept_at_stop: u64 = 0;
        var turn = std.atomic.Value(u32).init(0);
        var go = std.atomic.Value(bool).init(false);
        var halted = std.atomic.Value(bool).init(false);
        var ran = std.atomic.Value(u32).init(0);
        var first_done = std.atomic.Value(bool).init(false);
        /// Each reader's edges before the writes, and whether both had
        /// come as the first reader ran.
        var before: [2]u32 = .{ 0, 0 };
        var both_read = std.atomic.Value(bool).init(false);
        const Unit = struct {};
        /// The first reader to run tells worker 0 to stop, then computes,
        /// making no check, until the other has run, or for 2 s: worker 1
        /// runs nothing else meanwhile, so the other runs on worker 0 or
        /// only after this one ends.
        fn reader(_: *Unit, r: *Registration) u8 {
            _ = waitReady(r, Registration.readable, edges(r, Registration.readable), null, false);
            if (turn.fetchAdd(1, .seq_cst) == 0) {
                both_read.store(edges(regs[0], Registration.readable) != before[0] and edges(regs[1], Registration.readable) != before[1], .seq_cst);
                go.store(true, .seq_cst);
                const give_up = nowNs() + 2 * std.time.ns_per_s;
                while (ran.load(.seq_cst) == 0 and nowNs() < give_up) std.atomic.spinLoopHint();
                first_done.store(true, .seq_cst);
            } else {
                const ws = workersNow();
                const first_computes = !first_done.load(.seq_cst);
                const on_zero = me() == &ws[0];
                const no_sleep = halted.load(.seq_cst) and ws[0].slept.load(.monotonic) == slept_at_stop;
                other_taken.store(first_computes and on_zero and no_sleep, .seq_cst);
            }
            _ = ran.fetchAdd(1, .seq_cst);
            return 0;
        }
        fn waitingNow() u32 {
            var k: u32 = 0;
            for (regs) |r| k += @intFromBool(r.waiting.load(.seq_cst) != 0);
            return k;
        }
        /// Spin, making no check, until worker 1 has slept holding the
        /// watch three watches on end, or until `limit`: whether it has.
        fn watchHeld(limit: i96) bool {
            const ws = workersNow();
            var since: ?i96 = null;
            while (true) {
                const now = nowReal();
                if (sleepers.count.load(.seq_cst) != 1 or watcher.load(.seq_cst) != &ws[1]) {
                    since = null;
                } else if (since) |t| {
                    if (now - t >= 3 * watch_every) return true;
                } else since = now;
                if (now >= limit) return false;
                std.atomic.spinLoopHint();
            }
        }
        fn first0(_: *anyopaque) callconv(.c) void {
            _ = pinHere();
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < 10 and !set.load(.seq_cst)) : (rounds += 1) {
                turn.store(0, .seq_cst);
                go.store(false, .seq_cst);
                halted.store(false, .seq_cst);
                ran.store(0, .seq_cst);
                first_done.store(false, .seq_cst);
                other_taken.store(false, .seq_cst);
                both_read.store(false, .seq_cst);
                for (0..2) |i| {
                    fds[i] = testPipe();
                    regs[i] = register(fds[i][0]).?;
                }
                var jobs: [2]*Job(u8) = undefined;
                for (0..2) |i| jobs[i] = spawn(u8, Unit, reader, .{regs[i]}, .{}, false, false, false).job;
                const by = nowNs() + 2 * std.time.ns_per_s;
                while (waitingNow() < 2 and nowNs() < by) testNap(std.time.ns_per_ms);
                // Computes, making no check, from here until a reader says
                // to stop: worker 1, the watcher, reads the bytes.
                const ok = waitingNow() == 2 and watchHeld(nowReal() + 500 * std.time.ns_per_ms);
                for (0..2) |i| before[i] = edges(regs[i], Registration.readable);
                for (fds) |p| _ = std.posix.system.write(p[1], "x", 1);
                const give_up = nowNs() + 2 * std.time.ns_per_s;
                while (!go.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
                if (ok and go.load(.seq_cst) and both_read.load(.seq_cst)) set.store(true, .seq_cst);
                // Stops computing: worker 0 now finds nothing of its own
                // and goes to sleep while the first reader computes.
                slept_at_stop = workersNow()[0].slept.load(.monotonic);
                halted.store(true, .seq_cst);
                for (jobs) |j| {
                    _ = j.join();
                    j.free();
                }
                for (0..2) |i| {
                    deregister(regs[i]);
                    _ = std.posix.system.close(fds[i][0]);
                    _ = std.posix.system.close(fds[i][1]);
                }
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first0, s.top(), .{});
    try std.testing.expect(Run.set.load(.seq_cst));
    try std.testing.expect(Run.other_taken.load(.seq_cst));
}

test "the rest of a batch a worker keeps while its first fiber computes is taken by the watcher" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    // Timed by no clock: on a loaded machine the watcher's thread wakes
    // when the kernel runs it, however late. What the watcher owes is to
    // take the rest while the first fiber still computes; a batch left
    // in its holder's ring waits for that fiber's end, which here comes
    // only at the limit.
    //
    // So the test leans on no timed path taking a kept rest in the
    // watcher's place while the first fiber computes, up to the 2 s
    // limit. None does today: the fiber makes no yield check, and a
    // signal's stop (`rt.preempt`, off in this build) reaches only a
    // program's own code (`inCode`), which this loop is not; a forced
    // stranding (the watcher never takes the rest) fails the test 29 runs
    // of 30, the one pass a searching worker's take. A change that lets
    // a timed stop or wake reach such a fiber must recheck this test.
    const Run = struct {
        var fds: [2][2]i32 = undefined;
        var regs: [2]*Registration = undefined;
        /// Whether a round wrote the bytes while worker 0 slept in its
        /// poller, and worker 0 ran the reader that computes.
        var set = std.atomic.Value(bool).init(false);
        var asleep = std.atomic.Value(bool).init(false);
        var on_zero = std.atomic.Value(bool).init(false);
        /// Whether the reader that did not compute ran, and on worker 1.
        var other_ran = std.atomic.Value(bool).init(false);
        var other_on_one = std.atomic.Value(bool).init(false);
        /// Whether it ran while the first still computed.
        var taken = std.atomic.Value(bool).init(false);
        var turn = std.atomic.Value(u32).init(0);
        const Unit = struct {};
        /// The first reader to run computes, making no check, until the
        /// other has run, or for 2 s at most: the limit only ends a run
        /// whose rest is never taken. The other notes where it ran.
        fn reader(_: *Unit, r: *Registration) u8 {
            _ = waitReady(r, Registration.readable, edges(r, Registration.readable), null, false);
            if (turn.fetchAdd(1, .seq_cst) == 0) {
                on_zero.store(me() == &workersNow()[0], .seq_cst);
                const give_up = nowNs() + 2 * std.time.ns_per_s;
                while (!other_ran.load(.seq_cst) and nowNs() < give_up) std.atomic.spinLoopHint();
                taken.store(other_ran.load(.seq_cst), .seq_cst);
            } else {
                other_on_one.store(me() == &workersNow()[1], .seq_cst);
                other_ran.store(true, .seq_cst);
            }
            return 0;
        }
        fn waitingNow() u32 {
            var k: u32 = 0;
            for (regs) |r| k += @intFromBool(r.waiting.load(.seq_cst) != 0);
            return k;
        }
        /// On worker 1: once worker 0 sleeps, writes both bytes and ends,
        /// so worker 1 goes to sleep too.
        fn writer(_: *Unit) u8 {
            const ws = workersNow();
            while (me() != &ws[1]) testMove();
            _ = pinHere();
            const by = nowReal() + 500 * std.time.ns_per_ms;
            var since: ?i96 = null;
            while (true) {
                const now = nowReal();
                if (ws[0].idle.load(.seq_cst) == 0) {
                    since = null;
                } else if (since) |t| {
                    if (now - t >= 3 * watch_every) break;
                } else since = now;
                if (now >= by) break;
                std.atomic.spinLoopHint();
            }
            asleep.store(ws[0].idle.load(.seq_cst) != 0, .seq_cst);
            for (fds) |p| _ = std.posix.system.write(p[1], "x", 1);
            return 0;
        }
        fn first0(_: *anyopaque) callconv(.c) void {
            _ = pinHere();
            _ = workersRunning();
            var rounds: u32 = 0;
            while (rounds < 10 and !set.load(.seq_cst)) : (rounds += 1) {
                turn.store(0, .seq_cst);
                asleep.store(false, .seq_cst);
                on_zero.store(false, .seq_cst);
                other_ran.store(false, .seq_cst);
                other_on_one.store(false, .seq_cst);
                taken.store(false, .seq_cst);
                for (0..2) |i| {
                    fds[i] = testPipe();
                    regs[i] = register(fds[i][0]).?;
                }
                var jobs: [2]*Job(u8) = undefined;
                for (0..2) |i| jobs[i] = spawn(u8, Unit, reader, .{regs[i]}, .{}, false, false, false).job;
                const by = nowNs() + 2 * std.time.ns_per_s;
                while (waitingNow() < 2 and nowNs() < by) testNap(std.time.ns_per_ms);
                // Waits for the writer: worker 0 sleeps in its poller,
                // then reads both bytes as one batch of its own.
                const w = spawn(u8, Unit, writer, .{}, .{}, false, false, false).job;
                _ = w.join();
                w.free();
                for (jobs) |j| {
                    _ = j.join();
                    j.free();
                }
                if (asleep.load(.seq_cst) and on_zero.load(.seq_cst)) set.store(true, .seq_cst);
                for (0..2) |i| {
                    deregister(regs[i]);
                    _ = std.posix.system.close(fds[i][0]);
                    _ = std.posix.system.close(fds[i][1]);
                }
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first0, s.top(), .{});
    try std.testing.expect(Run.set.load(.seq_cst));
    try std.testing.expect(Run.taken.load(.seq_cst));
    try std.testing.expect(Run.other_on_one.load(.seq_cst));
}

fn testSleepReal(ms: u64) u64 {
    std.Io.sleep(rt.io(), .fromNanoseconds(@intCast(ms * std.time.ns_per_ms)), .awake) catch {};
    return ms;
}

/// For the pool's tests: how many calls are inside at once, and the most
/// there have been; a call can wait, on its pool thread, for others to
/// join it, or for a test to let it go, so what a test asserts holds
/// however late the system runs each thread.
const TestCalls = struct {
    now: std.atomic.Value(u32) = .init(0),
    most: std.atomic.Value(u32) = .init(0),
    go: std.atomic.Value(bool) = .init(false),

    fn enter(t: *TestCalls) void {
        _ = t.most.fetchMax(t.now.fetchAdd(1, .seq_cst) + 1, .seq_cst);
    }

    fn leave(t: *TestCalls) void {
        _ = t.now.fetchSub(1, .seq_cst);
    }

    /// Wait until `n` calls are inside, or 5 s pass.
    fn meet(t: *TestCalls, n: u32) void {
        const until = nowReal() + 5 * std.time.ns_per_s;
        while (t.now.load(.seq_cst) < n and nowReal() < until) _ = testSleepReal(1);
    }

    /// Wait until the test lets calls go, or 5 s pass.
    fn hold(t: *TestCalls) void {
        const until = nowReal() + 5 * std.time.ns_per_s;
        while (!t.go.load(.seq_cst) and nowReal() < until) _ = testSleepReal(1);
    }
};

test "the blocking pool runs calls at once, counting a thread busy as it hands it a call, and keeps to its most" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var one_thread: TestCalls = .{};
        var together: TestCalls = .{};
        const Unit = struct {};
        /// Inside a while, alone: with one thread, the other call waits.
        fn alone() u64 {
            one_thread.enter();
            _ = testSleepReal(20);
            one_thread.leave();
            return 0;
        }
        /// Inside until the other call is too.
        fn meeting() u64 {
            together.enter();
            together.meet(2);
            together.leave();
            return 0;
        }
        fn caller(_: *Unit, meet: bool) u64 {
            return if (meet) blocking(meeting, .{}) else blocking(alone, .{});
        }
        fn pair(meet: bool) void {
            const a = spawn(u64, Unit, caller, .{meet}, .{}, false, false, false).job;
            const b = spawn(u64, Unit, caller, .{meet}, .{}, false, false, false).job;
            _ = a.join();
            _ = b.join();
            a.free();
            b.free();
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // At most one thread: the two calls take turns.
            pair(false);
            // As many as `RIG_BLOCKING_THREADS` gives. One thread is idle:
            // the first call is handed it, and the second, finding none
            // idle, starts another.
            pool.lock.lock();
            pool.soft = 0;
            pool.max = 0;
            pool.lock.unlock();
            pair(true);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    pool.soft = 1;
    pool.max = 1;
    defer pool.soft = 0;
    defer pool.max = 0;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 1), Run.one_thread.most.load(.seq_cst));
    try std.testing.expectEqual(@as(u32, 2), Run.together.most.load(.seq_cst));
}

test "past its soft bound, the blocking pool grows once a queued call has waited" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var together: TestCalls = .{};
        const Unit = struct {};
        /// Inside until the other call is too: a call that blocks until
        /// another runs.
        fn meeting() u64 {
            together.enter();
            together.meet(2);
            together.leave();
            return 0;
        }
        fn caller(_: *Unit) u64 {
            return blocking(meeting, .{});
        }
        fn first(_: *anyopaque) callconv(.c) void {
            // One thread at once, two at most: the second call, finding
            // the first's thread busy, waits for the monitor, which
            // starts a thread for it after `grow_after`, so the calls
            // overlap, as a call that blocks for good would need.
            const a = spawn(u64, Unit, caller, .{}, .{}, false, false, false).job;
            const b = spawn(u64, Unit, caller, .{}, .{}, false, false, false).job;
            _ = a.join();
            _ = b.join();
            a.free();
            b.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    pool.soft = 1;
    pool.max = 2;
    defer pool.soft = 0;
    defer pool.max = 0;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 2), Run.together.most.load(.seq_cst));
}

test "a cancel or a deadline ends a wait on the blocking pool, and the call runs on" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var timed: PoolResult(u64) = .{ .done = 0 };
        var canceled: PoolResult(u64) = .{ .done = 0 };
        var done: PoolResult(u64) = .canceled;
        var took: i96 = 0;
        var ctl: TestControl = .{};
        var path_ok = std.atomic.Value(bool).init(false);
        var echoed = std.atomic.Value(bool).init(false);
        /// Held until the test lets go, so no call ends before the wait
        /// it is part of does.
        var calls: TestCalls = .{};
        const Unit = struct {};
        fn slowEcho(path: []const u8) u64 {
            calls.hold();
            if (std.mem.eql(u8, path, "a path")) path_ok.store(true, .seq_cst);
            echoed.store(true, .seq_cst);
            return path.len;
        }
        fn held() u64 {
            calls.enter();
            calls.hold();
            calls.leave();
            return 0;
        }
        fn late(_: *Unit) u8 {
            const f = current().?;
            f.state.control = &ctl;
            ctl.fiber = f;
            canceled = blockingStop(held, .{}, null);
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const f = current().?;
            // A deadline: the wait ends at it, and the call, whose path
            // the waiter's frame no longer holds, runs on.
            var path_buf = "a path".*;
            const start = nowNs();
            f.state.deadline = start + 20 * std.time.ns_per_ms;
            timed = blockingStop(slowEcho, .{@as([]const u8, &path_buf)}, null);
            took = nowNs() - start;
            f.state.deadline = null;
            @memset(&path_buf, 'z');
            // A cancel, once the call runs.
            const j = spawn(u8, Unit, late, .{}, .{}, false, false, false).job;
            const running = nowNs() + 5 * std.time.ns_per_s;
            while (calls.now.load(.seq_cst) == 0 and nowNs() < running) testNap(std.time.ns_per_ms);
            ctl.cancel();
            _ = j.join();
            j.free();
            done = blockingStop(testSleepReal, .{1}, null);
            calls.go.store(true, .seq_cst);
            const until = nowNs() + 5 * std.time.ns_per_s;
            while (!echoed.load(.seq_cst) and nowNs() < until) testNap(std.time.ns_per_ms);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.timed == .timeout);
    try std.testing.expect(Run.took >= 20 * std.time.ns_per_ms);
    try std.testing.expect(Run.canceled == .canceled);
    try std.testing.expect(Run.done == .done);
    try std.testing.expect(Run.path_ok.load(.seq_cst));
}

test "a pool thread idle long enough ends" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var after: u32 = 99;
        fn first(_: *anyopaque) callconv(.c) void {
            _ = workersRunning();
            _ = blocking(testSleepReal, .{1});
            const until = nowNs() + 5 * std.time.ns_per_s;
            while (true) {
                pool.lock.lock();
                after = pool.threads;
                pool.lock.unlock();
                if (after == 0 or nowNs() >= until) break;
                testNap(10 * std.time.ns_per_ms);
            }
        }
    };
    retire_after.* = 50 * std.time.ns_per_ms;
    defer retire_after.* = 10 * std.time.ns_per_s;
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 0), Run.after);
}

test "RIG_SCHED_STATS counts: what each worker ran, stole, and slept" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var ran: u64 = 0;
        var pinned: u64 = 0;
        const Unit = struct {};
        fn leaf(_: *Unit) u8 {
            return 1;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            for (0..100) |_| {
                const j = spawn(u8, Unit, leaf, .{}, .{}, true, false, false).job;
                _ = j.join();
                j.free();
            }
            for (workersNow()) |*w| {
                ran += w.ran;
                pinned += w.ran_pinned;
            }
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    // `main`, then each local task, pinned, and `main` again after each.
    try std.testing.expect(Run.ran >= 101);
    try std.testing.expect(Run.pinned >= 100);
}

test "a pinned fiber that resumes away from its home is caught" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    if (!std.debug.runtime_safety) return error.SkipZigTest;
    const Run = struct {
        var lost = std.atomic.Value(u32).init(0);
        var elsewhere: Worker = .{};
        fn note(_: *Fiber) void {
            _ = lost.fetchAdd(1, .seq_cst);
        }
        /// Queue the fiber on the ring of the worker it left, as no wake
        /// of a pinned fiber does: a bug, for the check to catch.
        fn misqueue(f: *Fiber, _: ?*anyopaque) void {
            _ = me().?.ring.push(f);
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const f = current().?;
            // Pinned to a worker no fiber runs on.
            f.home = &elsewhere;
            stop(.{ .run = misqueue });
            f.home = null;
        }
    };
    home_lost.* = Run.note;
    defer home_lost.* = homeLost;
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 1), Run.lost.load(.seq_cst));
}

test "a deterministic run waits for bytes on their way on a socket, though every core is busy" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Load = struct {
        var halt = std.atomic.Value(bool).init(false);
        fn spin() void {
            var x: u64 = 0;
            while (!halt.load(.monotonic)) x +%= 1;
            std.mem.doNotOptimizeAway(x);
        }
    };
    const Run = struct {
        var timeouts: u32 = 0;
        const Unit = struct {};
        fn writer(_: *Unit, fd: i32) u8 {
            // Enough that loopback delivers it in pieces, later.
            var buf: [256 * 1024]u8 = undefined;
            @memset(&buf, 'x');
            var off: usize = 0;
            while (off < buf.len) {
                const n: isize = @bitCast(std.posix.system.write(fd, buf[off..].ptr, buf.len - off));
                if (n <= 0) {
                    yield();
                    continue;
                }
                off += @intCast(n);
            }
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            for (0..40) |_| {
                const fds = testTcpPair();
                const r = register(fds[0]).?;
                const w = register(fds[1]).?;
                const j = spawn(u8, Unit, writer, .{fds[1]}, .{}, false, false, false).job;
                var got: usize = 0;
                var buf: [64 * 1024]u8 = undefined;
                while (got < 256 * 1024) {
                    const seen = edges(r, Registration.readable);
                    const n: isize = @bitCast(std.posix.system.read(fds[0], &buf, buf.len));
                    if (n > 0) {
                        got += @intCast(n);
                        continue;
                    }
                    if (waitReady(r, Registration.readable, seen, nowNs() + std.time.ns_per_ms, false) != .ready) {
                        timeouts += 1;
                        break;
                    }
                }
                _ = j.join();
                j.free();
                deregister(r);
                deregister(w);
                _ = std.posix.system.close(fds[0]);
                _ = std.posix.system.close(fds[1]);
            }
        }
    };
    const cores = std.Thread.getCpuCount() catch 4;
    var threads: [128]std.Thread = undefined;
    const n = @min(2 * cores, threads.len);
    for (threads[0..n]) |*t| t.* = try std.Thread.spawn(.{}, Load.spin, .{});
    defer {
        Load.halt.store(true, .monotonic);
        for (threads[0..n]) |t| t.join();
    }
    seed(1);
    defer deterministic.* = false;
    workers_override.* = 1;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(u32, 0), Run.timeouts);
}

test "a blocking call fills a buffer its caller gives a view of, and a stoppable one takes no pointer but bytes it copies" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    // blockingStop rejects, as it compiles, what the call could write
    // through after its waiter left, and copies what it only reads.
    comptime {
        std.debug.assert(!leavable([]u8));
        std.debug.assert(!leavable(*u64));
        std.debug.assert(!leavable(?[]u8));
        std.debug.assert(!leavable(*const u64));
        std.debug.assert(!leavable([:0]const u8));
        std.debug.assert(!leavable([]const []const u8));
        std.debug.assert(!leavable(struct { s: []const u8 }));
        std.debug.assert(!leavable(struct { p: ?*u8, n: u8 }));
        std.debug.assert(!leavable([2]*u8));
        std.debug.assert(!leavable(union(enum) { a: u8, b: []u8 }));
        std.debug.assert(!leavable(std.ArrayList(u8)));
        std.debug.assert(leavable(u64));
        std.debug.assert(leavable(rt.String));
        std.debug.assert(leavable(rt.net.Fd));
        std.debug.assert(leavable(struct { fd: rt.net.Fd, buf: rt.String, n: ?u64 }));
        std.debug.assert(leavable([4]i64));
        std.debug.assert(isBytes([]const u8) and !isBytes([]u8));
    }
    const Run = struct {
        var filled = false;
        const Unit = struct {};
        fn fill(buf: []u8) usize {
            @memset(buf, 'z');
            return buf.len;
        }
        fn caller(_: *Unit) u8 {
            var buf: [64]u8 = @splat(0);
            const n = blocking(fill, .{@as([]u8, &buf)});
            filled = n == 64 and std.mem.allEqual(u8, &buf, 'z');
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const j = spawn(u8, Unit, caller, .{}, .{}, false, false, false).job;
            _ = j.join();
            j.free();
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expect(Run.filled);
}

test "a task's record is a block of its maker's heap, in a build that is not leak-checked, and one freed on another worker goes back to it" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    if (!own_records) return error.SkipZigTest;
    const Run = struct {
        const Unit = struct {};
        var own: usize = 0;
        var grew: usize = 0;
        fn one(_: *Unit, n: u8) u8 {
            return n;
        }
        /// Frees a record its maker's worker made, on whichever worker
        /// runs this.
        fn freer(_: *Unit, j: *Job(u8)) u8 {
            const n = j.join();
            j.free();
            return n;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const a = rt.fast_alloc;
            // A first task, so the record's class has its page.
            const warm = spawn(u8, Unit, one, .{0}, .{}, false, false, false).job;
            _ = warm.join();
            const home = me();
            const taken = a.heapForTest().taken;
            var rounds: usize = 0;
            for (0..1000) |i| {
                const j = spawn(u8, Unit, one, .{@as(u8, @truncate(i))}, .{}, false, false, false).job;
                // Counted only while this fiber stays on its worker,
                // whose heap is the one read.
                if (me() != home) break;
                rounds += 1;
                if (a.ownSmallForTest(@ptrCast(j))) own += 1;
                _ = j.join();
                j.free();
                if (me() != home) break;
            }
            if (me() == home) grew = a.heapForTest().taken - taken;
            made = rounds;
            // Records freed by other tasks, on any worker.
            var sum: usize = 0;
            var freers: [64]*Job(u8) = undefined;
            for (&freers, 0..) |*f, i| {
                const j = spawn(u8, Unit, one, .{@as(u8, @truncate(i))}, .{}, false, false, false).job;
                f.* = spawn(u8, Unit, freer, .{j}, .{}, false, false, false).job;
            }
            for (freers) |f| {
                sum += f.join();
                f.free();
            }
            total = sum;
        }
        var made: usize = 0;
        var total: usize = 0;
    };
    workers_override.* = 4;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    // Every record was a block of the heap of the thread that made it,
    // and the heap took nothing from the system for them.
    try std.testing.expect(Run.made > 0);
    try std.testing.expectEqual(Run.made, Run.own);
    try std.testing.expectEqual(@as(usize, 0), Run.grew);
    try std.testing.expectEqual(@as(usize, 64 * 63 / 2), Run.total);
}

test "a fiber that allocates, moves to another worker, and allocates again uses its new thread's heap" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var moved = std.atomic.Value(u32).init(0);
        const Unit = struct {};
        var stale_used = std.atomic.Value(u32).init(0);
        fn noteLost() void {
            _ = lost.fetchAdd(1, .monotonic);
        }
        var lost = std.atomic.Value(u32).init(0);
        /// What a caller that kept its thread's heap across a switch
        /// would do: the owner check must see it. The fiber moves at the
        /// switch (`testMove`), as a steal would move it.
        fn stale(_: *Unit) u8 {
            const before = me();
            const h = rt.fast_alloc.heapForTest();
            testMove();
            if (me() == before) return 0;
            rt.fast_alloc.checkOwnForTest(h);
            _ = stale_used.fetchAdd(1, .monotonic);
            return 0;
        }
        /// Two allocations with a switch between, in one function, where
        /// a compiler could keep the first thread-local address for the
        /// second; a safe build's owner check catches a stale heap. Every
        /// other switch moves the fiber (`testMove`), as a steal would,
        /// which a machine whose workers are all busy may never do.
        fn hop(_: *Unit) u8 {
            const a = rt.fast_alloc.allocator;
            for (0..2000) |i| {
                const before = me();
                const x = a.alloc(u8, 24) catch unreachable;
                if (i % 2 == 0) testMove() else yield();
                const y = a.alloc(u8, 40) catch unreachable;
                if (me() != before) _ = moved.fetchAdd(1, .monotonic);
                a.free(x);
                a.free(y);
            }
            return 0;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            var jobs: [16]*Job(u8) = undefined;
            for (&jobs) |*j| j.* = spawn(u8, Unit, hop, .{}, .{}, false, false, false).job;
            for (jobs) |j| {
                _ = j.join();
                j.free();
            }
            hop_lost = lost.load(.monotonic);
            // A heap kept across a switch, used on another thread.
            var stales: [8]*Job(u8) = undefined;
            for (&stales) |*j| j.* = spawn(u8, Unit, stale, .{}, .{}, false, false, false).job;
            for (stales) |j| {
                _ = j.join();
                j.free();
            }
        }
        var hop_lost: u32 = 0;
    };
    if (!std.debug.runtime_safety) return error.SkipZigTest;
    rt.fast_alloc.owner_lost.* = Run.noteLost;
    defer rt.fast_alloc.owner_lost.* = rt.fast_alloc.owner_lost_default;
    workers_override.* = 4;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    // The fibers did move, and allocating through the allocator never
    // used another thread's heap.
    try std.testing.expect(Run.moved.load(.monotonic) > 0);
    try std.testing.expectEqual(@as(u32, 0), Run.hop_lost);
    // A heap kept across a move is caught each time it is used.
    try std.testing.expect(Run.stale_used.load(.monotonic) > 0);
    try std.testing.expectEqual(Run.stale_used.load(.monotonic), Run.lost.load(.monotonic) - Run.hop_lost);
}

/// Fill the send buffer of `fds[1]`, of a pair (`testTcpPair`), and the
/// other end's receive buffer, registered as `r`, until a wait for room
/// times out: each buffer is set small, which keeps the system from
/// growing it, and the bytes still on their way make room as they land,
/// so it fills again until none come.
fn testFill(fds: [2]i32, r: *Registration) void {
    const posix = std.posix;
    const small: c_int = 16 * 1024;
    posix.setsockopt(fds[0], posix.SOL.SOCKET, posix.SO.RCVBUF, std.mem.asBytes(&small)) catch {};
    posix.setsockopt(fds[1], posix.SOL.SOCKET, posix.SO.SNDBUF, std.mem.asBytes(&small)) catch {};
    var buf: [16 * 1024]u8 = undefined;
    @memset(&buf, 'x');
    var quiet: u32 = 0;
    while (quiet < 2) {
        const seen = edges(r, Registration.writable);
        while (true) {
            const n: isize = @bitCast(posix.system.write(fds[1], &buf, buf.len));
            if (n <= 0) break;
        }
        quiet = if (waitReady(r, Registration.writable, seen, nowNs() + 20 * std.time.ns_per_ms, false) == .timeout) quiet + 1 else 0;
    }
}

test "a wait to read sleeps after its own side of the socket shuts down writing" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .ready;
        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testTcpPair();
            const r = register(fds[1]).?;
            // macOS reports the end of writing on the write filter, which
            // is no readiness to read.
            _ = std.posix.system.shutdown(fds[1], std.posix.SHUT.WR);
            got = waitReady(r, Registration.readable, edges(r, Registration.readable), nowNs() + 50 * std.time.ns_per_ms, false);
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.timeout, Run.got);
}

test "a read after a short one that stopped at urgent data does not wait for an edge" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .timeout;
        var bytes: [2]isize = .{ 0, 0 };
        fn first(_: *anyopaque) callconv(.c) void {
            const posix = std.posix;
            const sys = posix.system;
            const fds = testTcpPair();
            const r = register(fds[0]).?;
            // A read stops at the urgent byte's mark: the first comes back
            // short with bytes still behind it, and no edge comes for them.
            _ = sys.write(fds[1], "hello", 5);
            _ = sys.sendto(fds[1], "X", 1, posix.MSG.OOB, null, 0);
            _ = sys.write(fds[1], "world", 5);
            testNap(20 * std.time.ns_per_ms);
            var buf: [64]u8 = undefined;
            const seen = edges(r, Registration.readable);
            bytes[0] = @bitCast(sys.read(fds[0], &buf, buf.len));
            if (bytes[0] > 0) readCame(r, seen, @as(usize, @intCast(bytes[0])) < buf.len);
            const now_seen = edges(r, Registration.readable);
            got = if (drained(r, now_seen)) waitReady(r, Registration.readable, now_seen, nowNs() + 200 * std.time.ns_per_ms, false) else .ready;
            bytes[1] = @bitCast(sys.read(fds[0], &buf, buf.len));
            deregister(r);
            _ = sys.close(fds[0]);
            _ = sys.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(@as(isize, 5), Run.bytes[0]);
    try std.testing.expectEqual(Readiness.ready, Run.got);
    try std.testing.expectEqual(@as(isize, 5), Run.bytes[1]);
}

test "a wait to write on a full buffer sleeps after the other end shuts down writing" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .ready;
        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testTcpPair();
            const r = register(fds[1]).?;
            // The other end's end of writing (EOF to read, RDHUP) makes no
            // room to write. Bytes still on their way when the buffer
            // seemed full make real room as they land, which a loaded
            // machine may take a while to do: a wait that ends so lets a
            // write through, and the buffer is filled again. Only a wait
            // that ends with no room fails.
            for (0..10) |round| {
                testFill(fds, r);
                const seen = edges(r, Registration.writable);
                if (round == 0) _ = std.posix.system.shutdown(fds[0], std.posix.SHUT.WR);
                got = waitReady(r, Registration.writable, seen, nowNs() + 50 * std.time.ns_per_ms, false);
                if (got == .timeout) break;
                const n: isize = @bitCast(std.posix.system.write(fds[1], "x", 1));
                if (n != 1) break;
            }
            deregister(r);
            _ = std.posix.system.close(fds[0]);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.timeout, Run.got);
}

test "a wait to write on a full buffer ends when the other end closes, and the write fails" {
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var got: Readiness = .timeout;
        var took: i96 = 0;
        var failed = false;
        fn first(_: *anyopaque) callconv(.c) void {
            const fds = testTcpPair();
            const r = register(fds[1]).?;
            testFill(fds, r);
            // Closed with bytes unread, the other end resets the
            // connection.
            const seen = edges(r, Registration.writable);
            _ = std.posix.system.close(fds[0]);
            const start = nowNs();
            got = waitReady(r, Registration.writable, seen, nowNs() + 2 * std.time.ns_per_s, false);
            took = nowNs() - start;
            // Room that bytes still on their way made as they landed lets
            // writes through until the reset is in; then a write fails.
            const until = nowNs() + 2 * std.time.ns_per_s;
            while (nowNs() < until) {
                const n: isize = @bitCast(std.posix.system.write(fds[1], "x", 1));
                if (n >= 0) continue;
                if (std.posix.errno(n) != .AGAIN) {
                    failed = true;
                    break;
                }
                testNap(std.time.ns_per_ms);
            }
            deregister(r);
            _ = std.posix.system.close(fds[1]);
        }
    };
    workers_override.* = 2;
    defer workers_override.* = null;
    const s = takeStack();
    var dummy: u8 = 0;
    runMain(&dummy, Run.first, s.top(), .{});
    try std.testing.expectEqual(Readiness.ready, Run.got);
    try std.testing.expect(Run.took < std.time.ns_per_s);
    try std.testing.expect(Run.failed);
}

test "every lock the runtime takes is counted for preemption" {
    // A lock taken in code the optimizer inlines into the program's own,
    // where a signal may stop the fiber holding it, must count itself
    // (`holdOff`, within the three lines before it), or say why it need
    // not ("uncounted"). A spin on a flag or a word (a compare-and-swap
    // from false or 0, a swap to true) and each `std.Io.Mutex` the
    // runtime takes, in every file the runtime is made of, are what the
    // scan finds.
    const files = [_][]const u8{ @embedFile("runtime.zig"), @embedFile("sched.zig"), @embedFile("tasks.zig"), @embedFile("alloc.zig"), @embedFile("net.zig"), @embedFile("ordered.zig"), @embedFile("unordered.zig"), @embedFile("table.zig"), @embedFile("split.zig") };
    const takes = [_][]const u8{ "cmpxchgWeak(false, true", "cmpxchgStrong(false, true", "cmpxchgWeak(0, 1", "cmpxchgStrong(0, 1", ".swap(true", "lockUncancelable(", ".lock(io", "_lock.tryLock()" };
    for (files) |text| {
        var before: [3][]const u8 = .{ "", "", "" };
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            defer before = .{ before[1], before[2], line };
            const code = std.mem.trimStart(u8, line, " ");
            if (std.mem.startsWith(u8, code, "//") or std.mem.indexOf(u8, line, "const takes") != null) continue;
            const takes_one = for (takes) |t| {
                if (std.mem.indexOf(u8, line, t) != null) break true;
            } else false;
            if (!takes_one) continue;
            const counted = for (before ++ [1][]const u8{line}) |l| {
                if (std.mem.indexOf(u8, l, "holdOff") != null or std.mem.indexOf(u8, l, "ncounted") != null) break true;
            } else false;
            if (!counted) {
                std.debug.print("a lock taken without the count: {s}\n", .{code});
                return error.Uncounted;
            }
        }
    }
}

test "a record's whole lines are zeroed, and nothing beside them" {
    if (comptime !zva_target) return error.SkipZigTest;
    if (!zvaIs64()) return error.SkipZigTest;
    var buf: [64 * 10]u8 align(64) = undefined;
    // A record starting on a line, and one starting inside one: only the
    // lines wholly inside each are zeroed.
    for ([_]usize{ 64, 80 }) |off| {
        @memset(&buf, 0xaa);
        const len = 448;
        zeroLines(@intFromPtr(&buf) + off, len);
        const lo = std.mem.alignForward(usize, off, 64);
        const hi = std.mem.alignBackward(usize, off + len, 64);
        for (buf, 0..) |b, k| try std.testing.expectEqual(@as(u8, if (k >= lo and k < hi) 0 else 0xaa), b);
    }
}
