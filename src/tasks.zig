//! Tasks: a call running as a task of its own (`f(x)&`), sets of tasks
//! (`Tasks[T]`), waiting for several (`task.all`), how a
//! task is canceled, deadlines (`time.within`), calling a function on
//! each element on several tasks (`par.map`, `par.each`), the boundary a
//! panic stops at (`task.isolate`), and actors (`*Actor(x)`). The runtime (`runtime.zig`) imports this file and
//! gives emitted code its names (`rig.Task`, `rig.Tasks`,
//! `rig.waitTasksInto`); `bin/rig` writes it beside the runtime as
//! `rig/tasks.zig`.

const std = @import("std");
const rt = @import("runtime.zig");
const decl = @import("names.zig").decl;
const split = rt.split;

// Unit 0 of a split build defines every cell of this file
// (`split.cell`).
comptime {
    if (split.on and split.main) _ = .{
        orders_made,
    };
}

const Int = rt.Int;
const List = rt.List;
const defaultAllocator = rt.defaultAllocator;
const dropElement = rt.dropElement;
const io = rt.io;
const oom = rt.oom;
const task = rt.task;

/// `Task(T)`: a call running as a task of its own (`f(x)&`), which gives
/// a `T` when it ends. It runs as a fiber of the scheduler (`rt.sched`),
/// on a stack of its own. `wait` takes its result. Dropping a task that can fail cancels it and waits for
/// it; dropping one that cannot only waits, unless the task dropping it
/// is canceled. Either way its result is
/// dropped, so no task outlives the scope that holds it, nor the loans
/// it was given.
///
/// Cancellation. A cancel reaches a task only at its fallible waiting
/// points (`check`, `sleep`, a wait on a set, and `wait` on a task). It
/// is sticky: the `Control` the task shares with its owner records it,
/// it ends a wait the task is in that a cancel may end, and every
/// waiting point the task reaches after it fails with
/// `task.Error.canceled`.
pub fn Task(comptime T: type) type {
    return struct {
        /// Its fiber's record, which keeps its result once it ends.
        job: *rt.sched.Job(T),
        control: *Control,

        const Self = @This();
        /// Its arguments, for `typeName`.
        pub const __rig_args = .{T};
        const fallible = @typeInfo(T) == .error_union;

        /// The ways to start a task: `Starts(false)`'s, aliased here, and
        /// `frame`'s, for a task the compiler found stays in its maker's
        /// frame and is waited for there (`task_record`, a fork), which
        /// the fiber records (`sched.Fiber.fork`).
        pub const spawn = Starts(false).spawn;
        pub const spawnDense = Starts(false).spawnDense;
        pub const spawnLocal = Starts(false).spawnLocal;
        pub const spawnMethod = Starts(false).spawnMethod;
        pub const spawnMethodLocal = Starts(false).spawnMethodLocal;
        pub const spawnMethodValue = Starts(false).spawnMethodValue;
        pub const spawnMethodValueLocal = Starts(false).spawnMethodValueLocal;
        pub const spawnWitness = Starts(false).spawnWitness;
        pub const spawnWitnessLocal = Starts(false).spawnWitnessLocal;
        pub const spawnObject = Starts(false).spawnObject;
        pub const spawnObjectLocal = Starts(false).spawnObjectLocal;
        pub const frame = Starts(true);

        /// What runs a task of `f` given `Args`, as its fiber's call: it
        /// keeps the task's state per fiber, and gives `T` even where `f`
        /// is generic.
        fn Runner(comptime f: anytype, comptime Args: type) type {
            return struct {
                fn run(control: *Control, deadline: ?i96, a: Args) T {
                    const state = task();
                    state.control = control;
                    state.own = control;
                    state.deadline = deadline;
                    state.isolate = control.isolate;
                    defer control.finish();
                    // A call that may fail with fields writes them into
                    // the task's record.
                    // This fiber's first frame holds Zig's trace of a
                    // failure leaving the task, which its waiter takes,
                    // kept from a `const`: Zig drops it once the failure
                    // is stored in memory.
                    if (comptime rt.traced) {
                        const start = rt.traceIndex();
                        const result = if (comptime takesSlot(@TypeOf(f))) rt.callCode(T, f, a ++ .{rt.failSlot(&control.err)}) else rt.callCode(T, f, a);
                        control.trace.keep(result, start, true);
                        return result;
                    }
                    if (comptime takesSlot(@TypeOf(f))) return rt.callCode(T, f, a ++ .{rt.failSlot(&control.err)});
                    return rt.callCode(T, f, a);
                }

                /// The record's arguments: the deadline of the task
                /// starting it, then `f`'s.
                const RecordArgs = struct { ?i96, Args };
                const Full = rt.sched.Record(T, Control, run, RecordArgs);
            };
        }

        /// A fork's record, made in the slot of its maker's frame that the
        /// storage fact `task_record` names (`Starts(true)`), and not yet
        /// started: `start` starts it where it lies, and gives the task.
        pub fn Frame(comptime local: bool, comptime f: anytype, comptime Args: type) type {
            return struct {
                full: Runner(f, Args).Full,

                /// Start the fork whose record this is: it is listed in the
                /// isolate of the task starting it (`Control.made`), and its
                /// waiter's read of its end lets the record go
                /// (`release`).
                pub inline fn start(self: *@This()) Self {
                    const made = rt.sched.startAt(&self.full, local);
                    return .{ .job = made.job, .control = made.extra };
                }
            };
        }

        /// The method `name` of the self `x` points to, or views.
        fn MethodPtr(comptime P: type) type {
            return if (@typeInfo(@typeInfo(P).pointer.child) == .pointer) @typeInfo(P).pointer.child else P;
        }

        fn methodOf(comptime P: type, comptime name: []const u8) @TypeOf(@field(@typeInfo(MethodPtr(P)).pointer.child, name)) {
            return @field(@typeInfo(MethodPtr(P)).pointer.child, name);
        }

        /// The self a method's task gets: by address when the method
        /// takes a pointer, else by value.
        fn MethodSelf(comptime P: type, comptime name: []const u8) type {
            const SelfParam = @typeInfo(@TypeOf(methodOf(P, name))).@"fn".param_types[0].?;
            return if (@typeInfo(SelfParam) == .pointer) MethodPtr(P) else @typeInfo(MethodPtr(P)).pointer.child;
        }

        inline fn methodSelf(x: anytype, comptime name: []const u8) MethodSelf(@TypeOf(x), name) {
            const Ptr = MethodPtr(@TypeOf(x));
            const ptr: Ptr = if (Ptr == @TypeOf(x)) x else x.*;
            return if (MethodSelf(@TypeOf(x), name) == Ptr) ptr else ptr.*;
        }

        /// What runs the entry `name` of an API object's table, an `O`,
        /// given `A` (`spawnObject`).
        fn ObjectCall(comptime O: type, comptime name: []const u8, comptime A: type) type {
            const Entry = @FieldType(@typeInfo(@FieldType(O, "vt")).pointer.child, name);
            return if (takesSlot(Entry)) struct {
                fn run(o: O, a: A, out: rt.ErrSlot) T {
                    return @call(.auto, @field(o.vt.*, name), .{o.ptr} ++ a ++ .{out});
                }
            } else if (resultOut(Entry, T)) struct {
                fn run(o: O, a: A) T {
                    var res = rt.outPlace(T);
                    return rt.packOut(T, @call(.auto, @field(o.vt.*, name), .{o.ptr} ++ a ++ .{&res}), &res);
                }
            } else struct {
                fn run(o: O, a: A) T {
                    return @call(.auto, @field(o.vt.*, name), .{o.ptr} ++ a);
                }
            };
        }

        fn Starts(comptime fork: bool) type {
            return struct {
                /// What a start gives: the task, or, for a fork, its
                /// record, made and not yet started (`Frame`).
                fn Out(comptime local: bool, comptime f: anytype, comptime Args: type) type {
                    return if (fork) Frame(local, f, Args) else Self;
                }

                /// `f(args...)&`: start the call as a task, which keeps the
                /// deadline of the task starting it.
                pub fn spawn(comptime f: anytype, args: anytype) Out(false, f, @TypeOf(args)) {
                    return start(false, false, f, args);
                }

                /// `f(args...)&` for a task the compiler found fits a dense stack
                /// (`sched.takeDense`): no recursion and no call through a pointer.
                pub fn spawnDense(comptime f: anytype, args: anytype) Out(false, f, @TypeOf(args)) {
                    return start(false, true, f, args);
                }

                /// `f(args...)&` for a local task: one given a value or a view of one that
                /// stays on one thread (a `*` handle whose count is not atomic, a
                /// Cell of more than one word, a Signal, a function). It and the
                /// task starting it run on this thread from now on.
                pub fn spawnLocal(comptime f: anytype, args: anytype) Out(true, f, @TypeOf(args)) {
                    return start(true, false, f, args);
                }

                fn start(comptime local: bool, comptime dense: bool, comptime f: anytype, args: anytype) Out(local, f, @TypeOf(args)) {
                    if (!local) rt.assertCrosses(@TypeOf(args));
                    const R = Runner(f, @TypeOf(args));
                    // The task's record holds its `Control`: one allocation for
                    // both, or one slot of its maker's frame for a fork. It
                    // keeps the isolate of the task starting it, which
                    // records it before it can run (`Control.made`).
                    const state = task();
                    const control: Control = .{ .isolate = state.isolate, .in_frame = fork };
                    const a: R.RecordArgs = .{ state.deadline, args };
                    if (fork) return .{ .full = rt.sched.frameRecord(T, Control, R.run, a, control, dense) };
                    const made = rt.sched.spawn(T, Control, R.run, a, control, local, dense, false);
                    return .{ .job = made.job, .control = made.extra };
                }

                /// `x.name(args...)&`: start a method's call as a task. `x` is
                /// the address of the method's self, or of a view of it. A method
                /// that takes its view by value, as a small value read is, is
                /// given it here, before the task starts.
                pub fn spawnMethod(x: anytype, comptime name: []const u8, args: anytype) Out(false, methodOf(@TypeOf(x), name), @TypeOf(.{methodSelf(x, name)} ++ args)) {
                    return startMethod(false, x, name, args);
                }

                /// `x.name(args...)&` for a local task (`spawnLocal`).
                pub fn spawnMethodLocal(x: anytype, comptime name: []const u8, args: anytype) Out(true, methodOf(@TypeOf(x), name), @TypeOf(.{methodSelf(x, name)} ++ args)) {
                    return startMethod(true, x, name, args);
                }

                /// `(<x).name(args...)&` of a method that takes its self by
                /// value (`<@`): `x` is the self, moved or copied into the task's
                /// arguments.
                pub fn spawnMethodValue(x: anytype, comptime name: []const u8, args: anytype) Out(false, @field(@TypeOf(x), name), @TypeOf(.{x} ++ args)) {
                    return start(false, false, @field(@TypeOf(x), name), .{x} ++ args);
                }

                /// `spawnMethodValue` for a local task (`spawnLocal`).
                pub fn spawnMethodValueLocal(x: anytype, comptime name: []const u8, args: anytype) Out(true, @field(@TypeOf(x), name), @TypeOf(.{x} ++ args)) {
                    return start(true, false, @field(@TypeOf(x), name), .{x} ++ args);
                }

                /// `x.area()&` through a witness (`W.area`, docs/design/apis.md,
                /// Stage 3): `x` is the address of its self, or of a view of it,
                /// as for `spawnMethod`.
                pub fn spawnWitness(comptime f: anytype, x: anytype, args: anytype) Out(false, f, @TypeOf(.{rt.selfArg(f, x)} ++ args)) {
                    return start(false, false, f, .{rt.selfArg(f, x)} ++ args);
                }

                /// `spawnWitness` for a local task (`spawnLocal`).
                pub fn spawnWitnessLocal(comptime f: anytype, x: anytype, args: anytype) Out(true, f, @TypeOf(.{rt.selfArg(f, x)} ++ args)) {
                    return start(true, false, f, .{rt.selfArg(f, x)} ++ args);
                }

                /// `s.area()&` through an API object (docs/design/apis.md, Stage
                /// 5): the entry `name` of its table, given the address the object
                /// holds; the object, its two words, goes to the task, which its
                /// braces' crossing bound allows. An entry of a fallible method
                /// takes the slot, which the task's record gives it; an entry
                /// whose result goes out through the caller's place, a place of
                /// the task's own (`resultOut`).
                pub fn spawnObject(obj: anytype, comptime name: []const u8, args: anytype) Out(false, ObjectCall(@TypeOf(obj), name, @TypeOf(args)).run, @TypeOf(.{ obj, args })) {
                    return start(false, false, ObjectCall(@TypeOf(obj), name, @TypeOf(args)).run, .{ obj, args });
                }

                /// `spawnObject` for a local task (`spawnLocal`).
                pub fn spawnObjectLocal(obj: anytype, comptime name: []const u8, args: anytype) Out(true, ObjectCall(@TypeOf(obj), name, @TypeOf(args)).run, @TypeOf(.{ obj, args })) {
                    return start(true, false, ObjectCall(@TypeOf(obj), name, @TypeOf(args)).run, .{ obj, args });
                }

                fn startMethod(comptime local: bool, x: anytype, comptime name: []const u8, args: anytype) Out(local, methodOf(@TypeOf(x), name), @TypeOf(.{methodSelf(x, name)} ++ args)) {
                    return start(local, false, methodOf(@TypeOf(x), name), .{methodSelf(x, name)} ++ args);
                }
            };
        }

        /// `>t`: wait for the task to end and take its result. A
        /// task that waits passes a cancel on to the task it waits for:
        /// one canceled before the wait cancels it, and one canceled
        /// during the wait wakes the waiter, which passes it on. Waiting
        /// on a task that can fail is a fallible waiting point, so a
        /// canceled waiter drops the result and fails; waiting on one that
        /// cannot fail finishes, and the cancel stays for the waiter's
        /// next waiting point. Waiting on a task that can fail is also
        /// stopped by the waiter's deadline (`time.within`): the task is
        /// canceled and waited for, and the wait fails with
        /// `task.Error.timeout`. A failure's fields move from the task's
        /// record into the waiter's slot `out`, which its `!` or `catch`
        /// gives, or are dropped where it gives none (`rt.no_slot`).
        pub fn waitInto(self: Self, out: anytype) T {
            var t = self;
            defer t.release();
            if (canceledHere()) {
                var result = t.stop();
                if (comptime !fallible) return result;
                dropResult(T, &result, t.control);
                return canceled_error;
            }
            var result: T = undefined;
            // A cancel that comes to the waiter during the wait wakes it,
            // and it passes the cancel on to the task it waits on, then
            // waits for that task's end.
            const job = t.job;
            const mine = cancelFlag();
            const deadline = if (fallible) task().deadline else null;
            var timed_out = false;
            if (!job.waitEnd(mine, &t.control.canceled, deadline)) {
                timed_out = !(if (mine) |c| c.load(.acquire) else false);
                t.control.cancel();
                _ = job.waitEnd(null, null, null);
            }
            result = job.taken();
            if (comptime fallible) if (timed_out) {
                dropResult(T, &result, t.control);
                return timeout_error;
            };
            // Canceled while it waited, even when the task ended before
            // the cancel could reach it. Only the waiter's own cancel
            // counts: a task its owner canceled, as `par.map` cancels its
            // helpers after a failure, leaves the owner as it was.
            const canceled = if (mine) |c| c.load(.acquire) else false;
            if (!canceled) return keepResult(T, result, t.control, out);
            if (comptime !fallible) return result;
            dropResult(T, &result, t.control);
            return canceled_error;
        }

        /// `<t.cancel()`: cancel the task, wait for it, and take what it
        /// gave: `task.Error.canceled` when the cancel reached it, or its
        /// result when it ended first. Only a task that can fail is
        /// canceled; the checker rejects any other. A failure's fields
        /// go into the caller's slot `out`, as `waitInto`'s do.
        pub fn cancelInto(self: Self, out: anytype) T {
            var t = self;
            defer t.release();
            return keepResult(T, t.stop(), t.control, out);
        }

        pub fn __rig_print(_: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("<task>");
        }

        /// A task that cannot fail is waited for, unless the task that
        /// drops it is canceled, which passes the cancel on.
        pub fn __rig_drop(self: *Self) void {
            defer self.release();
            var result = if (fallible or canceledHere()) self.stop() else self.job.join();
            dropResult(T, &result, self.control);
        }

        /// The task has ended, as its waiter read (`Done`'s `ended`): let
        /// its record go. A heap record is freed; one in its maker's frame
        /// is taken off its isolate's list (`Control.leave`), the frame's
        /// end letting it go.
        inline fn release(self: Self) void {
            if (self.control.in_frame) {
                // The record lies in the frame of the waiter's own
                // function, above this one on its stack.
                if (rt.sanitize) std.debug.assert(@intFromPtr(self.job) > @frameAddress());
                if (self.control.isolate) |iso| self.control.leave(iso);
                return;
            }
            self.job.free();
        }

        /// Record the cancel, which ends a wait the task is in that a
        /// cancel may end, and wait for the task, which sees the cancel
        /// at its next waiting point, or in the wait it is in.
        fn stop(self: *Self) T {
            self.control.cancel();
            return self.job.join();
        }
    };
}

/// Whether an entry of type `F` (a function's address) of a method whose
/// result is a `T` gives it through the caller's place (`rt.packOut`):
/// it returns a flag where the method gives a `T?`.
fn resultOut(comptime F: type, comptime T: type) bool {
    const ret = @typeInfo(@typeInfo(F).pointer.child).@"fn".return_type orelse return false;
    return ret == bool and T != bool;
}

/// Whether a function of type `F` takes the slot its failure's fields go
/// in (`rt.ErrSlot`), as its last parameter: one that may fail with
/// fields.
fn takesSlot(comptime F: type) bool {
    const info = switch (@typeInfo(F)) {
        .@"fn" => |f| f,
        .pointer => |p| switch (@typeInfo(p.child)) {
            .@"fn" => |f| f,
            else => return false,
        },
        else => return false,
    };
    if (info.param_types.len == 0) return false;
    const last = info.param_types[info.param_types.len - 1] orelse return false;
    return last == rt.ErrSlot;
}

/// Drop `result`, a task's: its value, or its failure's fields and
/// trace, which `control` holds.
fn dropResult(comptime T: type, result: *T, control: *Control) void {
    if (comptime @typeInfo(T) == .error_union) {
        control.trace.drop();
        if (result.*) |_| {} else |err| return rt.dropErrorData(err, &control.err);
    }
    dropElement(T, result);
}

/// `result`, a task's, as its waiter takes it: a failure's fields, which
/// `control` holds, move into the waiter's slot `out`, or are dropped
/// where the waiter has none; its trace joins the waiter's.
fn keepResult(comptime T: type, result: T, control: *Control, out: anytype) T {
    keepFailure(T, &result, control, out);
    return result;
}

/// `keepResult`'s part for a failure: its fields, which `control` holds,
/// move into `out`, or are dropped where there is none, and the sites
/// it passed in the task join the waiter's trace, outside any handling
/// of the failure, which would drop them.
fn keepFailure(comptime T: type, result: *const T, control: *Control, out: anytype) void {
    if (comptime @typeInfo(T) == .error_union) {
        if (result.*) |_| {} else |err| {
            if (comptime @TypeOf(out) == rt.ErrSlot) rt.putFields(out, &control.err) else rt.dropErrorData(err, &control.err);
        }
        control.trace.pass();
    }
}

/// What a task and its owner share: whether the task is canceled, and
/// whether it has ended. A cancel is recorded only by what cancels the
/// task (`cancel`): its owner, an isolate stopping, or an interrupt. A
/// task never takes one from a task it waits on, or from one it cancels.
/// A task in a set, or in `task.all`, also tells the `Wakeup` of what
/// waits on it when it ends. Allocated outside the leak count, as the
/// backend's own records are.
pub const Control = struct {
    /// The fields of the task's failure, which its call writes when it
    /// takes a slot (`rt.ErrSlot`), until a waiter takes them or the
    /// task's result is dropped.
    err: rt.ErrData = undefined,
    /// The sites the task's failure passed, which its waiter's trace
    /// takes (`rt.TaskTrace`).
    trace: rt.TaskTrace = .{},
    canceled: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// Listed among the ended tasks of its `Wakeup`, by its end or by the
    /// watch that came after it (`Wakeup.watch`): whichever sets it.
    listed: std.atomic.Value(bool) = .init(false),
    wakeup: std.atomic.Value(?*Wakeup) = .init(null),
    /// The task's fiber, whose wait a cancel ends
    /// (`rt.sched.interruptForCancel`).
    fiber: ?*rt.sched.Fiber = null,
    /// The isolate the task runs under, which lists it until it ends.
    isolate: ?*Isolate = null,
    /// Its neighbors in that isolate's list; once it has left it, `next`
    /// is the task that ended before it on its `Wakeup`'s list.
    iso_prev: ?*Control = null,
    next: ?*Control = null,
    /// Its place in the set that holds it (`Tasks.dropEnded`).
    index: u32 = 0,
    /// Its record lies in its maker's frame (`Task.Frame`, the storage
    /// fact `task_record`): its waiter takes it off its isolate's list
    /// (`leave`), and `finish` leaves it there.
    in_frame: bool = false,

    /// The task is made and not yet running: it runs under the isolate
    /// of the task starting it, which lists it now, so a panic there
    /// stops it before the stack it may point into is left
    /// (`Isolate.stop`).
    pub fn made(self: *Control) void {
        const iso = self.isolate orelse return;
        iso.add(self);
    }

    /// Record a cancel, and end the wait the task is in, when a cancel
    /// may end it. A task waiting on another passes
    /// the cancel on itself (`Task.wait`).
    pub fn cancel(self: *Control) void {
        self.canceled.store(true, .seq_cst);
        if (self.fiber) |f| rt.sched.interruptForCancel(f);
    }

    /// The task has ended: record it, then tell what waits on it. A
    /// `Wakeup` that comes to watch it after finds it ended
    /// (`Wakeup.watch`), so no end goes unseen; one task with neither
    /// pays a store and a load.
    ///
    /// A record in its maker's frame stays on its isolate's list: the
    /// last access of it by whoever ran the task is `Done`'s `ended`
    /// (`rt.sched.Header.end`), and whoever reads that takes it off,
    /// under the isolate's lock: its waiter (`leave`), or the isolate's
    /// stopper once a panic left the maker's stack to the isolate
    /// (`Isolate.stop`). Taken off here, as a heap record is, the stopper
    /// could give that stack back, and another task take it, before
    /// the writes that follow (formal/Models/FrameRecord.lean, `today`).
    fn finish(self: *Control) void {
        if (self.in_frame) {
            // FrameRecord.lean, the thief's `done` and `wakeup`, then
            // (`runFiber`) `endStack`, `Done`'s `ending` and `ended`.
            rt.sched.raceStep();
            self.done.store(true, .seq_cst);
            rt.sched.raceStep();
        } else {
            if (self.isolate) |iso| iso.remove(self);
            self.done.store(true, .seq_cst);
        }
        if (self.wakeup.load(.seq_cst)) |w| w.ended(self);
    }

    /// The task, whose record lies in its maker's frame, has ended, as
    /// its waiter read (`Done`'s `ended`): take it off its isolate's
    /// list, unless the isolate's stopper did. FrameRecord.lean's maker,
    /// steps 4 and 5 of the `fixed` order. The maker's own task is listed
    /// until it ends, or the maker is the isolate's own call, so the
    /// isolate is there; and after this nothing reads the record, so the
    /// frame may go.
    noinline fn leave(self: *Control, iso: *Isolate) void {
        rt.sched.raceStep();
        iso.lock.lock();
        defer iso.lock.unlock();
        if (self.iso_prev == null and iso.first != self) return;
        iso.unlink(self);
    }

    /// The task's record lies in its maker's frame and its `Done` reads
    /// `ended`: whoever ran it is done with it (`Isolate.stop`).
    fn frameEnded(self: *const Control) bool {
        return rt.sched.Header.endedOf(self.fiber.?);
    }
};

/// What a set of tasks, or `task.all`, waits on: a count each of its
/// tasks adds to as it ends, which a waiter sleeps on until it changes,
/// and the list of those that ended, newest first, which a set of tasks
/// that give nothing takes to drop them (`Tasks.dropEnded`).
const Wakeup = struct {
    ticks: std.atomic.Value(u32) = .init(0),
    /// Whether its tasks are listed as they end: for a set of tasks that
    /// give nothing, which drops them (`Tasks.dropEnded`).
    collect: bool = false,
    ended_list: std.atomic.Value(?*Control) = .init(null),
    /// The fiber waiting on the count and the epoch of its wait
    /// (`rt.sched.Wait`).
    waiter: std.atomic.Value(?*anyopaque) = .init(null),
    waiter_epoch: std.atomic.Value(u32) = .init(0),

    /// In a program built to be preempted, `create` and `destroy` are
    /// calls never inlined into the program's own code: Zig's allocator
    /// takes a lock of its own, uncounted, which a task must not hold
    /// where a signal may stop it.
    const create = if (rt.preempt) createApart else createIn;
    const destroy = if (rt.preempt) destroyApart else destroyIn;

    noinline fn createApart() *Wakeup {
        return createIn();
    }

    fn createIn() *Wakeup {
        const w = std.heap.smp_allocator.create(Wakeup) catch oom();
        w.* = .{};
        return w;
    }

    noinline fn destroyApart(self: *Wakeup) void {
        destroyIn(self);
    }

    fn destroyIn(self: *Wakeup) void {
        std.heap.smp_allocator.destroy(self);
    }

    /// Watch the task of `control`. Its end stores `done`, then loads
    /// `wakeup`, and this stores `wakeup`, then loads `done`, so at least
    /// one sees the other; when both do, `listed` lists it once.
    fn watch(self: *Wakeup, control: *Control) void {
        control.wakeup.store(self, .seq_cst);
        // A flag set once, not a lock: uncounted for preemption.
        if (self.collect and control.done.load(.seq_cst) and !control.listed.swap(true, .acq_rel)) self.list(control);
    }

    /// List the task of `control` among those ended.
    fn list(self: *Wakeup, control: *Control) void {
        var head = self.ended_list.load(.monotonic);
        while (true) {
            control.next = head;
            head = self.ended_list.cmpxchgWeak(head, control, .release, .monotonic) orelse return;
        }
    }

    /// The task of `control`, which it watches, has ended: list it, when
    /// it collects them, then tick. Out of line, so a task no set
    /// watches pays nothing for it at its end.
    noinline fn ended(self: *Wakeup, control: *Control) void {
        // The last touch of `control`: its owner may free it once it is
        // listed, by this or by the watch.
        // A flag set once, not a lock: uncounted for preemption.
        if (self.collect and !control.listed.swap(true, .acq_rel)) self.list(control);
        self.tick();
    }

    fn tick(self: *Wakeup) void {
        _ = self.ticks.fetchAdd(1, .seq_cst);
        if (self.waiter.load(.seq_cst)) |f| _ = rt.sched.interrupt(@ptrCast(@alignCast(f)), self.waiter_epoch.load(.seq_cst), false);
    }

    /// Sleep until a watched task ends after `seen` was read, the
    /// waiter's deadline passes, or the waiter is canceled: a waiting
    /// point.
    fn sleep(self: *Wakeup, seen: u32) Stop!void {
        const deadline = task().deadline;
        if (canceledHere()) return canceled_error;
        if (deadline) |d| if (nowNs() >= d) return timeout_error;
        // The fiber sleeps until a tick, the deadline, or a cancel wakes it.
        while (self.ticks.load(.seq_cst) == seen) {
            if (canceledHere()) return canceled_error;
            if (deadline) |d| if (nowNs() >= d) return timeout_error;
            const e = rt.sched.beginWait(true);
            self.waiter.store(rt.sched.current().?, .seq_cst);
            self.waiter_epoch.store(e, .seq_cst);
            if (self.ticks.load(.seq_cst) != seen) return;
            if (canceledHere()) return canceled_error;
            rt.sched.commitWait(e, deadline);
        }
    }
};

/// What `task.all` gives for the tasks `Tup` (a tuple of `Task`s):
/// each one's value, in order, when `values`, which the checker decided
/// (`SemContext.recordTaskJoin`), and nothing otherwise; failing when
/// any can fail.
fn TaskValues(comptime Tup: type, comptime values: bool) type {
    const tasks = @typeInfo(Tup).@"struct".field_types;
    var results: [tasks.len]type = undefined;
    var fallible = false;
    for (tasks, &results) |Tk, *R| {
        R.* = Tk.__rig_args[0];
        if (@typeInfo(R.*) == .error_union) fallible = true;
    }
    const Values = if (values) TaskTuple(Tup) else void;
    return if (fallible) WaitErr(&results)!Values else Values;
}

/// The tasks `Tup`'s values, in order, as `task.all` collects them: a
/// task that gives nothing holds a `void`.
fn TaskTuple(comptime Tup: type) type {
    const tasks = @typeInfo(Tup).@"struct".field_types;
    var values: [tasks.len]type = undefined;
    for (tasks, &values) |Tk, *V| {
        const R = Tk.__rig_args[0];
        V.* = if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
    }
    return @Tuple(&values);
}

/// The error set a wait for work whose results are `Rs` fails with:
/// their sets and `task.Error`, which every wait may fail with; `anyerror`
/// when one of them is a `T!`. The checker gives the wait the one of the
/// sets that holds the rest and `task.Error` (`Checker.waitSet`), so the
/// two agree.
fn WaitErr(comptime Rs: []const type) type {
    var E: type = Stop;
    for (Rs) |R| if (@typeInfo(R) == .error_union) {
        const S = @typeInfo(R).error_union.error_set;
        if (S == anyerror) return anyerror;
        E = E || S;
    };
    return E;
}

/// `task.all(a, b, ...)`: wait for tasks of any
/// types, and give each one's value when `gives`, as the checker
/// recorded, or nothing (`TaskValues`). When some can fail, waiting is a
/// waiting point, and the first task to fail, in the order they end,
/// cancels the others: the call waits for them, drops what they gave,
/// and fails with its error, whose fields go into the waiter's slot
/// `out`, as `Task.waitInto`'s do.
pub fn waitTasksInto(tasks: anytype, out: anytype, comptime gives: bool) TaskValues(@TypeOf(tasks), gives) {
    const Tup = @TypeOf(tasks);
    const n = @typeInfo(Tup).@"struct".field_types.len;
    const Out = TaskValues(Tup, gives);
    const fallible = @typeInfo(Out) == .error_union;
    var values: TaskTuple(Tup) = undefined;
    if (comptime !fallible) {
        inline for (0..n) |i| values[i] = tasks[i].waitInto(rt.no_slot);
        return if (gives) values else {};
    }
    var ts = tasks;
    // On the heap: a panic passed on from a task waited for leaves this
    // frame while the others may still tell the count, and leaks it.
    const w = Wakeup.create();
    defer w.destroy();
    inline for (0..n) |i| w.watch(ts[i].control);
    var taken: [n]bool = @splat(false);
    var got: [n]bool = @splat(false);
    var left: usize = n;
    var failure: ?anyerror = null;
    const Untaken = struct {
        ts: *const Tup,
        taken: *const [n]bool,

        fn member(ctx: *const anyopaque, i: usize) ?*rt.sched.Header {
            const u: *const @This() = @ptrCast(@alignCast(ctx));
            inline for (0..n) |k| if (k == i) return if (u.taken[k]) null else &u.ts[k].job.header;
            unreachable;
        }
    };
    const untaken: Untaken = .{ .ts = &ts, .taken = &taken };
    const b: rt.sched.Blocked = .{ .any = .{ .ctx = &untaken, .len = n, .member = Untaken.member } };
    while (left > 0 and failure == null) {
        const seen = w.ticks.load(.seq_cst);
        inline for (0..n) |i| {
            if (failure == null and !taken[i] and ts[i].control.done.load(.seq_cst)) {
                taken[i] = true;
                left -= 1;
                const result = ts[i].job.join();
                // The first failure's fields move out of its record before
                // the record is freed.
                keepFailure(@TypeOf(result), &result, ts[i].control, out);
                ts[i].job.free();
                const R = @TypeOf(result);
                if (@typeInfo(R) == .error_union) {
                    if (result) |v| {
                        values[i] = v;
                        got[i] = true;
                    } else |err| failure = err;
                } else {
                    values[i] = result;
                    got[i] = true;
                }
            }
        }
        if (left > 0 and failure == null) {
            rt.sched.block(&b);
            const slept = w.sleep(seen);
            rt.sched.unblock();
            slept catch |err| {
                failure = err;
            };
        }
    }
    const err = failure orelse return if (gives) values else {};
    inline for (0..n) |i| if (!taken[i]) ts[i].control.cancel();
    inline for (0..n) |i| if (!taken[i]) {
        var result = ts[i].job.join();
        dropResult(@TypeOf(result), &result, ts[i].control);
        ts[i].job.free();
    };
    inline for (0..n) |i| if (got[i]) dropElement(@TypeOf(values[i]), &values[i]);
    // Every failure is a task's, or the wait's own `task.Error`.
    return @errorCast(err);
}

/// The monotonic clock, in nanoseconds: the time a deadline counts on,
/// virtual in a deterministic run (`rt.sched.deterministic`).
fn nowNs() i96 {
    return rt.sched.nowNs();
}

/// `time.Stopwatch.start()`: the monotonic clock, which a deterministic run
/// keeps virtual. A reading stays within 0 and 2^62 nanoseconds, about
/// 146 years, as std.time's `Stopwatch` holds it, so that the difference
/// of two cannot overflow: the real clock counts from boot, nowhere near
/// it, and a virtual one that a long wait moved past it reads there.
pub fn monotonicNs() Int {
    return readingNs(nowNs());
}

/// The largest reading of the monotonic clock: 2^62 nanoseconds.
pub const max_reading: Int = 1 << 62;

/// `ns` as a reading, within 0 and `max_reading`.
pub fn readingNs(ns: i96) Int {
    return @intCast(std.math.clamp(ns, 0, max_reading));
}

/// The earlier of two deadlines, either of which may be none.
fn earlier(a: ?i96, b: ?i96) ?i96 {
    const x = a orelse return b;
    const y = b orelse return a;
    return @min(x, y);
}

/// Whether the running task's deadline has passed.
fn pastDeadline() bool {
    const d = task().deadline orelse return false;
    return nowNs() >= d;
}

/// A deadline as `time.within` keeps it in an `Int`: none is the
/// largest.
const never: Int = std.math.maxInt(Int);

/// `time.within(ns, f)` begins: the running task's deadline becomes
/// `ns` nanoseconds from now, unless the one it has is earlier. Gives
/// the one it had, for `restoreDeadline`: one past `never` is none.
pub fn enterDeadline(ns: Int) Int {
    const t = task();
    const outer = t.deadline;
    t.deadline = earlier(outer, nowNs() + ns);
    return if (outer) |d| @intCast(@min(d, never)) else never;
}

/// `time.within(ns, f)` ends: the running task's deadline is again the
/// one `enterDeadline` gave.
pub fn restoreDeadline(outer: Int) void {
    task().deadline = if (outer == never) null else outer;
}

/// `task.Error.timeout`, what a wait whose deadline passes fails with.
const timeout_error = error.@"std.task.Error.timeout";

/// `Tasks(T)`: a set of tasks of one type (`Tasks[T]`), each added with
/// `add` and kept, with its loans, until a wait or the set's drop. A
/// set's tasks tell its `Wakeup` as each ends, so a wait sees them in the
/// order they end.
///
/// - `wait_all` gives every result, in the order added. In a set that
///   can fail, the first task to fail cancels the rest, and the wait
///   fails with its error.
/// - `wait_first`, only for a set that can fail, gives the first result
///   to succeed and cancels the rest; when every task fails, it fails
///   with the error of the last.
/// - The waiting task's deadline (`time.within`) bounds a wait on a set
///   that can fail: when it passes, the rest are canceled and the wait
///   fails with `task.Error.timeout`.
/// - Waiting on a set that can fail is a waiting point: a canceled
///   waiter cancels every task and fails with `task.Error.canceled`.
/// - Dropping a set cancels every task that can fail first, then waits
///   for them all, so the cancels overlap.
/// - A set of tasks that give no result drops each one that has ended
///   well as the next is added, so a set a server adds to for its whole
///   life holds only those still running, and those that failed.
pub fn Tasks(comptime T: type) type {
    return struct {
        items: std.ArrayList(Task(T)) = .empty,
        /// Made at the first `add` that needs it, apart from the set,
        /// which moves while its tasks point at it.
        wakeup: ?*Wakeup = null,
        /// How many tasks the set holds: `ts.len`.
        len: Int = 0,

        const Self = @This();
        /// Its arguments, for `typeName`.
        pub const __rig_args = .{T};
        const fallible = @typeInfo(T) == .error_union;
        const Value = if (fallible) @typeInfo(T).error_union.payload else T;
        /// What `wait_all` gives: the results, or nothing for tasks that
        /// give none.
        const Results = if (Value == void) void else List(Value);
        /// The set its tasks fail with: `anyerror` for a `T!`, or the set a
        /// `T!E` declares, which holds `task.Error`, as every wait's does.
        const Err = if (fallible) @typeInfo(T).error_union.error_set else void;
        const All = if (fallible) Err!Results else Results;

        /// `!ts.add(t)`: take the task into the set.
        pub fn add(self: *Self, t: Task(T)) void {
            if (Value == void) {
                self.dropEnded();
                t.control.index = @intCast(self.items.items.len);
            }
            self.items.append(defaultAllocator(), t) catch oom();
            self.len = @intCast(self.items.items.len);
            // A set that can fail waits for whichever task ends first, and
            // one of tasks that give nothing drops those that end; one that
            // does neither waits for each in turn, so its tasks need not
            // tell the set as they end.
            if (!fallible and Value != void) return;
            const w = self.wakeup orelse blk: {
                self.wakeup = Wakeup.create();
                self.wakeup.?.collect = Value == void;
                break :blk self.wakeup.?;
            };
            w.watch(t.control);
        }

        /// Drop each task that has ended well since the last look, keeping
        /// one that failed for a wait to report: the tasks its `Wakeup`
        /// lists, each found at its place in the set at once, so a server
        /// that adds a task for each request pays nothing for those it
        /// holds. Each waits for its task's fiber to leave for good.
        pub fn dropEnded(self: *Self) void {
            const w = self.wakeup orelse return;
            var at = w.ended_list.swap(null, .acquire);
            while (at) |c| {
                at = c.next;
                const i = c.index;
                const t = self.items.items[i];
                var result = t.job.join();
                if (fallible and std.meta.isError(result)) continue;
                dropElement(T, &result);
                t.job.free();
                _ = self.items.swapRemove(i);
                if (i < self.items.items.len) self.items.items[i].control.index = i;
            }
            self.len = @intCast(self.items.items.len);
        }

        /// The tasks a wait on the set has not taken, for a deadlock's
        /// walk (`rt.sched.Blocked.any`).
        const Untaken = struct {
            items: []const Task(T),
            taken: []const bool,

            fn member(ctx: *const anyopaque, i: usize) ?*rt.sched.Header {
                const u: *const Untaken = @ptrCast(@alignCast(ctx));
                return if (u.taken[i]) null else &u.items[i].job.header;
            }

            fn blocked(u: *const Untaken) rt.sched.Blocked {
                return .{ .any = .{ .ctx = u, .len = u.items.len, .member = member } };
            }
        };

        /// `>ts`: every result, in the order added; nothing for tasks that
        /// give none. A failure's fields go into the waiter's slot `out`,
        /// as `Task.waitInto`'s do.
        pub fn wait_allInto(self: Self, out: anytype) All {
            var s = self;
            defer s.free();
            const n = s.items.items.len;
            if (comptime !fallible) {
                if (comptime Value == void) {
                    for (s.items.items) |t| t.waitInto(rt.no_slot);
                    return;
                }
                var values = List(Value).initCapacity(@intCast(n));
                for (s.items.items) |t| values.push(t.waitInto(rt.no_slot));
                return values;
            }
            const results = defaultAllocator().alloc(Value, n) catch oom();
            defer defaultAllocator().free(results);
            // `taken`: waited for; `got`: waited for, and gave a result.
            const flags = defaultAllocator().alloc(bool, 2 * n) catch oom();
            defer defaultAllocator().free(flags);
            @memset(flags, false);
            const taken = flags[0..n];
            const got = flags[n..];
            const untaken: Untaken = .{ .items = s.items.items, .taken = taken };
            const b = untaken.blocked();
            var left = n;
            while (left > 0) {
                const seen = s.wakeup.?.ticks.load(.seq_cst);
                for (s.items.items, 0..) |*t, i| {
                    if (taken[i] or !t.control.done.load(.seq_cst)) continue;
                    taken[i] = true;
                    left -= 1;
                    const result = t.job.join();
                    // Its failure's fields are taken from its record
                    // before the record is freed.
                    keepFailure(T, &result, t.control, out);
                    t.job.free();
                    if (result) |v| {
                        results[i] = v;
                        got[i] = true;
                    } else |err| {
                        s.stopUntaken(taken);
                        dropGot(results, got);
                        return err;
                    }
                }
                if (left == 0) break;
                rt.sched.block(&b);
                const slept = s.wakeup.?.sleep(seen);
                rt.sched.unblock();
                slept catch |err| {
                    s.stopUntaken(taken);
                    dropGot(results, got);
                    return err;
                };
            }
            if (comptime Value == void) return;
            var values = List(Value).initCapacity(@intCast(n));
            for (results) |v| values.push(v);
            return values;
        }

        /// `<ts.wait_first()`: the first result to succeed. The last
        /// failure's fields go into the waiter's slot `out`, as
        /// `Task.waitInto`'s do.
        pub fn wait_firstInto(self: Self, out: anytype) T {
            if (comptime !fallible) @compileError("rig: wait_first is only for a set that can fail");
            var s = self;
            defer s.free();
            const n = s.items.items.len;
            if (n == 0) @panic("wait_first on a set with no tasks");
            const taken = defaultAllocator().alloc(bool, n) catch oom();
            defer defaultAllocator().free(taken);
            @memset(taken, false);
            const untaken: Untaken = .{ .items = s.items.items, .taken = taken };
            const b = untaken.blocked();
            var left = n;
            // The last failure, with its fields: each one replaces the one
            // before, whose fields are dropped.
            var last: ?Err = null;
            var last_data: rt.ErrData = undefined;
            var last_trace: rt.TaskTrace = .{};
            while (true) {
                const seen = s.wakeup.?.ticks.load(.seq_cst);
                for (s.items.items, 0..) |*t, i| {
                    if (taken[i] or !t.control.done.load(.seq_cst)) continue;
                    taken[i] = true;
                    left -= 1;
                    const result = t.job.join();
                    if (result) |_| {} else |err| {
                        if (last) |l| rt.dropErrorData(l, &last_data);
                        last = err;
                        last_data = t.control.err;
                        last_trace.drop();
                        last_trace = t.control.trace.take();
                    }
                    t.job.free();
                    if (result) |v| {
                        if (last) |l| rt.dropErrorData(l, &last_data);
                        last_trace.drop();
                        s.stopUntaken(taken);
                        s.items.items.len = 0;
                        return v;
                    } else |_| {}
                }
                if (left == 0) {
                    s.items.items.len = 0;
                    const l = last.?;
                    if (comptime @TypeOf(out) == rt.ErrSlot) rt.putFields(out, &last_data) else rt.dropErrorData(l, &last_data);
                    last_trace.pass();
                    return l;
                }
                rt.sched.block(&b);
                const slept = s.wakeup.?.sleep(seen);
                rt.sched.unblock();
                slept catch |err| {
                    if (last) |l| rt.dropErrorData(l, &last_data);
                    last_trace.drop();
                    s.stopUntaken(taken);
                    s.items.items.len = 0;
                    return err;
                };
            }
        }

        /// Cancel every task not yet taken, then wait for each and drop
        /// what it gave.
        fn stopUntaken(self: *Self, taken: []const bool) void {
            for (self.items.items, taken) |t, k| {
                if (!k) t.control.cancel();
            }
            for (self.items.items, taken) |*t, k| {
                if (k) continue;
                var result = t.job.join();
                dropResult(T, &result, t.control);
                t.job.free();
            }
        }

        /// Drop the results a failed wait had gathered.
        fn dropGot(results: []Value, got: []const bool) void {
            for (results, got) |*v, g| if (g) dropElement(Value, v);
        }

        fn free(self: *Self) void {
            self.items.deinit(defaultAllocator());
            if (self.wakeup) |w| w.destroy();
        }

        pub fn __rig_print(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.print("<{d} tasks>", .{self.items.items.len});
        }

        /// Cancel first, when the tasks can fail or the task dropping the
        /// set is canceled, then wait for each.
        pub fn __rig_drop(self: *Self) void {
            defer self.free();
            if (fallible or canceledHere()) {
                for (self.items.items) |t| t.control.cancel();
            }
            for (self.items.items) |*t| {
                var result = if (fallible or canceledHere()) t.job.join() else t.job.join();
                dropResult(T, &result, t.control);
                t.job.free();
            }
        }
    };
}

/// What a function passed as a view `f` (a `rig.FnRef`) returns.
fn ReturnOf(comptime F: type) type {
    return @typeInfo(@TypeOf(F.call)).@"fn".return_type.?;
}

/// What `par.map` gives for `f`: a List of each call's value, failing
/// when `f` can.
fn MapOut(comptime F: type) type {
    const R = ReturnOf(F);
    if (@typeInfo(R) == .error_union) return WaitErr(&.{R})!List(@typeInfo(R).error_union.payload);
    return List(R);
}

/// What `par.each` gives for `f`: nothing, failing when `f` can.
fn EachOut(comptime F: type) type {
    return if (@typeInfo(ReturnOf(F)) == .error_union) WaitErr(&.{ReturnOf(F)})!void else void;
}

/// What the tasks of a `par.map` or `par.each` share: where the next
/// chunk of the elements starts, how long a chunk is, the claims of a
/// run given `cost:`, and the first failure, which stops the others
/// taking more.
const ParState = struct {
    next: std.atomic.Value(usize) = .init(0),
    n: usize,
    chunk: usize,
    claims: ?*CostClaims = null,
    failed: std.atomic.Value(bool) = .init(false),
    failure: anyerror = undefined,
    /// The first failure's fields.
    failure_data: rt.ErrData = undefined,
    /// The sites the first failure passed (`rt.TaskTrace`).
    trace: rt.TaskTrace = .{},

    /// Record `err`, with its fields in `data` and the sites it passed in
    /// the caller's trace, unless a failure came first, whose fields are
    /// kept and these dropped.
    fn fail(self: *ParState, err: anyerror, data: *rt.ErrData, start: usize) void {
        // A flag set once, not a lock: uncounted for preemption.
        if (self.failed.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) {
            self.failure = err;
            self.failure_data = data.*;
            self.trace.keep(@as(anyerror!void, err), start, false);
        } else rt.dropErrorData(err, data);
    }
};

/// The claims of a `par` run given `cost:`: the indices of its elements,
/// costliest first (in their order on a tie), cut in turn into claims
/// that each hold about the cost left over `shares` times the tasks, and
/// no more than that share of the elements left. So the costliest go out
/// one to a claim, and cheap ones together at the end; that is LPT list
/// scheduling, with the tail's claims batched. A task takes the next
/// claim with one atomic add (`claim`).
const CostClaims = struct {
    /// The indices, costliest first.
    order: []usize,
    /// Where each claim ends in `order`: claim `k` starts where claim
    /// `k - 1` ends. Only the first `count` are claims.
    ends: []usize,
    count: usize,
    next: std.atomic.Value(usize) = .init(0),

    const shares = 4;

    /// The claims of `n` elements on `tasks` tasks, each element's cost
    /// `costs.at(i)`, a negative one counted as 0.
    fn init(n: usize, tasks: usize, costs: anytype) CostClaims {
        const a = defaultAllocator();
        const order = a.alloc(usize, n) catch oom();
        const ends = a.alloc(usize, n) catch oom();
        const weights = a.alloc(u64, n) catch oom();
        defer a.free(weights);
        var left: u64 = 0;
        for (weights, order, 0..) |*w, *o, i| {
            const c = costs.at(i);
            w.* = if (c > 0) @intCast(c) else 0;
            left +|= w.*;
            o.* = i;
        }
        std.mem.sortUnstable(usize, order, weights, costlier);
        var count: usize = 0;
        var i: usize = 0;
        while (i < n) : (count += 1) {
            const goal = left / (shares * tasks);
            const most = @max(1, (n - i) / (shares * tasks));
            var held = weights[order[i]];
            var j = i + 1;
            while (j < n and j - i < most and held +| weights[order[j]] <= goal) : (j += 1) held += weights[order[j]];
            left -|= held;
            ends[count] = j;
            i = j;
        }
        return .{ .order = order, .ends = ends, .count = count };
    }

    fn deinit(self: *CostClaims) void {
        defaultAllocator().free(self.order);
        defaultAllocator().free(self.ends);
    }

    /// Whether element `x` costs more than `y`, or as much and comes
    /// first: a total order, so the sort's result is one.
    fn costlier(weights: []const u64, x: usize, y: usize) bool {
        return weights[x] > weights[y] or weights[x] == weights[y] and x < y;
    }

    /// The indices of the next claim, or null when none is left.
    fn claim(self: *CostClaims) ?[]const usize {
        const k = self.next.fetchAdd(1, .monotonic);
        if (k >= self.count) return null;
        return self.order[if (k == 0) 0 else self.ends[k - 1]..self.ends[k]];
    }
};

/// What a `par` call's `costs` argument is given `cost:`, for the call
/// `shown` over `xs`: the costs themselves, a slice holding one for each
/// element, which must be as long as `xs`, or a function of each.
fn elemCosts(comptime shown: []const u8, xs: anytype, cost: anytype) if (isCostList(@TypeOf(cost))) ListCosts else ElemCosts(@TypeOf(xs), @TypeOf(cost)) {
    if (comptime isCostList(@TypeOf(cost))) return listCosts(shown, "element", cost, xs.len);
    return .{ .xs = xs, .cost = cost };
}

/// What `par.push`'s `costs` argument is given `cost:`: the costs of the
/// `n` runs, or a function of each run's index.
fn runCosts(n: usize, cost: anytype) if (isCostList(@TypeOf(cost))) ListCosts else RunCosts(@TypeOf(cost)) {
    if (comptime isCostList(@TypeOf(cost))) return listCosts("par.push", "run", cost, n);
    return .{ .cost = cost };
}

/// Whether `cost:` is given as the costs themselves, a slice of `Int`s.
fn isCostList(comptime C: type) bool {
    return @typeInfo(C) == .pointer and @typeInfo(C).pointer.size == .slice;
}

/// The costs given as a slice, which must hold one for each of the `n`
/// elements: a panic says so when it does not.
fn listCosts(comptime shown: []const u8, comptime what: []const u8, costs: anytype, n: usize) ListCosts {
    if (costs.len != n) wrongCostCount(shown, what, costs.len, n);
    return .{ .costs = costs };
}

fn wrongCostCount(comptime shown: []const u8, comptime what: []const u8, given: usize, n: usize) noreturn {
    @branchHint(.cold);
    var buf: [160]u8 = undefined;
    @panic(std.fmt.bufPrint(&buf, shown ++ "'s `cost:` gives {d} costs for {d} " ++ what ++ "s: give one for each " ++ what, .{ given, n }) catch shown ++ "'s `cost:` gives one cost for each " ++ what);
}

/// The costs of a `par` call given as a slice: element `i`'s is `costs[i]`.
const ListCosts = struct {
    costs: []const Int,

    fn at(self: ListCosts, i: usize) Int {
        return self.costs[i];
    }
};

/// What a `par` call's `costs` argument is given a function as `cost:`:
/// the cost of element `i` of `xs`, `cost(?xs[i])`.
fn ElemCosts(comptime Xs: type, comptime C: type) type {
    return struct {
        xs: Xs,
        cost: C,

        fn at(self: @This(), i: usize) Int {
            return self.cost.call(.{rt.readView(&self.xs[i])});
        }
    };
}

/// What `par.push`'s `costs` argument is given `cost:`: the cost of run
/// `k`, `cost(k)`.
fn RunCosts(comptime C: type) type {
    return struct {
        cost: C,

        fn at(self: @This(), k: usize) Int {
            return self.cost.call(.{@as(Int, @intCast(k))});
        }
    };
}

/// Run `body(ctx, lo, hi)` over the chunks of `0..n`, on up to `limit`
/// tasks, or one per worker when `limit` is not positive: the calling
/// task and the ones it starts each take the next chunk in turn until
/// none is left. About eight chunks go to each task, so one that ends
/// early takes more, and a chunk holds at least one element. With one
/// task, or one chunk, the calling task runs them all. Given `costs`
/// (`cost:`; `{}` when not), the tasks take `CostClaims` instead, each
/// element's chunk its own. The first chunk
/// to fail stops the tasks taking more and cancels them, and once all
/// have ended, the run fails with its error, whose fields go into the
/// caller's slot `out`, or are dropped where it has none.
fn parRun(comptime fallible: bool, n: usize, limit: Int, ctx: anytype, comptime body: anytype, out: anytype, costs: anytype) if (fallible) anyerror!void else void {
    const by_cost = @TypeOf(costs) != void;
    if (n == 0) return;
    const workers: usize = if (rt.scheduled) rt.sched.workersRunning() else 1;
    // Deterministic, on one thread, the elements are still split among
    // tasks, so the seed tries their interleavings.
    const want: usize = if (limit > 0) @intCast(limit) else if (rt.sched.deterministic.*) 4 else workers;
    const count = @min(want, n);
    const chunk = @max(1, n / (count * 8));
    // Given costs, even one task claims the costliest first, so the order
    // the elements run in is the same on every machine.
    if (!by_cost and (count <= 1 or chunk >= n)) {
        if (comptime !fallible) return callChunk(body, ctx, 0, n, undefined) catch unreachable;
        var slot: rt.ErrData = undefined;
        callChunk(body, ctx, 0, n, rt.failSlot(&slot)) catch |err| {
            if (comptime @TypeOf(out) == rt.ErrSlot) rt.putFields(out, &slot) else rt.dropErrorData(err, &slot);
            return err;
        };
        return;
    }
    var state: ParState = .{ .n = n, .chunk = chunk };
    var claims: if (by_cost) CostClaims else void = if (by_cost) CostClaims.init(n, count, costs) else {};
    defer if (by_cost) claims.deinit();
    if (by_cost) state.claims = &claims;
    const Ctx = @TypeOf(ctx);
    const Worker = struct {
        fn run(s: *ParState, c: Ctx) void {
            if (comptime by_cost) {
                while (!s.failed.load(.acquire)) {
                    const claim = s.claims.?.claim() orelse return;
                    for (claim) |i| if (!take(s, c, i, i + 1)) return;
                }
                return;
            }
            while (!s.failed.load(.acquire)) {
                const lo = s.next.fetchAdd(s.chunk, .monotonic);
                if (lo >= s.n) return;
                if (!take(s, c, lo, @min(lo + s.chunk, s.n))) return;
            }
        }

        /// Run the chunk `lo..hi`; false when it fails.
        inline fn take(s: *ParState, c: Ctx, lo: usize, hi: usize) bool {
            if (comptime fallible) {
                // Each chunk fails into a slot of its own, which the
                // run keeps if it fails first.
                var slot: rt.ErrData = undefined;
                const start = rt.traceIndex();
                callChunk(body, c, lo, hi, rt.failSlot(&slot)) catch |err| {
                    s.fail(err, &slot, start);
                    return false;
                };
            } else callChunk(body, c, lo, hi, undefined) catch unreachable;
            return true;
        }
    };
    const helpers = defaultAllocator().alloc(Task(void), count - 1) catch oom();
    defer defaultAllocator().free(helpers);
    for (helpers) |*t| t.* = Task(void).spawn(Worker.run, .{ &state, ctx });
    Worker.run(&state, ctx);
    if (fallible and state.failed.load(.acquire)) for (helpers) |t| t.control.cancel();
    for (helpers) |t| t.waitInto(rt.no_slot);
    if (comptime fallible) if (state.failed.load(.acquire)) {
        if (comptime @TypeOf(out) == rt.ErrSlot) rt.putFields(out, &state.failure_data) else rt.dropErrorData(state.failure, &state.failure_data);
        state.trace.pass();
        return state.failure;
    };
}

/// `body(ctx, lo, hi)`, a chunk of a `par` run, given `slot` for its
/// failure's fields when it takes one.
fn callChunk(comptime body: anytype, ctx: anytype, lo: usize, hi: usize, slot: rt.ErrSlot) anyerror!void {
    if (comptime @typeInfo(@TypeOf(body)).@"fn".param_types.len == 4) return body(ctx, lo, hi, slot);
    return body(ctx, lo, hi);
}

/// `par.map(?xs, f, limit: n)`: a List of `f(x)` for each element `x` of
/// the slice `xs`, in its order, each call on one of up to `limit` tasks
/// (`parRun`). Each task writes the values of its chunks in place. When
/// a call fails, the values made are dropped: those that need it are
/// marked as they are made. A failure's fields go into the caller's slot
/// `out_slot`, or are dropped where it has none (`rt.no_slot`).
pub fn parMapInto(xs: anytype, f: anytype, limit: Int, out_slot: anytype) MapOut(@TypeOf(f)) {
    return parMap(xs, f, limit, out_slot, {});
}

/// `par.map(?xs, f, cost: c, limit: n)`: `parMapInto`, the tasks taking
/// the elements costliest first by `c` (`CostClaims`); the values stay
/// in the order of `xs`.
pub fn parMapCostInto(xs: anytype, f: anytype, cost: anytype, limit: Int, out_slot: anytype) MapOut(@TypeOf(f)) {
    return parMap(xs, f, limit, out_slot, elemCosts("par.map", xs, cost));
}

/// `parMapInto`, given `costs` as `parRun` is.
fn parMap(xs: anytype, f: anytype, limit: Int, out_slot: anytype, costs: anytype) MapOut(@TypeOf(f)) {
    const F = @TypeOf(f);
    const R = ReturnOf(F);
    const fallible = @typeInfo(R) == .error_union;
    const V = if (fallible) @typeInfo(R).error_union.payload else R;
    var out = List(V).initCapacity(@intCast(xs.len));
    const Ctx = struct {
        xs: @TypeOf(xs),
        f: F,
        out: []V,
        made: if (marked) []bool else void,

        const marked = fallible and rt.needsDrop(V);

        fn chunk(c: *const @This(), lo: usize, hi: usize, slot: rt.ErrSlot) if (fallible) anyerror!void else void {
            for (lo..hi) |i| {
                if (comptime fallible) {
                    c.out[i] = try c.f.call(rt.argsWithSlot(F, .{rt.readView(&c.xs[i])}, slot));
                    if (comptime marked) c.made[i] = true;
                } else c.out[i] = c.f.call(.{rt.readView(&c.xs[i])});
            }
        }
    };
    const marked = Ctx.marked;
    var ctx: Ctx = .{ .xs = xs, .f = f, .out = out.buf.ptr[0..xs.len], .made = undefined };
    if (comptime marked) {
        ctx.made = defaultAllocator().alloc(bool, xs.len) catch oom();
        @memset(ctx.made, false);
    }
    defer if (comptime marked) defaultAllocator().free(ctx.made);
    if (comptime fallible) {
        parRun(true, xs.len, limit, &ctx, Ctx.chunk, out_slot, costs) catch |err| {
            if (comptime marked) for (ctx.out, ctx.made) |*v, m| if (m) dropElement(V, v);
            rt.drop(&out);
            // Every failure is `f`'s, or a wait's `task.Error` in it.
            return @errorCast(err);
        };
    } else parRun(false, xs.len, limit, &ctx, Ctx.chunk, out_slot, costs);
    out.len = xs.len;
    return out;
}

/// `par.each(!xs, f, limit: n)`: `f(!x)` for each element `x` of the
/// slice `xs`, each call on one of up to `limit` tasks (`parRun`). A
/// failure's fields go into the caller's slot `out`, as `parMapInto`'s do.
pub fn parEachInto(xs: anytype, f: anytype, limit: Int, out: anytype) EachOut(@TypeOf(f)) {
    return parEach(xs, f, limit, out, {});
}

/// `par.each(!xs, f, cost: c, limit: n)`: `parEachInto`, the tasks
/// taking the elements costliest first by `c` (`CostClaims`).
pub fn parEachCostInto(xs: anytype, f: anytype, cost: anytype, limit: Int, out: anytype) EachOut(@TypeOf(f)) {
    return parEach(xs, f, limit, out, elemCosts("par.each", xs, cost));
}

/// `parEachInto`, given `costs` as `parRun` is.
fn parEach(xs: anytype, f: anytype, limit: Int, out: anytype, costs: anytype) EachOut(@TypeOf(f)) {
    const F = @TypeOf(f);
    const fallible = @typeInfo(ReturnOf(F)) == .error_union;
    const Ctx = struct {
        xs: @TypeOf(xs),
        f: F,

        fn chunk(c: *const @This(), lo: usize, hi: usize, slot: rt.ErrSlot) if (fallible) anyerror!void else void {
            for (lo..hi) |i| {
                if (comptime fallible) try c.f.call(rt.argsWithSlot(F, .{&c.xs[i]}, slot)) else c.f.call(.{&c.xs[i]});
            }
        }
    };
    const ctx: Ctx = .{ .xs = xs, .f = f };
    if (comptime !fallible) return parRun(false, xs.len, limit, &ctx, Ctx.chunk, out, costs);
    // Every failure is `f`'s, or a wait's `task.Error` in it.
    return parRun(true, xs.len, limit, &ctx, Ctx.chunk, out, costs) catch |err| @errorCast(err);
}

/// `par.push(!t, ?sizes, f, limit: n)`: push `sizes.sum()` slots onto
/// the table `t` at once (`pushRuns`), then `f(!run, k)` for each run
/// `k`, the next `sizes[k]` of those slots in order, each call on one of
/// up to `limit` tasks (`parRun`, over the runs). Run `k` is the same
/// slots whichever task takes it. The sizes and the room are tested
/// before any task starts; a failure leaves the slots pushed, each
/// holding what it held unless `f` wrote it. A failure's fields go into
/// the caller's slot `out`, as `parMapInto`'s do.
pub fn parPushInto(t: anytype, sizes: anytype, f: anytype, limit: Int, out: anytype) EachOut(@TypeOf(f)) {
    return parPush(t, sizes, f, limit, out, {});
}

/// `par.push(!t, ?sizes, f, cost: c, limit: n)`: `parPushInto`, the
/// tasks taking the runs costliest first by `c(k)` (`CostClaims`); each
/// run is still the same slots.
pub fn parPushCostInto(t: anytype, sizes: anytype, f: anytype, cost: anytype, limit: Int, out: anytype) EachOut(@TypeOf(f)) {
    return parPush(t, sizes, f, limit, out, runCosts(sizes.len, cost));
}

/// `parPushInto`, given `costs` as `parRun` is.
fn parPush(t: anytype, sizes: anytype, f: anytype, limit: Int, out: anytype, costs: anytype) EachOut(@TypeOf(f)) {
    const F = @TypeOf(f);
    const fallible = @typeInfo(ReturnOf(F)) == .error_union;
    const T = @typeInfo(@TypeOf(t.slots)).pointer.child;
    // `starts[k]` is run `k`'s first slot past `first`, and
    // `starts[sizes.len]` the slots of every run.
    const starts = defaultAllocator().alloc(u64, sizes.len + 1) catch oom();
    defer defaultAllocator().free(starts);
    var total: u64 = 0;
    for (sizes, 0..) |size, k| {
        if (size < 0) negativeRun(k, size);
        starts[k] = total;
        total +|= @intCast(size);
    }
    starts[sizes.len] = total;
    const first = t.pushRuns(total);
    const Ctx = struct {
        slots: [*]T,
        starts: []const u64,
        f: F,

        fn chunk(c: *const @This(), lo: usize, hi: usize, slot: rt.ErrSlot) if (fallible) anyerror!void else void {
            for (lo..hi) |k| {
                const run = c.slots[@intCast(c.starts[k])..@intCast(c.starts[k + 1])];
                const i: Int = @intCast(k);
                if (comptime fallible) try c.f.call(rt.argsWithSlot(F, .{ run, i }, slot)) else c.f.call(.{ run, i });
            }
        }
    };
    const ctx: Ctx = .{ .slots = t.slots + @as(usize, @intCast(first)), .starts = starts, .f = f };
    if (comptime !fallible) return parRun(false, sizes.len, limit, &ctx, Ctx.chunk, out, costs);
    // Every failure is `f`'s, or a wait's `task.Error` in it.
    return parRun(true, sizes.len, limit, &ctx, Ctx.chunk, out, costs) catch |err| @errorCast(err);
}

fn negativeRun(k: usize, size: Int) noreturn {
    @branchHint(.cold);
    var buf: [128]u8 = undefined;
    @panic(std.fmt.bufPrint(&buf, "par.push takes no negative size, and run {d}'s is {d}", .{ k, size }) catch "par.push takes no negative size");
}

/// What `par.workers` gives for `f`: a List of each call's value, or
/// nothing when `f` gives nothing, failing when `f` can.
fn WorkersOut(comptime F: type) type {
    const R = ReturnOf(F);
    const fallible = @typeInfo(R) == .error_union;
    const V = if (fallible) @typeInfo(R).error_union.payload else R;
    const ok = if (V == void) void else List(V);
    return if (fallible) WaitErr(&.{R})!ok else ok;
}

/// `par.workers(!states, ?items, f)`: one task for each state, the
/// calling task among them, each calling `f(!s, x)` with its own state
/// `s` on the next item `x` it takes, in the order of `items`, until
/// none is left. A List of each call's value, in the order of the
/// items, whichever task made it; nothing when `f` gives nothing. The
/// first call to fail stops the tasks taking more and cancels them,
/// and once all have ended, the call fails with its error, the values
/// made dropped; its fields go into the caller's slot `out_slot`, as
/// `parMapInto`'s do.
pub fn parWorkersInto(states: anytype, items: anytype, f: anytype, out_slot: anytype) WorkersOut(@TypeOf(f)) {
    return parWorkers(states, items, f, out_slot, {});
}

/// `par.workers(!states, ?items, f, cost: c)`: `parWorkersInto`, the
/// tasks taking the items costliest first by `c` (`CostClaims`), when
/// more than one runs; the values stay in the order of the items.
pub fn parWorkersCostInto(states: anytype, items: anytype, f: anytype, cost: anytype, out_slot: anytype) WorkersOut(@TypeOf(f)) {
    return parWorkers(states, items, f, out_slot, elemCosts("par.workers", items, cost));
}

/// `parWorkersInto`, given `costs` as `parRun` is.
fn parWorkers(states: anytype, items: anytype, f: anytype, out_slot: anytype, costs: anytype) WorkersOut(@TypeOf(f)) {
    const by_cost = @TypeOf(costs) != void;
    const F = @TypeOf(f);
    const R = ReturnOf(F);
    const fallible = @typeInfo(R) == .error_union;
    const V = if (fallible) @typeInfo(R).error_union.payload else R;
    const gives = V != void;
    const n = items.len;
    if (states.len == 0 and n > 0) @panic("par.workers has no states to take the items");
    var out = if (gives) List(V).initCapacity(@intCast(n)) else {};
    _ = &out;
    const Ctx = struct {
        items: @TypeOf(items),
        f: F,
        out: if (gives) []V else void,
        made: if (marked) []bool else void,
        next: std.atomic.Value(usize) = .init(0),
        /// The claims, given `cost:` and more than one state.
        claims: ?*CostClaims = null,
        failed: std.atomic.Value(bool) = .init(false),
        failure: anyerror = undefined,
        failure_data: rt.ErrData = undefined,
        trace: rt.TaskTrace = .{},

        const marked = fallible and gives and rt.needsDrop(V);
        const Ctx = @This();

        /// The worker of state `s`: the next item, or the next claim's,
        /// until none is left or a call has failed.
        fn run(c: *Ctx, s: @TypeOf(&states[0])) void {
            if (comptime by_cost) if (c.claims) |claims| {
                while (!c.failed.load(.acquire)) {
                    const claim = claims.claim() orelse return;
                    for (claim) |i| if (!c.take(s, i)) return;
                }
                return;
            };
            while (!c.failed.load(.acquire)) {
                const i = c.next.fetchAdd(1, .monotonic);
                if (i >= c.items.len) return;
                if (!c.take(s, i)) return;
            }
        }

        /// Call `f` with state `s` on item `i`; false when it fails.
        inline fn take(c: *Ctx, s: @TypeOf(&states[0]), i: usize) bool {
            const x = rt.readView(&c.items[i]);
            if (comptime fallible) {
                // Each call fails into a slot of its own, which the
                // run keeps if it fails first.
                var slot: rt.ErrData = undefined;
                const start = rt.traceIndex();
                const v = c.f.call(rt.argsWithSlot(F, .{ s, x }, rt.failSlot(&slot))) catch |err| {
                    // A flag set once, not a lock: uncounted for preemption.
                    if (c.failed.cmpxchgStrong(false, true, .acq_rel, .acquire) == null) {
                        c.failure = err;
                        c.failure_data = slot;
                        c.trace.keep(@as(anyerror!void, err), start, false);
                    } else rt.dropErrorData(err, &slot);
                    return false;
                };
                if (comptime gives) c.out[i] = v;
                if (comptime marked) c.made[i] = true;
            } else if (comptime gives) {
                c.out[i] = c.f.call(.{ s, x });
            } else c.f.call(.{ s, x });
            return true;
        }
    };
    const marked = Ctx.marked;
    var ctx: Ctx = .{ .items = items, .f = f, .out = if (gives) out.buf.ptr[0..n] else {}, .made = undefined };
    if (comptime marked) {
        ctx.made = defaultAllocator().alloc(bool, n) catch oom();
        @memset(ctx.made, false);
    }
    defer if (comptime marked) defaultAllocator().free(ctx.made);
    var claims: if (by_cost) CostClaims else void = undefined;
    if (by_cost and states.len > 1 and n > 1) {
        claims = CostClaims.init(n, states.len, costs);
        ctx.claims = &claims;
    }
    defer if (by_cost) if (ctx.claims) |cl| cl.deinit();
    if (states.len > 0) {
        // The other states' tasks start first, so each takes items as
        // soon as it runs; the calling task works with the first state.
        const helpers = defaultAllocator().alloc(Task(void), states.len - 1) catch oom();
        defer defaultAllocator().free(helpers);
        for (helpers, states[1..]) |*t, *s| t.* = Task(void).spawn(Ctx.run, .{ &ctx, s });
        Ctx.run(&ctx, &states[0]);
        if (fallible and ctx.failed.load(.acquire)) for (helpers) |t| t.control.cancel();
        for (helpers) |t| t.waitInto(rt.no_slot);
    }
    if (comptime fallible) if (ctx.failed.load(.acquire)) {
        if (comptime @TypeOf(out_slot) == rt.ErrSlot) rt.putFields(out_slot, &ctx.failure_data) else rt.dropErrorData(ctx.failure, &ctx.failure_data);
        ctx.trace.pass();
        if (comptime marked) for (ctx.out, ctx.made) |*v, m| if (m) dropElement(V, v);
        if (comptime gives) rt.drop(&out);
        // Every failure is `f`'s, or a wait's `task.Error` in it.
        return @errorCast(ctx.failure);
    };
    if (comptime gives) {
        out.len = n;
        return out;
    }
}

/// A boundary a panic stops at: a call of `task.isolate(f)`, which runs
/// `f` on a stack apart (`rt.sched.runApart`), and lists every task
/// started under it, by `f` or by those tasks, until it ends. A panic in
/// `f`, or in a task under it, stops them all: each is canceled, and
/// the isolate waits for them to end, since they may point into `f`'s
/// frames. Then `f`'s stack is left where it stands, its frames
/// abandoned, what they own left allocated, and `isolate` fails with
/// `task.Error.panicked`. Nothing outside `f` was given to it as a write view,
/// so all a panic half-changed is `f`'s own.
pub const Isolate = struct {
    /// The fiber `isolate` was called on, whose own stack waits at
    /// `home` while `f` runs apart.
    fiber: ?*rt.sched.Fiber,
    /// The innermost task the fiber ran inline as it began
    /// (`rt.sched.Inline`): a panic stops here only at that level
    /// (`here`), and a task run inline under it on the same fiber, as an
    /// actor's runner's method's tasks are, ends as on a fiber of its own.
    at: ?*rt.sched.Inline = null,
    home: usize = 0,
    /// The isolate this one is inside, on the same fiber.
    outer: ?*Isolate,
    /// The fiber's latest hold on an actor when it began: a panic that
    /// stops here ends only the actors held since (`actorsDie`).
    held: ?*rt.sched.Held = null,
    /// The record of an actor's runner (`Actor.runner`), which lists what
    /// the runner's methods start: a panic on the runner stops at the
    /// runner, and one in such a task passes to the method that waits.
    runner: bool = false,
    /// What the task that began it had of its state then, which a panic
    /// that stops here puts back (`rt.backTo`); none for a runner's.
    mark: ?rt.TaskMark = null,
    /// Set once a panic reached it.
    panicked: std.atomic.Value(bool) = .init(false),
    /// Its id, for the leak checker's count of what a panic leaves; 0
    /// for a runner's, whose frames `rt.leaveFrames` accounts for.
    id: u32,
    lock: rt.sched.SpinLock = .{},
    first: ?*Control = null,
    /// Set once a panic stops it: a task listed after is canceled at once.
    stopping: bool = false,
    /// The fiber waiting for its last task to end (`stop`).
    stopper: rt.sched.Waiters = .{},
    /// Tasks under it that panicked and have yet to switch off their
    /// stacks, and the stacks they left it (`panicked`), which it gives
    /// back once every task under it has ended, since those tasks may
    /// read the frames on them (`isolateWith`).
    leaving: u32 = 0,
    kept: std.ArrayList(rt.sched.Stack) = .empty,

    noinline fn add(self: *Isolate, c: *Control) void {
        self.lock.lock();
        defer self.lock.unlock();
        if (self.stopping) c.cancel();
        c.iso_prev = null;
        c.next = self.first;
        if (self.first) |n| n.iso_prev = c;
        self.first = c;
    }

    noinline fn remove(self: *Isolate, c: *Control) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.unlink(c);
    }

    /// Take `c` off the list, under the lock, and wake the stopper once
    /// none is left.
    fn unlink(self: *Isolate, c: *Control) void {
        if (c.iso_prev) |p| p.next = c.next else self.first = c.next;
        if (c.next) |n| n.iso_prev = c.iso_prev;
        c.iso_prev = null;
        c.next = null;
        if (self.first == null and self.leaving == 0) _ = self.stopper.wakeAll();
    }

    /// A task that panicked under it has switched off the stack it left
    /// it for good (`rt.sched.abandon`): its usual end follows.
    fn left(f: *rt.sched.Fiber) void {
        const self = f.state.isolate.?;
        self.lock.lock();
        self.leaving -= 1;
        if (self.first == null and self.leaving == 0) _ = self.stopper.wakeAll();
        self.lock.unlock();
        rt.sched.Header.end(f);
    }

    /// Cancel every task listed, and every one listed later; with
    /// `wait`, sleep until none is and every task that panicked has left
    /// its stack.
    ///
    /// A task whose record lies in its maker's frame stays listed after
    /// it ends, until whoever reads its end takes it off (`Control.finish`).
    /// When its maker panicked, that is the stopper: under the lock, it
    /// takes off each such record whose `Done` reads `ended`. A record
    /// still listed lies in a frame that is live, or on a stack the
    /// isolate keeps, so the stopper reads none that was let go
    /// (formal/Models/FrameRecord.lean, the stopper's step 1 of the
    /// `fixed` order). Nothing wakes it as such a task ends, since whoever
    /// ran it touches no isolate after: it looks again after a while,
    /// from 20 µs, doubling to 1 ms.
    fn stop(self: *Isolate, wait: bool) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.stopping = true;
        var c = self.first;
        while (c) |x| : (c = x.next) x.cancel();
        var poll: i96 = 20_000;
        while (wait) {
            const frames = self.takeEndedFrames();
            if (self.first == null and self.leaving == 0) break;
            const deadline: ?i96 = if (frames) rt.sched.nowNs() + poll else null;
            if (frames) poll = @min(poll * 2, 1_000_000);
            _ = rt.sched.sleepOn(&self.stopper, &self.lock, deadline, false);
        }
    }

    /// Under the lock: take off every listed task whose record lies in
    /// its maker's frame and has ended; whether one that has not is left.
    fn takeEndedFrames(self: *Isolate) bool {
        var pending = false;
        var c = self.first;
        while (c) |x| {
            c = x.next;
            if (!x.in_frame) continue;
            if (x.frameEnded()) self.unlink(x) else pending = true;
        }
        return pending;
    }

    /// Give back the stacks tasks that panicked left it: every task under
    /// it has ended, so nothing reads the frames on them.
    fn giveBack(self: *Isolate) void {
        for (self.kept.items) |s| rt.sched.giveStack(s);
        self.kept.deinit(std.heap.smp_allocator);
    }

    /// Whether it was begun by the running task: on this fiber, at the
    /// level the fiber runs inline now.
    fn here(self: *const Isolate, f: ?*rt.sched.Fiber) bool {
        if (self.fiber != f) return false;
        const x = f orelse return true;
        return self.at == x.inline_top;
    }

    /// Whether `from`, the nearest isolate of a task, is `self` or inside
    /// it.
    fn holds(self: *const Isolate, from: ?*Isolate) bool {
        var at = from;
        while (at) |x| : (at = x.outer) if (x == self) return true;
        return false;
    }
};

/// `task.isolate(f)`: run `f` (a `rig.FnRef` that takes nothing) apart,
/// and give what it gives; or, when a panic in it or in a task under it
/// reached this boundary, fail with `task.Error.panicked` (`Isolate`). A
/// failure's fields go into the caller's slot `out`, or are dropped
/// where it has none (`rt.no_slot`).
pub fn isolateInto(f: anytype, out: anytype) IsolateOut(@TypeOf(f)) {
    var own: rt.ErrData = undefined;
    const slot: rt.ErrSlot = if (comptime @TypeOf(out) == rt.ErrSlot) out else rt.failSlot(&own);
    const result = isolateWith(f, slot);
    if (comptime @TypeOf(out) != rt.ErrSlot) if (result) |_| {} else |err| rt.dropErrorData(err, &own);
    return result;
}

/// `isolate`, with `f`'s failure's fields in `slot` when it takes one.
fn isolateWith(f: anytype, slot: rt.ErrSlot) IsolateOut(@TypeOf(f)) {
    const F = @TypeOf(f);
    const R = ReturnOf(F);
    const state = task();
    const fiber = rt.sched.current();
    var rec: Isolate = .{ .fiber = fiber, .at = if (fiber) |x| x.inline_top else null, .held = if (fiber) |x| x.held else null, .outer = state.isolate, .id = rt.isolateBegins(state.isolate), .mark = rt.taskMark() };
    const Run = struct {
        f: F,
        rec: *Isolate,
        slot: rt.ErrSlot,
        result: R = undefined,
        /// The sites a failure of `f` passed (`rt.TaskTrace`).
        trace: rt.TaskTrace = .{},

        fn entry(p: *anyopaque) callconv(.c) noreturn {
            const run: *@This() = @ptrCast(@alignCast(p));
            // This frame starts a stack, and holds Zig's trace, whose
            // sites of a failure Zig drops once it is stored in memory:
            // they are kept from a `const` first.
            if (comptime rt.traced) {
                const result = run.f.call(rt.argsWithSlot(F, .{}, run.slot));
                run.trace.keep(result, 0, false);
                run.result = result;
            } else run.result = run.f.call(rt.argsWithSlot(F, .{}, run.slot));
            rt.sched.leaveApart(run.rec.home);
        }
    };
    var run: Run = .{ .f = f, .rec = &rec, .slot = slot };
    state.isolate = &rec;
    rt.sched.runApart(&rec.home, &run, Run.entry);
    task().isolate = rec.outer;
    rec.giveBack();
    if (rec.panicked.load(.seq_cst)) {
        run.trace.drop();
        return panicked_error;
    }
    run.trace.pass();
    return run.result;
}

/// `task.supervise(f, restarts: n, per: ns)`: run `f` isolated, and run
/// it again when it fails or panics, at most `n` times within `ns`
/// nanoseconds (always when `n` is negative; within any time when `ns` is
/// 0); past that, fail as its last run failed. A cancel or a deadline is
/// no failure to start again from: it fails at once. The last run's
/// failure's fields go into the caller's slot `out`, as `isolateInto`'s
/// do; a run started again drops its fields first.
pub fn superviseInto(f: anytype, restarts: Int, per: Int, out: anytype) IsolateOut(@TypeOf(f)) {
    var count: Int = 0;
    var window: i96 = 0;
    while (true) {
        var own: rt.ErrData = undefined;
        if (isolateWith(f, rt.failSlot(&own))) |v| return v else |err| {
            errdefer if (comptime @TypeOf(out) == rt.ErrSlot) {
                rt.putFields(out, &own);
            } else rt.dropErrorData(err, &own);
            if (err == canceled_error or err == timeout_error) return err;
            if (restarts >= 0) {
                if (per > 0) {
                    const now = rt.sched.nowNs();
                    if (count == 0 or now - window > per) {
                        window = now;
                        count = 0;
                    }
                }
                if (count >= restarts) return err;
                count += 1;
            }
            rt.dropErrorData(err, &own);
        }
    }
}

/// What `isolate` gives for `f`: its value, failing as it can fail and
/// with `task.Error.panicked`.
fn IsolateOut(comptime F: type) type {
    const R = ReturnOf(F);
    return WaitErr(&.{R})!(if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R);
}

/// `task.Error.panicked`, what `isolate` fails with when a panic reached
/// it.
const panicked_error = error.@"std.task.Error.panicked";

/// A panic, reported, reached `iso`, the running task's nearest isolate.
/// On the isolate's own fiber, its tasks are stopped and waited for, and
/// the fiber leaves the stack apart for its own (`Isolate`). In a task
/// under it, the tasks are stopped, and this task ends where it stands,
/// marked as panicked, so its owner's wait or drop passes the panic on,
/// up to the isolate's fiber; its stack stays the isolate's until every
/// task under it has ended.
pub fn panicked(iso: *Isolate) noreturn {
    iso.panicked.store(true, .seq_cst);
    rt.isolatePanicked(iso.id);
    rt.leaveFrames();
    if (iso.here(rt.sched.current())) {
        task().unwinding = true;
        iso.stop(true);
        task().unwinding = false;
        // The frames above the isolate are abandoned, still in place:
        // their steps run, and the task's state is what it was.
        if (iso.mark) |m| rt.backTo(m) else rt.resetTo(null);
        rt.sched.leaveApart(iso.home);
    }
    rt.resetTo(null);
    // Tasks under the isolate may view this task's frames: the
    // task's stack goes to the isolate, which gives it back once they have
    // ended, and is counted leaving before the task's end can wake it.
    const f = rt.sched.current().?;
    iso.lock.lock();
    iso.leaving += 1;
    iso.kept.append(std.heap.smp_allocator, f.stack.?) catch oom();
    f.stack = null;
    iso.lock.unlock();
    iso.stop(false);
    if (task().own) |c| c.finish();
    rt.sched.abandon(Isolate.left);
}

// -----------------------------------------------------------------------------
// Channels
// -----------------------------------------------------------------------------

/// `Chan(T)`: a bounded channel, behind a shared handle counted
/// atomically (`*Chan[T](n)`), so its handles go to any task. `send`
/// waits for room, `recv` for a value, and both are fallible waiting
/// points; a closed channel gives its receivers what it holds, then
/// none. Every operation is a select of its own (`selectArms`): one
/// record (`Sel`) the first operation that can complete claims with one
/// compare-and-swap, so of a select's arms exactly one commits.
pub fn Chan(comptime T: type) type {
    return struct {
        lock: rt.sched.SpinLock = .{},
        buf: []T,
        head: usize = 0,
        len: usize = 0,
        closed: bool = false,
        /// Operations waiting to receive and to send, oldest first.
        receivers: Queue = .{},
        senders: Queue = .{},

        const Self = @This();
        /// Marks the type for `rt.Shared`'s atomic counts.
        pub const __rig_chan = {};
        /// Its arguments, for `typeName`.
        pub const __rig_args = .{T};
        pub const Item = T;

        pub fn __rig_print(_: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("<chan>");
        }

        pub fn __rig_drop(self: *Self) void {
            while (self.len > 0) {
                var v = self.take();
                dropElement(T, &v);
            }
            defaultAllocator().free(self.buf);
        }

        /// A waiting operation: an arm of a select, in its caller's
        /// frame. A receiver's `value` is filled when a sender claims it;
        /// a sender's is taken when a receiver does.
        pub const Node = struct {
            sel: *Sel,
            arm: u32,
            value: T = undefined,
            /// Claimed by a close, not a value: a receiver gets none, and
            /// a sender panics in its own task.
            closed: bool = false,
            next: ?*Node = null,
            prev: ?*Node = null,
        };

        const Queue = struct {
            first: ?*Node = null,
            last: ?*Node = null,

            fn push(q: *Queue, n: *Node) void {
                n.next = null;
                n.prev = q.last;
                if (q.last) |l| l.next = n else q.first = n;
                q.last = n;
            }

            fn remove(q: *Queue, n: *Node) void {
                if (n.prev) |p| p.next = n.next else if (q.first == n) q.first = n.next else return;
                if (n.next) |x| x.prev = n.prev else q.last = n.prev;
                n.next = null;
                n.prev = null;
            }

            /// The oldest node whose select this claims for it, taken
            /// off the queue; nodes whose select is over are dropped.
            fn claim(q: *Queue) ?*Node {
                while (q.first) |n| {
                    q.remove(n);
                    if (n.sel.claim(n.arm)) return n;
                }
                return null;
            }
        };

        pub fn make(capacity: Int) Self {
            const cap: usize = @intCast(@max(capacity, 1));
            return .{ .buf = defaultAllocator().alloc(T, cap) catch oom() };
        }

        fn put(self: *Self, v: T) void {
            self.buf[(self.head + self.len) % self.buf.len] = v;
            self.len += 1;
        }

        fn take(self: *Self) T {
            const v = self.buf[self.head];
            self.head = (self.head + 1) % self.buf.len;
            self.len -= 1;
            return v;
        }

        /// Receive at once, under the lock, into `out`, Rig's `T?`
        /// (`rt.Opt`): a value buffered (moving a waiting sender's into
        /// its place), or one a waiting sender hands over, or none when
        /// closed; false when it would wait.
        fn recvNow(self: *Self, out: *rt.Opt(T)) bool {
            if (self.len > 0) {
                out.* = rt.pack(rt.Opt(T), self.take());
                if (self.senders.claim()) |n| {
                    self.put(n.value);
                    n.sel.wake();
                }
                return true;
            }
            if (self.senders.claim()) |n| {
                out.* = rt.pack(rt.Opt(T), n.value);
                n.sel.wake();
                return true;
            }
            if (self.closed) {
                out.* = rt.pack(rt.Opt(T), null);
                return true;
            }
            return false;
        }

        /// Send `v` at once, under the lock, to an open channel: to a
        /// waiting receiver, or into the buffer; false when it would wait.
        fn sendNow(self: *Self, v: T) bool {
            if (self.receivers.claim()) |n| {
                n.value = v;
                n.sel.wake();
                return true;
            }
            if (self.len < self.buf.len) {
                self.put(v);
                return true;
            }
            return false;
        }

        /// `!ch.send(<v)!`: wait for room, and send `v`.
        pub fn send(self: *Self, v: T) anyerror!void {
            var arms = .{SendArm(T){ .chan = self, .value = v }};
            _ = try selectArms(0, &arms);
        }

        /// `(!ch).recv()!`: wait for a value, or none once the channel is
        /// closed and empty, as Rig's `T?` (`rt.Opt`), which holds `none`
        /// in a niche of `T` where it has one.
        pub fn recv(self: *Self) anyerror!rt.Opt(T) {
            var arms = .{RecvArm(T){ .chan = self }};
            _ = try selectArms(0, &arms);
            return arms[0].got;
        }

        /// `!ch.close()`: no more sends; receivers waiting get none, and
        /// senders waiting wake to panic in their own tasks, as a later
        /// send does (`SendArm.finish`).
        pub fn close(self: *Self) void {
            self.lock.lock();
            defer self.lock.unlock();
            if (self.closed) return;
            self.closed = true;
            inline for (.{ &self.receivers, &self.senders }) |q| {
                while (q.claim()) |n| {
                    n.closed = true;
                    n.sel.wake();
                }
            }
        }
    };
}

/// `*Chan[T](n)`: a channel of `n` slots (at least one), behind its first
/// handle.
pub fn chan(comptime T: type, capacity: Int) *rt.Shared(Chan(T)) {
    return rt.shared(Chan(T).make(capacity));
}

const Sel = rt.sched.Select;

/// A receiving arm: `!ch.on_recv()`, or `recv` alone.
pub fn RecvArm(comptime T: type) type {
    return struct {
        chan: *Chan(T),
        node: Chan(T).Node = undefined,
        /// What it received, as Rig's `T?` (`rt.Opt`), the type the
        /// select's variant carries.
        got: rt.Opt(T) = rt.pack(rt.Opt(T), null),

        pub const Value = rt.Opt(T);

        fn key(a: *@This()) usize {
            return @intFromPtr(a.chan);
        }

        fn now(a: *@This()) bool {
            return a.chan.recvNow(&a.got);
        }

        /// Whether `now` may succeed: false only where it can't. A sender
        /// it finds waiting may be one whose select is over.
        fn may(a: *@This()) bool {
            return a.chan.len > 0 or a.chan.closed or a.chan.senders.first != null;
        }

        fn wait(a: *@This(), sel: *Sel, arm: u32) void {
            a.node = .{ .sel = sel, .arm = arm };
            a.chan.receivers.push(&a.node);
        }

        fn unwait(a: *@This()) void {
            a.chan.receivers.remove(&a.node);
        }

        /// It won while waiting: what the sender or the close left.
        fn won(a: *@This()) void {
            a.got = rt.pack(rt.Opt(T), if (a.node.closed) null else a.node.value);
        }

        /// It lost: nothing of it to drop.
        fn lost(_: *@This()) void {}

        fn finish(_: *@This()) void {}
    };
}

/// A sending arm: `!ch.on_send(<v)`, or `send` alone.
pub fn SendArm(comptime T: type) type {
    return struct {
        chan: *Chan(T),
        value: T,
        node: Chan(T).Node = undefined,
        /// It found the channel closed, or a close claimed it.
        closed: bool = false,

        fn key(a: *@This()) usize {
            return @intFromPtr(a.chan);
        }

        fn now(a: *@This()) bool {
            a.closed = a.chan.closed;
            return a.closed or a.chan.sendNow(a.value);
        }

        /// Whether `now` may succeed, as a receiving arm's `may`.
        fn may(a: *@This()) bool {
            return a.chan.len < a.chan.buf.len or a.chan.closed or a.chan.receivers.first != null;
        }

        fn wait(a: *@This(), sel: *Sel, arm: u32) void {
            a.node = .{ .sel = sel, .arm = arm, .value = a.value };
            a.chan.senders.push(&a.node);
        }

        fn unwait(a: *@This()) void {
            a.chan.senders.remove(&a.node);
        }

        fn won(a: *@This()) void {
            a.closed = a.node.closed;
        }

        /// It lost: the value it held is dropped.
        fn lost(a: *@This()) void {
            dropElement(T, &a.value);
        }

        /// It won, once every channel's lock is let go: a send on a
        /// closed channel panics here, in the sender's own task.
        fn finish(a: *@This()) void {
            if (a.closed) @panic("send on a closed channel");
        }
    };
}

/// A deadline arm: `time.after(ns)`, which completes once its time,
/// `ns` nanoseconds after the arm is made, has come. It holds no channel
/// (`key` 0, which `lockAll` skips) and carries nothing.
pub const AfterArm = struct {
    at: i96,

    fn key(_: *AfterArm) usize {
        return 0;
    }

    fn now(a: *AfterArm) bool {
        return nowNs() >= a.at;
    }

    fn wait(_: *AfterArm, _: *Sel, _: u32) void {}
    fn unwait(_: *AfterArm) void {}
    fn won(_: *AfterArm) void {}
    fn lost(_: *AfterArm) void {}
    fn finish(_: *AfterArm) void {}
};

/// A task's end: `?t.on_end()`, which completes once the task has
/// ended, and carries nothing: the select views the task, whose holder
/// takes its result with `>t`. It holds no channel (`key` 0) and waits
/// on the task's `Done`, as `>t` does: the end claims the select, as a
/// channel's sender does, so of the tasks it waits for the first to end
/// wins. It takes its watch back when the select returns, so a task that
/// ends later, wherever it was moved, touches nothing of this select's.
pub const EndArm = struct {
    done: *rt.sched.Done,

    fn key(_: *EndArm) usize {
        return 0;
    }

    fn now(a: *EndArm) bool {
        return a.done.over();
    }

    /// A task that ended since `now` looked claims the select here, for
    /// its end claimed nothing.
    fn wait(a: *EndArm, sel: *Sel, arm: u32) void {
        if (a.done.watch(sel, arm)) _ = sel.claim(arm);
    }

    fn unwait(a: *EndArm) void {
        a.done.unwatch();
    }

    fn won(_: *EndArm) void {}
    fn lost(_: *EndArm) void {}
    fn finish(_: *EndArm) void {}
};

/// `rig.endArm(t)`: the arm of `?t.on_end()`, given the task where it is
/// held, or a view of it.
pub fn endArm(t: anytype) EndArm {
    return .{ .done = endDone(t) };
}

fn endDone(t: anytype) *rt.sched.Done {
    const T = @TypeOf(t);
    if (@typeInfo(T) == .pointer and @typeInfo(@typeInfo(T).pointer.child) == .pointer) return endDone(t.*);
    return &t.job.header.done;
}

/// `rig.afterArm(ns)`: the arm of `time.after(...)`, whose time is `ns`
/// nanoseconds from now.
pub fn afterArm(ns: Int) AfterArm {
    return .{ .at = nowNs() + @max(ns, 0) };
}

/// The earliest time of `arms`' deadline arms, if any.
fn afterAt(arms: anytype) ?i96 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    var at: ?i96 = null;
    inline for (0..n) |k| if (comptime @TypeOf(arms[k]) == AfterArm) {
        at = earlier(at, arms[k].at);
    };
    return at;
}

/// The first of `arms`' deadline arms whose time has come, if any.
fn afterDue(arms: anytype) ?u32 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    inline for (0..n) |k| if (comptime @TypeOf(arms[k]) == AfterArm) {
        if (arms[k].now()) return k;
    };
    return null;
}

/// `rig.recvArm(handle, {})` and `rig.sendArm(handle, v, {})`: the arms
/// `task.select` takes.
pub fn recvArm(handle: anytype, _: void) RecvArm(ChanItem(@TypeOf(handle))) {
    return .{ .chan = &chanBox(handle).value };
}

pub fn sendArm(handle: anytype, v: anytype, _: void) SendArm(ChanItem(@TypeOf(handle))) {
    return .{ .chan = &chanBox(handle).value, .value = v };
}

fn chanBox(handle: anytype) ChanBox(@TypeOf(handle)) {
    return if (@typeInfo(@typeInfo(@TypeOf(handle)).pointer.child) == .pointer) handle.* else handle;
}

fn ChanBox(comptime H: type) type {
    const Child = @typeInfo(H).pointer.child;
    return if (@typeInfo(Child) == .pointer) Child else H;
}

fn ChanItem(comptime H: type) type {
    return @FieldType(@typeInfo(ChanBox(H)).pointer.child, "value").Item;
}

/// Wait until one of `arms` (a tuple, behind a pointer) completes, and
/// give its index: at once when one can, by turns when several can
/// (`armNow`); else each waits on its channel or task, and the first to
/// complete claims the select, which wakes and takes the others back.
/// `place` is the select in the program, `rt.placeOf`. A fallible waiting
/// point: a cancel or the deadline ends it, unless an arm won first.
/// Every arm but the winner is `lost`, and the winner `finish`es outside
/// the locks, so a panic there leaves no channel locked.
fn selectArms(place: u64, arms: anytype) anyerror!u32 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    if (canceledHere()) return dropAll(arms, canceled_error);
    if (pastDeadline()) return dropAll(arms, timeout_error);
    lockAll(arms);
    if (armNow(place, arms)) |winner| return winner;
    const f = rt.sched.current() orelse {
        unlockAll(arms);
        @panic("a channel waited outside a task");
    };
    var sel: Sel = .{ .fiber = f };
    var e = rt.sched.beginWait(true);
    sel.epoch.store(e, .seq_cst);
    inline for (0..n) |k| arms[k].wait(&sel, k);
    unlockAll(arms);
    // A deadline arm wakes the select at its time, as the task's own
    // deadline does, and claims it then.
    const wake_at = earlier(task().deadline, afterAt(arms));
    while (true) {
        if (sel.state.load(.seq_cst) != Sel.open) break;
        if (canceledHere() or pastDeadline()) {
            _ = sel.state.cmpxchgStrong(Sel.open, Sel.gave_up, .seq_cst, .seq_cst);
            break;
        }
        if (afterDue(arms)) |k| if (sel.claim(k)) break;
        rt.sched.commitWait(e, wake_at);
        if (sel.state.load(.seq_cst) != Sel.open) break;
        e = rt.sched.beginWait(true);
        sel.epoch.store(e, .seq_cst);
    }
    // Take back the arms still waiting; the winner's claimer is done with
    // it, since it held that channel's lock.
    lockAll(arms);
    inline for (0..n) |k| arms[k].unwait();
    unlockAll(arms);
    const state = sel.state.load(.acquire);
    if (state == Sel.gave_up) {
        inline for (0..n) |k| arms[k].lost();
        return if (canceledHere()) canceled_error else timeout_error;
    }
    const winner: u32 = state - 1;
    inline for (0..n) |k| if (k == winner) arms[k].won();
    return finishAll(arms, winner);
}

/// With every channel of `arms` locked, the one that completes now: its
/// index, the locks let go and every other arm lost (`finishAll`). Null,
/// still locked, when none can. Where several may, they are tried in this
/// task's order for this select (`Turns`), and the one taken goes to its
/// end: so of the rounds in which an arm may complete, each other arm is
/// taken in at most one before it is. Rounds in which it can't don't count.
/// Where one may, there is nothing to choose, and the order stays as it is.
inline fn armNow(place: u64, arms: anytype) ?u32 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    if (n == 1) {
        if (!arms[0].now()) return null;
        unlockAll(arms);
        return finishAll(arms, 0);
    }
    var may: [n]bool = undefined;
    var count: usize = 0;
    var winner: u32 = 0;
    inline for (0..n) |k| {
        // A channel's `now` commits; a deadline's or a task's only looks.
        may[k] = if (comptime @hasField(@TypeOf(arms[k]), "chan")) arms[k].may() else arms[k].now();
        if (may[k]) {
            count += 1;
            winner = k;
        }
    }
    if (count == 0) return null;
    if (count == 1) {
        if (!nowAt(arms, winner)) return null;
    } else {
        const order = turnsOf(place, turnsKey(place, arms), n).order(n);
        winner = for (0..n) |i| {
            const k = order.at(i);
            if (may[k] and nowAt(arms, k)) {
                order.toEnd(i, k);
                break k;
            }
        } else return null;
    }
    unlockAll(arms);
    return finishAll(arms, winner);
}

fn nowAt(arms: anytype, at: usize) bool {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    inline for (0..n) |k| if (k == at) return arms[k].now();
    unreachable;
}

/// How many orders (`Turns`) the program has made.
var orders_made_var: std.atomic.Value(u64) = .init(0);
const orders_made = split.cell(&orders_made_var, "tasks.orders_made");

/// The order in which one task's next choice in one select tries the
/// arms: the one taken longest ago first. A task has a list of them
/// (`rt.TaskState.turns`), the one used last first, each made when a
/// select first finds several arms ready, and freed as the task ends
/// (`endTurns`).
pub const Turns = struct {
    next: ?*Turns,
    /// The select (`placeOf`), and what its arms wait on (`turnsKey`).
    place: u64,
    key: u64,
    /// How many arms, whose `ArmOrder` lies behind this.
    n: u32,

    /// So many a task keeps for one select, each for other channels or
    /// tasks: one run on new ones each time would otherwise keep one a
    /// run. Of its selects, it keeps every one.
    const max = 32;

    fn order(t: *Turns, comptime n: usize) *ArmOrder(n) {
        std.debug.assert(t.n == n);
        return @ptrCast(@alignCast(@as([*]u8, @ptrCast(t)) + @sizeOf(Turns)));
    }

    /// A block of 8-byte words, as `bytes` gives it back.
    fn make(place: u64, key: u64, comptime n: usize) *Turns {
        const words = std.heap.smp_allocator.alloc(u64, (@sizeOf(Turns) + @sizeOf(ArmOrder(n))) / 8) catch oom();
        const t: *Turns = @ptrCast(words.ptr);
        t.* = .{ .next = null, .place = place, .key = key, .n = n };
        // The program's first starts at the first arm, and each other one
        // at an arm the number made so far picks, scrambled, for a program
        // may start a task for each select it runs, and nothing else tells
        // their choices apart. A seeded run makes the same ones again.
        var h: u64 = orders_made.fetchAdd(1, .monotonic);
        h = (h ^ (h >> 33)) *% 0xff51afd7ed558ccd;
        h = (h ^ (h >> 33)) *% 0xc4ceb9fe1a85ec53;
        t.order(n).start((h ^ (h >> 33)) % n);
        return t;
    }

    fn free(t: *Turns) void {
        const words: [*]u64 = @ptrCast(t);
        const bits = @as(usize, t.n) * armBits(t.n);
        std.heap.smp_allocator.free(words[0 .. @sizeOf(Turns) / 8 + (bits + 63) / 64]);
    }
};

/// The bits an arm's index takes in the order of `n` arms: up to 16 arms
/// fit one word.
fn armBits(n: usize) usize {
    return if (n <= 16) 4 else 16;
}

/// The indexes of `n` arms, in the order they are tried.
fn ArmOrder(comptime n: usize) type {
    return struct {
        words: [(n * bits + 63) / 64]u64,

        const bits = armBits(n);
        const All = @Int(.unsigned, 64 * ((n * bits + 63) / 64));
        const Shift = std.math.Log2Int(All);

        fn at(o: *const @This(), i: usize) u32 {
            const all: All = @bitCast(o.words);
            return @intCast((all >> @as(Shift, @intCast(i * bits))) & ((1 << bits) - 1));
        }

        /// Arm `k`, at `i`, goes to the end; those behind it move up.
        fn toEnd(o: *@This(), i: usize, k: u32) void {
            const all: All = @bitCast(o.words);
            const from: Shift = @intCast(i * bits);
            const before = all & ((@as(All, 1) << from) - 1);
            const behind = (all >> from) >> bits;
            o.words = @bitCast(before | (behind << from) | (@as(All, k) << (n - 1) * bits));
        }

        /// The arms as written, from `first`, around.
        fn start(o: *@This(), first: usize) void {
            var all: All = 0;
            for (0..n) |i| all |= @as(All, (first + i) % n) << @as(Shift, @intCast(i * bits));
            o.words = @bitCast(all);
        }
    };
}

/// Which select this is, and on what: `place`, and the channel or the
/// task of each arm, so a function called for other channels in turn
/// keeps an order for each. Two that share a key share an order.
inline fn turnsKey(place: u64, arms: anytype) u64 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    var key = place;
    inline for (0..n) |k| {
        const on = if (comptime @TypeOf(arms[k]) == EndArm) @intFromPtr(arms[k].done) else arms[k].key();
        key = (key ^ on) *% 0x9e3779b97f4a7c15;
    }
    return key;
}

/// The running task's order for `key`, a select at `place`, moved to the
/// front of its list, or a new one, in place of the one of that select
/// used longest ago when it has `Turns.max`.
inline fn turnsOf(place: u64, key: u64, comptime n: usize) *Turns {
    const state = task();
    if (state.turns) |t| if (t.key == key and t.n == n) return t;
    return findTurns(state, place, key, n);
}

noinline fn findTurns(state: *rt.TaskState, place: u64, key: u64, comptime n: usize) *Turns {
    var link = &state.turns;
    var seen: usize = 0;
    var oldest = link;
    const found = while (link.*) |t| : (link = &t.next) {
        if (t.key == key and t.n == n) break t;
        if (t.place == place) {
            seen += 1;
            oldest = link;
        }
    } else null;
    if (found) |t| link.* = t.next;
    const t = found orelse new: {
        if (seen == Turns.max) {
            const old = oldest.*.?;
            oldest.* = old.next;
            old.free();
        }
        break :new Turns.make(place, key, n);
    };
    t.next = state.turns;
    state.turns = t;
    return t;
}

/// The task whose state this is has ended: free its orders.
pub noinline fn endTurns(state: *rt.TaskState) void {
    var at = state.turns;
    state.turns = null;
    while (at) |t| {
        at = t.next;
        t.free();
    }
}

fn dropAll(arms: anytype, err: anyerror) anyerror!u32 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    inline for (0..n) |k| arms[k].lost();
    return err;
}

/// Every arm but `winner` lost, and `winner` finishes: its index.
fn finishAll(arms: anytype, winner: u32) u32 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    inline for (0..n) |k| if (k != winner) arms[k].lost();
    inline for (0..n) |k| if (k == winner) arms[k].finish();
    return winner;
}

/// Lock each channel of `arms` once, in the order of their addresses, so
/// two selects never wait on each other's locks.
fn lockAll(arms: anytype) void {
    var keys = chanKeys(arms);
    // A select has few arms: put each in its place among those before it.
    for (1..keys.len) |i| {
        const k = keys[i];
        var at = i;
        while (at > 0 and keys[at - 1] > k) : (at -= 1) keys[at] = keys[at - 1];
        keys[at] = k;
    }
    var last: usize = 0;
    for (keys) |k| {
        if (k == last) continue;
        last = k;
        lockAt(arms, k);
    }
}

/// Let each channel of `arms` go, once, in any order.
fn unlockAll(arms: anytype) void {
    const keys = chanKeys(arms);
    inline for (0..keys.len) |k| if (comptime @hasField(@TypeOf(arms[k]), "chan")) {
        const again = for (keys[0..k]) |before| {
            if (before == keys[k]) break true;
        } else false;
        if (!again) arms[k].chan.lock.unlock();
    };
}

fn chanKeys(arms: anytype) [@typeInfo(@TypeOf(arms.*)).@"struct".field_types.len]usize {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    var keys: [n]usize = undefined;
    inline for (0..n) |k| keys[k] = arms[k].key();
    return keys;
}

fn lockAt(arms: anytype, key: usize) void {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    inline for (0..n) |k| if (comptime @hasField(@TypeOf(arms[k]), "chan")) if (arms[k].key() == key) {
        arms[k].chan.lock.lock();
        return;
    };
}

/// `task.select(name: arm, ...)`: wait until one of `arms_in`
/// completes, commit it alone, and give the value of `U`, the select's
/// union (`Select`), whose variant is the winner's: a receive's value,
/// or none once its channel is closed and empty; a send or a deadline
/// carries nothing. The values of the sending arms that lose are
/// dropped. `place` is the call's own, `rt.placeOf(@src())`.
pub fn selectValue(comptime U: type, place: u64, arms_in: anytype) anyerror!U {
    var arms = arms_in;
    const n = @typeInfo(@TypeOf(arms)).@"struct".field_types.len;
    const names = @typeInfo(U).@"union".field_names;
    const winner = try selectArms(place, &arms);
    inline for (0..n) |k| if (k == winner) {
        if (@hasDecl(@TypeOf(arms[k]), "Value")) return @unionInit(U, names[k], .{ .value = arms[k].got });
        return @unionInit(U, names[k], {});
    };
    unreachable;
}

/// `task.poll(name: arm, ...)`: commit whichever of `arms_in` can
/// complete now, by turns when several can, as a select does,
/// and give the value of `U` (`Select`) whose variant is that arm's; or
/// none, every arm lost, when none can. It never parks the task, so it
/// is no waiting point: a canceled task polls as any other.
pub fn pollValue(comptime U: type, place: u64, arms_in: anytype) rt.Opt(U) {
    var arms = arms_in;
    const n = @typeInfo(@TypeOf(arms)).@"struct".field_types.len;
    const names = @typeInfo(U).@"union".field_names;
    const winner = pollArms(place, &arms) orelse return rt.pack(rt.Opt(U), null);
    inline for (0..n) |k| if (k == winner) {
        if (@hasDecl(@TypeOf(arms[k]), "Value")) return rt.pack(rt.Opt(U), @unionInit(U, names[k], .{ .value = arms[k].got }));
        return rt.pack(rt.Opt(U), @unionInit(U, names[k], {}));
    };
    unreachable;
}

/// The index of the one of `arms` that completes now, as `selectArms`
/// finds it before it would wait, or null, every arm lost.
fn pollArms(place: u64, arms: anytype) ?u32 {
    const n = @typeInfo(@TypeOf(arms.*)).@"struct".field_types.len;
    lockAll(arms);
    if (armNow(place, arms)) |winner| return winner;
    unlockAll(arms);
    inline for (0..n) |k| arms[k].lost();
    return null;
}

/// `rig.placeOf(@src())`: which select or poll of the program this is.
pub fn placeOf(comptime src: std.lang.SourceLocation) u64 {
    return comptime at: {
        @setEvalBranchQuota(100_000);
        var h: std.hash.Fnv1a_64 = .init();
        h.update(src.module);
        h.update("\x00");
        h.update(src.file);
        h.update(std.mem.asBytes(&[_]u32{ src.line, src.column }));
        break :at h.final();
    };
}

/// The value `task.select(name: arm, ...)` gives: a tagged union whose
/// variants are the arms' names, in order, each carrying `value` of its
/// type in `types`, or nothing for `void`. One per list of names and
/// types, wherever it is written, as an enum of the program's is.
pub fn Select(comptime names: []const []const u8, comptime types: []const type) type {
    var values: [names.len]u32 = undefined;
    var fields: [names.len]type = undefined;
    for (&values, &fields, types, 0..) |*v, *f, T, i| {
        v.* = i;
        f.* = if (T == void) void else struct { value: T };
    }
    const Tag = @Enum(u32, .exhaustive, names, &values);
    const attrs: [names.len]std.lang.Type.Union.FieldAttributes = @splat(.{});
    return @Union(.auto, Tag, names, &fields, &attrs);
}

// -----------------------------------------------------------------------------
// Actors
// -----------------------------------------------------------------------------

/// `Actor(T)`: a value of type `T` that one task at a time changes, the
/// actor's own: `*Actor(x)` moves `x` into it, and its handles, counted
/// atomically (`rt.Shared`), go to any task. A method called through a
/// handle is a message (`actorCall`): it joins the actor's mailbox, and
/// the actor runs one at a time, each to its end, in the order they
/// came. A runner task drains the mailbox while it has messages, holding
/// a handle of its own, so the last handle, and the actor's `drop`, may
/// be the runner's, in its own task. A message lives in its caller's
/// frame, which waits for the answer, so the mailbox needs no bound; a
/// call made with `&` (`actorSpawn`) takes one of `capacity` slots while
/// it is in flight, and waits for a free one.
pub fn Actor(comptime T: type) type {
    return struct {
        value: T,
        lock: rt.sched.SpinLock = .{},
        first: ?*Message = null,
        last: ?*Message = null,
        /// `busy` while the actor runs a method: a runner task drains the
        /// mailbox, or a caller runs one inline (`claim`); `mail` once a
        /// message is sent to a busy actor. While it is 0 the mailbox is
        /// empty, so claiming the actor, and giving it back when no
        /// message came meanwhile, are one atomic step each.
        state: std.atomic.Value(u8) = .init(0),
        /// Calls made with `&` in flight, against `capacity`.
        pending: std.atomic.Value(u32) = .init(0),
        capacity: u32 = default_mailbox,
        /// The method running in the actor while the fiber running it
        /// blocks, for a deadlock's walk (`rt.sched.Held`).
        held_by: std.atomic.Value(?*rt.sched.Held) = .init(null),
        /// The message the runner runs, which a panic in it answers as
        /// panicked (`kill`); only the runner's fiber touches it.
        running: ?*Message = null,
        /// The method a panic ended the actor in, once it has died.
        died_in: ?*const rt.sched.Label = null,
        /// A supervised actor's: the function that makes its value
        /// (`actorSupervised`), how many restarts it allows within `per`
        /// nanoseconds (all when `restarts` is negative; within any time
        /// when `per` is 0), and those counted in the window that began
        /// at `window_start`.
        make: ?*rt.Shared(rt.Closure(&.{}, T)) = null,
        restarts: Int = -1,
        per: Int = 0,
        restarted: Int = 0,
        window_start: i96 = 0,
        /// The value a panic ended, which the function makes again before
        /// the next method runs (`remake`), and whether it is making it.
        stale: bool = false,
        remaking: bool = false,
        /// While a supervised actor's runner stops the tasks its method
        /// started: their record, under the actor's lock (`kill`).
        stopping: ?*Isolate = null,
        /// The calls made with `&` waiting for a slot (`takeSlot`), under
        /// `lock`, and how many are about to wait or wait.
        slot_waiting: std.atomic.Value(u32) = .init(0),
        slot_waiters: rt.sched.Waiters = .{},

        const Self = @This();

        /// Method `name` as a deadlock names it.
        fn label(comptime name: []const u8) *const rt.sched.Label {
            return &struct {
                const l: rt.sched.Label = .{ .actor = actorName(T), .method = name };
            }.l;
        }

        /// A free slot in its mailbox, as a deadlock names a wait for one
        /// (`actorSpawn`).
        const slot_label: rt.sched.Label = .{ .actor = actorName(T), .method = "", .slot = true };

        /// Whether a call made with `&` could take a slot now: what a
        /// wait for one waits on, for a deadlock's walk.
        fn slotFree(p: *const anyopaque) bool {
            const self: *const Self = @ptrCast(@alignCast(p));
            return self.pending.load(.seq_cst) < self.capacity;
        }
        /// Marks the type for `rt.Shared`'s atomic counts.
        pub const __rig_actor = {};
        /// Its arguments, for `typeName`.
        pub const __rig_args = .{T};

        pub fn __rig_print(_: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("<actor>");
        }

        /// A dead actor's value is abandoned, not dropped: a panic may
        /// have left it half-changed (`kill`).
        pub fn __rig_drop(self: *Self) void {
            if (self.make) |m| m.dropStrong();
            if (self.state.load(.acquire) & dead != 0 or self.stale) return;
            dropElement(T, &self.value);
        }

        /// A panic in method `in`, on the fiber running it, ends the
        /// actor: its value is abandoned, the call the runner runs is
        /// answered as panicked, and the calls queued, as made to an actor
        /// that died; so is every later call (`send`).
        ///
        /// A supervised actor starts again instead, while its restarts
        /// allow: the call it ran then panics in its caller, the calls
        /// queued stay, and the value is made again before the next
        /// method runs. A panic in making it ends the actor for good.
        ///
        /// Gives the call the runner ran, which `dieRunner` answers once
        /// the tasks its method started, listed under `stops`, have ended,
        /// since they may view its frames or its caller's. `stops` is null
        /// on a fiber that ran the method inline, as a supervised actor's
        /// never is (`claim`). Until then a supervised
        /// actor stays busy, and a call from one of those tasks fails as
        /// one to a dead actor, since waiting for it would never end.
        fn kill(self: *Self, in: *const rt.sched.Label, stops: ?*Isolate) ?*Message {
            self.lock.lock();
            if (self.state.load(.acquire) & dead != 0) {
                self.lock.unlock();
                return null;
            }
            const running = self.running;
            self.running = null;
            if (self.make != null and !self.remaking and self.mayRestart()) {
                rt.abandonValue(T, &self.value);
                self.stale = true;
                self.died_in = in;
                // A supervised actor's method runs on its runner (`claim`).
                const iso = stops.?;
                self.stopping = iso;
                var refused = self.withdrawFrom(iso);
                self.lock.unlock();
                while (refused) |m| {
                    refused = m.next;
                    self.answer(m, Message.died);
                }
                return running;
            }
            self.died_in = in;
            _ = self.state.fetchOr(dead, .acq_rel);
            var queued = self.first;
            self.first = null;
            self.last = null;
            self.lock.unlock();
            while (queued) |m| {
                queued = m.next;
                m.started = true;
                self.answer(m, Message.died);
            }
            rt.abandonValue(T, &self.value);
            return running;
        }

        /// A supervised actor may run again, with the lock held, which
        /// this gives up: the calls queued go to a runner of their own,
        /// or the actor is idle.
        fn reopen(self: *Self) void {
            self.stopping = null;
            const more = self.first != null;
            if (!more) self.state.store(0, .release);
            self.lock.unlock();
            if (more) {
                const box: *rt.Shared(Self) = @fieldParentPtr("value", self);
                rt.sched.spawnDetached(runner, .{box.cloneStrong()});
            }
        }

        /// Take out of the mailbox, with the lock held, the calls made by
        /// tasks under `iso`, marked started and linked through `next`.
        fn withdrawFrom(self: *Self, iso: *const Isolate) ?*Message {
            var out: ?*Message = null;
            var prev: ?*Message = null;
            var at = self.first;
            while (at) |x| {
                const next = x.next;
                if (iso.holds(x.from)) {
                    if (prev) |p| p.next = next else self.first = next;
                    if (self.last == x) self.last = prev;
                    x.started = true;
                    x.next = out;
                    out = x;
                } else prev = x;
                at = next;
            }
            return out;
        }

        /// Answer `m` as `outcome`, which wakes its caller, and give back
        /// the mailbox slot of a call made with `&`: where the actor is
        /// done with it, on the runner or at its death, so a panic in its
        /// caller's task leaves no slot taken.
        inline fn answer(self: *Self, m: *Message, comptime outcome: u8) void {
            const slotted = m.slotted;
            if (outcome != Message.done) m.outcome = outcome;
            m.answer.finish();
            if (slotted) self.freeSlot();
        }

        /// A call made with `&` is done with its slot of the mailbox,
        /// which wakes a call waiting for one (`takeSlot`).
        fn freeSlot(self: *Self) void {
            _ = self.pending.fetchSub(1, .seq_cst);
            if (self.slot_waiting.load(.seq_cst) == 0) return;
            self.lock.lock();
            defer self.lock.unlock();
            _ = self.slot_waiters.wakeOne();
        }

        /// Take a slot of the mailbox for a call made with `&`, sleeping
        /// until one is free. The fiber blocks on the actor meanwhile, as
        /// a call to it does: a slot frees only once the actor answers a
        /// call made with `&`, so a wait the actor's own method makes, or
        /// one through calls that come back to the waiter, is a deadlock
        /// (`rt.sched.block`). A waiter counts itself in `slot_waiting`
        /// before it looks at `pending` again, and `freeSlot` lowers
        /// `pending` before it looks at the count, so one of the two sees
        /// the other.
        fn takeSlot(self: *Self) void {
            const wait: rt.sched.Blocked = .{ .call = .{ .label = &slot_label, .held_by = &self.held_by, .msg = self, .answered = slotFree } };
            var blocked = false;
            defer if (blocked) rt.sched.unblock();
            while (true) {
                const n = self.pending.load(.seq_cst);
                if (n < self.capacity) {
                    if (self.pending.cmpxchgWeak(n, n + 1, .seq_cst, .seq_cst) == null) return;
                    continue;
                }
                if (!blocked) {
                    blocked = true;
                    rt.sched.block(&wait);
                }
                self.lock.lock();
                _ = self.slot_waiting.fetchAdd(1, .seq_cst);
                if (self.pending.load(.seq_cst) >= self.capacity) _ = rt.sched.sleepOn(&self.slot_waiters, &self.lock, null, false);
                _ = self.slot_waiting.fetchSub(1, .seq_cst);
                self.lock.unlock();
            }
        }

        /// Whether a supervised actor may start again: one more restart
        /// within its limit, which counts it. Under the actor's lock.
        fn mayRestart(self: *Self) bool {
            if (self.restarts < 0) return true;
            if (self.per > 0) {
                const now = rt.sched.nowNs();
                if (self.restarted == 0 or now - self.window_start > self.per) {
                    self.window_start = now;
                    self.restarted = 0;
                }
            }
            if (self.restarted >= self.restarts) return false;
            self.restarted += 1;
            return true;
        }

        /// Make the value again, on the fiber about to run a method
        /// (`held`), as `supervised`: a panic here ends the actor for good.
        fn remake(self: *Self, held: *rt.sched.Held) void {
            const doing = held.doing;
            held.doing = label("supervised");
            self.remaking = true;
            self.value = self.make.?.value.invoke(.{});
            self.remaking = false;
            self.stale = false;
            held.doing = doing;
        }

        /// The actor that `h`, a fiber's hold on an actor, names.
        fn heldBy(h: *rt.sched.Held) *Self {
            return @alignCast(@fieldParentPtr("held_by", h.held_by));
        }

        /// A panic on a fiber that runs a method inline: the actor dies,
        /// its slot of the mailbox comes free, and the panic goes on to
        /// the fiber's own boundary, which finds the task's own `Control`
        /// (`TaskState.own`).
        fn dieInline(comptime slotted: bool) fn (*rt.sched.Held) void {
            return struct {
                fn die(h: *rt.sched.Held) void {
                    const self = heldBy(h);
                    if (self.kill(h.doing, null)) |m| self.answer(m, Message.panicked);
                    if (slotted) self.freeSlot();
                }
            }.die;
        }

        /// A panic in the runner: the actor dies, the tasks its method
        /// started are canceled and waited for, its caller is answered,
        /// the runner's handle goes, and the panic stops here
        /// (`TaskState.runner`).
        fn dieRunner(h: *rt.sched.Held) void {
            const self = heldBy(h);
            const t = task();
            const stops = t.isolate.?;
            const running = self.kill(h.doing, stops);
            t.unwinding = true;
            stops.stop(true);
            t.unwinding = false;
            stops.giveBack();
            self.lock.lock();
            if (self.stopping != null) self.reopen() else self.lock.unlock();
            if (running) |m| self.answer(m, Message.panicked);
            const box: *rt.Shared(Self) = @fieldParentPtr("value", self);
            box.dropStrong();
        }

        /// A call of method `name` found the actor dead.
        fn calledDead(self: *Self, comptime name: []const u8) noreturn {
            @branchHint(.cold);
            var buf: [256]u8 = undefined;
            const in = self.died_in.?;
            const text = std.fmt.bufPrint(&buf, "{s}.{s}: the actor died from a panic in {s}.{s}", .{ actorName(T), name, in.actor, in.method }) catch "an actor that died from a panic was called";
            @panic(text);
        }

        /// What method `name` of `T` gives: nothing, for one that never
        /// returns (`noreturn`, a `sub`'s), whose call the caller waits
        /// for like any other's.
        fn Result(comptime name: []const u8) type {
            const R = @typeInfo(@TypeOf(@field(T, name))).@"fn".return_type.?;
            return if (R == noreturn) void else R;
        }

        /// Run method `name` on the value with `args`: through its
        /// address, or on a copy for a method that takes the value. A
        /// method Rig emits `inline` is inlined here, so every function
        /// that calls `invoke` lies in the program's section (`callAs`,
        /// `actorCall`, the mailbox's `Call.run`, `actorSpawn`'s `Run`),
        /// where a signal stops the method as it stops the program's
        /// own code.
        fn invoke(self: *Self, comptime name: []const u8, args: anytype) Result(name) {
            const method = @field(T, name);
            const SelfParam = @typeInfo(@TypeOf(method)).@"fn".param_types[0].?;
            const at = if (@typeInfo(SelfParam) == .pointer) &self.value else self.value;
            return @call(.auto, method, .{at} ++ args);
        }

        /// Call method `name` through handle `box` and wait for its
        /// answer. A method that can fail and has not started when the
        /// caller is canceled, or its deadline passes, is withdrawn, and
        /// the call fails with `task.Error.canceled` or `.timeout`; one
        /// that started runs to its end, and the caller waits for it.
        ///
        /// An idle actor's method runs inline, unless the actor is
        /// supervised (`claim`), on the caller's stack, as the actor,
        /// with no message and no switch: under no cancel or
        /// deadline, as its runner runs one, so a canceled caller cannot
        /// stop it partway. What arrived meanwhile goes to a runner after
        /// it (`release`), when the caller's stack has the room the method
        /// is promised on its own task: `depth`, the method's proven depth,
        /// or 0 for none (`roomInline`).
        pub inline fn call(box: *rt.Shared(Self), comptime name: []const u8, args: anytype, comptime depth: u64) Result(name) {
            return callAs(box, name, args, false, depth);
        }

        /// `call`, for a call made with `&` (`slotted`) that holds a slot
        /// of the mailbox, which it gives back once it is answered, run
        /// inline, withdrawn, or refused by a dead actor.
        fn callAs(box: *rt.Shared(Self), comptime name: []const u8, args: anytype, comptime slotted: bool, comptime depth: u64) linksection(rt.preempt_section) Result(name) {
            const R = Result(name);
            const self = &box.value;
            const fallible = @typeInfo(R) == .error_union;
            if (comptime fallible) if (canceledHere() or pastDeadline()) {
                if (slotted) self.freeSlot();
                return if (canceledHere()) canceled_error else timeout_error;
            };
            const f = rt.sched.current();
            const t = if (f) |x| &x.state else task();
            if (f != null and self.claim(t, depth)) {
                var held: rt.sched.Held = .{ .held_by = &self.held_by, .doing = label(name), .die = dieInline(slotted), .next = f.?.held };
                f.?.held = &held;
                defer {
                    f.?.held = held.next;
                    self.release(box);
                    if (slotted) self.freeSlot();
                }
                return self.runInline(t, name, args);
            }
            const Call = struct {
                msg: Message,
                actor: *Self,
                args: @TypeOf(args),
                result: R = undefined,

                fn run(m: *Message) linksection(rt.preempt_section) void {
                    const c: *@This() = @fieldParentPtr("msg", m);
                    c.result = c.actor.invoke(name, c.args);
                }
            };
            var c: Call = .{ .msg = .{ .run = Call.run, .label = label(name), .slotted = slotted, .from = t.isolate }, .actor = self, .args = args };
            if (!self.send(box, &c.msg)) {
                if (slotted) self.freeSlot();
                self.calledDead(name);
            }
            const b: rt.sched.Blocked = .{ .call = .{ .label = label(name), .held_by = &self.held_by, .msg = &c.msg, .answered = Message.answered } };
            rt.sched.block(&b);
            const done = c.msg.waitAnswer(self, fallible);
            rt.sched.unblock();
            switch (c.msg.outcome) {
                Message.panicked => rt.passPanicFrom("an actor's method this task called panicked"),
                Message.died => self.calledDead(name),
                else => {},
            }
            if (!done) {
                if (slotted) self.freeSlot();
                if (comptime fallible) return if (canceledHere()) canceled_error else timeout_error;
                unreachable;
            }
            return c.result;
        }

        /// Put `m` in the mailbox, and start a runner when none drains it;
        /// false, with nothing sent, once the actor has died. In a
        /// program built to be preempted, one call never inlined into the
        /// caller's code, which takes the actor's lock uncounted.
        const send = if (rt.preempt) sendApart else sendIn;

        noinline fn sendApart(self: *Self, box: *rt.Shared(Self), m: *Message) bool {
            return self.sendIn(box, m);
        }

        fn sendIn(self: *Self, box: *rt.Shared(Self), m: *Message) bool {
            self.lock.lockApart();
            const stopping = if (self.stopping) |iso| iso.holds(m.from) else false;
            if (stopping or self.state.load(.acquire) & dead != 0) {
                self.lock.unlockApart();
                return false;
            }
            if (self.last) |l| l.next = m else self.first = m;
            self.last = m;
            const start = self.state.fetchOr(busy | mail, .acq_rel) == 0;
            self.lock.unlockApart();
            if (start) rt.sched.spawnDetached(runner, .{box.cloneStrong()});
            return true;
        }

        /// The runner's next call, taken out of the mailbox and marked
        /// started; null, with the actor idle, once it is empty. Called as
        /// `send` is.
        const take = if (rt.preempt) takeApart else takeIn;

        noinline fn takeApart(self: *Self) ?*Message {
            return self.takeIn();
        }

        fn takeIn(self: *Self) ?*Message {
            self.lock.lockApart();
            defer self.lock.unlockApart();
            const m = self.first orelse {
                self.state.store(0, .release);
                return null;
            };
            self.first = m.next;
            if (self.first == null) self.last = null;
            m.started = true;
            return m;
        }

        /// Take the actor for a call run inline: when it is idle, which
        /// means its mailbox is empty, and the caller's stack has the room
        /// the method needs (`roomInline`).
        ///
        /// A supervised actor's method runs on its own task, never inline:
        /// the runner lists the tasks a method starts apart from its
        /// caller's, so after a panic the value is made again only once
        /// they have ended (`kill`). Inline they would be the caller's,
        /// which waits for them only once the actor is open again, and a
        /// call from another task could make the new value in the place
        /// they still view.
        ///
        /// A caller that finds it running inline with no mail spins a
        /// little first (`claim_spins`), as a mutex does, since a short
        /// method is soon done and sleeping costs more than the wait.
        fn claim(self: *Self, t: *rt.TaskState, comptime depth: u64) bool {
            if (self.make != null or !roomInline(t, depth)) return false;
            if (self.state.cmpxchgStrong(0, busy, .acquire, .monotonic) == null) return true;
            return claimSpinning(&self.state);
        }

        /// A call run inline is done: messages sent meanwhile go to a
        /// runner, and otherwise the actor is idle again.
        fn release(self: *Self, box: *rt.Shared(Self)) void {
            if (self.state.cmpxchgStrong(busy, 0, .release, .monotonic) == null) return;
            rt.sched.spawnDetached(runner, .{box.cloneStrong()});
        }

        /// Run method `name` inline as the actor: under no cancel or
        /// deadline, as its runner runs one, so a canceled caller cannot
        /// stop it partway.
        fn runInline(self: *Self, t: *rt.TaskState, comptime name: []const u8, args: anytype) Result(name) {
            const control, const deadline = .{ t.control, t.deadline };
            t.control, t.deadline = .{ null, null };
            defer t.control, t.deadline = .{ control, deadline };
            return self.invoke(name, args);
        }

        /// Take `m` out of the mailbox, unless it has started.
        fn withdraw(self: *Self, m: *Message) bool {
            self.lock.lock();
            defer self.lock.unlock();
            if (m.started) return false;
            var prev: ?*Message = null;
            var at = self.first;
            while (at) |x| : ({
                prev = x;
                at = x.next;
            }) if (x == m) {
                if (prev) |p| p.next = x.next else self.first = x.next;
                if (self.last == x) self.last = prev;
                return true;
            };
            return false;
        }

        /// The runner: each message in turn, until the mailbox is empty;
        /// then its handle goes, which may be the last. A panic in a
        /// method stops here (`dieRunner`): the actor dies, and the
        /// runner ends where it stands. A task a method starts ends
        /// before the method does: no value that could hold one leaves
        /// it, so `stops` is empty between messages.
        fn runner(box: *rt.Shared(Self)) void {
            const self = &box.value;
            const f = rt.sched.current().?;
            var held: rt.sched.Held = .{ .held_by = &self.held_by, .doing = undefined, .die = dieRunner, .next = f.held };
            var stops: Isolate = .{ .fiber = f, .at = f.inline_top, .outer = null, .id = 0, .runner = true };
            f.held = &held;
            f.state.runner = true;
            f.state.isolate = &stops;
            defer {
                f.held = held.next;
                f.state.runner = false;
                f.state.isolate = null;
                std.debug.assert(stops.first == null);
            }
            while (self.take()) |m| {
                held.doing = m.label;
                // Running before the value is made again, so a panic in
                // making it answers `m` (`kill`).
                self.running = m;
                if (self.stale) self.remake(&held);
                m.run(m);
                self.running = null;
                self.answer(m, Message.done);
            }
            box.dropStrong();
        }
    };
}

/// How many calls made with `&` an actor holds in flight at once.
const default_mailbox = 64;

/// What a deadlock calls an actor of `T`: its name in Rig, without the
/// module or the type's arguments.
fn actorName(comptime T: type) []const u8 {
    if (@hasDecl(T, decl(.name))) {
        const first = T.__rig_name.name[0];
        if (@TypeOf(first) == []const u8 or @typeInfo(@TypeOf(first)) == .pointer) return first;
    }
    return @typeName(T);
}

/// `Actor.claim` after its first try failed: spin while the actor runs
/// inline with no mail, up to `claim_spins` times, then give up.
noinline fn claimSpinning(state: *std.atomic.Value(u8)) bool {
    if (rt.sched.deterministic.*) return false;
    for (0..claim_spins) |_| {
        for (0..32) |_| std.atomic.spinLoopHint();
        const seen = state.load(.monotonic);
        if (seen != 0 and seen != busy) return false;
        if (seen == 0 and state.cmpxchgStrong(0, busy, .acquire, .monotonic) == null) return true;
    }
    return false;
}

/// How many times a caller spins on a busy actor before it sends a
/// message (`Actor.claim`): a few short spins, as Go's mutex makes.
const claim_spins = 4;

/// The bits of `Actor.state`.
const busy: u8 = 1;
const mail: u8 = 2;
/// Set for good once a panic ends the actor (`Actor.kill`).
const dead: u8 = 4;

/// A panic on the running fiber: every actor it runs a method of dies,
/// since each of those methods stops partway (`rt.sched.Held`). Whether
/// the fiber is an actor's runner, where the panic stops.
pub fn actorsDie() bool {
    if (!rt.scheduled) return false;
    const f = rt.sched.current() orelse return false;
    const stop = panicStops();
    const iso = f.state.isolate;
    const kept = if (iso != null and iso.?.here(f)) iso.?.held else null;
    var at = f.held;
    f.held = kept;
    while (at != kept) : (at = at.?.next) at.?.die(at.?);
    return stop;
}

/// Whether a panic on the running fiber stops at an actor's runner the
/// fiber is, before any actor dies (`actorsDie`): not when a
/// `task.isolate` inside the runner's method is nearer. A runner marks
/// its task once as it starts, so a call made inline pays nothing for
/// this.
pub fn panicStops() bool {
    if (!rt.scheduled) return false;
    const f = rt.sched.current() orelse return false;
    if (!f.state.runner) return false;
    const iso = f.state.isolate orelse return true;
    return iso.runner or !iso.here(f);
}

/// A panic on a fiber that runs tasks inline (`rt.sched.runHere`) ends
/// them one level at a time, from the innermost out, in this one frame,
/// so a deep chain takes no stack per level: each level that does not
/// stop the panic ends as a task that panicked on a fiber of its own
/// (`panicked`): the actors it holds since it began die, its isolate's
/// tasks are stopped, its `Control` finishes, its record is marked
/// `panicked` and ended, and its waiter's state comes back, which passes
/// the panic on. It stops at a level whose task began the nearest
/// isolate (`Isolate.here`), where `rt.stopPanic` goes on as ever, as it
/// does once no level is left. A waiter with no boundary ends the
/// program, as its wait would have.
pub fn endInlineLevels() void {
    if (!rt.scheduled) return;
    const f = rt.sched.current() orelse return;
    while (f.inline_top) |in| {
        const state = &f.state;
        const iso = if (state.unwinding) null else state.isolate;
        if (iso) |x| if (x.here(f)) return;
        var at = f.held;
        while (at != in.held) : (at = at.?.next) at.?.die(at.?);
        f.held = in.held;
        if (iso) |x| {
            x.panicked.store(true, .seq_cst);
            rt.isolatePanicked(x.id);
            x.stop(false);
        }
        rt.resetTo(null);
        if (state.own) |c| c.finish();
        rt.sched.endInlinePanicked(f, in);
        if (rt.panicEnds()) rt.passPanic();
    }
}

/// Whether the running task's stack has room for an actor's method run
/// inline (`Actor.claim`): at least the room the method is promised on
/// the actor's own task. That is `depth`, the most stack the compiler
/// proves the method takes with all it calls, when it proves one; else
/// the 64 MiB every task is promised, `rt.task_stack_promise`, which a
/// task, or `main`, whose stack is mapped as a task's, has left while it
/// has used no more than `rt.task_stack_extra`. Each adds `inline_slack`
/// for the frames between here and the method. So a method that keeps
/// within its promise never overflows inline; one with no proven bound
/// that needs more than 64 MiB may overflow inline (a clean stack
/// overflow) where its own task, whose stack gives it up to 1 MiB more,
/// would run it. Otherwise the caller sends a message, which the actor's own task runs
/// on a stack of its own. A stack the runtime did not map, or one it
/// cannot place the frame in, has none.
fn roomInline(t: *rt.TaskState, comptime depth: u64) bool {
    const need: usize = (if (depth > 0) @as(usize, @intCast(depth)) else rt.task_stack_promise) + inline_slack;
    const g = t.stack_guard;
    const at = @frameAddress();
    if (g.hi == 0 or at < g.hi or at - g.hi > g.len()) return false;
    return at - g.hi >= need;
}

/// The frames from `Actor.claim` to the method's own (`runInline`,
/// `invoke`), which a method run inline has below it and its own task's
/// runner has too, at most.
const inline_slack: usize = 16 << 10;

/// A call of an actor's method, in its caller's frame: the actor runs
/// it (`run`) and answers (`answer`), which wakes the caller, as a task's
/// end wakes its waiter, so the caller returns, and its frame goes, only
/// after the runner is done with it.
const Message = struct {
    next: ?*Message = null,
    run: *const fn (*Message) void,
    /// The method called, as a deadlock names it.
    label: *const rt.sched.Label,
    answer: rt.sched.Done = .{},
    /// Taken by a runner, under the actor's lock: no longer withdrawn.
    started: bool = false,
    /// A call made with `&`, whose slot of the mailbox its answer gives
    /// back (`Actor.answer`).
    slotted: bool = false,
    /// The nearest isolate of the task that called (`Actor.withdrawFrom`).
    from: ?*Isolate = null,
    /// How it was answered: `done`, or, when the actor died, `panicked`
    /// for the call it ran then and `died` for one queued (`Actor.kill`).
    outcome: u8 = done,

    const done = 0;
    const panicked = 1;
    const died = 2;

    /// Whether the message at `p` has been answered, for a deadlock's
    /// walk (`rt.sched.Blocked`).
    fn answered(p: *const anyopaque) bool {
        const m: *const Message = @ptrCast(@alignCast(p));
        return m.answer.over();
    }

    /// Wait for the answer; with `stoppable`, a cancel or the deadline
    /// withdraws a message that has not started, when this gives false.
    fn waitAnswer(m: *Message, owner: anytype, stoppable: bool) bool {
        const stopped = stoppable and !m.answer.wait(cancelFlag(), task().deadline);
        // A message that started runs to its end, and the caller waits.
        if (stopped and owner.withdraw(m)) return false;
        return m.answer.wait(null, null);
    }
};

/// `*Actor(x)` and `*Actor(x, mailbox: n)`: the actor, behind its first
/// handle.
pub fn actor(value: anytype, capacity: Int) *rt.Shared(Actor(@TypeOf(value))) {
    const box = rt.shared(Actor(@TypeOf(value)){ .value = value, .capacity = @intCast(rt.unsigned(@max(capacity, 1))) });
    return box;
}

/// `*Actor.supervised(make, mailbox: n, restarts: r, per: ns)`: an actor
/// whose value `make`, an owned closure it keeps, makes now and again
/// each time a panic ends it, at most `restarts` times within `per`
/// nanoseconds (`Actor.kill`).
pub fn actorSupervised(make: anytype, capacity: Int, restarts: Int, per: Int) *rt.Shared(Actor(@TypeOf(make.value).__rig_fn[1])) {
    const T = @TypeOf(make.value).__rig_fn[1];
    const value = make.value.invoke(.{});
    return rt.shared(Actor(T){ .value = value, .capacity = @intCast(rt.unsigned(@max(capacity, 1))), .make = make, .restarts = restarts, .per = per });
}

/// The `Shared(Actor(T))` a handle reaches: the handle, or a view of one.
fn boxOf(handle: anytype) BoxOf(@TypeOf(handle)) {
    return if (@typeInfo(@typeInfo(@TypeOf(handle)).pointer.child) == .pointer) handle.* else handle;
}

fn BoxOf(comptime H: type) type {
    const Child = @typeInfo(H).pointer.child;
    return if (@typeInfo(Child) == .pointer) Child else H;
}

/// `c.m(args)` through an actor handle (`Actor.call`).
pub fn actorCall(handle: anytype, comptime name: []const u8, args: anytype, comptime depth: u64) linksection(rt.preempt_section) ActorResult(@TypeOf(handle), name) {
    const box = boxOf(handle);
    return @TypeOf(box.value).call(box, name, args, depth);
}

/// What method `name` gives through a handle of type `H`.
fn ActorResult(comptime H: type, comptime name: []const u8) type {
    const Box = @typeInfo(BoxOf(H)).pointer.child;
    const A = @FieldType(Box, "value");
    return A.Result(name);
}

/// `c.m(args)&`: the call as a task, which holds a handle of its own and
/// one of the actor's `&` slots until it is answered, waiting for a free
/// one first. `depth` is the method's proven depth, or 0 (`actorCall`).
pub fn actorSpawn(handle: anytype, comptime name: []const u8, args: anytype, comptime depth: u64) Task(ActorResult(@TypeOf(handle), name)) {
    const R = ActorResult(@TypeOf(handle), name);
    const box = boxOf(handle);
    const self = &box.value;
    const A = @TypeOf(self.*);
    self.takeSlot();
    const Run = struct {
        fn run(b: @TypeOf(box), a: @TypeOf(args)) linksection(rt.preempt_section) R {
            defer b.dropStrong();
            return A.callAs(b, name, a, true, depth);
        }

        /// `run` of a method that may fail with fields: it is given the
        /// task's slot, last.
        fn runInto(b: @TypeOf(box), a: @TypeOf(args), slot: rt.ErrSlot) linksection(rt.preempt_section) R {
            defer b.dropStrong();
            return A.callAs(b, name, a ++ .{slot}, true, depth);
        }
    };
    if (comptime takesSlot(@TypeOf(@field(@TypeOf(self.value), name)))) return Task(R).spawn(Run.runInto, .{ box.cloneStrong(), args });
    return Task(R).spawn(Run.run, .{ box.cloneStrong(), args });
}

/// `std.task`'s `Error`, as the emitted code names its errors: what a
/// waiting point of any `std` module may fail with (`expectShim`).
pub const Stop = error{ @"std.task.Error.canceled", @"std.task.Error.timeout", @"std.task.Error.panicked" };

/// `task.Error.canceled`, the error a canceled task's waiting points fail
/// with.
const canceled_error = error.@"std.task.Error.canceled";

/// Whether the running task is canceled. `main` never is. Sequentially
/// consistent: a waiting point begins its wait and then looks here, and
/// a canceler sets the flag and then looks at the wait
/// (`Control.cancel`), so at least one of the two sees the other.
fn canceledHere() bool {
    const state = task();
    const control = state.control orelse return false;
    if (control.canceled.load(.seq_cst)) return true;
    // A cancel of a task the fiber runs this one inline for comes as the
    // fiber's bit (`rt.sched.passCancelDown`). The state of a control that
    // names a fiber is a fiber's; a blocking pool thread's names none.
    if (!rt.scheduled or control.fiber == null) return false;
    const f: *rt.sched.Fiber = @fieldParentPtr("state", state);
    if (rt.sanitize) std.debug.assert(rt.sched.current() == f);
    if (!f.cancel_below.load(.seq_cst)) return false;
    rt.sched.passCancelDown(f);
    return control.canceled.load(.seq_cst);
}

/// The flag a cancel of the running task sets, for a wait a cancel may
/// end (`rt.sched.Done.wait`); none when nothing can cancel it.
fn cancelFlag() ?*const std.atomic.Value(bool) {
    const control = task().control orelse return null;
    return &control.canceled;
}

/// Where a blocking system call that a signal interrupted (EINTR) asks
/// whether to try again: it fails when the running task is canceled, by
/// its owner or, for `main`, by an interrupt (`rt.cancelOnInterrupt`),
/// or its deadline has passed, and otherwise returns so the call retries.
/// On the blocking pool's thread, a call is canceled once its waiter has
/// stopped waiting for it (`rt.sched.Waker`). Every retry loop of a
/// blocking call in the runtime and std asks here.
pub fn checkStop() Stop!void {
    if (rt.preempt) rt.sched.atWaitingPoint();
    if (canceledHere()) return canceled_error;
    if (pastDeadline()) return timeout_error;
}

/// `task.set_worker_count(n)`: run tasks on `n` workers (1 to 64), in place of
/// one per core or `RIG_WORKERS`; whether it took effect: before the
/// program's first task starts the workers, or after, to raise their
/// number, and in a program that makes tasks.
pub fn setWorkers(n: Int) bool {
    if (!rt.scheduled or n < 1) return false;
    return rt.sched.askWorkers(@intCast(n));
}

/// `task.worker_count()`: how many workers tasks run on, before the first
/// task starts them or after; one in a program that makes none.
pub fn workerCount() Int {
    if (!rt.scheduled) return 1;
    return @intCast(rt.sched.workerTotal());
}

/// `task.check()`: a waiting point that waits for nothing. It fails
/// when the running task is canceled or its deadline has passed, and
/// otherwise lets other tasks run (`rt.sched.yield`); a task alone on
/// its worker runs again at once, waking no other. In a program that
/// makes none, it only checks the deadline.
pub fn check() Stop!void {
    if (rt.sched.deterministic.*) rt.sched.computed();
    if (canceledHere()) return canceled_error;
    if (pastDeadline()) return timeout_error;
    if (rt.scheduled) rt.sched.yield();
}

/// `time.sleep(ns)`: a waiting point that waits `ns` nanoseconds: the
/// fiber sleeps until its timer, or a cancel, wakes it. When the task's
/// deadline comes first, it sleeps until then and fails with
/// `task.Error.timeout`. A program that makes no tasks sleeps on its
/// thread, where only an interrupt's cancel of `main` can come
/// (`sleepHere`).
pub fn sleep(ns: i64) Stop!void {
    if (ns <= 0) return;
    const until = nowNs() + ns;
    const deadline = task().deadline;
    // Deterministic and with no tasks, the clock jumps.
    if (!rt.scheduled and rt.sched.deterministic.*) {
        if (deadline) |d| if (d < until) {
            rt.sched.advanceTo(d);
            return timeout_error;
        };
        return rt.sched.advanceTo(until);
    }
    if (!rt.scheduled) {
        const d = deadline orelse return sleepHere(ns);
        if (d >= until) return sleepHere(ns);
        const left = d - nowNs();
        if (left > 0) try sleepHere(@intCast(left));
        return timeout_error;
    }
    const wake_at = earlier(until, deadline);
    while (true) {
        if (canceledHere()) return canceled_error;
        const now = nowNs();
        if (now >= until) return;
        if (deadline) |d| if (now >= d) return timeout_error;
        const e = rt.sched.beginWait(true);
        if (canceledHere()) return canceled_error;
        rt.sched.commitWait(e, wake_at);
    }
}

/// Sleep `ns` nanoseconds on this thread, outside the scheduler. An
/// interrupt that cancels `main` ends the sleep (its handler leaves
/// system calls to fail with EINTR, `rt.cancelOnInterrupt`), and the
/// sleep fails with `task.Error.canceled` (`checkStop`); Zig's own sleep
/// would go back to sleeping. While `print` has bytes left that a full
/// stdout did not take at once (`rt.flushBeforePoll`), the sleep waits
/// in `poll` for stdout's room as well, writing more as it comes, to the
/// millisecond; once none are left, it sleeps out the rest.
fn sleepHere(ns: i64) Stop!void {
    const posix = std.posix;
    if (canceledHere()) return canceled_error;
    const until = nowNs() + ns;
    while (rt.flushBeforePoll()) {
        const wait = until - nowNs();
        if (wait <= 0) return;
        var fds = [1]posix.pollfd{.{ .fd = 1, .events = posix.POLL.OUT, .revents = 0 }};
        const ms: i32 = @intCast(@min(@divTrunc(wait + std.time.ns_per_ms - 1, std.time.ns_per_ms), std.math.maxInt(i32)));
        switch (posix.errno(posix.system.poll(&fds, fds.len, ms))) {
            .INTR => try checkStop(),
            else => {},
        }
    }
    const rest = until - nowNs();
    if (rest <= 0) return;
    var left: posix.timespec = .{ .sec = @intCast(@divTrunc(rest, std.time.ns_per_s)), .nsec = @intCast(@rem(rest, std.time.ns_per_s)) };
    while (true) {
        switch (posix.errno(posix.system.nanosleep(&left, &left))) {
            .INTR => try checkStop(),
            else => return,
        }
    }
}

test "a task given what crosses cores runs anywhere, and a local task and its maker are pinned" {
    const builtin = @import("builtin");
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const Run = struct {
        var free_pinned = true;
        var maker_pinned_before = true;
        var local_pinned = false;
        var maker_pinned_after = false;
        fn one() u64 {
            return 1;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            const t = Task(u64).spawn(one, .{});
            free_pinned = t.job.header.fiber.home != null;
            maker_pinned_before = rt.sched.current().?.home != null;
            _ = t.waitInto(rt.no_slot);
            const u = Task(u64).spawnLocal(one, .{});
            local_pinned = u.job.header.fiber.home != null;
            maker_pinned_after = rt.sched.current().?.home != null;
            _ = u.waitInto(rt.no_slot);
        }
    };
    rt.sched.runForTest(Run.first, 2);
    try std.testing.expect(!Run.free_pinned);
    try std.testing.expect(!Run.maker_pinned_before);
    try std.testing.expect(Run.local_pinned);
    try std.testing.expect(Run.maker_pinned_after);
}

test "a task's failure data moves to the waiter's slot, and is dropped wherever it is discarded" {
    const builtin = @import("builtin");
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const G = rt.TestErrorGlue;
    const Run = struct {
        var kept: u8 = 0;
        var drops_after_into: usize = 0;
        var drops_after_wait: usize = 0;
        var drops_after_cancel: usize = 0;
        var drops_after_drop: usize = 0;
        fn fails(out: rt.ErrSlot) anyerror!i64 {
            out.bytes[0] = 7;
            return error.WithData;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            G.drops.store(0, .seq_cst);
            var slot: rt.ErrData = undefined;
            const a = Task(anyerror!i64).spawn(fails, .{});
            if (a.waitInto(rt.failSlot(&slot))) |_| {} else |_| kept = slot.bytes[0];
            drops_after_into = G.drops.load(.seq_cst);
            const b = Task(anyerror!i64).spawn(fails, .{});
            _ = b.waitInto(rt.no_slot) catch {};
            drops_after_wait = G.drops.load(.seq_cst);
            const c = Task(anyerror!i64).spawn(fails, .{});
            _ = c.cancelInto(rt.no_slot) catch {};
            drops_after_cancel = G.drops.load(.seq_cst);
            var d = Task(anyerror!i64).spawn(fails, .{});
            d.__rig_drop();
            drops_after_drop = G.drops.load(.seq_cst);
        }
    };
    rt.sched.runForTest(Run.first, 2);
    try std.testing.expectEqual(@as(u8, 7), Run.kept);
    try std.testing.expectEqual(@as(usize, 0), Run.drops_after_into);
    try std.testing.expectEqual(@as(usize, 1), Run.drops_after_wait);
    try std.testing.expectEqual(@as(usize, 2), Run.drops_after_cancel);
    try std.testing.expectEqual(@as(usize, 3), Run.drops_after_drop);
}

test "a set of tasks keeps the failure it gives and drops every other one's data" {
    const builtin = @import("builtin");
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const G = rt.TestErrorGlue;
    const Run = struct {
        var all_kept: u8 = 0;
        var first_kept: u8 = 0;
        var drops_after_all: usize = 0;
        var drops_after_first: usize = 0;
        var drops_after_drop: usize = 0;
        fn fails(n: u8, out: rt.ErrSlot) anyerror!i64 {
            out.bytes[0] = n;
            return error.WithData;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            G.drops.store(0, .seq_cst);
            var slot: rt.ErrData = undefined;
            var a: Tasks(anyerror!i64) = .{};
            a.add(Task(anyerror!i64).spawn(fails, .{5}));
            if (a.wait_allInto(rt.failSlot(&slot))) |l| {
                var v = l;
                v.__rig_drop();
            } else |_| all_kept = slot.bytes[0];
            drops_after_all = G.drops.load(.seq_cst);
            var b: Tasks(anyerror!i64) = .{};
            b.add(Task(anyerror!i64).spawn(fails, .{1}));
            b.add(Task(anyerror!i64).spawn(fails, .{2}));
            if (b.wait_firstInto(rt.failSlot(&slot))) |_| {} else |_| first_kept = slot.bytes[0];
            drops_after_first = G.drops.load(.seq_cst);
            var c: Tasks(anyerror!i64) = .{};
            c.add(Task(anyerror!i64).spawn(fails, .{3}));
            c.add(Task(anyerror!i64).spawn(fails, .{4}));
            c.__rig_drop();
            drops_after_drop = G.drops.load(.seq_cst);
        }
    };
    rt.sched.runForTest(Run.first, 2);
    try std.testing.expectEqual(@as(u8, 5), Run.all_kept);
    try std.testing.expectEqual(@as(usize, 0), Run.drops_after_all);
    try std.testing.expect(Run.first_kept == 1 or Run.first_kept == 2);
    try std.testing.expectEqual(@as(usize, 1), Run.drops_after_first);
    try std.testing.expectEqual(@as(usize, 3), Run.drops_after_drop);
}

test "a par run keeps its first chunk's failure data and drops every later one's" {
    const builtin = @import("builtin");
    if (builtin.target.os.tag != .macos and builtin.target.os.tag != .linux) return error.SkipZigTest;
    const G = rt.TestErrorGlue;
    const Run = struct {
        var kept: u8 = 0;
        var failed = false;
        var drops: usize = 0;
        var calls: std.atomic.Value(usize) = .init(0);
        const Ctx = struct {};
        fn chunk(_: *const Ctx, lo: usize, _: usize, out: rt.ErrSlot) anyerror!void {
            _ = calls.fetchAdd(1, .seq_cst);
            out.bytes[0] = @intCast(lo + 1);
            return error.WithData;
        }
        fn first(_: *anyopaque) callconv(.c) void {
            G.drops.store(0, .seq_cst);
            const ctx: Ctx = .{};
            var slot: rt.ErrData = undefined;
            parRun(true, 64, 4, &ctx, chunk, rt.failSlot(&slot), {}) catch {
                failed = true;
                kept = slot.bytes[0];
            };
            drops = G.drops.load(.seq_cst);
        }
    };
    rt.sched.runForTest(Run.first, 4);
    try std.testing.expect(Run.failed);
    try std.testing.expect(Run.kept >= 1);
    // Every chunk that ran failed: one was kept, the rest dropped.
    try std.testing.expectEqual(Run.calls.load(.seq_cst) - 1, Run.drops);
}

test "an arm taken goes behind every other, whose order stays, in one word or several" {
    inline for (.{ 2, 3, 5, 16, 17, 40 }) |n| {
        for (0..n) |first| {
            var o: ArmOrder(n) = undefined;
            o.start(first);
            var want: [n]u32 = undefined;
            for (&want, 0..) |*w, i| w.* = @intCast((first + i) % n);
            for (0..3 * n) |step| {
                const i = (step * 7 + first) % n;
                for (want, 0..) |w, at| try std.testing.expectEqual(w, o.at(at));
                const k = want[i];
                std.mem.copyForwards(u32, want[i .. n - 1], want[i + 1 ..]);
                want[n - 1] = k;
                o.toEnd(i, k);
            }
        }
    }
}

test "a task that ends between a select's look and its watch claims the select" {
    // Its end found no select to claim, so the arm does it (`EndArm.wait`):
    // else a select on that task alone would wait for ever.
    var fiber: rt.sched.Fiber = undefined;
    var sel: Sel = .{ .fiber = &fiber };
    var runs: rt.sched.Done = .{};
    var ends: rt.sched.Done = .{};
    var arms = .{ EndArm{ .done = &runs }, EndArm{ .done = &ends } };
    try std.testing.expect(!arms[0].now() and !arms[1].now());
    ends.finish();
    arms[0].wait(&sel, 0);
    try std.testing.expectEqual(Sel.open, sel.state.load(.seq_cst));
    arms[1].wait(&sel, 1);
    try std.testing.expectEqual(@as(u32, 2), sel.state.load(.seq_cst));
    arms[0].unwait();
    arms[1].unwait();
}

test "a task keeps the order of every select it runs, and of one select the 32 used last" {
    var state: rt.TaskState = .{};
    defer endTurns(&state);
    const one = findTurns(&state, 1, 1, 2);
    one.order(2).start(0);
    one.order(2).toEnd(0, 0);
    // A hundred other selects push out nothing.
    for (100..200) |p| _ = findTurns(&state, p, p, 3);
    try std.testing.expectEqual(one, findTurns(&state, 1, 1, 2));
    try std.testing.expectEqual(@as(u32, 1), one.order(2).at(0));
    // The same select on other channels: the 31 after it stay beside it.
    for (0..31) |k| _ = findTurns(&state, 1, 1000 + k, 2);
    try std.testing.expectEqual(one, findTurns(&state, 1, 1, 2));
    for (0..500) |k| _ = findTurns(&state, 1, 2000 + k, 2);
    var kept: usize = 0;
    var others: usize = 0;
    var at = state.turns;
    while (at) |t| : (at = t.next) if (t.place == 1) {
        kept += 1;
    } else {
        others += 1;
    };
    try std.testing.expectEqual(@as(usize, Turns.max), kept);
    try std.testing.expectEqual(@as(usize, 100), others);
    // Two selects of different sizes that shared a key would not share one.
    const wide = findTurns(&state, 1, 1, 20);
    try std.testing.expectEqual(@as(u32, 20), wide.n);
}
