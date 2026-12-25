//! The Rig runtime. `bin/rig` writes this file verbatim next to every
//! emitted program as `rig/runtime.zig`; emitted code refers to it as `rig`.
//!
//! Ownership conventions shared with the emitter:
//!
//! - `*T` is `*Shared(T)`: reference counting, atomic when `T` is
//!   synchronized, with weak handles (`Weak(T)`). `cloneStrong` / `dropStrong` /
//!   `weakRef` / `cloneWeak` / `dropWeak` / `upgrade` are the only
//!   refcount operations; the emitter spells every one explicitly.
//! - `*Frozen[T]` is `*Frozen(T)`: a strong count, always atomic, and the
//!   value; a frozen value has no weak handle, so no weak count.
//! - `dropElement` is the single place that knows how to release a value
//!   of any type: a strong handle drops a count, a type that declares
//!   `__rig_drop(self: *Self)` runs it, structs, tagged unions, arrays,
//!   and optionals drop their parts, and everything else is plain data.
//! - A moved-from binding's scope-exit drop is disarmed by `take`.
//! - Allocation failure panics. Every allocation goes through
//!   `defaultAllocator()`, which is leak-checked in Debug builds.

const std = @import("std");
// The rules of arithmetic and the names the compiler shares
// (`arith.zig`, `names.zig`).
const arith = @import("arith.zig");
const decl = @import("names.zig").decl;

/// Rig's `Int`. Sizes and indices cross the Rig boundary as `Int`.
pub const Int = i64;

// Tasks, their sets, and cancellation (`tasks.zig`).
const tasks = @import("tasks.zig");
// Split builds (`split.zig`): each variable of the runtime is a cell.
pub const split = @import("split.zig");

// Unit 0 of a split build defines every cell of this file, and of the
// files beside it, which another unit may use though this one does not
// (`split.cell`).
comptime {
    if (split.on and split.main) _ = .{
        tasks,
        sched,
        net,
        fast_alloc,
        cpus_known,
        placement,
        placement_state,
        only_task,
        output_lock,
        alloc_lock,
        trace_allocator,
        sanitizer,
        leak_checker,
        HeapProfile.untyped,
        HeapProfile.no_site,
        heap_profiler,
        profile_lock,
        MapTracer.records_buffer,
        MapTracer.types_buffer,
        MapTracer.name_buffer,
        map_tracer,
        map_trace_lock,
        Sanitizer.previous,
        isolates_begun,
        overflow_previous,
        overflow_reporter,
        trap_previous,
        started_ns,
        process,
        process_args,
        broken_pipe_dies,
        broken_pipe_ignored,
        threaded,
        main_control,
        main_trace,
        interrupted,
        interrupt_pending,
        wake_installed,
        stdout_buffer,
        stdout_writer,
        stdout_is_tty,
        stdout_kind,
        stdout_step,
        stdout_room_missed,
        stdout_left,
        panic_stage,
        // Only a build that shows a panic's frames has it.
        if (panic_traced) .{
            panics,
            trace_memo,
        } else {},
        current_test,
        test_false,
        tests_passed,
        tests_failed,
        running_tests,
    };
}

pub const Task = tasks.Task;
pub const Tasks = tasks.Tasks;
pub const waitTasksInto = tasks.waitTasksInto;
pub const taskCheck = tasks.check;
pub const taskWorkers = tasks.setWorkers;
pub const taskWorkerCount = tasks.workerCount;
pub const taskSleep = tasks.sleep;
pub const parMapInto = tasks.parMapInto;
pub const parMapCostInto = tasks.parMapCostInto;
pub const Actor = tasks.Actor;
pub const actor = tasks.actor;
pub const superviseInto = tasks.superviseInto;
pub const chan = tasks.chan;
pub const Chan = tasks.Chan;
pub const recvArm = tasks.recvArm;
pub const sendArm = tasks.sendArm;
pub const afterArm = tasks.afterArm;
pub const endArm = tasks.endArm;
pub const selectValue = tasks.selectValue;
pub const pollValue = tasks.pollValue;
pub const placeOf = tasks.placeOf;
pub const endTurns = tasks.endTurns;
pub const Select = tasks.Select;
pub const actorSupervised = tasks.actorSupervised;
pub const actorCall = tasks.actorCall;
pub const actorSpawn = tasks.actorSpawn;
pub const isolateInto = tasks.isolateInto;
pub const monotonicNs = tasks.monotonicNs;
pub const parEachInto = tasks.parEachInto;
pub const parEachCostInto = tasks.parEachCostInto;
pub const parPushInto = tasks.parPushInto;
pub const parPushCostInto = tasks.parPushCostInto;
pub const parWorkersInto = tasks.parWorkersInto;
pub const parWorkersCostInto = tasks.parWorkersCostInto;
pub const enterDeadline = tasks.enterDeadline;
pub const restoreDeadline = tasks.restoreDeadline;

/// `f(args...)`, a call that may block its thread, as `std`'s shims make
/// one (reading a file): on the scheduler, on its blocking pool, while the
/// task waits until it is done; otherwise here. `args` are passed as they
/// are, so a call may read into a buffer its caller gives a view of.
pub fn blocking(comptime f: anytype, args: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
    if (scheduled) return sched.blocking(f, args);
    return @call(.auto, f, args);
}

/// Whether a call `blocking` or `blockingStop` makes here goes to the
/// blocking pool, rather than running on this thread.
pub fn onPool() bool {
    return scheduled and sched.onPool();
}

/// `f(args...)`, a call that may block its thread, as a fallible waiting
/// point: on the scheduler's blocking pool, where a cancel of the task
/// waiting, or its deadline, ends the wait with `task.Error.canceled` or
/// `task.Error.timeout` while the call runs on to its end, or to the retry of
/// the system call its waiter's wake ended, and its result is dropped
/// (`sched.blockingStop`). `args` are copied into the call's own
/// state, a `[]const u8` among them with what it points to; any other
/// pointer among them does not compile, since a canceled waiter goes on
/// while the call may still use it. The call owns a `String` or a
/// `net.Fd` passed to it, and writes into that, and returns it; one
/// that never runs gives it back into `back`, or drops it when `back`
/// is null (`sched.giveBack`). Without the scheduler it runs here, once
/// `checkStop` passes; an interrupt's cancel of `main` makes the system
/// call it blocks in fail (EINTR), and so does an alarm at the task's
/// deadline (`Alarm`), and the call's retry loop stops there
/// (`checkStop`).
pub fn blockingStop(comptime f: anytype, args: anytype, back: ?*@TypeOf(args)) Stop!@typeInfo(@TypeOf(f)).@"fn".return_type.? {
    if (scheduled) return switch (sched.blockingStop(f, args, back)) {
        .done => |r| r,
        .canceled => error.@"std.task.Error.canceled",
        .timeout => error.@"std.task.Error.timeout",
    };
    checkStop() catch |err| {
        var left = args;
        sched.giveBack(&left, back);
        return err;
    };
    const d = task().deadline orelse return @call(.auto, f, args);
    if (sched.deterministic.*) return @call(.auto, f, args);
    const alarm = Alarm.set(d);
    defer alarm.clear();
    return @call(.auto, f, args);
}
pub const Stop = tasks.Stop;
pub const checkStop = tasks.checkStop;

/// What a program tells the runtime about itself: the one record its
/// root module declares as `__rig_config`, which `bin/rig` writes with
/// each field that differs from its default here. A program built
/// without one, and the runtime's own tests, take the defaults.
pub const Config = struct {
    /// The program makes tasks, which run on the scheduler.
    tasks: bool = false,
    /// The guard below each task's stack, at least twice the largest
    /// frame the program's code may take (`sema.taskGuard`); else the
    /// largest guard.
    task_guard: ?usize = null,
    /// How far apart dense stacks lie (`sema.denseStride`).
    dense_stride: usize = 1 << 20,
    /// It makes tasks and never names `task.set_worker_count`: its workers start
    /// as `main` starts.
    start_early: bool = false,
    /// Its tasks are preempted by signal, where the system has it.
    preempt: bool = false,
    /// It makes actors, whose waits a deadlock's walk follows.
    actors: bool = false,
    /// It names `time.since_start`.
    since_start: bool = false,
    /// It names `os.memory`.
    memory: bool = false,
    /// `RIG_LEAK_TRACE`, `RIG_SANITIZE`, `RIG_HEAP_PROFILE` (`sites`),
    /// `RIG_MAP_TRACE`, `RIG_VERIFY_PROOFS`, and `RIG_TABLE_FALLBACK`
    /// were set as it was built.
    leak_trace: bool = false,
    sanitize: bool = false,
    heap_profile: bool = false,
    heap_sites: bool = false,
    map_trace: bool = false,
    verify_proofs: bool = false,
    table_fallback: bool = false,
    /// `rig build --pgo` built it: it writes its profile as it ends.
    pgo: bool = false,
    /// Its `main` can fail: an interrupt or SIGTERM cancels it.
    interrupt: bool = false,
    /// The environment variable naming the file it creates as it starts,
    /// in a program `rig run` or `rig test` builds.
    run_started: ?[]const u8 = null,
    /// Its error glue, when a member with fields reaches `error`.
    error_glue: ?type = null,
};

/// The program's `Config`.
pub const config: Config = if (@hasDecl(root, decl(.config))) root.__rig_config else .{};

// Errors with data. A program in which a member with fields reaches
// `error` names its error glue in its root's `Config`: functions that
// drop, clone, compare, and print a member's fields given its code. A
// failure is its Zig error code and an `ErrData`, one word that points
// at its fields, out of line in a block of their own that the failing
// `return` allocates, which the code says how to read. So a failure
// costs its allocation only when it fails, and an error held as a value
// is two words whatever its fields. Every place the runtime keeps or
// discards a Rig failure keeps or drops its data. With no glue, `ErrData`
// has no bytes and every branch on it is dead at compile time, so a
// program none of whose errors has fields runs as it would without any
// of this. The runtime's own tests use `TestErrorGlue`, which counts what
// it drops.

/// The program's error glue, if a member with fields reaches `error`.
pub const error_glue: ?type = if (builtin.is_test) TestErrorGlue else config.error_glue;

/// A failure's fields: the address of the block that holds them, for a
/// member with fields, or nothing at all in a program with no glue.
pub const ErrData = extern struct {
    bytes: [if (error_glue != null) @sizeOf(usize) else 0]u8 align(if (error_glue != null) @alignOf(usize) else 1),

    /// The block of fields `F` the bytes point at.
    inline fn box(data: *const ErrData, comptime F: type) *F {
        return @as(*const *F, @ptrCast(@alignCast(&data.bytes))).*;
    }

    /// Point the bytes at `p`, a block of fields.
    inline fn setBox(data: *ErrData, p: anytype) void {
        @as(*@TypeOf(p), @ptrCast(@alignCast(&data.bytes))).* = p;
    }
};

/// Where a function that may fail with fields writes them: the hidden
/// last parameter emit gives it, a slot its catching frame owns. In a
/// program whose sets have no fields it has no bits at all (`NoFields`),
/// so it costs a call nothing.
pub const ErrSlot = if (@sizeOf(ErrData) > 0) *ErrData else NoFields;

/// The slot of a program with no fields to hold.
pub const NoFields = struct {};

/// The slot of the bytes `data`.
pub inline fn failSlot(data: *ErrData) ErrSlot {
    return if (comptime @sizeOf(ErrData) > 0) data else .{};
}

/// A failure's fields, in `data`, moved into slot `out`.
pub inline fn putFields(out: ErrSlot, data: *const ErrData) void {
    if (comptime @sizeOf(ErrData) > 0) out.* = data.*;
}

/// What a wait is given in place of an `ErrSlot` when no one takes the
/// failure's fields: a compile-time choice, so a plain wait has no slot
/// code at all, and the fields are dropped.
pub const NoSlot = struct {};
pub const no_slot: NoSlot = .{};

/// Drop the fields of failure `code` held in `data`; nothing for a member
/// without fields.
pub inline fn dropErrorData(code: anyerror, data: *ErrData) void {
    if (comptime error_glue) |g| g.drop(code, data);
}

/// A Rig error value of a set that has a member with fields, or of
/// `error` in a program with one: its code, which names the member, and
/// the member's fields. It owns them: dropping it drops them, and its
/// clone, `==`, and print go through the program's glue.
pub const ErrorValue = struct {
    code: anyerror,
    data: ErrData,

    pub const __rig_error_value = true;

    /// The value of member `code` whose fields are `fields`, a struct of
    /// them (`.{}` for a member without fields).
    pub fn of(code: anyerror, members_fields: anytype) ErrorValue {
        var v: ErrorValue = .{ .code = code, .data = undefined };
        writeErrorFields(&v.data, members_fields);
        return v;
    }

    /// The value a failure left: its code and the fields its slot holds.
    pub fn taken(code: anyerror, data: *const ErrData) ErrorValue {
        return .{ .code = code, .data = data.* };
    }

    /// The member's fields, read in place as their struct `F`.
    pub fn fieldsAs(self: *const ErrorValue, comptime F: type) *const F {
        return self.data.box(F);
    }

    /// The member's fields, taken as their struct `F`: the value owns
    /// none of them after, and their block is freed (`match <e`).
    pub fn takeFields(self: *const ErrorValue, comptime F: type) F {
        if (comptime @sizeOf(F) == 0) return .{};
        const p = self.data.box(F);
        const out = p.*;
        destroy(p);
        return out;
    }

    pub fn __rig_drop(self: *ErrorValue) void {
        dropErrorData(self.code, &self.data);
    }

    pub fn clone(self: *const ErrorValue) ErrorValue {
        var out: ErrorValue = .{ .code = self.code, .data = undefined };
        if (comptime error_glue) |g| g.clone(self.code, &self.data, &out.data);
        return out;
    }

    pub fn eql(a: ErrorValue, b: ErrorValue) bool {
        return __rig_own_eq(&a, &b);
    }

    /// `==`: the same member, with fields that compare equal.
    pub fn __rig_own_eq(a: *const ErrorValue, b: *const ErrorValue) bool {
        if (a.code != b.code) return false;
        if (comptime error_glue) |g| return g.eql(a.code, &a.data, &b.data);
        return true;
    }

    /// The hash of the member and its fields, equal for values `==` calls
    /// equal.
    pub fn __rig_own_hash(self: *const ErrorValue) u64 {
        const h = hashInt(@intFromError(self.code));
        if (comptime error_glue) |g| return hashMix(h, g.hash(self.code, &self.data));
        return h;
    }

    pub fn __rig_print(self: ErrorValue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (comptime error_glue) |g| return g.print(self.code, &self.data, w);
        try w.writeAll(errorShown(self.code));
    }
};

/// A read view of the error value of `code`, an error of a set without
/// fields, where a view of `error` or of a set with fields goes: a
/// constant of the program, one for each member of the set.
pub fn codeView(code: anytype) *const ErrorValue {
    switch (code) {
        inline else => |c| return &struct {
            const value: ErrorValue = .{ .code = c, .data = no_error_data };
        }.value,
    }
}

/// The fields of a failure no one reads: none.
pub const no_error_data: ErrData = std.mem.zeroes(ErrData);

/// A `catch` that binds no error drops failure `code`'s fields, which its
/// slot `data` holds, before its handler runs; true, so the handler
/// follows (`if (rig.dropFailure(c, &slot)) handler else unreachable`).
pub inline fn dropFailure(code: anyerror, data: *ErrData) bool {
    dropErrorData(code, data);
    return true;
}

/// A failing `return` of member `code` with `fields`: they go into the
/// caller's slot `out`, and the code is what the function fails with.
pub inline fn failWith(out: ErrSlot, code: anyerror, members_fields: anytype) anyerror {
    if (comptime @sizeOf(ErrData) > 0) writeErrorFields(out, members_fields);
    return code;
}

/// A failure of std's Zig with `code`, given `text`, what the call was
/// about (a path, an address): a member whose one field is a String
/// (`file.Error.not_found(path:)`) takes a copy of it, in slot `out`, as
/// the program's glue makes it; any other code (a `task.Error`) fails as
/// it is. The fields are made only here, as the call fails.
pub fn failText(out: anytype, code: anytype, text: []const u8) @TypeOf(code) {
    @branchHint(.cold);
    // A call no one takes the fields of (`no_slot`) makes none.
    if (comptime @TypeOf(out) == ErrSlot and @sizeOf(ErrData) > 0) if (comptime error_glue) |g| g.context(code, out, text);
    return code;
}

/// Whether the Zig function `f` of a Zig-backed Rig function with `n`
/// parameters takes the slot its failure's fields go in, last
/// (`failText`).
pub fn shimTakesSlot(comptime f: anytype, comptime n: usize) bool {
    const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
    return params.len == n + 1 and params[n] == ErrSlot;
}

/// `e == E.name`: whether `v`, an error value or a code, is `code`.
pub inline fn isError(v: anytype, code: anyerror) bool {
    const V = @TypeOf(v);
    // An optional is `code` when it holds an error that is.
    if (comptime @typeInfo(V) == .optional) return if (v) |e| isError(e, code) else false;
    if (V == ErrorValue) return v.code == code;
    if (V == *ErrorValue or V == *const ErrorValue) return v.code == code;
    return @as(anyerror, v) == code;
}

/// `isError` on an error value made for the test, which drops it.
pub inline fn isErrorDiscard(v: anytype, code: anyerror) bool {
    var held = v;
    defer if (comptime @TypeOf(held) == ErrorValue) held.__rig_drop();
    return isError(held, code);
}

/// Whether a function value of type `F` (a `FnRef` or a `Closure`, or a
/// pointer to one) takes the slot its failure's fields go in, last.
pub fn callTakesSlot(comptime F: type) bool {
    const V = switch (@typeInfo(F)) {
        .pointer => |p| p.child,
        else => F,
    };
    if (@typeInfo(V) != .@"struct" or !@hasDecl(V, "Args")) return false;
    const types = @typeInfo(V.Args).@"struct".field_types;
    return types.len > 0 and types[types.len - 1] == ErrSlot;
}

/// `args` for a call of a function value of type `F`, with `slot` last
/// where it takes one (`callTakesSlot`).
pub inline fn argsWithSlot(comptime F: type, args: anytype, slot: ErrSlot) if (callTakesSlot(F)) @TypeOf(args ++ .{slot}) else @TypeOf(args) {
    if (comptime callTakesSlot(F)) return args ++ .{slot};
    return args;
}

/// A failing `return` of `v`, an error value the function holds: its
/// fields go into the caller's slot `out`, and it is moved.
pub inline fn failValue(out: ErrSlot, v: ErrorValue) anyerror {
    putFields(out, &v.data);
    return v.code;
}

/// Put `fields`, a member's struct of fields, in a block of their own
/// that `data` (a failure's slot, or an `ErrorValue`'s) points at;
/// nothing for a member without fields.
pub inline fn writeErrorFields(data: *ErrData, fields: anytype) void {
    const F = @TypeOf(fields);
    if (comptime @sizeOf(F) == 0) return;
    comptime std.debug.assert(@sizeOf(ErrData) == @sizeOf(usize));
    const p = create(F);
    p.* = fields;
    data.setBox(p);
}

/// The glue a program declares for its members with fields, written by
/// emit (`__rig_errors.zig`): drop, clone, `==`, and print of member
/// `code`'s fields, read from its struct `F` in `data`.
pub fn ErrorGlueOps(comptime F: type) type {
    return struct {
        pub fn drop(data: *ErrData) void {
            const p = data.box(F);
            dropElement(F, p);
            destroy(p);
        }
        pub fn clone(src: *const ErrData, dst: *ErrData) void {
            const p = create(F);
            p.* = cloneValue(@as(*const F, src.box(F)));
            dst.setBox(p);
        }
        pub fn hash(data: *const ErrData) u64 {
            return hashAs(F, data.box(F).*);
        }
        pub fn eqlFields(a: *const ErrData, b: *const ErrData) bool {
            return eql(a.box(F).*, b.box(F).*);
        }
        /// The fields of a member whose one field is a String, made of
        /// a copy of `text` (`failText`).
        pub fn context(data: *ErrData, text: []const u8) void {
            const p = create(F);
            @field(p.*, @typeInfo(F).@"struct".field_names[0]) = String.ofBytes(text);
            data.setBox(p);
        }
        /// `Set.member(field: value, ...)`, the name given.
        pub fn print(name: []const u8, data: *const ErrData, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll(name);
            try w.writeAll("(");
            const v: *const F = data.box(F);
            inline for (@typeInfo(F).@"struct".field_names, 0..) |name_f, i| {
                if (i > 0) try w.writeAll(", ");
                try w.print("{s}: ", .{name_f});
                try writeValue(w, @field(v, name_f), false);
            }
            try w.writeAll(")");
        }
    };
}

/// The glue of the runtime's tests: `error.WithData` carries a word,
/// and each drop of it is counted.
pub const TestErrorGlue = struct {
    /// Counted from any thread: a test's tasks fail on several.
    pub var drops: std.atomic.Value(usize) = .init(0);

    pub fn drop(code: anyerror, data: *ErrData) void {
        _ = data;
        if (code == error.WithData) _ = drops.fetchAdd(1, .seq_cst);
    }

    pub fn print(code: anyerror, data: *const ErrData, w: *std.Io.Writer) std.Io.Writer.Error!void {
        _ = data;
        try w.writeAll(@errorName(code));
    }

    pub fn clone(code: anyerror, src: *const ErrData, dst: *ErrData) void {
        _ = code;
        dst.* = src.*;
    }

    pub fn hash(code: anyerror, data: *const ErrData) u64 {
        _ = code;
        return std.hash.Wyhash.hash(0, &data.bytes);
    }

    pub fn eql(code: anyerror, a: *const ErrData, b: *const ErrData) bool {
        _ = code;
        return std.mem.eql(u8, &a.bytes, &b.bytes);
    }

    pub fn context(code: anyerror, data: *ErrData, text: []const u8) void {
        _ = code;
        _ = data;
        _ = text;
    }
};
pub const Control = tasks.Control;

/// How many turns of a loop run between a task's yield checks (`turn`).
pub const tick_turns: u32 = 1024;

/// A turn of a loop in a program that makes tasks, counted down in `n`,
/// the count its outermost loop keeps, as the next turn begins (in a
/// Zig `while`'s continue expression): every `tick_turns` turns, on the
/// scheduler, the task yields if other work waits for its worker
/// (`sched.tick`), so a long loop never keeps that work waiting.
pub inline fn turn(n: *u32) void {
    if (!scheduled or preempt or @inComptime()) return;
    n.* -%= 1;
    if (n.* == 0) {
        @branchHint(.unlikely);
        n.* = tick_turns;
        callKeeping(tickC);
    }
}

/// `for x in xs` whose body is only `s OP= x`, over integers (the storage
/// plan's `Fold`): `s` combined with every element of `xs`, sixteen
/// vectors a turn of the widest the target adds (`foldLanes`), as LLVM's
/// loop vectorizer would write the loop, which Zig 0.17 builds with off
/// (INTERNALS, "Known Zig 0.17 issues"). A turn counts one turn of the
/// loop that holds the fold (`turn`).
///
/// A checked `+` (`.add`) panics on the element where the plain loop
/// would. Each turn bounds its elements' size by `m`, so every sum of
/// `s` and its first elements lies within `s ± c·m`; a turn whose bound
/// could leave the type adds its elements one at a time, as written.
pub inline fn fold(comptime how: enum { add_wrap, add, bit_xor, bit_or, bit_and }, s: anytype, xs: []const @TypeOf(s), turns: ?*u32) @TypeOf(s) {
    const T = @TypeOf(s);
    const lanes = foldLanes(T);
    const V = @Vector(lanes, T);
    const U = @Vector(lanes, @Int(.unsigned, @bitSizeOf(T)));
    // Sixteen vectors a turn, into four sums, written without `inline
    // for`, so no fold spends its caller's compile-time branches.
    const c = 16 * lanes;
    const op = struct {
        inline fn op(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
            return switch (how) {
                .add_wrap, .add => a +% b,
                .bit_xor => a ^ b,
                .bit_or => a | b,
                .bit_and => a & b,
            };
        }
    }.op;
    const reduce: std.lang.ReduceOp = switch (how) {
        .add_wrap, .add => .Add,
        .bit_xor => .Xor,
        .bit_or => .Or,
        .bit_and => .And,
    };
    const unit: V = @splat(if (how == .bit_and) ~@as(T, 0) else 0);
    var a0 = unit;
    var a1 = unit;
    var a2 = unit;
    var a3 = unit;
    var r = s;
    var i: usize = 0;
    while (i + c <= xs.len) : ({
        i += c;
        if (turns) |t| turn(t);
    }) {
        const p = xs[i..][0..c];
        if (how == .add) {
            a0 = unit;
            a1 = unit;
            a2 = unit;
            a3 = unit;
        }
        var j: usize = 0;
        while (j < c) : (j += 4 * lanes) {
            a0 = op(a0, @as(V, p[j..][0..lanes].*));
            a1 = op(a1, @as(V, p[j + lanes ..][0..lanes].*));
            a2 = op(a2, @as(V, p[j + 2 * lanes ..][0..lanes].*));
            a3 = op(a3, @as(V, p[j + 3 * lanes ..][0..lanes].*));
        }
        if (how != .add) continue;
        // |x| <= (x ^ (x >> 63)) + 1 for a signed x; OR-ed, a bound of all.
        var m0: U = @splat(0);
        var m1: U = @splat(0);
        j = 0;
        while (j < c) : (j += 2 * lanes) {
            m0 |= foldSize(V, U, p[j..][0..lanes].*);
            m1 |= foldSize(V, U, p[j + lanes ..][0..lanes].*);
        }
        const m = @as(i128, @reduce(.Or, m0 | m1)) + 1;
        if (r + c * m > std.math.maxInt(T) or r - c * m < std.math.minInt(T)) {
            for (p) |x| r += x;
            continue;
        }
        r +%= @reduce(.Add, (a0 +% a1) +% (a2 +% a3));
    }
    if (how != .add) r = op(r, @reduce(reduce, op(op(a0, a1), op(a2, a3))));
    for (xs[i..]) |x| r = if (how == .add) r + x else op(r, x);
    return r;
}

/// The lanes of a `fold`'s vectors of `T`: the widest vector the target
/// adds in one instruction, at most 32 bytes (AVX2's; NEON's and SSE's
/// are 16). On pup's x86-64 cores (AVX2), sixteen 16-byte vectors a
/// turn read memory more slowly than sixteen 32-byte ones: `bench/fork`'s
/// psum, at one worker, takes 14% less time with the wider.
fn foldLanes(comptime T: type) comptime_int {
    const most = 32 / @sizeOf(T);
    const native = std.simd.suggestVectorLength(T) orelse 16 / @sizeOf(T);
    return @min(most, @max(native, 16 / @sizeOf(T)));
}

/// A bound on the size of each lane of `x` (`fold`): `x` itself when
/// unsigned, and `x ^ (x >> 63)`, at least `|x| - 1`, when signed.
inline fn foldSize(comptime V: type, comptime U: type, x: V) U {
    const T = @typeInfo(V).vector.child;
    if (@typeInfo(T).int.signedness == .unsigned) return x;
    return @bitCast(x ^ (x >> @splat(@bitSizeOf(T) - 1)));
}

/// The entry of a function of a program that makes tasks that every
/// cycle of calls passes through one of (`inlining.Pass.cutCycles`): on
/// the scheduler, when work waits that no idle worker will take
/// (`sched.waiting`), the first such call to see it yields to that work
/// (`sched.tickCall`). Otherwise it is one load of a flag.
pub inline fn tickCall() void {
    if (!scheduled or preempt or @inComptime()) return;
    if (sched.waiting.load(.monotonic) != 0) {
        @branchHint(.unlikely);
        callKeeping(tickCallC);
    }
}

fn tickC() callconv(.c) void {
    sched.tick();
}

fn tickCallC() callconv(.c) void {
    sched.tickCall();
}

/// Whether a yield check calls the scheduler through `Keeping`: an
/// optimized build for x86_64 (System V) or aarch64, with no registers
/// beyond those `Keeping` saves (AVX-512's are; APX's and SVE's are not;
/// SME's are used only by code that enters streaming mode, never by
/// Zig's).
const keeps_registers = builtin.optimize != .debug and switch (builtin.cpu.arch) {
    .x86_64 => builtin.os.tag != .windows and builtin.os.tag != .uefi and
        !std.Target.x86.featureSetHas(builtin.cpu.features, .egpr),
    .aarch64 => builtin.os.tag != .windows and
        !std.Target.aarch64.featureSetHas(builtin.cpu.features, .sve),
    else => false,
};

/// Call `f` from a yield check's cold path so that its caller keeps every
/// register: `f` is called through `Keeping(f).call`, which saves each
/// register a call may change and restores it after. The check is in a
/// loop or at a function's entry, and a call there would otherwise make
/// the code around it keep its values in registers a call preserves, or
/// on the stack, though the call is rare. The `asm` still tells LLVM
/// that the call may read and write any memory, which it may: other
/// tasks run. It first steps over the red zone below the stack pointer,
/// where the caller may keep values; on aarch64 it keeps the link
/// register, which `bl` writes.
inline fn callKeeping(comptime f: fn () callconv(.c) void) void {
    if (comptime !keeps_registers) return f();
    switch (builtin.cpu.arch) {
        .x86_64 => asm volatile (
            \\ leaq -128(%%rsp), %%rsp
            \\ callq %[call:P]
            \\ leaq 128(%%rsp), %%rsp
            :
            : [call] "X" (&Keeping(f).call),
            : .{ .rflags = true, .memory = true }),
        .aarch64 => asm volatile (
            \\ sub sp, sp, #144
            \\ str x30, [sp]
            \\ bl %[call]
            \\ ldr x30, [sp]
            \\ add sp, sp, #144
            :
            : [call] "X" (&Keeping(f).call),
            : .{ .nzcv = true, .memory = true }),
        else => comptime unreachable,
    }
}

/// `f` behind a function that saves every register the C calling
/// convention lets `f` change, aligns the stack, calls `f`, and restores
/// them (`callKeeping`): on x86_64 the integer registers a call may
/// change and every vector register the target has (`xmm`, `ymm`, or
/// `zmm` with the AVX-512 masks); on aarch64 x0-x18 (not the platform
/// register x18 on Darwin) and all of q0-q31.
fn Keeping(comptime f: fn () callconv(.c) void) type {
    return struct {
        fn call() callconv(.naked) void {
            switch (builtin.cpu.arch) {
                .x86_64 => asm volatile (
                    \\ pushq %%rbp
                    \\ movq %%rsp, %%rbp
                    \\ pushq %%rax
                    \\ pushq %%rcx
                    \\ pushq %%rdx
                    \\ pushq %%rsi
                    \\ pushq %%rdi
                    \\ pushq %%r8
                    \\ pushq %%r9
                    \\ pushq %%r10
                    \\ pushq %%r11
                    \\ andq $-64, %%rsp
                ++ x86_vectors.save ++
                    \\ callq %[f:P]
                ++ x86_vectors.restore ++
                    \\ leaq -72(%%rbp), %%rsp
                    \\ popq %%r11
                    \\ popq %%r10
                    \\ popq %%r9
                    \\ popq %%r8
                    \\ popq %%rdi
                    \\ popq %%rsi
                    \\ popq %%rdx
                    \\ popq %%rcx
                    \\ popq %%rax
                    \\ popq %%rbp
                    \\ retq
                    :
                    : [f] "X" (&f),
                ),
                .aarch64 => asm volatile (
                    \\ stp x29, x30, [sp, #-16]!
                    \\ mov x29, sp
                    \\ sub sp, sp, #672
                    \\ stp x0, x1, [sp, #0]
                    \\ stp x2, x3, [sp, #16]
                    \\ stp x4, x5, [sp, #32]
                    \\ stp x6, x7, [sp, #48]
                    \\ stp x8, x9, [sp, #64]
                    \\ stp x10, x11, [sp, #80]
                    \\ stp x12, x13, [sp, #96]
                    \\ stp x14, x15, [sp, #112]
                    \\ stp x16, x17, [sp, #128]
                ++ aarch64_x18.save ++
                    \\ stp q0, q1, [sp, #160]
                    \\ stp q2, q3, [sp, #192]
                    \\ stp q4, q5, [sp, #224]
                    \\ stp q6, q7, [sp, #256]
                    \\ stp q8, q9, [sp, #288]
                    \\ stp q10, q11, [sp, #320]
                    \\ stp q12, q13, [sp, #352]
                    \\ stp q14, q15, [sp, #384]
                    \\ stp q16, q17, [sp, #416]
                    \\ stp q18, q19, [sp, #448]
                    \\ stp q20, q21, [sp, #480]
                    \\ stp q22, q23, [sp, #512]
                    \\ stp q24, q25, [sp, #544]
                    \\ stp q26, q27, [sp, #576]
                    \\ stp q28, q29, [sp, #608]
                    \\ stp q30, q31, [sp, #640]
                    \\ bl %[f]
                    \\ ldp q0, q1, [sp, #160]
                    \\ ldp q2, q3, [sp, #192]
                    \\ ldp q4, q5, [sp, #224]
                    \\ ldp q6, q7, [sp, #256]
                    \\ ldp q8, q9, [sp, #288]
                    \\ ldp q10, q11, [sp, #320]
                    \\ ldp q12, q13, [sp, #352]
                    \\ ldp q14, q15, [sp, #384]
                    \\ ldp q16, q17, [sp, #416]
                    \\ ldp q18, q19, [sp, #448]
                    \\ ldp q20, q21, [sp, #480]
                    \\ ldp q22, q23, [sp, #512]
                    \\ ldp q24, q25, [sp, #544]
                    \\ ldp q26, q27, [sp, #576]
                    \\ ldp q28, q29, [sp, #608]
                    \\ ldp q30, q31, [sp, #640]
                ++ aarch64_x18.restore ++
                    \\ ldp x0, x1, [sp, #0]
                    \\ ldp x2, x3, [sp, #16]
                    \\ ldp x4, x5, [sp, #32]
                    \\ ldp x6, x7, [sp, #48]
                    \\ ldp x8, x9, [sp, #64]
                    \\ ldp x10, x11, [sp, #80]
                    \\ ldp x12, x13, [sp, #96]
                    \\ ldp x14, x15, [sp, #112]
                    \\ ldp x16, x17, [sp, #128]
                    \\ mov sp, x29
                    \\ ldp x29, x30, [sp], #16
                    \\ ret
                    :
                    : [f] "X" (&f),
                ),
                else => comptime unreachable,
            }
        }
    };
}

/// What `Keeping` writes to save and restore x18, which Darwin reserves
/// and which is any other aarch64 system's to use as a scratch register.
const aarch64_x18: struct { save: []const u8, restore: []const u8 } = if (builtin.os.tag.isDarwin())
    .{ .save = "\n", .restore = "\n" }
else
    .{ .save = "\n str x18, [sp, #144]\n", .restore = "\n ldr x18, [sp, #144]\n" };

/// What `Keeping` writes to save and restore the x86_64 vector
/// registers below a 64-byte-aligned stack pointer: `zmm0`-`zmm31` and
/// the masks `k0`-`k7` with AVX-512, else `ymm0`-`ymm15` with AVX, else
/// `xmm0`-`xmm15`.
const x86_vectors: struct { save: []const u8, restore: []const u8 } = blk: {
    if (builtin.cpu.arch != .x86_64) break :blk .{ .save = "", .restore = "" };
    @setEvalBranchQuota(200_000);
    const has = std.Target.x86.featureSetHas;
    const fs = builtin.cpu.features;
    const avx512 = has(fs, .avx512f);
    const count: usize = if (avx512) 32 else 16;
    const width: usize = if (avx512) 64 else if (has(fs, .avx)) 32 else 16;
    const reg = if (avx512) "zmm" else if (width == 32) "ymm" else "xmm";
    const move = if (avx512) "vmovdqu64" else if (width == 32) "vmovdqu" else "movdqu";
    const masks: usize = if (avx512) 8 * 8 else 0;
    const kmove = if (has(fs, .avx512bw)) "kmovq" else "kmovw";
    const size = std.mem.alignForward(usize, count * width + masks, 64);
    var save: []const u8 = std.fmt.comptimePrint("\n subq ${d}, %%rsp\n", .{size});
    var restore: []const u8 = "\n";
    for (0..count) |i| {
        save = save ++ std.fmt.comptimePrint(" {s} %%{s}{d}, {d}(%%rsp)\n", .{ move, reg, i, i * width });
        restore = restore ++ std.fmt.comptimePrint(" {s} {d}(%%rsp), %%{s}{d}\n", .{ move, i * width, reg, i });
    }
    if (avx512) for (0..8) |i| {
        save = save ++ std.fmt.comptimePrint(" {s} %%k{d}, {d}(%%rsp)\n", .{ kmove, i, count * width + i * 8 });
        restore = restore ++ std.fmt.comptimePrint(" {s} {d}(%%rsp), %%k{d}\n", .{ kmove, count * width + i * 8, i });
    };
    break :blk .{ .save = save, .restore = restore };
};
// The scheduler, which runs tasks as fibers (`sched.zig`).
pub const sched = @import("sched.zig");
// Sockets and the HTTP server (`net.zig`).
pub const net = @import("net.zig");
pub const httpServe = net.serve;

// Tables (`table.zig`): `Table[T, n]` and `Slot[n]`.
const table_zig = @import("table.zig");
pub const Table = table_zig.Table;
pub const SlotOf = table_zig.Slot;
pub const slotOf = table_zig.slotOf;

// Float formatting and parsing (`fp/fp.zig`): Zig's coming
// `std.fmt.float`, vendored until Rig's Zig ships it.
pub const fp = @import("fp/fp.zig");

// The table behind `Map` and `Set` (`ordered.zig`): the built-ins
// `OrderedMap[K, V]` and `OrderedSet[K]`.
const ordered_zig = @import("ordered.zig");
pub const OrderedMap = ordered_zig.OrderedMap;
pub const OrderedSet = ordered_zig.OrderedSet;

// The table behind `HashMap` and `HashSet` (`unordered.zig`): the
// built-ins `UnorderedMap[K, V]` and `UnorderedSet[K]`.
const unordered_zig = @import("unordered.zig");
pub const UnorderedMap = unordered_zig.UnorderedMap;
pub const UnorderedSet = unordered_zig.UnorderedSet;
/// Its hashes, which std.shared's table (std/shared.zig) takes too: the
/// text hash, and the multiplier of the integer hash.
pub const textHash = unordered_zig.textHash;
pub const int_hash_mul = unordered_zig.int_mul;

test {
    _ = sched;
    _ = net;
    _ = split;
    _ = fast_alloc;
    _ = ordered_zig;
    _ = unordered_zig;
    _ = table_zig;
    _ = fp;
}

// -----------------------------------------------------------------------------
// Optionals
// -----------------------------------------------------------------------------

// Rig's `T?` is `Opt(T)`: Zig's `?T`, or a struct that declares
// `__rig_optional`, its payload type, and holds the payload its own way.
// An object with a niche, bytes that no value of it holds (`nicheOf`),
// holds `none` there (`Niche`), so its optional is the size of the
// object and its test one compare; so does an optional of such an
// optional while a value is left free. Every operation on a `T?` whose
// representation may differ from `?T` goes through `some`, `somePtr`,
// and `pack`, which are the identity on a `?T`: Zig rejects `orelse`,
// `null`, and a payload where a struct optional goes, so an operation
// that skips them fails to compile. Under `RIG_STRICT_OPTIONALS`, every
// object and payload enum declares `__rig_strict_optional`, and its optional (and an
// optional of that) is a `Strict` wrapper, so the whole suite checks
// that emit and this file route every such operation, niche or not.

/// The Zig type of Rig's `T?`.
pub fn Opt(comptime T: type) type {
    // An object that names its none (`none id == 0`) holds it for
    // `none`, under `RIG_STRICT_OPTIONALS` too: its optional is the size
    // of the object, which the object asserts.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, decl(.none_field))) return Niche(T, nicheOf(T).?);
    if (comptime (@typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union") and @hasDecl(T, decl(.strict_optional))) return Strict(T);
    // An object with a niche (`nicheOf`) holds `none` there, and so does
    // an optional of one, with the next value. Only an object the emitter
    // writes (`__rig_name`) and its optionals: every optional of one goes
    // through the helpers (`sema.optionalRouted`), so no `?T` of it is
    // written anywhere else. A `String?`, `Bool?`, or enum's is Zig's.
    if (comptime @typeInfo(T) == .@"struct" and (@hasDecl(T, decl(.name)) or @hasDecl(T, "__rig_niche"))) {
        if (comptime nicheOf(T)) |n| return Niche(T, n);
        // A 64-bit word keeps the four-byte alignment its halves had.
        if (comptime wordHeld(T)) return WordOpt(T);
    }
    // A box's (`^T?`) and a weak handle's (`~T?`) hold `none` as the
    // null address, a pointer's size, as a `*T?` does; every optional of
    // one goes through the helpers too.
    if (comptime @typeInfo(T) == .@"struct" and (@hasDecl(T, "__rig_box") or @hasDecl(T, "__rig_weak"))) return Niche(T, nicheOf(T).?);
    return ?T;
}

/// Where a value of some type has bytes that no value of it holds: a
/// `Word` at `offset` that never holds `value` (nor the `spare - 1`
/// values after it), so `none` can be written there.
pub const NicheAt = struct {
    offset: usize,
    Word: type,
    value: comptime_int,
    spare: comptime_int,

    fn at(comptime n: NicheAt, comptime offset: usize) NicheAt {
        return .{ .offset = n.offset + offset, .Word = n.Word, .value = n.value, .spare = n.spare };
    }
};

/// `T`'s niche, or null: a non-null pointer (a handle, a box, a String's
/// or List's buffer, a slice, a function), a `Bool`'s byte, a plain
/// enum's spare tag values, or a field's or element's niche. Of a
/// struct's fields, the one with the most spare values, then the first.
/// A field's type or default names an optional outside any function, so
/// this sets the budget an emitted function does (`eval_quota`): its
/// loops pass once per variant and field, and an enum may have thousands.
pub fn nicheOf(comptime T: type) ?NicheAt {
    @setEvalBranchQuota(eval_quota);
    return switch (@typeInfo(T)) {
        .pointer => |p| if (p.attrs.@"allowzero" or p.size == .c) null else .{ .offset = 0, .Word = usize, .value = 0, .spare = 1 },
        .bool => .{ .offset = 0, .Word = u8, .value = 2, .spare = 254 },
        .@"enum" => |e| enumNiche(T, e),
        .array => |a| if (a.len == 0) null else nicheOf(a.child),
        .@"struct" => |s| blk: {
            if (s.layout == .@"packed") break :blk null;
            if (@hasDecl(T, decl(.none_field))) break :blk namedNiche(T);
            // A niche optional's own niche is the next value free in its
            // payload's (`T??`, or a `T?` field).
            if (@hasDecl(T, "__rig_niche")) {
                const n: NicheAt = T.__rig_niche;
                break :blk if (n.spare > 1) .{ .offset = n.offset, .Word = n.Word, .value = n.value + 1, .spare = n.spare - 1 } else null;
            }
            var best: ?NicheAt = null;
            for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
                if (attrs.@"comptime" or @sizeOf(F) == 0) continue;
                const n = nicheOf(F) orelse continue;
                if (best == null or n.spare > best.?.spare) best = n.at(@offsetOf(T, name));
            }
            break :blk best;
        },
        else => null,
    };
}

/// The niche of an object that names its none (`none id == 0`): its
/// field, read as its integer or its enum's tag, holding the value
/// named, which no value of the object holds (`notNone`).
fn namedNiche(comptime T: type) NicheAt {
    const F = @FieldType(T, T.__rig_none_field);
    const none: F = T.__rig_none;
    const offset = @offsetOf(T, T.__rig_none_field);
    return switch (@typeInfo(F)) {
        .int => .{ .offset = offset, .Word = F, .value = none, .spare = 1 },
        .@"enum" => |e| .{ .offset = offset, .Word = e.tag_type, .value = @backingInt(none), .spare = 1 },
        // An enum with a variant written `a()`, and a generic one, is a
        // union none of whose variants holds a thing: its tag alone.
        .@"union" => |u| blk: {
            const Tag = u.tag_type.?;
            if (@sizeOf(F) != @sizeOf(Tag)) @compileError("rig: an object names its none by an integer or a plain enum");
            break :blk .{ .offset = offset, .Word = @typeInfo(Tag).@"enum".tag_type, .value = @backingInt(std.meta.activeTag(none)), .spare = 1 };
        },
        else => @compileError("rig: an object names its none by an integer or a plain enum"),
    };
}

/// A plain enum's niche: the tag values above its largest, up to the
/// top of the bytes that hold it (an enum is stored zero-extended).
fn enumNiche(comptime T: type, comptime e: std.lang.Type.Enum) ?NicheAt {
    if (e.mode != .exhaustive or @sizeOf(T) == 0) return null;
    if (@typeInfo(e.tag_type).int.signedness == .signed) return null;
    const Word = @Int(.unsigned, @sizeOf(T) * 8);
    var top: comptime_int = 0;
    for (e.field_values) |v| top = @max(top, v + 1);
    const room = std.math.maxInt(Word) + 1 - top;
    return if (room > 0) .{ .offset = 0, .Word = Word, .value = top, .spare = @min(room, 1 << 16) } else null;
}

/// `T?` for a `T` with a niche `n`: a `T`'s bytes, holding `n.value` in
/// the niche for `none`, so the optional is the size of a `T` and its
/// test is one compare. The bytes are no `T` while they hold `none`, so
/// they are held as bytes, and read as a `T` only past that test.
fn Niche(comptime T: type, comptime n: NicheAt) type {
    return struct {
        bytes: [@sizeOf(T)]u8 align(@alignOf(T)),

        const Self = @This();
        pub const __rig_optional = T;
        pub const __rig_niche = n;

        inline fn word(bytes: *const [@sizeOf(T)]u8) n.Word {
            return @as(*const n.Word, @ptrCast(@alignCast(bytes[n.offset..][0..@sizeOf(n.Word)]))).*;
        }

        pub inline fn unwrap(o: Self) ?T {
            return if (word(&o.bytes) == n.value) null else @as(*const T, @ptrCast(&o.bytes)).*;
        }

        pub inline fn unwrapPtr(p: anytype) ?(if (@typeInfo(@TypeOf(p)).pointer.attrs.@"const") *const T else *T) {
            return if (word(&p.bytes) == n.value) null else @ptrCast(&p.bytes);
        }

        pub inline fn wrap(x: ?T) Self {
            var o = uninit(Self);
            if (x) |v| {
                @as(*T, @ptrCast(&o.bytes)).* = v;
            } else {
                @as(*n.Word, @ptrCast(@alignCast(o.bytes[n.offset..][0..@sizeOf(n.Word)]))).* = n.value;
            }
            return o;
        }
    };
}

/// `x`, a `T` just made, checked not to hold the value that is `T`'s
/// none (`none id == 0`): a run-time value its constructor is given may
/// be it.
pub inline fn notNone(comptime T: type, comptime why: []const u8, x: T) T {
    const held = @field(x, T.__rig_none_field);
    const is_none = if (@typeInfo(@TypeOf(held)) == .@"union") std.meta.activeTag(held) == std.meta.activeTag(@as(@TypeOf(held), T.__rig_none)) else held == T.__rig_none;
    if (is_none) noneHeld(why);
    return x;
}

noinline fn noneHeld(comptime why: []const u8) noreturn {
    @branchHint(.cold);
    @panic(why);
}

/// `T?` held beside a flag, for an object under `RIG_STRICT_OPTIONALS`:
/// the same values as `?T`, in a type Zig never lifts a `T` into.
fn Strict(comptime T: type) type {
    return struct {
        has: bool,
        payload: T,

        pub const __rig_optional = T;
        // An optional of it is held this way too (`(T?)?`).
        pub const __rig_strict_optional = {};

        pub inline fn unwrap(o: @This()) ?T {
            return if (o.has) o.payload else null;
        }

        pub inline fn unwrapPtr(p: anytype) ?@TypeOf(&p.payload) {
            return if (p.has) &p.payload else null;
        }

        pub inline fn wrap(x: ?T) @This() {
            return if (x) |v| .{ .has = true, .payload = v } else .{ .has = false, .payload = undefined };
        }
    };
}

/// The alignment a container holds a `T` at where it may hold it at four
/// bytes: an object held as one 64-bit word (a packed struct of a
/// word-sized object, `Repr.word_sized`) keeps the four-byte alignment of
/// the two halves it holds; any other `T`, its own.
pub fn wordAlign(comptime T: type) comptime_int {
    if (comptime wordHeld(T)) return 4;
    return @alignOf(T);
}

/// The Zig type of a write view `!T`: `*T`, but for an object held as one
/// 64-bit word, a pointer at the four-byte alignment containers hold it
/// at (`wordAlign`). Zig's pointer types differ by any alignment written,
/// so it is written only where it differs.
pub fn WritePtr(comptime T: type) type {
    return if (wordAlign(T) == @alignOf(T)) *T else *align(4) T;
}

/// `T?` for an object held as one 64-bit word (`Repr.word_sized`, a packed
/// struct) with no niche: the word at four-byte alignment beside a flag,
/// twelve bytes, as the optional of the two 32-bit halves it holds would
/// be. No write view reaches the word inside one
/// (`program.decideWords`), so no pointer to it is taken at that
/// alignment where a `*T` goes.
fn WordOpt(comptime T: type) type {
    return struct {
        payload: T align(4),
        has: bool,

        pub const __rig_optional = T;
        /// What `unwrapPtr` gives, by the pointer it is given.
        pub const payload_ptr = *align(4) T;
        pub const payload_const_ptr = *align(4) const T;

        pub inline fn unwrap(o: @This()) ?T {
            return if (o.has) o.payload else null;
        }

        pub inline fn unwrapPtr(p: anytype) ?(if (@typeInfo(@TypeOf(p)).pointer.attrs.@"const") payload_const_ptr else payload_ptr) {
            return if (p.has) &p.payload else null;
        }

        pub inline fn wrap(x: ?T) @This() {
            return if (x) |v| .{ .payload = v, .has = true } else .{ .payload = @bitCast(@as(@typeInfo(T).@"struct".backing_integer.?, 0)), .has = false };
        }
    };
}

/// Whether `O` is a Rig optional held as a struct (`Opt`).
fn isOptStruct(comptime O: type) bool {
    return @typeInfo(O) == .@"struct" and @hasDecl(O, "__rig_optional");
}

/// Whether `O` is a Rig optional: Zig's `?T`, or a struct one.
fn isOptional(comptime O: type) bool {
    return @typeInfo(O) == .optional or isOptStruct(O);
}

/// The `T` of an optional type `O`.
pub fn Payload(comptime O: type) type {
    return if (comptime isOptStruct(O)) O.__rig_optional else @typeInfo(O).optional.child;
}

/// `x`, a `T?`, as Zig's `?T`: what `if x as v`, `while x as v`, `??`,
/// `?`, and `== none` test.
pub inline fn some(x: anytype) ?Payload(@TypeOf(x)) {
    if (comptime isOptStruct(@TypeOf(x))) return x.unwrap();
    return x;
}

/// The address of the value inside the optional `p` points to, or null:
/// what a `|*v|` capture binds.
pub inline fn somePtr(p: anytype) ?PayloadPtr(@TypeOf(p)) {
    const O = @typeInfo(@TypeOf(p)).pointer.child;
    if (comptime isOptStruct(O)) return O.unwrapPtr(p);
    return if (p.*) |*v| v else null;
}

fn PayloadPtr(comptime P: type) type {
    const info = @typeInfo(P).pointer;
    // An optional held beside a flag points into its `payload` field, at
    // that field's alignment (`WordOpt`).
    if (comptime isOptStruct(info.child) and @hasDecl(info.child, "payload_ptr")) return if (info.attrs.@"const") info.child.payload_const_ptr else info.child.payload_ptr;
    return if (info.attrs.@"const") *const Payload(info.child) else *Payload(info.child);
}

/// Zig's `?T` as the `T?` of type `O`, the inverse of `some`: what a
/// `T`, `none`, or an optional-valued `??` is where a `T?` goes.
pub inline fn pack(comptime O: type, x: ?Payload(O)) O {
    if (comptime isOptStruct(O)) return O.wrap(x);
    if (comptime OneStore(O) != void) return packOneStore(O, x);
    if (comptime FlagNone(O)) if (x == null and !@inComptime()) return flagNone(O);
    return x;
}

/// A value of `T` whose bytes are undefined, which a safe build leaves
/// as they are rather than fill with 0xaa: for bytes nothing reads before
/// they are written, the payload of a `none` (`Niche.wrap`) and the place
/// a result goes out through (`outPlace`). A fill there is a store of
/// each byte on every call.
pub inline fn uninit(comptime T: type) T {
    @setRuntimeSafety(false);
    var x: T = undefined;
    _ = &x;
    return x;
}

/// The caller's place for the value of a `T?` result that goes out
/// through it (`sema.TableEntry` `result_out`), which the entry writes
/// only when there is one.
pub inline fn outPlace(comptime O: type) Payload(O) {
    return uninit(Payload(O));
}

/// The table entry's side of a result through the caller's place: `x`'s
/// value written to `out`, when there is one, and whether there was. A
/// struct optional's value is copied from where it holds it
/// (`unwrapPtr`), not through a `?T` made on the way.
pub inline fn someOut(x: anytype, out: *Payload(@TypeOf(x))) bool {
    const O = @TypeOf(x);
    if (comptime isOptStruct(O)) {
        const p = O.unwrapPtr(&x) orelse return false;
        out.* = p.*;
        return true;
    }
    if (x) |v| {
        out.* = v;
        return true;
    }
    return false;
}

/// The caller's side: the `O` the entry gave, `has` its flag and `out`
/// the place it wrote the value to when there is one.
pub inline fn packOut(comptime O: type, has: bool, out: *const Payload(O)) O {
    return pack(O, if (has) out.* else null);
}

// A flag optional in one store. Zig's `?T`, for a `T` with no spare
// value, is the payload's bytes followed by a flag byte. Written field by
// field, as Zig writes it, the payload store and the flag store cannot be
// forwarded to a later load of the whole word, which on x86 then waits
// for both to reach the cache. So `pack` writes such a `?T` as one
// integer store of its full width when that width is 2, 4, or 8 bytes:
// the payload's bytes, then the flag byte 1 (none is all zero), on a
// little-endian target. The type and its layout stay Zig's `?T`.

/// The unsigned integer as wide as `O` when `pack` writes `O` in one
/// store, else `void`.
fn OneStore(comptime O: type) type {
    if (@typeInfo(O) != .optional) return void;
    const T = @typeInfo(O).optional.child;
    switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum", .array, .@"struct", .@"union", .vector => {},
        else => return void,
    }
    // A pointer's optional has no flag: none is address 0.
    if (@sizeOf(T) == 0 or @sizeOf(O) == @sizeOf(T)) return void;
    if (builtin.cpu.arch.endian() != .little) return void;
    return switch (@sizeOf(O)) {
        2 => u16,
        4 => u32,
        8 => u64,
        else => void,
    };
}

/// Whether `none` of the Zig optional `O` is written by its flag alone
/// (`flagNone`): a `?T` with a flag byte after a `T` too large for one
/// store (`OneStore`). Zig writes a `null` of `?T` as every byte of it
/// zero, a store for each 16 bytes of `T`; its flag alone is one.
fn FlagNone(comptime O: type) bool {
    if (@typeInfo(O) != .optional) return false;
    const T = @typeInfo(O).optional.child;
    switch (@typeInfo(T)) {
        .array, .@"struct", .@"union" => {},
        else => return false,
    }
    return @sizeOf(O) > 16 and @sizeOf(O) > @sizeOf(T);
}

/// `none` of the Zig optional `O`, its flag byte (just past its `T`,
/// as `OneStore` reads it) zero and its `T` bytes left as they are:
/// nothing reads a `none`'s payload.
inline fn flagNone(comptime O: type) O {
    var o = uninit(O);
    @as(*[@sizeOf(O)]u8, @ptrCast(&o))[@sizeOf(Payload(O))] = 0;
    return o;
}

inline fn packOneStore(comptime O: type, x: ?Payload(O)) O {
    if (@inComptime()) return x;
    const W = OneStore(O);
    const T = Payload(O);
    var word: W = 0;
    if (x) |v| {
        @as(*align(1) T, @ptrCast(&word)).* = v;
        word |= @as(W, 1) << (8 * @sizeOf(T));
    }
    var o: O = undefined;
    @as(*align(@alignOf(O)) W, @ptrCast(&o)).* = word;
    return o;
}

// -----------------------------------------------------------------------------
// Dropping values
// -----------------------------------------------------------------------------

/// True when `T` is `*Shared(U)` for some `U`.
fn isShared(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .one and
            @typeInfo(p.child) == .@"struct" and
            @hasDecl(p.child, "__rig_shared"),
        else => false,
    };
}

/// The answer to `$plain` of a type parameter's associated type,
/// `question` by the API that declares it (`.@"Mk.Item"`), as a generic
/// takes it (`Emitter.writePlainType`). Each question has a type of its
/// own, so Zig refuses the answer to another in its place.
pub fn PlainOf(comptime question: @EnumLiteral()) type {
    return struct {
        yes: bool,

        pub const asks = question;
    };
}

/// Stop the build unless witness `W` is a table of type `T` for the API
/// `api` (`.@"lib.Shape"`): it says whose it is and of which APIs, its own
/// and each that one builds on. A generic checks each that it takes, so a
/// call that hands on another table, or two in each other's place, never
/// builds (`Emitter.writeTableCheck`).
pub fn isTable(comptime T: type, comptime W: type, comptime api: @EnumLiteral()) void {
    if (comptime tableFault(T, W, api)) |what| @compileError("internal error: " ++ what ++ "; please report it");
}

/// Why `W` is no table of type `T` for `api`; null when it is one.
fn tableFault(comptime T: type, comptime W: type, comptime api: @EnumLiteral()) ?[]const u8 {
    if (W.__rig_table_for != T) return "a table of `" ++ @typeName(W.__rig_table_for) ++ "` where one of `" ++ @typeName(T) ++ "` is taken";
    inline for (W.__rig_table_of) |a| if (a == api) return null;
    return "a table that is not of `" ++ @tagName(api) ++ "` where one is taken";
}

test "a table is taken only for its own type and APIs" {
    const One = struct {
        pub const __rig_table_for = u8;
        pub const __rig_table_of = .{ .Mk, .@"lib.Mk" };
    };
    try std.testing.expect(comptime tableFault(u8, One, .Mk) == null);
    try std.testing.expect(comptime tableFault(u8, One, .@"lib.Mk") == null);
    try std.testing.expectEqualStrings("a table of `u8` where one of `u16` is taken", comptime tableFault(u16, One, .Mk).?);
    try std.testing.expectEqualStrings("a table that is not of `Mj` where one is taken", comptime tableFault(u8, One, .Mj).?);
}

/// The compiler's classification of a type the program declares, which
/// the emitted type carries as `__rig_repr` (`Emitter.emitRepr`): the
/// runtime's mirrors of the compiler's classifiers (`needsDrop`,
/// `ReadView`, `table.fillsWithZeros`, `Opt`) read it rather than walk the
/// type again. A generic type's instances differ in what drops and how a
/// read view holds them, so its marker leaves those null, and the mirrors
/// walk each instance; Zig's own types and the runtime's carry none.
pub const Repr = struct {
    /// Dropping one releases something (`sema.typeHasDropGlue`).
    drops: ?bool = null,
    /// A read view of one is a copy (`sema.viewByValue`).
    copied: ?bool = null,
    /// `T()` is all zero bytes and owns nothing, so a table of them is
    /// reserved as zeros (`sema.tableFill`).
    zeros: bool = false,
    /// A word-sized object (`sema.wordBits`): its read views copy it, and
    /// held as one word it keeps its halves' alignment.
    word_sized: bool = false,
    /// An enum of one word (`sema.isWordEnum`): the checker lets a
    /// `*Cell` of it go to other tasks, so the Cell is atomic (`isWord`).
    one_word: bool = false,
};

/// The `Repr` `T` carries, or null for a type that carries none.
pub fn reprOf(comptime T: type) ?Repr {
    return switch (@typeInfo(T)) {
        .@"struct", .@"enum", .@"union" => if (@hasDecl(T, decl(.repr))) T.__rig_repr else null,
        else => null,
    };
}

/// Whether `T` is an object held as one 64-bit word that keeps the
/// four-byte alignment its halves had (`Repr.word_sized`).
fn wordHeld(comptime T: type) bool {
    const r = reprOf(T) orelse return false;
    return r.word_sized and @typeInfo(T).@"struct".layout == .@"packed" and @alignOf(T) > 4;
}

/// True when dropping a `T` releases anything. A type owns resources
/// when it declares `__rig_drop`, is a strong handle, or (for structs,
/// tagged unions, arrays, and optionals) contains something that does.
/// The mirror of sema's `typeHasDropGlue` for a Zig type: a unique type
/// that needs no cleanup drops nothing. It walks every type `T` holds by
/// value, which may nest hundreds deep, so it sets the budget an emitted
/// function does (`eval_quota`).
pub fn needsDrop(comptime T: type) bool {
    @setEvalBranchQuota(eval_quota);
    if (comptime reprOf(T)) |r| if (r.drops) |d| return d;
    if (comptime isOptStruct(T)) return needsDrop(Payload(T));
    return switch (@typeInfo(T)) {
        .pointer => isShared(T),
        .optional => |o| needsDrop(o.child),
        .error_union => |e| needsDrop(e.payload),
        .array => |a| needsDrop(a.child),
        .@"struct" => |s| blk: {
            if (@hasDecl(T, decl(.drop))) break :blk true;
            inline for (s.field_types) |F| if (needsDrop(F)) break :blk true;
            break :blk false;
        },
        .@"union" => |u| blk: {
            if (@hasDecl(T, decl(.drop))) break :blk true;
            if (u.tag_type == null) break :blk false;
            inline for (u.field_types) |F| if (needsDrop(F)) break :blk true;
            break :blk false;
        },
        .@"enum", .@"opaque" => @hasDecl(T, decl(.drop)),
        else => false,
    };
}

/// How a read view `?T` is held: a copy of a scalar or a view (a
/// number, `Bool`, a vector, a plain enum, an error of a set without
/// fields, a slice or `?String`, a function, or an optional of one), a
/// pointer to anything else (an `ErrorValue` among them), and
/// for a `String` its bytes, the one text view, `?String`. The
/// emitter decides this itself for a known `T` (`sema.viewByValue`), by
/// the same rule, and uses this in a generic type, where `T` depends on
/// the type arguments. A type argument never holds a Cell (a Cell lives
/// only behind a shared handle), so the pointer is read-only.
pub fn ReadView(comptime T: type) type {
    if (T == String) return []const u8;
    return if (needsDrop(T) or !copiedByReadView(T)) *const T else T;
}

/// The read view a method's `?@` takes of the value `p` points to: the
/// pointer, or a copy where a read view copies (`ReadView`).
pub inline fn viewOf(comptime T: type, p: anytype) ReadView(T) {
    return if (comptime ReadView(T) == *const T) p else p.*;
}

/// The self a witness's method `f` takes (docs/design/apis.md, Stage 3,
/// "Lowering"), from `recv`, the address of self or of a view of
/// it: the pointer, or the value where `f` takes self by value, as Zig's
/// method call would give it (`W.area(rig.selfArg(W.area, &x))`). A read
/// view held as a copy (`ReadView`) is given as it is.
pub inline fn selfArg(comptime f: anytype, recv: anytype) @typeInfo(@TypeOf(f)).@"fn".param_types[0].? {
    const P = @TypeOf(recv);
    if (comptime @typeInfo(P) != .pointer or P == []const u8) return recv;
    const Ptr = if (@typeInfo(@typeInfo(P).pointer.child) == .pointer) @typeInfo(P).pointer.child else P;
    const ptr: Ptr = if (Ptr == P) recv else recv.*;
    const Self = @typeInfo(@TypeOf(f)).@"fn".param_types[0].?;
    // A `String`'s read view is its bytes, the one text view.
    if (comptime Self == []const u8 and @typeInfo(Ptr) == .pointer and @typeInfo(Ptr).pointer.size == .one and @typeInfo(Ptr).pointer.child == String) return ptr.bytes();
    if (comptime @typeInfo(Self) == .pointer) return ptr;
    return ptr.*;
}

/// An API object held as a view (docs/design/apis.md, Stage 4): `?{Shape}`
/// is `ApiView(__rig_table_Shape, .read)` and `!{Shape}` the `.write`
/// one, the address of a value of the hidden type and the table of that
/// type's methods for the API (`__rig_table_Shape_of(T, W)`, one per API
/// and type). Two words, passed by value, as a callable view is (`FnRef`).
/// A read view's address is a `*const`; a write view gives a read view
/// (`read`), as `!T` gives `?T`.
/// `builtins` are the built-in APIs its braces name after its API, as
/// they spell them, `" + Print"`, which only `typeName` reads. A view
/// names only the crossing bound its form uses (`sema.formBraces`), so
/// the view a box `^{Shape + Sends}` gives, `?{Shape}`, is the one a
/// parameter of that type takes.
pub fn ApiView(comptime Entries: type, comptime form: ApiForm, comptime builtins: []const u8) type {
    return ApiViewOf(Entries, form, withoutBound(builtins, if (form == .read) " + Sends" else " + Syncs"));
}

/// `builtins` less `bound`, as a value equal to the literal that spells
/// the rest, so that each spelling names one Zig type.
fn withoutBound(comptime builtins: []const u8, comptime bound: []const u8) []const u8 {
    comptime {
        const i = std.mem.find(u8, builtins, bound) orelse return builtins;
        const rest = (builtins[0..i] ++ builtins[i + bound.len ..]).* ++ [_:0]u8{};
        return &rest;
    }
}

fn ApiViewOf(comptime Entries: type, comptime form: ApiForm, comptime builtins: []const u8) type {
    return struct {
        ptr: if (form == .read) *const anyopaque else *anyopaque,
        vt: *const Entries,

        /// Its sigil and braces, for `typeName`.
        pub const __rig_api_object = .{ if (form == .read) "?" else "!", Entries, builtins };

        /// The read view a write view gives.
        pub fn read(self: @This()) ApiView(Entries, .read, builtins) {
            return .{ .ptr = self.ptr, .vt = self.vt };
        }

        /// The hidden value, printed through the table as it prints in
        /// the object's place (`top`): the checker lets only an object
        /// whose braces or API name `Print` be printed.
        pub fn __rig_print(self: @This(), w: *std.Io.Writer, top: bool) std.Io.Writer.Error!void {
            return self.vt.__rig_print(self.ptr, w, top);
        }
    };
}

/// How an API object views its value: to read or to write.
pub const ApiForm = enum { read, write };

/// `^{Shape}`, an API object held in a box (docs/design/apis.md, Stage
/// 4): the address of a value of the hidden type, in the allocation the
/// `^T` it was made of held, and the table of that type's methods for the
/// API. It moves, never copies; dropping it drops the value through the
/// table and frees its memory, deep chains through `drop_queue` as boxes
/// do.
pub fn ApiBox(comptime Entries: type, comptime builtins: []const u8) type {
    return struct {
        ptr: *anyopaque,
        vt: *const Entries,

        const Self = @This();
        /// Printed as the value it holds, through its table.
        pub const __rig_api_box = {};
        /// Its sigil and braces, for `typeName` (`ApiView`).
        pub const __rig_api_object = .{ "^", Entries, builtins };

        /// The box `b` of a `T`, its value's type erased: its allocation
        /// kept, nothing allocated.
        pub fn of(comptime T: type, b: Box(T), vt: *const Entries) Self {
            return .{ .ptr = @ptrCast(b.value), .vt = vt };
        }

        /// `of` an optional box: none stays none.
        pub fn ofSome(comptime T: type, b: anytype, vt: *const Entries) ?Self {
            return of(T, some(b) orelse return null, vt);
        }

        /// The read view the box gives, `?{Shape}`.
        pub fn read(self: *const Self) ApiView(Entries, .read, builtins) {
            return .{ .ptr = self.ptr, .vt = self.vt };
        }

        /// The write view the box gives, `!{Shape}`.
        pub fn write(self: *Self) ApiView(Entries, .write, builtins) {
            return .{ .ptr = self.ptr, .vt = self.vt };
        }

        /// The hidden value, printed through the table as it prints in
        /// the object's place (`top`): the checker lets only an object
        /// whose braces or API name `Print` be printed.
        pub fn __rig_print(self: *const Self, w: *std.Io.Writer, top: bool) std.Io.Writer.Error!void {
            return self.vt.__rig_print(self.ptr, w, top);
        }

        /// `+b`: a new box of a clone of the value, through the table: the
        /// checker lets only an object whose braces or API name `Clone`
        /// be cloned.
        pub fn clone(self: *const Self) Self {
            return .{ .ptr = self.vt.__rig_clone(self.ptr), .vt = self.vt };
        }

        pub fn __rig_drop(self: *Self) void {
            releaseNested(self.ptr, self.vt.__rig_drop);
        }
    };
}

/// `*{Shape}`, a counted API object (docs/design/apis.md, Stage 5): the
/// address of a value of the hidden type inside the counted allocation a
/// `*T` or a `*Frozen[T]` made, and the table of that type's methods for
/// the API and that holding (`ApiHolding`). Its counts go through the
/// table, whose entries reach them from the value's address by the
/// allocation's layout; the last count's drop is the allocation's own
/// (`Counted.dropStrong`), deep chains through `drop_queue` as a `*T`'s
/// are, so the object itself queues nothing. It only reads: `read` gives
/// the `?{Shape}` it holds, the same two words.
pub fn ApiShared(comptime Entries: type, comptime builtins: []const u8) type {
    return struct {
        ptr: *anyopaque,
        vt: *const Entries,

        const Self = @This();
        /// Counted through its table (`cloneValue`).
        pub const __rig_api_shared = {};
        /// Its sigil and braces, for `typeName` (`ApiView`).
        pub const __rig_api_object = .{ "*", Entries, builtins };

        /// The counted handle `h`, a `*Shared(T)` or a `*Frozen(T)`, its
        /// value's type erased: its allocation and its count kept.
        pub fn of(h: anytype, vt: *const Entries) Self {
            return .{ .ptr = @ptrCast(&h.value), .vt = vt };
        }

        /// `of` an optional handle: none stays none.
        pub fn ofSome(h: anytype, vt: *const Entries) ?Self {
            return of(some(h) orelse return null, vt);
        }

        /// The read view the handle gives, `?{Shape}`.
        pub fn read(self: *const Self) ApiView(Entries, .read, builtins) {
            return .{ .ptr = self.ptr, .vt = self.vt };
        }

        /// `+s`: a new count of the same allocation.
        pub fn cloneStrong(self: Self) Self {
            return .{ .ptr = self.vt.__rig_clone(self.ptr), .vt = self.vt };
        }

        /// A count given back; the last drops the value.
        pub fn dropStrong(self: Self) void {
            self.vt.__rig_drop(self.ptr);
        }

        /// `~s`: a weak handle of the same allocation.
        pub fn weakRef(self: Self) ApiWeak(Entries, builtins) {
            self.vt.__rig_weak(self.ptr);
            return .{ .ptr = self.ptr, .vt = self.vt };
        }

        /// The hidden value, printed through the table as it prints in
        /// the object's place (`top`): the checker lets only an object
        /// whose braces or API name `Print` be printed.
        pub fn __rig_print(self: *const Self, w: *std.Io.Writer, top: bool) std.Io.Writer.Error!void {
            return self.vt.__rig_print(self.ptr, w, top);
        }

        pub fn __rig_drop(self: *Self) void {
            self.dropStrong();
        }
    };
}

/// `~{Shape}`, the weak handle of a `*{Shape}` that does not sync
/// (docs/design/apis.md, Stage 5): the value's address and its table, as
/// the `*{Shape}` it was made of held them. The allocation outlives the
/// value while a weak handle remains, so the address stays one the
/// table's entries reach the counts from.
pub fn ApiWeak(comptime Entries: type, comptime builtins: []const u8) type {
    return struct {
        ptr: *anyopaque,
        vt: *const Entries,

        const Self = @This();
        /// Counted through its table (`cloneValue`).
        pub const __rig_api_weak = {};
        /// Its sigil and braces, for `typeName` (`ApiView`).
        pub const __rig_api_object = .{ "~", Entries, builtins };

        /// `+w`: another weak handle.
        pub fn cloneWeak(self: Self) Self {
            self.vt.__rig_weak(self.ptr);
            return self;
        }

        pub fn dropWeak(self: Self) void {
            self.vt.__rig_weak_drop(self.ptr);
        }

        /// `*w`: a new count, or null once the value has been dropped.
        pub fn upgrade(self: Self) ?ApiShared(Entries, builtins) {
            if (!self.vt.__rig_upgrade(self.ptr)) return null;
            return .{ .ptr = self.ptr, .vt = self.vt };
        }

        /// Whether the value lives, as a `~T` prints it, wherever it is: a
        /// count taken and given back, never the last.
        pub fn __rig_print(self: Self, w: *std.Io.Writer, _: bool) std.Io.Writer.Error!void {
            const alive = self.vt.__rig_upgrade(self.ptr);
            if (alive) self.vt.__rig_drop(self.ptr);
            try w.writeAll(if (alive) "~(alive)" else "~(gone)");
        }

        pub fn __rig_drop(self: *Self) void {
            self.dropWeak();
        }
    };
}

/// How an API object's value is held, which picks its table's drop,
/// clone, and weak entries (`__rig_table_Shape_of(T, W, holding)`): in a
/// box's allocation (a view's table is a box's), in a `*T`'s counted one,
/// or in a frozen value's, counted atomically.
pub const ApiHolding = enum { box, counted, frozen };

/// The counted allocation an API object of holding `h` sits in, for a
/// value of type `T`.
fn HeldIn(comptime T: type, comptime h: ApiHolding) type {
    return switch (h) {
        .box => @compileError("a box is not counted"),
        .counted => Shared(T),
        .frozen => Frozen(T),
    };
}

/// The counted allocation around the value of type `T` at `ptr`, which
/// is aligned as the allocation is, however small `T`'s own alignment
/// (an enum's, or an object of no fields).
inline fn heldAt(comptime T: type, comptime h: ApiHolding, ptr: *anyopaque) *HeldIn(T, h) {
    const value: *T = @ptrCast(@alignCast(ptr));
    return @alignCast(@fieldParentPtr("value", value));
}

/// The address a table's entry for a method that consumes self takes: of
/// the value in a box's allocation, which the entry takes out and frees
/// (`erasedTake`).
pub const ErasedOwn = *anyopaque;

/// A table's entry that drops the value of a box and frees its memory, or
/// gives a count back (`dropErased`).
pub const ErasedDrop = *const fn (*anyopaque) void;

/// A table's entry that clones the value of a box into a new allocation,
/// or adds a count (`cloneErased`).
pub const ErasedClone = *const fn (*anyopaque) *anyopaque;

/// A table's entry that adds or gives back a weak count (`weakErased`,
/// `weakDropErased`).
pub const ErasedWeak = *const fn (*anyopaque) void;

/// A table's entry that adds a count while the value lives, and says
/// whether it did (`upgradeErased`).
pub const ErasedUpgrade = *const fn (*anyopaque) bool;

/// The value of type `T` in a box's allocation at `ptr`, moved out; the
/// allocation is freed.
pub inline fn erasedTake(comptime T: type, ptr: *anyopaque) T {
    const p: *T = @ptrCast(@alignCast(ptr));
    const v = p.*;
    destroy(p);
    return v;
}

/// The table entry that drops the value of type `T` at `ptr` held as `h`:
/// a box's value, its memory freed (`ApiBox.__rig_drop`), or a count
/// given back, the last dropping the value (`ApiShared.dropStrong`).
pub fn dropErased(comptime T: type, comptime h: ApiHolding) ErasedDrop {
    return &struct {
        fn drop(ptr: *anyopaque) void {
            if (comptime h != .box) return heldAt(T, h, ptr).dropStrong();
            const p: *T = @ptrCast(@alignCast(ptr));
            dropElement(T, p);
            destroy(p);
        }
    }.drop;
}

/// The table entry that clones the value of type `T` at `ptr` held as
/// `h`: a box's value into a new allocation (`ApiBox.clone`), or a count
/// added (`ApiShared.cloneStrong`). A type `cloneValue` cannot clone gets
/// a box's entry no checked program reaches: its objects' braces name no
/// `Clone`.
pub fn cloneErased(comptime T: type, comptime h: ApiHolding) ErasedClone {
    return &struct {
        fn clone(ptr: *anyopaque) *anyopaque {
            if (comptime h != .box) return @ptrCast(&heldAt(T, h, ptr).cloneStrong().value);
            if (comptime !clonesErased(T)) unreachable;
            const p = create(T);
            p.* = cloneValue(@as(*const T, @ptrCast(@alignCast(ptr))));
            return @ptrCast(p);
        }
    }.clone;
}

/// The table entry that adds a weak count to the `*T`'s allocation of the
/// value of type `T` at `ptr` (`ApiShared.weakRef`, `ApiWeak.cloneWeak`).
/// Only a `*{A}` that does not sync has a weak handle, so another
/// holding's entry is one no checked program reaches.
pub fn weakErased(comptime T: type, comptime h: ApiHolding) ErasedWeak {
    return &struct {
        fn weak(ptr: *anyopaque) void {
            if (comptime h != .counted) unreachable;
            // Made from a live count, or copied from another weak handle
            // once the value may be gone.
            const w: Weak(T) = .{ .ptr = heldAt(T, h, ptr) };
            _ = w.cloneWeak();
        }
    }.weak;
}

/// The table entry that gives back a weak count of the value of type `T`
/// at `ptr`, the last freeing the allocation once the value is dropped
/// (`ApiWeak.dropWeak`).
pub fn weakDropErased(comptime T: type, comptime h: ApiHolding) ErasedWeak {
    return &struct {
        fn drop(ptr: *anyopaque) void {
            if (comptime h != .counted) unreachable;
            const w: Weak(T) = .{ .ptr = heldAt(T, h, ptr) };
            w.dropWeak();
        }
    }.drop;
}

/// The table entry that adds a count to the value of type `T` at `ptr`
/// while it lives (`ApiWeak.upgrade`): whether it did.
pub fn upgradeErased(comptime T: type, comptime h: ApiHolding) ErasedUpgrade {
    return &struct {
        fn upgrade(ptr: *anyopaque) bool {
            if (comptime h != .counted) unreachable;
            const w: Weak(T) = .{ .ptr = heldAt(T, h, ptr) };
            return w.upgrade() != null;
        }
    }.upgrade;
}

/// Whether `cloneValue` clones a `T`: what it reaches has no `drop` body
/// of its own. A box's or a List's elements are taken as cloning, since
/// they may hold the type they are in.
fn clonesErased(comptime T: type) bool {
    @setEvalBranchQuota(eval_quota);
    if (comptime !needsDrop(T)) return true;
    if (comptime isOptStruct(T)) return clonesErased(Payload(T));
    return switch (@typeInfo(T)) {
        .pointer => true,
        .optional => |o| clonesErased(o.child),
        .array => |a| clonesErased(a.child),
        .@"struct" => |s| blk: {
            if (@hasDecl(T, "__rig_string") or @hasDecl(T, "__rig_list") or @hasDecl(T, "__rig_ordered") or @hasDecl(T, "__rig_unordered") or @hasDecl(T, "__rig_error_value") or @hasDecl(T, "__rig_box") or @hasDecl(T, "__rig_weak") or @hasDecl(T, "__rig_api_box") or @hasDecl(T, "__rig_api_shared") or @hasDecl(T, "__rig_api_weak")) break :blk true;
            if (@hasDecl(T, decl(.drop))) break :blk false;
            inline for (s.field_types) |F| if (!clonesErased(F)) break :blk false;
            break :blk true;
        },
        .@"union" => |u| blk: {
            if (@hasDecl(T, decl(.drop))) break :blk false;
            inline for (u.field_types) |F| if (!clonesErased(F)) break :blk false;
            break :blk true;
        },
        else => false,
    };
}

/// The address an API object's table entry takes: of a value it reads,
/// or of one it writes.
pub const ErasedRead = *const anyopaque;
pub const ErasedWrite = *anyopaque;

/// A table's entry that prints the value (`printErased`), at the top
/// level or inside another value, as `writeValue`'s `top` says.
pub const ErasedPrint = *const fn (ErasedRead, *std.Io.Writer, bool) std.Io.Writer.Error!void;

/// The value of type `T` at `ptr`, the address an API object holds, as a
/// table entry for `T` reads or writes it.
pub inline fn erasedSelf(comptime P: type, ptr: anytype) P {
    return @ptrCast(@alignCast(ptr));
}

/// The table entry that prints the value of type `T` at `ptr`, as `print`
/// writes it in the object's place (`ApiView.__rig_print`).
pub fn printErased(comptime T: type) ErasedPrint {
    return &struct {
        fn print(ptr: *const anyopaque, w: *std.Io.Writer, top: bool) std.Io.Writer.Error!void {
            return writeValue(w, erasedSelf(*const T, ptr).*, top);
        }
    }.print;
}

/// The value a read view `?T` of plain data, or of a type parameter's
/// value, views, copied into `slot`, a local of the block that erases it
/// to an API object (`sema.Erasure.copy`): its address.
pub inline fn erasedCopy(comptime T: type, slot: *T, value: T) *T {
    slot.* = value;
    return slot;
}

/// Whether a witness's method `f` takes the slot a failure's fields go
/// in after its `n` parameters: a table's entry for a fallible method
/// takes one, as a callable view does, and passes it on only to a method
/// that takes it.
pub inline fn takesSlot(comptime f: anytype, comptime n: usize) bool {
    return @typeInfo(@TypeOf(f)).@"fn".param_types.len > n;
}

/// The item of iterator type `I`, a type with `next(!@) -> T?`: the `T`
/// its `next` gives (docs/design/apis.md, Stage 3, `Iter`), which a body
/// bounded by `Iter` names `I.Item`, as `sema.iterItem` reads it. The
/// optional is Zig's `?T` or a struct one (`Opt`), so its payload is
/// `Payload`'s, the one reading of either.
pub fn IterItem(comptime I: type) type {
    return Payload(@typeInfo(@TypeOf(I.next)).@"fn".return_type.?);
}

/// Whether type `T` gives `api` (`.own_eq`, `.own_hash`, `.own_order`,
/// `.own_print`) a meaning of its own: its header names the API and it
/// declares the method (docs/design/apis.md).
fn ownsApi(comptime T: type, comptime api: @import("names.zig").Decl) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => @hasDecl(T, decl(api)),
        else => false,
    };
}

fn copiedByReadView(comptime T: type) bool {
    if (comptime reprOf(T)) |r| if (r.copied) |c| return c;
    if (comptime isOptStruct(T)) return copiedByReadView(Payload(T));
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .comptime_int, .comptime_float, .error_set, .@"enum", .@"fn", .pointer, .vector => true,
        .optional => |o| copiedByReadView(o.child),
        // A read view of an API object is a view, as `sema.copiedByReadView`
        // says: its two words are passed as they are.
        .@"struct" => isWideMask(T) or isReadApiView(T),
        else => false,
    };
}

/// Whether `T` is a read view of an API object, `?{A}` (`ApiView`).
fn isReadApiView(comptime T: type) bool {
    return @hasDecl(T, "__rig_api_object") and std.mem.eql(u8, T.__rig_api_object[0], "?");
}

/// A read view of what `ptr` points to.
pub fn readView(ptr: anytype) ReadView(@TypeOf(ptr.*)) {
    if (comptime @TypeOf(ptr.*) == String) return ptr.bytes();
    return if (comptime ReadView(@TypeOf(ptr.*)) == @TypeOf(ptr.*)) ptr.* else ptr;
}

/// What a read view `?T` reaches: the `T`, and for a `String` its bytes,
/// which is all a read view of one holds.
fn Reached(comptime T: type) type {
    return if (T == String) []const u8 else T;
}

/// The `T` a read view `?T` reaches.
pub fn viewed(comptime T: type, view: ReadView(T)) Reached(T) {
    if (comptime T == String) return view;
    return if (comptime ReadView(T) == T) view else view.*;
}

/// The value inside the optional `O` a read view of it reaches, or
/// null: what `if o as x` and `while o as x` capture over a generic
/// view (`ReadView`). It is the address of the value inside where the
/// view is a pointer, and else the value, a copy that owns nothing;
/// `someViewedPtr` gives the address the binding holds from either.
pub inline fn someViewed(comptime O: type, view: ReadView(O)) ?SomeViewed(O) {
    if (comptime ReadView(O) == O) return some(view);
    return somePtr(view);
}

/// A read view of the value inside the optional `O` that a read view of
/// it reaches, or null: what `??` and `e?` give where they unwrap a
/// generic view (`ReadView`) through, one level, as a `ReadView` of the
/// value inside (a String's bytes for a `String`).
pub inline fn someView(comptime O: type, view: ReadView(O)) ?ReadView(Payload(O)) {
    const p = someViewed(O, view) orelse return null;
    if (comptime Payload(O) == String) return p.bytes();
    if (comptime ReadView(O) == O) return p;
    return viewOf(Payload(O), p);
}

fn SomeViewed(comptime O: type) type {
    return if (ReadView(O) == O) Payload(O) else *const Payload(O);
}

/// The address of the value inside an optional that `someViewed` gave,
/// held where `p` points: the value where it stands, or the capture's
/// copy of it.
pub inline fn someViewedPtr(comptime O: type, p: *const SomeViewed(O)) *const Payload(O) {
    return if (comptime ReadView(O) == O) p else p.*;
}

/// Fill hidden storage whose scope has ended with `0xAA` under the
/// sanitizer, so a view that outlives it reads garbage, not a stale
/// value; nothing otherwise.
pub fn poison(ptr: anytype) void {
    if (comptime !sanitize) return;
    @memset(std.mem.asBytes(ptr), 0xAA);
}

/// The `T` a read view `?T`, held where `view` points, reaches:
/// the value itself when the view is a pointer, else the view's copy.
pub fn viewedPtr(comptime T: type, view: *const ReadView(T)) *const Reached(T) {
    if (comptime T == String) return view;
    return if (comptime ReadView(T) == T) view else view.*;
}

/// `held`, an optional or a fallible view of a `T` that copies, with the
/// `T` the view holds (a view held by value) or points at copied out in
/// place of the view: what `a ?? b` and `a catch b` give where their
/// fallback is a `T`, not a view.
pub inline fn copiedOut(comptime T: type, held: anytype) CopiedOut(T, @TypeOf(held)) {
    return switch (@typeInfo(@TypeOf(held))) {
        .optional => if (held) |v| copiedView(T, v) else null,
        .error_union => if (held) |v| copiedView(T, v) else |err| err,
        else => @compileError("rig.copiedOut takes an optional or a fallible view"),
    };
}

fn CopiedOut(comptime T: type, comptime Held: type) type {
    return switch (@typeInfo(Held)) {
        .optional => ?T,
        .error_union => |e| e.error_set!T,
        else => T,
    };
}

fn copiedView(comptime T: type, view: anytype) T {
    return if (comptime @TypeOf(view) == T) view else view.*;
}

/// Release whatever `value` owns: a strong handle drops its count, a
/// type with `__rig_drop` runs it, and aggregates drop their parts.
/// Plain data is a no-op, decided at compile time.
pub fn dropElement(comptime T: type, value: *T) void {
    if (comptime !needsDrop(T)) return;
    if (comptime isOptStruct(T)) {
        if (somePtr(value)) |inner| dropElement(Payload(T), inner);
        return;
    }
    switch (@typeInfo(T)) {
        .pointer => value.*.dropStrong(),
        .optional => if (value.*) |*inner| dropElement(@TypeOf(inner.*), inner),
        .error_union => if (value.*) |*inner| dropElement(@TypeOf(inner.*), inner) else |_| {},
        .array => {
            const items: []@typeInfo(T).array.child = value;
            var i: usize = items.len;
            while (i > 0) {
                i -= 1;
                dropElement(@typeInfo(T).array.child, &items[i]);
            }
        },
        .@"struct" => {
            if (comptime map_trace and @hasField(T, decl(.trace))) mapTraceDrop(value);
            if (@hasDecl(T, decl(.drop))) value.__rig_drop() else dropFields(value);
        },
        .@"union" => if (@hasDecl(T, decl(.drop))) {
            value.__rig_drop();
        } else switch (value.*) {
            inline else => |*payload| dropElement(@TypeOf(payload.*), payload),
        },
        else => value.__rig_drop(),
    }
}

/// `dropElement` with the type inferred from the pointer. An optional
/// is tested for `none` where the drop is, so a drop of a place just
/// emptied (`takeOut`) folds away even where `dropElement`, recursive
/// through a box, stays a call.
pub inline fn drop(ptr: anytype) void {
    const T = @TypeOf(ptr.*);
    if (comptime !needsDrop(T)) return;
    if (comptime isOptStruct(T)) {
        if (somePtr(ptr) == null) return;
    } else if (comptime @typeInfo(T) == .optional) {
        if (ptr.* == null) return;
    }
    dropElement(T, ptr);
}

/// Drop every field of the struct `ptr` points to, last field first.
/// A type's own `__rig_drop` calls this after its user-written body.
pub fn dropFields(ptr: anytype) void {
    const s = @typeInfo(@TypeOf(ptr.*)).@"struct";
    comptime var i = s.field_names.len;
    inline while (i > 0) {
        i -= 1;
        drop(&@field(ptr, s.field_names[i]));
    }
}

/// Drop what the object `ptr` points to still holds, when fields may
/// have moved out of it (Core §5): each of `paths` (`a`, `a.b`, below
/// the object; `""` for the object itself) only while its flag in `held`
/// is set, and every other field as `dropFields` does, last field first.
/// No type on a path has a `drop` body, which would expect every field.
pub fn dropParts(ptr: anytype, comptime paths: []const []const u8, held: []const bool) void {
    dropPartsAt(@TypeOf(ptr.*), ptr, "", paths, held);
}

/// `ptr` is a `*T`, or a `*align(4) T` for a one-word object a field
/// holds at four bytes (`wordAlign`).
fn dropPartsAt(comptime T: type, ptr: anytype, comptime here: []const u8, comptime paths: []const []const u8, held: []const bool) void {
    const below = comptime blk: {
        for (paths) |p| {
            if (here.len == 0 and p.len > 0) break :blk true;
            if (p.len > here.len and std.mem.startsWith(u8, p, here) and p[here.len] == '.') break :blk true;
        }
        break :blk false;
    };
    // A path moved out drops nothing while its flag is clear; held again
    // (assigned after the move), it drops what it holds, the fields moved
    // out below it each by its own flag.
    inline for (paths, 0..) |p, i| {
        if (comptime std.mem.eql(u8, p, here)) {
            if (!held[i]) return;
            if (!below) return drop(ptr);
        }
    }
    if (!below) return drop(ptr);
    const s = @typeInfo(T).@"struct";
    comptime var i = s.field_names.len;
    inline while (i > 0) {
        i -= 1;
        const name = s.field_names[i];
        dropPartsAt(s.field_types[i], &@field(ptr, name), if (here.len == 0) name else here ++ "." ++ name, paths, held);
    }
}

/// `old = swap(!place, value)`: the old value, with `value` in its place.
pub fn swapValue(place: anytype, value: @TypeOf(place.*)) @TypeOf(place.*) {
    const old = place.*;
    place.* = value;
    return old;
}

/// `swap(!a, !b)`.
pub fn swapPlaces(a: anytype, b: anytype) void {
    // Either may point at a 64-bit word held at four-byte alignment
    // (`WritePtr`), so the two pointer types may differ.
    const t: @TypeOf(a.*) = a.*;
    a.* = b.*;
    b.* = t;
}

/// `<p.f` of an optional: the value, with `none` left in its place.
pub fn takeOut(place: anytype) @TypeOf(place.*) {
    const value = place.*;
    place.* = pack(@TypeOf(place.*), null);
    return value;
}

/// Keep `value`, an owning temporary, in `slot` until its statement
/// ends and drops it.
pub fn keep(slot: anytype, live: *bool, value: @TypeOf(slot.*)) @TypeOf(slot) {
    slot.* = value;
    live.* = true;
    return slot;
}

/// The address of an absent optional of type `O`: a `none` leaf of a
/// value whose payload a branch captures by address (`o if k else none`
/// in `(o if k else none)?`), beside leaves reached through mutable
/// pointers. It is never written: a branch captures the payload of a
/// value that has one, and this has none.
pub fn noneAt(comptime O: type) *O {
    const S = struct {
        var none: O = pack(O, null);
    };
    return &S.none;
}

/// Yield `value` after clearing its binding's alive flag: the value has
/// been moved out, so the binding's scope-exit drop must not run.
pub fn take(alive: *bool, value: anytype) @TypeOf(value) {
    alive.* = false;
    return value;
}

/// The compile-time evaluation budget every emitted function that is not
/// inline sets first (`@setEvalBranchQuota`), and `nicheOf`, which a
/// type outside any function reaches. Zig charges each inline
/// call, and each pass of a compile-time loop in an inlined body, to the
/// budget of the function the code lands in, 1000 by default, and fails
/// the build when it runs out. No Rig program evaluates anything at
/// compile time that it could not finish, so the budget is never what
/// stops it.
pub const eval_quota = std.math.maxInt(u32);

/// `value`, as a run-time value: arithmetic on a compile-time constant
/// read through this is checked when it runs, as Rig specifies, rather
/// than folded by Zig at compile time. An inlined call's optional or
/// fallible result is made a run-time value in place instead
/// (`emitCallDirect`), never passed through this. Outside a debug
/// build, a value of two words or less is a local of an inline function,
/// so LLVM sees through it before it compares the calls of a function: a
/// call that passes a constant through it, as each call of an inlined
/// function passes its arguments, still tells the callee that constant
/// (bench/text/guard.py's `short` and `count`, whose searches lost their
/// needles' lengths behind a call of this). A larger value, one with no
/// size, and every value of a debug build pass through a call: a local
/// would be a second copy of a large value in the caller's frame, and a
/// debug build keeps each local in a slot of its own.
pub const rt = if (builtin.mode == .debug) rtCall else rtInline;

inline fn rtInline(value: anytype) @TypeOf(value) {
    const T = @TypeOf(value);
    if (comptime !hasRunTimeSize(T)) return rtCall(value);
    if (@sizeOf(T) > 2 * @sizeOf(usize)) return rtCall(value);
    var v = value;
    _ = &v;
    return v;
}

fn rtCall(value: anytype) @TypeOf(value) {
    return value;
}

/// Whether a `T` may be a run-time local: not a type, a literal's type,
/// or another that exists only at compile time.
fn hasRunTimeSize(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .type, .comptime_int, .comptime_float, .enum_literal, .null, .undefined, .noreturn, .@"fn", .void => false,
        else => true,
    };
}

/// Allocate one `T` with the default allocator.
pub fn create(comptime T: type) *T {
    if (heap_profile) HeapProfile.owner(T);
    if (fills or @sizeOf(T) == 0) return defaultAllocator().create(T) catch oom();
    const p = defaultAllocator().rawAlloc(@sizeOf(T), .fromByteUnits(@alignOf(T)), @returnAddress()) orelse oom();
    return @ptrCast(@alignCast(p));
}

// -----------------------------------------------------------------------------
// Equality and ordering
// -----------------------------------------------------------------------------

/// `a == b` for any equatable value, decided at compile time: numbers,
/// Bools, enum values, and errors by `==` (floats as IEEE numbers, so
/// NaN equals nothing); `?String`s and slices by length and elements;
/// arrays element by element; structs field by field; tagged unions by
/// tag, then payload; optionals both null or both holding equal values.
/// A value beside an optional compares as the optional's value; other
/// operands take their peer type, so a string literal is a `?String`.
pub fn eql(a: anytype, b: anytype) bool {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    // Optionals compare level by level. Where both sides are optional,
    // `none` is checked on each before either is unwrapped, so a `none`
    // held inside an outer `some` differs from the outer `none`. A side
    // with more optional levels than the other is unwrapped alone (the
    // other side counts as `some` at that level), and `none` equals only
    // `none`: a `String?` beside a `?String` compares the text.
    if (comptime A == @TypeOf(null) or B == @TypeOf(null)) return nullish(a) and nullish(b);
    // A frozen value's handles compare what they reach (Rig gives no
    // other handle `==`).
    if (comptime isShared(A) and isShared(B)) return eql(a.value, b.value);
    // A view held as a pointer compares as the value it reaches.
    if (comptime isValuePointer(A)) return eql(a.*, b);
    if (comptime isValuePointer(B)) return eql(a, b.*);
    const dA = comptime optDepth(A);
    const dB = comptime optDepth(B);
    if (comptime dA > dB) {
        const x = some(a) orelse return false;
        return eql(x, b);
    }
    if (comptime dB > dA) {
        const y = some(b) orelse return false;
        return eql(a, y);
    }
    if (comptime dA > 0) {
        const x = some(a) orelse return some(b) == null;
        const y = some(b) orelse return false;
        return eql(x, y);
    }
    // A String compares with a String or a `?String` by its bytes.
    if (comptime isString(A) or isString(B)) return bytesEql(stringBytes(a), stringBytes(b));
    // The peer type of an optional error and an error is an error union.
    const T = if (@typeInfo(A) == .optional) A else if (@typeInfo(B) == .optional) B else @TypeOf(a, b);
    return eqlAs(T, a, b);
}

/// A pointer to one value that is no text: a read view of a struct,
/// enum, or array held by address. (A shared handle has no `==`.)
fn isValuePointer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .one and !isString(T) and !isStringView(T) and @typeInfo(p.child) != .@"fn",
        else => false,
    };
}

/// How many optional levels `T` has.
fn optDepth(comptime T: type) comptime_int {
    if (comptime isOptStruct(T)) return 1 + optDepth(Payload(T));
    return switch (@typeInfo(T)) {
        .optional => |o| 1 + optDepth(o.child),
        else => 0,
    };
}

/// Whether `x` is `none`: the literal, or an optional holding nothing.
fn nullish(x: anytype) bool {
    if (comptime isOptStruct(@TypeOf(x))) return some(x) == null;
    return switch (@typeInfo(@TypeOf(x))) {
        .null => true,
        .optional => x == null,
        else => false,
    };
}

/// A `String`, or a pointer to one (a viewed `String`), or a box or shared
/// handle holding one.
fn isString(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => @hasDecl(T, "__rig_string") or ((@hasDecl(T, "__rig_box") or @hasDecl(T, "__rig_shared")) and isString(@TypeOf(@as(T, undefined).value))),
        .pointer => |p| p.size == .one and isString(p.child),
        else => false,
    };
}

/// The bytes of a `String`, a viewed, boxed, or shared `String`, or a `?String`.
pub fn stringBytes(x: anytype) []const u8 {
    const X = @TypeOf(x);
    if (comptime !isString(X)) return x;
    if (comptime @typeInfo(X) == .pointer) return stringBytes(x.*);
    if (comptime @hasDecl(X, "__rig_box")) return stringBytes(x.value.*);
    if (comptime @hasDecl(X, "__rig_shared")) return stringBytes(x.value);
    return x.list.items;
}

/// Whether text `x` (`stringBytes`) has the bytes of `lit`: a string
/// pattern's test.
pub fn textIs(x: anytype, lit: []const u8) bool {
    return bytesEql(stringBytes(x), lit);
}

/// Whether two byte slices hold the same bytes: text `==`, a pattern's
/// text, and the built-in tables' text keys. Lengths first, then by
/// size: 0-3 bytes by the first, middle, and last byte; 4-7 by two
/// overlapping 32-bit words; 8-16 by two overlapping 64-bit words;
/// 17-32 by two overlapping 16-byte vectors; longer by
/// `bytesEqlLong`. Every word and vector is one unaligned pointer
/// load, never an array `@bitCast`, which Zig lowers byte by byte and
/// LLVM folds back into a load only where it optimizes for speed: in
/// code a profile finds cold (`--pgo`), `std.mem.eql`'s chunk loop
/// stays byte by byte, through the stack.
pub inline fn bytesEql(a: []const u8, b: []const u8) bool {
    const n = a.len;
    if (n != b.len) return false;
    const p = a.ptr;
    const q = b.ptr;
    if (n <= 16) {
        if (n >= 8) return (loadUnaligned(u64, p) ^ loadUnaligned(u64, q)) | (loadUnaligned(u64, p + n - 8) ^ loadUnaligned(u64, q + n - 8)) == 0;
        if (n >= 4) return (loadUnaligned(u32, p) ^ loadUnaligned(u32, q)) | (loadUnaligned(u32, p + n - 4) ^ loadUnaligned(u32, q + n - 4)) == 0;
        if (n == 0) return true;
        return (p[0] ^ q[0]) | (p[n / 2] ^ q[n / 2]) | (p[n - 1] ^ q[n - 1]) == 0;
    }
    if (n <= 32) return !anyByte(V16, (loadUnaligned(V16, p) ^ loadUnaligned(V16, q)) | (loadUnaligned(V16, p + n - 16) ^ loadUnaligned(V16, q + n - 16)));
    return bytesEqlLong(p, q, n);
}

const V16 = @Vector(16, u8);

/// How two byte slices order: by the first byte that differs, a prefix
/// first. Text `order`, and a byte slice's.
pub inline fn textOrder(a: []const u8, b: []const u8) std.math.Order {
    if (textLess(a, b)) return .lt;
    if (textLess(b, a)) return .gt;
    return .eq;
}

/// Whether byte slice `a` orders before `b` (`textOrder`): text `<`. From
/// 8 bytes in common, eight at a time as big-endian words, whose order is
/// the bytes' order, the last word overlapping the bytes found equal;
/// shorter, byte by byte. A `Bool` from one compare where the bytes
/// differ, which a sort's partition and merge take with no branch: an
/// `Order` returned instead, LLVM branches on in a safe build, a
/// mispredicted branch per comparison of random text.
pub inline fn textLess(a: []const u8, b: []const u8) bool {
    const n = @min(a.len, b.len);
    const p = a.ptr;
    const q = b.ptr;
    if (n >= 8) {
        var i: usize = 0;
        while (i < n - 8) : (i += 8) {
            const x = std.mem.bigToNative(u64, loadUnaligned(u64, p + i));
            const y = std.mem.bigToNative(u64, loadUnaligned(u64, q + i));
            if (x != y) return x < y;
        }
        const x = std.mem.bigToNative(u64, loadUnaligned(u64, p + n - 8));
        const y = std.mem.bigToNative(u64, loadUnaligned(u64, q + n - 8));
        if (x != y) return x < y;
    } else {
        for (p[0..n], q[0..n]) |x, y| if (x != y) return x < y;
    }
    return a.len < b.len;
}

/// Whether byte slice `a` orders after `b`: text `>`.
pub inline fn textGreater(a: []const u8, b: []const u8) bool {
    return textLess(b, a);
}

/// `bytesEql` past 32 bytes: the first 16, apart, so a difference
/// there ends the test at once; then to 64 bytes the next 16 and the
/// last 32, which overlap; longer, 32 bytes a step, then the last 32.
/// A plain function, which LLVM inlines into a hot caller and calls
/// from a cold one, in the program's section, where a signal may stop a
/// long comparison.
fn bytesEqlLong(p: [*]const u8, q: [*]const u8, n: usize) linksection(program_section) bool {
    if (anyByte(V16, loadUnaligned(V16, p) ^ loadUnaligned(V16, q))) return false;
    if (n <= 64) return !anyByte(V16, (loadUnaligned(V16, p + 16) ^ loadUnaligned(V16, q + 16)) | diff32(p + n - 32, q + n - 32));
    var i: usize = 16;
    while (i < n - 32) : (i += 32) {
        if (anyByte(V16, diff32(p + i, q + i))) return false;
    }
    return !anyByte(V16, diff32(p + n - 32, q + n - 32));
}

/// The 32 bytes at `p` and `q` XORed, folded into one 16-byte vector,
/// which is zero where they are equal: a 32-byte vector's mask costs
/// more than it saves on 16-byte machines (aarch64, x86-64 before AVX2).
inline fn diff32(p: [*]const u8, q: [*]const u8) V16 {
    return (loadUnaligned(V16, p) ^ loadUnaligned(V16, q)) | (loadUnaligned(V16, p + 16) ^ loadUnaligned(V16, q + 16));
}

/// Whether any byte of `v` is not zero: a compare and a mask (`pmovmskb`,
/// `umaxv`), where a reduction by `or` folds the bytes one by one.
inline fn anyByte(comptime V: type, v: V) bool {
    return @reduce(.Or, v != @as(V, @splat(0)));
}

/// The `T` at `p`, at any alignment, in one load.
inline fn loadUnaligned(comptime T: type, p: [*]const u8) T {
    return @as(*align(1) const T, @ptrCast(p)).*;
}

/// Whether `==`, hashing, and cloning reach a field of type `F` through
/// a call of their own rather than inline: an object that nests
/// objects by value more than `out_of_line_depth` deep. Inlined, a chain
/// of objects nested by value gives LLVM one body per level holding
/// every level below it, which grows as the square of the chain (a
/// release build of 400 levels took minutes); out of line past that
/// depth, each body holds a bounded number of levels. Any shallower
/// object is reached inline, so a hot `==` or hash of one makes no
/// call.
fn outOfLine(comptime F: type) bool {
    return nestingDepth(F) > out_of_line_depth;
}

const out_of_line_depth = 8;

/// How deep objects nest by value in `T`: 0 for anything but an object,
/// and one more than its deepest field for one.
fn nestingDepth(comptime T: type) u32 {
    return switch (@typeInfo(T)) {
        .@"struct" => |s| blk: {
            var deepest: u32 = 0;
            for (s.field_types) |F| deepest = @max(deepest, nestingDepth(F));
            break :blk deepest + 1;
        },
        else => 0,
    };
}

fn eqlAs(comptime T: type, a: T, b: T) bool {
    if (comptime ownsApi(T, .own_eq)) return T.__rig_own_eq(&a, &b);
    if (comptime isOptStruct(T)) {
        const x = some(a) orelse return some(b) == null;
        const y = some(b) orelse return false;
        return eqlAs(Payload(T), x, y);
    }
    switch (@typeInfo(T)) {
        .optional => |o| {
            const x = a orelse return b == null;
            const y = b orelse return false;
            return eqlAs(o.child, x, y);
        },
        .pointer => |p| {
            if (comptime isStringView(T)) return bytesEql(a, b);
            if (comptime isShared(T)) return eqlAs(@FieldType(p.child, "value"), a.value, b.value);
            if (p.size != .slice) @compileError("rig.eql: no `==` on " ++ @typeName(T));
            // Scalars by their bytes where those are all of the value; any
            // other slice by element, inline, in the code that compares.
            if (comptime isScalar(p.child) and std.meta.hasUniqueRepresentation(p.child)) return bytesEql(std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
            if (a.len != b.len) return false;
            for (a, b) |x, y| if (!eqlAs(p.child, x, y)) return false;
            return true;
        },
        .array => |arr| {
            for (a, b) |x, y| if (!eqlAs(arr.child, x, y)) return false;
            return true;
        },
        .@"struct" => |s| {
            if (@hasDecl(T, "__rig_string")) return bytesEql(a.list.items, b.list.items);
            inline for (s.field_names, s.field_types) |name, F| if (!(if (comptime outOfLine(F)) @call(.never_inline, eqlAs, .{ F, @field(a, name), @field(b, name) }) else eqlAs(F, @field(a, name), @field(b, name)))) return false;
            return true;
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("rig.eql: no `==` on " ++ @typeName(T));
            if (@as(Tag, a) != @as(Tag, b)) return false;
            return switch (a) {
                inline else => |x, tag| eqlAs(@TypeOf(x), x, @field(b, @tagName(tag))),
            };
        },
        .void => return true,
        else => return a == b,
    }
}

/// `x.hash()`: a `U64` of any value `==` compares but a float, the same
/// for values `rig.eql` calls equal, with a fixed seed. Text hashes its
/// bytes (Wyhash) whatever its type; an integer hashes its value,
/// whatever its width or signedness, by one multiply; an optional holding
/// a value hashes as that value; a view as what it views; arrays,
/// slices, structs, and tagged unions combine their parts in order.
pub fn hash(x: anytype) u64 {
    return hashAs(@TypeOf(x), x);
}

/// `hash` of a value of type `T`.
pub fn hashAs(comptime T: type, x: T) u64 {
    if (comptime ownsApi(T, .own_hash)) return T.__rig_own_hash(&x);
    if (comptime isString(T)) return hashBytes(stringBytes(x));
    if (comptime isOptStruct(T)) return if (some(x)) |v| hashAs(Payload(T), v) else hash_none;
    switch (@typeInfo(T)) {
        .optional => |o| return if (x) |v| hashAs(o.child, v) else hash_none,
        .null => return hash_none,
        .pointer => |p| {
            if (comptime isStringView(T)) return hashBytes(x);
            // A frozen value's handle hashes what it reaches.
            if (comptime isShared(T)) return hashAs(@FieldType(p.child, "value"), x.value);
            if (p.size == .one) return hashAs(p.child, x.*);
            if (p.size != .slice) @compileError("rig.hash: no `.hash()` of " ++ @typeName(T));
            var h: u64 = hashInt(x.len);
            for (x) |e| h = hashMix(h, hashAs(p.child, e));
            return h;
        },
        .array => |arr| {
            var h: u64 = hashInt(arr.len);
            for (x) |e| h = hashMix(h, hashAs(arr.child, e));
            return h;
        },
        .@"struct" => |st| {
            if (comptime wordCount(T)) |n| return hashWords(n, wordsOf(T, n, x));
            var h: u64 = hash_seed;
            inline for (st.field_names, st.field_types) |name, F| h = hashMix(h, if (comptime outOfLine(F)) @call(.never_inline, hashAs, .{ F, @field(x, name) }) else hashAs(F, @field(x, name)));
            return h;
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("rig.hash: no `.hash()` of " ++ @typeName(T));
            return switch (x) {
                inline else => |v, tag| hashMix(hashInt(@backingInt(@as(Tag, tag))), hashAs(@TypeOf(v), v)),
            };
        },
        .@"enum" => return hashInt(@backingInt(x)),
        .error_set => return hashInt(@intFromError(x)),
        .bool => return hashInt(@intFromBool(x)),
        .int, .comptime_int => return hashInt(x),
        .void => return hash_seed,
        else => @compileError("rig.hash: no `.hash()` of " ++ @typeName(T)),
    }
}

/// How many 64-bit words an object of type `T` hashes as when each
/// part it holds by value, through objects nested in it, is an integer
/// of at most 64 bits, a plain enum, or a `Bool`, and none of them gives
/// `==` or a hash of its own (`ownsApi`); `null` for any other `T`, and
/// for an object with no part or more than 16 words.
pub fn wordCount(comptime T: type) ?usize {
    const n = leafWords(T) orelse return null;
    return if (n == 0 or n > 16) null else n;
}

fn leafWords(comptime T: type) ?usize {
    if (ownsApi(T, .own_hash) or ownsApi(T, .own_eq)) return null;
    return switch (@typeInfo(T)) {
        .int => |i| if (i.bits <= 64) 1 else null,
        .bool, .@"enum" => 1,
        .@"struct" => |st| blk: {
            if (isOptStruct(T) or isString(T) or @hasDecl(T, "__rig_string")) break :blk null;
            var n: usize = 0;
            for (st.field_types) |F| n += leafWords(F) orelse break :blk null;
            break :blk n;
        },
        else => null,
    };
}

/// The words of `x`, an object `wordCount` counts `n` words in: each
/// part's value, in field order, as `hashInt` reads an integer (a signed
/// one sign-extended), so values `rig.eql` calls equal give equal words.
inline fn wordsOf(comptime T: type, comptime n: usize, x: T) [n]u64 {
    var w: [n]u64 = undefined;
    var next: usize = 0;
    putWords(T, x, &w, &next);
    return w;
}

inline fn putWords(comptime T: type, x: T, w: []u64, next: *usize) void {
    switch (@typeInfo(T)) {
        .int => {
            w[next.*] = hashWordOf(x);
            next.* += 1;
        },
        .bool => {
            w[next.*] = @intFromBool(x);
            next.* += 1;
        },
        .@"enum" => {
            w[next.*] = hashWordOf(@backingInt(x));
            next.* += 1;
        },
        .@"struct" => |st| inline for (st.field_names, st.field_types) |name, F| putWords(F, @field(x, name), w, next),
        else => unreachable,
    }
}

/// An integer of at most 64 bits as one word, as `hashInt` reads it.
inline fn hashWordOf(x: anytype) u64 {
    const info = @typeInfo(@TypeOf(x)).int;
    return if (info.signedness == .signed) @bitCast(@as(i64, x)) else x;
}

/// `n` words hashed two at a time, each pair by one folded multiply of
/// the first (with the hash so far) by the second, as foldhash's
/// `write_u128` and abseil's pair `Mix` combine 128 bits; an odd last
/// word as `hashWord` takes one. One word hashes as `hashWord` hashes it.
inline fn hashWords(comptime n: usize, w: [n]u64) u64 {
    var h: u64 = hash_seed;
    comptime var i: usize = 0;
    inline while (i + 1 < n) : (i += 2) h = foldMul(w[i] ^ h, w[i + 1] ^ hash_pair);
    if (n % 2 == 1) h = foldMul(w[n - 1] ^ h, hash_mul);
    return h;
}

inline fn foldMul(a: u64, b: u64) u64 {
    const p = @as(u128, a) * b;
    return @as(u64, @truncate(p)) ^ @as(u64, @truncate(p >> 64));
}

const hash_pair: u64 = 0x9e3779b97f4a7c15;

const hash_seed: u64 = 0x2d358dccaa6c78a5;
const hash_none: u64 = 0x8bb84b93962eacc9;
const hash_mul: u64 = 0x4b33a62ed433d4a3;

/// Wyhash of `bytes`, seed 0, as Zig's `StringHashMap` hashes text.
fn hashBytes(bytes: []const u8) u64 {
    return wyhash(0, bytes);
}

/// An integer by its value, whatever its width or signedness: a value
/// from the least `i64` to the greatest `u64` hashes as one 64-bit word
/// (a negative one sign-extended, so `-1` is the same in every width);
/// a wider one folds its high half in.
fn hashInt(x: anytype) u64 {
    const X = @TypeOf(x);
    if (X == comptime_int) return hashInt(@as(if (x < 0) i128 else u128, x));
    const info = @typeInfo(X).int;
    if (info.bits <= 64) {
        const w: u64 = if (info.signedness == .signed) @bitCast(@as(i64, x)) else x;
        return hashWord(w);
    }
    const v: if (info.signedness == .signed) i128 else u128 = x;
    if (v >= 0 and v <= std.math.maxInt(u64)) return hashWord(@intCast(unsigned(v)));
    if (v < 0 and v >= std.math.minInt(i64)) return hashWord(@bitCast(@as(i64, @intCast(v))));
    const bits: u128 = @bitCast(v);
    return hashMix(hashWord(@truncate(bits)), hashWord(@truncate(bits >> 64)));
}

/// One 64-bit word, mixed by a full 64x64 multiply folded to 64 bits,
/// so every input bit reaches the low bits a table indexes by.
inline fn hashWord(w: u64) u64 {
    const p = @as(u128, w ^ hash_seed) * hash_mul;
    return @as(u64, @truncate(p)) ^ @as(u64, @truncate(p >> 64));
}

/// The hash of a part combined into the hash so far.
inline fn hashMix(h: u64, part: u64) u64 {
    const p = @as(u128, h ^ part) * hash_mul;
    return @as(u64, @truncate(p)) ^ @as(u64, @truncate(p >> 64));
}

/// `x == .tag` for a tagged union, or an optional of one: whether `x`
/// holds that variant, whatever its payload.
pub fn isVariant(x: anytype, comptime tag: @EnumLiteral()) bool {
    if (comptime isOptional(@TypeOf(x))) {
        const v = some(x) orelse return false;
        return isVariant(v, tag);
    }
    return std.meta.activeTag(x) == tag;
}

/// `isVariant` for a temporary that owns a resource: the temporary is
/// dropped.
pub fn isVariantDiscard(x: anytype, comptime tag: @EnumLiteral()) bool {
    defer discard(x);
    return isVariant(x, tag);
}

/// Compared by their bytes (`bytesEql`), or by `std.mem.eql` where a
/// value has bits that do not count. Floats are not: it finds two
/// slices of the same elements equal without comparing them, and NaN
/// equals nothing.
fn isScalar(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .bool, .@"enum", .error_set => true,
        else => false,
    };
}

/// `a op b` for an ordering operator in a generic body or on a plain
/// enum: numbers compare as numbers, a plain enum's values by their
/// variants' values, and `?String`s by their bytes, where the first byte
/// that differs decides and a prefix sorts first.
pub fn compare(a: anytype, comptime op: std.math.CompareOperator, b: anytype) bool {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    // Text orders by its bytes, a String, a view of one, or a `?String`;
    // a view held as a pointer orders as the value it reaches.
    if (comptime isString(A) or isString(B)) {
        const x = stringBytes(a);
        const y = stringBytes(b);
        return switch (op) {
            .lt => textLess(x, y),
            .gt => textLess(y, x),
            .lte => !textLess(y, x),
            .gte => !textLess(x, y),
            .eq => bytesEql(x, y),
            .neq => !bytesEql(x, y),
        };
    }
    // A frozen value's handles order by what they reach, as they compare.
    if (comptime isShared(A) and isShared(B)) return compare(a.value, op, b.value);
    if (comptime isValuePointer(A)) return compare(a.*, op, b);
    if (comptime isValuePointer(B)) return compare(a, op, b.*);
    const T = @TypeOf(a, b);
    switch (@typeInfo(T)) {
        // A float compares as `<` does, NaN beside anything false.
        .int, .float, .comptime_int, .comptime_float => return std.math.compare(a, op, b),
        // An object ordered by its fields answers `<` by the fields,
        // the first that differs deciding, without making an `Order`.
        .@"struct" => if (comptime derivedFields(T) and op != .eq and op != .neq) return switch (op) {
            .lt => fieldsLess(T, a, b),
            .gt => fieldsLess(T, b, a),
            .lte => !fieldsLess(T, b, a),
            .gte => !fieldsLess(T, a, b),
            else => unreachable,
        } else return order(@as(T, a), @as(T, b)).compare(op),
        else => return order(@as(T, a), @as(T, b)).compare(op),
    }
}

/// Whether `T` is an object `order` orders by its fields: no order of
/// its own, and none of the runtime's types that `order` reads apart.
fn derivedFields(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and !ownsApi(T, .own_order) and @hasDecl(T, decl(.name)) and
        !isString(T) and !isOptStruct(T) and !@hasDecl(T, "__rig_box");
}

/// `order(a, b) == .lt` for an object ordered by its fields: a field
/// that is a number, `Bool`, or a plain enum by `!=` and `<`, any other
/// by `order`.
fn fieldsLess(comptime T: type, a: T, b: T) bool {
    const names = @typeInfo(T).@"struct".field_names;
    inline for (names, 0..) |name, i| {
        const x = @field(a, name);
        const y = @field(b, name);
        const F = @TypeOf(x);
        const scalar = switch (@typeInfo(F)) {
            .int, .bool => true,
            .@"enum" => !ownsApi(F, .own_order),
            else => false,
        };
        if (scalar) {
            const xi = scalarRank(x);
            const yi = scalarRank(y);
            if (i + 1 == names.len) return xi < yi;
            if (xi != yi) return xi < yi;
        } else {
            const o = order(x, y);
            if (o != .eq) return o == .lt;
        }
    }
    return false;
}

inline fn scalarRank(x: anytype) switch (@typeInfo(@TypeOf(x))) {
    .bool => u1,
    .@"enum" => |e| e.tag_type,
    else => @TypeOf(x),
} {
    return switch (@typeInfo(@TypeOf(x))) {
        .bool => @intFromBool(x),
        .@"enum" => @backingInt(x),
        else => x,
    };
}

/// How `a` and `b` of one type that provides `Ord` order
/// (docs/design/apis.md): numbers by value, `false` before `true`, text
/// by its bytes, a plain enum by its variants' values, `none` before any
/// value, arrays and slices element by element, a shorter prefix first,
/// an object by its fields in declared order, and an enum by its variant,
/// then its payload's fields.
pub fn order(a: anytype, b: @TypeOf(a)) std.math.Order {
    const T = @TypeOf(a);
    if (comptime ownsApi(T, .own_order)) return switch (T.__rig_own_order(&a, &b)) {
        .less => .lt,
        .equal => .eq,
        .greater => .gt,
    };
    if (comptime isStringView(T)) return textOrder(a, b);
    if (comptime isString(T)) return textOrder(stringBytes(a), stringBytes(b));
    if (comptime isShared(T)) return order(a.value, b.value);
    if (comptime isOptStruct(T)) {
        const x = some(a) orelse return if (some(b) == null) .eq else .lt;
        const y = some(b) orelse return .gt;
        return order(x, y);
    }
    switch (@typeInfo(T)) {
        .int, .comptime_int => return intOrder(a, b),
        .float, .comptime_float => return std.math.order(a, b),
        .bool => return intOrder(@intFromBool(a), @intFromBool(b)),
        .@"enum" => return intOrder(@backingInt(a), @backingInt(b)),
        .optional => {
            const x = a orelse return if (b == null) .eq else .lt;
            const y = b orelse return .gt;
            return order(x, y);
        },
        .pointer => |p| {
            if (p.size == .one) return order(a.*, b.*);
            return orderElements(a, b);
        },
        .array => return orderElements(&a, &b),
        .@"struct" => |st| {
            inline for (st.field_names) |name| {
                const o = order(@field(a, name), @field(b, name));
                if (o != .eq) return o;
            }
            return .eq;
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("rig.order: no order of " ++ @typeName(T));
            const o = intOrder(@backingInt(@as(Tag, a)), @backingInt(@as(Tag, b)));
            if (o != .eq) return o;
            switch (a) {
                inline else => |x, tag| return order(x, @field(b, @tagName(tag))),
            }
        },
        .void => return .eq,
        else => @compileError("rig.order: no order of " ++ @typeName(T)),
    }
}

/// Whether two values of `T` that `order` finds equal are the same value,
/// which nothing in safe Rig can tell apart: numbers, `Bool`, plain enums,
/// text (equal bytes), and optionals, arrays, boxes, objects, and enums'
/// payloads made only of these and ordered as `order` derives it. A type
/// with an order of its own, a handle (whose identity a Cell or a weak
/// handle shows), a view held by address, and any value the runtime
/// holds (a List, a Map) are not. It follows `order` case by case, so a
/// sort may reorder equal elements of such a `T` unseen (`!xs.sort()`).
pub fn orderIsIdentity(comptime T: type) bool {
    if (ownsApi(T, .own_order)) return false;
    if (isStringView(T)) return true;
    if (isOptStruct(T)) return orderIsIdentity(Payload(T));
    return switch (@typeInfo(T)) {
        .int, .bool, .void => true,
        .@"enum" => true,
        .optional => |o| orderIsIdentity(o.child),
        .array => |a| orderIsIdentity(a.child),
        .@"struct" => |st| blk: {
            if (@hasDecl(T, "__rig_string")) break :blk true;
            if (@hasDecl(T, "__rig_box")) break :blk orderIsIdentity(@typeInfo(@FieldType(T, "value")).pointer.child);
            // A Rig object or tuple; the runtime's own types are none.
            if (!@hasDecl(T, decl(.name))) break :blk false;
            inline for (st.field_types) |F| if (!orderIsIdentity(F)) break :blk false;
            break :blk true;
        },
        .@"union" => |u| blk: {
            if (u.tag_type == null or !@hasDecl(T, decl(.name))) break :blk false;
            inline for (u.field_types) |F| if (!payloadIsIdentity(F)) break :blk false;
            break :blk true;
        },
        else => false,
    };
}

/// `orderIsIdentity` of one variant's payload in a Rig enum: a variant
/// with named fields, `circle(r: Int)`, is emitted as a struct with those
/// fields and no declarations, which `order` orders by its fields; any
/// other payload is a type of its own.
fn payloadIsIdentity(comptime F: type) bool {
    if (@typeInfo(F) == .@"struct" and @typeInfo(F).@"struct".decl_names.len == 0 and !@typeInfo(F).@"struct".is_tuple) {
        inline for (@typeInfo(F).@"struct".field_types) |G| if (!orderIsIdentity(G)) return false;
        return true;
    }
    return orderIsIdentity(F);
}

fn orderElements(a: anytype, b: @TypeOf(a)) std.math.Order {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| {
        const o = order(x, y);
        if (o != .eq) return o;
    }
    return intOrder(a.len, b.len);
}

/// How integers `a` and `b` order. `std.math.order` ends in a checked
/// `unreachable`, for a NaN, which keeps LLVM from folding a test of its
/// result, as `x.order(?y) == .less`, back into one compare.
inline fn intOrder(a: anytype, b: anytype) std.math.Order {
    return if (a < b) .lt else if (a > b) .gt else .eq;
}

// -----------------------------------------------------------------------------
// Shared and weak handles
// -----------------------------------------------------------------------------

/// Whether `T` is a Cell many tasks change at once: one of one word in a
/// program that makes tasks (`Cell.__rig_word`), or an object whose only
/// changing parts are such Cells (`__rig_synced`, `sema.cellObject`).
/// The allocation behind a `*` of it counts its handles atomically, so
/// they cross cores.
fn synchronized(comptime T: type) bool {
    if (@typeInfo(T) != .@"struct") return false;
    if (@hasDecl(T, decl(.synced))) {
        if (concurrent) inline for (@typeInfo(T).@"struct".field_types) |F| if (plainCell(F)) disagree(T);
        return true;
    }
    // An actor's handles go to other tasks (`tasks.Actor`).
    if (@hasDecl(T, "__rig_actor")) return true;
    // So do a channel's (`tasks.Chan`).
    if (@hasDecl(T, "__rig_chan")) return true;
    return @hasDecl(T, "__rig_word") and T.__rig_word;
}

/// Whether `T` is a Cell that one task changes at a time.
fn plainCell(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "__rig_word") and !T.__rig_word;
}

/// The checker let `T` go to other tasks, and here it is not atomic.
fn disagree(comptime T: type) noreturn {
    @compileError("rig: the checker and the runtime disagree on whether `" ++ @typeName(T) ++ "` goes to other tasks");
}

/// Stop the build where a task that any core may run is given a handle to
/// a Cell, or a view of one, that is not atomic (`tasks.Task.spawn`): the
/// checker makes such a task a local one. `Args` is the task's arguments,
/// as a tuple's type.
pub fn assertCrosses(comptime Args: type) void {
    comptime for (@typeInfo(Args).@"struct".field_types) |Arg| {
        var T = Arg;
        while (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) T = @typeInfo(T).pointer.child;
        if (@typeInfo(T) == .@"struct" and @hasDecl(T, "__rig_shared") and plainCell(@FieldType(T, "value"))) disagree(Arg);
    };
}

/// The counted allocation behind `*T`. `strong` counts owning handles;
/// `weak` counts weak handles plus one on behalf of all strong handles,
/// so the box outlives its value while weak handles remain. A `*` of a
/// synchronized Cell counts both atomically, since its strong handles
/// may be on other cores while a weak one is used here; dropping its
/// value, one word, does nothing.
pub fn Shared(comptime T: type) type {
    return Counted(T, false);
}

/// The allocation behind `*Frozen[T]`: a `T` no one changes again, which
/// any task reads, so its handles are counted atomically. A frozen value
/// has no weak handle, so its allocation has no weak count: a strong
/// count and the value, and the last drop frees it.
pub fn Frozen(comptime T: type) type {
    return Counted(T, true);
}

/// The alignment of the allocation behind `*T`: a cache line for a Cell
/// many tasks change (`Cell.__rig_word`), which its size rounds up to, so
/// no two such Cells share a line and cores changing each its own do not
/// take the line from one another. Every other `*T` keeps a word's.
fn countedAlign(comptime T: type, comptime is_frozen: bool) usize {
    if (!is_frozen and @typeInfo(T) == .@"struct" and ((@hasDecl(T, "__rig_word") and T.__rig_word) or @hasDecl(T, decl(.synced)))) return std.atomic.cache_line;
    return @alignOf(usize);
}

/// `Shared` and `Frozen`: a counted allocation whose counts are atomic
/// when it is `is_frozen` (a frozen value's) or its `T` is
/// `synchronized`. That is decided inside the type, when it is first
/// used, so a `T` that holds a `*T` is complete by then. A frozen value's
/// has no weak count (`void`), as it has no weak handle.
fn Counted(comptime T: type, comptime is_frozen: bool) type {
    return struct {
        strong: usize align(countedAlign(T, is_frozen)),
        weak: if (is_frozen) void else usize,
        value: T,

        /// Marks the type for `isShared`.
        pub const __rig_shared = {};

        const Self = @This();
        const atomic_count = is_frozen or synchronized(T);

        pub fn cloneStrong(self: *Self) *Self {
            if (atomic_count) {
                _ = @atomicRmw(usize, &self.strong, .Add, 1, .monotonic);
                return self;
            }
            std.debug.assert(self.strong > 0);
            self.strong += 1;
            return self;
        }

        pub fn weakRef(self: *Self) Weak(T) {
            if (comptime is_frozen) @compileError("rig: a frozen value has no weak handle");
            if (atomic_count) {
                _ = @atomicRmw(usize, &self.weak, .Add, 1, .monotonic);
                return .{ .ptr = self };
            }
            std.debug.assert(self.strong > 0);
            self.weak += 1;
            return .{ .ptr = self };
        }

        /// Release one strong handle. The last one drops the value (with
        /// `strong == 0`, so an `upgrade` from inside that drop fails)
        /// and then the strong side's share of the weak count. Deep
        /// chains of boxes are released through `drop_queue` rather than
        /// by unbounded recursion, a frozen value's as a `*T`'s: the task
        /// whose handle was the last holds the value alone. The count's
        /// decrement and test are inline where the handle drops, and the
        /// release a call (`dropLast`), as Rust splits `Rc::drop`.
        pub inline fn dropStrong(self: *Self) void {
            // The handle that takes the count to zero frees it, after every
            // other handle's changes.
            if (atomic_count) {
                if (@atomicRmw(usize, &self.strong, .Sub, 1, .acq_rel) != 1) return;
            } else {
                std.debug.assert(self.strong > 0);
                self.strong -= 1;
                if (self.strong > 0) return;
            }
            self.dropLast();
        }

        /// The last strong handle's release (`dropStrong`).
        noinline fn dropLast(self: *Self) void {
            if (comptime !needsDrop(T)) return self.releaseValue();
            releaseNested(self, releaseErased);
        }

        /// Drop the value, then give up the strong side's weak count; a
        /// frozen value's allocation, which has none, is freed.
        fn releaseValue(self: *Self) void {
            dropElement(T, &self.value);
            if (comptime is_frozen) return destroy(self);
            if (atomic_count) {
                if (@atomicRmw(usize, &self.weak, .Sub, 1, .acq_rel) == 1) destroy(self);
                return;
            }
            self.weak -= 1;
            if (self.weak == 0) destroy(self);
        }

        fn releaseErased(box: *anyopaque) void {
            releaseValue(@ptrCast(@alignCast(box)));
        }
    };
}

/// One machine word, which a Cell many tasks change holds: an `Int`, a
/// `Bool`, a `Float`, or a plain enum. For an enum the program declares the
/// checker decides (`Repr.one_word`), by which it lets the Cell's handles go
/// to other tasks; one Zig does not hold as an `enum` cannot be changed at
/// once, so the build stops where the two disagree.
fn isWord(comptime T: type) bool {
    if (T == i64 or T == bool or T == f64) return true;
    const held = @typeInfo(T) == .@"enum";
    const r = reprOf(T) orelse return held;
    if (r.one_word != held) @compileError("rig: the checker and the runtime disagree on whether `" ++ @typeName(T) ++ "` is one word");
    return held;
}

// Releasing a box can release the boxes its value holds, recursively: a
// 200k-node `*Node` list nests 200k drops. Past `max_drop_depth` nested
// releases, a box whose last strong handle goes is queued instead, and the
// outermost release drains the queue. The queued boxes are released in
// the order a recursive release would have reached them (depth first,
// siblings in the order they were queued), only later: after the
// releases already in progress finish. A queued box already has
// `strong == 0`, so `upgrade` fails on it. The depth and the queue are
// the running task's (`TaskState`): a `*T` never leaves its task, and the
// value whose atomic count the task took to zero is the task's alone.

// Only a release that leaves something queued calls the drain, so the
// last drop of a short chain costs one test and no call.

const max_drop_depth = 256;
const PendingDrop = struct { box: *anyopaque, release: *const fn (*anyopaque) void };

/// `release(box)`, a box's release, nested in the running task's
/// releases: queued past `max_drop_depth`, and the queue drained once
/// the outermost release returns. A release known at compile time is a
/// direct call; an API object's, from its table, is not.
inline fn releaseNested(box: *anyopaque, release: *const fn (*anyopaque) void) void {
    const t = task();
    if (t.drop_depth >= max_drop_depth) {
        t.drop_queue.append(defaultAllocator(), .{ .box = box, .release = release }) catch oom();
        return;
    }
    t.drop_depth += 1;
    release(box);
    t.drop_depth -= 1;
    if (t.drop_depth == 0 and t.drop_queue.items.len != 0) drainDropQueue();
}

fn drainDropQueue() void {
    const t = task();
    t.drop_depth += 1;
    // The queue is a stack. The boxes a release queued go on top, reversed,
    // so the first one queued is released next and before anything
    // queued earlier.
    var fresh: usize = 0;
    while (true) {
        std.mem.reverse(PendingDrop, t.drop_queue.items[fresh..]);
        const pending = t.drop_queue.pop() orelse break;
        fresh = t.drop_queue.items.len;
        pending.release(pending.box);
    }
    t.drop_depth -= 1;
    t.drop_queue.clearAndFree(defaultAllocator());
}

/// `~T`: a non-owning handle to a `Shared(T)`.
pub fn Weak(comptime T: type) type {
    return struct {
        ptr: *Shared(T),

        const Self = @This();
        /// Its handle's type, for `typeName`.
        pub const __rig_weak = T;

        /// Its counts are atomic where the allocation's are (`Shared`).
        const atomic_count = synchronized(T);

        pub fn cloneWeak(self: Self) Self {
            if (atomic_count) {
                _ = @atomicRmw(usize, &self.ptr.weak, .Add, 1, .monotonic);
                return self;
            }
            self.ptr.weak += 1;
            return self;
        }

        pub fn dropWeak(self: Self) void {
            if (atomic_count) {
                if (@atomicRmw(usize, &self.ptr.weak, .Sub, 1, .acq_rel) == 1) destroy(self.ptr);
                return;
            }
            std.debug.assert(self.ptr.weak > 0);
            self.ptr.weak -= 1;
            if (self.ptr.weak == 0) destroy(self.ptr);
        }

        pub fn __rig_print(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            const strong = if (atomic_count) @atomicLoad(usize, &self.ptr.strong, .acquire) else self.ptr.strong;
            try w.writeAll(if (strong > 0) "~(alive)" else "~(gone)");
        }

        /// A new strong handle, or null once the value has been dropped.
        pub fn upgrade(self: Self) ?*Shared(T) {
            if (atomic_count) {
                // Counted up only from a count above zero, which another
                // core may be dropping at the same moment.
                var n = @atomicLoad(usize, &self.ptr.strong, .acquire);
                while (n != 0) {
                    n = @cmpxchgWeak(usize, &self.ptr.strong, n, n + 1, .acq_rel, .acquire) orelse return self.ptr;
                }
                return null;
            }
            if (self.ptr.strong == 0) return null;
            self.ptr.strong += 1;
            return self.ptr;
        }

        pub fn __rig_drop(self: *Self) void {
            self.dropWeak();
        }
    };
}

/// `*<w`, `*~h`: a new strong handle from the weak handle `w`, which it
/// takes and drops once upgraded; null once the value has been dropped.
pub fn upgradeTaken(w: anytype) @TypeOf(w.upgrade()) {
    const up = w.upgrade();
    w.dropWeak();
    return up;
}

/// `+x` of a value that owns: a new value holding a clone of each part,
/// as `+` gives it: a handle counted again, a `String`'s bytes and a List's
/// elements copied, a box's value boxed again, plain data copied. Sema
/// clones only types with no `drop` body and nothing unique
/// (`sema.cloneable`).
pub fn cloneValue(value: anytype) @TypeOf(value.*) {
    const T = @TypeOf(value.*);
    if (comptime !needsDrop(T)) return value.*;
    if (comptime isOptStruct(T)) return pack(T, if (somePtr(value)) |inner| cloneValue(inner) else null);
    switch (@typeInfo(T)) {
        .pointer => return value.*.cloneStrong(),
        .optional => return if (value.*) |*inner| cloneValue(inner) else null,
        .array => {
            var out: T = undefined;
            for (&out, value) |*o, *v| o.* = cloneValue(v);
            return out;
        },
        .@"struct" => |s| {
            if (comptime @hasDecl(T, "__rig_string") or @hasDecl(T, "__rig_list") or @hasDecl(T, "__rig_ordered") or @hasDecl(T, "__rig_unordered") or @hasDecl(T, "__rig_error_value")) return value.clone();
            if (comptime @hasDecl(T, "__rig_box")) return T.init(cloneValue(value.value));
            if (comptime @hasDecl(T, "__rig_api_box")) return value.clone();
            if (comptime @hasDecl(T, "__rig_api_shared")) return value.cloneStrong();
            if (comptime @hasDecl(T, "__rig_api_weak")) return value.cloneWeak();
            if (comptime @hasDecl(T, "__rig_weak")) return value.cloneWeak();
            var out: T = undefined;
            inline for (s.field_names) |f| @field(out, f) = if (comptime outOfLine(@FieldType(T, f))) @call(.never_inline, cloneValue, .{&@field(value, f)}) else cloneValue(&@field(value, f));
            return out;
        },
        .@"union" => switch (value.*) {
            inline else => |*payload, tag| return @unionInit(T, @tagName(tag), cloneValue(payload)),
        },
        else => @compileError("rig: cannot clone " ++ @typeName(T)),
    }
}

/// `+x` of a value of type parameter `T` in a generic body, `value` being
/// a `T` or what a read view of one reaches: a new owner, part by part
/// (`cloneValue`), and for a String's bytes a new String of them.
pub fn cloneAs(comptime T: type, value: anytype) T {
    if (comptime T == String and @TypeOf(value) != String) return String.of(.{value});
    return cloneValue(&value);
}

/// `+o` of an optional of a read view (`(?R)?`, `((?R)?)?`,
/// `(?String)?`): the owned optional `T` of a clone of what the view
/// reaches, or `none` (`sema.clonedThrough`).
pub fn cloneThrough(comptime T: type, value: anytype) T {
    const V = @TypeOf(value);
    if (comptime T == V) return cloneValue(&value);
    if (comptime T == String) return String.of(.{value});
    if (comptime isOptional(T)) return pack(T, if (some(value)) |inner| cloneThrough(Payload(T), inner) else null);
    // A view held as a pointer to what it reaches.
    if (comptime @typeInfo(V) == .pointer and @typeInfo(V).pointer.child == T) return cloneValue(value);
    @compileError("rig: cannot clone a " ++ @typeName(V) ++ " into a " ++ @typeName(T));
}

/// `+x` for an optional handle: another handle to the same box, or null.
/// A counted API object's is strong, as a `*T`'s is.
pub fn cloneOptional(value: anytype) @TypeOf(value) {
    const O = @TypeOf(value);
    const h = some(value) orelse return pack(O, null);
    const H = @TypeOf(h);
    const strong = comptime isShared(H) or (@typeInfo(H) == .@"struct" and @hasDecl(H, "__rig_api_shared"));
    return pack(O, if (strong) h.cloneStrong() else h.cloneWeak());
}

/// `e == none` for a temporary optional that owns a resource: the
/// temporary is dropped.
pub fn isNone(value: anytype) bool {
    defer discard(value);
    return some(value) == null;
}

/// `xs.get(i)` on an array (or a pointer to one), a slice, or a `?String`:
/// the element at `i`, or null when out of range.
pub fn elementAt(items: anytype, i: Int) Opt(ElementOf(@TypeOf(items))) {
    const O = Opt(ElementOf(@TypeOf(items)));
    const idx = offsetIn(items, i) orelse return pack(O, null);
    // `idx < items.len` by `offsetIn`; tested again so an empty array's
    // read is never compiled, and folded where it is.
    return pack(O, if (idx < items.len) items[idx] else null);
}

/// The element type of an array, a pointer to one, or a slice.
fn ElementOf(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .pointer => |p| if (p.size == .one) std.meta.Elem(p.child) else p.child,
        else => std.meta.Elem(T),
    };
}

/// Drop a value nothing keeps: `_ = e`, `as _`, a match payload dropped
/// with `<x`.
pub fn discard(value: anytype) void {
    var v = value;
    drop(&v);
}

/// Drop a copy of the value `ptr` points to, which nothing else drops: a
/// part of a payload a `match <e` arm leaves unused, deferred. It takes a
/// pointer, so each exit Zig writes the deferred call at passes only that,
/// and the copy lives in this function's frame, once.
pub fn discardAt(ptr: anytype) void {
    var v = ptr.*;
    drop(&v);
}

/// Allocate a new `*T` holding `value`.
pub fn shared(value: anytype) *Shared(@TypeOf(value)) {
    const box = create(Shared(@TypeOf(value)));
    box.* = .{ .strong = 1, .weak = 1, .value = value };
    return box;
}

/// `*Frozen(value)`: the first handle to a frozen value.
pub fn frozen(value: anytype) *Frozen(@TypeOf(value)) {
    const box = create(Frozen(@TypeOf(value)));
    box.* = .{ .strong = 1, .weak = {}, .value = value };
    return box;
}

// -----------------------------------------------------------------------------
// Box (`^T`)
// -----------------------------------------------------------------------------

/// `^T`: one `T` on the heap, owned by the box. The box is a pointer
/// that moves, never copies; dropping it drops the value and frees its
/// memory. Deep chains of boxes are released through `drop_queue`, as
/// shared handles are.
pub fn Box(comptime T: type) type {
    return struct {
        value: *T,

        const Self = @This();

        pub fn init(value: T) Self {
            const p = create(T);
            p.* = value;
            return .{ .value = p };
        }

        /// `^[n of x]`: the array filled in its allocation, never made on
        /// the stack first.
        pub fn fill(x: @typeInfo(T).array.child) Self {
            const p = create(T);
            @memset(p, x);
            return .{ .value = p };
        }

        /// `<b.unbox()`: the value, moved out; the box's memory is freed.
        pub fn unbox(self: Self) T {
            const v = self.value.*;
            destroy(self.value);
            return v;
        }

        /// Printed as the value it holds (`writeValue`).
        pub const __rig_box = {};

        pub fn __rig_drop(self: *Self) void {
            if (comptime !needsDrop(T)) return destroy(self.value);
            releaseNested(self.value, releaseErased);
        }

        fn releaseErased(box: *anyopaque) void {
            const p: *T = @ptrCast(@alignCast(box));
            dropElement(T, p);
            destroy(p);
        }
    };
}

// -----------------------------------------------------------------------------
// Cell
// -----------------------------------------------------------------------------

/// `Cell(T)`: interior mutability. `get` is only offered for plain-data
/// `T` (sema enforces this); resource payloads move in and out with
/// `set` and `swap`.
pub fn Cell(comptime T: type) type {
    return struct {
        value: T,

        const Self = @This();
        /// Its arguments, for `typeName`.
        pub const __rig_args = .{T};
        /// A Cell of one word in a program that makes tasks: its handles
        /// cross cores, and every operation is one atomic instruction,
        /// sequentially consistent, so a program sees one order of all of
        /// them and none is lost (`synchronized`). Elsewhere a Cell is
        /// plain memory.
        pub const __rig_word = isWord(T) and concurrent;
        const atomic = __rig_word;

        // A `Float` is exchanged and compared through its bits.
        const Bits = if (T == f64) u64 else T;

        fn bits(self: *Self) *Bits {
            return if (T == f64) @ptrCast(&self.value) else &self.value;
        }

        fn constBits(self: *const Self) *const Bits {
            return if (T == f64) @ptrCast(&self.value) else &self.value;
        }

        fn toBits(v: T) Bits {
            return if (T == f64) @bitCast(v) else v;
        }

        fn fromBits(b: Bits) T {
            return if (T == f64) @bitCast(b) else b;
        }

        pub fn get(self: *const Self) T {
            if (atomic) return fromBits(@atomicLoad(Bits, self.constBits(), .seq_cst));
            return self.value;
        }

        /// Store `value`, then drop the old one. The cell already holds
        /// the new value when the old one's drop runs, so a destructor
        /// that reaches back into this cell sees a live value.
        pub fn set(self: *Self, value: T) void {
            if (atomic) return @atomicStore(Bits, self.bits(), toBits(value), .seq_cst);
            var old = self.value;
            self.value = value;
            dropElement(T, &old);
        }

        /// Store `value` and hand the old one to the caller.
        pub fn swap(self: *Self, value: T) T {
            if (atomic) return fromBits(@atomicRmw(Bits, self.bits(), .Xchg, toBits(value), .seq_cst));
            const old = self.value;
            self.value = value;
            return old;
        }

        /// Store `new` if the value is `old`, at once; whether it did. A
        /// Cell of one word's only (sema enforces this); a `Float` is
        /// compared by its bits.
        pub fn compare_swap(self: *Self, old: T, new: T) bool {
            if (atomic) return @cmpxchgStrong(Bits, self.bits(), toBits(old), toBits(new), .seq_cst, .seq_cst) == null;
            if (toBits(self.value) != toBits(old)) return false;
            self.value = new;
            return true;
        }

        /// Add `n` and give the new value; a `Cell(i64)`'s only. One
        /// that overflows panics before it stores, as `+` does.
        pub fn add(self: *Self, n: T) T {
            if (atomic) return self.step(.Add, n);
            self.value += n;
            return self.value;
        }

        /// Subtract `n` and give the new value; a `Cell(i64)`'s only.
        pub fn sub(self: *Self, n: T) T {
            if (atomic) return self.step(.Sub, n);
            self.value -= n;
            return self.value;
        }

        /// `add` or `sub` at once: where safety checks run, a loop of
        /// compare-and-swaps that computes each new value, panicking on
        /// overflow, before it stores; otherwise one atomic add.
        fn step(self: *Self, comptime op: std.builtin.AtomicRmwOp, n: T) T {
            const apply = struct {
                inline fn f(a: T, b: T) T {
                    return if (op == .Add) a + b else a - b;
                }
            }.f;
            if (!std.debug.runtime_safety) return apply(@atomicRmw(T, &self.value, op, n, .seq_cst), n);
            var old = @atomicLoad(T, &self.value, .monotonic);
            while (true) {
                const new = apply(old, n);
                old = @cmpxchgWeak(T, &self.value, old, new, .seq_cst, .monotonic) orelse return new;
            }
        }

        pub fn __rig_drop(self: *Self) void {
            dropElement(T, &self.value);
        }

        /// It drops what its value drops (`sema.typeHasDropGlue`): a
        /// Cell of plain data, whose drop does nothing, drops nothing.
        pub const __rig_repr: Repr = .{ .drops = needsDrop(T) };

        // A `Cell(List(E))` answers its List's members. No user code runs
        // while the List is in use: `push`, `pop`, `len`, and the element
        // reads and writes of a plain-data `E` run no destructor, `clear`
        // empties the cell before it drops the elements, and `truncate` pops
        // each element before it drops it.

        /// The element type when `T` is a List; referenced only then.
        const E = @typeInfo(@FieldType(T, "buf")).pointer.child;

        pub fn listPush(self: *Self, value: E) void {
            self.value.push(value);
        }

        pub fn listPop(self: *Self) Opt(E) {
            return self.value.pop();
        }

        pub fn listLen(self: *const Self) Int {
            return lenOf(&self.value);
        }

        pub fn listAt(self: *const Self, i: anytype) E {
            return self.value.at(i);
        }

        pub fn listGet(self: *const Self, i: Int) Opt(E) {
            return self.value.get(i);
        }

        pub fn listSet(self: *Self, i: anytype, value: E) void {
            self.value.slot(i).* = value;
        }

        /// Each element leaves the List before it drops, so a drop that
        /// reaches back into the cell finds the elements not yet dropped;
        /// what it pushes past the first `n` is dropped in turn.
        pub fn listTruncate(self: *Self, n: Int) void {
            const rest = indexHeld(n, self.value.len + 1);
            if (comptime !needsDrop(E)) {
                self.value.len = rest;
                return;
            }
            while (self.value.len > rest) {
                var gone = some(self.value.pop()).?;
                dropElement(E, &gone);
            }
        }

        /// A drop that reaches back into the cell finds an empty List.
        pub fn listClear(self: *Self) void {
            var old = self.value;
            self.value = .empty;
            old.__rig_drop();
        }
    };
}

// -----------------------------------------------------------------------------
// Owned closures
// -----------------------------------------------------------------------------

// An owned closure `*fun(A, B) -> R` / `*sub(A)` is a shared handle to a
// `Closure(&.{ A, B }, R)`: a type-erased closure. Each closure literal
// allocates its own environment `Env` (the captures plus an `__rig_invoke`
// method taking the parameters); `init` erases it behind `ctx`, so every
// literal with the same parameter and return types has the same type.
// `drop_fn` releases the captures and frees the environment.

pub fn Closure(comptime params: []const type, comptime R: type) type {
    return struct {
        ctx: *anyopaque,
        invoke_fn: *const fn (*anyopaque, Args) R,
        drop_fn: *const fn (*anyopaque) void,

        const Self = @This();
        /// Its function type, for `typeName`.
        pub const __rig_fn = .{ params, R };
        pub const Args = @Tuple(params);

        /// Erase `env`, a heap-allocated `Env` the closure now owns.
        pub fn init(comptime Env: type, env: *Env) Self {
            const erased = struct {
                fn invoke(ctx: *anyopaque, args: Args) R {
                    const e: *Env = @ptrCast(@alignCast(ctx));
                    return @call(.auto, Env.__rig_invoke, .{e} ++ args);
                }
                fn dropEnv(ctx: *anyopaque) void {
                    const e: *Env = @ptrCast(@alignCast(ctx));
                    dropFields(e);
                    destroy(e);
                }
            };
            return .{ .ctx = env, .invoke_fn = erased.invoke, .drop_fn = erased.dropEnv };
        }

        pub fn __rig_print(_: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("<closure>");
        }

        pub fn invoke(self: *Self, args: Args) R {
            return self.invoke_fn(self.ctx, args);
        }

        pub fn __rig_drop(self: *Self) void {
            self.drop_fn(self.ctx);
        }
    };
}

/// `*sub()`: what a Signal notifies.
const Callback = Closure(&.{}, void);

// A callable view `?fun(A, B) -> R` / `?sub(A)` is a
// `FnRef(&.{ A, B }, R)`: a context pointer and a function that calls
// through it, 16 bytes passed by value. It views what the caller owns (a
// stack closure's environment, a function, an owned closure) for as long
// as the ownership checker lets the view live, and owns nothing.

/// Wyhash of `s`, as the tables and `hash` take it, in the program's
/// section (`program_section`): a loop that hashes long text is stopped
/// by a signal there as in the program's own code.
pub fn wyhash(seed: u64, s: []const u8) linksection(program_section) u64 {
    return @call(.always_inline, std.hash.Wyhash.hash, .{ seed, s });
}

/// The section a function the program's code calls through a pointer is
/// placed in: the program's own in a build preempted by signal, where a
/// signal stops a task only in that section (`sched.preempt_section`),
/// so a task in a loop of calls through a closure is stopped there too;
/// the usual one otherwise.
pub const program_section = if (preempt) sched.preempt_section else if (builtin.object_format == .macho) "__TEXT,__text" else ".text";

pub fn FnRef(comptime params: []const type, comptime R: type) type {
    return struct {
        ctx: *anyopaque,
        call_fn: *const fn (*anyopaque, Args) R,

        const Self = @This();
        pub const Args = @Tuple(params);

        /// The first `n` of `args`: all of them, or all but the slot a
        /// function that fails without fields does not take, passed where
        /// one that may fail with fields goes.
        fn argsFor(comptime n: usize, args: Args) @Tuple(params[0..n]) {
            var out: @Tuple(params[0..n]) = undefined;
            inline for (0..n) |k| out[k] = args[k];
            return out;
        }

        /// A view of `env`, a stack closure's environment, whose `__rig_invoke`
        /// takes the parameters.
        pub fn of(comptime Env: type, env: *Env) Self {
            const n = @typeInfo(@TypeOf(Env.__rig_invoke)).@"fn".param_types.len - 1;
            const thunk = struct {
                fn call(ctx: *anyopaque, args: Args) linksection(program_section) R {
                    const e: *Env = ctxAs(*Env, ctx);
                    return @call(.auto, Env.__rig_invoke, .{e} ++ argsFor(n, args));
                }
            };
            return .{ .ctx = env, .call_fn = thunk.call };
        }

        /// A view of function `f`, a function or a pointer to one.
        pub fn ofFn(f: anytype) Self {
            if (@typeInfo(@TypeOf(f)) == .@"fn") return ofFn(&f);
            const F = @TypeOf(f);
            const n = @typeInfo(@typeInfo(F).pointer.child).@"fn".param_types.len;
            const thunk = struct {
                fn call(ctx: *anyopaque, args: Args) linksection(program_section) R {
                    const g: F = ctxAs(F, ctx);
                    return @call(.auto, g, argsFor(n, args));
                }
            };
            return .{ .ctx = @ptrCast(@constCast(f)), .call_fn = thunk.call };
        }

        /// A view of the owned closure `handle` points to (a
        /// `*Shared(Closure(params, R))`, or a pointer to one).
        pub fn ofClosure(handle: anytype) Self {
            const box = if (@typeInfo(@TypeOf(handle.*)) == .pointer) handle.* else handle;
            const C = @TypeOf(box.value);
            const n = @typeInfo(C.Args).@"struct".field_types.len;
            const thunk = struct {
                fn call(ctx: *anyopaque, args: Args) linksection(program_section) R {
                    const c: *C = ctxAs(*C, ctx);
                    return c.invoke(argsFor(n, args));
                }
            };
            return .{ .ctx = &box.value, .call_fn = thunk.call };
        }

        pub fn call(self: Self, args: Args) R {
            return self.call_fn(self.ctx, args);
        }

        /// `ctx` as the pointer `of`, `ofFn`, or `ofClosure` made it
        /// from, which a thunk is only ever called with: aligned for it.
        inline fn ctxAs(comptime P: type, ctx: *anyopaque) P {
            const Child = @typeInfo(P).pointer.child;
            if (comptime @typeInfo(Child) != .@"fn") invariant(@intFromPtr(ctx) % @alignOf(Child) == 0);
            // The thunk and `ctx` are made together, from a `P`.
            @setRuntimeSafety(proven_checks);
            return @ptrCast(@alignCast(ctx));
        }

        pub fn __rig_print(_: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("<closure>");
        }
    };
}

// -----------------------------------------------------------------------------
// Signal
// -----------------------------------------------------------------------------

/// `Signal(T)`: a value plus subscribers notified on every `set`. `T` is
/// plain data. A `set` from inside a subscriber is queued (latest value
/// wins) and delivered in another round once the current one finishes;
/// subscribing from inside a subscriber panics.
pub fn Signal(comptime T: type) type {
    return struct {
        value: T,
        subs: List(*Shared(Callback)),
        notifying: bool = false,
        pending: ?T = null,

        const Self = @This();
        /// Its arguments, for `typeName`.
        pub const __rig_args = .{T};

        pub fn init(value: T) Self {
            return .{ .value = value, .subs = .empty };
        }

        pub fn get(self: *const Self) T {
            return self.value;
        }

        pub fn __rig_print(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("Signal(value: ");
            try writeValue(w, self.value, false);
            try w.writeAll(")");
        }

        pub fn set(self: *Self, value: T) void {
            if (self.notifying) {
                self.pending = value;
                return;
            }
            self.notifying = true;
            var round: Round = .{ .signal = self };
            round.reset.begin();
            defer {
                round.reset.end();
                self.notifying = false;
            }
            var next: ?T = value;
            while (next) |v| {
                self.value = v;
                self.pending = null;
                for (self.subs.items()) |cb| cb.value.invoke(.{});
                next = self.pending;
            }
        }

        /// A round of notifying, which a panic in a subscriber that stops
        /// at an isolate ends: a later `set` notifies again, and the
        /// value it queued is dropped with the round (`Reset`).
        const Round = struct {
            reset: Reset = .{ .run = abandon },
            signal: *Self,

            fn abandon(r: *Reset) void {
                const round: *Round = @fieldParentPtr("reset", r);
                round.signal.notifying = false;
                round.signal.pending = null;
            }
        };

        /// Takes ownership of `cb`; the caller passes its own strong
        /// handle (`sig.subscribe(+cb)` to keep one).
        pub fn subscribe(self: *Self, cb: *Shared(Callback)) void {
            if (self.notifying) @panic("Signal.subscribe called while notifying subscribers");
            self.subs.push(cb);
        }

        pub fn __rig_drop(self: *Self) void {
            self.subs.__rig_drop();
        }
    };
}

// -----------------------------------------------------------------------------
// List
// -----------------------------------------------------------------------------

/// A fact the runtime's fast paths rely on in place of a check. Debug
/// builds verify it; optimized builds trust it, so the hot path carries
/// no branch for a case that cannot happen.
pub inline fn invariant(ok: bool) void {
    if (builtin.mode == .debug) std.debug.assert(ok);
}

/// Zig's own safety checks in a block whose every check the runtime's
/// own invariants prove, written `@setRuntimeSafety(proven_checks)`
/// under a comment that names the invariant: kept in a debug build,
/// which also asserts the invariant (`invariant`), and left out of an
/// optimized one. Never for a check of anything a program controls (an
/// index, a length, a size from input): those are Rig's own tests.
pub const proven_checks = builtin.mode == .debug;

/// `List(T)`: a growable array that owns its elements. Dropping it drops
/// the elements in reverse order, then frees the buffer.
pub fn List(comptime T: type) type {
    return ListOf(T, 0);
}

/// `List[T, inline: n]`: a List whose first `n` elements live inside it,
/// which allocates only once it holds more.
pub fn InlineList(comptime T: type, comptime n: usize) type {
    return ListOf(T, n);
}

/// A List of `T`, whose first `inline_len` elements live inside it, in
/// `inline_buf`: it allocates only once it holds more, and then moves
/// them all to `buf`. A move of such a List copies its inline elements,
/// so a view of one points into the List itself, which its loan keeps
/// in place. With no inline room it is a plain List.
fn ListOf(comptime T: type, comptime inline_len_in: usize) type {
    // A zero-bit element takes no memory either way. A List with no
    // inline room never asks `T`'s size or alignment, so a type may hold
    // a List of itself (an enum whose variant holds `List[Self]`).
    const inline_len = if (inline_len_in == 0) 0 else if (@sizeOf(T) == 0) 0 else inline_len_in;
    return struct {
        /// The elements, once they are on the heap; empty while they fit
        /// inline.
        buf: []T = &.{},
        len: usize = 0,
        inline_buf: if (inline_len == 0) void else [inline_len]T = if (inline_len == 0) {} else undefined,

        const Self = @This();
        /// Its arguments, for `typeName`.
        pub const __rig_args = if (inline_len == 0) .{T} else .{ T, inline_len };
        pub const __rig_inline = inline_len;

        /// Where its elements are: `buf`, or `inline_buf` while they fit.
        inline fn mem(self: *Self) []T {
            if (comptime inline_len == 0) return self.buf;
            if (self.buf.len != 0) return self.buf;
            return &self.inline_buf;
        }

        /// `mem`, to read through a `*const Self`.
        inline fn memConst(self: *const Self) []const T {
            if (comptime inline_len == 0) return self.buf;
            if (self.buf.len != 0) return self.buf;
            return &self.inline_buf;
        }

        /// What `items` gives through a pointer of type `P`: elements to
        /// write through a `*Self`, and through a `*const Self` too for a
        /// List with no inline room, whose elements are on the heap.
        fn Items(comptime P: type) type {
            if (inline_len == 0) return []T;
            return if (@typeInfo(P).pointer.attrs.@"const") []const T else []T;
        }

        pub const empty: Self = .{};
        /// The value a table's slot starts as (`table.defaultOf`): a name
        /// no Rig declaration can take, where `empty` could be a method.
        pub const __rig_default: Self = .{};

        /// `List(capacity: n)`: an empty List with room for exactly `n`
        /// elements, one allocation of `n` slots, so a List made to its
        /// final size takes no more memory than it holds. Panics when `n`
        /// is negative.
        pub fn initCapacity(capacity: Int) Self {
            const n = std.math.cast(usize, capacity) orelse @panic("negative size");
            if (n <= inline_len) return .empty;
            if (comptime @sizeOf(T) == 0) {
                var v: Self = .empty;
                v.reserve(capacity);
                return v;
            }
            return .{ .buf = allocSlice(T, n) };
        }

        /// `List(a)`: a new List holding a copy of each element of `a`,
        /// an array or a slice, in one allocation of exactly their count.
        pub fn fromSlice(src: []const T) Self {
            var v = initCapacity(@intCast(src.len));
            if (comptime @sizeOf(T) == 0) {
                v.len = src.len;
                return v;
            }
            @memcpy(v.mem()[0..src.len], src);
            v.len = src.len;
            return v;
        }

        pub fn __rig_print(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try writeList(w, self.items());
        }

        pub const __rig_list = {};

        /// `+v`: a new List holding a clone of each element (`cloneValue`),
        /// in one allocation of exactly their count: plain data copied by
        /// one `@memcpy`, anything else cloned into each slot.
        pub fn clone(self: *const Self) Self {
            const src = self.items();
            if (comptime !needsDrop(T)) return fromSlice(src);
            var out = initCapacity(@intCast(src.len));
            for (src, out.mem()[0..src.len]) |*e, *d| d.* = cloneValue(e);
            out.len = src.len;
            return out;
        }

        /// The live elements. Invalidated by `push`. Inside the buffer by
        /// `len <= buf.len`, so the slice needs no test of its own.
        pub fn items(self: anytype) Items(@TypeOf(self)) {
            if (comptime inline_len == 0) {
                invariant(self.len <= self.buf.len);
                return self.buf.ptr[0..self.len];
            }
            const m = if (comptime @typeInfo(@TypeOf(self)).pointer.attrs.@"const") self.memConst() else self.mem();
            invariant(self.len <= m.len);
            return m.ptr[0..self.len];
        }

        /// Room for `want` elements in all.
        fn reserveTotal(self: *Self, want: usize) void {
            if (want <= self.memConst().len) return;
            self.growTo(want);
        }

        /// `!v.reserve(n)`: room for `n` more elements; the length is
        /// unchanged. Panics when `n` is negative.
        pub fn reserve(self: *Self, n: Int) void {
            const extra = std.math.cast(usize, n) orelse @panic("negative size");
            self.reserveTotal(self.len +| extra);
        }

        /// Room for `want` elements in all. A List with no inline room
        /// grows through `growBy`, by value; one with inline room through
        /// `growInline`, which moves its elements out of the List itself.
        inline fn growTo(self: *Self, want: usize) void {
            if (comptime inline_len == 0) {
                self.buf = growBy(self.buf, want);
            } else self.growInline(want);
        }

        /// A buffer of at least `want` elements holding `buf`'s: the one
        /// place a List's heap buffer grows. Out of line, so `push` stays
        /// small enough to inline, and by value, a slice in and a slice
        /// out, so no List's address passes to a call: a List local's
        /// pointer and length stay in registers through a loop of
        /// pushes. No List grows past `max_len` elements (`heldLen`):
        /// here for a zero-bit element, in `allocSlice` and
        /// `reallocSlice` for the rest.
        noinline fn growBy(buf: []T, want: usize) []T {
            // A zero-bit element takes no memory: the buffer is made as
            // long as a length can be, and freeing it frees nothing.
            if (comptime @sizeOf(T) == 0) {
                if (want > max_len) lenPanic();
                return buf.ptr[0..comptime @min(max_len, std.math.maxInt(usize))];
            }
            const grown = reallocSlice(T, buf, @max(want, 4, buf.len *| 2));
            // Grown: a caller in the program's code, as `push` is where it
            // is inlined there, may run a yield check a signal left owed
            // (`sched.settleAt`); here, out of line, so `push` holds no
            // more code.
            if (preempt) sched.settleAt(@returnAddress());
            return grown;
        }

        /// `growTo` for a List with inline room: past it, all of it to
        /// the heap; on the heap, `growBy`.
        noinline fn growInline(self: *Self, want: usize) void {
            if (@sizeOf(T) != 0 and self.buf.len == 0) {
                const buf = allocSlice(T, @max(want, 2 * inline_len));
                @memcpy(buf[0..self.len], self.inline_buf[0..self.len]);
                self.buf = buf;
            } else self.buf = growBy(self.buf, want);
            // As `growBy`'s: `growBy` called from here settles nothing, as
            // this is its caller.
            if (preempt) sched.settleAt(@returnAddress());
        }

        /// `len <= buf.len` always holds. When the buffer is full, `growTo`
        /// leaves `len < buf.len`, so the slot at `len` exists, `len + 1`
        /// cannot overflow, and the store needs no bounds check.
        pub fn push(self: *Self, value: T) void {
            if (self.len == self.mem().len) self.growTo(self.len +% 1);
            const m = self.mem();
            invariant(self.len < m.len);
            m.ptr[self.len] = value;
            self.len +%= 1;
        }

        /// `!xs.push[V, e](v)` of a `List[U8]`: append the bytes of `v`, as
        /// `writeInt` and `simdWrite` store them, in byte order `endian`.
        pub fn pushBytes(self: *Self, comptime V: type, value: V, comptime endian: Endian) void {
            comptime std.debug.assert(T == u8);
            const vector = @typeInfo(V) == .vector;
            const n = comptime if (vector) vectorBytes(V) else @divExact(@bitSizeOf(V), 8);
            const used = self.len;
            if (self.mem().len -% used < n) self.growTo(used +| n);
            const m = self.mem();
            // As `push`'s: after growing, the buffer holds `used + n`.
            invariant(m.len -% used >= n);
            const dst: *[n]u8 = m.ptr[used..][0..n];
            if (vector) simdStore(V, dst, value, endian) else intStore(V, dst, value, endian);
            self.len = used +% n;
        }

        /// The element at `i`, or null when out of range. Plain-data `T` only.
        pub fn get(self: *const Self, i: Int) Opt(T) {
            const idx = heldOffset(i, self.len) orelse return pack(Opt(T), null);
            return pack(Opt(T), self.memConst()[idx]);
        }

        /// `v[i]`: the element at `i`; panics when out of range. One test,
        /// against `len`: the slot is inside the buffer by `len <=
        /// buf.len`, so it is read through the buffer's pointer, which
        /// makes no second test.
        pub fn at(self: *const Self, i: anytype) T {
            return self.memConst().ptr[self.indexOf(i)];
        }

        /// `v[i] = x`: the slot at `i`; panics when out of range.
        pub fn slot(self: *Self, i: anytype) *T {
            return &self.mem().ptr[self.indexOf(i)];
        }

        /// The slot at `i`, read-only, for an element reached through a
        /// read view; panics when out of range.
        pub fn constSlot(self: *const Self, i: anytype) *const T {
            return &self.memConst().ptr[self.indexOf(i)];
        }

        /// `i` as a slot of the live elements, panicking unless `0 <= i <
        /// len`; inside the buffer by `len <= buf.len`.
        inline fn indexOf(self: *const Self, i: anytype) usize {
            const idx = indexHeld(i, self.len);
            invariant(idx < self.memConst().len);
            return idx;
        }

        /// `at`, `slot`, and `constSlot` with the tests `checks` proves
        /// omitted (`checkedOffset`).
        pub inline fn atProven(self: *const Self, i: Int, checks: anytype) T {
            return self.memConst().ptr[self.provenSlot(checkedOffset(i, self.len, checks, true))];
        }
        pub inline fn slotProven(self: *Self, i: Int, checks: anytype) *T {
            return &self.mem().ptr[self.provenSlot(checkedOffset(i, self.len, checks, true))];
        }
        pub inline fn constSlotProven(self: *const Self, i: Int, checks: anytype) *const T {
            return &self.memConst().ptr[self.provenSlot(checkedOffset(i, self.len, checks, true))];
        }

        inline fn provenSlot(self: *const Self, idx: ?usize) usize {
            const slot_ = idx orelse indexPanic();
            invariant(slot_ < self.memConst().len);
            return slot_;
        }

        /// Remove and return the last element; the caller owns it.
        pub fn pop(self: *Self) Opt(T) {
            if (self.len == 0) return pack(Opt(T), null);
            // `0 < len <= buf.len`: the new length is the last live slot.
            self.len -%= 1;
            const m = self.mem();
            invariant(self.len < m.len);
            return pack(Opt(T), m.ptr[self.len]);
        }

        /// `!xs.shift()`: remove and return the first element, moving
        /// the rest down by one, or none when the List is empty; the
        /// caller owns it.
        pub fn shift(self: *Self) Opt(T) {
            if (self.len == 0) return pack(Opt(T), null);
            return pack(Opt(T), self.remove_at(0));
        }

        /// `!xs.unshift(x)`: put `value` at the front, moving the
        /// elements up by one.
        pub fn unshift(self: *Self, value: T) void {
            self.insert_at(0, value);
        }

        /// `!xs.retain(f)`: keep the elements `f` passes, in their
        /// order, dropping each it rejects then; `f` reads each once,
        /// first to last.
        pub fn retain(self: *Self, f: anytype) void {
            const m = self.mem();
            const n = self.len;
            invariant(n <= m.len);
            var kept: usize = 0;
            for (0..n) |i| {
                if (f.call(.{readView(&m.ptr[i])})) {
                    if (kept != i) m.ptr[kept] = m.ptr[i];
                    kept += 1;
                } else if (comptime needsDrop(T)) dropElement(T, &m.ptr[i]);
            }
            self.len = kept;
        }

        /// Insert `value` at `i`, moving the elements from `i` on up by
        /// one; `i` may be `len`. Panics unless `0 <= i <= len`.
        pub fn insert_at(self: *Self, i: Int, value: T) void {
            const idx = indexHeld(i, self.len + 1);
            self.reserveTotal(self.len + 1);
            const m = self.mem();
            std.mem.copyBackwards(T, m[idx + 1 .. self.len + 1], m[idx..self.len]);
            m[idx] = value;
            self.len += 1;
        }

        /// Remove and return the element at `i`, moving the ones after
        /// it down by one; the caller owns it. Panics unless
        /// `0 <= i < len`.
        pub fn remove_at(self: *Self, i: Int) T {
            const idx = indexHeld(i, self.len);
            const m = self.mem();
            const value = m[idx];
            std.mem.copyForwards(T, m[idx .. self.len - 1], m[idx + 1 .. self.len]);
            self.len -= 1;
            return value;
        }

        /// `(!v).swap_remove_at(i)`: hand over the element at `i` and move
        /// the last element into its place, so one element moves, not the
        /// rest.
        pub fn swap_remove_at(self: *Self, i: Int) T {
            const idx = indexHeld(i, self.len);
            const m = self.mem();
            const value = m[idx];
            self.len -= 1;
            m[idx] = m[self.len];
            return value;
        }

        /// `for x in <v`: the List's elements, each handed over in order.
        pub const IntoIter = struct {
            list: Self,
            next_index: usize = 0,

            pub fn next(it: *IntoIter) Opt(T) {
                if (it.next_index >= it.list.len) return pack(Opt(T), null);
                // `next_index < len <= buf.len`, and `len <= max_len`.
                const m = it.list.mem();
                invariant(it.next_index < m.len);
                const value = m.ptr[it.next_index];
                it.next_index +%= 1;
                return pack(Opt(T), value);
            }

            /// Drop the elements not handed over (the loop left early),
            /// last first as a List does, then free the buffer.
            pub fn deinit(it: *IntoIter) void {
                if (comptime needsDrop(T)) {
                    const m = it.list.mem();
                    invariant(it.list.len <= m.len);
                    while (it.list.len > it.next_index) {
                        it.list.len -= 1;
                        dropElement(T, &m.ptr[it.list.len]);
                    }
                }
                it.list.len = 0;
                it.list.__rig_drop();
            }
        };

        pub fn intoIter(self: Self) IntoIter {
            return .{ .list = self };
        }

        /// Drop every element (last first), keeping the buffer. Plain
        /// elements own nothing, so clearing them is setting the length;
        /// otherwise each live slot, inside the buffer by `len <= buf.len`,
        /// is dropped without a bounds check.
        pub fn clear(self: *Self) void {
            if (comptime !needsDrop(T)) {
                self.len = 0;
                return;
            }
            const m = self.mem();
            invariant(self.len <= m.len);
            while (self.len > 0) {
                self.len -= 1;
                dropElement(T, &m.ptr[self.len]);
            }
        }

        /// `!v.shrink_to_fit()`: the buffer cut to the elements the List holds, so
        /// it holds no room past them: freed when it holds none, and for
        /// a List with inline room, its elements moved back into the List
        /// when they fit there. A large buffer is cut where it lies, its
        /// room past the elements given back to the allocator with no
        /// copy (`alloc.shrinkLarge`); a small one is copied into the
        /// smallest block that holds them (`reallocSlice`).
        pub fn shrink_to_fit(self: *Self) void {
            if (comptime @sizeOf(T) == 0) return;
            if (comptime inline_len > 0) {
                if (self.buf.len == 0) return;
                if (self.len <= inline_len) {
                    @memcpy(self.inline_buf[0..self.len], self.buf[0..self.len]);
                    freeSlice(T, self.buf);
                    self.buf = &.{};
                    return;
                }
            }
            if (self.buf.len == self.len) return;
            self.buf = reallocSlice(T, self.buf, self.len);
        }

        /// `!v.truncate(n)`: keep the first `n` elements and drop the rest,
        /// last first as `clear` does, keeping the buffer. Panics unless
        /// `0 <= n <= len`.
        pub fn truncate(self: *Self, n: Int) void {
            const rest = indexHeld(n, self.len + 1);
            if (comptime !needsDrop(T)) {
                self.len = rest;
                return;
            }
            const m = self.mem();
            invariant(self.len <= m.len);
            while (self.len > rest) {
                self.len -= 1;
                dropElement(T, &m.ptr[self.len]);
            }
        }

        /// `List.filled(n, x)`: `n` copies of `x` in one allocation of
        /// exactly `n` slots, filled by one `@memset`. Sema admits only
        /// a `T` that copies. Panics when `n` is negative.
        pub fn filled(n: Int, value: T) Self {
            const count = std.math.cast(usize, n) orelse @panic("negative size");
            if (count == 0) return .empty;
            if (inline_len > 0 and count <= inline_len) {
                var v: Self = .{ .len = count };
                @memset(v.inline_buf[0..count], value);
                return v;
            }
            if (allZero(T, &value)) return .{ .buf = allocSliceZeroed(T, count), .len = count };
            const buf = allocSlice(T, count);
            @memset(buf, value);
            return .{ .buf = buf, .len = count };
        }

        /// `!v.resize(n, x)`: grow to `n` elements with copies of `x`,
        /// one allocation at most (growing as `push` does, so resizing
        /// up by small steps stays linear) and one `@memset`, or shrink
        /// to `n` as `truncate` does. Sema admits only a `T` that copies.
        /// Panics when `n` is negative.
        pub fn resize(self: *Self, n: Int, value: T) void {
            const want = std.math.cast(usize, n) orelse @panic("negative size");
            if (want <= self.len) return self.truncate(n);
            self.reserveTotal(want);
            const m = self.mem();
            invariant(want <= m.len);
            @memset(m.ptr[self.len..want], value);
            self.len = want;
        }

        /// `!v.extend(?s)`: append a copy of each element of `s`, growing
        /// once and copying them in with one `@memcpy`. Sema admits only
        /// a `T` that copies and holds no view, and the ownership checker
        /// keeps `s` from viewing this List, which is given a write view.
        pub fn extend(self: *Self, src: []const T) void {
            if (src.len == 0) return;
            self.reserveTotal(self.len + src.len);
            if (comptime @sizeOf(T) != 0) {
                const m = self.mem();
                invariant(self.len + src.len <= m.len);
                @memcpy(m.ptr[self.len..][0..src.len], src);
            }
            self.len += src.len;
        }

        /// `!v.extend_from_bytes(s)`: append the records the bytes of `s`
        /// hold, each its fields' bytes in declaration order, in the
        /// machine's byte order (`recordFromBytes`), growing once. Sema
        /// admits only a `T` whose every bit pattern is a value, laid
        /// out with no padding (`sema.bytesRecord`), so its size is its
        /// fields'. Panics unless `s.len` is a whole number of them.
        pub fn extend_from_bytes(self: *Self, bytes: []const u8) void {
            const size = comptime recordSize(T);
            comptime if (size == 0 or size != @sizeOf(T)) @compileError("extend_from_bytes: a record type of padding or no bytes");
            if (bytes.len % size != 0) std.debug.panic("extend_from_bytes: {d} bytes are not a whole number of {d}-byte elements", .{ bytes.len, size });
            const n = bytes.len / size;
            if (n == 0) return;
            // A large run of the program's own bytes into an empty List:
            // its pages, mapped where they lie in the executable's file
            // and copied by the kernel only where written (`alloc.mapRun`).
            if (comptime maps_runs and inline_len == 0 and recordFlat(T)) {
                if (self.len == 0 and self.buf.len == 0 and bytes.len >= fast_alloc.map_min and @intFromPtr(bytes.ptr) % @alignOf(T) == 0) {
                    if (fast_alloc.mapRun(bytes)) |p| {
                        self.buf = @as([*]T, @ptrCast(@alignCast(p)))[0..n];
                        self.len = n;
                        return;
                    }
                }
            }
            self.reserveTotal(self.len + n);
            const m = self.mem();
            invariant(self.len + n <= m.len);
            const dst = m.ptr[self.len..][0..n];
            if (comptime recordFlat(T)) {
                @memcpy(std.mem.sliceAsBytes(dst), bytes);
            } else for (dst, 0..) |*d, i| {
                d.* = recordFromBytes(T, bytes[i * size ..][0..size]);
            }
            self.len += n;
        }

        pub fn __rig_drop(self: *Self) void {
            self.clear();
            if (inline_len == 0 or self.buf.len != 0) freeSlice(T, self.buf);
            self.buf = &.{};
        }
    };
}

/// Whether `Embed` places an embedded file's bytes itself, at 16 bytes:
/// with LLVM, which assembles a module's global assembly, for ELF and
/// Mach-O. Zig's own backends (an x86-64 debug build) and other formats
/// take the bytes as `@embedFile` places them.
pub const embeds_aligned = builtin.zig_backend == .stage2_llvm and (builtin.object_format == .elf or builtin.object_format == .macho);

/// `$embed(path)`'s bytes at 16 bytes, so a List of records of any
/// alignment may hold them where they lie: the file `path`, `size` bytes,
/// which the assembler includes (`.incbin`) after a `.balign 16`, where
/// `@embedFile` would place it at 1. The emitted call names the file by
/// its absolute path, which `rig` writes as it writes the package, and
/// takes `size` from `@embedFile(path).len`, so Zig builds again when the
/// bytes change. The symbol is named for the container that holds the
/// call and for the path, so no two in a program meet. On ELF it is weak
/// and hidden in a section of its own, so the units of a split build that
/// each hold it link to one copy. On Mach-O it is local to its object: a
/// weak definition marks the executable as binding weak symbols, which
/// dyld then resolves at every launch, about 9 million instructions for
/// Trig's 238 embeds (10% of a small project's run); each unit of a split
/// build, a debug build, holds its own copy. Its section there,
/// `__TEXT,__rig_embed`, holds only embeds: in `__TEXT,__const` the
/// assembler would reach a constant of the compiler's that follows an
/// embed from the embed's symbol, by an offset past the 8 MB an arm64
/// relocation's addend holds ("addend too big for relocation").
pub fn Embed(comptime Owner: type, comptime size: usize, comptime path: []const u8) type {
    @setEvalBranchQuota(100_000);
    const macho = builtin.object_format == .macho;
    const name = std.fmt.comptimePrint("__rig_embed_{x:0>16}", .{std.hash.Wyhash.hash(0, @typeName(Owner) ++ "\x00" ++ path)});
    const symbol = (if (macho) "_" else "") ++ name;
    const text = comptime blk: {
        var quoted: []const u8 = "";
        for (path) |c| quoted = quoted ++ (if (c == '"' or c == '\\') "\\" ++ [1]u8{c} else [1]u8{c});
        break :blk (if (macho) ".pushsection __TEXT,__rig_embed\n" else ".pushsection .rodata." ++ name ++ ",\"aG\",@progbits," ++ name ++ ",comdat\n") ++
            ".balign 16\n" ++
            (if (macho) "" else ".hidden " ++ symbol ++ "\n.weak " ++ symbol ++ "\n") ++
            symbol ++ ":\n" ++
            ".incbin \"" ++ quoted ++ "\"\n" ++
            ".popsection\n";
    };
    return struct {
        comptime {
            asm (text);
        }
        pub const bytes: *align(16) const [size]u8 = @extern(*align(16) const [size]u8, .{ .name = name });
    };
}

/// The bytes of a record `T` (`List.extend_from_bytes`): a number's,
/// a `Bool`'s, or an enum's size, an array's elements', an object's
/// fields'. Each is computed once per type at compile time; the quota
/// covers an object of many fields.
fn recordSize(comptime T: type) usize {
    @setEvalBranchQuota(100_000);
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum" => @sizeOf(T),
        .array => |a| a.len * recordSize(a.child),
        .@"struct" => |st| blk: {
            var n: usize = 0;
            for (st.field_types) |F| n += recordSize(F);
            break :blk n;
        },
        else => @compileError("extend_from_bytes: no record " ++ @typeName(T)),
    };
}

/// Whether a `T` in memory is its record's bytes (`recordFromBytes`), so
/// records copy into one with `@memcpy`: each field where the record has
/// it, in an object Zig lays out in its own order or as one word.
fn recordFlat(comptime T: type) bool {
    @setEvalBranchQuota(100_000);
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum" => true,
        .array => |a| recordFlat(a.child),
        .@"struct" => |st| blk: {
            var off: usize = 0;
            for (st.field_names, st.field_types) |name, F| {
                const placed = if (st.layout == .@"packed")
                    builtin.cpu.arch.endian() == .little and @bitOffsetOf(T, name) == 8 * off
                else
                    @offsetOf(T, name) == off;
                if (!placed or !recordFlat(F)) break :blk false;
                off += recordSize(F);
            }
            break :blk off == @sizeOf(T);
        },
        else => false,
    };
}

/// The record `T` the bytes `b` hold: a number in the machine's byte
/// order, an array's elements one after another, an object's fields in
/// declaration order. A part laid out as its bytes (`recordFlat`) is one
/// `@memcpy`, and an array of other elements a loop that runs, so no
/// array is unrolled by its length. A `Bool`'s or an enum's bytes hold
/// one of its values: sema admits such a record only from an embedded
/// file, whose values the compiler checked (`sema.RecordCheck`).
fn recordFromBytes(comptime T: type, b: *const [recordSize(T)]u8) T {
    var out: T = undefined;
    if (comptime recordFlat(T) and !isPacked(T)) {
        @memcpy(std.mem.asBytes(&out), b);
        return out;
    }
    switch (@typeInfo(T)) {
        .int, .float => return @bitCast(b.*),
        .bool => return b[0] != 0,
        .@"enum" => |e| return @fromBackingInt(@intCast(@as(e.tag_type, @intCast(@as(std.meta.Int(.unsigned, 8 * @sizeOf(T)), @bitCast(b.*)))))),
        .array => |a| {
            const each = comptime recordSize(a.child);
            for (&out, 0..) |*e, i| e.* = recordFromBytes(a.child, b[i * each ..][0..each]);
        },
        .@"struct" => |st| {
            comptime var off: usize = 0;
            inline for (st.field_names, st.field_types) |name, F| {
                const each = comptime recordSize(F);
                @field(out, name) = recordFromBytes(F, b[off..][0..each]);
                off += each;
            }
        },
        else => @compileError("extend_from_bytes: no record " ++ @typeName(T)),
    }
    return out;
}

/// A packed struct, whose fields have no address of their own.
fn isPacked(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct" => |st| st.layout == .@"packed",
        else => false,
    };
}

// -----------------------------------------------------------------------------
// String
// -----------------------------------------------------------------------------

/// `String`: owned, growable bytes, UTF-8 by convention. `String(a, b)` and
/// `!t.append(a, b)` write each value as `print` does at the top level
/// (`writeValue`), with no separators; a `?String` taken from a `String` views
/// its buffer, which the ownership checker keeps from changing while a
/// view is in use.
pub const String = struct {
    list: std.ArrayList(u8) = .empty,

    /// Printed as its bytes (`writeValue`), compared by them (`eql`).
    pub const __rig_string = {};

    pub const empty: String = .{};
    /// The value a table's slot starts as (`table.defaultOf`).
    pub const __rig_default: String = .{};

    /// `String(a, b, ...)`: one block the size of its bytes. When every
    /// piece is text (a literal, a `?String`, a String), the lengths are
    /// added, the block allocated, and each piece copied into it once
    /// (`ofText`). Otherwise each piece is written once (`Spill`), on the
    /// stack while the text fits `of_stack` bytes, then allocated once at
    /// its length; longer text moves into a heap block that grows as
    /// `add` grows one.
    /// The call is out of line, one function for each tuple of pieces, so
    /// its buffer stays out of the caller's frame.
    pub inline fn of(pieces: anytype) String {
        return if (comptime allText(@TypeOf(pieces))) ofText(pieces) else ofPieces(pieces);
    }

    const of_stack = 256;

    noinline fn ofPieces(pieces: anytype) String {
        var stack: [of_stack]u8 = undefined;
        var out: Spill = .init(&stack);
        writeArgs(&out.writer, pieces) catch unreachable;
        return out.string();
    }

    /// Whether every piece of the tuple `P` is text: bytes `writeValue`
    /// writes as they are, whose length is known before any is written.
    fn allText(comptime P: type) bool {
        comptime {
            const types = @typeInfo(P).@"struct".field_types;
            for (piecesOf(P)) |p| switch (p) {
                .text => {},
                .value => |f| if (!isText(types[f])) return false,
            };
            return true;
        }
    }

    fn isText(comptime T: type) bool {
        return isStringView(T) or T == String or isStringPlace(T);
    }

    /// The bytes of a text piece.
    inline fn textOf(value: anytype) []const u8 {
        return if (comptime isStringView(@TypeOf(value))) value else value.list.items;
    }

    noinline fn ofText(pieces: anytype) String {
        const plan = comptime piecesOf(@TypeOf(pieces));
        var n: usize = 0;
        inline for (plan) |p| n += switch (p) {
            .text => |t| t.len,
            .value => |f| textOf(pieces[f]).len,
        };
        if (n == 0) return .empty;
        var t: String = .empty;
        t.list.items = allocSlice(u8, n);
        t.list.capacity = n;
        var end: usize = 0;
        inline for (plan) |p| {
            const piece: []const u8 = switch (p) {
                .text => |x| x,
                .value => |f| textOf(pieces[f]),
            };
            copyFresh(t.list.items[end..][0..piece.len], piece);
            end += piece.len;
        }
        return t;
    }

    /// `!t.append(a, b, ...)`: the pieces as `print` takes them (`piecesOf`),
    /// with no separators. Inlined, it is a straight line of appends:
    /// each run of text once, each value by the one writer of its type.
    pub inline fn add(self: *String, pieces: anytype) void {
        inline for (comptime piecesOf(@TypeOf(pieces))) |p| switch (p) {
            .text => |t| self.appendFixed(t.len, t[0..t.len]),
            .value => |f| self.addValue(pieces[f]),
        };
    }

    /// Text of `n` bytes known at compile time, appended by the one
    /// function of its length. In the program's section, where a signal
    /// may stop it: a loop of appends spends its time here, and outside
    /// the section it held its worker past its slice.
    noinline fn appendFixed(self: *String, comptime n: usize, text: *const [n]u8) linksection(program_section) void {
        self.appendBytes(text);
    }

    /// A value `add` writes: text and a String as their bytes, which the
    /// ownership checker keeps from being this String's own, anything
    /// else by the one writer of its type.
    inline fn addValue(self: *String, value: anytype) void {
        const P = @TypeOf(value);
        if (comptime isStringView(P)) return self.appendBytes(value);
        if (comptime P == String or isStringPlace(P)) return self.appendBytes(value.list.items);
        self.addValueOf(value);
    }

    noinline fn addValueOf(self: *String, value: anytype) void {
        // Formatted out of line, through std's writer: a caller in the
        // program's code pays a yield check a signal left owed meanwhile
        // (`sched.settleAt`), as a loop of appends spends its time here.
        defer if (preempt) sched.settleAt(@returnAddress());
        // The writer grows this String's bytes, which a heap profile
        // counts as the String's own growth does: as `u8`s.
        if (heap_profile) HeapProfile.within(u8);
        defer if (heap_profile) HeapProfile.leave();
        var out: std.Io.Writer.Allocating = .fromArrayList(defaultAllocator(), &self.list);
        defer self.list = out.toArrayList();
        writeValue(&out.writer, value, true) catch oom();
    }

    // The list's `items.len <= capacity` always holds, so every append
    // below tests the room once, grows when short, and then stores
    // through `items.ptr` at `items.len`: the slot is inside the
    // capacity by construction, and the new length cannot overflow
    // because it is at most the capacity. Debug builds check both (`invariant`).

    /// `!t.push(b)`: append one byte.
    pub fn push(self: *String, b: u8) void {
        const l = &self.list;
        if (l.items.len == l.capacity) growList(l, 1);
        invariant(l.items.len < l.capacity);
        l.items.ptr[l.items.len] = b;
        l.items.len +%= 1;
    }

    /// `!t.reserve(n)`: room for `n` more bytes; the length is unchanged.
    pub fn reserve(self: *String, n: Int) void {
        const extra = std.math.cast(usize, n) orelse @panic("negative size");
        const l = &self.list;
        if (l.capacity -% l.items.len < extra) growList(l, extra);
        invariant(l.capacity -% l.items.len >= extra);
    }

    /// `!t.push[T, e](v)`: append the bytes of the integer `v`, in byte
    /// order `endian`, in one write.
    pub fn pushInt(self: *String, comptime T: type, value: T, comptime endian: Endian) void {
        const n = @divExact(@bitSizeOf(T), 8);
        const l = &self.list;
        const used = l.items.len;
        if (l.capacity -% used < n) growList(l, n);
        invariant(l.capacity -% used >= n);
        const Bits = @Int(.unsigned, @bitSizeOf(T));
        const raw: Bits = @bitCast(value);
        // One store of the whole integer, through an unaligned pointer
        // at `used`; `used + n <= capacity` puts all `n` bytes inside
        // the allocation, and keeps `used + n` from overflowing.
        const dst: *align(1) Bits = @ptrCast(l.items.ptr + used);
        dst.* = if (n > 1 and zigEndian(endian) != builtin.cpu.arch.endian()) @byteSwap(raw) else raw;
        l.items.len = used +% n;
    }

    /// `!t.push(v, keep: k)` of a vector of bytes, and
    /// `!t.push[T, e](w, keep: k)` of an integer: append the first `k`
    /// bytes of `v`, in byte order `endian` for an integer. Room is made
    /// for all of `v`, which one unaligned store writes after the
    /// length; the length then grows by `k`, so the bytes past it are
    /// spare capacity that no String operation reads. Panics unless
    /// `0 <= k <= @sizeOf(T)`.
    pub fn pushKeep(self: *String, comptime T: type, value: T, count: Int, comptime endian: Endian) void {
        const is_vector = @typeInfo(T) == .vector;
        const n = if (is_vector) @typeInfo(T).vector.len else @sizeOf(T);
        const k = std.math.cast(usize, count) orelse keepPanic(count, n);
        if (k > n) keepPanic(count, n);
        const l = &self.list;
        const used = l.items.len;
        if (l.capacity -% used < n) growList(l, n);
        invariant(l.capacity -% used >= n);
        // One store of all `n` bytes at `used`, through an unaligned
        // pointer; `used + n <= capacity` puts them inside the allocation.
        const dst = l.items.ptr + used;
        if (comptime is_vector) {
            if (comptime wideVector(T, n)) {
                const p: *align(1) T = @ptrCast(dst);
                p.* = value;
            } else if (comptime smallVector(n)) {
                const p: *align(1) @Int(.unsigned, n * 8) = @ptrCast(dst);
                p.* = @bitCast(value);
            } else dst[0..n].* = @bitCast(value);
        } else {
            const p: *align(1) T = @ptrCast(dst);
            p.* = if (n > 1 and zigEndian(endian) != builtin.cpu.arch.endian()) @byteSwap(value) else value;
        }
        l.items.len = used +% k;
    }

    noinline fn keepPanic(count: Int, n: usize) noreturn {
        @branchHint(.cold);
        std.debug.panic("`keep: {d}` is outside 0..{d}, the bytes pushed", .{ count, n });
    }

    /// A String of `bytes_`, in a block of their length.
    pub fn ofBytes(bytes_: []const u8) String {
        var t: String = .empty;
        if (bytes_.len == 0) return t;
        const buf = allocSlice(u8, bytes_.len);
        copyFresh(buf, bytes_);
        t.list.items = buf;
        t.list.capacity = buf.len;
        return t;
    }

    /// Room for `extra` more bytes, as a slice of exactly that length
    /// past the String's bytes, for a reader to fill before it adds to
    /// the length what came. A String short of room grows as every
    /// append does (`growBy`), through the allocator's raw calls, so a
    /// safe build writes nothing over it: a read that makes room for
    /// 64 MiB and gets five bytes leaves the rest untouched, holding no
    /// pages. An empty String grows to exactly `extra`.
    pub fn roomFor(self: *String, extra: usize) []u8 {
        const l = &self.list;
        const used = l.items.len;
        if (l.capacity -% used < extra) growList(l, extra);
        invariant(l.capacity -% used >= extra);
        return (l.items.ptr + used)[0..extra];
    }

    /// The buffer cut to the bytes the String holds, freed when it holds
    /// none: after a read into room it did not fill.
    pub fn fit(self: *String) void {
        const l = &self.list;
        if (l.capacity == l.items.len) return;
        const buf = reallocSlice(u8, l.allocatedSlice(), l.items.len);
        l.items = buf;
        l.capacity = buf.len;
    }

    /// Append `bytes_`, which does not alias this String's buffer.
    pub fn appendBytes(self: *String, bytes_: []const u8) void {
        const l = &self.list;
        const used = l.items.len;
        if (l.capacity -% used < bytes_.len) growList(l, bytes_.len);
        invariant(l.capacity -% used >= bytes_.len);
        {
            // Both are `bytes_.len` long; a move, so it is right even if
            // `bytes_` were this String's own spare capacity.
            @setRuntimeSafety(proven_checks);
            @memmove((l.items.ptr + used)[0..bytes_.len], bytes_);
        }
        l.items.len = used +% bytes_.len;
    }

    /// `@memcpy` into `dst`, a block just allocated, which therefore
    /// overlaps no other memory, of `src.len` bytes.
    inline fn copyFresh(dst: []u8, src: []const u8) void {
        invariant(dst.len == src.len);
        // `dst` is new and as long as `src`: they match and are apart.
        @setRuntimeSafety(proven_checks);
        @memcpy(dst, src);
    }

    /// Room in `l` for `extra` more bytes, through `growBy`.
    inline fn growList(l: *std.ArrayList(u8), extra: usize) void {
        const used = l.items.len;
        const buf = growBy(l.allocatedSlice(), used, extra);
        l.items = buf[0..used];
        l.capacity = buf.len;
    }

    /// A buffer with room for `extra` bytes past the first `used` of
    /// `held`, a String's whole buffer: `held` itself when it has the
    /// room, else a larger one holding those bytes. The one place a
    /// String grows. Out of line, so each append stays small enough to
    /// inline, and by value, a slice in and a slice out, so no String's
    /// address passes to a call: a String local's pointer, length, and
    /// capacity stay in registers through a loop of appends.
    noinline fn growBy(held: []u8, used: usize, extra: usize) []u8 {
        const want = std.math.add(usize, used, extra) catch oom();
        if (want <= held.len) return held;
        return reallocSlice(u8, held, @max(want, 16, held.len +| held.len / 2));
    }

    /// `!t.clear()`: empty, keeping the buffer.
    pub fn clear(self: *String) void {
        self.list.items.len = 0;
    }

    /// `!t.truncate(n)`: keep the first `n` bytes, keeping the buffer.
    /// Panics unless `0 <= n <= len` and byte `n` starts a char: the
    /// end, or a byte that is no UTF-8 continuation byte.
    pub fn truncate(self: *String, n: Int) void {
        const items = self.list.items;
        const want = std.math.cast(usize, n) orelse @panic("truncate: a negative length");
        if (want > items.len) @panic("truncate: a length past the end of the text");
        if (want < items.len and items[want] & 0xC0 == 0x80) @panic("truncate: a length inside a char");
        self.list.items.len = want;
    }

    /// The bytes, as a `?String`: `?t[..]`, `?t` where a `?String` goes.
    pub fn bytes(self: String) []const u8 {
        return self.list.items;
    }

    /// `t.len`, which needs no test (`heldLen`).
    pub fn length(self: String) Int {
        return heldLen(self.list.items.len);
    }

    /// `+t`: a new String holding the same bytes.
    pub fn clone(self: String) String {
        var t: String = .empty;
        if (self.list.items.len == 0) return t;
        const buf = allocSlice(u8, self.list.items.len);
        copyFresh(buf, self.list.items);
        t.list.items = buf;
        t.list.capacity = buf.len;
        return t;
    }

    pub fn __rig_drop(self: *String) void {
        freeSlice(u8, self.list.allocatedSlice());
        self.list = .empty;
    }
};

// -----------------------------------------------------------------------------
// Type names
// -----------------------------------------------------------------------------

// `$name(T)` of a type parameter: the name of the instance, as Rig writes
// it. The runtime holds no Rig name. The emitter writes every name from
// sema's type printer: into each type it emits, and into the table of
// each module that asks. This follows the shape of a Zig type between
// them, as the printer spells each shape.
//
// The table, `names` (`__rig_names` in the module), has:
//   .module    the module asking, as a `__rig_name` names its module;
//   .imports   each module it imports, and what its types are qualified
//              with there (`.{ "geo", "geo." }`);
//   .types     each built-in type, and its name;
//   .generics  each of the runtime's generic types, and its spelling:
//              strings, and the index of each argument.
// A type the emitter writes declares `__rig_name`: `.module`, its module
// (empty for the root), and `.name`, its spelling: strings, and each of
// its parameters, a type or a compile-time integer.

/// The name of `x`, a type or a compile-time integer, as the module
/// whose table is `names` writes it.
pub fn typeName(comptime x: anytype, comptime names: anytype) []const u8 {
    return comptime nameOf(x, names);
}

fn nameOf(comptime x: anytype, comptime names: anytype) []const u8 {
    if (@TypeOf(x) != type) return std.fmt.comptimePrint("{d}", .{x});
    const T = x;
    if (builtinName(T, names)) |name| return name;
    if (comptime isOptStruct(T)) return suffixedName(Payload(T), "?", names);
    return switch (@typeInfo(T)) {
        .optional => |o| suffixedName(o.child, "?", names),
        .error_union => |e| suffixedName(e.payload, "!", names),
        .error_set => |e| errorSetName(e.error_names.?[0], names),
        .array => |a| std.fmt.comptimePrint("[{d}]", .{a.len}) ++ nameOf(a.child, names),
        .vector => |v| "Simd[" ++ nameOf(v.child, names) ++ std.fmt.comptimePrint(", {d}]", .{v.len}),
        // A function, or a strong handle. A type parameter holds no view
        // or slice: its instance is a type the generic body may copy.
        .pointer => |p| if (@typeInfo(p.child) == .@"fn")
            fnName(@typeInfo(p.child).@"fn".param_types, @typeInfo(p.child).@"fn".return_type.?, names)
        else if (isShared(T))
            handleName("*", @FieldType(p.child, "value"), names)
        else
            @compileError("rig.typeName: no Rig name for " ++ @typeName(T)),
        .@"struct", .@"union", .@"enum" => if (comptime isWideMask(T))
            "Simd[" ++ nameOf(bool, names) ++ std.fmt.comptimePrint(", {d}]", .{T.__rig_mask})
        else if (@hasDecl(T, decl(.symbol)))
            "Symbol"
        else if (@hasDecl(T, decl(.name)))
            qualifier(T.__rig_name.module, names) ++ spell(T.__rig_name.name, .{}, names)
        else if (@hasDecl(T, "__rig_weak"))
            handleName("~", T.__rig_weak, names)
        else if (@hasDecl(T, "__rig_api_object"))
            T.__rig_api_object[0] ++ "{" ++ qualifier(T.__rig_api_object[1].__rig_name.module, names) ++ T.__rig_api_object[1].__rig_name.name ++ T.__rig_api_object[2] ++ "}"
        else if (@hasDecl(T, "__rig_box"))
            handleName("^", @typeInfo(@FieldType(T, "value")).pointer.child, names)
        else if (@hasDecl(T, "__rig_fn"))
            fnName(T.__rig_fn[0], T.__rig_fn[1], names)
        else
            genericName(T, names),
        else => @compileError("rig.typeName: no Rig name for " ++ @typeName(T)),
    };
}

fn builtinName(comptime T: type, comptime names: anytype) ?[]const u8 {
    inline for (names.types) |entry| if (entry[0] == T) return entry[1];
    return null;
}

/// An instance of one of the runtime's generic types, which declares
/// its arguments, `__rig_args`.
fn genericName(comptime T: type, comptime names: anytype) []const u8 {
    if (@hasDecl(T, "__rig_args")) inline for (names.generics) |g| {
        if (@typeInfo(@TypeOf(g[0])).@"fn".param_types.len == T.__rig_args.len and @call(.auto, g[0], T.__rig_args) == T)
            return spell(g[1], T.__rig_args, names);
    };
    @compileError("rig.typeName: no Rig name for " ++ @typeName(T));
}

/// A spelling: each string as it is, and each other part named, an
/// index standing for that argument of `args`.
fn spell(comptime parts: anytype, comptime args: anytype, comptime names: anytype) []const u8 {
    var out: []const u8 = "";
    inline for (parts) |part| out = out ++ switch (@typeInfo(@TypeOf(part))) {
        .pointer => part,
        // An argument that is a value (`List[T, inline: n]`'s `n`) is
        // its number.
        .comptime_int => if (@TypeOf(args[part]) == type) nameOf(args[part], names) else std.fmt.comptimePrint("{d}", .{args[part]}),
        else => nameOf(part, names),
    };
    return out;
}

/// What a type of `module` is qualified with where `names` is written:
/// nothing in its own module, or the root's, the name it is imported
/// under, or else its own name.
fn qualifier(comptime module: []const u8, comptime names: anytype) []const u8 {
    if (module.len == 0 or std.mem.eql(u8, module, names.module)) return "";
    inline for (names.imports) |imp| if (std.mem.eql(u8, imp[0], module)) return imp[1];
    return module ++ ".";
}

/// An error set, by one of its errors' names, which the emitter writes
/// as `module.Set.error` (`Set.error` in the root).
fn errorSetName(comptime error_name: []const u8, comptime names: anytype) []const u8 {
    const set = error_name[0..std.mem.lastIndexOfScalar(u8, error_name, '.').?];
    const dot = std.mem.lastIndexOfScalar(u8, set, '.') orelse return set;
    return qualifier(set[0..dot], names) ++ set[dot + 1 ..];
}

/// A function type: `fun(A, B) -> R`, or `sub(A)` returning nothing,
/// `sub(A)!` when it may fail. Its parameters are types, or a Zig
/// function's (`?type`).
fn fnName(comptime params: anytype, comptime R: type, comptime names: anytype) []const u8 {
    var list: []const u8 = "";
    inline for (params, 0..) |P, i| {
        const T = if (@TypeOf(P) == type) P else P.?;
        // The slot a failure's fields go in is no parameter Rig writes.
        if (T == ErrSlot and i == params.len - 1) continue;
        list = list ++ (if (i > 0) ", " else "") ++ nameOf(T, names);
    }
    if (R == void) return "sub(" ++ list ++ ")";
    if (@typeInfo(R) == .error_union and @typeInfo(R).error_union.payload == void) return "sub(" ++ list ++ ")!";
    return "fun(" ++ list ++ ") -> " ++ nameOf(R, names);
}

/// `T?` / `T!`, with `T` in parentheses when a suffix cannot follow it,
/// as the printer writes them.
fn suffixedName(comptime T: type, comptime suffix: []const u8, comptime names: anytype) []const u8 {
    const doubled = std.mem.eql(u8, suffix, "?") and builtinName(T, names) == null and isOptional(T);
    if (doubled or takesNoSuffix(T, names)) return "(" ++ nameOf(T, names) ++ ")" ++ suffix;
    return nameOf(T, names) ++ suffix;
}

/// An array or a function, or a handle to one: a type whose spelling a
/// suffix cannot follow.
fn takesNoSuffix(comptime T: type, comptime names: anytype) bool {
    // A built-in type's name takes a suffix, unless it is a view's: `?String`.
    if (builtinName(T, names)) |name| return name[0] == '?';
    return switch (@typeInfo(T)) {
        .array => true,
        .pointer => |p| if (isShared(T)) takesNoSuffix(@FieldType(p.child, "value"), names) else true,
        .@"struct" => if (@hasDecl(T, "__rig_weak"))
            takesNoSuffix(T.__rig_weak, names)
        else if (@hasDecl(T, "__rig_box"))
            takesNoSuffix(@typeInfo(@FieldType(T, "value")).pointer.child, names)
        else
            @hasDecl(T, "__rig_fn"),
        else => false,
    };
}

/// `*T` / `~T` / `^T`, with `T` in parentheses when it is suffixed.
fn handleName(comptime sigil: []const u8, comptime T: type, comptime names: anytype) []const u8 {
    // A box of a read view is written `^?T`; a handle holds no view.
    const view = if (builtinName(T, names)) |name| name[0] == '?' and sigil[0] != '^' else false;
    const suffixed = view or isOptional(T) or @typeInfo(T) == .error_union;
    return if (suffixed) sigil ++ "(" ++ nameOf(T, names) ++ ")" else sigil ++ nameOf(T, names);
}

// -----------------------------------------------------------------------------
// Zig-backed declarations
// -----------------------------------------------------------------------------

/// The check the emitter writes for each Zig-backed declaration of the
/// standard library (`extern zig "file.zig"`): its function in the Zig
/// file has exactly the type its Rig signature lowers to, so a call the
/// checker accepts passes and returns what Rig says it does. `Errors` is
/// every error of the module's error sets. Where the Rig signature can
/// fail (`anyerror!T`), the Zig function returns `E!T` instead, for an
/// error set `E` it names, each error of which is in `Errors`: so a
/// failure is always one of the module's Rig errors.
pub fn expectShim(comptime f: anytype, comptime Rig: type, comptime Errors: type, comptime name: []const u8) void {
    const F = @TypeOf(f);
    const rig_ret = @typeInfo(Rig).@"fn".return_type.?;
    if (@typeInfo(rig_ret) != .error_union) {
        if (F != Rig and !inlineOf(F, Rig)) shimMismatch(F, @typeName(Rig), name);
        return;
    }
    const rig_name = @typeName(Rig);
    const lowered = rig_name[0 .. rig_name.len - @typeName(rig_ret).len] ++ "E!" ++ @typeName(@typeInfo(rig_ret).error_union.payload) ++ ", for an error set E of module `" ++ moduleOf(name) ++ "`";
    const fi = switch (@typeInfo(F)) {
        .@"fn" => |fi| fi,
        else => shimMismatch(F, lowered, name),
    };
    const ri = @typeInfo(Rig).@"fn";
    const ret = fi.return_type orelse shimMismatch(F, lowered, name);
    // It may take the slot its failure's fields go in, last (`failText`).
    const n = if (shimTakesSlot(f, ri.param_types.len)) ri.param_types.len else fi.param_types.len;
    if (@typeInfo(ret) != .error_union or fi.attrs.varargs or n != ri.param_types.len or
        @typeInfo(ret).error_union.payload != @typeInfo(rig_ret).error_union.payload or
        !std.meta.eql(fi.attrs.@"callconv", ri.attrs.@"callconv")) shimMismatch(F, lowered, name);
    for (fi.param_types[0..n], ri.param_types, fi.param_attrs[0..n], ri.param_attrs) |p, q, pa, qa| if (p != q or pa.@"noalias" != qa.@"noalias") shimMismatch(F, lowered, name);
    const set = @typeInfo(@typeInfo(ret).error_union.error_set).error_set.error_names orelse
        @compileError("rig: the Zig function of `" ++ name ++ "` returns `anyerror`; it must name the errors it returns, each an error of module `" ++ moduleOf(name) ++ "`");
    const allowed = @typeInfo(Errors || Stop).error_set.error_names.?;
    for (set) |e| {
        const known = for (allowed) |a| {
            if (std.mem.eql(u8, a, e)) break true;
        } else false;
        if (!known) @compileError("rig: the Zig function of `" ++ name ++ "` returns `error." ++ e ++ "`, which is not an error of module `" ++ moduleOf(name) ++ "`: its errors are named `error.@\"" ++ moduleOf(name) ++ ".Set.name\"`");
    }
}

/// Whether `F` is the function type `Rig` called inline: a Zig-backed
/// function may be an `inline fn`, so that a call on constants is a
/// constant (`target.has_feature(.avx2)`, a fact of the target).
fn inlineOf(comptime F: type, comptime Rig: type) bool {
    const fi = switch (@typeInfo(F)) {
        .@"fn" => |fi| fi,
        else => return false,
    };
    const ri = @typeInfo(Rig).@"fn";
    if (fi.attrs.@"callconv" != .@"inline" or fi.attrs.varargs or fi.is_generic or fi.return_type != ri.return_type or fi.param_types.len != ri.param_types.len) return false;
    for (fi.param_types, ri.param_types, fi.param_attrs, ri.param_attrs) |p, q, pa, qa| if (p != q or pa.@"noalias" != qa.@"noalias") return false;
    return true;
}

fn shimMismatch(comptime F: type, comptime lowered: []const u8, comptime name: []const u8) noreturn {
    @compileError("rig: the Zig function of `" ++ name ++ "` has type " ++ @typeName(F) ++ ", but its Rig signature lowers to " ++ lowered);
}

/// The module of the declaration `std.NAME.decl`.
fn moduleOf(comptime name: []const u8) []const u8 {
    return name[0 .. std.mem.findScalarLast(u8, name, '.') orelse 0];
}

// -----------------------------------------------------------------------------
// Integers and indexing
// -----------------------------------------------------------------------------

/// Convert a Rig index of any integer type to `usize`, panicking unless
/// `0 <= i < count`, for a `count` of any size: a signed `i` takes a
/// sign test and a bound test. A held count takes one (`indexHeld`).
pub fn index(i: anytype, count: usize) usize {
    const idx = std.math.cast(usize, i) orelse indexPanic();
    if (idx >= count) indexPanic();
    return idx;
}

/// `index` against a `count` of at most `2^63`, as a held length is
/// (`heldLen`), and one past it: one compare (`heldOffset`). A plain
/// function, as `index` is, so a debug build's trace names the caller.
pub fn indexHeld(i: anytype, count: usize) usize {
    return heldOffset(i, count) orelse indexPanic();
}

/// `i` as a `usize` when `0 <= i < count`, else null, for a `count` of at
/// most `2^63`. A signed `i` read as unsigned is below `count` exactly
/// when `0 <= i < count`, since a negative one reads as at least `2^63`:
/// one compare where a sign test and a bound test make two, as
/// `offsetBelow` makes it for a compile-time count.
inline fn heldOffset(i: anytype, count: usize) ?usize {
    invariant(@as(u64, count) <= 1 << 63);
    const info = @typeInfo(@TypeOf(i));
    if (comptime info == .int and info.int.signedness == .signed and info.int.bits <= 64) {
        const u: u64 = @bitCast(@as(i64, i));
        if (u >= count) return null;
        // Exact: below `count`, which a `usize` holds.
        return @truncate(u);
    }
    const idx = std.math.cast(usize, i) orelse return null;
    return if (idx < count) idx else null;
}

/// `index` against `items.len`: one compare when that length is held
/// (`lenHeld`), two for a slice of zero-bit elements, whose length no
/// memory bounds.
inline fn indexIn(items: anytype, i: anytype) usize {
    if (comptime lenHeld(@TypeOf(items))) return indexHeld(i, items.len);
    return index(i, items.len);
}

/// `i` as a slot of `items`, or null when out of range: `indexIn`'s
/// tests, for a read that gives null.
inline fn offsetIn(items: anytype, i: anytype) ?usize {
    if (comptime lenHeld(@TypeOf(items))) return heldOffset(i, items.len);
    const idx = std.math.cast(usize, i) orelse return null;
    return if (idx < items.len) idx else null;
}

/// `index` against a compile-time `n`, as an array's length or a
/// table's is: one compare. A debug build calls it, so a panic's trace
/// names the program's line, which an inline function's would not.
pub const indexBelow = if (builtin.mode == .debug) indexBelowCalled else indexBelowInline;

fn indexBelowCalled(i: anytype, comptime n: u64) usize {
    return indexBelowInline(i, n);
}

inline fn indexBelowInline(i: anytype, comptime n: u64) usize {
    if (comptime n > std.math.maxInt(usize)) @compileError("rig.indexBelow: a count past the address space");
    const info = @typeInfo(@TypeOf(i));
    if (comptime info == .int and info.int.signedness == .signed and info.int.bits <= 64 and n <= 1 << 63) {
        // One compare, as `offsetBelow` makes it.
        const u: u64 = @bitCast(@as(i64, i));
        if (u >= n) indexPanic();
        // Exact: below `n`, which a `usize` holds.
        return @truncate(u);
    }
    // An unsigned `i` has no sign to test: `index`'s one compare.
    return index(i, n);
}

/// `i` as a `u64` when `0 <= i < n`, else null. A signed `i` read as
/// unsigned is below `n` exactly when `0 <= i < n`, since a negative one
/// reads as at least `2^63`: one compare where a sign test and a bound
/// test make two. Above `2^63`, `n` takes both.
pub inline fn offsetBelow(i: anytype, comptime n: u64) ?u64 {
    const info = @typeInfo(@TypeOf(i));
    if (comptime info == .int and info.int.signedness == .signed and info.int.bits <= 64 and n <= 1 << 63) {
        const u: u64 = @bitCast(@as(i64, i));
        return if (u < n) u else null;
    }
    const v = std.math.cast(u64, i) orelse return null;
    return if (v < n) v else null;
}

/// A Rig enum's value, stated to the optimizer as one of its named
/// tags: `switch (rig.namedTag(k))` in an optimized build makes no test
/// that `k` holds a named tag, which Zig's safe mode makes before each
/// switch on an enum. Safe Rig makes an enum's value only by naming a
/// variant or by a checked conversion (`E.from_int`, `E.from_text`), so
/// it always holds one. A debug build keeps Zig's test, which checks the
/// fact, as `proven_checks` does. An enum whose tags are not one run of
/// integers keeps it too: a range is what the optimizer folds.
pub inline fn namedTag(e: anytype) @TypeOf(e) {
    const E = @TypeOf(e);
    if (comptime proven_checks or @typeInfo(E) != .@"enum") return e;
    const info = @typeInfo(E).@"enum";
    const values = info.field_values;
    if (comptime info.mode != .exhaustive or values.len < 2) return e;
    comptime var lo = values[0];
    comptime var hi = values[0];
    inline for (values) |x| {
        lo = @min(lo, x);
        hi = @max(hi, x);
    }
    // A run of integers, and not every value of the tag type, which Zig
    // has no test for.
    if (comptime hi - lo + 1 != values.len or values.len == 1 << @bitSizeOf(info.tag_type)) return e;
    // `lo <= tag <= hi` by how safe Rig makes an enum (above).
    @setRuntimeSafety(false);
    const v = @backingInt(e);
    if (v < lo or v > hi) unreachable;
    return e;
}

// A duration form becomes a value here (`sema.Duration`): `T` is
// std.time's `Duration`, whose fields are its whole seconds `s` and the
// nanoseconds after them `nano`, of one sign (`sema.duration.fields`);
// an `i128` of nanoseconds, one part of a sum (`sema.DurationParts`); or
// an `i64` of nanoseconds, what the scheduler takes (`time.after`,
// `per:`). Each form converts one of three ways, as the checker decided
// (`sema.Duration.how`): `total`, which cannot fail (a constant the
// checker checked, an `Int` of a unit below a second); `folded`, the
// `Try` twins, which give the callee's own error for the call's `!`; and
// `clamped`, a wait's, the `Clamp` twins, which wait as long as they
// can. None panics on a value the checker let through.

/// `ns` nanoseconds as `T`, or null beyond its range; an `i64` is
/// clamped.
inline fn durationOf(comptime T: type, ns: i128) ?T {
    if (comptime T == i128) return ns;
    if (comptime T == i64) return @intCast(std.math.clamp(ns, std.math.minInt(i64), std.math.maxInt(i64)));
    if (!arith.durationHolds(ns)) return null;
    return .{ .s = @intCast(@divTrunc(ns, arith.ns_per_s)), .nano = @intCast(@rem(ns, arith.ns_per_s)) };
}

/// `ns` nanoseconds as `T`, the longest or shortest beyond its range.
inline fn durationClamped(comptime T: type, ns: i128) T {
    return durationOf(T, std.math.clamp(ns, -arith.duration_max_ns, arith.duration_max_ns)).?;
}

/// A form the checker found cannot fail did: a bug in Rig.
fn durationBug() noreturn {
    @branchHint(.cold);
    @panic("rig: a duration the compiler checked is beyond a Duration's range (compiler bug)");
}

/// What a duration form does beyond its type's range
/// (`sema.DurationHow`): `.total`, a form that never is (a unit below a
/// second, or a constant the checker checked); `.clamped`, a wait's, which
/// takes the longest duration; or the callee's own error, of a set of its
/// own so that it joins the callee's declared set, which it fails with. A
/// `Float` form that fails gives a pair, its error beyond the range and
/// its error for a number that is not finite.
fn DurationAs(comptime T: type, comptime how: anytype) type {
    return switch (@typeInfo(@TypeOf(how))) {
        .error_set => @TypeOf(how)!T,
        .@"struct" => (@TypeOf(how[0]) || @TypeOf(how[1]))!T,
        else => T,
    };
}

/// `ns` nanoseconds as `T`, beyond the range as `how` says.
inline fn durationAs(comptime T: type, ns: i128, comptime how: anytype) DurationAs(T, how) {
    if (comptime @typeInfo(@TypeOf(how)) == .error_set) return durationOf(T, ns) orelse how;
    if (comptime how == .clamped) return durationClamped(T, ns);
    comptime std.debug.assert(how == .total);
    return durationOf(T, ns) orelse durationBug();
}

/// A duration of `n` units of `unit` nanoseconds.
pub inline fn durationInt(comptime T: type, n: i64, comptime unit: i64, comptime how: anytype) DurationAs(T, how) {
    return durationAs(T, @as(i128, n) * unit, how);
}

/// A duration of `x` units of `unit` nanoseconds, rounded to the nearest
/// whole nanosecond, a half away from zero: a constant the checker
/// checked (`.total`), or a number that fails with the callee's errors.
pub fn durationFloat(comptime T: type, x: f64, comptime unit: i64, comptime how: anytype) DurationAs(T, how) {
    if (comptime @typeInfo(@TypeOf(how)) == .@"struct") return durationOf(T, arith.floatToNs(x, unit) orelse return how[1]) orelse how[0];
    comptime std.debug.assert(how == .total);
    return durationOf(T, arith.floatToNs(x, unit) orelse durationBug()) orelse durationBug();
}

/// The sum of `parts`, each an `i128` of nanoseconds, as `T`: a duration
/// given by several units' keywords, `time.sleep(hours: 1, minutes:
/// 30)` (`sema.DurationParts`).
pub inline fn durationSum(comptime T: type, parts: anytype, comptime how: anytype) DurationAs(T, how) {
    return durationAs(T, partsNs(parts), how);
}

/// The sum of a duration's parts, each within 2^100 nanoseconds, so
/// that six never leave an `i128`.
inline fn partsNs(parts: anytype) i128 {
    var ns: i128 = 0;
    inline for (parts) |p| ns += p;
    return ns;
}

/// The nanoseconds of `d`, std.time's `Duration`, for a wait that takes
/// an `i64` of them (`time.after`, `per:`): clamped, as a wait is.
pub inline fn durationNs(d: anytype) i64 {
    return durationOf(i64, @as(i128, d.s) * arith.ns_per_s + d.nano).?;
}

/// A float about to be converted to an integer type, panicking if it is
/// NaN, which `@trunc`'s own range check does not catch.
pub fn notNan(x: anytype) @TypeOf(x) {
    if (comptime builtin.optimize.runtimeSafety()) if (std.math.isNan(x)) @panic("integer part of floating point value out of bounds");
    return x;
}

/// `x.abs()`: the magnitude of a signed integer, which panics at the
/// type's minimum as `-x` does, or of a float, whose sign bit it clears
/// (`-0.0` gives `0.0`).
pub inline fn abs(x: anytype) @TypeOf(x) {
    if (@typeInfo(@TypeOf(x)) == .float) return @abs(x);
    // A run-time copy, so that a constant minimum overflows at run time,
    // where a safe build panics, and not at compile time.
    var v = x;
    _ = &v;
    return if (v < 0) -v else v;
}

/// `n.pow(k)`: `base` to the power `power`, exact, by squaring, whose
/// `*` panics on overflow as Rig's does; a negative `power`, which has
/// no integer answer, panics. A power of constants never gets here: the
/// checker computes it, and rejects one that overflows or a negative
/// power at compile time, as it does constant `*` (`StdFormCheck.powCall`).
pub fn powInt(base: anytype, power: anytype) @TypeOf(base) {
    if (comptime @typeInfo(@TypeOf(power)).int.signedness == .signed) {
        if (power < 0) @panic("pow: the power is negative; `math.pow(Float(n), Float(k))` gives the fraction");
    }
    var result: @TypeOf(base) = 1;
    var b = base;
    var e = power;
    while (e > 0) {
        if (e & 1 == 1) result *= b;
        e >>= 1;
        if (e > 0) b *= b;
    }
    return result;
}

/// `x.fraction()`: the fraction of `frexp`, in [0.5, 1) in magnitude.
pub fn frexpFraction(x: anytype) @TypeOf(x) {
    return std.math.frexp(x).significand;
}

/// `x.exponent()`: the exponent of `frexp`; 0 for an infinity or a NaN,
/// as Go's.
pub fn frexpExponent(x: anytype) i64 {
    if (!std.math.isFinite(x)) return 0;
    return std.math.frexp(x).exponent;
}

/// The variant of plain enum `E` whose integer value is `n`, or null.
/// When `E`'s values fill a range `lo..hi`, as an enum declaring no
/// values does from 0, `n` is tested against the range and cast; else a
/// `switch` over `E`'s values decides, which Zig lowers to a jump table
/// or a tree of compares. On a 352-variant enum a hit costs 0.2 ns,
/// against 50 ns for scanning the values and 2.6 ns for a binary search;
/// on 2,228 values spread apart, 1.2 ns against 265 and 4.4.
pub fn enumFromInt(comptime E: type, n: anytype) Opt(E) {
    const info = @typeInfo(E).@"enum";
    const vs = info.field_values;
    const lo, const hi = comptime span: {
        @setEvalBranchQuota(2 * vs.len + 1000);
        var lo = vs[0];
        var hi = vs[0];
        for (vs) |v| {
            lo = @min(lo, v);
            hi = @max(hi, v);
        }
        break :span .{ lo, hi };
    };
    if (hi - lo + 1 == vs.len) {
        if (n < lo or n > hi) return pack(Opt(E), null);
        return pack(Opt(E), @as(E, @fromBackingInt(@intCast(n))));
    }
    const tag = std.math.cast(info.tag_type, n) orelse return pack(Opt(E), null);
    return switch (@as(OpenEnum(E), @fromBackingInt(tag))) {
        _ => pack(Opt(E), null),
        // The prong is a variant's value: Zig's test that it names one
        // would decide again what the switch did.
        else => named: {
            @setRuntimeSafety(false);
            break :named pack(Opt(E), @as(E, @fromBackingInt(tag)));
        },
    };
}

/// Plain enum `E` made non-exhaustive: its variants, and every other
/// value of its tag type as `_`.
fn OpenEnum(comptime E: type) type {
    const info = @typeInfo(E).@"enum";
    const values = comptime values: {
        @setEvalBranchQuota(2 * info.field_values.len + 1000);
        var out: [info.field_values.len]info.tag_type = undefined;
        for (&out, info.field_values) |*o, v| o.* = v;
        break :values out;
    };
    return @Enum(info.tag_type, .nonexhaustive, info.field_names, &values);
}

/// `e.text`: the Rig name of plain enum value `e`'s variant (`rigName`),
/// or of the value a write view of it points at.
pub fn enumText(e: anytype) []const u8 {
    const v = switch (@typeInfo(@TypeOf(e))) {
        .pointer => e.*,
        else => e,
    };
    if (comptime @hasDecl(@TypeOf(v), decl(.symbol))) return @TypeOf(v).text(v);
    return rigName(@tagName(v));
}

/// `E.from_text(word)`: the variant of plain enum `E` named `word`, or
/// null. `names` is the table of `E`'s names in declaration order, which
/// the compiler emits for each enum the program calls `from_text` on.
pub fn enumFromText(comptime E: type, names: NameTable, word: []const u8) ?E {
    const i = names.find(word) orelse return null;
    return std.enums.values(E)[i];
}

/// A fixed set of names, each found by its text with no allocation: a
/// plain enum's variants for `E.from_text(word)`. The compiler builds
/// the table and emits it as constant data (`src/nametable.zig`); `find`
/// gives a name's index in `names`.
///
/// The table is open-addressed: `tags.len` slots, a power of two of at
/// least 16, at most four fifths full. A word hashes once (`hashOf`),
/// starts at the slot the hash's low bits give, and walks on to the
/// first empty slot. A slot's tag is 0 when it is empty, and otherwise
/// `tagOf` of its name's hash, so a name's bytes are compared only where
/// the tag agrees; `slots` holds each full slot's index into `names`.
/// Measured against comparing the names one by one, the table wins every
/// miss at every size, and loses only a hit among a few names, by 1 to
/// 2 ns (bench/names/README.md), so every set of names gets one.
pub const NameTable = struct {
    names: []const []const u8,
    tags: []const u8,
    slots: []const u32,

    pub fn hashOf(word: []const u8) u64 {
        return std.hash.Wyhash.hash(0, word);
    }

    /// The top seven bits of hash `h`, and the eighth set, so no tag is
    /// the empty slot's 0.
    pub fn tagOf(h: u64) u8 {
        return @as(u8, @intCast(h >> 57)) | 0x80;
    }

    pub fn find(t: NameTable, word: []const u8) ?u32 {
        const h = hashOf(word);
        const tag = tagOf(h);
        const last = t.tags.len - 1;
        var i: usize = @intCast(h & last);
        while (true) : (i = (i + 1) & last) {
            const slot_tag = t.tags[i];
            if (slot_tag == 0) return null;
            if (slot_tag == tag) {
                const id = t.slots[i];
                if (bytesEql(t.names[id], word)) return id;
            }
        }
    }
};

/// `for x in <a` of an array whose elements move: each element handed
/// over in order; those not handed over (the loop left early) are
/// dropped, last first, as the array would drop them.
pub fn ArrayIntoIter(comptime A: type) type {
    const T = @typeInfo(A).array.child;
    return struct {
        items: A,
        next_index: usize = 0,

        pub fn next(it: *@This()) Opt(T) {
            if (it.next_index >= it.items.len) return pack(Opt(T), null);
            const value = it.items[it.next_index];
            it.next_index += 1;
            return pack(Opt(T), value);
        }

        pub fn deinit(it: *@This()) void {
            var i: usize = it.items.len;
            while (i > it.next_index) {
                i -= 1;
                dropElement(T, &it.items[i]);
            }
        }
    };
}

pub fn arrayIntoIter(items: anytype) ArrayIntoIter(@TypeOf(items)) {
    return .{ .items = items };
}

/// The elements of the array `p` points to, as a slice. Zig rejects
/// indexing an array of length 0, which an array sized by a compile-time
/// parameter may be; a slice's index is checked when the program runs.
pub fn elems(p: anytype) Elems(@TypeOf(p)) {
    return p;
}

fn Elems(comptime P: type) type {
    const ptr = @typeInfo(P).pointer;
    const elem = @typeInfo(ptr.child).array.child;
    return if (ptr.attrs.@"const") []const elem else []elem;
}

/// `s[i]` for a string or slice: the element at `i`, with `s` evaluated
/// once; panics when out of range.
pub fn at(items: anytype, i: anytype) std.meta.Elem(@TypeOf(items)) {
    const idx = indexIn(items, i);
    // `idx < items.len` by `index`.
    @setRuntimeSafety(proven_checks);
    return items[idx];
}

/// `s[i] = x` through a `![]T`: the slot at `i`, with `s` evaluated
/// once; panics when out of range. Read-only for a read-only slice.
pub fn elemPtr(items: anytype, i: anytype) @TypeOf(&items[0]) {
    const idx = indexIn(items, i);
    // `idx < items.len` by `index`.
    @setRuntimeSafety(proven_checks);
    return &items[idx];
}

/// Which of an index's tests the compiler proved already passed
/// (docs/internals/INTERNALS.md, "Proven checks"): `lower` is `0 <= i`, `upper` is
/// `i + width <= len`, and `both` is both. A proven test is not made,
/// except as an assertion of the proof when `verify_proofs` is on; the
/// other is made as `index` makes it, with the same panic.
pub const Proven = enum { lower, upper, both };

/// Proven tests are asserted in every debug build, and in an optimized
/// build whose root module asks for it (`RIG_VERIFY_PROOFS=1`).
pub const verify_proofs = builtin.optimize == .debug or config.verify_proofs;

pub fn proofPanic() noreturn {
    @branchHint(.cold);
    @panic("rig: a proven check failed (compiler bug)");
}

/// A std maker called with constants the compiler checked failed
/// (SPEC §13): the compiler's check and the library's disagree, a bug
/// in Rig.
pub fn makerPanic(e: anyerror) noreturn {
    @branchHint(.cold);
    std.debug.panic("rig: a std maker failed with {s} on constants the compiler checked (compiler bug)", .{@errorName(e)});
}

/// `i` as the start of `width` elements within `count`, or null when a
/// test `p` does not prove fails. A proven test is made only as an
/// assertion (`verify_proofs`).
inline fn provenOffset(i: Int, count: usize, width: usize, comptime p: Proven) ?usize {
    // The compiler's proof, asserted under `verify_proofs`.
    @setRuntimeSafety(proven_checks);
    if (i < 0) {
        if (p == .upper) return null;
        if (verify_proofs) proofPanic();
    }
    // `0 <= i` here, so the conversion is exact.
    const u: u64 = @intCast(i);
    if (u > count or count - u < width) {
        if (p == .lower) return null;
        if (verify_proofs) proofPanic();
    }
    return @intCast(u);
}

/// `s[i]` with the tests `checks` proves omitted (`checkedOffset`): the
/// element is read through the slice's pointer, which carries no test of
/// its own.
pub inline fn atProven(items: anytype, i: Int, checks: anytype) std.meta.Elem(@TypeOf(items)) {
    return items.ptr[checkedOffset(i, items.len, checks, comptime lenHeld(@TypeOf(items))) orelse indexPanic()];
}

/// Element `k` of `items` a slice pattern binds (`[x, ..rest]`),
/// counted from the start, or from the end when `back` (the last is
/// `k == 1`): the pattern's length test proved it is there, which
/// `verify_proofs` asserts.
pub inline fn patElem(items: anytype, comptime k: usize, comptime back: bool) std.meta.Elem(@TypeOf(items)) {
    return items.ptr[patIndex(items.len, k, back)];
}

/// `patElem`'s element where it is: a view of it, or a write view under
/// `match !xs`.
pub inline fn patElemPtr(items: anytype, comptime k: usize, comptime back: bool) @TypeOf(&items[0]) {
    return &items.ptr[patIndex(items.len, k, back)];
}

inline fn patIndex(count: usize, comptime k: usize, comptime back: bool) usize {
    @setRuntimeSafety(proven_checks);
    if (verify_proofs and count < k + @intFromBool(!back)) proofPanic();
    return if (back) count - k else k;
}

/// The rest a slice pattern binds (`[first, ..rest, last]`): the
/// elements after the first `lo` and before the last `tail`, which its
/// length test proved there are.
pub inline fn patRest(items: anytype, comptime lo: usize, comptime tail: usize) @TypeOf(items[0..]) {
    @setRuntimeSafety(proven_checks);
    if (verify_proofs and items.len < lo + tail) proofPanic();
    return items.ptr[lo .. items.len - tail];
}

/// `elemPtr` with the tests `checks` proves omitted.
pub inline fn elemPtrProven(items: anytype, i: Int, checks: anytype) @TypeOf(&items[0]) {
    return &items.ptr[checkedOffset(i, items.len, checks, comptime lenHeld(@TypeOf(items))) orelse indexPanic()];
}

/// `i` as an element within `count`, with the tests `checks` proves
/// omitted: a `Proven`, the tests the compiler proved, or `.{ p, q, ok }`,
/// those `p` proves (or none) and, while `ok`, a flag the compiler made
/// before the statement, those `q` proves too (`offsetIf`, whose `held`
/// it passes on).
inline fn checkedOffset(i: Int, count: usize, checks: anytype, comptime held: bool) ?usize {
    if (comptime @typeInfo(@TypeOf(checks)) != .@"struct") return provenOffset(i, count, 1, checks);
    return offsetIf(i, count, 1, checks[0], checks[1], checks[2], held);
}

// Flags (docs/internals/INTERNALS.md, "Flags"). The compiler tests some
// facts once, as a statement starts, into a flag (`okNonneg`, `okBelow`),
// and a test those facts prove is omitted while the flag is true. While
// it is false, the test is made where it is written, as it always is, so
// a test that fails fails there, with its own message.

/// The flag test `0 <= i`.
pub inline fn okNonneg(i: Int) bool {
    return i >= 0;
}

/// The flag test `i + k <= n`, exactly, of a length `n`.
pub inline fn okBelow(i: Int, comptime k: u64, n: usize) bool {
    return @as(i128, i) + k <= n;
}

/// `i` as the start of `width` elements within `count`: the tests `p`
/// proves (or none) are omitted, and while `ok`, those `q` proves too; a
/// test that is made fails as `index` fails. A `held` count, at most
/// `2^63`, takes both tests of one element in one compare (`heldOffset`).
inline fn offsetIf(i: Int, count: usize, width: usize, comptime p: ?Proven, comptime q: Proven, ok: bool, comptime held: bool) ?usize {
    const both: Proven = comptime if (p) |pp| (if (pp == q) q else .both) else q;
    if (ok) return provenOffset(i, count, width, both);
    if (p) |pp| return provenOffset(i, count, width, pp);
    if (held and width == 1) return heldOffset(i, count);
    const u = std.math.cast(usize, i) orelse return null;
    if (u > count or count - u < width) return null;
    return u;
}

/// `a + b`, which cannot overflow while `ok`; else the add tests it, and
/// an overflow panics as any add's does.
pub inline fn addIf(a: Int, b: Int, ok: bool) Int {
    if (ok) return addProven(a, b);
    return a + b;
}

/// `a + b` that the compiler proved cannot overflow: an add LLVM may
/// assume does not wrap.
pub inline fn addProven(a: Int, b: Int) Int {
    // The compiler's proof, asserted under `verify_proofs`: by the
    // builtin, which a debug build keeps inline, not `std.math.add`,
    // which it calls on every add (a range chain's every item), and
    // destructured, as a debug build copies a whole tuple through the
    // stack for one field.
    if (verify_proofs) {
        const total, const over = @addWithOverflow(a, b);
        if (over != 0) proofPanic();
        return total;
    }
    @setRuntimeSafety(proven_checks);
    return a + b;
}

// Checked lane arithmetic. Zig's own `a + b` on an integer vector tests
// the overflow bits of `@addWithOverflow(a, b)`, and LLVM miscompiles
// those bits on aarch64 when the vector is 32 or 64 lanes of bytes and
// both the flags and the result are used: a sum with no overflow in any
// lane reports one (`@reduce(.Or, flags)` is true), so a correct program
// panics. The helpers below never ask for the intrinsic: they compute the
// wrapped result and find an overflowing lane with lane comparisons, then
// panic as a scalar overflow does. Lanes follow the scalar rule: every
// Rig build keeps runtime safety, so the checks are always there; the
// runtime's Zig built with safety off (its own unit tests in Zig's fast
// mode) takes the plain operator, as a scalar does.

/// Whether lane arithmetic checks for overflow: when runtime safety is on.
const lane_checks = builtin.optimize.runtimeSafety();

noinline fn laneOverflow() noreturn {
    @branchHint(.cold);
    panic.integerOverflow();
}

inline fn laneUnsigned(comptime V: type) bool {
    return @typeInfo(@typeInfo(V).vector.child).int.signedness == .unsigned;
}

inline fn laneZero(comptime V: type) V {
    return @splat(0);
}

/// Panics unless no lane of `bad` is set.
inline fn laneCheck(bad: anytype) void {
    if (@reduce(.Or, bad)) laneOverflow();
}

/// `a + b` lane by lane: the sum wrapped, overflow where an unsigned
/// sum is below an addend or a signed sum has the sign of neither.
pub inline fn vecAdd(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return addLanes(lane_checks, a, b);
}

inline fn addLanes(comptime checked: bool, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (comptime !checked) return a + b;
    const V = @TypeOf(a);
    const r = a +% b;
    laneCheck(if (comptime laneUnsigned(V)) r < a else ((a ^ r) & (b ^ r)) < laneZero(V));
    return r;
}

/// `a - b` lane by lane: the difference wrapped, overflow where an
/// unsigned `a` is below `b` or a signed difference has the sign of
/// neither `a` nor the negation of `b`.
pub inline fn vecSub(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return subLanes(lane_checks, a, b);
}

inline fn subLanes(comptime checked: bool, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (comptime !checked) return a - b;
    const V = @TypeOf(a);
    const r = a -% b;
    laneCheck(if (comptime laneUnsigned(V)) a < b else ((a ^ b) & (a ^ r)) < laneZero(V));
    return r;
}

/// `a * b` lane by lane: the product wrapped, overflow where it differs
/// from the product taken in lanes twice as wide. A 64-bit lane has no
/// wider vector lane, so each is tested as a scalar.
pub inline fn vecMul(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return mulLanes(lane_checks, a, b);
}

inline fn mulLanes(comptime checked: bool, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    if (comptime !checked) return a * b;
    const V = @TypeOf(a);
    const info = @typeInfo(V).vector;
    const r = a *% b;
    if (comptime @bitSizeOf(info.child) >= 64) {
        const xs: [info.len]info.child = a;
        const ys: [info.len]info.child = b;
        for (xs, ys) |x, y| if (@mulWithOverflow(x, y)[1] != 0) laneOverflow();
    } else {
        const W = @Vector(info.len, @Int(@typeInfo(info.child).int.signedness, @bitSizeOf(info.child) * 2));
        const wide = @as(W, @intCast(a)) *% @as(W, @intCast(b));
        laneCheck(wide != @as(W, @intCast(r)));
    }
    return r;
}

/// `-a` lane by lane (signed lanes): overflow where a lane is the least
/// value of its type.
pub inline fn vecNeg(a: anytype) @TypeOf(a) {
    return negLanes(lane_checks, a);
}

inline fn negLanes(comptime checked: bool, a: anytype) @TypeOf(a) {
    if (comptime !checked) return -a;
    const V = @TypeOf(a);
    laneCheck(a == @as(V, @splat(std.math.minInt(@typeInfo(V).vector.child))));
    return laneZero(V) -% a;
}

/// `s[lo..hi]` of a string, slice, or array pointer: the elements from
/// `lo` up to `hi` (`null`: the end); panics unless `0 <= lo <= hi <= len`.
pub fn slice(items: anytype, lo: anytype, hi: anytype) []const std.meta.Elem(@TypeOf(items)) {
    const b = bounds(items.len, lo, hi);
    return items[b[0]..b[1]];
}

/// `s[lo..hi]` of text: `slice`, and it panics, in every build mode,
/// unless each end is on a rune boundary: the text's end, or a byte that
/// starts a rune, not one that continues it (`0b10xxxxxx`).
/// An open end, 0 or the length, is a boundary, and is not tested; a
/// continuing byte is one below -64 as an `i8`.
pub fn textSlice(items: []const u8, lo: anytype, hi: anytype) []const u8 {
    return textSliceProven(items, lo, hi, .{});
}

/// The ends of a slice of text the compiler proved on rune boundaries
/// (`Proven.lower` the start, `.upper` the end): those are not tested,
/// but asserted under `verify_proofs`.
pub const RuneEnds = struct { lo: bool = false, hi: bool = false };

/// `textSlice` with the ends `known` proves untested. Inside the text,
/// both ends are tested in one branch.
pub inline fn textSliceProven(items: []const u8, lo: anytype, hi: anytype, comptime known: RuneEnds) []const u8 {
    const b = bounds(items.len, lo, hi);
    const p = items.ptr;
    const n = items.len;
    const test_lo = !(@TypeOf(lo) == comptime_int and lo == 0) and !known.lo;
    const test_hi = @TypeOf(hi) != @TypeOf(null) and !known.hi;
    // A proven end inside a rune means the text holds bytes that are not
    // UTF-8, which only `raw` code can have put there.
    if (verify_proofs) {
        if (known.lo and b[0] < n and continues(p[b[0]])) rawTextPanic(b[0]);
        if (known.hi and b[1] < n and continues(p[b[1]])) rawTextPanic(b[1]);
    }
    // `bounds` gave `b[0] <= b[1] <= n`, so below `n` each read is in
    // the text.
    if (test_lo and test_hi) {
        if (b[1] < n) {
            if (@intFromBool(continues(p[b[0]])) | @intFromBool(continues(p[b[1]])) != 0) runePanic(items, b);
        } else if (b[0] < n and continues(p[b[0]])) runePanic(items, b);
    } else if (test_lo) {
        if (b[0] < n and continues(p[b[0]])) runePanic(items, b);
    } else if (test_hi) {
        if (b[1] < n and continues(p[b[1]])) runePanic(items, b);
    }
    return p[b[0]..b[1]];
}

/// Whether byte `c` continues a rune, `0b10xxxxxx`: below -64 as an `i8`.
inline fn continues(c: u8) bool {
    return @as(i8, @bitCast(c)) < -64;
}

fn rawTextPanic(byte: usize) noreturn {
    @branchHint(.cold);
    var buf: [192]u8 = undefined;
    @panic(std.fmt.bufPrint(&buf, "slice of text at byte {d}, inside a rune: the text holds bytes that are not UTF-8 (made in `raw`, read by std I/O, or embedded)", .{byte}) catch "slice of text inside a rune: the text holds bytes that are not UTF-8 (made in `raw`, read by std I/O, or embedded)");
}

/// Whether a debug build's check of the text a `raw` block lets out is in
/// this build (`Emitter.openRaw`). A release build trusts the block.
pub const raw_text_checked = builtin.optimize == .debug;

/// How control left a `raw` block: by a failure, or before it got to any
/// mark; by a jump (`return`, `break`, `continue`); or off its end.
pub const RawExit = enum(u8) { failed, left, ran };

/// `v`, text leaving the `raw` block at `where` (`file.rig:L:C`), once it is
/// checked to be UTF-8 from byte `from` on (`rawTextEnd`): 0, or where the
/// block began to write a String it was given.
pub inline fn rawText(comptime T: type, v: T, from: usize, comptime where: []const u8) T {
    if (comptime raw_text_checked) if (!@inComptime()) rawTextAt(&v, from, where);
    return v;
}

/// Where the text the `raw` block being entered adds at `p` will start:
/// its end now, or `raw_skip` when its last bytes are a rune cut short,
/// which the block may complete.
pub fn rawTextEnd(p: anytype) usize {
    if (comptime !raw_text_checked) return 0;
    if (@inComptime()) return raw_skip;
    const b = rawBytes(Pointee(@TypeOf(p)), p) orelse return 0;
    return if (std.unicode.utf8ValidateSlice(b[runeBefore(b, b.len -| 1)..])) b.len else raw_skip;
}

const raw_skip = std.math.maxInt(usize);

/// `v`, what the `truncate` or `clear` of the text at `p` gave, once
/// `from`, where the block's own text starts, is no later than the end it
/// left: what follows that end now is the block's too.
pub inline fn rawCut(p: anytype, from: *usize, v: void) void {
    if (comptime raw_text_checked) if (!@inComptime()) {
        const b = rawBytes(Pointee(@TypeOf(p)), p) orelse return;
        from.* = @min(from.*, b.len);
    };
    return v;
}

/// Panics when the text at `p`, which the `raw` block at `where` wrote from
/// byte `from` on, is not UTF-8 there, and is before it. The check starts
/// at a rune, so it finds nothing wrong with text that is UTF-8, wherever
/// `from` falls in it.
pub fn rawTextAt(p: anytype, from: usize, comptime where: []const u8) void {
    if (comptime !raw_text_checked) return;
    const T = Pointee(@TypeOf(p));
    const b = rawBytes(T, p) orelse return;
    if (from > b.len) return;
    const k = runeBefore(b, from);
    const bad = k + (notUtf8(b[k..], comptime rawOwned(T)) orelse return);
    if (std.unicode.utf8ValidateSlice(b[0..k])) rawTextPanicAt(bad, where);
}

/// The index of the first byte of `b` that starts no valid UTF-8
/// sequence, or null. A view costs nothing to make, so one longer than
/// twice `raw_view_end` is read only at its ends, which its maker chose:
/// a `raw` helper that gives the rest of a text, called at each byte,
/// would otherwise read it all each time. An owned text, built a byte at a
/// time, is read whole.
fn notUtf8(b: []const u8, comptime whole: bool) ?usize {
    if (!whole and b.len > 2 * raw_view_end) {
        const head = b[0..runeBefore(b, raw_view_end)];
        if (!std.unicode.utf8ValidateSlice(head)) return firstNotUtf8(head);
        const k = runeBefore(b, b.len - raw_view_end);
        return if (std.unicode.utf8ValidateSlice(b[k..])) null else k + firstNotUtf8(b[k..]);
    }
    return if (std.unicode.utf8ValidateSlice(b)) null else firstNotUtf8(b);
}

const raw_view_end = 2048;

/// The start of the rune that byte `i` of `b` is in, or `i` at the end of
/// `b`. In text that is not UTF-8, a byte at most three before `i`.
fn runeBefore(b: []const u8, i: usize) usize {
    var k = i;
    while (k > 0 and i - k < 3 and k < b.len and continues(b[k])) k -= 1;
    return k;
}

/// Whether a `T` that holds text owns it, rather than views it.
fn rawOwned(comptime T: type) bool {
    return T == String or switch (@typeInfo(T)) {
        .optional => |o| rawOwned(o.child),
        .error_union => |e| rawOwned(e.payload),
        else => false,
    };
}

fn Pointee(comptime P: type) type {
    return @typeInfo(P).pointer.child;
}

/// The bytes of the text at `p`: a String, a `?String` or a `Static`
/// (bytes), or an optional or fallible one, or a view of one; null when
/// it holds none.
fn rawBytes(comptime T: type, p: *const T) ?[]const u8 {
    if (T == String) return p.list.items;
    if (T == []const u8) return p.*;
    return switch (@typeInfo(T)) {
        .optional => |o| if (p.*) |*x| rawBytes(o.child, x) else null,
        .error_union => |e| if (p.*) |*x| rawBytes(e.payload, x) else |_| null,
        .pointer => |ptr| rawBytes(ptr.child, p.*),
        else => @compileError("rawText: no text in " ++ @typeName(T)),
    };
}

/// The index of the first byte of `b` that starts no valid UTF-8
/// sequence, or `b.len`.
fn firstNotUtf8(b: []const u8) usize {
    var i: usize = 0;
    while (i < b.len) {
        const n = std.unicode.utf8ByteSequenceLength(b[i]) catch return i;
        if (i + n > b.len) return i;
        _ = std.unicode.utf8Decode(b[i..][0..n]) catch return i;
        i += n;
    }
    return b.len;
}

fn rawTextPanicAt(byte: usize, comptime where: []const u8) noreturn {
    @branchHint(.cold);
    var buf: [128 + where.len]u8 = undefined;
    @panic(std.fmt.bufPrint(&buf, where ++ ": text leaving `raw` is not UTF-8 (byte {d})", .{byte}) catch where ++ ": text leaving `raw` is not UTF-8");
}

fn runePanic(items: []const u8, b: [2]usize) noreturn {
    @branchHint(.cold);
    const byte = if (b[0] < items.len and items[b[0]] & 0xC0 == 0x80) b[0] else b[1];
    var buf: [96]u8 = undefined;
    @panic(std.fmt.bufPrint(&buf, "slice of text at byte {d}, inside a rune", .{byte}) catch "slice of text inside a rune");
}

/// `!xs[lo..hi]`: `slice`, writable.
pub fn sliceMut(items: anytype, lo: anytype, hi: anytype) []std.meta.Elem(@TypeOf(items)) {
    const b = bounds(items.len, lo, hi);
    return items[b[0]..b[1]];
}

/// `rarely`, the first line of a function's body: Zig's cold hint, so
/// the function is laid out away from its callers' code. Inline, so the
/// hint lands where it is called, as the hint written first would.
pub inline fn cold() void {
    @branchHint(.cold);
}

/// `rarely`, the first line of a branch, a `catch` handler, or a loop's
/// body: Zig's unlikely hint, so the code around it is laid out for the
/// path that skips it, which stays near. Inline, as `cold` is.
pub inline fn unlikely() void {
    @branchHint(.unlikely);
}

/// The end of a slice `s[lo..=hi]`: one past `hi`. A bound no index
/// can be panics, as `bounds` does.
pub fn through(hi: anytype) usize {
    const h = std.math.cast(usize, hi) orelse slicePanic();
    if (h == std.math.maxInt(usize)) slicePanic();
    return h + 1;
}

/// `!dst.copy(src)`: panics unless the lengths are equal. Safe code
/// cannot pass overlapping slices (the write view excludes the read).
pub fn copy(dst: anytype, src: []const std.meta.Elem(@TypeOf(dst))) void {
    if (dst.len != src.len) @panic("copy between slices of different lengths");
    @memcpy(dst, src);
}

/// `!s.fill(v)`: every element becomes `v`.
pub fn fill(dst: anytype, value: std.meta.Elem(@TypeOf(dst))) void {
    @memset(dst, value);
}

/// `xs.sum()`, `xs.sum(start: n)`: the elements added in order to
/// `from`, the start, each as `+` adds them.
pub fn sum(items: anytype, from: std.meta.Elem(@TypeOf(items))) std.meta.Elem(@TypeOf(items)) {
    var total = from;
    for (items) |x| total += x;
    return total;
}

/// `xs.prefetch(i)`: asks the data cache for element `i` of `items`, to
/// be read soon (`@prefetch`: a read, kept at every level). It does
/// nothing a program can see, for any `i`: the address is made from
/// integers, never a pointer out of bounds, and Zig defines a prefetch of
/// any address, which no target faults on. So it takes no range test:
/// one `prfm` on arm64 and one `prefetcht0` on x86-64
/// (test/cli/prefetch.sh), which bench/prefetch measured as fast as the
/// tested form or faster. Only an index wider than a `usize` that no
/// `usize` holds is dropped.
pub inline fn prefetch(items: anytype, i: anytype) void {
    const E = std.meta.Elem(@TypeOf(items));
    const xs: []const E = items;
    const I = @TypeOf(i);
    const k: usize = if (comptime I == comptime_int or @bitSizeOf(I) > @bitSizeOf(usize))
        std.math.cast(usize, i) orelse return
    else if (comptime @typeInfo(I).int.signedness == .signed)
        @bitCast(@as(isize, i))
    else
        i;
    const addr: *allowzero const u8 = @ptrFromInt(@intFromPtr(xs.ptr) +% k *% @sizeOf(E));
    @prefetch(addr, .{ .rw = .read, .locality = 3, .cache = .data });
}

/// `xs.reduce(start, f)`: the running value, `first`, passed with
/// each element in order, viewed, to `f`, which gives the next; the last.
/// A fallible `f` makes it fallible, failing with `f`'s first failure.
/// Its fields go into the caller's slot `out`, or are dropped where it
/// has none (`no_slot`). Inline, so a closure written at the call is
/// called directly.
pub inline fn reduceInto(items: anytype, first: anytype, f: anytype, out: anytype) @typeInfo(@TypeOf(@TypeOf(f).call)).@"fn".return_type.? {
    const F = @TypeOf(f);
    const R = @typeInfo(@TypeOf(F.call)).@"fn".return_type.?;
    const A = if (@typeInfo(R) == .error_union) @typeInfo(R).error_union.payload else R;
    var acc: A = first;
    // A self held apart is a pointer to its slice.
    const P = @typeInfo(@TypeOf(items));
    const xs = if (P == .pointer and P.pointer.size == .one and @typeInfo(P.pointer.child) == .pointer) items.* else items;
    var own: ErrData = undefined;
    const slot: ErrSlot = if (comptime @TypeOf(out) == ErrSlot) out else failSlot(&own);
    for (xs) |*x| {
        if (comptime @typeInfo(R) == .error_union) {
            acc = f.call(argsWithSlot(F, .{ acc, readView(x) }, slot)) catch |err| {
                if (comptime @TypeOf(out) != ErrSlot) dropErrorData(err, &own);
                return err;
            };
        } else acc = f.call(.{ acc, readView(x) });
    }
    return acc;
}

/// `!s.swap(i, j)`: panics unless both indexes are in range. An element
/// of up to 64 bytes goes through a copy, as whole values: `std.mem.swap`
/// moves bytes one at a time, which LLVM turns into byte shuffles of two
/// neighbours (a sort's insertion ran twice as slow so). A larger one is
/// swapped by `std.mem.swap`, in pieces, never itself, as it may not be
/// given one place twice.
pub fn swap(items: anytype, i: anytype, j: anytype) linksection(program_section) void {
    const a = indexIn(items, i);
    const b = indexIn(items, j);
    const T = std.meta.Elem(@TypeOf(items));
    // `a, b < items.len` by `index`.
    @setRuntimeSafety(proven_checks);
    if (comptime @sizeOf(T) <= 64) {
        const t = items[a];
        items[a] = items[b];
        items[b] = t;
        return;
    }
    if (a == b) return;
    std.mem.swap(T, &items[a], &items[b]);
}

/// `swap` with the tests `p` proves of both indexes omitted. The swap
/// goes through a copy, which is right when the indexes are equal, so
/// they need no test of their own.
pub inline fn swapProven(items: anytype, i: Int, j: Int, comptime p: Proven) void {
    const a = provenOffset(i, items.len, 1, p) orelse indexPanic();
    const b = provenOffset(j, items.len, 1, p) orelse indexPanic();
    const t = items.ptr[a];
    items.ptr[a] = items.ptr[b];
    items.ptr[b] = t;
}

/// Rig's `Endian`: the byte order of `read` and `write`.
pub const Endian = enum { little, big };

/// `Order`: how two values order, which a type's own `order` gives
/// (docs/design/apis.md, Stage 2).
pub const Order = enum {
    less,
    equal,
    greater,

    /// `a.then(b)`: `a`, unless it is `.equal`, then `b`, for ties.
    pub fn then(self: Order, other: Order) Order {
        return if (self == .equal) other else self;
    }
};

/// How `a` and `b` of one type that provides `Ord` order, as an `Order`:
/// `a.order(?b)`.
pub fn orderOf(a: anytype, b: anytype) Order {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    if (comptime isString(A) or isString(B)) return fromMath(textOrder(stringBytes(a), stringBytes(b)));
    if (comptime isValuePointer(A)) return orderOf(a.*, b);
    if (comptime isValuePointer(B)) return orderOf(a, b.*);
    const T = @TypeOf(a, b);
    return fromMath(order(@as(T, a), @as(T, b)));
}

/// How floats `a` and `b` order by IEEE 754 totalOrder, as an `Order`:
/// `a.total_order(?b)`. Every float has a place: -NaN, -inf, the
/// negative numbers, -0.0, +0.0, the positive numbers, +inf, +NaN, and
/// NaNs among themselves by their payloads. A float's bits, with every
/// bit but the sign flipped when it is negative, order as a signed
/// integer does.
pub fn totalOrder(a: anytype, b: anytype) Order {
    if (comptime isValuePointer(@TypeOf(a))) return totalOrder(a.*, b);
    if (comptime isValuePointer(@TypeOf(b))) return totalOrder(a, b.*);
    const T = @TypeOf(a, b);
    const bits = @bitSizeOf(T);
    const S = @Int(.signed, bits);
    const U = @Int(.unsigned, bits);
    var x: S = @bitCast(@as(T, a));
    var y: S = @bitCast(@as(T, b));
    x ^= @bitCast(@as(U, @bitCast(x >> (bits - 1))) >> 1);
    y ^= @bitCast(@as(U, @bitCast(y >> (bits - 1))) >> 1);
    return fromMath(intOrder(x, y));
}

/// `clamp(x, lo, hi)` of floats: `lo` when `x < lo`, `hi` when `x > hi`,
/// else `x`, so a NaN `x` stays one. Panics when `hi < lo` or either
/// bound is a NaN.
pub fn floatClamp(x: anytype, lo: @TypeOf(x), hi: @TypeOf(x)) @TypeOf(x) {
    if (!(lo <= hi)) clampBounds();
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

noinline fn clampBounds() noreturn {
    @branchHint(.cold);
    @panic("clamp: the low bound is above the high bound, or a bound is NaN");
}

/// The built-in `max(a, b)` and `a.max(b)` of a `T` that provides `Ord`
/// or is a float: a number's is Zig's `@max`, where a float's NaN loses
/// to a number; any other's is `b` when `a < b`, else `a`, so a tie
/// gives `a`. Both are taken, and the one not given back is dropped.
pub inline fn maxOf(comptime T: type, a: T, b: T) T {
    if (comptime isNumber(T)) return @max(a, b);
    var x = a;
    var y = b;
    if (compare(x, .lt, y)) {
        drop(&x);
        return y;
    }
    drop(&y);
    return x;
}

/// The built-in `min(a, b)` and `a.min(b)`, as `maxOf`: `b` when
/// `b < a`, else `a`.
pub inline fn minOf(comptime T: type, a: T, b: T) T {
    if (comptime isNumber(T)) return @min(a, b);
    var x = a;
    var y = b;
    if (compare(y, .lt, x)) {
        drop(&x);
        return y;
    }
    drop(&y);
    return x;
}

/// The built-in `clamp(x, lo, hi)`: `lo` when
/// `x < lo`, `hi` when `hi < x`, else `x`. A float's is `floatClamp`.
/// Panics when `hi < lo`. The two not given back are dropped.
pub inline fn clampOf(comptime T: type, x: T, lo: T, hi: T) T {
    if (comptime isFloatType(T)) return floatClamp(x, lo, hi);
    var v = x;
    var l = lo;
    var h = hi;
    if (compare(h, .lt, l)) clampOrder();
    if (compare(v, .lt, l)) {
        drop(&v);
        drop(&h);
        return l;
    }
    if (compare(h, .lt, v)) {
        drop(&v);
        drop(&l);
        return h;
    }
    drop(&l);
    drop(&h);
    return v;
}

/// Whether `T` is an integer or float type, whose `max` and `min` are
/// Zig's `@max` and `@min`.
fn isNumber(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float, .comptime_int, .comptime_float => true,
        else => false,
    };
}

fn isFloatType(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .float, .comptime_float => true,
        else => false,
    };
}

noinline fn clampOrder() noreturn {
    @branchHint(.cold);
    @panic("clamp: the low bound is above the high bound");
}

fn fromMath(o: std.math.Order) Order {
    return switch (o) {
        .lt => .less,
        .eq => .equal,
        .gt => .greater,
    };
}

/// `Hasher`: what a type's own `hash_into` makes its hash of. `add`
/// mixes in the hash of each part, in order, as `rig.hash` mixes the
/// parts of a value it hashes by its fields.
pub const Hasher = struct {
    state: u64 = hash_seed,

    pub fn add(self: *Hasher, x: anytype) void {
        self.state = hashMix(self.state, hash(x));
    }
};

/// `Printer`: where a type's own `print` writes its printed form.
/// `text` writes text as it is, and `value` a value as `print` shows a
/// part of another, text in quotes. A failed write is kept and reported
/// once the type's `print` returns.
pub const Printer = struct {
    w: *std.Io.Writer,
    failed: bool = false,

    pub fn text(self: *Printer, s: []const u8) void {
        if (self.failed) return;
        self.w.writeAll(s) catch {
            self.failed = true;
        };
    }

    pub fn value(self: *Printer, x: anytype) void {
        if (self.failed) return;
        writeValue(self.w, x, false) catch {
            self.failed = true;
        };
    }
};

/// Rig's `Arch`: the target's processor architecture, Zig's own enum.
pub const Arch = std.Target.Cpu.Arch;
/// Rig's `Os`: the operating system the program is compiled for, Zig's
/// own enum.
pub const Os = std.Target.Os.Tag;
/// Rig's `Feature`: a CPU feature, by Zig's name for it, the names of
/// x86-64's features (`std.Target.x86.Feature`) and then arm64's
/// (`std.Target.aarch64.Feature`) not among them. A name both have, such
/// as `aes`, is each architecture's own feature.
pub const Feature = feature: {
    @setEvalBranchQuota(200_000);
    const x86 = @typeInfo(std.Target.x86.Feature).@"enum".field_names;
    const arm = @typeInfo(std.Target.aarch64.Feature).@"enum".field_names;
    var names: [x86.len + arm.len][]const u8 = undefined;
    var n: usize = 0;
    for (x86) |name| {
        names[n] = name;
        n += 1;
    }
    for (arm) |name| {
        if (@hasField(std.Target.x86.Feature, name)) continue;
        names[n] = name;
        n += 1;
    }
    const values: [n]u16 = std.simd.iota(u16, n);
    break :feature @Enum(u16, .exhaustive, names[0..n], &values);
};

/// `target.has_feature(f)`: whether the CPU the program is compiled for has
/// feature `f`; false when its architecture has no feature by that name.
/// For a compile-time `f`, Zig folds it to a constant.
pub inline fn hasFeature(f: Feature) bool {
    return switch (f) {
        inline else => |c| comptime featureNamed(@tagName(c)),
    };
}

fn featureNamed(comptime name: []const u8) bool {
    const cpu = builtin.cpu;
    if (cpu.arch.isX86() and @hasField(std.Target.x86.Feature, name))
        return std.Target.x86.featureSetHas(cpu.features, @field(std.Target.x86.Feature, name));
    if (cpu.arch.isAARCH64() and @hasField(std.Target.aarch64.Feature, name))
        return std.Target.aarch64.featureSetHas(cpu.features, @field(std.Target.aarch64.Feature, name));
    return false;
}

/// `bytes.read[T, e](at)`: the integer or float `T` stored in the
/// `@sizeOf(T)` bytes from `at`, in byte order `e`; panics unless they
/// are all in range.
pub fn readInt(comptime T: type, bytes: anytype, offset: anytype, comptime endian: Endian) T {
    const n = @divExact(@bitSizeOf(T), 8);
    const i = byteOffset(bytes.len, offset, n) orelse bytesPanic("read", n, offset, bytes.len);
    const Bits = @Int(.unsigned, @bitSizeOf(T));
    // One load of the `n` bytes, however wide, whatever the target's
    // native integer width (an integer array load is split into bytes
    // where the integer is not native).
    const lanes: @Vector(n, u8) = bytes[i..][0..n].*;
    const raw: Bits = @bitCast(lanes);
    return @bitCast(if (n > 1 and zigEndian(endian) != builtin.cpu.arch.endian()) @byteSwap(raw) else raw);
}

/// `!bytes.write[T, e](at, value)`: store `value` in the `@sizeOf(T)`
/// bytes from `at`, in byte order `e`; panics unless they are all in
/// range.
pub fn writeInt(comptime T: type, bytes: anytype, offset: anytype, value: T, comptime endian: Endian) void {
    const n = @divExact(@bitSizeOf(T), 8);
    const i = byteOffset(bytes.len, offset, n) orelse bytesPanic("write", n, offset, bytes.len);
    intStore(T, bytes[i..][0..n], value, endian);
}

/// Store the bytes of `value`, an integer or a float, at `dst`.
inline fn intStore(comptime T: type, dst: *[@divExact(@bitSizeOf(T), 8)]u8, value: T, comptime endian: Endian) void {
    const Bits = @Int(.unsigned, @bitSizeOf(T));
    const raw: Bits = @bitCast(value);
    // One store of the whole integer, through an unaligned pointer: a
    // vector store would be scalarized to byte stores where vectors
    // are not native.
    const word: *align(1) Bits = @ptrCast(dst);
    word.* = if (@bitSizeOf(T) > 8 and zigEndian(endian) != builtin.cpu.arch.endian()) @byteSwap(raw) else raw;
}

/// `bytes.read[Simd[T, n], e](at)`: the `n` lanes of type `T` held in the
/// bytes from `at`, each in byte order `e`; panics unless they are all in
/// range. One check, then one unaligned load of exactly the bytes read.
pub fn simdRead(comptime V: type, bytes: anytype, offset: anytype, comptime endian: Endian) V {
    const n = comptime vectorBytes(V);
    const i = byteOffset(bytes.len, offset, n) orelse bytesPanic("read", n, offset, bytes.len);
    return simdLoad(V, bytes[i..][0..n], endian);
}

/// `simdRead` with the tests `p` proves omitted; an unproven one panics as
/// `simdRead`'s does.
pub fn simdReadProven(comptime V: type, bytes: anytype, offset: Int, comptime endian: Endian, comptime p: Proven) V {
    const n = comptime vectorBytes(V);
    const i = provenOffset(offset, bytes.len, n, p) orelse bytesPanic("read", n, offset, bytes.len);
    return simdLoad(V, @ptrCast(bytes.ptr + i), endian);
}

/// The bytes a vector `V` is read from or written to: its lanes' sizes,
/// with no padding.
fn vectorBytes(comptime V: type) usize {
    return @sizeOf([@typeInfo(V).vector.len]@typeInfo(V).vector.child);
}

/// The lanes of `V` held in the bytes at `src`, each in byte order `endian`.
inline fn simdLoad(comptime V: type, src: *const [vectorBytes(V)]u8, comptime endian: Endian) V {
    const n = comptime vectorBytes(V);
    // The bytes are loaded as an array of exactly `n`, then become the
    // vector: a load through a vector pointer may touch the vector's whole
    // register (Zig's own x86 backend loads 16 bytes for a 4-byte vector),
    // past the bytes it was given. LLVM makes this one unaligned load.
    if (comptime smallVector(n)) {
        // A vector of 1, 2, 4 or 8 bytes is one integer of that width:
        // one scalar load, where a byte-array to byte-vector cast is
        // lowered lane by lane on aarch64.
        const Bits = @Int(.unsigned, n * 8);
        const word: *align(1) const Bits = @ptrCast(src);
        return lanesInOrder(@as(V, @bitCast(word.*)), endian);
    }
    if (comptime wideVector(V, n)) {
        // A whole-register vector: a load through an unaligned vector
        // pointer touches exactly its `n` bytes, and lowers to the
        // target's own vector loads (the array copy of 64 bytes is
        // spilled and rebuilt byte by byte on x86).
        const vec: *align(1) const V = @ptrCast(src);
        return lanesInOrder(vec.*, endian);
    }
    const raw: [n]u8 = src.*;
    return lanesInOrder(@as(V, @bitCast(raw)), endian);
}

/// Whether the vector `V` of `n` bytes is whole registers with no padding,
/// so an unaligned vector access touches exactly its `n` bytes.
fn wideVector(comptime V: type, comptime n: usize) bool {
    return n >= 16 and @sizeOf(V) == n;
}

/// Whether `n` bytes fit one scalar register access: 1, 2, 4 or 8.
fn smallVector(comptime n: usize) bool {
    return n == 1 or n == 2 or n == 4 or n == 8;
}

/// `!bytes.write[Simd[T, n], e](at, v)`: store the lanes of `v` in the
/// bytes from `at`, each in byte order `e`; panics unless they are all in
/// range. One check, then one unaligned store.
pub fn simdWrite(comptime V: type, bytes: anytype, offset: anytype, value: V, comptime endian: Endian) void {
    const n = comptime vectorBytes(V);
    const i = byteOffset(bytes.len, offset, n) orelse bytesPanic("write", n, offset, bytes.len);
    simdStore(V, bytes[i..][0..n], value, endian);
}

/// `simdWrite` with the tests `p` proves omitted; an unproven one panics
/// as `simdWrite`'s does.
pub fn simdWriteProven(comptime V: type, bytes: anytype, offset: Int, value: V, comptime endian: Endian, comptime p: Proven) void {
    const n = comptime vectorBytes(V);
    const i = provenOffset(offset, bytes.len, n, p) orelse bytesPanic("write", n, offset, bytes.len);
    simdStore(V, @ptrCast(bytes.ptr + i), value, endian);
}

/// Store the lanes of `value` in the bytes at `dst`, as `simdLoad` loads
/// them: exactly `n` bytes.
inline fn simdStore(comptime V: type, dst: *[vectorBytes(V)]u8, value: V, comptime endian: Endian) void {
    const n = comptime vectorBytes(V);
    if (comptime smallVector(n)) {
        const Bits = @Int(.unsigned, n * 8);
        const word: *align(1) Bits = @ptrCast(dst);
        word.* = @bitCast(lanesInOrder(value, endian));
        return;
    }
    if (comptime wideVector(V, n)) {
        const vec: *align(1) V = @ptrCast(dst);
        vec.* = lanesInOrder(value, endian);
        return;
    }
    dst.* = @bitCast(lanesInOrder(value, endian));
}

/// `v` with each lane's bytes in the native order where `endian` is not
/// it: the same swap reads and writes. One-byte lanes have no order.
fn lanesInOrder(v: anytype, comptime endian: Endian) @TypeOf(v) {
    const V = @TypeOf(v);
    const T = @typeInfo(V).vector.child;
    if (comptime @sizeOf(T) == 1 or zigEndian(endian) == builtin.cpu.arch.endian()) return v;
    const Bits = @Int(.unsigned, @bitSizeOf(T));
    const n = @typeInfo(V).vector.len;
    return @bitCast(@byteSwap(@as(@Vector(n, Bits), @bitCast(v))));
}

/// `v[i]`: lane `i` of a vector, with `i` checked as an index is.
pub fn lane(v: anytype, i: anytype) LaneOf(@TypeOf(v)) {
    const lanes = vectorArray(v);
    return lanes[indexBelow(i, lanes.len)];
}

/// `v.with(i, x)`: a copy of `v` whose lane `i` is `x`, with `i` checked
/// as an index is.
pub fn withLane(v: anytype, i: anytype, x: LaneOf(@TypeOf(v))) @TypeOf(v) {
    var lanes = vectorArray(v);
    lanes[indexBelow(i, lanes.len)] = x;
    if (comptime isWideMask(@TypeOf(v))) return maskOf(@TypeOf(v), lanes);
    return lanes;
}

/// The type of a lane of `V`, a vector or a mask.
fn LaneOf(comptime V: type) type {
    return if (isWideMask(V)) bool else @typeInfo(V).vector.child;
}

/// The lanes of `v`, a vector or a mask, as an array.
inline fn vectorArray(v: anytype) [vectorLen(@TypeOf(v))]LaneOf(@TypeOf(v)) {
    return if (comptime isWideMask(@TypeOf(v))) maskArray(v) else v;
}

fn vectorLen(comptime V: type) comptime_int {
    return if (isWideMask(V)) V.__rig_mask else @typeInfo(V).vector.len;
}

/// `a +| b` and `a -| b` of integer vectors: each lane stops at its
/// type's limits. LLVM's own saturating operators (`uqadd`, `psubusb`,
/// `i8x16.sub_sat_u`) where it builds the code; elsewhere the wrapped
/// result, corrected where a lane overflowed. Zig's own x86 backend (a
/// debug build) gives wrong lanes for `I32` vectors of 8 or more on a CPU
/// without AVX (`test/lanes/simd2_grid.zig`).
pub inline fn vecAddSat(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (comptime builtin.zig_backend == .stage2_llvm) a +| b else addSatWrapped(a, b);
}

pub inline fn vecSubSat(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (comptime builtin.zig_backend == .stage2_llvm) a -| b else subSatWrapped(a, b);
}

inline fn addSatWrapped(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const V = @TypeOf(a);
    const r = a +% b;
    if (comptime laneSigned(V)) {
        const over = ((a ^ r) & (b ^ r)) < laneSplat(V, 0);
        return @select(laneChild(V), over, @select(laneChild(V), a < laneSplat(V, 0), laneSplat(V, laneMin(V)), laneSplat(V, laneMax(V))), r);
    }
    return @select(laneChild(V), r < a, laneSplat(V, laneMax(V)), r);
}

inline fn subSatWrapped(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const V = @TypeOf(a);
    const r = a -% b;
    if (comptime laneSigned(V)) {
        const over = ((a ^ b) & (a ^ r)) < laneSplat(V, 0);
        return @select(laneChild(V), over, @select(laneChild(V), a < laneSplat(V, 0), laneSplat(V, laneMin(V)), laneSplat(V, laneMax(V))), r);
    }
    return @select(laneChild(V), a < b, laneSplat(V, 0), r);
}

fn laneChild(comptime V: type) type {
    return @typeInfo(V).vector.child;
}

fn laneSigned(comptime V: type) bool {
    return @typeInfo(laneChild(V)).int.signedness == .signed;
}

fn laneMin(comptime V: type) laneChild(V) {
    return std.math.minInt(laneChild(V));
}

fn laneMax(comptime V: type) laneChild(V) {
    return std.math.maxInt(laneChild(V));
}

inline fn laneSplat(comptime V: type, x: laneChild(V)) V {
    return @splat(x);
}

/// `v << c`, `v <<% c`, and `v >> c` of a vector of integers: every lane
/// shifted by the one amount `c`, which must be below the lane width (a
/// cast that panics otherwise, as for a scalar). `<<` panics where a lane
/// loses bits or its sign, found by shifting back (`(r >> c) != v`): no
/// overflow intrinsic, and a vector known at compile time still panics
/// when the program runs rather than stopping the build. With runtime
/// safety off (Zig's fast mode, which no Rig build uses) it is `<<%`, as
/// a scalar `<<` is the plain shift there.
pub inline fn vecShl(v: anytype, amount: anytype) @TypeOf(v) {
    return laneShift(if (lane_checks) .left_checked else .left, v, amount);
}

pub inline fn vecShlWrap(v: anytype, amount: anytype) @TypeOf(v) {
    return laneShift(.left, v, amount);
}

pub inline fn vecShr(v: anytype, amount: anytype) @TypeOf(v) {
    return laneShift(.right, v, amount);
}

const Shift = enum { left, left_checked, right };

/// A shift of every lane of `v` by `amount`. On WASM SIMD a vector of
/// less than 16 bytes is shifted as the low lanes of a 16-byte one: LLVM
/// (Zig 0.17) gives wrong lanes for `>>` of a `Simd[U8, 2]` or
/// `Simd[U8, 4]` there in an optimized build (`test/lanes/simd2_grid.zig`).
inline fn laneShift(comptime op: Shift, v: anytype, amount: anytype) @TypeOf(v) {
    const V = @TypeOf(v);
    const info = @typeInfo(V).vector;
    if (comptime wasm_simd and @sizeOf([info.len]info.child) < 16) {
        const m = 16 / @sizeOf(info.child);
        const wide = @shuffle(info.child, v, @as(V, @splat(0)), padIndicesTo(m, info.len));
        return @shuffle(info.child, laneShiftWhole(op, wide, amount), undefined, iota(info.len, 0));
    }
    return laneShiftWhole(op, v, amount);
}

inline fn laneShiftWhole(comptime op: Shift, v: anytype, amount: anytype) @TypeOf(v) {
    const k = laneAmount(@TypeOf(v), amount);
    if (op == .right) return v >> k;
    const r = v << k;
    if (op == .left_checked and @reduce(.Or, (r >> k) != v)) panic.shlOverflow();
    return r;
}

/// A shift amount for every lane of `V`, in the width Zig shifts by.
inline fn laneAmount(comptime V: type, amount: anytype) @Vector(@typeInfo(V).vector.len, std.math.Log2Int(@typeInfo(V).vector.child)) {
    return @splat(shiftAmount(@typeInfo(V).vector.child, amount));
}

/// The amount `n` of a shift of a `T` (`x << n`, `x <<% n`, `x >> n`),
/// in the width Zig shifts a `T` by. One that is negative or not below
/// `T`'s bit count panics with the text of the constant check; with
/// runtime safety off (Zig's fast mode, which no Rig build uses) it is
/// unchecked, as a conversion is. A constant amount is checked when it compiles. Not
/// `inline`: its result type is worked out once per type, not at every
/// shift of a function, which Zig's branch quota would count.
pub fn shiftAmount(comptime T: type, n: anytype) std.math.Log2Int(T) {
    if (@TypeOf(n) == comptime_int) return n;
    if (std.debug.runtime_safety and !arith.shiftInRange(n, @bitSizeOf(T))) shiftPanic(T, n);
    return @intCast(unsigned(n));
}

noinline fn shiftPanic(comptime T: type, n: anytype) noreturn {
    @branchHint(.cold);
    const name = comptime if (T == i64) "Int" else std.fmt.comptimePrint("{c}{d}", .{ @as(u8, if (@typeInfo(T).int.signedness == .signed) 'I' else 'U'), @bitSizeOf(T) });
    std.debug.panic(arith.shift_range_text, .{ n, name, @bitSizeOf(T) - 1 });
}

/// `x`, an integer, as the unsigned type of its width, for a cast to a
/// narrower unsigned type: `@intCast(unsigned(x))`. Zig lowers a cast
/// from a signed type to a narrower unsigned one as LLVM `trunc nsw`, a
/// promise that the value fits the narrower *signed* type, so in a
/// release build any value at or above the target's sign bit would be
/// poison; from the unsigned type the narrowing is `trunc nuw`. A
/// negative `x` fails this cast as it would the direct one.
pub inline fn unsigned(x: anytype) @Int(.unsigned, @bitSizeOf(@TypeOf(x))) {
    return @intCast(x);
}

/// `cur.lag[k](prev)`: lane `i` is `cur[i - k]` for `i >= k`, and
/// `prev[n - k + i]` below: the lanes of `prev` then `cur`, `k` lanes
/// back from the end. One constant two-vector shuffle, which LLVM lowers
/// to `ext` on NEON, `palignr` on x86 (with a lane-crossing permute for
/// AVX2's 32 bytes), and `i8x16.shuffle` on WASM. Typecheck holds `k` to
/// 1..n-1.
pub inline fn lag(comptime k: usize, cur: anytype, prev: @TypeOf(cur)) @TypeOf(cur) {
    if (comptime isWideMask(@TypeOf(cur))) return .{ .bytes = lag(k, cur.bytes, prev.bytes) };
    const info = @typeInfo(@TypeOf(cur)).vector;
    return @shuffle(info.child, prev, cur, lagIndices(info.len, k));
}

fn lagIndices(comptime n: usize, comptime k: usize) @Vector(n, i32) {
    @setEvalBranchQuota(100_000);
    var a: [n]i32 = undefined;
    for (&a, 0..) |*x, i| x.* = if (i < k) @intCast(n - k + i) else ~@as(i32, @intCast(i - k));
    return a;
}

/// `t.lookup(idx)` of a table `t` of 16, 32, or 64 bytes: lane `i` is
/// `t[idx[i]]`, or 0 where `idx[i]` is past the table. Each target's
/// table instruction takes 16 indexes at a time (a shorter `idx` is
/// filled out with indexes past the table, and a longer one taken in
/// pieces): NEON's `tbl` takes 1 to 4 table registers and gives 0 past
/// them. x86's `pshufb` (SSSE3; `vpshufb`, 32 indexes against a table
/// repeated in both halves, with AVX2) and WASM's `i8x16.swizzle` read one
/// 16-byte table piece, so each piece is looked up with the indexes moved
/// down to it, and the results OR together. `pshufb` reads only an
/// index's low 4 bits unless its bit 7 is set, which gives 0: a saturating
/// add of 0x70 sets bit 7 exactly where an index is 16 or more. Elsewhere,
/// and at compile time, a lane at a time (`lookupLanes`); every form gives
/// the same lanes (`test "lookup: every form agrees"`).
pub inline fn lookup(table: anytype, idx: anytype) @TypeOf(idx) {
    const n = @typeInfo(@TypeOf(idx)).vector.len;
    if (@inComptime() or comptime !lookup_instructions) return lookupLanes(table, idx);
    if (comptime n >= 16) return lookupPieces(table, idx);
    const wide = @shuffle(u8, idx, @as(@Vector(16, u8), @splat(0xFF)), padIndices(n));
    return @shuffle(u8, lookupPieces(table, wide), undefined, iota(n, 0));
}

/// `lookup` of 16 or more indexes, a target's table instructions at a time.
/// Vectors are cut into pieces and joined again by shuffles: through an
/// array, LLVM moves each 8 bytes at a time.
inline fn lookupPieces(table: anytype, idx: anytype) @TypeOf(idx) {
    const m = @typeInfo(@TypeOf(table)).vector.len;
    const n = @typeInfo(@TypeOf(idx)).vector.len;
    var ts: [m / 16]@Vector(16, u8) = undefined;
    inline for (&ts, 0..) |*t, j| t.* = @shuffle(u8, table, undefined, iota(16, 16 * j));
    const w = if (avx2 and n >= 32) 32 else 16;
    const W = @Vector(w, u8);
    var out: [n / w]W = undefined;
    inline for (&out, 0..) |*o, k| {
        const piece: W = @shuffle(u8, idx, undefined, iota(w, w * k));
        if (w == 32) {
            var r: W = @splat(0);
            inline for (ts, 0..) |t, j| {
                const both = @shuffle(u8, t, undefined, iota(32, 0) & @as(@Vector(32, i32), @splat(15)));
                r |= @"llvm.x86.avx2.pshuf.b"(both, (piece -% @as(W, @splat(16 * j))) +| @as(W, @splat(0x70)));
            }
            o.* = r;
        } else o.* = lookup16(m, ts, piece);
    }
    return joinPieces(w, n, out);
}

/// The `n / w` pieces of `w` bytes as one vector of `n`, by halves.
inline fn joinPieces(comptime w: usize, comptime n: usize, pieces: [n / w]@Vector(w, u8)) @Vector(n, u8) {
    if (n == w) return pieces[0];
    const h = n / 2;
    const lo = joinPieces(w, h, pieces[0 .. h / w].*);
    const hi = joinPieces(w, h, pieces[h / w ..].*);
    return @shuffle(u8, lo, hi, concatIndices(h));
}

/// The lanes of `a` then of `b`, each of `h` lanes.
fn concatIndices(comptime h: usize) @Vector(2 * h, i32) {
    var a: [2 * h]i32 = undefined;
    for (&a, 0..) |*x, i| x.* = if (i < h) @intCast(i) else ~@as(i32, @intCast(i - h));
    return a;
}

/// One 16-index piece of `lookup`.
inline fn lookup16(comptime m: usize, ts: [m / 16]@Vector(16, u8), idx: @Vector(16, u8)) @Vector(16, u8) {
    const P = @Vector(16, u8);
    if (comptime neon_intrinsics) return switch (m) {
        16 => @"llvm.aarch64.neon.tbl1.v16i8"(ts[0], idx),
        32 => @"llvm.aarch64.neon.tbl2.v16i8"(ts[0], ts[1], idx),
        else => @"llvm.aarch64.neon.tbl4.v16i8"(ts[0], ts[1], ts[2], ts[3], idx),
    };
    var r: P = @splat(0);
    inline for (ts, 0..) |t, j| {
        const down = idx -% @as(P, @splat(16 * j));
        r |= if (comptime wasm_simd) @"llvm.wasm.swizzle"(t, down) else @"llvm.x86.ssse3.pshuf.b.128"(t, down +| @as(P, @splat(0x70)));
    }
    return r;
}

/// Whether the target has a table instruction `lookup` uses: NEON, x86's
/// SSSE3, or WASM SIMD, each through LLVM.
const lookup_instructions = builtin.zig_backend == .stage2_llvm and (neon_intrinsics or wasm_simd or
    (builtin.cpu.arch == .x86_64 and std.Target.x86.featureSetHas(builtin.cpu.features, .ssse3)));
const avx2 = builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and
    std.Target.x86.featureSetHas(builtin.cpu.features, .avx2);

/// `lookup` a lane at a time.
fn lookupLanes(table: anytype, idx: anytype) @TypeOf(idx) {
    const m = @typeInfo(@TypeOf(table)).vector.len;
    const n = @typeInfo(@TypeOf(idx)).vector.len;
    const t: [m]u8 = table;
    const is: [n]u8 = idx;
    var out: [n]u8 = undefined;
    for (is, &out) |j, *o| o.* = if (j < m) t[j] else 0;
    return out;
}

/// Lanes `0..n` of a vector, then 16 - n lanes of the second operand's.
fn padIndices(comptime n: usize) @Vector(16, i32) {
    return padIndicesTo(16, n);
}

/// Lanes `0..n` of a vector, then `m - n` lanes of the second operand's
/// (its first lane, for an operand of every lane alike).
fn padIndicesTo(comptime m: usize, comptime n: usize) @Vector(m, i32) {
    var a: [m]i32 = undefined;
    for (&a, 0..) |*x, i| x.* = if (i < n) @intCast(i) else -1;
    return a;
}

/// The table instructions, each named only where `lookup_instructions`
/// picks it.
extern fn @"llvm.aarch64.neon.tbl1.v16i8"(@Vector(16, u8), @Vector(16, u8)) @Vector(16, u8);
extern fn @"llvm.aarch64.neon.tbl2.v16i8"(@Vector(16, u8), @Vector(16, u8), @Vector(16, u8)) @Vector(16, u8);
extern fn @"llvm.aarch64.neon.tbl4.v16i8"(@Vector(16, u8), @Vector(16, u8), @Vector(16, u8), @Vector(16, u8), @Vector(16, u8)) @Vector(16, u8);
extern fn @"llvm.x86.ssse3.pshuf.b.128"(@Vector(16, u8), @Vector(16, u8)) @Vector(16, u8);
extern fn @"llvm.x86.avx2.pshuf.b"(@Vector(32, u8), @Vector(32, u8)) @Vector(32, u8);
extern fn @"llvm.wasm.swizzle"(@Vector(16, u8), @Vector(16, u8)) @Vector(16, u8);

/// The Zig type of `Simd[Bool, n]`: a vector of `bool` up to 16 lanes, and
/// a `WideMask` above that. LLVM keeps a `@Vector(n, bool)` of more lanes
/// than one vector register holds in vector registers only within a basic
/// block: where it lives across blocks (a mask built up by a loop, an
/// argument or result of a call that is not inlined) it is taken apart into one general
/// register per lane, on NEON, SSE, AVX2 at 64 lanes, and WASM SIMD alike, which made a
/// 32-lane scan about 20 times slower than a 16-lane one. Bytes stay in
/// vector registers everywhere, and a comparison gives them with no work.
pub fn Mask(comptime n: comptime_int) type {
    // A lane count is a power of two from 2 to 64 (`resolve.simdInstance`),
    // which the helpers below rely on.
    comptime std.debug.assert(n >= 2 and n <= 64 and std.math.isPowerOfTwo(n));
    return if (n > 16) WideMask(n) else @Vector(n, bool);
}

/// A mask of more than 16 lanes: one byte per lane, 0xFF where the lane is
/// true and 0 where it is false, always one or the other. A distinct type, so that
/// it prints and is named as a mask, not as the bytes that hold it.
pub fn WideMask(comptime n: comptime_int) type {
    return struct {
        bytes: @Vector(n, u8),
        pub const __rig_mask = n;
    };
}

fn isWideMask(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "__rig_mask");
}

/// The lane count of `M`, a mask of either form.
fn maskLen(comptime M: type) comptime_int {
    return if (isWideMask(M)) M.__rig_mask else @typeInfo(M).vector.len;
}

/// `a op b` that compares two vectors other than masks: their lanes'
/// results as a mask.
pub inline fn mask(lanes: anytype) Mask(@typeInfo(@TypeOf(lanes)).vector.len) {
    const n = @typeInfo(@TypeOf(lanes)).vector.len;
    if (comptime n <= 16) return lanes;
    return .{ .bytes = @select(u8, lanes, @as(@Vector(n, u8), @splat(0xFF)), @as(@Vector(n, u8), @splat(0))) };
}

/// The mask of type `M` whose lanes are `lanes`: `Simd[Bool, n](a)`, a
/// `splat`, or a `Bool` beside a mask.
pub inline fn maskOf(comptime M: type, lanes: @Vector(maskLen(M), bool)) M {
    return mask(lanes);
}

/// The lanes of mask `m` as a vector of `bool`, for an operation that
/// reads them where they are used.
inline fn maskLanes(m: anytype) @Vector(maskLen(@TypeOf(m)), bool) {
    const n = maskLen(@TypeOf(m));
    if (comptime !isWideMask(@TypeOf(m))) return m;
    return @as(@Vector(n, i8), @bitCast(m.bytes)) < @as(@Vector(n, i8), @splat(0));
}

/// `m.array()`: the lanes of mask `m` as a `[n]Bool`.
pub inline fn maskArray(m: anytype) [maskLen(@TypeOf(m))]bool {
    return maskLanes(m);
}

/// `a & b`, `a | b`, and `a ^ b` of two masks, and `a == b` and `a != b`,
/// which compare them lane by lane; `m.bit_not()`. On a wide mask's bytes, `&`
/// and `|` are the lanes' minimum and maximum, which are the same for 0
/// and 0xFF: LLVM turns `|` and `&` of the bytes of comparisons back into
/// `<n x i1>` selects, which NEON then widens to bytes again with a shift
/// and a compare per 16 lanes (`shl`, `cmlt`), where `umax` and `umin` stay
/// bytes.
pub inline fn maskAnd(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (comptime isWideMask(@TypeOf(a))) .{ .bytes = @min(a.bytes, b.bytes) } else a & b;
}

pub inline fn maskOr(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (comptime isWideMask(@TypeOf(a))) .{ .bytes = @max(a.bytes, b.bytes) } else a | b;
}

pub inline fn maskXor(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (comptime isWideMask(@TypeOf(a))) .{ .bytes = a.bytes ^ b.bytes } else a ^ b;
}

pub inline fn maskEq(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (comptime isWideMask(@TypeOf(a))) .{ .bytes = ~(a.bytes ^ b.bytes) } else a == b;
}

pub inline fn maskNe(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return maskXor(a, b);
}

pub inline fn maskNot(m: anytype) @TypeOf(m) {
    return if (comptime isWideMask(@TypeOf(m))) .{ .bytes = ~m.bytes } else !m;
}

/// `m.select(a, b)`: lane `i` of `a` where lane `i` of `m` is true, and of
/// `b` where it is false; `a` and `b` may be masks.
pub inline fn maskSelect(m: anytype, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const pick = maskLanes(m);
    if (comptime isWideMask(@TypeOf(a))) return .{ .bytes = @select(u8, pick, a.bytes, b.bytes) };
    return @select(@typeInfo(@TypeOf(a)).vector.child, pick, a, b);
}

/// The mask helpers (`maskBits`, `maskFirst`, `maskAny`, `maskAll`, and the
/// functions they call) are `inline`: called, a wide mask is moved through
/// its lanes one by one (about 56 moves per 32 bytes on aarch64), where
/// inline LLVM keeps it in vector registers. They hold no checked
/// arithmetic, so a mask known at compile time gives the same answer
/// (`test "mask helpers: a mask known at compile time"`).
///
/// `m.bits()`: bit `i` is lane `i` of mask `m`, the higher bits 0. Each
/// target gets the fastest form measured for it (docs/internals/INTERNALS.md,
/// "Vectors"): NEON's pairwise-add reduction for 32 and 64 lanes, 16-lane
/// bitmasks on WASM SIMD for more than 16 (a wider mask would be taken
/// apart lane by lane), a multiply that gathers eight lanes at a time on
/// WASM without SIMD, and Zig's own `@bitCast` elsewhere (one `pmovmskb`
/// per 16 lanes on x86, one `i8x16.bitmask` on WASM SIMD), a piece at a
/// time held opaque for more than 16 lanes (`maskBitsOpaque`). Every form
/// gives the same bits (`test "maskBits: every form agrees"`).
pub inline fn maskBits(m: anytype) u64 {
    const n = maskLen(@TypeOf(m));
    if (comptime (n == 32 or n == 64) and neon_intrinsics) return maskBitsNeon(n, maskBytes(m));
    if (comptime n > 16 and wasm_simd) return maskBitsPieces(n, maskBytes(m));
    if (comptime n >= 8 and builtin.cpu.arch.isWasm() and !wasm_simd) return maskBitsSwar(n, maskBytes(m));
    if (comptime n > 16 and opaque_wide_bits) return maskBitsOpaque(n, maskBytes(m));
    // `@bitCast` of a mask gives wrong bits on aarch64 without NEON (Zig
    // 0.17); Rig builds no such target, so it takes this form too.
    return maskBitsCast(n, maskLanes(m));
}

/// `m.not().bits()`: the bits of `m` flipped, the higher bits 0. Flipped
/// lanes cost more on NEON: LLVM turns the `not` of comparisons ORed
/// together into a flipped comparison each (`cmeq` and `mvn`, then `bic`),
/// a vector instruction more per 16 lanes, where this flips one register.
pub inline fn maskBitsNot(m: anytype) u64 {
    const n = maskLen(@TypeOf(m));
    return ~maskBits(m) & std.math.maxInt(@Int(.unsigned, n));
}

/// `m.first()`: the index of the first true lane of mask `m`, or null.
/// One vector-to-register crossing decides it on NEON for 16 lanes or
/// more (`nibbleMask`; a wider mask tests the OR of its pieces with `umaxv`, and locates the
/// piece only when a lane is true); elsewhere `bits()` is already one
/// bitmask, whose lowest set bit is the lane.
pub inline fn maskFirst(m: anytype) ?i64 {
    const n = maskLen(@TypeOf(m));
    if (comptime n >= 16 and neon_intrinsics) {
        const bytes = maskBytes(m);
        if (comptime n == 16) {
            const found = nibbleMask(bytes);
            if (found == 0) return null;
            return @as(i64, @ctz(found) >> 2);
        }
        const pieces: [n / 16]@Vector(16, u8) = @bitCast(bytes);
        if (@"llvm.aarch64.neon.umaxv.i32.v16i8"(foldBytes(n, bytes, false)) == 0) return null;
        inline for (pieces, 0..) |piece, k| {
            const found = nibbleMask(piece);
            if (found != 0) return @as(i64, k * 16) + @as(i64, @ctz(found) >> 2);
        }
        unreachable;
    }
    const bits = maskBits(m);
    if (bits == 0) return null;
    return @ctz(bits);
}

/// `m.lanes()`: the iterator `L` (the prelude's `Lanes`) of the true lanes
/// of mask `m`. It holds one bit per true lane, lane `k` at bit
/// `k << shift`, in the form the target reaches fastest, so each step is
/// a count of trailing zeros, a shift by a constant, and a clear of the
/// lowest bit, all in one register. On NEON a 16-lane mask is its nibble
/// mask (`cmeq`, `shrn`, `fmov`) with one bit kept per nibble (shift 2),
/// and an 8-lane mask its bytes (`cmeq`, `fmov`) with one bit kept per
/// byte (shift 3), where `bits()` would gather each lane's bit with a
/// constant and a reduction (`addv`); every other mask is `bits()` (shift
/// 0): one `pmovmskb` per 16 lanes on x86, `i8x16.bitmask` on WASM SIMD,
/// NEON's pairwise adds for 32 and 64 lanes. Every form gives the same
/// lanes (`test "maskTrueLanes: every form agrees"`).
pub inline fn maskTrueLanes(comptime L: type, m: anytype) L {
    const n = maskLen(@TypeOf(m));
    if (comptime n == 16 and neon_intrinsics) return .{ .bits = laneNibbles(maskBytes(m)), .shift = 2 };
    if (comptime n == 8 and neon_intrinsics) return .{ .bits = laneBytes(maskBytes(m)), .shift = 3 };
    return .{ .bits = maskBits(m), .shift = 0 };
}

/// A 16-lane mask's bytes as one bit per lane, lane `k` at bit `4k`.
inline fn laneNibbles(bytes: @Vector(16, u8)) u64 {
    return nibbleMask(bytes) & 0x1111_1111_1111_1111;
}

/// An 8-lane mask's bytes as one bit per lane, lane `k` at bit `8k`.
inline fn laneBytes(bytes: @Vector(8, u8)) u64 {
    return @as(u64, @bitCast(bytes)) & 0x0101_0101_0101_0101;
}

/// A 16-byte mask (0xFF or 0 per byte) as 4 bits per byte in a `u64`,
/// lane `i` at bits `4i..4i+3`: a narrowing shift right by 4 (`shrn`)
/// and one `fmov`.
inline fn nibbleMask(bytes: @Vector(16, u8)) u64 {
    const wide: @Vector(8, u16) = @bitCast(bytes);
    const narrow: @Vector(8, u8) = @truncate(wide >> @as(@Vector(8, u4), @splat(4)));
    return @bitCast(narrow);
}

/// The OR (or AND) of the 16-byte pieces of `w`, 16 bytes or more (a
/// power of two, as every lane count is), by halving shuffles: an
/// OR over the pieces as an array makes LLVM move them through general
/// registers.
inline fn foldBytes(comptime n: usize, w: @Vector(n, u8), comptime and_: bool) @Vector(16, u8) {
    comptime std.debug.assert(n >= 16 and std.math.isPowerOfTwo(n));
    if (n == 16) return w;
    const h = n / 2;
    const lo = @shuffle(u8, w, undefined, iota(h, 0));
    const hi = @shuffle(u8, w, undefined, iota(h, h));
    return foldBytes(h, if (and_) lo & hi else lo | hi, and_);
}

/// The indices `from`, `from + 1`, ... of a shuffle mask.
fn iota(comptime n: usize, comptime from: i32) @Vector(n, i32) {
    // A mask known at compile time makes the caller's whole body run at
    // compile time, with these loops counted against its one quota.
    @setEvalBranchQuota(100_000);
    var a: [n]i32 = undefined;
    for (&a, 0..) |*x, j| x.* = from + @as(i32, @intCast(j));
    return a;
}

/// `m.any()`: whether any lane of mask `m` is true.
pub inline fn maskAny(m: anytype) bool {
    const n = maskLen(@TypeOf(m));
    // WASM SIMD reduces a mask of more than 16 lanes lane by lane; its
    // pieces OR into one, which `v128.any_true` tests.
    if (comptime wasm_simd and n > 16) return @reduce(.Or, foldBytes(n, maskBytes(m), false) >= @as(@Vector(16, u8), @splat(0x80)));
    // On NEON, the pieces OR into one, whose largest byte (`umaxv`) is
    // the answer; spelled as a reduction, LLVM turns it back into a
    // bitmask in a loop.
    if (comptime n >= 16 and neon_intrinsics) {
        return @"llvm.aarch64.neon.umaxv.i32.v16i8"(foldBytes(n, maskBytes(m), false)) != 0;
    }
    return @reduce(.Or, maskLanes(m));
}

/// `m.all()`: whether every lane of mask `m` is true.
pub inline fn maskAll(m: anytype) bool {
    const n = maskLen(@TypeOf(m));
    if (comptime wasm_simd and n > 16) return @reduce(.And, foldBytes(n, maskBytes(m), true) >= @as(@Vector(16, u8), @splat(0x80)));
    if (comptime n >= 16 and neon_intrinsics) {
        return @"llvm.aarch64.neon.uminv.i32.v16i8"(foldBytes(n, maskBytes(m), true)) != 0;
    }
    return @reduce(.And, maskLanes(m));
}

/// NEON's across-lanes maximum and minimum of 16 bytes; named only where
/// `neon_intrinsics` holds.
extern fn @"llvm.aarch64.neon.umaxv.i32.v16i8"(@Vector(16, u8)) i32;
extern fn @"llvm.aarch64.neon.uminv.i32.v16i8"(@Vector(16, u8)) i32;

/// A mask's lanes as bytes, 0xFF for true and 0 for false.
inline fn maskBytes(m: anytype) @Vector(maskLen(@TypeOf(m)), u8) {
    const n = maskLen(@TypeOf(m));
    if (comptime isWideMask(@TypeOf(m))) return m.bytes;
    return @select(u8, m, @as(@Vector(n, u8), @splat(0xFF)), @as(@Vector(n, u8), @splat(0)));
}

/// Whether NEON's intrinsics may be named: an aarch64 target with NEON,
/// built by LLVM (Zig's own backends do not know them, and an intrinsic
/// for a feature the target lacks stops LLVM). Decided once: a feature
/// test in an inline helper would count against the branch quota of
/// every function that calls it.
const neon_intrinsics = builtin.cpu.arch == .aarch64 and builtin.zig_backend == .stage2_llvm and
    std.Target.aarch64.featureSetHas(builtin.cpu.features, .neon);

/// Whether the target is WASM with its 128-bit SIMD.
const wasm_simd = builtin.cpu.arch.isWasm() and std.Target.wasm.featureSetHas(builtin.cpu.features, .simd128);

inline fn maskBitsCast(comptime n: usize, m: @Vector(n, bool)) u64 {
    return @as(@Int(.unsigned, n), @bitCast(m));
}

/// Whether a mask of more than 16 lanes gives its bits by
/// `maskBitsOpaque`: x86-64 built by LLVM, without AVX-512BW, whose `k`
/// registers hold a mask of 64 lanes and take shifts with no lane moves.
const opaque_wide_bits = x86_llvm and !std.Target.x86.featureSetHas(builtin.cpu.features, .avx512bw);

/// A mask of more than 16 lanes as the bitmasks of its pieces of 16 lanes
/// (32 with AVX2), one `pmovmskb` each, whose bytes first pass through an
/// empty `asm` (`opaqueBytes`). LLVM reads the bits of a whole mask's
/// `@bitCast` as the vector of `bool` they came from, and may do later
/// work on them on its lanes: a classifier's checked `<<` of them became
/// a shuffle of the lanes, which x86 without AVX-512 does a lane at a time
/// (`pextrb` and `pinsrb`, or bytes through the stack). From bytes it
/// cannot see past, each piece's bits stay an integer; LLVM still leaves
/// out a piece whose bits go unused (`bits() & 0xFF` takes one `pmovmskb`)
/// and, on AVX2, ORs two masks' pieces before one `pmovmskb`
/// (`a.bits() | b.bits()`).
inline fn maskBitsOpaque(comptime n: usize, lanes: @Vector(n, u8)) u64 {
    const w = if (avx2 and n % 32 == 0) 32 else 16;
    const bytes: [n]u8 = lanes;
    var r: u64 = 0;
    inline for (0..n / w) |k| {
        const piece: @Vector(w, u8) = bytes[k * w ..][0..w].*;
        const held = if (@inComptime()) piece else opaqueBytes(piece);
        const bits: @Int(.unsigned, w) = @bitCast(held >= @as(@Vector(w, u8), @splat(0x80)));
        r |= @as(u64, bits) << (k * w);
    }
    return r;
}

/// `v` itself, through an empty `asm` that LLVM cannot see into, on x86-64
/// (`x` is an SSE or AVX register); elsewhere `v` as it is.
inline fn opaqueBytes(v: anytype) @TypeOf(v) {
    if (comptime !x86_llvm) return v;
    return asm (""
        : [out] "=x" (-> @TypeOf(v)),
        : [in] "0" (v),
    );
}

const x86_llvm = builtin.cpu.arch == .x86_64 and builtin.zig_backend == .stage2_llvm;

/// simdjson's reduction: each lane's bit weighted within its byte, then
/// pairwise adds (`addp`) fold 16 lanes into 2 bytes, 64 into 8.
inline fn maskBitsNeon(comptime n: usize, bytes: @Vector(n, u8)) u64 {
    const V = @Vector(16, u8);
    const addp = @"llvm.aarch64.neon.addp.v16i8";
    const eight = [8]u8{ 1, 2, 4, 8, 16, 32, 64, 128 };
    const weights: @Vector(n, u8) = comptime weightsOf(n, eight);
    // The pieces come from the mask as bytes, never through `[n]bool`,
    // which would take each lane apart; the result is read as a lane of
    // a wider vector, one `fmov`.
    const pieces: [n / 16]V = @bitCast(bytes & weights);
    if (n == 32) {
        const s1 = addp(pieces[0], pieces[1]);
        const s2 = addp(s1, s1);
        const s3 = addp(s2, s2);
        return @as(@Vector(4, u32), @bitCast(s3))[0];
    }
    const s1 = addp(pieces[0], pieces[1]);
    const s2 = addp(pieces[2], pieces[3]);
    const s3 = addp(s1, s2);
    const s4 = addp(s3, s3);
    return @as(@Vector(2, u64), @bitCast(s4))[0];
}

/// `eight` repeated to `n` bytes.
fn weightsOf(comptime n: usize, comptime eight: [8]u8) [n]u8 {
    var w: [n]u8 = undefined;
    for (&w, 0..) |*x, i| x.* = eight[i % 8];
    return w;
}

/// NEON's pairwise add of two 16-byte vectors; named only where
/// `neon_intrinsics` holds.
extern fn @"llvm.aarch64.neon.addp.v16i8"(@Vector(16, u8), @Vector(16, u8)) @Vector(16, u8);

/// A mask of more than 16 lanes as 16-lane bitmasks, one `i8x16.bitmask`
/// each on WASM SIMD.
inline fn maskBitsPieces(comptime n: usize, lanes: @Vector(n, u8)) u64 {
    const bytes: [n]u8 = lanes;
    var r: u64 = 0;
    inline for (0..n / 16) |k| {
        const piece: @Vector(16, u8) = bytes[k * 16 ..][0..16].*;
        r |= @as(u64, @as(u16, @bitCast(piece >= @as(@Vector(16, u8), @splat(0x80))))) << (k * 16);
    }
    return r;
}

/// A mask's lanes as bytes of 0 or 1, gathered eight at a time into the
/// top byte of one multiply: lane `i` of eight lands on bit `56 + i`, and
/// no two partial products meet.
inline fn maskBitsSwar(comptime n: usize, lanes: @Vector(n, u8)) u64 {
    const bytes: [n]u8 = lanes & @as(@Vector(n, u8), @splat(1));
    var r: u64 = 0;
    inline for (0..n / 8) |k| {
        const x = std.mem.readInt(u64, bytes[k * 8 ..][0..8], .little);
        r |= ((x *% 0x0102040810204080) >> 56) << (k * 8);
    }
    return r;
}

/// A `read` or `write` of `n` bytes at `offset` that runs past `count`
/// bytes, or starts before them.
fn bytesPanic(comptime what: []const u8, n: usize, offset: anytype, count: usize) noreturn {
    @branchHint(.cold);
    std.debug.panic("byte " ++ what ++ " out of range: {d} bytes at offset {d} of {d}", .{ n, offset, count });
}

/// `readInt` with the tests `p` proves omitted; an unproven one panics as
/// `readInt`'s does.
pub fn readIntProven(comptime T: type, bytes: anytype, offset: Int, comptime endian: Endian, comptime p: Proven) T {
    const n = @divExact(@bitSizeOf(T), 8);
    const i = provenOffset(offset, bytes.len, n, p) orelse bytesPanic("read", n, offset, bytes.len);
    const Bits = @Int(.unsigned, @bitSizeOf(T));
    const lanes: @Vector(n, u8) = @as(*const [n]u8, @ptrCast(bytes.ptr + i)).*;
    const raw: Bits = @bitCast(lanes);
    return @bitCast(if (n > 1 and zigEndian(endian) != builtin.cpu.arch.endian()) @byteSwap(raw) else raw);
}

/// `writeInt` with the tests `p` proves omitted; an unproven one panics as
/// `writeInt`'s does.
pub fn writeIntProven(comptime T: type, bytes: anytype, offset: Int, value: T, comptime endian: Endian, comptime p: Proven) void {
    const n = @divExact(@bitSizeOf(T), 8);
    const i = provenOffset(offset, bytes.len, n, p) orelse bytesPanic("write", n, offset, bytes.len);
    const Bits = @Int(.unsigned, @bitSizeOf(T));
    const raw: Bits = @bitCast(value);
    const ordered = if (n > 1 and zigEndian(endian) != builtin.cpu.arch.endian()) @byteSwap(raw) else raw;
    const dst: *align(1) Bits = @ptrCast(bytes.ptr + i);
    dst.* = ordered;
}

/// `offset` as a `usize` with `offset + n <= count`, or null.
fn byteOffset(count: usize, offset: anytype, n: usize) ?usize {
    const i = std.math.cast(usize, offset) orelse return null;
    if (i > count or count - i < n) return null;
    return i;
}

fn zigEndian(comptime e: Endian) std.lang.Endian {
    return switch (e) {
        .little => .little,
        .big => .big,
    };
}

fn bounds(count: usize, lo: anytype, hi: anytype) [2]usize {
    const l = std.math.cast(usize, lo) orelse slicePanic();
    const h = if (@TypeOf(hi) == @TypeOf(null)) count else std.math.cast(usize, hi) orelse slicePanic();
    if (l > h or h > count) slicePanic();
    return .{ l, h };
}

fn slicePanic() noreturn {
    @branchHint(.cold);
    @panic("slice bounds out of range");
}

/// `a / b` on a type parameter's values: exact for floats, truncating
/// toward zero for integers.
pub fn div(a: anytype, b: anytype) linksection(program_section) @TypeOf(a, b) {
    const T = @TypeOf(a, b);
    return if (@typeInfo(T) == .float) @as(T, a) / @as(T, b) else @divTrunc(@as(T, a), @as(T, b));
}

/// `a % b`, for integers and floats (`arith.rem`).
pub fn rem(a: anytype, b: anytype) linksection(program_section) @TypeOf(a, b) {
    const T = @TypeOf(a, b);
    return arith.rem(@as(T, a), @as(T, b));
}

/// The longest length a Rig `Int` holds (`arith.max_len`).
pub const max_len = arith.max_len;

/// A length or count as a Rig `Int`; panics above `max_len`, which a
/// 64-bit target tests with one compare and a 32-bit one never needs to.
/// A length read (`lenOf`) tests only what `heldLen` does not cover.
pub fn len(n: usize) Int {
    if (@as(u64, n) > max_len) lenPanic();
    // Exact: `n <= max_len` here.
    return @bitCast(@as(u64, n));
}

/// `x.len` of a List, a Table, a slice, or an array (or a pointer to one)
/// as a Rig `Int`. A List's, a Table's, and a slice's length is at most
/// `max_len` by construction (`heldLen`), so the read tests nothing; the test stays
/// only for a slice of zero-bit elements, which no memory bounds, and
/// for an array, whose length is known at compile time and folds.
pub inline fn lenOf(x: anytype) Int {
    const n: usize = x.len;
    if (comptime lenHeld(@TypeOf(x))) return heldLen(n);
    return len(n);
}

/// Whether a length of `P`, a List, a Table, a slice, or a pointer to
/// one, is at most `max_len` by construction. A Table's is at most its
/// `n` slots, as only its pushes raise it, each up to `n`.
fn lenHeld(comptime P: type) bool {
    const T = switch (@typeInfo(P)) {
        .pointer => |p| if (p.size == .one) p.child else P,
        else => P,
    };
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .slice and @sizeOf(p.child) > 0,
        .@"struct" => @hasDecl(T, "__rig_list") or (@hasDecl(T, "__rig_table") and T.__rig_args[1] <= max_len),
        else => false,
    };
}

/// A length known to be at most `max_len`, as a Rig `Int`, with no test.
/// It holds for every List, String, and slice of elements of at least a
/// byte: such a buffer lies in memory, and no target addresses `2^62`
/// bytes (a 64-bit one at most `2^57`); `allocSlice` and `reallocSlice`
/// refuse a longer one all the same. A List of zero-bit elements, which
/// takes no memory, stops at `max_len` where it grows (`ListOf.growBy`).
/// A Table's length is at most its `n` slots, `n` at most `max_len`.
/// Debug builds verify it; an optimized build states it to the
/// optimizer, so the length read as an `Int` is known non-negative: past
/// a test `i < n` of that length, `heldOffset`'s one unsigned compare
/// folds to the sign test, where without the fact it stays whole.
pub inline fn heldLen(n: usize) Int {
    {
        // A length's bound by construction (above), asserted in debug.
        @setRuntimeSafety(proven_checks);
        if (@as(u64, n) > max_len) unreachable;
    }
    return @bitCast(@as(u64, n));
}

/// Out of line and cold, so the test costs a caller's inlining one
/// compare and a branch.
noinline fn lenPanic() noreturn {
    @branchHint(.cold);
    @panic("length out of range");
}

fn indexPanic() noreturn {
    @branchHint(.cold);
    @panic("index out of bounds");
}

pub fn oom() noreturn {
    @branchHint(.cold);
    @panic("out of memory");
}

// -----------------------------------------------------------------------------
// Process support
// -----------------------------------------------------------------------------

// Allocation. Debug builds check for leaks: every allocation goes through
// `LeakChecker`, which records each live block's address and size (no
// stack traces, so it costs a hash-map update per allocation). At exit a
// leak is reported with its count and size, and a double or mismatched
// free panics. Built with `RIG_LEAK_TRACE=1` (`Config.leak_trace`), the
// checker sits on Zig's
// `SafeAllocator`, which prints the stack trace of every leaked
// allocation (and of double frees) at the cost of capturing one per
// allocation. Built with `RIG_SANITIZE=1` (`Config.sanitize`), the
// checker sits on `Sanitizer`, which makes any
// use of freed memory crash where it happens (it takes precedence over
// `RIG_LEAK_TRACE`). Release builds allocate from Rig's own allocator
// (`alloc.zig`): a heap per thread, with no lock.

const builtin = @import("builtin");
const root = @import("root");
const leak_checked = builtin.optimize == .debug;
const leak_trace = leak_checked and config.leak_trace;
pub const sanitize = leak_checked and Sanitizer.supported and config.sanitize;
/// Built with `RIG_HEAP_PROFILE=1`, every allocation goes through
/// `HeapProfile`, which reports at exit what owned the program's memory
/// at its peak.
const heap_profile = config.heap_profile;
/// `RIG_HEAP_PROFILE=sites` also counts each block under the calls that
/// made it (`HeapProfile.siteOf`), a stack walk per allocation.
const heap_sites = heap_profile and config.heap_sites;
/// Built with `RIG_MAP_TRACE=1`, every operation on a built-in Map or Set
/// writes a record of it (`mapTraceOp`).
pub const map_trace = config.map_trace;

// Tasks. A program that makes tasks (`f(x)&`, `Config.tasks`) runs them
// on the scheduler (`sched.zig`): fibers
// on a worker thread per core. The runtime then keeps what belongs to one
// task in its fiber's `TaskState`, and takes a lock around output and the
// leak checker. Any other program compiles as if there were one thread,
// at no cost. The runtime's own unit tests take the concurrent paths, so
// they are tested.

const makes_tasks = config.tasks;
const concurrent = builtin.is_test or makes_tasks;
/// A program that makes tasks runs them on the scheduler (`sched.zig`).
pub const scheduled = makes_tasks;
/// A program that makes tasks and never names `task.set_worker_count`
/// (`Config.start_early`): its workers start as `main` starts
/// (`start`, `sched.startAhead`), so its first tasks find them running. One that
/// names `task.set_worker_count` starts them at its first task, as a batch's
/// programs do.
pub const start_early = scheduled and config.start_early;

/// Built to be preempted (`Config.preempt`), a program that makes tasks,
/// where the system has the preemption it
/// needs (`sched.preempt_built`), a task that runs a slice without
/// waiting is stopped by a signal (`sched.zig`, "Preemption"), and its
/// loops and recursive calls check nothing (`turn`, `tickCall`). Each
/// function of the program's own code is in `preempt_section`, the only
/// code a signal stops a task in.
pub const preempt = scheduled and sched.preempt_built and config.preempt;
pub const preempt_section = sched.preempt_section;

/// On the Mac, a word of the program's section aligned to 16 KiB, a page
/// of arm64 macOS: the section takes its largest member's alignment, so
/// it starts on a page boundary, and where the program's code falls
/// within a page depends on the program alone. A change to the runtime or
/// std moves none of it, and an Apple core's cost for a short loop that
/// crosses a 4 KiB boundary (docs/history/records/2026-11/code-align)
/// changes only when the program's own code does. Zig's linker keeps a
/// section's alignment from its members, not from its header. Never run;
/// a weak symbol, so the units of a split build, which each hold one,
/// keep one.
fn programSectionAnchor() align(16384) linksection(preempt_section) callconv(.c) void {}

comptime {
    if (preempt and builtin.object_format == .macho) @export(&programSectionAnchor, .{ .name = "__rig_program_section_anchor", .linkage = .weak });
}

/// `f(args...)`, the program's own `main` or a task's function, called
/// by the runtime: in a program built to be preempted, through a
/// function in `preempt_section` that is never inlined into its caller,
/// so `f`'s code, inlined into it or not, stays where a signal may stop
/// it; in any other, as a plain call.
pub inline fn callCode(comptime R: type, comptime f: anytype, args: anytype) R {
    if (!preempt) return @call(.auto, f, args);
    return @call(.never_inline, inCode, .{ R, f, args });
}

fn inCode(comptime R: type, comptime f: anytype, args: anytype) linksection(preempt_section) R {
    return @call(.auto, f, args);
}

/// What the runtime keeps for the task that is running: the depth and
/// queue of nested `*T` releases (`drainDropQueue`), how deep a `print`
/// is inside the value it writes (`writeValue`), the guard below the
/// task's stack (`mapStack`), what it shares with its owner
/// (`Control`), which `main` has none of, and the deadline its waiting
/// points fail after (`time.within`), on the monotonic clock in
/// nanoseconds.
pub const TaskState = struct {
    /// Narrow, so the state and `turns` fit a fiber's 304 bytes: the
    /// depths stop at `max_drop_depth` and `max_print_depth`.
    drop_depth: u16 = 0,
    drop_queue: std.ArrayList(PendingDrop) = .empty,
    print_depth: u16 = 0,
    stack_guard: StackGuard = .{},
    control: ?*Control = null,
    /// The task's own `Control`, which an actor's method run inline does
    /// not hide, as it hides `control`: what a panic finishes
    /// (`tasks.panicked`).
    own: ?*Control = null,
    deadline: ?i96 = null,
    /// The nearest `task.isolate` this task runs under: on its own
    /// fiber, or the one that started it (`tasks.Isolate`).
    isolate: ?*tasks.Isolate = null,
    /// Set while a panic stops the tasks of an isolate on this fiber: a
    /// panic then ends the program.
    unwinding: bool = false,
    /// Set while the task is an actor's runner, where a panic in a method
    /// stops (`tasks.panicStops`).
    runner: bool = false,
    /// The newest of the steps its frames would run on the way out, which
    /// a panic that abandons them runs instead (`Reset`).
    resets: ?*Reset = null,
    /// The orders in which its selects take ready arms (`tasks.Turns`).
    turns: ?*tasks.Turns = null,
};

/// A step a frame runs on its way out, to end what it began on a value
/// that outlives it (a `Signal`'s round of notifying): pushed on the
/// running task's list as the frame begins it, and taken off as the
/// frame ends it. A panic that stops at an isolate abandons the frames
/// above it with their `defer`s, and runs their steps instead
/// (`resetTo`), so the value is left as no frame was in it. Only for
/// values a frame may hold of its caller's: `task.isolate` leaves `f`'s
/// own half-changed.
pub const Reset = struct {
    next: ?*Reset = null,
    run: *const fn (*Reset) void,

    /// The frame begins what `run` ends. A program that makes no task
    /// isolates nothing, and keeps no list.
    pub inline fn begin(self: *Reset) void {
        if (!scheduled) return;
        const t = task();
        self.next = t.resets;
        t.resets = self;
    }

    /// The frame ends it itself, on its way out.
    pub inline fn end(self: *Reset) void {
        if (!scheduled) return;
        task().resets = self.next;
    }
};

/// A panic abandons the running task's frames: run their steps (`Reset`),
/// newest first, down to `mark`, the newest of a frame it leaves running.
pub fn resetTo(mark: ?*Reset) void {
    const t = task();
    while (t.resets) |r| {
        if (r == mark) break;
        t.resets = r.next;
        r.run(r);
    }
}

/// What a running task's frames change of its `TaskState` and put back on
/// their way out: its cancel and deadline (an actor's method run inline,
/// `time.within`), its depths of nested releases and prints and the
/// releases queued, and its steps (`Reset`). `task.isolate` marks them as
/// it begins, and a panic that stops at it puts them back (`backTo`).
pub const TaskMark = struct {
    control: ?*Control,
    deadline: ?i96,
    drop_depth: u16,
    queued: usize,
    print_depth: u16,
    resets: ?*Reset,
};

pub fn taskMark() TaskMark {
    const t = task();
    return .{
        .control = t.control,
        .deadline = t.deadline,
        .drop_depth = t.drop_depth,
        .queued = t.drop_queue.items.len,
        .print_depth = t.print_depth,
        .resets = t.resets,
    };
}

/// A panic stopped at the isolate that took `m`: run the steps of the
/// frames it abandoned, and put back what they changed. A release they
/// queued and never reached is left by the panic, as what they own is.
pub fn backTo(m: TaskMark) void {
    resetTo(m.resets);
    const t = task();
    t.control = m.control;
    t.deadline = m.deadline;
    t.drop_depth = m.drop_depth;
    t.print_depth = m.print_depth;
    const left = t.drop_queue.items;
    if (left.len > m.queued) {
        if (leak_checked) {
            LeakChecker.lock();
            defer LeakChecker.unlock();
            const fresh = left[m.queued..];
            leak_checker.leaveFrom(@intFromPtr(fresh.ptr), fresh.len * @sizeOf(PendingDrop));
        }
        if (m.queued == 0) t.drop_queue.clearAndFree(defaultAllocator()) else t.drop_queue.shrinkRetainingCapacity(m.queued);
    }
}

threadlocal var thread_task_var: TaskState = .{};
inline fn thread_task() *TaskState {
    return split.local(&thread_task_var, "runtime.thread_task");
}
var only_task_var: TaskState = .{};
const only_task = split.cell(&only_task_var, "runtime.only_task");

/// The running task's `TaskState`: on the scheduler, the running
/// fiber's.
pub inline fn task() *TaskState {
    if (scheduled) if (sched.current()) |f| return &f.state;
    // Outside every fiber; in a program built to be preempted, out of the
    // program's own code, which never reads a thread-local itself (a
    // signal may stop it and resume it on another thread).
    if (preempt) return @call(.never_inline, threadTask, .{});
    return if (concurrent) thread_task() else only_task;
}

/// The thread-local's address, read here alone: LLVM takes a
/// thread-local's address for a constant, which it would carry into the
/// caller, a call never inlined though it is, without the `asm` that
/// hides it.
noinline fn threadTask() *TaskState {
    var state = thread_task();
    asm volatile (""
        : [state] "+r" (state),
    );
    return state;
}

/// Held while a `print`, `warn`, or the final flush writes output, so the
/// lines of two tasks never interleave; and while the leak checker
/// updates its table.
var output_lock_var: std.Io.Mutex = .init;
const output_lock = split.cell(&output_lock_var, "runtime.output_lock");
var alloc_lock_var: std.Io.Mutex = .init;
const alloc_lock = split.cell(&alloc_lock_var, "runtime.alloc_lock");

fn lockOutput() void {
    if (preempt) sched.holdOff();
    if (concurrent) output_lock.lockUncancelable(io());
}

/// Take the output lock if it is free, counted as `lockOutput` counts it.
fn tryLockOutput() bool {
    if (preempt) sched.holdOff();
    const took = output_lock.tryLock();
    if (preempt and !took) sched.holdOn();
    return took;
}

/// Let go of the output lock. While bytes are left for stdout's room, an
/// edge of room read while the lock was held is written for now
/// (`stdoutRoom`).
fn unlockOutput() void {
    if (concurrent) {
        const left = stdout_left.*;
        output_lock.unlock(io());
        if (left) takeMissedRoomOff();
    }
    if (preempt) sched.holdOn();
}

var trace_allocator_var: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
const trace_allocator = split.cell(&trace_allocator_var, "runtime.trace_allocator");
var sanitizer_var: Sanitizer = .{};
const sanitizer = split.cell(&sanitizer_var, "runtime.sanitizer");
var leak_checker_var: LeakChecker = .{};
const leak_checker = split.cell(&leak_checker_var, "runtime.leak_checker");

/// The allocator behind every runtime allocation: in a release build,
/// Rig's own, a heap per thread with no lock (`alloc.zig`); in a debug
/// build, the leak checker's.
pub fn defaultAllocator() std.mem.Allocator {
    if (heap_profile) return heap_profiler.allocator();
    return ownAllocator();
}

/// The allocator `defaultAllocator` gives, or that `HeapProfile` counts
/// for.
fn ownAllocator() std.mem.Allocator {
    return if (leak_checked) leak_checker.allocator() else fast_alloc.allocator;
}

/// The allocator of release builds (`alloc.zig`).
pub const fast_alloc = @import("alloc.zig");

/// Whether `extend_from_bytes` maps a large run of the program's own
/// bytes rather than copying it (`alloc.mapRun`): in a Linux or macOS
/// build that takes `fast_alloc`, a release build with no heap profile.
/// Debug and sanitized builds copy, so the leak checker and `RIG_SANITIZE`
/// see heap buffers.
const maps_runs = fast_alloc.maps_files and !leak_checked and !heap_profile and !fills;

// Rig's own allocations skip the fill Zig's safe builds write over every
// new, moved, and freed buffer (`std.mem.Allocator.alloc`, `realloc`,
// `free`, `create`, `destroy` set the bytes to `undefined`, 0xAA): bounds
// checks keep safe Rig from reading a byte it never wrote, so the fill
// buys it nothing, and it was 4 to 8% of a compiler's time in a safe
// build. A sanitized build (`RIG_SANITIZE`) keeps it, so freed memory
// still reads as poison there.
const fills = sanitize;

/// `n` new `T`s, their bytes unwritten. Panics above `max_len`
/// (`heldLen`).
pub fn allocSlice(comptime T: type, n: usize) []T {
    if (@as(u64, n) > max_len) lenPanic();
    if (heap_profile) HeapProfile.owner(T);
    if (fills or n == 0 or @sizeOf(T) == 0) return defaultAllocator().alloc(T, n) catch oom();
    const bytes = std.math.mul(usize, @sizeOf(T), n) catch oom();
    const p = defaultAllocator().rawAlloc(bytes, .fromByteUnits(@alignOf(T)), @returnAddress()) orelse oom();
    return @as([*]T, @ptrCast(@alignCast(p)))[0..n];
}

/// `allocSlice` of `n` `T`s, every byte zero: memory the allocator knows
/// is zero already, never written before, is not written now
/// (`fast_alloc.allocZeroed`).
pub fn allocSliceZeroed(comptime T: type, n: usize) []T {
    if (fills or leak_checked or heap_profile or @sizeOf(T) == 0) {
        const buf = allocSlice(T, n);
        @memset(std.mem.sliceAsBytes(buf), 0);
        return buf;
    }
    if (@as(u64, n) > max_len) lenPanic();
    const bytes = std.math.mul(usize, @sizeOf(T), n) catch oom();
    // A block `allocZeroed` does not give is taken as `allocSlice` takes
    // it, and zeroed, so the two fail alike.
    const p = fast_alloc.allocZeroed(bytes, .fromByteUnits(@alignOf(T))) orelse {
        const buf = allocSlice(T, n);
        @memset(std.mem.sliceAsBytes(buf), 0);
        return buf;
    };
    return @as([*]T, @ptrCast(@alignCast(p)))[0..n];
}

/// Whether every byte of `value` is zero, padding among them: a value
/// whose padding is not reads as not zero and is filled as before.
inline fn allZero(comptime T: type, value: *const T) bool {
    return std.mem.allEqual(u8, std.mem.asBytes(value), 0);
}

/// `old`'s `T`s in a buffer of `n`: grown or shrunk in place when the
/// allocator can, otherwise copied to a new one.
pub fn reallocSlice(comptime T: type, old: []T, n: usize) []T {
    if (@as(u64, n) > max_len) lenPanic();
    if (heap_profile) HeapProfile.owner(T);
    if (fills or @sizeOf(T) == 0) return defaultAllocator().realloc(old, n) catch oom();
    if (old.len == 0) return allocSlice(T, n);
    if (n == 0) {
        freeSlice(T, old);
        return &.{};
    }
    const a = defaultAllocator();
    const alignment: std.mem.Alignment = .fromByteUnits(@alignOf(T));
    const bytes = std.math.mul(usize, @sizeOf(T), n) catch oom();
    const old_bytes = heldBytes(T, old);
    if (a.rawRemap(old_bytes, alignment, bytes, @returnAddress())) |p| return @as([*]T, @ptrCast(@alignCast(p)))[0..n];
    const p = a.rawAlloc(bytes, alignment, @returnAddress()) orelse oom();
    const kept = @min(bytes, old_bytes.len);
    @memcpy(p[0..kept], old_bytes[0..kept]);
    a.rawFree(old_bytes, alignment, @returnAddress());
    return @as([*]T, @ptrCast(@alignCast(p)))[0..n];
}

/// The bytes of `buf`, a block `allocSlice` or `reallocSlice` made (or
/// a part of one): `sliceAsBytes` with no test that the byte count fits,
/// which those two tested when they made the block (`std.math.mul`).
inline fn heldBytes(comptime T: type, buf: []T) []u8 {
    if (comptime @sizeOf(T) == 0) return &.{};
    invariant(buf.len <= std.math.maxInt(usize) / @sizeOf(T));
    const p: [*]u8 = @ptrCast(buf.ptr);
    return p[0 .. buf.len *% @sizeOf(T)];
}

/// Free what `allocSlice` or `reallocSlice` gave.
pub fn freeSlice(comptime T: type, buf: []T) void {
    if (fills) return defaultAllocator().free(buf);
    const bytes = heldBytes(T, buf);
    if (bytes.len == 0) return;
    defaultAllocator().rawFree(bytes, .fromByteUnits(@alignOf(T)), @returnAddress());
}

/// Free what `create` gave.
pub fn destroy(ptr: anytype) void {
    const T = @typeInfo(@TypeOf(ptr)).pointer.child;
    if (fills or @sizeOf(T) == 0) return defaultAllocator().destroy(ptr);
    const bytes: [*]u8 = @ptrCast(ptr);
    defaultAllocator().rawFree(bytes[0..@sizeOf(T)], .fromByteUnits(@alignOf(T)), @returnAddress());
}

/// What owns the program's memory (`RIG_HEAP_PROFILE=1`): every live
/// block's size and owner, the type `allocSlice`, `reallocSlice`, or
/// `create` names just before it allocates (a List's or slice's element,
/// a box's value), or `untyped` for a block allocated another way, as text
/// a writer builds. Each owner counts its live bytes and blocks; when the
/// bytes live in all first pass the highest seen by more than a 200th, it
/// records every owner's then (`peak`). `report`, at exit, prints the
/// owners at that peak, largest first. The requested bytes are counted,
/// not the allocator's rounding up of them; its own tables live in
/// `smp_allocator`, outside the count. Each block is also counted under
/// its site: its owner and the return addresses of the calls that made
/// it (`depth` of them), so the report can say which code holds an
/// owner's bytes, the largest sites printed as stack traces.
const HeapProfile = struct {
    const Owner = struct {
        name: []const u8,
        live: usize = 0,
        blocks: usize = 0,
        at_peak: usize = 0,
        blocks_at_peak: usize = 0,
        made: usize = 0,
    };
    /// The calls a site keeps, innermost first.
    const depth = 24;
    const SiteKey = struct { owner: *Owner, frames: [depth]usize };
    const Site = struct {
        key: SiteKey,
        len: usize,
        live: usize = 0,
        blocks: usize = 0,
        at_peak: usize = 0,
        blocks_at_peak: usize = 0,
    };
    const Block = struct { size: usize, owner: *Owner, site: *Site };

    live: std.AutoHashMapUnmanaged(usize, Block) = .empty,
    owners: std.ArrayList(*Owner) = .empty,
    sites: std.AutoHashMapUnmanaged(SiteKey, *Site) = .empty,
    bytes: usize = 0,
    peak: usize = 0,
    recorded: usize = 0,

    var untyped_var: Owner = .{ .name = "untyped" };
    const untyped = split.cell(&untyped_var, "runtime.profile_untyped");
    /// Every block's site when sites are not counted.
    var no_site_var: Site = .{ .key = .{ .owner = &untyped_var, .frames = @splat(0) }, .len = 0 };
    const no_site = split.cell(&no_site_var, "runtime.profile_no_site");
    /// The owner the next allocation on this thread is for.
    threadlocal var next_var: ?*Owner = null;
    inline fn next() *?*Owner {
        return split.local(&next_var, "runtime.profile_next");
    }
    /// The owner of every allocation on this thread that names none, while
    /// code that allocates through a Zig writer runs (`within`).
    threadlocal var scope_var: ?*Owner = null;
    inline fn scope() *?*Owner {
        return split.local(&scope_var, "runtime.profile_scope");
    }

    const table_allocator = std.heap.smp_allocator;

    fn of(comptime T: type) *Owner {
        const S = struct {
            var o: Owner = .{ .name = @typeName(T) };
        };
        return &S.o;
    }

    /// The next allocation is `T`'s.
    inline fn owner(comptime T: type) void {
        next().* = of(T);
    }

    /// Until `leave`, an allocation that names no owner is `T`'s.
    inline fn within(comptime T: type) void {
        scope().* = of(T);
    }

    inline fn leave() void {
        scope().* = null;
    }

    fn allocator(self: *HeapProfile) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn lock() void {
        if (preempt) sched.holdOff();
        if (concurrent) profile_lock.lockUncancelable(io());
    }

    fn unlock() void {
        if (concurrent) profile_lock.unlock(io());
        if (preempt) sched.holdOn();
    }

    fn taken() *Owner {
        const o = next().* orelse scope().* orelse untyped;
        next().* = null;
        return o;
    }

    /// The site of an allocation made by the calls that led to it, after
    /// `first`, the call into the allocator.
    fn siteOf(self: *HeapProfile, o: *Owner, first: usize) *Site {
        if (!heap_sites) return no_site;
        var buf: [depth]usize = @splat(0);
        const trace = std.debug.captureCurrentStackTrace(.{ .first_address = first }, &buf);
        var key: SiteKey = .{ .owner = o, .frames = @splat(0) };
        const n = @min(trace.return_addresses.len, depth);
        @memcpy(key.frames[0..n], trace.return_addresses[0..n]);
        const got = self.sites.getOrPut(table_allocator, key) catch oom();
        if (!got.found_existing) {
            const site = table_allocator.create(Site) catch oom();
            site.* = .{ .key = key, .len = n };
            got.value_ptr.* = site;
        }
        return got.value_ptr.*;
    }

    fn add(self: *HeapProfile, addr: usize, size: usize, o: *Owner, site: *Site) void {
        if (o.made == 0 and o.live == 0 and o.blocks == 0) self.owners.append(table_allocator, o) catch oom();
        self.live.put(table_allocator, addr, .{ .size = size, .owner = o, .site = site }) catch oom();
        o.live += size;
        o.blocks += 1;
        o.made += 1;
        site.live += size;
        site.blocks += 1;
        self.bytes += size;
        if (self.bytes > self.peak) {
            self.peak = self.bytes;
            if (self.bytes > self.recorded + self.recorded / 200) {
                self.recorded = self.bytes;
                for (self.owners.items) |each| {
                    each.at_peak = each.live;
                    each.blocks_at_peak = each.blocks;
                }
                var it = self.sites.valueIterator();
                while (it.next()) |each| {
                    each.*.at_peak = each.*.live;
                    each.*.blocks_at_peak = each.*.blocks;
                }
            }
        }
    }

    fn drop(self: *HeapProfile, addr: usize) ?Block {
        const b = (self.live.fetchRemove(addr) orelse return null).value;
        b.owner.live -= b.size;
        b.owner.blocks -= 1;
        b.site.live -= b.size;
        b.site.blocks -= 1;
        self.bytes -= b.size;
        return b;
    }

    fn alloc(ctx: *anyopaque, n: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *HeapProfile = @ptrCast(@alignCast(ctx));
        const o = taken();
        const p = ownAllocator().rawAlloc(n, alignment, ret_addr) orelse return null;
        lock();
        defer unlock();
        self.add(@intFromPtr(p), n, o, self.siteOf(o, @returnAddress()));
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *HeapProfile = @ptrCast(@alignCast(ctx));
        // A resize that fails leaves the owner for the allocation after it.
        if (!ownAllocator().rawResize(memory, alignment, new_len, ret_addr)) return false;
        const o = taken();
        lock();
        defer unlock();
        // A block keeps its owner and site as it grows in place.
        const was = self.drop(@intFromPtr(memory.ptr));
        const kept = if (was) |b| b.owner else o;
        self.add(@intFromPtr(memory.ptr), new_len, kept, if (was) |b| b.site else self.siteOf(o, @returnAddress()));
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *HeapProfile = @ptrCast(@alignCast(ctx));
        const p = ownAllocator().rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        const o = taken();
        lock();
        defer unlock();
        const was = self.drop(@intFromPtr(memory.ptr));
        const kept = if (was) |b| b.owner else o;
        self.add(@intFromPtr(p), new_len, kept, if (was) |b| b.site else self.siteOf(o, @returnAddress()));
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *HeapProfile = @ptrCast(@alignCast(ctx));
        next().* = null;
        lock();
        _ = self.drop(@intFromPtr(memory.ptr));
        unlock();
        ownAllocator().rawFree(memory, alignment, ret_addr);
    }

    /// The owners of the peak, largest first, on stderr.
    fn report(self: *HeapProfile) void {
        const items = self.owners.items;
        std.mem.sort(*Owner, items, {}, struct {
            fn more(_: void, a: *Owner, b: *Owner) bool {
                return a.at_peak > b.at_peak;
            }
        }.more);
        const mib = 1024.0 * 1024.0;
        std.debug.print("rig: heap profile: {d:.1} MiB live at the peak, in {d} owners; by what owned them then:\n", .{ @as(f64, @floatFromInt(self.recorded)) / mib, items.len });
        std.debug.print("{s:>10} {s:>6} {s:>10} {s:>8} {s:>11}  {s}\n", .{ "MiB", "share", "blocks", "avg B", "ever made", "owner: a List's or slice's element, a box's value; u8 is text" });
        var shown: usize = 0;
        for (items) |o| {
            if (shown == 40 or o.at_peak == 0) break;
            shown += 1;
            const share = 100.0 * @as(f64, @floatFromInt(o.at_peak)) / @as(f64, @floatFromInt(@max(self.recorded, 1)));
            std.debug.print("{d:>10.2} {d:>5.1}% {d:>10} {d:>8} {d:>11}  {s}\n", .{ @as(f64, @floatFromInt(o.at_peak)) / mib, share, o.blocks_at_peak, o.at_peak / @max(o.blocks_at_peak, 1), o.made, o.name });
        }
        if (heap_sites) self.reportSites(mib);
    }

    /// The sites that held the most at the peak, each with the calls that
    /// made its blocks.
    fn reportSites(self: *HeapProfile, mib: f64) void {
        var all: std.ArrayList(*Site) = .empty;
        defer all.deinit(table_allocator);
        var it = self.sites.valueIterator();
        while (it.next()) |site| if (site.*.at_peak > 0) all.append(table_allocator, site.*) catch return;
        std.mem.sort(*Site, all.items, {}, struct {
            fn more(_: void, a: *Site, b: *Site) bool {
                return a.at_peak > b.at_peak;
            }
        }.more);
        std.debug.print("rig: heap profile: the {d} sites that held the most at the peak, each with the calls that made it:\n", .{@min(all.items.len, 20)});
        for (all.items[0..@min(all.items.len, 20)], 1..) |site, i| {
            const share = 100.0 * @as(f64, @floatFromInt(site.at_peak)) / @as(f64, @floatFromInt(@max(self.recorded, 1)));
            std.debug.print("\n#{d}: {d:.2} MiB, {d:.1}%, {d} blocks of {s}, made in\n", .{ i, @as(f64, @floatFromInt(site.at_peak)) / mib, share, site.blocks_at_peak, site.key.owner.name });
            printCalls(site.key.frames[0..site.len]);
        }
    }

    /// The first calls of `frames` in the program's own code, one a line,
    /// as `function (file:line)`: frames in the runtime and in Zig's
    /// library are left out.
    fn printCalls(frames: []const usize) void {
        const debug_io = std.Options.debug_io;
        const info = std.debug.getSelfDebugInfo() catch return;
        var arena: std.heap.ArenaAllocator = .init(table_allocator);
        defer arena.deinit();
        var shown: usize = 0;
        for (frames) |addr| {
            if (shown == 5 or addr == 0) break;
            var symbols: std.ArrayList(std.debug.Symbol) = .empty;
            // A return address is the instruction after the call.
            info.getSymbols(debug_io, arena.allocator(), arena.allocator(), addr -| 1, true, &symbols) catch continue;
            for (symbols.items) |sym| {
                const loc = sym.source_location orelse continue;
                const file = loc.file_name;
                if (std.mem.indexOf(u8, file, "/lib/std/") != null or std.mem.endsWith(u8, file, "/runtime.zig") or std.mem.endsWith(u8, file, "/alloc.zig")) continue;
                if (shown == 5) break;
                shown += 1;
                std.debug.print("    {s} ({s}:{d})\n", .{ sym.name orelse "?", std.fs.path.basename(file), loc.line });
            }
        }
        if (shown == 0) std.debug.print("    (only the runtime's own calls)\n", .{});
    }
};

var heap_profiler_var: HeapProfile = .{};
const heap_profiler = split.cell(&heap_profiler_var, "runtime.heap_profiler");
var profile_lock_var: std.Io.Mutex = .init;
const profile_lock = split.cell(&profile_lock_var, "runtime.profile_lock");

// The trace of the built-in Map and Set (`RIG_MAP_TRACE=1` at build
// time, docs/internals/INTERNALS.md, "The Map trace"). The root's `Config`
// sets `map_trace`, the compiler gives each Map and Set a
// field `__rig_trace`, the id the trace knows it by (0 before its
// first write), and wraps each of their operations in a call to
// `mapTraceOp`, which writes one record of 48 bytes, little-endian, to
// `$RIG_MAP_TRACE_FILE` (default `rig-map-trace.bin`), and a line
// naming each new id's types to the file of that name and `.types`. A
// build without the switch has neither the field nor the calls, and
// none of this code.

/// What a Map trace record says happened: a lookup (`has`, `get`,
/// `edit`), a write that may insert (`put`, `replace`, `put_if_absent`, the
/// `ensure`s, a Set's `add`), a `take`, a `clear`, a Map or Set the
/// trace first sees, one dropped, its table built anew (`grow`, on a
/// growth or a `reserve`), and a `retain`.
pub const MapOp = enum(u3) { get, put, remove, clear, new, drop, grow, retain };

/// The key a record names: its hash, its width in bytes, and its first
/// 24 bytes.
pub const MapTraceKey = struct {
    hash: u64 = 0,
    width: usize = 0,
    head: [24]u8 = @splat(0),

    fn add(self: *MapTraceKey, bytes: []const u8) void {
        if (self.width < self.head.len) {
            const n = @min(bytes.len, self.head.len - self.width);
            @memcpy(self.head[self.width..][0..n], bytes[0..n]);
        }
        self.width +|= bytes.len;
    }

    /// The bytes of `x`, a key of type `T`: text its bytes, a number,
    /// enum, or Bool its own, a struct, array, or slice its parts in
    /// order, an optional its value (nothing when `none`), a view what
    /// it views, and a tagged union its tag and then its payload.
    fn bytesOf(self: *MapTraceKey, comptime T: type, x: T) void {
        if (comptime isString(T)) return self.add(stringBytes(x));
        if (comptime isOptStruct(T)) return if (some(x)) |v| self.bytesOf(Payload(T), v);
        switch (@typeInfo(T)) {
            .optional => |o| if (x) |v| self.bytesOf(o.child, v),
            .pointer => |p| {
                if (comptime isStringView(T)) return self.add(x);
                if (comptime isShared(T)) return self.bytesOf(@FieldType(p.child, "value"), x.value);
                if (p.size == .one) return self.bytesOf(p.child, x.*);
                if (p.size == .slice) for (x) |e| self.bytesOf(p.child, e);
            },
            .array => |a| for (x) |e| self.bytesOf(a.child, e),
            .@"struct" => |st| inline for (st.field_names, st.field_types) |name, F| self.bytesOf(F, @field(x, name)),
            .@"union" => |u| if (u.tag_type) |Tag| switch (x) {
                inline else => |v, tag| {
                    self.bytesOf(Tag, tag);
                    self.bytesOf(@TypeOf(v), v);
                },
            },
            .@"enum" => self.add(std.mem.asBytes(&@backingInt(x))),
            .int, .bool => self.add(std.mem.asBytes(&x)),
            else => {},
        }
    }
};

/// The key of a Map or Set of keys `K` that an operation is given: `k`,
/// a `K` or a read view of one, hashed as the Map hashes it.
pub fn mapTraceKey(comptime K: type, k: anytype) MapTraceKey {
    var key: MapTraceKey = .{};
    if (comptime @TypeOf(k) == K) {
        key.hash = hash(k);
        key.bytesOf(K, k);
    } else {
        const v = viewed(K, k);
        key.hash = hash(v);
        key.bytesOf(@TypeOf(v), v);
    }
    return key;
}

/// Whether a lookup's result, a Bool or an optional, found its key.
pub fn mapTraceFound(r: anytype) bool {
    if (comptime @TypeOf(r) == bool) return r;
    return some(r) != null;
}

/// The type of parameter `i` of `f`, and what `f` returns: the types a
/// wrapper of a Map's operation takes and returns as it does.
pub fn MapTraceParam(comptime f: anytype, comptime i: usize) type {
    return @typeInfo(@TypeOf(f)).@"fn".param_types[i].?;
}

pub fn MapTraceResult(comptime f: anytype) type {
    return @typeInfo(@TypeOf(f)).@"fn".return_type.?;
}

/// Give the Map or Set `self` points to, of keys `K` and values `V`
/// (`void` for a Set), its id, before an operation on it: a Map gets
/// its id, with a `new` record, before its first operation is done. One
/// only read so far (`self` read-only) is known by its address until a
/// write stores the id in it.
pub fn mapTraceSee(comptime K: type, comptime V: type, self: anytype) void {
    if (self.__rig_trace != 0) return;
    map_tracer.lock();
    defer map_tracer.unlock();
    _ = map_tracer.idOf(K, V, self);
}

/// Record operation `op` on the Map or Set `self` points to, of keys `K`
/// and values `V` (`void` for a Set), done: `key` its key, `hit` whether
/// the key was there, `extra` the slots of a table built anew.
pub fn mapTraceOp(comptime K: type, comptime V: type, self: anytype, op: MapOp, key: MapTraceKey, hit: bool, extra: u64) void {
    map_tracer.lock();
    defer map_tracer.unlock();
    const id = map_tracer.idOf(K, V, self);
    map_tracer.record(op, hit, key, id, if (V == void) 0 else @sizeOf(V), self.len, extra);
}

/// The record of a traced Map or Set that `value` points to as it is
/// dropped (`dropElement`); nothing for one the trace never saw.
fn mapTraceDrop(value: anytype) void {
    map_tracer.lock();
    defer map_tracer.unlock();
    const id = if (value.__rig_trace != 0) value.__rig_trace else map_tracer.forget(@intFromPtr(value)) orelse return;
    map_tracer.record(.drop, false, .{}, id, 0, value.len, 0);
}

const MapTracer = struct {
    records: ?std.Io.File.Writer = null,
    types: ?std.Io.File.Writer = null,
    /// The ids of Maps only read so far, by address.
    read_only: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    last_id: u32 = 0,
    last_thread: u32 = 0,
    failed: bool = false,

    var records_buffer_var: [1 << 20]u8 = undefined;
    const records_buffer = split.cell(&records_buffer_var, "runtime.trace_records_buffer");
    var types_buffer_var: [1 << 16]u8 = undefined;
    const types_buffer = split.cell(&types_buffer_var, "runtime.trace_types_buffer");
    var name_buffer_var: [4096]u8 = undefined;
    const name_buffer = split.cell(&name_buffer_var, "runtime.trace_name_buffer");
    /// This thread's number, from 1 in the order threads first record.
    threadlocal var thread_var: u32 = 0;
    inline fn thread() *u32 {
        return split.local(&thread_var, "runtime.trace_thread");
    }

    fn lock(_: *MapTracer) void {
        if (preempt) sched.holdOff();
        if (concurrent) map_trace_lock.lockUncancelable(io());
    }

    fn unlock(_: *MapTracer) void {
        if (concurrent) map_trace_lock.unlock(io());
        if (preempt) sched.holdOn();
    }

    /// Create the record file and its `.types` beside it, as the
    /// program starts.
    fn open(self: *MapTracer, environ: std.process.Environ) void {
        const path = environ.getPosix("RIG_MAP_TRACE_FILE") orelse "rig-map-trace.bin";
        const types_path = std.fmt.bufPrint(name_buffer, "{s}.types", .{path}) catch return self.fail(path, error.NameTooLong);
        const dir = std.Io.Dir.cwd();
        const records = dir.createFile(io(), path, .{}) catch |err| return self.fail(path, err);
        const types = dir.createFile(io(), types_path, .{}) catch |err| return self.fail(types_path, err);
        self.records = records.writerStreaming(io(), records_buffer);
        self.types = types.writerStreaming(io(), types_buffer);
    }

    fn fail(self: *MapTracer, path: []const u8, err: anyerror) void {
        if (!self.failed) std.debug.print("rig: RIG_MAP_TRACE cannot write `{s}`: {s}\n", .{ path, @errorName(err) });
        self.failed = true;
        self.records = null;
        self.types = null;
    }

    /// The id of the Map `self` points to, given at its first record,
    /// with a `new` record and a line of `.types`.
    fn idOf(self: *MapTracer, comptime K: type, comptime V: type, map: anytype) u32 {
        if (map.__rig_trace != 0) return map.__rig_trace;
        const writable = !@typeInfo(@TypeOf(map)).pointer.attrs.@"const";
        const addr = @intFromPtr(map);
        const id = (if (writable) self.forget(addr) else self.read_only.get(addr)) orelse blk: {
            self.last_id += 1;
            const id = self.last_id;
            if (!writable) self.read_only.put(std.heap.smp_allocator, addr, id) catch oom();
            if (self.types) |*w| w.interface.print("{d}\t{s}\t{s}\t{s}\n", .{ id, comptime traceName(K), if (V == void) "-" else comptime traceName(V), if (V == void) "Set" else "Map" }) catch |err| self.fail("the .types file", err);
            self.record(.new, false, .{}, id, if (V == void) 0 else @sizeOf(V), map.len, 0);
            break :blk id;
        };
        if (writable) map.__rig_trace = id;
        return id;
    }

    /// The id a Map read at address `addr` was given, which it no longer
    /// holds there.
    fn forget(self: *MapTracer, addr: usize) ?u32 {
        const kv = self.read_only.fetchRemove(addr) orelse return null;
        return kv.value;
    }

    fn record(self: *MapTracer, op: MapOp, hit: bool, key: MapTraceKey, id: u32, value_bytes: usize, length: i64, extra: u64) void {
        const w = if (self.records) |*w| w else return;
        if (thread().* == 0) {
            self.last_thread += 1;
            thread().* = self.last_thread;
        }
        const t = thread().* - 1;
        var rec: [48]u8 = undefined;
        rec[0] = @as(u8, @backingInt(op)) | @as(u8, @truncate(t << 3));
        rec[1] = @as(u8, @intFromBool(hit)) | @as(u8, @truncate((t >> 5) << 1));
        std.mem.writeInt(u16, rec[2..4], std.math.cast(u16, key.width) orelse std.math.maxInt(u16), .little);
        std.mem.writeInt(u32, rec[4..8], id, .little);
        std.mem.writeInt(u32, rec[8..12], std.math.cast(u32, value_bytes) orelse std.math.maxInt(u32), .little);
        std.mem.writeInt(u32, rec[12..16], std.math.cast(u32, length) orelse std.math.maxInt(u32), .little);
        std.mem.writeInt(u64, rec[16..24], if (op == .grow) extra else key.hash, .little);
        rec[24..48].* = key.head;
        w.interface.writeAll(&rec) catch |err| self.fail("the trace", err);
    }

    /// Write out what is buffered and close both files, as the program
    /// ends (`finish`).
    fn close(self: *MapTracer) void {
        if (self.records) |*w| {
            w.interface.flush() catch |err| self.fail("the trace", err);
            w.file.close(io());
        }
        if (self.types) |*w| {
            w.interface.flush() catch |err| self.fail("the .types file", err);
            w.file.close(io());
        }
        self.records = null;
        self.types = null;
        self.read_only.deinit(std.heap.smp_allocator);
    }
};

/// `T` as the trace's `.types` names it: a type the compiler writes as
/// Rig spells it, its module first, and any other by Zig's name.
fn traceName(comptime T: type) []const u8 {
    const plain = .{
        .{ i64, "Int" },   .{ f64, "Float" }, .{ bool, "Bool" }, .{ String, "String" }, .{ []const u8, "?String" },
        .{ i8, "I8" },     .{ i16, "I16" },   .{ i32, "I32" },   .{ i128, "I128" },     .{ u8, "U8" },
        .{ u16, "U16" },   .{ u32, "U32" },   .{ u64, "U64" },   .{ u128, "U128" },     .{ f32, "F32" },
        .{ void, "Void" },
    };
    inline for (plain) |p| if (p[0] == T) return p[1];
    if (comptime isOptStruct(T)) return traceName(Payload(T)) ++ "?";
    switch (@typeInfo(T)) {
        .optional => |o| return traceName(o.child) ++ "?",
        .@"struct", .@"union", .@"enum" => if (@hasDecl(T, decl(.name))) {
            const name = T.__rig_name;
            var text: []const u8 = if (name.module.len == 0) "" else name.module ++ ".";
            if (@TypeOf(name.name) == []const u8 or @typeInfo(@TypeOf(name.name)) == .pointer) return text ++ name.name;
            inline for (name.name) |part| text = text ++ switch (@TypeOf(part)) {
                type => traceName(part),
                else => if (comptime isStringView(@TypeOf(part))) part else std.fmt.comptimePrint("{d}", .{part}),
            };
            return text;
        },
        else => {},
    }
    return @typeName(T);
}

var map_tracer_var: MapTracer = .{};
const map_tracer = split.cell(&map_tracer_var, "runtime.map_tracer");
var map_trace_lock_var: std.Io.Mutex = .init;
const map_trace_lock = split.cell(&map_trace_lock_var, "runtime.map_trace_lock");

/// Tracks every live allocation by address. Its own table lives in
/// `smp_allocator`, outside the count.
const LeakChecker = struct {
    live: std.AutoHashMapUnmanaged(usize, usize) = .empty,
    bytes: usize = 0,
    /// The most `bytes` has been, and how many allocations were made
    /// (`os.memory`).
    peak: usize = 0,
    allocs: usize = 0,
    /// The allocations made under an isolate, with its id, or `left`
    /// once a panic stopped that isolate and left them: counted apart,
    /// as `left_count` and `left_bytes`, not as leaks.
    tags: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    /// Each isolate's id -> the id of the isolate it is inside, or 0.
    outer: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    left_count: usize = 0,
    left_bytes: usize = 0,

    const left = std.math.maxInt(u32);

    /// The id of the isolate the running task is under, or 0.
    fn isolateHere() u32 {
        const iso = task().isolate orelse return 0;
        return iso.id;
    }

    /// Mark what the `bytes` bytes at `from` lead to as left by a panic:
    /// each word that is a live allocation's address, and in turn what
    /// that allocation's words lead to.
    fn leaveFrom(self: *LeakChecker, from: usize, bytes: usize) void {
        const Span = struct { at: usize, len: usize };
        var work: std.ArrayList(Span) = .empty;
        defer work.deinit(table_allocator);
        work.append(table_allocator, .{ .at = from, .len = bytes }) catch oom();
        while (work.pop()) |span| {
            const word = @sizeOf(usize);
            var addr = std.mem.alignForward(usize, span.at, word);
            while (addr + word <= span.at + span.len) : (addr += word) {
                const p = @as(*const usize, @ptrFromInt(addr)).*;
                const size = self.live.get(p) orelse continue;
                const tag = self.tags.getOrPut(table_allocator, p) catch oom();
                if (tag.found_existing and tag.value_ptr.* == left) continue;
                tag.value_ptr.* = left;
                self.left_count += 1;
                self.left_bytes += size;
                work.append(table_allocator, .{ .at = p, .len = size }) catch oom();
            }
        }
    }

    /// At the end: what an allocation a panic left leads to now is left
    /// too, as what a handle the abandoned frames hold leads to, though
    /// it was put there after the panic (a subscriber added to a Signal
    /// such a handle keeps).
    fn leaveReached(self: *LeakChecker) void {
        var lefts: std.ArrayList(usize) = .empty;
        defer lefts.deinit(table_allocator);
        var it = self.tags.iterator();
        while (it.next()) |e| if (e.value_ptr.* == left) lefts.append(table_allocator, e.key_ptr.*) catch oom();
        for (lefts.items) |p| self.leaveFrom(p, self.live.get(p) orelse continue);
    }

    /// Whether isolate `id` is `ancestor` or inside it.
    fn within(self: *LeakChecker, id: u32, ancestor: u32) bool {
        var step = id;
        while (step != 0) : (step = self.outer.get(step) orelse 0) {
            if (step == ancestor) return true;
        }
        return false;
    }

    const table_allocator = std.heap.smp_allocator;

    fn backing() std.mem.Allocator {
        if (sanitize) return sanitizer.allocator();
        return if (leak_trace) trace_allocator.allocator() else std.heap.smp_allocator;
    }

    fn allocator(self: *LeakChecker) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn lock() void {
        if (preempt) sched.holdOff();
        if (concurrent) alloc_lock.lockUncancelable(io());
    }

    fn unlock() void {
        if (concurrent) alloc_lock.unlock(io());
        if (preempt) sched.holdOn();
    }

    fn alloc(ctx: *anyopaque, n: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *LeakChecker = @ptrCast(@alignCast(ctx));
        lock();
        defer unlock();
        const ptr = backing().rawAlloc(n, alignment, ret_addr) orelse return null;
        self.live.put(table_allocator, @intFromPtr(ptr), n) catch oom();
        self.bytes += n;
        if (fast_alloc.counts) {
            self.peak = @max(self.peak, self.bytes);
            self.allocs += 1;
        }
        const iso = isolateHere();
        if (iso != 0) self.tags.put(table_allocator, @intFromPtr(ptr), iso) catch oom();
        return ptr;
    }

    /// The recorded size of `memory`, which must be a live allocation.
    fn entry(self: *LeakChecker, memory: []u8) *usize {
        const size = self.live.getPtr(@intFromPtr(memory.ptr)) orelse
            badFree("rig: double free or free of memory that was never allocated");
        if (size.* != memory.len) badFree("rig: free with the wrong size");
        return size;
    }

    /// A free the table does not match panics, with the lock let go
    /// first: the panic's own steps take it (`isolatePanicked`), and an
    /// isolate that stops it lets the program go on.
    fn badFree(msg: []const u8) noreturn {
        @branchHint(.cold);
        unlock();
        @panic(msg);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *LeakChecker = @ptrCast(@alignCast(ctx));
        lock();
        defer unlock();
        const size = self.entry(memory);
        if (!backing().rawResize(memory, alignment, new_len, ret_addr)) return false;
        self.bytes = self.bytes - size.* + new_len;
        if (fast_alloc.counts) self.peak = @max(self.peak, self.bytes);
        if (self.tags.get(@intFromPtr(memory.ptr)) == left) self.left_bytes = self.left_bytes - size.* + new_len;
        size.* = new_len;
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *LeakChecker = @ptrCast(@alignCast(ctx));
        lock();
        defer unlock();
        _ = self.entry(memory);
        const ptr = backing().rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        _ = self.live.remove(@intFromPtr(memory.ptr));
        self.live.put(table_allocator, @intFromPtr(ptr), new_len) catch oom();
        self.bytes = self.bytes - memory.len + new_len;
        if (fast_alloc.counts) self.peak = @max(self.peak, self.bytes);
        if (self.tags.fetchRemove(@intFromPtr(memory.ptr))) |kv| {
            if (kv.value == left) self.left_bytes = self.left_bytes - memory.len + new_len;
            self.tags.put(table_allocator, @intFromPtr(ptr), kv.value) catch oom();
        }
        return ptr;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *LeakChecker = @ptrCast(@alignCast(ctx));
        lock();
        defer unlock();
        // Under RIG_LEAK_TRACE, let SafeAllocator report a bad free
        // with its stack traces first.
        if (leak_trace and !sanitize and !self.live.contains(@intFromPtr(memory.ptr))) backing().rawFree(memory, alignment, ret_addr);
        _ = self.entry(memory);
        _ = self.live.remove(@intFromPtr(memory.ptr));
        self.bytes -= memory.len;
        if (self.tags.fetchRemove(@intFromPtr(memory.ptr))) |kv| if (kv.value == left) {
            self.left_count -= 1;
            self.left_bytes -= memory.len;
        };
        backing().rawFree(memory, alignment, ret_addr);
    }
};

/// Page-per-block allocation that turns every use of freed memory into a
/// crash at the access, in the manner of Electric Fence:
///
/// - each block gets pages of its own, carved from spans of address
///   space reserved inaccessible (`PROT_NONE`), and ends where they end,
///   so the next page, which stays inaccessible, catches a read or write
///   past its end;
/// - a free maps fresh inaccessible pages over the block's, which gives
///   the memory back and leaves the addresses reserved;
/// - addresses are never reused: blocks are carved in order, and a span
///   is never released.
///
/// A fault inside a span prints what was touched and then falls through
/// to Zig's own handler for the stack trace (`onFault`). Each block costs
/// two system calls and at least two pages of address space, one of them
/// resident while the block lives, so it is for test runs, not programs.
///
/// Each live block is a mapping of its own, and Linux allows a process
/// only so many (`vm.max_map_count`). Past `max_live` live blocks, or when
/// a block cannot be mapped, the sanitizer degrades rather than fail:
/// it says so once, and hands further blocks to `smp_allocator`, poisoning
/// each when it is freed. The leak checker above still sees every block.
const Sanitizer = struct {
    /// The rest of the newest span, where the next block goes.
    next: usize = 0,
    end: usize = 0,
    spans: [max_spans]usize = undefined,
    span_count: usize = 0,
    /// Guarded blocks live now, and how many may be.
    live: usize = 0,
    max_live: usize = default_max_live,
    /// The note that blocks are no longer guarded has been printed.
    noted: bool = false,

    const supported = builtin.target.os.tag == .macos or builtin.target.os.tag == .linux;
    /// Address space reserved at a time: 64 GiB, which holds a million
    /// blocks at the largest page size (16 KiB, plus a guard page).
    const span_size: usize = 64 << 30;
    const max_spans = 64;
    const none: std.posix.PROT = .{};
    const read_write: std.posix.PROT = .{ .READ = true, .WRITE = true };
    /// Where nothing smaller is known: a million blocks, 16 GiB of pages
    /// at 16 KiB each.
    const default_max_live: usize = 1 << 20;
    /// Mappings left for everything else in the process (its code, its
    /// stack, the allocator's own).
    const map_headroom: usize = 4096;
    const fallback = std.heap.smp_allocator;
    const freed_byte: u8 = 0xdd;

    fn allocator(self: *Sanitizer) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// Set `max_live` when the program starts: `RIG_SANITIZE_BLOCKS` if
    /// set (which tests use to reach the limit), else on Linux half the
    /// mappings `vm.max_map_count` allows less some headroom, since a
    /// live block and the guard space after it may be two mappings.
    fn configure(self: *Sanitizer, environ: std.process.Environ) void {
        if (environ.getPosix("RIG_SANITIZE_BLOCKS")) |text| {
            if (std.fmt.parseInt(usize, text, 10)) |n| return self.setMaxLive(n) else |_| {}
        }
        if (builtin.target.os.tag != .linux) return;
        var buf: [32]u8 = undefined;
        const text = std.Io.Dir.cwd().readFile(io(), "/proc/sys/vm/max_map_count", &buf) catch return;
        const maps = std.fmt.parseInt(usize, std.mem.trim(u8, text, " \n"), 10) catch return;
        self.setMaxLive(if (maps > 2 * map_headroom) (maps - map_headroom) / 2 else maps / 4);
    }

    fn setMaxLive(self: *Sanitizer, n: usize) void {
        self.max_live = @min(n, default_max_live);
    }

    /// Hand blocks to `fallback` from now on, saying so once.
    fn degrade(self: *Sanitizer) void {
        self.max_live = self.live;
        if (self.noted) return;
        self.noted = true;
        const note = "rig: sanitizer: mapping limit reached; further allocations are not guarded\n";
        _ = std.posix.system.write(std.posix.STDERR_FILENO, note.ptr, note.len);
    }

    /// Map inaccessible pages at `addr` (a new span when null).
    fn mapNone(addr: ?usize, size: usize) ?usize {
        const hint: ?[*]align(std.heap.page_size_min) u8 = if (addr) |a| @ptrFromInt(a) else null;
        const got = std.posix.mmap(hint, size, none, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true, .FIXED = addr != null }, -1, 0) catch return null;
        return @intFromPtr(got.ptr);
    }

    fn alloc(ctx: *anyopaque, n: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Sanitizer = @ptrCast(@alignCast(ctx));
        if (self.live >= self.max_live) {
            self.degrade();
            return fallback.rawAlloc(n, alignment, ret_addr);
        }
        const page = std.heap.pageSize();
        const size = std.mem.alignForward(usize, @max(n, 1), page);
        const block_align = @max(alignment.toByteUnits(), page);
        var base = std.mem.alignForward(usize, self.next, block_align);
        // The block, then one guard page.
        if (self.next == 0 or base + size + page > self.end) {
            if (size + page + block_align > span_size) return null;
            if (self.span_count == max_spans) @panic("rig: sanitizer: address space exhausted");
            const span = mapNone(null, span_size) orelse return null;
            self.spans[self.span_count] = span;
            self.span_count += 1;
            self.end = span + span_size;
            base = std.mem.alignForward(usize, span, block_align);
        }
        if (std.posix.errno(std.posix.system.mprotect(@ptrFromInt(base), size, read_write)) != .SUCCESS) {
            self.degrade();
            return fallback.rawAlloc(n, alignment, ret_addr);
        }
        self.next = base + size + page;
        self.live += 1;
        return @ptrFromInt(alignment.backward(base + size - n));
    }

    /// Guarded blocks never grow or shrink in place: every size change
    /// moves the block, so the old addresses become inaccessible.
    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *Sanitizer = @ptrCast(@alignCast(ctx));
        if (!self.owns(@intFromPtr(memory.ptr))) return fallback.rawResize(memory, alignment, new_len, ret_addr);
        return new_len == memory.len;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *Sanitizer = @ptrCast(@alignCast(ctx));
        if (!self.owns(@intFromPtr(memory.ptr))) return fallback.rawRemap(memory, alignment, new_len, ret_addr);
        return null;
    }

    /// A guarded block's pages become inaccessible; if even that cannot
    /// be mapped, they are poisoned and left. An unguarded block is
    /// poisoned and freed.
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Sanitizer = @ptrCast(@alignCast(ctx));
        if (!self.owns(@intFromPtr(memory.ptr))) {
            @memset(memory, freed_byte);
            return fallback.rawFree(memory, alignment, ret_addr);
        }
        self.live -= 1;
        const page = std.heap.pageSize();
        const first = std.mem.alignBackward(usize, @intFromPtr(memory.ptr), page);
        const stop = std.mem.alignForward(usize, @intFromPtr(memory.ptr) + @max(memory.len, 1), page);
        if (mapNone(first, stop - first) != null) return;
        if (std.posix.errno(std.posix.system.mprotect(@ptrFromInt(first), stop - first, none)) == .SUCCESS) return;
        @memset(memory, freed_byte);
    }

    /// Whether `addr` lies in address space the sanitizer reserved.
    fn owns(self: *const Sanitizer, addr: usize) bool {
        for (self.spans[0..self.span_count]) |span| if (addr >= span and addr - span < span_size) return true;
        return false;
    }

    // The fault handler. It runs before Zig's, which it restores and
    // returns to: the access runs again and faults into Zig's handler,
    // which prints the stack trace. A signal another process sent, or
    // the program itself, ends the program by that signal instead
    // (`sentSignal`).

    var previous_var: [2]std.posix.Sigaction = undefined;
    const previous = split.cell(&previous_var, "runtime.sanitizer_previous");
    const signals = [2]std.posix.SIG{ .SEGV, .BUS };

    /// Called by `start` in a program built with `RIG_SANITIZE=1`.
    fn installHandler() void {
        const act: std.posix.Sigaction = .{
            .handler = .{ .sigaction = onFault },
            .mask = std.posix.sigemptyset(),
            .flags = std.posix.SA.SIGINFO | std.posix.SA.ONSTACK,
        };
        for (signals, previous) |sig, *old| std.posix.sigaction(sig, &act, old);
    }

    fn onFault(sig: std.posix.SIG, info: *const std.posix.siginfo_t, ctx: ?*anyopaque) callconv(.c) void {
        if (sentSignal(sig, info, ctx)) dieOf(sig);
        for (signals, previous) |s, *old| std.posix.sigaction(s, old, null);
        const addr = faultAddress(info);
        if (!sanitizer.owns(addr)) return;
        claimReport();
        flushInHandler();
        var buf: [256]u8 = undefined;
        // The live blocks are named only while no other thread changes
        // them: the handler cannot wait for the lock. Uncounted for
        // preemption: a fault's handler never runs on in a fiber.
        const locked = !concurrent or alloc_lock.tryLock();
        defer if (concurrent and locked) alloc_lock.unlock(io());
        const msg = if (!locked)
            std.mem.print(&buf, "error: rig: use of freed memory, or access past the end of a block, at address 0x{x}\n", .{addr})
        else if (sanitizer.blockBefore(addr)) |b|
            std.mem.print(&buf, "error: rig: access past the end of a {d}-byte block at 0x{x} (address 0x{x})\n", .{ b.len, b.start, addr })
        else
            std.mem.print(&buf, "error: rig: use of freed memory at address 0x{x}\n", .{addr});
        const text = msg catch return;
        _ = std.posix.system.write(std.posix.STDERR_FILENO, text.ptr, text.len);
    }

    /// The live block whose guard page holds `addr`, if any.
    fn blockBefore(_: *const Sanitizer, addr: usize) ?struct { start: usize, len: usize } {
        const page = std.heap.pageSize();
        var it = leak_checker.live.iterator();
        while (it.next()) |e| {
            const stop = e.key_ptr.* + e.value_ptr.*;
            const guard = std.mem.alignForward(usize, stop, page);
            if (addr >= stop and addr < guard + page) return .{ .start = e.key_ptr.*, .len = e.value_ptr.* };
        }
        return null;
    }
};

/// Live allocations and their total size (Debug builds; zero otherwise).
const Usage = struct { count: usize, bytes: usize };

fn usage() Usage {
    LeakChecker.lock();
    defer LeakChecker.unlock();
    return .{ .count = leak_checker.live.count() - leak_checker.left_count, .bytes = leak_checker.bytes - leak_checker.left_bytes };
}

/// `os.memory()`: the bytes of the program's live allocations, the most
/// they have come to, and how many allocations it has made. A debug
/// build counts each allocation's own length, under the leak checker's
/// lock; a release build, each block's size, as `alloc.zig` counts it.
/// Only a program that names `os.memory` counts (`fast_alloc.counts`).
pub fn memoryTotals() fast_alloc.Totals {
    if (!fast_alloc.counts) @compileError("os.memory in a program whose Config does not name memory");
    if (!leak_checked) return fast_alloc.totals();
    LeakChecker.lock();
    defer LeakChecker.unlock();
    return .{
        .live = @intCast(leak_checker.bytes - leak_checker.left_bytes),
        .peak = @intCast(leak_checker.peak),
        .allocs = @intCast(leak_checker.allocs),
    };
}

/// The isolates begun so far, for each one's id.
var isolates_begun_var: std.atomic.Value(u32) = .init(0);
const isolates_begun = split.cell(&isolates_begun_var, "runtime.isolates_begun");

/// A `task.isolate` begins inside `outer`: its id, which the leak
/// checker tags what is allocated under it with.
pub fn isolateBegins(outer: ?*tasks.Isolate) u32 {
    const id = isolates_begun.fetchAdd(1, .monotonic) + 1;
    if (leak_checked) {
        LeakChecker.lock();
        defer LeakChecker.unlock();
        leak_checker.outer.put(LeakChecker.table_allocator, id, if (outer) |o| o.id else 0) catch oom();
    }
    return id;
}

/// A panic stopped isolate `id`: what is allocated under it, or under an
/// isolate inside it, and still live, is left by the panic, counted
/// apart from leaks (`finish`).
pub fn isolatePanicked(id: u32) void {
    if (!leak_checked) return;
    LeakChecker.lock();
    defer LeakChecker.unlock();
    var it = leak_checker.tags.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.* == LeakChecker.left or !leak_checker.within(e.value_ptr.*, id)) continue;
        e.value_ptr.* = LeakChecker.left;
        leak_checker.left_count += 1;
        leak_checker.left_bytes += leak_checker.live.get(e.key_ptr.*).?;
    }
}

/// A dead actor's value is abandoned (`tasks.Actor.kill`): in a build
/// that checks leaks, what it owns, which a pointer in it or in what it
/// owns leads to, is left by a panic, counted apart from leaks. An
/// actor's value holds no view, so each pointer it owns leads to the
/// start of an allocation.
pub fn abandonValue(comptime T: type, value: *const T) void {
    if (!leak_checked) return;
    LeakChecker.lock();
    defer LeakChecker.unlock();
    leak_checker.leaveFrom(@intFromPtr(value), @sizeOf(T));
}

/// A panic leaves the running task's frames where they stand: in a build
/// that checks leaks, what they own, as a handle to a value made outside
/// them, is left by the panic too, not leaked. Each word from the running
/// frame to the top of the stack that is a live allocation's address,
/// and what that leads to, is marked so (`LeakChecker.leaveFrom`).
pub fn leaveFrames() void {
    if (!leak_checked or !scheduled) return;
    const g = task().stack_guard;
    if (g.hi == 0) return;
    const from = @frameAddress();
    const top = g.hi + g.len() - unwind_headroom;
    if (from < g.hi or from >= top) return;
    LeakChecker.lock();
    defer LeakChecker.unlock();
    leak_checker.leaveFrom(from, top - from);
}

/// Report the allocations live now beyond `before`; true when there are any.
fn reportLeaks(before: Usage) bool {
    if (!leak_checked) return false;
    const now = usage();
    if (now.count <= before.count) return false;
    leakReport(now.count - before.count, now.bytes -| before.bytes);
    return true;
}

/// The leak checker's report of `n` allocations of `bytes` bytes.
noinline fn leakReport(n: usize, bytes: usize) void {
    @branchHint(.cold);
    std.debug.print("error: rig: memory leak detected: {d} allocation{s} ({d} bytes) never freed\n", .{ n, if (n == 1) "" else "s", bytes });
    if (!leak_trace) std.debug.print("note: build with RIG_LEAK_TRACE=1 set (`RIG_LEAK_TRACE=1 rig {s} ...`) to see where each was allocated\n", .{if (running_tests.*) "test" else "run"});
}

// The stack. Rig's code runs on a stack the runtime maps itself, over a
// guard of inaccessible address space, so a program that runs out of
// stack by a frame no larger than the guard faults in the guard before it
// writes anywhere else (docs/internals/INTERNALS.md, "The program's stack").

/// The stack every task is promised, and `main` and the tests: 64 MiB,
/// four times the 16 MiB Zig gives the main thread, for deep recursion; a
/// frame keeps at most 13 MiB of values (`checkFrames` in the compiler).
/// `main`'s is mapped as a task's is, with `task_stack_extra` more.
const stack_size: usize = 64 << 20;

/// The inaccessible address space below the stack, the largest that can
/// be reserved first: a frame no larger than it that overflows the stack
/// makes its first access past it here. The compiler holds a frame's
/// reach to half the last (`max_frame_reach`), a measured bound.
const guard_sizes = [_]usize{ 64 << 30, 1 << 30 };

/// Whether `onOwnStack` switches to a stack of its own: on macOS and
/// Linux, on aarch64 and x86_64. Elsewhere code runs on the thread's
/// own stack.
const own_stack = (builtin.target.os.tag == .macos or builtin.target.os.tag == .linux) and
    (builtin.target.cpu.arch == .aarch64 or builtin.target.cpu.arch == .x86_64);

/// Bytes left unused at the stack's top, above the first frame, for a
/// stack trace's walk to read. On macOS, Zig's reader of a frame's
/// compact unwind entry (the FRAME case of `unwindFrameInner` in
/// `std/debug/SelfInfo/MachO.zig`, to recheck at each Zig upgrade)
/// reads the saved pairs of x19..x28 upward from 8 below the frame
/// pointer, though they lie below it: up to 56 bytes above the stack
/// pointer the frame started from. Without this room the walk would
/// read past the top of the first frame on this stack, into the page
/// above, which faults while a panic prints its trace.
pub const unwind_headroom: usize = 256;

comptime {
    // Room for five pairs read from 8 below a frame pointer that is 16
    // below where the frame started, and the stack pointer kept aligned.
    std.debug.assert(unwind_headroom >= 64 and unwind_headroom % 16 == 0);
}

/// The guard below a stack, once it is mapped: an access in it is a
/// stack overflow. Each task has its own (`TaskState`), so the sizes of
/// the guard and of the stack above it are kept narrow, in units of 4 KiB,
/// of which every page is made.
pub const StackGuard = struct {
    /// Where the guard ends and the stack begins; 0 for none.
    hi: usize = 0,
    guard: u32 = 0,
    room: u32 = 0,

    const unit = 4096;

    /// The guard of `size` bytes at `base`, with `room` bytes of stack above.
    pub inline fn at(base: usize, size: usize, room: usize) StackGuard {
        return .{ .hi = base + size, .guard = @intCast(@divExact(size, unit)), .room = @intCast(@divExact(room, unit)) };
    }

    pub inline fn lo(g: StackGuard) usize {
        return g.hi - @as(usize, g.guard) * unit;
    }

    /// The bytes of stack above the guard.
    pub inline fn len(g: StackGuard) usize {
        return @as(usize, g.room) * unit;
    }
};

/// Map a stack, read-write, above its guard and below one inaccessible
/// page, so a read past its top faults whatever else is mapped, and make
/// it the running task's (`TaskState.stack_guard`). `guards` are the
/// guard sizes to try, largest first. The stack's top, or null when not
/// even the smallest guard can be reserved.
fn mapStack(guards: []const usize) ?usize {
    for (guards) |size| {
        const got = std.posix.mmap(null, size + task_stack_size + std.heap.pageSize(), .{}, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch continue;
        const base = @intFromPtr(got.ptr);
        if (std.posix.errno(std.posix.system.mprotect(@ptrFromInt(base + size), task_stack_size, .{ .READ = true, .WRITE = true })) != .SUCCESS) {
            std.posix.munmap(got);
            continue;
        }
        task().stack_guard = .at(base, size, task_stack_size);
        return base + size + task_stack_size;
    }
    return null;
}

/// `f(args...)` on the stack the runtime maps: called by the emitted
/// `main` with the program's `main`, and by `runTests`. A program whose
/// stack and guard cannot be mapped stops before it runs.
pub fn onOwnStack(comptime f: anytype, args: anytype) @typeInfo(@TypeOf(f)).@"fn".return_type.? {
    // Before the scheduler opens its pollers, which would otherwise take
    // a closed stdout's number.
    holdStandardDescriptors();
    if (!own_stack) return @call(.auto, f, args);
    const top = mapStack(&guard_sizes) orelse {
        std.debug.print("rig: cannot reserve the program's stack and the guard below it\n", .{});
        std.process.exit(1);
    };
    // A fault runs its handler on the thread's alternate signal stack,
    // set here (`AltStack`); a child process forked on macOS has none
    // until it is set again.
    if (builtin.link_libc) _ = std.c.pthread_atfork(null, null, attachSignalStack);
    _ = AltStack.attachOrStop();
    installOverflowHandler();
    const Call = struct {
        args: @TypeOf(args),
        result: @typeInfo(@TypeOf(f)).@"fn".return_type.? = undefined,

        fn run(p: *anyopaque) callconv(.c) void {
            const call: *@This() = @ptrCast(@alignCast(p));
            // This frame holds Zig's trace of a failure leaving `main`,
            // whose sites Zig drops once it is stored in memory: they
            // are kept from a `const` first.
            if (comptime traced) {
                const result = callCode(@TypeOf(call.result), f, call.args);
                keepMainTrace(result);
                call.result = result;
            } else call.result = callCode(@TypeOf(call.result), f, call.args);
        }
    };
    var call: Call = .{ .args = args };
    // On the scheduler, `f` runs as the first fiber, on this stack.
    if (scheduled) {
        sched.runMain(&call, &Call.run, top - unwind_headroom, task().stack_guard);
    } else switchStack(&call, &Call.run, top - unwind_headroom);
    return call.result;
}

/// A task's stack and its guard, as `sched.zig` maps a fiber's. A task's
/// stack, as `main`'s (`mapStack`), is the 64 MiB every task is promised,
/// and `task_stack_extra` more, address space no task touches until it
/// runs that deep: a task, or `main`, that has used no more than the
/// extra still has a whole task's stack left, so an actor's method, or a
/// task it waits for, may run inline there (`tasks.roomInline`,
/// `sched.roomFor`). Its guard is at
/// least twice the largest frame the program's code may take, which
/// `bin/rig` measures and writes into the root (`Config.task_guard`,
/// `sema.taskGuard`): 16 MiB for most programs, so a million tasks fit
/// in the address space, and up to `main`'s smaller guard for a program
/// with frames as large as the compiler accepts. A program built without
/// it takes that guard.
pub const task_stack_size = stack_size + task_stack_extra;
pub const task_stack_extra: usize = 1 << 20;

/// The stack every task is promised, 64 MiB. A method run inline needs
/// this much room left on its caller's stack unless the compiler proves
/// it needs less (`tasks.roomInline`).
pub const task_stack_promise = stack_size;
pub const task_guard: usize = config.task_guard orelse guard_sizes[guard_sizes.len - 1];

/// How far apart dense stacks lie (`sched.takeDense`), guard included, as
/// `bin/rig` chose for the target (`sema.denseStride`). A page table covers
/// 32 MiB on arm64 and 2 MiB on x86-64, so stacks this close share them.
pub const dense_stride: usize = config.dense_stride;

/// The guard below a dense stack, in bytes, which `bin/rig` writes into
/// the executable after the link from the largest frame the executable
/// reserves (`frames.largestReach`): the frames of the code it holds, Zig's
/// inlining included, exist only then. It finds the word by `magic`. Zero,
/// as it is built, means no dense stacks: every task keeps a large one.
const DenseWord = extern struct { magic: [16]u8, guard: u64 };
var dense_word: DenseWord = .{ .magic = "rig-dense-guard!".*, .guard = 0 };

/// The guard `bin/rig` wrote, or 0 for none. Read once, as the scheduler
/// starts; an odd value, from any other tool's hands, reads as none.
pub fn denseGuard() usize {
    const g: usize = @intCast(@as(*volatile u64, &dense_word.guard).*);
    if (g < std.heap.pageSize() or !std.math.isPowerOfTwo(g) or g > dense_stride / 4) return 0;
    return g;
}

/// A forked child's alternate signal stack. Unchecked: a child runs
/// only until it calls `exec`, and runs no task in between.
fn attachSignalStack() callconv(.c) void {
    _ = AltStack.attach();
}

/// Zig's options for a program's root (`pub const std_options =
/// rig.std_options`): no alternate signal stack of Zig's, a 256 KiB
/// thread-local array that each thread would hold resident, since the
/// runtime maps its own (`AltStack`).
pub const std_options: std.Options = if (own_stack) .{ .signal_stack_size = null } else .{};

/// A thread's alternate signal stack, on which a fault's handler runs
/// (`installOverflowHandler`): a mapping of its own, whose pages cost
/// nothing until a signal runs on them. `main`'s thread holds one for
/// the program's life (`onOwnStack`), and each thread the scheduler
/// starts one for its own (`sched.zig`).
pub const AltStack = struct {
    mem: ?[]align(std.heap.page_size_min) u8,

    const size = 256 << 10;

    /// Test only: `attach` fails, as when the system has no room.
    pub var fails_for_test = false;

    /// Map an alternate signal stack and set it as this thread's: none
    /// when the system has no room for one, and the thread's handlers
    /// run on its own stack.
    pub fn attach() AltStack {
        if (builtin.is_test and fails_for_test) return .{ .mem = null };
        const got = std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .NORESERVE = true }, -1, 0) catch return .{ .mem = null };
        std.posix.sigaltstack(&.{ .sp = got.ptr, .flags = 0, .size = size }, null) catch {
            std.posix.munmap(got);
            return .{ .mem = null };
        };
        return .{ .mem = got };
    }

    /// `attach`, for a thread that runs the program's tasks or its
    /// blocking calls: without an alternate stack, a signal's frame goes
    /// on a task's stack and a stack overflow cannot be reported, so the
    /// program stops before the thread runs anything.
    pub fn attachOrStop() AltStack {
        const s = attach();
        if (s.mem == null) {
            std.debug.print("rig: cannot set a thread's alternate signal stack\n", .{});
            std.process.exit(1);
        }
        return s;
    }

    /// Unset this thread's alternate signal stack, as it ends, and unmap it.
    pub fn detach(s: AltStack) void {
        const mem = s.mem orelse return;
        std.posix.sigaltstack(&.{ .sp = mem.ptr, .flags = std.posix.system.SS.DISABLE, .size = 0 }, null) catch return;
        std.posix.munmap(mem);
    }
};

/// Call `run(arg)` with the stack pointer at `top`, and return with it
/// where it was. The frame record it pushes links the new stack's frames
/// to the caller's, for stack traces. Zig calls no naked function
/// directly, and its body follows the C calling convention, so it is
/// called through a pointer (`switchStack`).
fn switchStackNaked() callconv(.naked) void {
    // The unwind rules, where the build keeps any: the caller's frame
    // pointer and return address are saved below the old stack pointer.
    // Zig's own x86_64 assembler takes none of these but the one its
    // `_start` uses, which ends a stack trace here.
    const cfi = builtin.unwind_tables != .none or !builtin.strip_debug_info;
    const self_hosted = builtin.zig_backend == .stage2_x86_64;
    switch (builtin.target.cpu.arch) {
        .aarch64 => asm volatile (if (cfi)
                \\ stp x29, x30, [sp, #-32]!
                \\ .cfi_def_cfa_offset 32
                \\ .cfi_offset w30, -24
                \\ .cfi_offset w29, -32
                \\ str x19, [sp, #16]
                \\ .cfi_offset w19, -16
                \\ mov x29, sp
                \\ .cfi_def_cfa w29, 32
                \\ mov x19, sp
                \\ mov sp, x2
                \\ blr x1
                \\ mov sp, x19
                \\ ldr x19, [sp, #16]
                \\ ldp x29, x30, [sp], #32
                \\ ret
            else
                \\ stp x29, x30, [sp, #-32]!
                \\ str x19, [sp, #16]
                \\ mov x29, sp
                \\ mov x19, sp
                \\ mov sp, x2
                \\ blr x1
                \\ mov sp, x19
                \\ ldr x19, [sp, #16]
                \\ ldp x29, x30, [sp], #32
                \\ ret
        ),
        .x86_64 => asm volatile (if (cfi and self_hosted)
                \\ .cfi_undefined %%rip
                \\ push %%rbp
                \\ mov %%rsp, %%rbp
                \\ push %%rbx
                \\ mov %%rsp, %%rbx
                \\ mov %%rdx, %%rsp
                \\ call *%%rsi
                \\ mov %%rbx, %%rsp
                \\ pop %%rbx
                \\ pop %%rbp
                \\ ret
            else if (cfi)
                \\ push %%rbp
                \\ .cfi_def_cfa_offset 16
                \\ .cfi_offset %%rbp, -16
                \\ mov %%rsp, %%rbp
                \\ .cfi_def_cfa_register %%rbp
                \\ push %%rbx
                \\ .cfi_offset %%rbx, -24
                \\ mov %%rsp, %%rbx
                \\ mov %%rdx, %%rsp
                \\ call *%%rsi
                \\ mov %%rbx, %%rsp
                \\ pop %%rbx
                \\ pop %%rbp
                \\ ret
            else
                \\ push %%rbp
                \\ mov %%rsp, %%rbp
                \\ push %%rbx
                \\ mov %%rsp, %%rbx
                \\ mov %%rdx, %%rsp
                \\ call *%%rsi
                \\ mov %%rbx, %%rsp
                \\ pop %%rbx
                \\ pop %%rbp
                \\ ret
        ),
        else => unreachable,
    }
}

const SwitchStack = *const fn (arg: *anyopaque, run: *const fn (*anyopaque) callconv(.c) void, top: usize) callconv(.c) void;

/// `switchStackNaked` as a function to call. The empty `asm` hides which
/// function the pointer names, so no optimizer inlines the naked body,
/// which takes its arguments in registers only a call sets.
pub fn switchStack(arg: *anyopaque, run: *const fn (*anyopaque) callconv(.c) void, top: usize) void {
    var f: SwitchStack = @ptrCast(&switchStackNaked);
    asm volatile (""
        : [f] "+r" (f),
    );
    f(arg, run, top);
}

// The overflow handler. For a fault in the guard it writes the message.
// An optimized build then aborts, as a runtime panic does. A debug build
// hands the fault to the handler it replaced (Zig's, which prints the
// stack trace and aborts), keeping itself installed: a fault taken while
// that handler walks the stack (a probe function's unwind rules read the
// stack pointer it has already moved into the guard) comes back here and
// aborts, rather than reaching the default action and ending the program
// by SIGSEGV. A fault elsewhere restores the replaced handlers, as the
// sanitizer's does, and returns, so the access faults again into them.
// A SIGSEGV or SIGBUS that was sent, not raised by the faulting
// instruction, has no access to run again: it ends the program by that
// signal (`sentSignal`). The handler runs on the thread's alternate
// signal stack and never leaves it (`flushInHandler`).

var overflow_previous_var: [2]std.posix.Sigaction = undefined;
const overflow_previous = split.cell(&overflow_previous_var, "runtime.overflow_previous");
/// The thread that reports a stack overflow (`threadId`); 0 for none.
var overflow_reporter_var: std.atomic.Value(usize) = .init(0);
const overflow_reporter = split.cell(&overflow_reporter_var, "runtime.overflow_reporter");

fn installOverflowHandler() void {
    const act: std.posix.Sigaction = .{
        .handler = .{ .sigaction = onOverflow },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.SIGINFO | std.posix.SA.ONSTACK | std.posix.SA.NODEFER,
    };
    for (Sanitizer.signals, overflow_previous) |sig, *old| std.posix.sigaction(sig, &act, old);
}

fn onOverflow(sig: std.posix.SIG, info: *const std.posix.siginfo_t, ctx: ?*anyopaque) callconv(.c) void {
    if (sentSignal(sig, info, ctx)) dieOf(sig);
    // Once an overflow is reported, a fault on the thread that reports it
    // came from the report (the trace's walk): it ends the program. One on
    // another thread waits for the report to.
    if (comptime panic_traced) if (panics.here()) {
        const msg = "  (no trace: reading the program's debug information failed)\n";
        _ = std.posix.system.write(std.posix.STDERR_FILENO, msg.ptr, msg.len);
        std.process.abort();
    };
    const self = threadId();
    const reporter = overflow_reporter.load(.seq_cst);
    if (reporter != 0) if (reporter == self) std.process.abort() else awaitReport();
    const addr = faultAddress(info);
    // The fault is the faulting thread's, which runs this handler, so the
    // guard to check is the task's it runs.
    const guard = task().stack_guard;
    if (addr < guard.lo() or addr >= guard.hi) {
        for (Sanitizer.signals, overflow_previous) |s, *old| std.posix.sigaction(s, old, null);
        return;
    }
    claimReport();
    overflow_reporter.store(self, .seq_cst);
    flushInHandler();
    const msg = "error: rig: stack overflow\n";
    _ = std.posix.system.write(std.posix.STDERR_FILENO, msg.ptr, msg.len);
    // Only a debug build calls Zig's handler, for its trace. An optimized
    // build aborts with the message alone: Zig's handler there walks the
    // trace by a frame-pointer unwinder, which can fault again at the top
    // of the program's stack.
    if (builtin.mode != .debug or !std.options.enable_segfault_handler) std.process.abort();
    for (Sanitizer.signals, overflow_previous) |s, *old| {
        if (s != sig) continue;
        const prev = old.handler.sigaction;
        if (old.flags & std.posix.SA.SIGINFO != 0 and @intFromPtr(prev) > 1) prev.?(sig, info, ctx);
    }
    std.process.abort();
}

/// Take, in a fault's handler, the one report that ends the program, as a
/// panic does (`beginPanic`): a panic, or another fault, on another thread
/// then waits for it. When another thread has it, wait for that report.
fn claimReport() void {
    if (!concurrent or panicking_here().*) return;
    // Never let go, since the program ends: uncounted for preemption.
    if (panic_stage.cmpxchgStrong(0, 1, .seq_cst, .seq_cst) != null) awaitReport();
    panicking_here().* = true;
}

/// Wait, in a fault's handler, for another thread's report to end the
/// program. Ten seconds at most, since this thread may hold a lock the
/// report takes: it then goes on to its own report, which writes what
/// `print` has buffered first, and so waits as long as stdout stays full.
/// Every signal is blocked, so none starts the ten seconds again.
fn awaitReport() void {
    var old = std.posix.sigemptyset();
    std.posix.sigprocmask(std.posix.SIG.BLOCK, &std.posix.sigfillset(), &old);
    defer std.posix.sigprocmask(std.posix.SIG.SETMASK, &old, null);
    var none: [0]std.posix.pollfd = .{};
    _ = std.posix.poll(&none, 10_000) catch {};
}

// The handler of a SIGILL or SIGFPE, in a build whose root has Zig's
// handler of a fault (every Rig build), which reports either as
// an illegal instruction or an arithmetic exception, with a trace, and
// aborts. It runs in front of Zig's: a signal that was sent ends the
// program by that signal (`sentSignal`), as the default action would;
// a real one puts Zig's handler back and returns, so the
// instruction runs again and faults into it.

var trap_previous_var: [2]std.posix.Sigaction = undefined;
const trap_previous = split.cell(&trap_previous_var, "runtime.trap_previous");
const trap_signals = [2]std.posix.SIG{ .ILL, .FPE };

/// Called by `start`.
fn installTrapHandler() void {
    const act: std.posix.Sigaction = .{
        .handler = .{ .sigaction = onTrap },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.SIGINFO | std.posix.SA.ONSTACK,
    };
    for (trap_signals, trap_previous) |sig, *old| std.posix.sigaction(sig, &act, old);
}

fn onTrap(sig: std.posix.SIG, info: *const std.posix.siginfo_t, ctx: ?*anyopaque) callconv(.c) void {
    if (sentSignal(sig, info, ctx)) dieOf(sig);
    for (trap_signals, trap_previous) |s, *old| std.posix.sigaction(s, old, null);
}

/// Whether `start` installs `onTrap`: on the systems whose sent signals
/// `sentSignal` can tell, in a build with Zig's handler of a fault.
const traps_sent = (builtin.target.os.tag == .linux or builtin.target.os.tag == .macos) and
    std.options.enable_segfault_handler;

/// The address whose access raised the fault `info` describes.
fn faultAddress(info: *const std.posix.siginfo_t) usize {
    return switch (builtin.target.os.tag) {
        .linux => @intFromPtr(info.fields.sigfault.addr),
        else => @intFromPtr(info.addr),
    };
}

/// Whether the SIGSEGV, SIGBUS, SIGILL, or SIGFPE `sig` that `info`
/// describes was sent (`kill`, `raise`, `sigqueue`), by another process
/// or the program itself, rather than raised by the instruction the
/// thread was running. Every handler of a fault asks it first: a sent
/// signal has no instruction to fault again, so returning from the
/// handler would lose it.
fn sentSignal(sig: std.posix.SIG, info: *const std.posix.siginfo_t, ctx: ?*anyopaque) bool {
    return switch (builtin.target.os.tag) {
        // Exact: SI_USER (0), SI_QUEUE (-1), SI_TKILL (-6) and the rest
        // are 0 or less; a fault's SEGV_*, BUS_*, ILL_*, or FPE_* code,
        // or SI_KERNEL (an x86-64 general-protection fault), is above 0.
        // The address of a sent signal is the sender's ids, which can
        // lie in a guard.
        .linux => info.code <= 0,
        .macos => !darwinFault(sig, ctx),
        else => false,
    };
}

/// Whether the thread whose signal context is `ctx` took a fault, on
/// macOS, where the kernel fills a sent signal's `si_code` from the
/// thread's last exception. On arm64 that exception's syndrome (ESR)
/// says a system call when the signal arrived as the thread left the
/// kernel, an abort or an alignment fault when it faulted. The last
/// exception may be a page fault the kernel resolved before a sent
/// signal arrived, so an abort counts only if its address (FAR) still
/// cannot be accessed as the abort tried to: read, write when ESR's bit
/// 6 says it wrote, run at the instruction the thread stopped at. The
/// kernel can leave 0 there, so an abort at 0 counts only if it is a
/// real access of the first page (`throughNull`). A SIGILL is a fault
/// when the syndrome says an undefined instruction or an illegal
/// execution state, and a SIGFPE when it says a trapped floating-point
/// exception. On x86-64 every signal counts as a fault.
fn darwinFault(sig: std.posix.SIG, ctx: ?*anyopaque) bool {
    if (builtin.target.cpu.arch != .aarch64) return true;
    const uc: *const DarwinContext = @ptrCast(@alignCast(ctx orelse return true));
    const m = uc.mcontext;
    const class = m.esr >> 26;
    switch (sig) {
        .ILL => return class == 0x00 or class == 0x0e,
        .FPE => return class == 0x28 or class == 0x2c,
        else => {},
    }
    return switch (class) {
        // A misaligned program counter or stack pointer.
        0x22, 0x26 => true,
        0x20 => m.pc == m.far and !darwinAccessible(m.far, Protection.run),
        0x24 => m.esr & 0x3f == 0x21 or // an alignment fault
            (!darwinAccessible(m.far, if (m.esr & (1 << 6) != 0) Protection.write else Protection.read) and (m.far != 0 or throughNull(m))),
        else => false,
    };
}

/// Whether the instruction at the program counter of `m` loads or
/// stores through a base register (bits 9 to 5) that holds an address
/// in the first page.
fn throughNull(m: *const DarwinContext.Machine) bool {
    if (!darwinAccessible(m.pc, Protection.read)) return false;
    const insn = @as(*const u32, @ptrFromInt(m.pc)).*;
    if (insn & 0x0a000000 != 0x08000000) return false;
    return m.regs[(insn >> 5) & 31] < std.heap.pageSize();
}

/// The start of a signal's context on arm64 macOS (`ucontext_t`, its
/// exception state and its registers, from <sys/_types/_ucontext.h>
/// and <mach/arm/_structs.h>), which Zig's library keeps private.
const DarwinContext = extern struct {
    onstack: c_int,
    sigmask: u32,
    stack: extern struct { sp: ?*anyopaque, size: usize, flags: c_int },
    link: ?*anyopaque,
    mcsize: usize,
    mcontext: *const Machine,

    const Machine = extern struct {
        far: u64,
        esr: u32,
        exception: u32,
        /// x0 to x28, the frame pointer, the link register, and the
        /// stack pointer: indexed by a register number, 31 the stack.
        regs: [32]u64,
        pc: u64,
    };

    comptime {
        std.debug.assert(@offsetOf(DarwinContext, "mcontext") == 48);
        std.debug.assert(@offsetOf(Machine, "pc") == 272);
    }
};

/// `vm_prot_t`'s protections.
const Protection = struct {
    const read: u32 = 1;
    const write: u32 = 2;
    const run: u32 = 4;
};

/// Whether the page at `addr` is mapped with every protection in
/// `need` (`Protection`).
fn darwinAccessible(addr: u64, need: u32) bool {
    var base: u64 = addr;
    var size: u64 = 0;
    // `vm_region_basic_info_64`, whose first word is its protection.
    var info: [16]c_int = undefined;
    var count: std.c.mach_msg_type_number_t = info.len;
    var object: std.c.mach_port_t = 0;
    const flavor = std.c.VM.REGION.BASIC_INFO_64;
    if (std.c.mach_vm_region(std.c.mach_task_self(), &base, &size, flavor, &info[0], &count, &object) != 0) return false;
    // The region found is the first at or above `addr`.
    if (base > addr) return false;
    return @as(u32, @bitCast(info[0])) & need == need;
}

/// End the program by `sig`, as its default action does: no message, no
/// trace, and no flush, as a C program a SIGSEGV, SIGBUS, SIGILL, or
/// SIGFPE ends. The
/// handler runs with `sig` blocked unless it was installed with
/// `SA.NODEFER`, so it is unblocked for the default action to take it.
fn dieOf(sig: std.posix.SIG) noreturn {
    defaultFor(sig);
    var set = std.posix.sigemptyset();
    std.posix.sigaddset(&set, sig);
    std.posix.sigprocmask(std.posix.SIG.UNBLOCK, &set, null);
    endBy(sig);
}

/// Whether `start` reads the clock: only in a program that names
/// `time.since_start` (`Config.since_start`, and in the runtime's tests),
/// so no other program pays for the reading.
const reads_start = builtin.is_test or config.since_start;

/// Whether the program writes a profile as it ends: only one `rig build
/// --pgo` builds (src/pgo.zig, `Config.pgo`). Both of
/// its links define `__rig_pgo_dump`: its instrumented build the writer
/// of LLVM's counts, its optimized build a function that does nothing.
/// No other program has the call.
const pgo = config.pgo;

/// Write the profile of LLVM's counters, in a `--pgo` program's
/// instrumented build, at each way the process ends but a panic: the
/// end of `main` (`finish`), `os.exit` (`endProcess`), and a closed
/// stdout (`stdoutFailed`). The writer writes once.
fn writeProfile() void {
    @extern(*const fn () callconv(.c) void, .{ .name = "__rig_pgo_dump" })();
}

/// The monotonic clock's reading as `start` ran (`sinceStartNs`).
var started_ns_var: i96 = 0;
const started_ns = split.cell(&started_ns_var, "runtime.started_ns");

/// `time.since_start()`: nanoseconds on the monotonic clock since the
/// program started, within a reading's range (`tasks.readingNs`).
pub fn sinceStartNs() i64 {
    if (!reads_start) @compileError("time.since_start in a program whose Config does not name since_start");
    return tasks.readingNs(sched.nowNs() - started_ns.*);
}

/// What the process started with, which Zig hands only to `main`:
/// the arguments and environment, for the standard library.
var process_var: ?std.process.Init.Minimal = null;
pub const process = split.cell(&process_var, "runtime.process");
var process_args_var: []const []const u8 = &.{};
const process_args = split.cell(&process_args_var, "runtime.process_args");

/// Called first in the program's `main` and in `rig test`'s: store what the process started with. The arguments are
/// gathered into `Static`s once, freed by `finish`.
pub fn start(init: std.process.Init.Minimal) void {
    process.* = init;
    holdStandardDescriptors();
    // A write to a closed pipe (`prog | head`) or socket fails with
    // BrokenPipe, instead of killing the program by SIGPIPE: a socket's
    // write gets an error, and `stdoutFailed` ends the program as
    // `broken_pipe_dies` says. A handler that does nothing, unlike
    // ignoring the signal, is reset in a process this one starts. What
    // it replaces says whether the program started with SIGPIPE
    // ignored, for `os.on_broken_pipe(.inherit)`.
    if (std.posix.Sigaction != void and @hasField(std.posix.SIG, "PIPE")) {
        const act: std.posix.Sigaction = .{
            .handler = .{ .handler = onBrokenPipe },
            .mask = std.posix.sigemptyset(),
            .flags = std.posix.SA.ONSTACK,
        };
        var old: std.posix.Sigaction = undefined;
        std.posix.sigaction(.PIPE, &act, &old);
        broken_pipe_ignored.* = old.handler.handler == std.posix.SIG.IGN;
    }
    if (traps_sent) installTrapHandler();
    if (cancels_on_interrupt) cancelOnInterrupt();
    if (makes_tasks) startBackend(threaded, .{ .argv0 = .init(init.args), .environ = init.environ });
    // `RIG_SEED=n`, as `rig test` sets it: run deterministically, with a
    // virtual clock and seed `n` (`sched.deterministic`).
    if (init.environ.getPosix("RIG_SEED")) |v| {
        const n = std.fmt.parseInt(u64, v, 10) catch {
            std.debug.print("rig: RIG_SEED must be a whole number; got `{s}`\n", .{v});
            std.process.exit(2);
        };
        sched.seed(n);
    }
    // The clock's reading as the program starts, on the virtual clock in
    // a deterministic run (`time.since_start`).
    if (reads_start) started_ns.* = sched.nowNs();
    // RIG_NO_CRASH_REPORT=1, set by a test harness for a program that
    // panics on purpose: Linux passes its death to no crash handler
    // (apport). It still dies by its signal, its report on stderr
    // unchanged. On macOS the process that starts it answers its crash
    // (`rig run`, `rig test`): clearing its
    // own handler here would stop only the user's report, and undo theirs.
    if (comptime panic_traced) if (init.environ.getPosix("RIG_ZIG_TRACE")) |v| {
        panics.zig_trace = std.mem.eql(u8, v, "1");
    };
    if (builtin.os.tag == .linux) {
        if (init.environ.getPosix("RIG_NO_CRASH_REPORT")) |v| {
            if (std.mem.eql(u8, v, "1")) noCrashReport();
        }
    }
    // Only a program `rig run` or `rig test` builds names
    // `Config.run_started`, the environment variable that names a file to
    // create as it starts: their evidence that the exit status is the
    // program's. A program `rig build` makes has no such hook.
    if (config.run_started) |name| {
        if (init.environ.getPosix(name)) |path| {
            if (std.Io.Dir.cwd().createFile(io(), path, .{})) |file| file.close(io()) else |_| {}
        }
    }
    if (map_trace) map_tracer.open(init.environ);
    if (sanitize) {
        sanitizer.configure(init.environ);
        Sanitizer.installHandler();
    }
    // Last, with the environment read and every handler in place: the
    // workers start beside `main` (`start_early`).
    if (start_early) sched.startAhead();
    if (@TypeOf(init.args.vector) != []const [*:0]const u8) return;
    const list = defaultAllocator().alloc([]const u8, init.args.vector.len) catch oom();
    for (list, init.args.vector) |*arg, c| arg.* = std.mem.sliceTo(c, 0);
    process_args.* = list;
}

fn onBrokenPipe(_: std.posix.SIG) callconv(.c) void {}

/// Put `/dev/null` on each of descriptors 0, 1, and 2 the program started
/// without, so that no descriptor it opens (a socket, a poller, a file)
/// takes stdin's, stdout's, or stderr's number: `print` would write into
/// it, and on macOS stdout's watch for room (`sched.watchStdout`) would
/// take a socket's from `net`. Each is opened the way it is not used, as
/// the C library opens them for a set-user-ID program: stdin for writing
/// only, stdout and stderr for reading only, so a read of stdin or a
/// write of stdout or stderr fails as it does on a closed descriptor
/// (EBADF), and a closed stdout is reported as "stdout: not open for
/// writing". An `open` takes the lowest free number, so in order each
/// lands on the one it fills. Called first in `onOwnStack`, before the
/// scheduler opens a poller, and again in `start`, for a program that
/// does not run on its own stack, where it costs three `fcntl`s.
fn holdStandardDescriptors() void {
    if (builtin.os.tag != .linux and !builtin.os.tag.isDarwin()) return;
    const sys = std.posix.system;
    for (0..3) |n| {
        const fd: i32 = @intCast(n);
        if (std.posix.errno(sys.fcntl(fd, std.posix.F.GETFD, @as(usize, 0))) != .BADF) continue;
        const mode: std.posix.ACCMODE = if (fd == 0) .WRONLY else .RDONLY;
        const rc = sys.open("/dev/null", .{ .ACCMODE = mode }, @as(std.posix.mode_t, 0));
        if (std.posix.errno(rc) != .SUCCESS) return;
        const got: i32 = @intCast(rc);
        if (got != fd) {
            _ = sys.close(got);
            return;
        }
    }
}

/// Every signal handler runs on its thread's alternate stack (`AltStack`),
/// never on a task's, where the frame the kernel writes for it, up to
/// several KiB, would take room the task's own frames were given. The
/// runtime's own handlers are installed so (`SA_ONSTACK`); one other code
/// installed before the program started, as a C library may as it loads,
/// is installed again so here, as Go's runtime does.
fn handlersOnAltStack() void {
    if (std.posix.Sigaction == void) return;
    inline for (.{ "HUP", "INT", "QUIT", "ILL", "TRAP", "ABRT", "BUS", "FPE", "USR1", "SEGV", "USR2", "PIPE", "ALRM", "TERM", "CHLD", "CONT", "TSTP", "TTIN", "TTOU", "URG", "XCPU", "XFSZ", "VTALRM", "PROF", "WINCH", "IO", "SYS" }) |name| {
        if (@hasField(std.posix.SIG, name)) onAltStack(@field(std.posix.SIG, name));
    }
}

/// Set up `t`, the backend that runs tasks (`threaded`), after the
/// runtime's SIGPIPE handler, which it saves and puts back when `finish`
/// joins it. Its own allocations are outside the leak count. It installs
/// handlers of its own, for SIGIO and SIGPIPE, without `SA_ONSTACK`, so
/// every handler is put on the alternate stack after it
/// (`handlersOnAltStack`).
fn startBackend(t: *std.Io.Threaded, options: std.Io.Threaded.InitOptions) void {
    t.* = .init(std.heap.smp_allocator, options);
    handlersOnAltStack();
}

test "the handlers the task backend installs run on the alternate stack" {
    if (std.posix.Sigaction == void or builtin.single_threaded) return error.SkipZigTest;
    var t: std.Io.Threaded = undefined;
    startBackend(&t, .{});
    defer t.deinit();
    inline for (.{ "PIPE", "IO" }) |name| {
        if (@hasField(std.posix.SIG, name)) {
            var now: std.posix.Sigaction = undefined;
            std.posix.sigaction(@field(std.posix.SIG, name), null, &now);
            try std.testing.expect(now.flags & std.posix.SA.ONSTACK != 0);
        }
    }
}

/// Install `sig`'s handler again with `SA_ONSTACK`, if it has one without.
fn onAltStack(sig: std.posix.SIG) void {
    var old: std.posix.Sigaction = undefined;
    std.posix.sigaction(sig, null, &old);
    const h = old.handler.handler;
    if (h == std.posix.SIG.DFL or h == std.posix.SIG.IGN or old.flags & std.posix.SA.ONSTACK != 0) return;
    old.flags |= std.posix.SA.ONSTACK;
    std.posix.sigaction(sig, &old, null);
}

test "a handler installed without SA_ONSTACK is installed again with it" {
    if (std.posix.Sigaction == void) return;
    const H = struct {
        fn on(_: std.posix.SIG) callconv(.c) void {}
    };
    var before: std.posix.Sigaction = undefined;
    const act: std.posix.Sigaction = .{ .handler = .{ .handler = H.on }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(.USR2, &act, &before);
    defer std.posix.sigaction(.USR2, &before, null);
    handlersOnAltStack();
    var now: std.posix.Sigaction = undefined;
    std.posix.sigaction(.USR2, null, &now);
    try std.testing.expect(now.flags & std.posix.SA.ONSTACK != 0);
    try std.testing.expect(now.handler.handler == H.on);
}

/// What a write to stdout does once its reader has closed the pipe, as
/// `os.on_broken_pipe` sets it: false ends a `print` with status 0 and
/// fails a write of `io.stdout()` with `file.Error.broken_pipe`; true ends
/// the program by SIGPIPE on either, as a C program dies
/// (`dieOfBrokenPipe`).
var broken_pipe_dies_var = std.atomic.Value(bool).init(false);
const broken_pipe_dies = split.cell(&broken_pipe_dies_var, "runtime.broken_pipe_dies");

/// `os.on_broken_pipe(how)`: whether a closed stdout pipe kills the
/// program by SIGPIPE.
pub fn setBrokenPipeDies(dies: bool) void {
    broken_pipe_dies.store(dies, .seq_cst);
}

/// Whether the program started with SIGPIPE ignored (`trap '' PIPE` in
/// the shell that started it), as `start` found it before installing
/// its own handler: `os.on_broken_pipe(.inherit)` then fails a write of
/// `io.stdout()`, as `.exit` does, rather than dying as `.die` does.
var broken_pipe_ignored_var = false;
const broken_pipe_ignored = split.cell(&broken_pipe_ignored_var, "runtime.broken_pipe_ignored");

/// `os.on_broken_pipe(.inherit)`'s question: whether the program started
/// with SIGPIPE ignored.
pub fn brokenPipeIgnored() bool {
    return broken_pipe_ignored.*;
}

/// No crash report for this process's death, on Linux: a core limit of
/// exactly 1, at which the kernel starts no `core_pattern` pipe (apport)
/// and writes no core; each crash otherwise waits seconds on the handler.
/// The processes it starts inherit it.
fn noCrashReport() void {
    std.posix.setrlimit(.CORE, .{ .cur = 1, .max = 1 }) catch {};
}

/// Free what `start` gathered, at the end of the program or its tests.
fn releaseProcess() void {
    defaultAllocator().free(process_args.*);
    process_args.* = &.{};
}

/// The program's arguments, its name first; they live as long as the
/// process.
pub fn processArgs() []const []const u8 {
    return process_args.*;
}

/// The `std.Io` the runtime and the standard library's Zig files do
/// their I/O through: synchronous, on the calling thread. In a program
/// that makes tasks, a `Threaded` instance set up by `start` and torn
/// down by `finish`, for what the scheduler's threads call: the blocking
/// pool's work, clocks, and the futexes idle workers sleep on. It runs
/// no tasks.
pub fn io() std.Io {
    return if (makes_tasks) threaded.io() else std.Io.Threaded.global_single_threaded.io();
}

var threaded_var: std.Io.Threaded = .init_single_threaded;
const threaded = split.cell(&threaded_var, "runtime.threaded");

/// End the process now with `status`, running nothing on the way out:
/// `exit_group` on Linux, `_exit` where Zig links the C library (macOS).
/// Every thread ends with it.
fn endProcess(status: u8) noreturn {
    if (pgo) writeProfile();
    if (builtin.link_libc) std.c._exit(status);
    if (builtin.os.tag == .linux) std.os.linux.exit_group(status);
    std.process.exit(status);
}

/// `os.exit(code)`: write out what `print` has buffered, then end the
/// process with status `code` at once, from any task. No drop, `defer`,
/// or leak check runs, and the program's other tasks end with it. A
/// `code` outside 0..255 panics, as `fun main() -> Int`'s does. On the
/// Mac and Linux a release build may first stop the other workers and
/// give back the program's memory on all of them, which the kernel would otherwise
/// free on one core as the process ends (`sched.tearDown`).
pub fn exitNow(code: Int) noreturn {
    const status = exitStatus(code);
    lockOutput();
    flush();
    // A `--pgo` build's two links share one bitcode, so `pgo` cannot tell
    // the build that trains from the optimized one: both write the
    // profile here, where the optimized one's writer does nothing, before
    // the teardown unmaps what the program holds, and both tear down.
    if (pgo) writeProfile();
    if (scheduled) sched.tearDown();
    endProcess(status);
}

/// `fun main() -> Int`: its result, which `finish` has already run after,
/// as the process's exit status.
pub fn exitStatus(n: Int) u8 {
    return std.math.cast(u8, n) orelse std.debug.panic("exit status {d} is not in 0..255", .{n});
}

/// Deferred first in the emitted `main`, so it runs after all of `main`'s
/// drops: flush `print` output, then exit non-zero if anything leaked, so
/// a leaking program never passes.
pub fn finish() void {
    // Calls on the blocking pool that their tasks stopped waiting for
    // end first, dropping what they hold, so the leak check does not
    // count it.
    if (scheduled) sched.settleLeftCalls();
    if (pgo) writeProfile();
    if (map_trace) map_tracer.close();
    releaseProcess();
    lockOutput();
    flush();
    unlockOutput();
    if (heap_profile) heap_profiler.report();
    if (leak_checked and leak_checker.left_count > 0) {
        LeakChecker.lock();
        leak_checker.leaveReached();
        LeakChecker.unlock();
        const n = leak_checker.left_count;
        std.debug.print("note: rig: {d} allocation{s} ({d} bytes) left by a panic that `task.isolate` or an actor stopped\n", .{ n, if (n == 1) "" else "s", leak_checker.left_bytes });
    }
    // Last, as the flush above writes and locks through it; the leak
    // report goes through Zig's own stderr.
    if (makes_tasks) threaded.deinit();
    if (!reportLeaks(.{ .count = 0, .bytes = 0 })) return;
    if (leak_trace) _ = trace_allocator.deinit();
    std.process.exit(1);
}

/// A failure that left `main`, after its drops and `finish`: report the
/// error as a Rig program shows it, with its trace, and exit 1. The
/// cancel an interrupt sent ends the program as that signal does, with
/// nothing shown.
pub fn failMain(err: anyerror) noreturn {
    @branchHint(.cold);
    // An interrupt ends the program at once, with nothing shown and no
    // trace read.
    const interrupt = if (err == error.@"std.task.Error.canceled") interruptedBy() else null;
    var stack: [256]u8 = undefined;
    var report: Spill = .init(&stack);
    defer report.deinit();
    if (comptime traced) if (interrupt == null) {
        report.writer.print("error: {s}\n", .{errorShown(err)}) catch {};
        writeFailureTrace(&report.writer, @errorReturnTrace());
    };
    lockOutput();
    flushQuietly();
    if (interrupt) |sig| endBy(sig);
    if (comptime traced) writeStderr(report.writer.buffered()) else std.debug.print("error: {s}\n", .{errorShown(err)});
    std.process.exit(1);
}

// Failure traces. In a build with Zig's error return traces (a debug
// build), a failure that leaves `main` or a test is shown with the Rig
// place of each site it passed, innermost first: where it began (a
// failing `return`), then each `!` that passed it on, out to `main`.
// Zig's trace holds the address of each `try` and failing `return` the
// failure left a function by, and drops what a `catch` handled; the
// debug information names the line and column of emitted Zig at each
// address; and the table of sites each module carries names the Rig
// place of each (`emit.writeSiteTable`). A site in the runtime or in
// Zig's library has no Rig place and is left out.

/// Whether failures are traced: Zig keeps error return traces, and the
/// program keeps the debug information that names their lines.
pub const traced = builtin.have_error_return_tracing and !builtin.strip_debug_info and std.debug.SelfInfo != void;

/// A trace kept past the frame that held it: Zig keeps one in each
/// frame that starts a stack (`onOwnStack`, a task's fiber), as many
/// addresses as it has room for, counting the rest in `index`.
pub const KeptTrace = struct {
    addresses: [32]usize = undefined,
    index: usize = 0,
    /// The trace they were kept from, where they stay: a task's run on
    /// its waiter's stack shares the waiter's (`TaskTrace.keep`).
    shared: ?*const std.lang.StackTrace = null,

    /// Keep what Zig's trace `t` has recorded since it held `from`
    /// addresses: the sites of a failure leaving the frame that read
    /// `from` as it began.
    pub fn keep(self: *KeptTrace, t: ?*const std.lang.StackTrace, from: usize) void {
        const trace = t orelse return;
        const have = trace.instruction_addresses.len;
        const first = @min(from, have);
        const n = @min(@min(trace.index, have) - first, self.addresses.len);
        @memcpy(self.addresses[0..n], trace.instruction_addresses[first..][0..n]);
        self.index = trace.index -| from;
    }
};

/// The trace of a task's failure, for its waiter: Zig keeps a trace in
/// the frame that starts each fiber, so a failure that leaves a task
/// takes its sites to its waiter here, kept as the task ends (`keep`)
/// and added to the waiter's trace where the waiter takes the failure
/// (`pass`), or dropped with it. Kept only once a failure leaves the
/// task, and only in a traced build: otherwise it has no bits.
pub const TaskTrace = struct {
    kept: if (traced) ?*KeptTrace else void = if (traced) null else {},

    /// Keep the sites of `result` when it is a failure: what the trace
    /// of the frame this is inlined into recorded since it held `from`
    /// addresses (`traceIndex`). `stays`: the failure leaves this frame
    /// unhandled, so its sites stay in this trace, which a task run on
    /// its waiter's stack (`sched.runHere`) shares with the waiter.
    pub inline fn keep(self: *TaskTrace, result: anytype, from: usize, comptime stays: bool) void {
        if (comptime !traced or @typeInfo(@TypeOf(result)) != .error_union) return;
        if (failed(result)) self.keepLive(@errorReturnTrace(), from, stays);
    }

    /// Out of line, as are `free` and `passTo`: Zig's allocator takes a
    /// lock of its own, which a task must not hold where a signal may
    /// stop it (`preempt_section`).
    noinline fn keepLive(self: *TaskTrace, t: ?*const std.lang.StackTrace, from: usize, stays: bool) void {
        if (comptime !traced) return;
        self.drop();
        const k = std.heap.smp_allocator.create(KeptTrace) catch return;
        k.* = .{};
        k.keep(t, from);
        if (stays) k.shared = t;
        self.kept = k;
    }

    /// Add the kept sites to the trace of the frame this is inlined into,
    /// as if the failure had passed them there, and let them go. Sites
    /// that stayed in this trace (`keep`'s `stays`), a task's run on
    /// its waiter's stack, are there already and not added again.
    pub inline fn pass(self: *TaskTrace) void {
        if (comptime !traced) return;
        self.passTo(@errorReturnTrace());
    }

    noinline fn passTo(self: *TaskTrace, live: ?*std.lang.StackTrace) void {
        if (comptime !traced) return;
        const k = self.kept orelse return;
        if (live) |t| if (k.shared != t) for (k.addresses[0..@min(k.index, k.addresses.len)]) |addr| {
            if (t.index < t.instruction_addresses.len) t.instruction_addresses[t.index] = addr;
            t.index += 1;
        };
        self.drop();
    }

    pub inline fn drop(self: *TaskTrace) void {
        if (comptime traced) self.free();
    }

    noinline fn free(self: *TaskTrace) void {
        if (comptime !traced) return;
        if (self.kept) |k| std.heap.smp_allocator.destroy(k);
        self.kept = null;
    }

    /// The kept sites, moved out of `self`.
    pub fn take(self: *TaskTrace) TaskTrace {
        const t = self.*;
        if (comptime traced) self.kept = null;
        return t;
    }
};

/// The sites of a failure on its way back from a call into another unit
/// of a split build, whose exported frame starts a trace of its own
/// (`split.exportFn`): kept there and added to the caller's trace
/// (`split.call`), with nothing between on the thread.
threadlocal var across_trace_var: TaskTrace = .{};
pub inline fn acrossTrace() *TaskTrace {
    return split.local(&across_trace_var, "runtime.across_trace");
}

/// Whether `result`, an error union, is a failure.
pub fn failed(result: anytype) bool {
    return if (result) |_| false else |_| true;
}

/// The trace of a failure that left `main`'s frame on the stack the
/// runtime maps, which held Zig's trace (`onOwnStack`).
var main_trace_var: KeptTrace = .{};
const main_trace = split.cell(&main_trace_var, "runtime.main_trace");

/// Keep the trace of `result` as `main`'s when it is a failure leaving
/// the frame that holds Zig's trace.
inline fn keepMainTrace(result: anytype) void {
    if (comptime !traced or @typeInfo(@TypeOf(result)) != .error_union) return;
    if (result) |_| {} else |_| main_trace.keep(@errorReturnTrace(), 0);
}

/// How many addresses the trace of the frame this is inlined into holds:
/// where the sites of a failure that begins after it start (`TaskTrace`).
pub inline fn traceIndex() usize {
    if (comptime !traced) return 0;
    return if (@errorReturnTrace()) |t| t.index else 0;
}

/// The trace of the failure being shown, `live` (Zig's trace where it
/// is shown), or the one `main`'s frame kept, on a line of `w` each.
fn writeFailureTrace(w: *std.Io.Writer, live: ?*const std.lang.StackTrace) void {
    if (comptime !traced) return;
    if (main_trace.index > 0) return writeTrace(w, main_trace.addresses[0..], main_trace.index);
    const t = live orelse return;
    writeTrace(w, t.instruction_addresses, t.index);
}

/// The Rig place of each site among `addresses`, the first of a trace's
/// `count`, as `  file.rig:L:C` on a line of `w`; a count of those the
/// trace had no room for.
fn writeTrace(w: *std.Io.Writer, addresses: []const usize, count: usize) void {
    if (comptime !traced) return;
    if (comptime panic_traced) if (panics.broken.load(.seq_cst)) return;
    if (count > 0 and debugInfoReplaced()) {
        w.writeAll(info_replaced) catch {};
        return;
    }
    const debug_io = std.Options.debug_io;
    const info = std.debug.getSelfDebugInfo() catch return;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The file each table's module is, by its anchor's address, named as
    // the debug information names a trace's addresses: read for a table
    // only once it has a site at an address's line and column, so a
    // batch of many programs reads a few.
    const tables = comptime siteTables();
    var files: [tables.len]?[]const u8 = @splat(null);
    var read: [tables.len]bool = @splat(false);
    const n = @min(count, addresses.len);
    for (addresses[0..n]) |addr| {
        var symbols: std.ArrayList(std.debug.Symbol) = .empty;
        // A return address is the instruction after the call.
        info.getSymbols(debug_io, a, a, addr -| 1, false, &symbols) catch continue;
        for (symbols.items) |sym| {
            const loc = sym.source_location orelse continue;
            for (tables, &files, &read) |t, *file, *done| {
                const place = placeAt(t.text, loc.line, loc.column) orelse continue;
                if (!done.*) {
                    file.* = fileAt(info, debug_io, a, @intFromPtr(t.anchor));
                    done.* = true;
                }
                if (!std.mem.eql(u8, file.* orelse continue, loc.file_name)) continue;
                w.print("  {s}\n", .{place}) catch {};
                break;
            }
        }
    }
    if (count > n) w.print("  ({d} more)\n", .{count - n}) catch {};
}

/// A module's sites and lines (`emit.writeSiteTable`): `text`, a line
/// `L:C place` each, `lines`, the Rig place of each statement's Zig
/// (`emit.placeSites`), and `anchor`, a function of the module, whose
/// address names its file.
pub const SiteTable = struct { anchor: *const fn () callconv(.c) void, text: []const u8, lines: []const u8 = "" };

/// What stands for a trace `debugInfoReplaced` leaves out.
const info_replaced = "  (no trace: the program was built again, which replaced its debug information)\n";

/// Whether the debug information the executable names may describe another
/// program. On macOS it stays in the object files, which the executable
/// names with the time each was written, in seconds: a split build writes
/// its units' where the last one did, so an executable of an earlier build
/// names objects of a later one, whose places are not its own. An object
/// that is gone, or one in an archive, replaces nothing.
fn debugInfoReplaced() bool {
    if (builtin.os.tag != .macos) return false;
    const macho = std.macho;
    const header = std.c._dyld_get_image_header_containing_address(@ptrCast(&debugInfoReplaced)) orelse return false;
    const image: [*]const u8 = @ptrCast(header);
    const head: *const macho.mach_header_64 = @ptrCast(@alignCast(image));
    var commands = macho.LoadCommandIterator.init(head, image[@sizeOf(macho.mach_header_64)..][0..head.sizeofcmds]) catch return false;
    // The symbol table is in the `__LINKEDIT` segment, which is loaded.
    var text: ?u64 = null;
    var linkedit: ?macho.segment_command_64 = null;
    var symtab: ?macho.symtab_command = null;
    while (commands.next() catch return false) |c| switch (c.hdr.cmd) {
        .SYMTAB => symtab = c.cast(macho.symtab_command),
        .SEGMENT_64 => if (c.cast(macho.segment_command_64)) |s| {
            if (std.mem.eql(u8, s.segName(), "__TEXT")) text = s.vmaddr;
            if (std.mem.eql(u8, s.segName(), "__LINKEDIT")) linkedit = s;
        },
        else => {},
    };
    const table = symtab orelse return false;
    const segment = linkedit orelse return false;
    if (table.symoff < segment.fileoff or table.stroff < segment.fileoff) return false;
    const data = image + @as(usize, @intCast(segment.vmaddr - (text orelse return false)));
    const symbols: [*]align(1) const macho.nlist_64 = @ptrCast(data + @as(usize, @intCast(table.symoff - segment.fileoff)));
    const names = data + @as(usize, @intCast(table.stroff - segment.fileoff));
    for (symbols[0..table.nsyms]) |sym| {
        if (sym.n_type.bits.is_stab == 0 or sym.n_type.stab != .oso or sym.n_value == 0) continue;
        const path = std.mem.span(@as([*:0]const u8, @ptrCast(names + sym.n_strx)));
        const object = std.Io.Dir.cwd().statFile(std.Options.debug_io, path, .{}) catch continue;
        if (object.mtime.toSeconds() != sym.n_value) return true;
    }
    return false;
}

/// The emitted Zig file holding the code at `addr`.
fn fileAt(info: anytype, debug_io: std.Io, a: std.mem.Allocator, addr: usize) ?[]const u8 {
    var symbols: std.ArrayList(std.debug.Symbol) = .empty;
    info.getSymbols(debug_io, a, a, addr, false, &symbols) catch return null;
    for (symbols.items) |sym| if (sym.source_location) |loc| return loc.file_name;
    return null;
}

/// The site tables of the program's modules: of each program the root
/// names (several in a batch, `__rig_site_programs`; the program a split
/// build's unit or `rig test`'s driver is the root of), its own, then
/// those of the modules it names (`__rig_sites_of`).
fn siteTables() []const SiteTable {
    @setEvalBranchQuota(eval_quota);
    const programs = if (@hasDecl(root, decl(.site_programs))) root.__rig_site_programs else if (@hasDecl(root, decl(.program))) .{root.__rig_program} else .{root};
    var tables: []const SiteTable = &.{};
    inline for (programs) |p| {
        if (@hasDecl(p, decl(.sites))) tables = tables ++ &[_]SiteTable{p.__rig_sites};
        if (@hasDecl(p, decl(.sites_of))) inline for (p.__rig_sites_of) |m| {
            if (@hasDecl(m, decl(.sites))) tables = tables ++ &[_]SiteTable{m.__rig_sites};
        };
    }
    const out = tables;
    return out;
}

/// Stops the build where the generic body `name`, declared at `place`, is
/// compiled at an instance, `args`, that the ownership checker did not ask: a
/// body whose instances may break a rule names it, and each module declares
/// `list`, the instances it asked of that body. Only the programs that
/// `module`, the body's own, is part of are looked in: in a batch another
/// program's list of the name is of another body.
pub fn asked(comptime module: type, comptime place: []const u8, comptime name: []const u8, comptime list: []const u8, comptime args: anytype) void {
    @setEvalBranchQuota(eval_quota);
    const programs = if (@hasDecl(root, decl(.site_programs))) root.__rig_site_programs else if (@hasDecl(root, decl(.program))) .{root.__rig_program} else .{root};
    for (programs) |p| {
        const others = if (@hasDecl(p, decl(.sites_of))) p.__rig_sites_of else .{};
        if (p != module) for (others) |m| {
            if (m == module) break;
        } else continue;
        if (askedIn(p, list, args)) return;
        for (others) |m| if (askedIn(m, list, args)) return;
    }
    comptime var types: []const u8 = "";
    for (args) |t| types = types ++ (if (types.len > 0) ", " else "") ++ @typeName(t);
    @compileError(place ++ ": compiler bug: `" ++ name ++ "` is used at a type its ownership check was not asked about (" ++ types ++ "), so this program is not built; please report it, with the program");
}

fn askedIn(comptime m: type, comptime list: []const u8, comptime args: anytype) bool {
    if (!@hasDecl(m, list)) return false;
    for (@field(m, list)) |x| {
        for (x, args) |a, b| {
            if (a != b) break;
        } else return true;
    }
    return false;
}

/// The Rig place of the site at `line` and `column` of emitted Zig, from
/// its sites, a line `L:C place` each.
fn placeAt(sites: []const u8, line: u64, column: u64) ?[]const u8 {
    var buf: [48]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{d}:{d} ", .{ line, column }) catch return null;
    var lines = std.mem.splitScalar(u8, sites, '\n');
    while (lines.next()) |l| if (std.mem.startsWith(u8, l, key) and l.len > key.len) return l[key.len..];
    return null;
}

// Panic traces. In a debug build a panic is shown with the Rig place of
// each frame it stands in, innermost first: `  file.rig:L:C in NAME`,
// the place of the statement the frame's code is written for, in the
// function it is in. The stack is walked from where the panic was
// raised; the debug information names the line and column of emitted
// Zig at each address, and, for a function Zig inlined, the call of it
// in the function it was inlined into; the lines each module carries
// (`emit.placeSites`) name the statement of each. A frame in the
// runtime or in Zig's library has no Rig place and is left out.

/// Whether a panic shows its frames: a debug build that keeps the debug
/// information naming its lines, on a system whose debug information
/// the runtime reads (`dwarfOf`).
pub const panic_traced = builtin.mode == .debug and !builtin.strip_debug_info and std.debug.SelfInfo != void and
    (builtin.os.tag == .macos or builtin.os.tag == .linux);

/// The most frames a panic's trace walks.
const panic_frames_max = 128;

/// What the panics of a build that shows their frames share.
const Panics = struct {
    /// Held by the thread that shows a panic, over its report and its
    /// trace, so those of panics that stop at isolates on several threads
    /// follow one another whole, and one thread at a time reads the debug
    /// information for a trace.
    lock: std.Io.Mutex = .init,
    /// The thread that holds `lock` (`holderId`), or 0: a panic or a fault
    /// there came from showing the panic, and takes no lock again.
    holder: std.atomic.Value(usize) = .init(0),
    /// Showing a trace panicked, which may have left Zig's lock on the
    /// debug information taken: no trace is read again.
    broken: std.atomic.Value(bool) = .init(false),
    /// `RIG_ZIG_TRACE=1`: a panic shows the stack of emitted Zig after its
    /// Rig frames, for work on the compiler and the runtime.
    zig_trace: bool = false,

    fn take(self: *Panics) void {
        if (preempt) sched.holdOff();
        self.lock.lockUncancelable(io());
        self.holder.store(holderId(), .seq_cst);
    }

    fn letGo(self: *Panics) void {
        self.holder.store(0, .seq_cst);
        self.lock.unlock(io());
        if (preempt) sched.holdOn();
    }

    /// Whether the running thread is the one showing a panic.
    fn here(self: *Panics) bool {
        return self.holder.load(.seq_cst) == holderId();
    }

    fn holderId() usize {
        return threadId() +% 1;
    }
};
var panics_var: Panics = .{};
const panics = split.cell(&panics_var, "runtime.panics");

const native_endian = builtin.cpu.arch.endian();

/// A place in emitted Zig, as the debug information names it.
const ZigPlace = struct { file: []const u8, line: u64, column: u64 };

/// One frame of a panic's stack: where its code stands, and the calls of
/// the functions inlined there, outermost first (`inlinedCalls`).
const PanicFrame = struct {
    addr: usize,
    at: ?ZigPlace = null,
    /// The compile unit the code is in, and its address as the DWARF
    /// gives it.
    unit: ?*std.debug.Dwarf.CompileUnit = null,
    pc: u64 = 0,
    calls: std.ArrayList(ZigPlace) = .empty,
    /// The unit's entries could not all be read: calls may be missing.
    cut: bool = false,
    /// Read from `trace_memo`, an earlier panic's, with its calls: no
    /// lookup is made.
    known: bool = false,
    known_calls: []const ZigPlace = &.{},
};

/// What the panics of a process have read of the debug information, by
/// frame address, so a panic raised again where one was (a supervised
/// run, a loop under an isolate) reads none: each panic in a large
/// program, a test pack of hundreds of cases, otherwise walks its whole
/// compile unit, a third of a second's work. The places are copied into
/// its own arena, which lives as long as the process; it holds at most
/// `frames_most` frames, and those past them are read each time. Under
/// `panics.lock`, as each trace is.
const TraceMemo = struct {
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    frames: std.AutoHashMapUnmanaged(usize, Known) = .empty,
    /// The file each site table's module is (`fileAt`), once read, and
    /// the unit whose tables they are: each unit of a split build has
    /// its own, and reads them again after another's.
    files: ?[]const ?[]const u8 = null,
    files_unit: u32 = 0,

    const frames_most = 4096;

    const Known = struct { at: ?ZigPlace, calls: []const ZigPlace, cut: bool };

    fn place(self: *TraceMemo, p: ZigPlace) ?ZigPlace {
        return .{ .file = self.arena.allocator().dupe(u8, p.file) catch return null, .line = p.line, .column = p.column };
    }

    /// Keep what frame `f` read; nothing, past `frames_most` or with no
    /// memory.
    fn keep(self: *TraceMemo, f: *const PanicFrame) void {
        if (self.frames.count() >= frames_most) return;
        const a = self.arena.allocator();
        const here: ?ZigPlace = if (f.at) |p| self.place(p) orelse return else null;
        const calls = a.alloc(ZigPlace, f.calls.items.len) catch return;
        for (f.calls.items, calls) |c, *to| to.* = self.place(c) orelse return;
        self.frames.put(a, f.addr, .{ .at = here, .calls = calls, .cut = f.cut }) catch {};
    }

    /// The files of `tables`, read once (`fileAt`).
    fn filesOf(self: *TraceMemo, comptime tables: []const SiteTable, info: anytype, debug_io: std.Io, a: std.mem.Allocator) []const ?[]const u8 {
        if (self.files) |f| if (self.files_unit == split.unit) return f;
        var files: [tables.len]?[]const u8 = undefined;
        for (tables, &files) |t, *file| file.* = fileAt(info, debug_io, a, @intFromPtr(t.anchor));
        const kept = self.arena.allocator().alloc(?[]const u8, tables.len) catch return a.dupe(?[]const u8, &files) catch &.{};
        for (files, kept) |file, *to| to.* = if (file) |name| self.arena.allocator().dupe(u8, name) catch return a.dupe(?[]const u8, &files) catch &.{} else null;
        self.files = kept;
        self.files_unit = split.unit;
        return kept;
    }
};
var trace_memo_var: TraceMemo = .{};
const trace_memo = split.cell(&trace_memo_var, "runtime.trace_memo");

/// The trace of a panic: the Rig place of each frame of the stack it is
/// raised on, innermost first, on a line of `w` each (`writeRigPlace`).
/// The frames of the panic's own steps, the runtime's, are left out with
/// the rest of its, so the walk starts where it stands: a panic passed
/// from a task may be raised past the frame that passed it
/// (`sched.panicOnFiberStack`). `  ...` stands for frames the walk could
/// not name. The caller holds `panics.lock`.
fn writePanicTrace(w: *std.Io.Writer) void {
    if (comptime !panic_traced) return;
    if (debugInfoReplaced()) {
        w.writeAll(info_replaced) catch {};
        return;
    }
    var addresses: [panic_frames_max]usize = undefined;
    const st = std.debug.captureCurrentStackTrace(.{}, &addresses);
    const debug_io = std.Options.debug_io;
    const info = std.debug.getSelfDebugInfo() catch return;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frames = a.alloc(PanicFrame, st.return_addresses.len) catch return;
    // Whether the debug information names a line of any frame.
    var named = false;
    for (st.return_addresses, frames) |ret, *f| {
        // A return address is the instruction after the call.
        f.* = .{ .addr = ret -| 1 };
        if (trace_memo.frames.get(f.addr)) |k| {
            f.at = k.at;
            f.known_calls = k.calls;
            f.cut = k.cut;
            f.known = true;
            named = named or k.at != null;
            continue;
        }
        var symbols: std.ArrayList(std.debug.Symbol) = .empty;
        info.getSymbols(debug_io, a, a, f.addr, false, &symbols) catch continue;
        if (symbols.items.len > 0) if (symbols.items[0].source_location) |loc| {
            f.at = .{ .file = loc.file_name, .line = loc.line, .column = loc.column };
            named = true;
        };
    }
    if (!named) {
        w.writeAll("  (no trace: the program's debug information is gone)\n") catch {};
        return;
    }
    {
        // Zig's own lock: another thread may read the debug information
        // for another report, and reading a file moves what it has read.
        lockInfo(info, debug_io);
        defer unlockInfo(info, debug_io);
        for (frames) |*f| {
            if (f.known) continue;
            const d, f.pc = dwarfOf(info, f.addr) orelse continue;
            f.unit = d.findCompileUnit(native_endian, f.pc) catch null;
        }
        // One walk of each compile unit's entries finds the inlined calls
        // of every frame in it. `dwarfOf` may move the DWARF of every file
        // read so far (a split build has one for each unit), so each walk
        // asks for its own; a compile unit stays where it is.
        for (frames, 0..) |f, i| {
            const unit = f.unit orelse continue;
            const seen = for (frames[0..i]) |g| {
                if (g.unit == unit) break true;
            } else false;
            if (seen) continue;
            const whole = if (dwarfOf(info, f.addr)) |found| inlinedCalls(found[0], unit, frames, a) else false;
            if (!whole) for (frames[i..]) |*g| {
                if (g.unit == unit) g.cut = true;
            };
        }
    }
    for (frames) |*f| if (!f.known) trace_memo.keep(f);
    // The file each table's module is, by its anchor's address.
    const tables = comptime siteTables();
    const files = trace_memo.filesOf(tables, info, debug_io, a);
    if (files.len != tables.len) return;
    for (frames) |f| {
        const shown = if (f.at) |p| writeRigPlace(w, tables, files, p) else false;
        if (f.cut) {
            if (shown) w.writeAll("  ...\n") catch {};
            continue;
        }
        const calls = if (f.known) f.known_calls else f.calls.items;
        var k = calls.len;
        while (k > 0) {
            k -= 1;
            _ = writeRigPlace(w, tables, files, calls[k]);
        }
    }
    if (st.skipped != .none) w.writeAll("  ...\n") catch {};
}

/// Take the lock Zig reads and adds to the debug information under.
/// Uncounted for preemption: the caller holds `panics.lock`, which is.
fn lockInfo(info: *std.debug.SelfInfo, debug_io: std.Io) void {
    if (builtin.os.tag == .macos) info.mutex.lockUncancelable(debug_io) else info.rwlock.lockUncancelable(debug_io);
}

fn unlockInfo(info: *std.debug.SelfInfo, debug_io: std.Io) void {
    if (builtin.os.tag == .macos) info.mutex.unlock(debug_io) else info.rwlock.unlock(debug_io);
}

/// The Rig place of the statement Zig place `p` stands in, from the lines
/// of its module's table, as `  file.rig:L:C in NAME` on a line of `w`;
/// nothing, and false, for a place in no module's statement.
fn writeRigPlace(w: *std.Io.Writer, tables: []const SiteTable, files: []const ?[]const u8, p: ZigPlace) bool {
    for (tables, files) |t, file| {
        if (!std.mem.eql(u8, file orelse continue, p.file)) continue;
        // The last line at or before the place, under the file and
        // function line it follows; each counts its Zig line from the one
        // before it, and a function in the file of the one before it names
        // none.
        var of_file: []const u8 = "";
        var in: []const u8 = "";
        var line: u64 = 0;
        var found: ?struct { file: []const u8, in: []const u8, at: []const u8 } = null;
        var lines = std.mem.splitScalar(u8, t.lines, '\n');
        while (lines.next()) |l| {
            if (l.len == 0) continue;
            if (l[0] == '=') {
                const tab = std.mem.findScalar(u8, l, '\t') orelse continue;
                if (tab > 1) of_file = l[1..tab];
                in = l[tab + 1 ..];
                continue;
            }
            const space = std.mem.findScalar(u8, l, ' ') orelse l.len;
            const colon = std.mem.findScalar(u8, l[0..space], ':') orelse continue;
            line += std.fmt.parseInt(u64, l[0..colon], 10) catch continue;
            const column = std.fmt.parseInt(u64, l[colon + 1 .. space], 10) catch continue;
            if (line > p.line or (line == p.line and column > p.column)) break;
            found = if (space < l.len) .{ .file = of_file, .in = in, .at = l[space + 1 ..] } else null;
        }
        const place = found orelse return false;
        w.print("  {s}:{s}{s}\n", .{ place.file, place.at, place.in }) catch {};
        return true;
    }
    return false;
}

/// The DWARF that describes code address `addr`, and the address in its
/// terms, once `getSymbols` has read the module holding it: Zig's own
/// lookup, which keeps it private. The caller holds Zig's lock
/// (`lockInfo`); the next call may move the DWARF.
fn dwarfOf(info: *std.debug.SelfInfo, addr: usize) ?struct { *std.debug.Dwarf, u64 } {
    switch (builtin.os.tag) {
        .macos => {
            const header = std.c._dyld_get_image_header_containing_address(@ptrFromInt(addr)) orelse return null;
            const base = @intFromPtr(header);
            for (info.modules.keys()) |*m| {
                if (m.text_base != base) continue;
                const loaded = if (m.file) |*f| f else return null;
                const file = if (loaded.*) |*f| f else |_| return null;
                const found = file.getDwarfForAddress(std.debug.getDebugInfoAllocator(), std.Options.debug_io, addr - (base - file.text_vmaddr)) catch return null;
                return .{ found[0], found[1] };
            }
            return null;
        },
        .linux => {
            for (info.ranges.items) |r| {
                if (addr < r.start or addr - r.start >= r.len) continue;
                const m = &info.modules.items[r.module_index];
                const loaded = if (m.loaded_elf) |*l| l else return null;
                const elf = if (loaded.*) |*l| l else |_| return null;
                if (elf.dwarf != .ok) return null;
                const d = if (elf.file.dwarf) |*d| d else return null;
                return .{ d, addr - m.load_offset };
            }
            return null;
        },
        else => return null,
    }
}

/// Add to each frame of `frames` in compile unit `unit` of `d` the call
/// of each function inlined where it stands, outermost first: the place
/// in the function it was inlined into of each `DW_TAG_inlined_subroutine`
/// whose code holds the frame's address. Zig's lookup names only the
/// innermost function's line. The entries are read one after another,
/// each attribute as its form says; an entry's nesting is not needed, as
/// only the entries the address passes through hold it. Whether every
/// entry was read: false for calls that may be missing.
fn inlinedCalls(d: *std.debug.Dwarf, unit: *std.debug.Dwarf.CompileUnit, frames: []PanicFrame, a: std.mem.Allocator) bool {
    const AT = std.dwarf.AT;
    const section = d.section(.debug_info) orelse return false;
    var r: std.Io.Reader = .fixed(section);
    r.seek = std.math.cast(usize, unit.offset) orelse return false;
    const header = std.debug.Dwarf.readUnitHeader(&r, native_endian) catch return false;
    const end = @min(section.len, unit.offset +| header.header_length +| header.unit_length);
    // The rest of the unit's header: its version, then its unit type, its
    // address size, and its abbreviations' offset, as the version orders
    // them.
    const offset_size: usize = if (unit.format == .@"64") 8 else 4;
    _ = r.take(2 + offset_size + @as(usize, if (unit.version >= 5) 2 else 1)) catch return false;
    const table = for (d.abbrev_table_list.items) |*t| {
        if (t.offset == unit.abbrev_offset) break t;
    } else return false;
    while (r.seek < end) {
        const code = r.takeLeb128(u64) catch return false;
        if (code == 0) continue;
        const abbrev = for (table.abbrevs) |*ab| {
            if (ab.code == code) break ab;
        } else return false;
        const inlined = abbrev.tag_id == std.dwarf.TAG.inlined_subroutine;
        var low: ?DieValue = null;
        var high: ?DieValue = null;
        var ranges: ?DieValue = null;
        var call: [3]u64 = @splat(0);
        for (abbrev.attrs) |attr| {
            const v = readDieValue(&r, attr.form_id, attr.payload, unit) catch return false;
            if (!inlined) continue;
            switch (attr.id) {
                AT.low_pc => low = v,
                AT.high_pc => high = v,
                AT.ranges => ranges = v,
                AT.call_file => call[0] = v.v,
                AT.call_line => call[1] = v.v,
                AT.call_column => call[2] = v.v,
                else => {},
            }
        }
        if (!inlined) continue;
        var place: ?ZigPlace = null;
        for (frames) |*f| {
            if (f.unit != unit or !dieHolds(d, unit, low, high, ranges, f.pc)) continue;
            if (place == null) place = callPlace(unit, call, a) orelse return false;
            f.calls.append(a, place.?) catch return false;
        }
    }
    return true;
}

/// An attribute's value, as far as `inlinedCalls` reads one.
const DieValue = struct {
    form: enum { addr, addrx, data, sec_offset, rnglistx, other },
    v: u64 = 0,
};

/// Read the value of an attribute of form `form` from `r`, in `unit`.
fn readDieValue(r: *std.Io.Reader, form: u64, implicit: i64, unit: *const std.debug.Dwarf.CompileUnit) !DieValue {
    const F = std.dwarf.FORM;
    const offset_size: usize = if (unit.format == .@"64") 8 else 4;
    return switch (form) {
        F.addr => .{ .form = .addr, .v = try readSized(r, unit.addr_size_bytes) },
        F.addrx1 => .{ .form = .addrx, .v = try r.takeByte() },
        F.addrx2 => .{ .form = .addrx, .v = try r.takeInt(u16, native_endian) },
        F.addrx3 => .{ .form = .addrx, .v = try r.takeInt(u24, native_endian) },
        F.addrx4 => .{ .form = .addrx, .v = try r.takeInt(u32, native_endian) },
        F.addrx => .{ .form = .addrx, .v = try r.takeLeb128(u64) },
        F.data1 => .{ .form = .data, .v = try r.takeByte() },
        F.data2 => .{ .form = .data, .v = try r.takeInt(u16, native_endian) },
        F.data4 => .{ .form = .data, .v = try r.takeInt(u32, native_endian) },
        F.data8 => .{ .form = .data, .v = try r.takeInt(u64, native_endian) },
        F.udata => .{ .form = .data, .v = try r.takeLeb128(u64) },
        F.sdata => .{ .form = .data, .v = @bitCast(try r.takeLeb128(i64)) },
        F.implicit_const => .{ .form = .data, .v = @bitCast(implicit) },
        F.sec_offset => .{ .form = .sec_offset, .v = try readSized(r, @intCast(offset_size)) },
        F.rnglistx => .{ .form = .rnglistx, .v = try r.takeLeb128(u64) },
        F.indirect => readDieValue(r, try r.takeLeb128(u64), implicit, unit),
        else => {
            const n: usize = switch (form) {
                F.data16 => 16,
                F.block1 => try r.takeByte(),
                F.block2 => try r.takeInt(u16, native_endian),
                F.block4 => try r.takeInt(u32, native_endian),
                F.block, F.exprloc => try r.takeLeb128(usize),
                F.flag, F.ref1, F.strx1 => 1,
                F.ref2, F.strx2 => 2,
                F.strx3 => 3,
                F.ref4, F.strx4 => 4,
                F.ref8, F.ref_sig8 => 8,
                F.flag_present => 0,
                F.ref_udata, F.strx, F.loclistx => {
                    _ = try r.takeLeb128(u64);
                    return .{ .form = .other };
                },
                F.ref_addr => if (unit.version == 2) unit.addr_size_bytes else offset_size,
                F.strp, F.line_strp => offset_size,
                F.string => {
                    _ = try r.takeSentinel(0);
                    return .{ .form = .other };
                },
                else => return error.InvalidDebugInfo,
            };
            _ = try r.take(n);
            return .{ .form = .other };
        },
    };
}

fn readSized(r: *std.Io.Reader, size: u8) !u64 {
    return switch (size) {
        1 => try r.takeByte(),
        2 => try r.takeInt(u16, native_endian),
        4 => try r.takeInt(u32, native_endian),
        8 => try r.takeInt(u64, native_endian),
        else => error.InvalidDebugInfo,
    };
}

/// Address number `index` of `unit`'s table in `.debug_addr`.
fn debugAddr(d: *const std.debug.Dwarf, unit: *const std.debug.Dwarf.CompileUnit, n: u64) ?u64 {
    const sec = d.section(.debug_addr) orelse return null;
    if (unit.addr_base < 8 or unit.addr_base > sec.len) return null;
    const size = @as(u64, sec[unit.addr_base - 2]) + sec[unit.addr_base - 1];
    const from = unit.addr_base +| size *| n;
    if (from >= sec.len) return null;
    var r: std.Io.Reader = .fixed(sec[@intCast(from)..]);
    return readSized(&r, sec[unit.addr_base - 2]) catch null;
}

/// An address attribute's address.
fn dieAddr(d: *const std.debug.Dwarf, unit: *const std.debug.Dwarf.CompileUnit, v: DieValue) ?u64 {
    return switch (v.form) {
        .addr => v.v,
        .addrx => debugAddr(d, unit, v.v),
        else => null,
    };
}

/// Whether the entry whose `low` and `high` addresses, or whose list of
/// `ranges`, are given holds address `pc`.
fn dieHolds(d: *const std.debug.Dwarf, unit: *const std.debug.Dwarf.CompileUnit, low: ?DieValue, high: ?DieValue, ranges: ?DieValue, pc: u64) bool {
    if (low) |l| if (high) |h| {
        const first = dieAddr(d, unit, l) orelse return false;
        const stop = if (h.form == .data) first +| h.v else dieAddr(d, unit, h) orelse return false;
        return pc >= first and pc < stop;
    };
    const list = ranges orelse return false;
    const v5 = unit.version >= 5;
    const sec = d.section(if (v5) .debug_rnglists else .debug_ranges) orelse return false;
    const offset_size: u64 = if (unit.format == .@"64") 8 else 4;
    const list_at: u64 = switch (list.form) {
        .sec_offset, .data => list.v,
        .rnglistx => at: {
            const slot = unit.rnglists_base +| offset_size *| list.v;
            if (slot >= sec.len) return false;
            var r: std.Io.Reader = .fixed(sec[@intCast(slot)..]);
            break :at unit.rnglists_base +| (readSized(&r, @intCast(offset_size)) catch return false);
        },
        else => return false,
    };
    if (list_at >= sec.len) return false;
    // Addresses in the list are from the unit's base address, unless the
    // list sets another.
    var base: u64 = for (unit.die.attrs) |attr| {
        if (attr.id != std.dwarf.AT.low_pc) continue;
        break switch (attr.value) {
            .addr => |x| x,
            .addrx => |x| debugAddr(d, unit, x) orelse 0,
            else => 0,
        };
    } else 0;
    var r: std.Io.Reader = .fixed(sec[@intCast(list_at)..]);
    const size = unit.addr_size_bytes;
    if (!v5) while (true) {
        const first = readSized(&r, size) catch return false;
        const stop = readSized(&r, size) catch return false;
        if (first == 0 and stop == 0) return false;
        if (first == ~@as(u64, 0) >> @intCast(64 - @as(u7, @intCast(size)) * 8)) {
            base = stop;
            continue;
        }
        if (pc >= base +| first and pc < base +| stop) return true;
    };
    const RLE = std.dwarf.RLE;
    while (true) {
        const kind = r.takeByte() catch return false;
        const first: u64, const stop: u64 = switch (kind) {
            RLE.end_of_list => return false,
            RLE.base_addressx => {
                base = debugAddr(d, unit, r.takeLeb128(u64) catch return false) orelse return false;
                continue;
            },
            RLE.base_address => {
                base = readSized(&r, size) catch return false;
                continue;
            },
            RLE.startx_endx => .{
                debugAddr(d, unit, r.takeLeb128(u64) catch return false) orelse return false,
                debugAddr(d, unit, r.takeLeb128(u64) catch return false) orelse return false,
            },
            RLE.startx_length => s: {
                const s0 = debugAddr(d, unit, r.takeLeb128(u64) catch return false) orelse return false;
                break :s .{ s0, s0 +| (r.takeLeb128(u64) catch return false) };
            },
            RLE.offset_pair => .{
                base +| (r.takeLeb128(u64) catch return false),
                base +| (r.takeLeb128(u64) catch return false),
            },
            RLE.start_end => .{ readSized(&r, size) catch return false, readSized(&r, size) catch return false },
            RLE.start_length => s: {
                const s0 = readSized(&r, size) catch return false;
                break :s .{ s0, s0 +| (r.takeLeb128(u64) catch return false) };
            },
            else => return false,
        };
        if (pc >= first and pc < stop) return true;
    }
}

/// The place of an inlined call, `call` its file's number, line, and
/// column, named as Zig's lookup names a line's (`getLineNumberInfo`).
fn callPlace(unit: *const std.debug.Dwarf.CompileUnit, call: [3]u64, a: std.mem.Allocator) ?ZigPlace {
    const lines = unit.src_loc_cache orelse return null;
    const n = call[0] -% @intFromBool(lines.version < 5);
    if (n >= lines.files.len) return null;
    const file = lines.files[@intCast(n)];
    if (file.dir_index >= lines.directories.len) return null;
    const path = std.fs.path.join(a, &.{ lines.directories[file.dir_index].path, file.path }) catch return null;
    return .{ .file = path, .line = call[1], .column = call[2] };
}

/// A failure leaving `main` or a test with its fields in `data`: shown as
/// `error: Set.member(field: value, ...)` (the glue's `print`), then its
/// fields dropped, before the leak check runs, so the fields are never
/// reported as leaked. A cancel an interrupt sent shows nothing. Emit
/// calls it once the failure has left `main`'s body and the body's drops
/// and defers have run, before the leak check; then `failMainReported`.
pub fn reportFailure(err: anyerror, data: *ErrData) void {
    defer dropErrorData(err, data);
    if (err == error.@"std.task.Error.canceled") if (interruptedBy() != null) return;
    // The glue prints the fields, which may run the program's own code,
    // so the report is rendered before the output lock is taken.
    var stack: [256]u8 = undefined;
    var report: Spill = .init(&stack);
    defer report.deinit();
    showFailure(err, data, &report.writer);
    writeFailureTrace(&report.writer, @errorReturnTrace());
    lockOutput();
    defer unlockOutput();
    flushQuietly();
    writeStderr(report.writer.buffered());
}

/// `error: ` and failure `err` with its fields in `data`, as the
/// program's glue prints them, on a line of `w`.
fn showFailure(err: anyerror, data: *const ErrData, w: *std.Io.Writer) void {
    w.writeAll("error: ") catch {};
    if (error_glue) |g| g.print(err, data, w) catch {} else w.writeAll(errorShown(err)) catch {};
    w.writeAll("\n") catch {};
    w.flush() catch {};
}

/// A failure `reportFailure` showed leaves the program: exit 1, or end
/// as the interrupt that canceled `main` does.
pub fn failMainReported(err: anyerror) noreturn {
    @branchHint(.cold);
    if (err == error.@"std.task.Error.canceled") if (interruptedBy()) |sig| endBy(sig);
    std.process.exit(1);
}

// Interrupts. A `main` that can fail sets `interrupt` in the root's
// `Config`, and an interrupt (SIGINT) or a request to end (SIGTERM)
// cancels it: it fails with `task.Error.canceled` at its next fallible
// waiting point, its drops and defers run, the tasks it owns are canceled
// as they drop, and the program ends as the signal would have ended it
// (status 130 or 143), unless `main` catches the cancel. A second signal
// while the first is still unwinding ends the program at once. A `main`
// that cannot fail is never canceled, and the signals keep their default.

const cancels_on_interrupt = config.interrupt;
const interrupt_signals = [_]std.posix.SIG{ .INT, .TERM };

/// What an interrupt cancels: `main`'s, as a task's `Control` is its
/// owner's.
var main_control_var: Control = .{};
const main_control = split.cell(&main_control_var, "runtime.main_control");
/// The signal that canceled `main`, 0 before one came.
var interrupted_var: std.atomic.Value(u32) = .init(0);
const interrupted = split.cell(&interrupted_var, "runtime.interrupted");
/// Set by the handler, which may not wake a fiber itself, until a worker
/// passes the cancel on to `main`'s wait (`sched.deliverInterrupt`).
var interrupt_pending_var: std.atomic.Value(bool) = .init(false);
pub const interrupt_pending = split.cell(&interrupt_pending_var, "runtime.interrupt_pending");

/// From `start`, on `main`'s stack: give `main` a cancel flag and install
/// the handler. On the scheduler a worker ends `main`'s wait, so a system
/// call the signal lands in restarts; without it, `main`'s thread is the
/// only one, and its blocking calls end (EINTR) so that its waiting
/// points see the cancel (`tasks.sleep`, `net.waitFor`).
fn cancelOnInterrupt() void {
    if (std.posix.Sigaction == void) return;
    task().control = main_control;
    if (scheduled) main_control.fiber = sched.current();
    const act: std.posix.Sigaction = .{
        .handler = .{ .handler = onInterrupt },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.ONSTACK | if (scheduled) std.posix.SA.RESTART else 0,
    };
    // A signal the program started with ignored (`nohup`, `prog &` in a
    // script) stays ignored, as a shell leaves it.
    for (interrupt_signals) |sig| {
        var old: std.posix.Sigaction = undefined;
        std.posix.sigaction(sig, &act, &old);
        if (old.handler.handler == std.posix.SIG.IGN) std.posix.sigaction(sig, &old, null);
    }
}

/// The handler: record the cancel and wake the workers, nothing more,
/// since a handler may run between any two instructions of any thread.
fn onInterrupt(sig: std.posix.SIG) callconv(.c) void {
    if (interrupted.cmpxchgStrong(0, @intCast(@backingInt(sig)), .seq_cst, .seq_cst) != null) {
        // The second: the default, delivered as the handler returns.
        defaultFor(sig);
        std.posix.raise(sig) catch {};
        return;
    }
    main_control.canceled.store(true, .seq_cst);
    if (scheduled) {
        interrupt_pending.store(true, .seq_cst);
        sched.kickForInterrupt();
    }
}

/// `main`'s wait ends, if a cancel may end it: on a worker, which
/// `sched.deliverInterrupt` calls once the handler has run.
pub fn cancelMain() void {
    main_control.cancel();
}

/// The signal that canceled `main`, if one did.
fn interruptedBy() ?std.posix.SIG {
    if (!cancels_on_interrupt) return null;
    const sig = interrupted.load(.seq_cst);
    return if (sig == 0) null else @fromBackingInt(@intCast(sig));
}

// Waking a blocked system call. A call that blocks its thread is woken
// by a signal whose handler does nothing, installed without SA_RESTART,
// so the system call fails with EINTR and its retry loop asks
// `checkStop`: with no scheduler, an alarm at the task's deadline
// (`Alarm`); on the scheduler, a signal to the blocking pool's thread
// whose call its waiter stopped waiting for (`wakeThread`). SIGALRM,
// which nothing else in the runtime uses.

const wake_signal: std.posix.SIG = .ALRM;
var wake_installed_var: std.atomic.Value(bool) = .init(false);
const wake_installed = split.cell(&wake_installed_var, "runtime.wake_installed");

fn installWake() void {
    if (std.posix.Sigaction == void) return;
    if (wake_installed.load(.acquire)) return;
    const act: std.posix.Sigaction = .{ .handler = .{ .handler = onWake }, .mask = std.posix.sigemptyset(), .flags = std.posix.SA.ONSTACK };
    std.posix.sigaction(wake_signal, &act, null);
    wake_installed.store(true, .release);
}

fn onWake(_: std.posix.SIG) callconv(.c) void {}

/// The running thread, as `wakeThread` names it.
pub fn threadId() usize {
    if (builtin.link_libc) return @intFromPtr(std.c.pthread_self());
    if (builtin.os.tag == .linux) return @intCast(std.os.linux.gettid());
    return 0;
}

/// Make the system call thread `id` blocks in, if any, fail with EINTR.
/// The thread must be running: the blocking pool keeps a call's thread
/// from leaving it until its waiter has woken it (`sched.poolCall`).
pub fn wakeThread(id: usize) void {
    if (id == 0) return;
    installWake();
    if (builtin.link_libc) {
        _ = std.c.pthread_kill(@ptrFromInt(id), wake_signal);
    } else if (builtin.os.tag == .linux) {
        _ = std.os.linux.tgkill(std.os.linux.getpid(), @intCast(id), wake_signal);
    }
}

/// An alarm at a deadline, for a call that blocks the only thread of a
/// program that makes no tasks (`blockingStop`): SIGALRM at the deadline,
/// then every `again_us`, until the call returns. The repeat wakes a
/// call the first signal reached before it entered the system call.
const Alarm = struct {
    on: bool,

    const again_us = 10 * std.time.us_per_ms;

    const TimeVal = std.posix.timeval;
    const ITimerVal = extern struct { interval: TimeVal, value: TimeVal };
    extern "c" fn setitimer(which: c_int, new: *const ITimerVal, old: ?*ITimerVal) c_int;

    fn set(deadline: i96) Alarm {
        if (std.posix.Sigaction == void) return .{ .on = false };
        installWake();
        const us = @max(@divTrunc(deadline - sched.nowNs() + std.time.ns_per_us - 1, std.time.ns_per_us), 1);
        arm(.{
            .interval = .{ .sec = 0, .usec = again_us },
            .value = .{ .sec = @intCast(@divTrunc(us, std.time.us_per_s)), .usec = @intCast(@rem(us, std.time.us_per_s)) },
        });
        return .{ .on = true };
    }

    fn clear(a: Alarm) void {
        if (!a.on) return;
        arm(.{ .interval = .{ .sec = 0, .usec = 0 }, .value = .{ .sec = 0, .usec = 0 } });
    }

    fn arm(v: ITimerVal) void {
        if (builtin.link_libc) {
            _ = setitimer(0, &v, null);
        } else if (builtin.os.tag == .linux) {
            _ = std.os.linux.syscall3(.setitimer, 0, @intFromPtr(&v), 0);
        }
    }
};

fn defaultFor(sig: std.posix.SIG) void {
    const dfl: std.posix.Sigaction = .{ .handler = .{ .handler = std.posix.SIG.DFL }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(sig, &dfl, null);
}

/// End the process as `sig` does by default, so the shell that started
/// it sees it ended by the signal (and stops a loop it runs); status
/// 128 + `sig` if the signal does not end it.
fn endBy(sig: std.posix.SIG) noreturn {
    defaultFor(sig);
    std.posix.raise(sig) catch {};
    std.process.exit(128 +| @as(u8, @intCast(@backingInt(sig))));
}

// Output. `print` writes to one process-wide buffer. It is flushed
// when the program finishes, before anything is written to stderr (a
// `warn`, a panic, an error report), and after every `print` when stdout
// is a terminal; a `print` that fills it writes it out there and then,
// waiting in its call as long as stdout makes it. Before a worker waits
// on I/O or time, and whenever stdout has room again, what stdout takes
// at once is written (`flushBeforeWait`), and never more.

var stdout_buffer_var: [8192]u8 = undefined;
const stdout_buffer = split.cell(&stdout_buffer_var, "runtime.stdout_buffer");
var stdout_writer_var: ?std.Io.File.Writer = null;
const stdout_writer = split.cell(&stdout_writer_var, "runtime.stdout_writer");
var stdout_is_tty_var = false;
const stdout_is_tty = split.cell(&stdout_is_tty_var, "runtime.stdout_is_tty");
var stdout_kind_var: OutKind = .file;
const stdout_kind = split.cell(&stdout_kind_var, "runtime.stdout_kind");

/// What stdout is, which decides how a worker about to wait writes to it
/// without blocking (`flushBeforeWait`).
const OutKind = enum {
    /// A regular file, `/dev/null`, or another device that is not a
    /// terminal: a write never waits on a reader, so it is written in
    /// full, and never watched (epoll refuses a regular file).
    file,
    /// A pipe: a pipe that polls writable has room for `pipe_buf` bytes,
    /// so it takes that many at a time while it does, with no flag set on
    /// its descriptor, which the shell and the other processes writing it
    /// share.
    pipe,
    /// A socket, whose writability promises room for its send buffer's
    /// low-water mark, not `pipe_buf`: on Linux sent with `MSG_DONTWAIT`,
    /// which takes what fits and waits for none of it; on macOS, which
    /// ignores `MSG_DONTWAIT` (a send blocks once the buffer is full),
    /// written as a pipe is, at most `SO_SNDLOWAT` bytes at a time while
    /// it polls writable (`stdout_step`).
    socket,
    /// A terminal: `print` writes it out a line at a time in its own call,
    /// so whenever the output lock is free nothing is left to write, and
    /// a worker about to wait writes nothing; were a byte ever left, the
    /// next `print` or the final flush would write it. Its writability
    /// promises less than a line, and making its shared descriptor
    /// non-blocking would make the shell's too.
    tty,

    /// Whether bytes left over are written when stdout has room again,
    /// registered with a poller for its writability (`sched.watchStdout`).
    fn watched(k: OutKind) bool {
        return k == .pipe or k == .socket;
    }
};

/// What a write of a pipe that polls writable takes without blocking:
/// `PIPE_BUF`, the platform's (512 bytes on macOS, 4096 on Linux).
const pipe_buf: usize = if (builtin.os.tag == .linux) 4096 else 512;

/// What one write of stdout takes without blocking once it polls
/// writable (`writeWhatFits`): `pipe_buf` for a pipe, and for a socket
/// outside Linux its send buffer's low-water mark (`SO_SNDLOWAT`, 2048
/// bytes unless the program's parent set it).
var stdout_step_var: usize = pipe_buf;
const stdout_step = split.cell(&stdout_step_var, "runtime.stdout_step");

/// Stdout's `SO_SNDLOWAT`, at least 1, or `pipe_buf` when the system does
/// not say.
fn sendLowWater() usize {
    if (comptime !builtin.os.tag.isDarwin()) return pipe_buf;
    var v: c_int = 0;
    var size: std.c.socklen_t = @sizeOf(c_int);
    if (std.c.getsockopt(1, std.c.SOL.SOCKET, std.c.SO.SNDLOWAT, &v, &size) != 0) return pipe_buf;
    return @max(@as(usize, @intCast(@max(v, 0))), 1);
}

/// What stdout is, when it is not a terminal: by the type `fstat` gives,
/// asked of the system directly, as a closed stdout is no error here (a
/// write then reports it, `stdoutFailed`).
fn stdoutKind() OutKind {
    const mode: u32 = if (builtin.os.tag == .linux)
        linuxMode(1) orelse return .file
    else if (builtin.os.tag.isDarwin()) blk: {
        var st: std.c.Stat = undefined;
        if (std.c.fstat(1, &st) != 0) return .file;
        break :blk st.mode;
    } else return .file;
    const S = std.posix.S;
    return switch (mode & S.IFMT) {
        S.IFIFO => .pipe,
        S.IFSOCK => .socket,
        else => .file,
    };
}

/// The mode of Linux descriptor `fd` (its type and permissions), or null
/// when it is closed or the kernel will not say: by `statx`, and, from a
/// kernel older than `statx` (4.11) or a sandbox that refuses it, by
/// `fstat` (`linuxFstatMode`).
fn linuxMode(fd: i32) ?u32 {
    const linux = std.os.linux;
    var sx: linux.Statx = undefined;
    const at_empty_path: u32 = 0x1000;
    return switch (linux.errno(linux.statx(fd, "", at_empty_path, .{ .TYPE = true }, &sx))) {
        .SUCCESS => sx.mode,
        .BADF => null,
        else => linuxFstatMode(fd),
    };
}

/// The mode of Linux descriptor `fd` by `fstat`, whose result is laid out
/// by the architecture (`st_mode` at byte 24 on x86-64, 16 on the others
/// Rig builds for), or null.
fn linuxFstatMode(fd: i32) ?u32 {
    const linux = std.os.linux;
    const mode_at: usize = switch (builtin.cpu.arch) {
        .x86_64 => 24,
        .aarch64, .riscv64, .loongarch64 => 16,
        else => return null,
    };
    var st: [256]u8 align(16) = undefined;
    if (linux.errno(linux.syscall2(.fstat, @as(usize, @bitCast(@as(isize, fd))), @intFromPtr(&st))) != .SUCCESS) return null;
    return std.mem.readInt(u32, st[mode_at..][0..4], .little);
}

fn stdout() *std.Io.Writer {
    if (stdout_writer.* == null) {
        const file = std.Io.File.stdout();
        stdout_is_tty.* = file.isTty(io()) catch false;
        stdout_kind.* = if (stdout_is_tty.*) .tty else stdoutKind();
        stdout_step.* = if (stdout_kind.* == .socket) sendLowWater() else pipe_buf;
        stdout_writer.* = file.writerStreaming(io(), stdout_buffer);
    }
    return &stdout_writer.*.?.interface;
}

/// Write out everything `print` has buffered. A write that fails ends
/// the program (`stdoutFailed`).
fn flush() void {
    if (stdout_writer.*) |*w| flushOff(&w.interface) catch stdoutFailed();
}

/// Write out `w`'s buffer on the worker's stack (`sched.onWorkerStack`),
/// not the task's: the writer's drain and the system's `write` wait on no
/// fiber, only on the thread (a full pipe blocks it, as before), and their
/// frames, through the writer's vtable, are not the task's stack to bound
/// (docs/history/records/2026-11/task-memory/cold-paths.md).
fn flushOff(w: *std.Io.Writer) std.Io.Writer.Error!void {
    if (scheduled) return sched.onWorkerStack(flushWriter, .{w});
    return w.flush();
}

fn flushWriter(w: *std.Io.Writer) std.Io.Writer.Error!void {
    return w.flush();
}

/// Write what stdout takes at once of what `print` has buffered, before
/// a worker waits on I/O or time: a server's first line, piped to
/// another program, shows while it waits for a connection. It never
/// blocks, so a worker on its way to its wait always reaches it, and sees
/// the events of its poller, even when stdout is a full pipe whose reader
/// waits for this program's answer on a socket. What stdout does not take
/// stays buffered, in order, and stdout is registered once for its
/// writability, with the poller of the worker that left it
/// (`sched.watchStdout`): its edge, seen by whichever worker looks at that
/// poller, writes more the same way (`stdoutRoom`), and the registration
/// is dropped once the buffer is empty. A worker that cannot take the
/// output lock leaves the bytes to its holder: a `print`, which writes
/// them all if it fills the buffer, and otherwise reaches this before its
/// own worker waits; or the final flush. How it writes depends on what
/// stdout is (`OutKind`). A write that fails is left for the next flush
/// that blocks, a full buffer's or the final one, which reports it.
///
/// "Never blocks" holds while this program is stdout's only writer. Room
/// is read first and written into after, so another process writing the
/// same pipe or socket (a child that inherited stdout, the other side of
/// `a & b` into one pipe, a parent that shares the socket) can fill it in
/// between, and the write then waits, as any write of a full pipe does,
/// until the reader takes enough.
pub fn flushBeforeWait() void {
    if (concurrent and !tryLockOutput()) return;
    defer unlockOutput();
    writeLeft();
}

/// Under the output lock: write what stdout takes at once of what `print`
/// has buffered (`writeWhatFits`), and keep stdout watched for its room
/// while bytes are left (`sched.watchStdout`), or stop once none are or a
/// write fails.
fn writeLeft() void {
    const sw = if (stdout_writer.*) |*sw| sw else return;
    const w = &sw.interface;
    const kind = stdout_kind.*;
    if (w.end != 0) writeWhatFits(w, kind) catch {
        stdout_left.* = false;
        if (kind.watched()) sched.watchStdout(false);
        return;
    };
    stdout_left.* = kind.watched() and w.end != 0;
    if (kind.watched()) sched.watchStdout(stdout_left.*);
}

/// Whether the last write of what stdout takes at once (`writeLeft`) left
/// bytes for stdout's room, which its edges then write (`stdoutRoom`);
/// read and written under the output lock.
var stdout_left_var = false;
const stdout_left = split.cell(&stdout_left_var, "runtime.stdout_left");

/// Set when a worker reads stdout's edge of room to write (`stdoutRoom`)
/// and cannot take the output lock to write: the edge comes once, so the
/// lock's holder writes for it after letting go (`unlockOutput`).
var stdout_room_missed_var: std.atomic.Value(u32) = .init(0);
const stdout_room_missed = split.cell(&stdout_room_missed_var, "runtime.stdout_room_missed");

/// A poller read stdout's edge of room to write (`sched.watchStdout`):
/// write what stdout takes at once, as a worker going to sleep does
/// (`flushBeforeWait`). Its holder, when the output lock is taken, writes
/// it instead: the edge is recorded (`stdout_room_missed`) before the lock
/// is tried, and every holder while bytes are left for it looks for it after
/// it lets go of the lock (`takeMissedRoom`), so an edge read while a
/// worker on its way to sleep holds the lock is never lost, and the bytes
/// left wait for no worker to sleep. Every step on the record is a
/// read-modify-write, which orders it with the lock's own steps: a holder
/// whose look comes before this record let go of the lock before this
/// tries it, and one whose look comes after sees the record.
pub fn stdoutRoom() void {
    _ = stdout_room_missed.swap(1, .acq_rel);
    takeMissedRoomOff();
}

/// `takeMissedRoom` on the worker's own stack (`sched.onWorkerStack`): a
/// poller's look and a `print` may run on a task's stack, whose bound
/// does not count these system calls.
fn takeMissedRoomOff() void {
    if (scheduled) sched.onWorkerStack(takeMissedRoom, .{}) else takeMissedRoom();
}

/// While an edge of room is recorded (`stdoutRoom`) and the output lock is
/// free, take the lock and the record, and write for it; a holder of the
/// lock looks again once it lets go.
fn takeMissedRoom() void {
    while (stdout_room_missed.fetchAdd(0, .acq_rel) != 0) {
        if (!tryLockOutput()) return;
        _ = stdout_room_missed.swap(0, .acq_rel);
        writeLeft();
        output_lock.unlock(io());
        if (preempt) sched.holdOn();
    }
}

/// Before a thread outside the scheduler waits, in a program that makes
/// no task, on a socket (`net`'s `waitFor`) or a sleep (`sleepHere`):
/// write what stdout takes at once of what `print` has buffered, as a
/// worker going to sleep does (`flushBeforeWait`), so a server's first
/// line, piped to another program, shows while it waits, and the wait
/// never blocks on a full stdout whose reader waits for the program.
/// True when bytes are left that stdout, a pipe or a socket, takes once
/// it has room: the caller's wait then also waits for that (`poll`, fd 1,
/// `POLLOUT`) and calls this again when it comes. A write that fails is
/// left for the next flush that blocks, which reports it.
pub fn flushBeforePoll() bool {
    if (concurrent and !tryLockOutput()) return false;
    defer unlockOutput();
    const sw = if (stdout_writer.*) |*sw| sw else return false;
    const w = &sw.interface;
    if (w.end == 0) return false;
    const kind = stdout_kind.*;
    writeWhatFits(w, kind) catch return false;
    return w.end != 0 and kind.watched();
}

/// Write the head of `w`'s buffer to stdout, of kind `kind`, as far as
/// stdout takes it without blocking, and drop what was written from the
/// buffer; `error.WriteFailed` when a write fails.
fn writeWhatFits(w: *std.Io.Writer, kind: OutKind) error{WriteFailed}!void {
    while (w.end != 0) {
        const head = w.buffer[0..w.end];
        const rc: WriteResult = switch (kind) {
            .tty => return,
            .file => std.posix.system.write(1, head.ptr, head.len),
            .socket => if (builtin.os.tag == .linux)
                std.posix.system.sendto(1, head.ptr, head.len, std.posix.MSG.DONTWAIT, null, 0)
            else
                try writePolled(head),
            .pipe => try writePolled(head),
        };
        switch (std.posix.errno(rc)) {
            .SUCCESS => if (rc == 0) return else {
                _ = w.consume(@intCast(rc));
            },
            .INTR => {},
            .AGAIN => return,
            else => return error.WriteFailed,
        }
    }
}

/// Write out what `print` has buffered on the way out of a program that
/// is already ending with its own report (a panic, a failure that left
/// `main`, a fault): a write that fails is dropped, so the report still
/// comes.
fn flushQuietly() void {
    if (stdout_writer.*) |*w| flushOff(&w.interface) catch {};
}

/// `flushQuietly` in a fault's handler, which runs on the thread's
/// alternate signal stack (`AltStack`): here the writer runs in place,
/// never on the worker's stack (`flushOff`). Linux takes a thread whose
/// stack pointer is off that stack to be done with it, and puts the next
/// signal's frame at its top, over the handler's own frames. The output
/// lock is taken if it is free, and kept, so no idle worker writes the
/// same bytes (`stdoutRoom`); when it is not, its holder may be this
/// thread, and the bytes are written all the same. Uncounted for
/// preemption: the program ends.
fn flushInHandler() void {
    if (concurrent) _ = output_lock.tryLock();
    if (stdout_writer.*) |*w| w.interface.flush() catch {};
}

/// What the system's `write` gives: `isize` from the C library, `usize`
/// from Linux's system call.
const WriteResult = @TypeOf(std.posix.system.write(1, "", 0));

/// A write of at most `stdout_step` bytes of `head` to stdout once it
/// polls writable, a system call's result; 0 when it does not.
fn writePolled(head: []const u8) error{WriteFailed}!WriteResult {
    var fds = [1]std.posix.pollfd{.{ .fd = 1, .events = std.posix.POLL.OUT, .revents = 0 }};
    const n = std.posix.poll(&fds, 0) catch return error.WriteFailed;
    if (n == 0) return 0;
    if (fds[0].revents & std.posix.POLL.OUT == 0) return error.WriteFailed;
    return std.posix.system.write(1, head.ptr, @min(head.len, stdout_step.*));
}

/// One `print`: its pieces in order, the spaces between its arguments and
/// the newline that ends them included, as the emitter lists them
/// (`.{ "n =", " ", n, "\n" }`). The tuple holds every argument's value,
/// so all of them have run before a byte is written. Inlined, it is a
/// straight line: each run of text (`piecesOf`) copied into the buffer
/// at once, each value written by its writer (`outValue`).
pub inline fn print(pieces: anytype) void {
    const plan = comptime piecesOf(@TypeOf(pieces));
    comptime std.debug.assert(plan.len > 0 and plan[plan.len - 1] == .text);
    if (comptime piecesRunCode(@TypeOf(pieces))) return printRendered(pieces);
    lockOutput();
    defer unlockOutput();
    inline for (plan, 0..) |p, i| switch (p) {
        .text => |t| outText(t, i == plan.len - 1),
        .value => |f| outValue(pieces[f]),
    };
}

/// A `print` with a value whose printing may run the program's own code
/// (`printRunsCode`): its line rendered first, with no lock held, so
/// that what that code prints comes before it, whole, and no task holds
/// the output lock while the code runs or yields; then copied out under
/// the lock.
noinline fn printRendered(pieces: anytype) void {
    var stack: [rendered_stack]u8 = undefined;
    var line: Spill = .init(&stack);
    defer line.deinit();
    writeArgs(&line.writer, pieces) catch unreachable;
    lockOutput();
    defer unlockOutput();
    outLine(line.writer.buffered());
}

/// The bytes a rendered `print` or `warn` line takes on the stack before
/// it spills into a heap block.
const rendered_stack = 4096;

/// Whether one of the values of a `print` with pieces `P` may run the
/// program's own code as it is printed: one known at compile time too,
/// such as an object of constants whose type has its own `print`.
fn piecesRunCode(comptime P: type) bool {
    return typesRunCode(@typeInfo(P).@"struct".field_types, print_code_depth);
}

/// How many levels of types `printRunsCode` looks through.
const print_code_depth = 12;

/// Whether printing a `T` may run the program's own code: a `print`
/// method of the value or of anything it holds (`__rig_own_print`), or
/// one only run time knows of, behind an API object, a function or an
/// erased pointer it holds, or an error's fields. Past `depth` levels of
/// types it may. A `T` that holds itself is looked at once per level,
/// so the walk ends.
fn printRunsCode(comptime T: type, comptime depth: u8) bool {
    if (depth == 0) return true;
    return switch (@typeInfo(T)) {
        .@"struct" => |s| ownsApi(T, .own_print) or @hasDecl(T, "__rig_api_object") or
            (T == ErrorValue and error_glue != null) or typesRunCode(s.field_types, depth - 1),
        .@"union" => |u| ownsApi(T, .own_print) or typesRunCode(u.field_types, depth - 1),
        .@"enum" => ownsApi(T, .own_print),
        .pointer => |p| switch (@typeInfo(p.child)) {
            .@"opaque", .@"fn" => true,
            else => printRunsCode(p.child, depth - 1),
        },
        .optional => |o| printRunsCode(o.child, depth),
        .array => |a| printRunsCode(a.child, depth),
        .@"opaque" => true,
        else => false,
    };
}

fn typesRunCode(comptime types: []const type, comptime depth: u8) bool {
    for (types) |F| if (printRunsCode(F, depth)) return true;
    return false;
}

/// What one piece of `print`, `String(...)`, or `add` writes: text known
/// at compile time, or the value of the tuple's field at this index.
const Piece = union(enum) { text: []const u8, value: usize };

/// The pieces of the tuple type `P`, in order, with each run of text
/// joined into one. A field known at compile time whose bytes are too
/// (a string literal, an Int, a Bool) is text, written as `writeValue`
/// writes it at the top level.
fn piecesOf(comptime P: type) []const Piece {
    comptime {
        const s = @typeInfo(P).@"struct";
        const n = s.field_types.len;
        @setEvalBranchQuota(1000 + 20 * n);
        var texts: [n]?[]const u8 = undefined;
        for (s.field_types, s.field_attrs, &texts) |T, a, *t| {
            t.* = if (a.@"comptime") constantText(T, a.defaultValue(T).?) else null;
        }
        var out: [n]Piece = undefined;
        var count: usize = 0;
        var i: usize = 0;
        while (i < n) : (count += 1) {
            if (texts[i] == null) {
                out[count] = .{ .value = i };
                i += 1;
                continue;
            }
            const first = i;
            var bytes: usize = 0;
            while (i < n and texts[i] != null) : (i += 1) bytes += texts[i].?.len;
            out[count] = .{ .text = joined(bytes, texts[first..i]) };
        }
        const done = out[0..count].*;
        return &done;
    }
}

/// `parts` joined, `bytes` long in all.
fn joined(comptime bytes: usize, comptime parts: []const ?[]const u8) []const u8 {
    comptime {
        var buf: [bytes]u8 = undefined;
        var end: usize = 0;
        for (parts) |p| {
            @memcpy(buf[end..][0..p.?.len], p.?);
            end += p.?.len;
        }
        const done = buf;
        return &done;
    }
}

/// The bytes `writeValue` writes for `v` at the top level, when they are
/// known at compile time.
fn constantText(comptime T: type, comptime v: T) ?[]const u8 {
    if (comptime isStringView(T)) return if (textKnown(v)) v else null;
    return switch (@typeInfo(T)) {
        .int, .comptime_int => std.fmt.comptimePrint("{d}", .{v}),
        .bool => if (v) "true" else "false",
        else => null,
    };
}

/// Whether what the text `v` holds is known at compile time, as a
/// literal's is. An embedded file's is not: Zig knows where the assembler
/// places it (`Embed`), so a constant, a field's default, or a constructor's
/// field that names it is a compile-time value, but a byte of it is read
/// as the program runs. Zig says which by the type of a tuple of one:
/// its field is `comptime` only for a value it knows.
fn textKnown(comptime v: []const u8) bool {
    if (v.len == 0) return true;
    return @typeInfo(@TypeOf(.{v[0]})).@"struct".field_attrs[0].@"comptime";
}

/// The one place a failed write to stdout lands. A closed pipe (`prog |
/// head`) ends the program quietly with status 0, or by SIGPIPE once
/// `os.on_broken_pipe(.die)` has set `broken_pipe_dies`, unless a panic
/// is being reported or `rig test` has not finished (its verdict is lost,
/// so it is status 1); any other failure ends it with `error: stdout: <reason>` and
/// status 1. Either way it ends as a panic does: no drop, `defer`, or leak
/// check runs.
noinline fn stdoutFailed() noreturn {
    @branchHint(.cold);
    const err = (if (stdout_writer.*) |w| w.err else null) orelse error.InputOutput;
    if (err == error.BrokenPipe) dieOfBrokenPipe();
    if (pgo) writeProfile();
    if (err == error.BrokenPipe) {
        std.process.exit(if (panic_stage.load(.seq_cst) > 0 or running_tests.* or tests_failed.* > 0) 1 else 0);
    }
    var buf: [128]u8 = undefined;
    const ls = std.debug.lockStderr(&buf);
    ls.file_writer.interface.print("error: stdout: {s}\n", .{writeFailure(err)}) catch {};
    ls.file_writer.interface.flush() catch {};
    std.process.exit(1);
}

/// The one place a closed stdout pipe ends the program by SIGPIPE, for
/// `print` (`stdoutFailed`) and for a write or flush of `io.stdout()`
/// (`writeStandard`, `flushStandard`): nothing unless
/// `os.on_broken_pipe(.die)` has set `broken_pipe_dies`. A panic being
/// reported, or a `rig test` not finished, ends with status 1 instead,
/// as its report or verdict is lost.
fn dieOfBrokenPipe() void {
    if (comptime std.posix.Sigaction == void or !@hasField(std.posix.SIG, "PIPE")) return;
    if (!broken_pipe_dies.load(.seq_cst)) return;
    if (pgo) writeProfile();
    if (panic_stage.load(.seq_cst) > 0 or running_tests.* or tests_failed.* > 0) std.process.exit(1);
    endBy(.PIPE);
}

/// Why a write failed, as `error: stdout:` says it.
fn writeFailure(err: std.Io.File.Writer.Error) []const u8 {
    return switch (err) {
        error.NoSpaceLeft => "no space left on the device",
        error.DiskQuota => "disk quota exceeded",
        error.FileTooBig => "file too large",
        error.InputOutput => "input/output error",
        error.AccessDenied, error.PermissionDenied => "permission denied",
        error.NoDevice => "no such device",
        error.NotOpenForWriting => "not open for writing",
        else => @errorName(err),
    };
}

/// Text of a `print`, known at compile time, written by the one writer
/// of its length (`outFixed`).
inline fn outText(comptime text: []const u8, comptime ends_line: bool) void {
    outFixed(text.len, ends_line, text[0..text.len]);
}

/// Text of `n` bytes: copied into the buffer when it fits, and otherwise
/// written by `outBytes`. Text that ends a line goes through `outLine`
/// when stdout is a terminal.
noinline fn outFixed(comptime n: usize, comptime ends_line: bool, text: *const [n]u8) void {
    if (stdout_writer.*) |*sw| {
        const w = &sw.interface;
        if (!(ends_line and stdout_is_tty.*) and n <= w.buffer.len - w.end) {
            w.buffer[w.end..][0..n].* = text.*;
            w.end += n;
            return;
        }
    }
    if (ends_line) outLine(text) else outBytes(text);
}

/// Bytes of a `print`.
noinline fn outBytes(bytes: []const u8) void {
    stdout().writeAll(bytes) catch stdoutFailed();
}

/// The last text of a `print`, which ends its line: written, then
/// flushed when stdout is a terminal.
noinline fn outLine(text: []const u8) void {
    outBytes(text);
    if (stdout_is_tty.*) flush();
}

/// A write of a `file.File` of a standard stream (std/file.zig): to
/// stdout through `print`'s buffer, so the two stay in order, and
/// written out after each write when stdout is a terminal, as a `print`
/// is; to stderr after what `print` buffered is written out, as by
/// `warn`. The system's errno when the write fails, `.SUCCESS` when it
/// is done. Unlike `print`'s, a failure is the caller's: the bytes it
/// could not write are dropped, and the program goes on; but a closed
/// stdout pipe ends it by SIGPIPE once `os.on_broken_pipe(.die)` is set
/// (`dieOfBrokenPipe`).
pub fn writeStandard(fd: i64, bytes: []const u8) std.posix.E {
    lockOutput();
    defer unlockOutput();
    if (fd == 2) {
        flush();
        return writeAllTo(2, bytes);
    }
    const e = writeStdout(bytes);
    if (e == .PIPE) dieOfBrokenPipe();
    return e;
}

/// `bytes` into `print`'s buffer, under the output lock.
fn writeStdout(bytes: []const u8) std.posix.E {
    const w = stdout();
    if (bytes.len > w.buffer.len - w.end) {
        const e = drainStdout(w);
        if (e != .SUCCESS) return e;
        if (bytes.len > w.buffer.len) return writeAllTo(1, bytes);
    }
    @memcpy(w.buffer[w.end..][0..bytes.len], bytes);
    w.end += bytes.len;
    return if (stdout_is_tty.*) drainStdout(w) else .SUCCESS;
}

/// Write out what `print` has buffered, for `File.flush` of stdout: the
/// system's errno when the write fails, after which the buffer is empty.
/// A closed pipe ends the program as in `writeStandard`.
pub fn flushStandard() std.posix.E {
    lockOutput();
    defer unlockOutput();
    const e = if (stdout_writer.*) |*sw| drainStdout(&sw.interface) else .SUCCESS;
    if (e == .PIPE) dieOfBrokenPipe();
    return e;
}

/// Write `print`'s buffer to stdout and empty it, whether or not the
/// write succeeds.
fn drainStdout(w: *std.Io.Writer) std.posix.E {
    const e = writeAllTo(1, w.buffer[0..w.end]);
    w.end = 0;
    return e;
}

/// Write all of `bytes` to `fd`, retrying when a signal interrupts.
fn writeAllTo(fd: i32, bytes: []const u8) std.posix.E {
    var done: usize = 0;
    while (done < bytes.len) {
        const rc = std.posix.system.write(fd, bytes[done..].ptr, bytes.len - done);
        switch (std.posix.errno(rc)) {
            .SUCCESS => done += @intCast(rc),
            .INTR => {},
            else => |e| return e,
        }
    }
    return .SUCCESS;
}

/// A value of a `print`, as Rig writes it at the top level: text as its
/// bytes, anything else by the one writer of its type.
inline fn outValue(value: anytype) void {
    if (comptime isStringView(@TypeOf(value))) return outBytes(value);
    if (comptime isStringPlace(@TypeOf(value))) return outBytes(value.list.items);
    outValueOf(value);
}

noinline fn outValueOf(value: anytype) void {
    writeValue(stdout(), value, true) catch stdoutFailed();
}

/// `warn(a, b)`: the line `print` would write, rendered first with no
/// lock held, as `printRendered` renders one, then written to stderr in
/// one write after everything `print` has buffered. A write to stderr
/// that fails is dropped, and the program goes on: there is nowhere left
/// to report it.
pub noinline fn warn(pieces: anytype) void {
    var stack: [rendered_stack]u8 = undefined;
    var line: Spill = .init(&stack);
    defer line.deinit();
    writeArgs(&line.writer, pieces) catch unreachable;
    lockOutput();
    defer unlockOutput();
    flush();
    writeStderr(line.writer.buffered());
}

/// `bytes` written to stderr in one write, under the lock Zig's own
/// reports to stderr take.
fn writeStderr(bytes: []const u8) void {
    _ = std.debug.lockStderr(&.{});
    defer std.debug.unlockStderr();
    _ = writeAllTo(2, bytes);
}

/// The pieces of a `print`, written to `w`: what `warn` and `panic`
/// write.
fn writeArgs(w: *std.Io.Writer, pieces: anytype) std.Io.Writer.Error!void {
    const plan = comptime piecesOf(@TypeOf(pieces));
    inline for (plan) |p| switch (p) {
        .text => |t| try w.writeAll(t),
        .value => |f| try writeValue(w, pieces[f], true),
    };
}

/// A template whose slots are all known when the program compiles: its
/// pieces joined there into one constant (`piecesOf`), a `Static`.
pub inline fn fixedText(comptime pieces: anytype) []const u8 {
    const plan = comptime piecesOf(@TypeOf(pieces));
    comptime std.debug.assert(plan.len <= 1);
    return if (plan.len == 0) "" else comptime plan[0].text;
}

/// The value of a template's show slot, `{=e}`: written as a part of
/// another value is (`writeValue` not at the top), so text is quoted and
/// escaped and `none` shows.
pub fn Shown(comptime T: type) type {
    return struct {
        value: T,
        pub const __rig_shown = {};
    };
}

/// `{=e}`'s value, `v` (`Shown`).
pub inline fn showSlot(v: anytype) Shown(@TypeOf(v)) {
    return .{ .value = v };
}

/// A slot's format spec (SPEC "Format specs"), as the compiler reads it
/// from `{x:SPEC}` (`rig.FormatSpec`): a constant of the program. A width
/// or precision the program gives (`width_part`, `precision_part`) is
/// the slot's own (`Formatted`).
pub const SlotSpec = struct {
    fill: []const u8 = " ",
    alignment: enum { none, left, right, center } = .none,
    plus: bool = false,
    zero: bool = false,
    kind: enum { none, hex, upper_hex, octal, binary, exp } = .none,
    width: usize = 0,
    width_part: bool = false,
    precision: ?usize = null,
    precision_part: bool = false,
};

/// The value of a slot with a format spec, `{x:>8}`, its width and
/// precision with it: written as `writeSpec` writes it. `count` counts
/// the characters of the text a value that is no number writes, which a
/// width pads (`std/char.zig`'s `char_count`); `null` where none is
/// counted.
pub fn Formatted(comptime T: type, comptime spec: SlotSpec, comptime count: anytype) type {
    return struct {
        value: T,
        width: usize,
        precision: usize,
        pub const __rig_spec = spec;
        pub const __rig_count = count;
    };
}

/// `{x:SPEC}`'s value, `v`, with the width `w` and precision `p` the
/// program gives when the spec takes them (`Formatted`); a negative one
/// panics.
pub inline fn specSlot(comptime spec: SlotSpec, v: anytype, w: i64, p: i64, comptime count: anytype) Formatted(SpecStored(@TypeOf(v)), spec, count) {
    // One compare each: a negative size is past the cap as unsigned.
    if (spec.width_part and @as(u64, @bitCast(w)) > slot_size_max) slotSizeBad("width", w);
    if (spec.precision_part and @as(u64, @bitCast(p)) > slot_size_max) slotSizeBad("precision", p);
    return .{
        .value = v,
        .width = if (spec.width_part) @intCast(w) else spec.width,
        .precision = if (spec.precision_part) @intCast(p) else spec.precision orelse 0,
    };
}

/// What `Formatted` holds of a value of type `T`: a number known when the
/// program compiles as the `Int` or `Float` it is.
fn SpecStored(comptime T: type) type {
    return switch (T) {
        comptime_int => i64,
        comptime_float => f64,
        else => T,
    };
}

/// The largest run-time width or precision, as the largest one written
/// in digits (the checker's `FormatSpec.max_size`).
const slot_size_max = 1 << 20;

fn slotSizeBad(what: []const u8, n: i64) noreturn {
    @branchHint(.cold);
    if (n < 0) std.debug.panic("a slot's {s} is negative: {d}", .{ what, n });
    std.debug.panic("a slot's {s} is past {d}: {d}", .{ what, slot_size_max, n });
}

/// The number a slot with a format spec writes, past the address it is
/// written by (`printsByAddress`) and a show slot's wrapper, whose number
/// shows as it prints; any other value's type as it is.
fn SpecNumber(comptime T: type) type {
    switch (@typeInfo(T)) {
        .int, .float => return T,
        .pointer => |p| if (p.size == .one) return SpecNumber(p.child),
        .@"struct" => if (@hasDecl(T, "__rig_shown")) return SpecNumber(@FieldType(T, "value")),
        else => {},
    }
    return void;
}

fn specNumber(v: anytype) SpecNumber(@TypeOf(v)) {
    const T = @TypeOf(v);
    return switch (@typeInfo(T)) {
        .int, .float => v,
        .pointer => specNumber(v.*),
        else => specNumber(v.value),
    };
}

/// A slot's value under its format spec: an integer in its base, a Float
/// at its precision or with its exponent, each with its sign and padding;
/// any other value as `writeValue` writes it, padded to the width by its
/// characters.
fn writeSpec(w: *std.Io.Writer, f: anytype) std.Io.Writer.Error!void {
    const F = @TypeOf(f);
    const spec = F.__rig_spec;
    const N = SpecNumber(@TypeOf(f.value));
    switch (@typeInfo(N)) {
        .int => return writeIntSpec(w, specNumber(f.value), spec, f.width),
        .float => return writeFloatSpec(w, specNumber(f.value), spec, f.width, f.precision),
        else => {},
    }
    if (f.width == 0) return writeValue(w, f.value, true);
    if (comptime @TypeOf(F.__rig_count) == @TypeOf(null)) @compileError("rig: a padded slot's characters are not counted (compiler bug)");
    var stack: [rendered_stack]u8 = undefined;
    var out: Spill = .init(&stack);
    defer out.deinit();
    writeValue(&out.writer, f.value, true) catch oom();
    const text = out.writer.buffered();
    const chars: usize = if (asciiNoCr(text)) text.len else @intCast(F.__rig_count(text));
    try writePadded(w, spec, false, "", text, 0, "", chars, f.width);
}

/// Whether `text` is ASCII with no carriage return, so that each byte
/// is one character (a CR and the LF after it are one).
fn asciiNoCr(text: []const u8) bool {
    for (text) |c| if (c >= 0x80 or c == '\r') return false;
    return true;
}

/// An integer under spec `spec`: `-` or (with `+`) `+`, then its digits
/// in the spec's base, padded to `width`.
noinline fn writeIntSpec(w: *std.Io.Writer, v: anytype, comptime spec: SlotSpec, width: usize) std.Io.Writer.Error!void {
    const negative = @typeInfo(@TypeOf(v)).int.signedness == .signed and v < 0;
    // The digits at the buffer's end, with a byte before them for the
    // sign, so that a slot that needs no padding is one write.
    var buf: [130]u8 = undefined;
    var i = intDigits(&buf, @abs(v), spec.kind);
    const signed = negative or spec.plus;
    if (signed) {
        i -= 1;
        buf[i] = if (negative) '-' else '+';
    }
    const text = buf[i..];
    if (width <= text.len) return w.writeAll(text);
    const sign_len = @intFromBool(signed);
    try writePadded(w, spec, true, text[0..sign_len], text[sign_len..], 0, "", text.len, width);
}

/// The digits of `magnitude` in the base `kind` names, written at the
/// end of `buf`; the index of the first. Base 10 takes two digits a
/// step, and a power of two's base a shift and a mask per digit.
inline fn intDigits(buf: *[130]u8, magnitude: anytype, comptime kind: @FieldType(SlotSpec, "kind")) usize {
    const U = if (@bitSizeOf(@TypeOf(magnitude)) <= 64) u64 else u128;
    var rest: U = magnitude;
    var i: usize = buf.len;
    switch (kind) {
        .hex, .upper_hex, .octal, .binary => {
            const shift = switch (kind) {
                .hex, .upper_hex => 4,
                .octal => 3,
                else => 1,
            };
            const digits = if (kind == .upper_hex) "0123456789ABCDEF" else "0123456789abcdef";
            while (true) {
                i -= 1;
                buf[i] = digits[@intCast(rest & ((1 << shift) - 1))];
                rest >>= shift;
                if (rest == 0) break;
            }
        },
        else => {
            while (rest >= 100) {
                i -= 2;
                buf[i..][0..2].* = std.fmt.digits2(@intCast(rest % 100));
                rest /= 100;
            }
            if (rest >= 10) {
                i -= 2;
                buf[i..][0..2].* = std.fmt.digits2(@intCast(rest));
            } else {
                i -= 1;
                buf[i] = '0' + @as(u8, @intCast(rest));
            }
        },
    }
    return i;
}

/// The most digits a Float's precision writes; past them each digit is
/// a `0` (a binary64's exact value ends within 1074 places).
const float_spec_digits = 1100;

/// A Float under spec `spec`: its sign (`-`, or `+` with `+`), then its
/// digits: at `precision` places, rounded to the nearest (ties to even)
/// from its exact value, when the spec gives one; with an exponent for
/// `e`; else as `print` writes it. A NaN is `nan`, with no sign, and the
/// infinities `inf`.
noinline fn writeFloatSpec(w: *std.Io.Writer, v: anytype, comptime spec: SlotSpec, width: usize, precision: usize) std.Io.Writer.Error!void {
    const has_precision = spec.precision != null or spec.precision_part;
    const nan = std.math.isNan(v);
    const negative = !nan and std.math.signbit(v);
    const sign: []const u8 = if (negative) "-" else if (spec.plus and !nan) "+" else "";
    var buf: [float_spec_digits + 400]u8 = undefined;
    var body: []const u8 = undefined;
    var tail: []const u8 = "";
    var zeros: usize = 0;
    if (nan or std.math.isInf(v)) {
        body = if (nan) "nan" else "inf";
        // Zeros pad only digits: `nan` and `inf` take spaces.
        const spaced = comptime blk: {
            var plain = spec;
            plain.zero = false;
            break :blk plain;
        };
        return writePadded(w, spaced, true, sign, body, 0, "", sign.len + body.len, width);
    }
    const magnitude = @abs(v);
    if (spec.kind == .exp or has_precision) {
        const digits = if (has_precision) @min(precision, float_spec_digits) else null;
        const text = fp.render(&buf, magnitude, .{ .mode = if (spec.kind == .exp) .scientific else .decimal, .precision = digits }) catch unreachable;
        if (has_precision and precision > float_spec_digits) zeros = precision - float_spec_digits;
        if (spec.kind == .exp) {
            const e = std.mem.findScalar(u8, text, 'e').?;
            body = text[0..e];
            tail = text[e..];
        } else body = text;
    } else if (magnitude == 0) {
        body = floatText(&buf, false, "0", 1);
    } else {
        const d = fp.shortest(magnitude);
        var digits: [40]u8 = undefined;
        const shown = std.fmt.bufPrint(&digits, "{d}", .{d.m}) catch unreachable;
        body = floatText(&buf, false, shown, d.e + @as(i32, @intCast(shown.len)));
    }
    try writePadded(w, spec, true, sign, body, zeros, tail, sign.len + body.len + zeros + tail.len, width);
}

/// `sign`, `body`, `zeros` zeros, and `tail`, which hold `chars`
/// characters, padded to `width`: with zeros after the sign for the
/// spec's `0`, else with its fill on the side its align leaves (a
/// `number` to the left by default, any other value to the right; a
/// center's odd one to the right).
fn writePadded(w: *std.Io.Writer, comptime spec: SlotSpec, number: bool, sign: []const u8, body: []const u8, zeros: usize, tail: []const u8, chars: usize, width: usize) std.Io.Writer.Error!void {
    const gap = width -| chars;
    if (spec.zero) {
        try w.writeAll(sign);
        try w.splatByteAll('0', gap);
        try w.writeAll(body);
        try w.splatByteAll('0', zeros);
        return w.writeAll(tail);
    }
    const left = switch (spec.alignment) {
        .none => if (number) gap else 0,
        .left => 0,
        .right => gap,
        .center => gap / 2,
    };
    try writeFill(w, spec.fill, left);
    try w.writeAll(sign);
    try w.writeAll(body);
    try w.splatByteAll('0', zeros);
    try w.writeAll(tail);
    try writeFill(w, spec.fill, gap - left);
}

fn writeFill(w: *std.Io.Writer, comptime bytes: []const u8, n: usize) std.Io.Writer.Error!void {
    if (bytes.len == 1) return w.splatByteAll(bytes[0], n);
    for (0..n) |_| try w.writeAll(bytes);
}

/// The text of a template that a `?String` reads, a temporary of its
/// statement: written into the slot's own `stack` while it fits, and
/// into one heap block past it, which `__rig_drop` frees. The slot lives
/// in the caller's frame, so the view `bytes` gives lives until the
/// statement drops it. No String is made.
pub const TextBuf = struct {
    stack: [size]u8,
    heap: String,
    len: usize,

    pub const size = 256;

    /// Write `pieces` (as `String.of` takes them) into `slot`, mark it
    /// live, and give it.
    pub inline fn keep(slot: *TextBuf, live: *bool, pieces: anytype) *TextBuf {
        slot.fill(pieces);
        live.* = true;
        return slot;
    }

    /// Write `pieces` into the buffer.
    pub noinline fn fill(self: *TextBuf, pieces: anytype) void {
        var out: Spill = .init(&self.stack);
        writeArgs(&out.writer, pieces) catch unreachable;
        self.len = out.writer.end;
        self.heap = out.heap;
    }

    /// The text: in the stack, or in the heap block it spilled into.
    pub fn bytes(self: *const TextBuf) []const u8 {
        if (self.heap.list.capacity != 0) return self.heap.list.items.ptr[0..self.len];
        return self.stack[0..self.len];
    }

    pub fn __rig_drop(self: *TextBuf) void {
        self.heap.__rig_drop();
    }
};

/// A writer whose bytes go into a buffer on the stack until it is full,
/// then into `heap`, a String's block that grows as `add` grows one:
/// what a rendered `print` or `warn` line, an error's report, and
/// `String(...)` write their pieces into, each piece once. Its writes
/// fail only as allocation does, by panicking.
const Spill = struct {
    writer: std.Io.Writer,
    heap: String = .empty,

    fn init(stack: []u8) Spill {
        return .{ .writer = .{ .buffer = stack, .vtable = &.{
            .drain = drain,
            .flush = std.Io.Writer.noopFlush,
            .rebase = rebase,
        } } };
    }

    fn deinit(self: *Spill) void {
        self.heap.__rig_drop();
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        room(@fieldParentPtr("writer", w), std.Io.Writer.countSplat(data, splat));
        return w.writeSplat(data, splat);
    }

    fn rebase(w: *std.Io.Writer, _: usize, capacity: usize) std.Io.Writer.Error!void {
        room(@fieldParentPtr("writer", w), capacity);
    }

    /// Room for `n` more bytes in the writer's buffer: the bytes on the
    /// stack moved into a new heap block, or the block grown.
    fn room(self: *Spill, n: usize) void {
        const w = &self.writer;
        const l = &self.heap.list;
        const first = l.capacity == 0;
        l.items.len = if (first) 0 else w.end;
        String.growList(l, if (first) w.end +| n else n);
        if (first) String.copyFresh(l.items.ptr[0..w.end], w.buffer[0..w.end]);
        w.buffer = l.allocatedSlice();
    }

    /// The bytes written, as a String the caller owns in place of the
    /// Spill: the heap block, or, when they stayed on the stack, one
    /// block of their length.
    fn string(self: *Spill) String {
        const w = &self.writer;
        if (self.heap.list.capacity != 0) {
            self.heap.list.items.len = w.end;
            return self.heap;
        }
        if (w.end == 0) return .empty;
        var t: String = .empty;
        t.list.items = allocSlice(u8, w.end);
        t.list.capacity = w.end;
        String.copyFresh(t.list.items, w.buffered());
        return t;
    }
};

/// The root panic handler of every emitted program, for the runtime's
/// own panics (an index out of range, an overflow): `panic: msg` on
/// stderr after everything `print` has buffered, with Zig's stack trace
/// in a debug build, then the end of the program by `abort` (status
/// 134). It is the same event as a `panic(...)` (`fail`).
pub const panic = std.debug.FullPanic(panicAfterFlush);

/// How far into a panic the program is: 0 before one, 1 while it is
/// reported, 2 once a panic came while reporting it.
var panic_stage_var: std.atomic.Value(u8) = .init(0);
const panic_stage = split.cell(&panic_stage_var, "runtime.panic_stage");

/// This thread is the one reporting a panic, or a fault (`claimReport`).
threadlocal var panicking_here_var: bool = false;
inline fn panicking_here() *bool {
    return split.local(&panicking_here_var, "runtime.panicking_here");
}

/// What every panic does before its report: name the test it ended, if
/// one is running, with the count so far, and write out what `print`
/// has buffered. A second panic, while the first is reported, skips it.
/// A panic in another task while one, or a fault (`claimReport`), is
/// reported waits for the program to end with the first report.
fn beginPanic() void {
    if (concurrent and !panicking_here().*) {
        // A panic once, which ends the program: uncounted for preemption.
        if (panic_stage.cmpxchgStrong(0, 1, .seq_cst, .seq_cst) != null) awaitOtherPanic();
        panicking_here().* = true;
    } else {
        const stage = panic_stage.load(.seq_cst);
        if (stage > 0) {
            if (stage > 1) std.process.abort();
            panic_stage.store(2, .seq_cst);
            return;
        }
        panic_stage.store(1, .seq_cst);
    }
    // Output another task is writing now is left unwritten, rather than
    // wait on it from a panic. Uncounted for preemption: the program ends.
    if (concurrent and !output_lock.tryLock()) return;
    if (current_test.*) |t| {
        stdout().print("FAIL  {f}: panicked\n", .{t}) catch {};
        stdout().print("{d} passed, {d} failed\n", .{ tests_passed.*, tests_failed.* + 1 }) catch {};
        printSeed(stdout());
    }
    flushQuietly();
}

/// Wait, in a task that panicked while another task's panic is reported,
/// for that report to end the program.
fn awaitOtherPanic() noreturn {
    @branchHint(.cold);
    while (true) io().sleep(.fromSeconds(1), .awake) catch {};
}

/// The isolate a panic here stops at: the running task's nearest, unless
/// it is stopping one already. None outside the scheduler, so a program
/// that isolates nothing ends at a panic as ever.
fn panicBoundary() ?*tasks.Isolate {
    if (!scheduled) return null;
    const state = task();
    if (state.unwinding) return null;
    return state.isolate;
}

/// Write what `print` has buffered before a panic's report, as a panic
/// that ends the program does.
fn flushForPanic() void {
    // Uncounted for preemption: a panic that ends the program.
    if (concurrent and !output_lock.tryLock()) return;
    flushQuietly();
    if (concurrent) output_lock.unlock(io());
}

/// A task this one waited for, or dropped, panicked: the panic passes to
/// this task's nearest isolate, or, with none, ends the program.
pub fn passPanic() noreturn {
    @branchHint(.cold);
    passPanicFrom("a task this one waited for panicked");
}

/// A panic elsewhere passes to this task, as `passPanic`: `what` says
/// where it came from, when it ends the program.
pub fn passPanicFrom(what: []const u8) noreturn {
    @branchHint(.cold);
    if (!panicEnds()) stopPanic();
    panicAfterFlush(what, @returnAddress());
}

/// Whether a panic here ends the program: it stops at no actor's runner
/// and no isolate.
pub fn panicEnds() bool {
    return !tasks.panicStops() and panicBoundary() == null;
}

/// A panic, once reported, stops where it can: every actor the running
/// fiber runs a method of dies (`tasks.actorsDie`), and the panic stops
/// at the runner the fiber is, or else at its nearest isolate
/// (`tasks.panicked`). With neither, this returns, and the program ends.
/// The tasks the fiber runs inline end first, one level at a time, up to
/// one that began the isolate (`tasks.endInlineLevels`).
fn stopPanic() void {
    tasks.endInlineLevels();
    if (tasks.actorsDie()) {
        resetTo(null);
        leaveFrames();
        sched.abandonDetached();
    }
    if (panicBoundary()) |iso| tasks.panicked(iso);
}

fn panicAfterFlush(msg: []const u8, first_trace_addr: ?usize) noreturn {
    @branchHint(.cold);
    panicWith(msg, writePanic, first_trace_addr orelse @returnAddress());
}

fn writeText(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    try w.writeAll(text);
}

fn writePanic(w: *std.Io.Writer, msg: []const u8) std.Io.Writer.Error!void {
    try w.print("panic: {s}\n", .{msg});
}

/// `panic(a, b)`: the report `file.rig:L:C: panic: ` and the line `print`
/// would write (the emitter puts the location in the first piece), on
/// stderr after everything `print` has buffered; then the end of the
/// program by `abort` (status 134). No drop, `defer`, or leak check
/// runs. It is the same event as a runtime panic (`panicAfterFlush`).
pub noinline fn fail(pieces: anytype) noreturn {
    @branchHint(.cold);
    panicWith(pieces, writeArgs, if (comptime panic_traced) @returnAddress() else null);
}

/// Every panic: its report, `write(w, what)`, on stderr after what
/// `print` has buffered, with its trace in a debug build; then it stops
/// at an actor's runner or an isolate (`stopPanic`), or ends the program
/// by `abort` (status 134). The report is rendered first, with no lock
/// held, since a value's own `print` method may run in it, as `warn`
/// renders a line. A panic that ends the program takes the report before
/// its actors die: an actor's death answers the calls queued on it, and a
/// caller that panics at that answer, on another worker, must not be the
/// one reported. `trace` is where the Zig trace `RIG_ZIG_TRACE=1` asks
/// for starts.
fn panicWith(what: anytype, comptime write: anytype, trace: ?usize) noreturn {
    if (scheduled) sched.panicOnFiberStack(panicWith, .{ what, write, trace });
    if (comptime panic_traced) if (panics.here()) return panicWhileShown();
    const ends = if (comptime printRunsCode(@TypeOf(what), print_code_depth)) rendered: {
        var stack: [rendered_stack]u8 = undefined;
        var report: Spill = .init(&stack);
        defer report.deinit();
        write(&report.writer, what) catch unreachable;
        break :rendered reportPanic(report.writer.buffered(), writeText);
    } else reportPanic(what, write);
    // The trace names the Rig place of each frame (`writePanicTrace`).
    // Only the unwinder that cannot fault walks it: the program runs on a
    // stack the runtime maps (`onOwnStack`), which the other one faults
    // on. A stripped build (`rig build --strip`) and a release build
    // have no lines to name, and compile none of this.
    if (comptime panic_traced) {
        if ((!ends or panic_stage.load(.seq_cst) == 1) and !panics.broken.load(.seq_cst)) {
            var stack: [512]u8 = undefined;
            var text: Spill = .init(&stack);
            defer text.deinit();
            writePanicTrace(&text.writer);
            writeStderrLocked(text.writer.buffered());
            if (panics.zig_trace) std.debug.dumpCurrentStackTrace(.{ .first_address = trace });
        }
        panics.letGo();
    }
    stopPanic();
    std.process.abort();
}

/// A panic raised by showing another (`Panics`): reading the program's
/// debug information, say, when it is damaged. The first panic goes on
/// where it would have, without the rest of its trace, and no later one
/// has a trace.
fn panicWhileShown() noreturn {
    panics.broken.store(true, .seq_cst);
    writeStderrLocked("  (no trace: reading the program's debug information failed)\n");
    panics.letGo();
    stopPanic();
    std.process.abort();
}

/// `text`, a panic's trace, on stderr under the lock Zig's own reports
/// take, written on the worker's stack as the report is (`reportPanic`).
fn writeStderrLocked(text: []const u8) void {
    if (text.len == 0) return;
    const Write = struct {
        fn run(t: []const u8) void {
            var buf: [1024]u8 = undefined;
            const ls = std.debug.lockStderr(&buf);
            defer std.debug.unlockStderr();
            ls.file_writer.interface.writeAll(t) catch {};
            ls.file_writer.interface.flush() catch {};
        }
    };
    if (scheduled) sched.onWorkerStack(Write.run, .{text}) else Write.run(text);
}

/// A panic's report, `write(w, what)`, on stderr after what `print` has
/// buffered, under the lock Zig's own reports take; whether the panic
/// ends the program (`panicEnds`). A build that shows a panic's frames
/// returns with `panics.lock` held, for the trace to follow the report.
fn reportPanic(what: anytype, comptime write: anytype) bool {
    const ends = panicEnds();
    if (ends) beginPanic() else flushForPanic();
    if (comptime panic_traced) panics.take();
    // The report itself on the worker's stack (`sched.onWorkerStack`):
    // `what` is text, or a value whose writing runs no program code
    // (`panicWith` renders one that does first, on the task's stack).
    const Report = struct {
        fn run(w: @TypeOf(what)) void {
            var buf: [1024]u8 = undefined;
            const ls = std.debug.lockStderr(&buf);
            defer std.debug.unlockStderr();
            write(&ls.file_writer.interface, w) catch {};
            ls.file_writer.interface.flush() catch {};
        }
    };
    if (scheduled) sched.onWorkerStack(Report.run, .{what}) else Report.run(what);
    return ends;
}

// Tests. `rig test` builds a driver whose `main` calls `runTests` with
// the `__rig_tests` table of every module. Each test runs in order; it
// fails when it returns an error, gives `false` (`testFalse`), or (in
// Debug builds) leaks. A panic ends the run, naming the test that
// panicked.

/// One `test "name"` block.
pub const Test = struct {
    name: []const u8,
    /// The test's body, given the slot a failure's fields go in.
    func: *const fn (out: ErrSlot) anyerror!void,
};

/// The tests of one module; `module` is empty for the root module.
pub const TestModule = struct {
    module: []const u8,
    tests: []const Test,
};

const TestName = struct {
    module: []const u8,
    name: []const u8,

    pub fn format(self: TestName, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("test \"{f}\"", .{std.zig.fmtString(self.name)});
        if (self.module.len > 0) try w.print(" ({s})", .{self.module});
    }
};

var current_test_var: ?TestName = null;
const current_test = split.cell(&current_test_var, "runtime.current_test");

/// What the running test reports for the `false` that fails it.
var test_false_var: ?[]const u8 = null;
const test_false = split.cell(&test_false_var, "runtime.test_false");

/// The running test gave `false`, from its last line or a `return`:
/// it fails, reporting `report` (`t == "a" is false`).
pub fn testFalse(report: []const u8) void {
    test_false.* = report;
}

/// An error as a program names it: `Set.name`, the last two parts of
/// the name the emitter gives it (`Set.name`, or `module.Set.name`
/// outside the root module), and a module's set named `Error` with the
/// module's last part before it, `file.Error.not_found`.
pub fn errorShown(err: anyerror) []const u8 {
    const full = @errorName(err);
    const dot = std.mem.findScalarLast(u8, full, '.') orelse return full;
    const set = std.mem.findScalarLast(u8, full[0..dot], '.') orelse return full;
    if (!std.mem.eql(u8, full[set + 1 .. dot], "Error")) return full[set + 1 ..];
    const begin = if (std.mem.findScalarLast(u8, full[0..set], '.')) |d| d + 1 else 0;
    return full[begin..];
}

test "errorShown: a set's name and the member, and a module's Error through the module" {
    try std.testing.expectEqualStrings("Job.late", errorShown(error.@"Job.late"));
    try std.testing.expectEqualStrings("Job.late", errorShown(error.@"lib.Job.late"));
    try std.testing.expectEqualStrings("Error.late", errorShown(error.@"Error.late"));
    try std.testing.expectEqualStrings("lib.Error.late", errorShown(error.@"lib.Error.late"));
    try std.testing.expectEqualStrings("file.Error.not_found", errorShown(error.@"std.file.Error.not_found"));
    try std.testing.expectEqualStrings("Overflow", errorShown(error.Overflow));
}

/// Run every test, reporting each on stdout; exit 1 if any failed.
pub fn runTests(modules: []const TestModule) void {
    onOwnStack(runTestsHere, .{modules});
}

/// The tests `runTests` has passed and failed so far, which a panic
/// reports.
var tests_passed_var: usize = 0;
const tests_passed = split.cell(&tests_passed_var, "runtime.tests_passed");
var tests_failed_var: usize = 0;
const tests_failed = split.cell(&tests_failed_var, "runtime.tests_failed");

/// Whether `runTests` is between its first test and its summary: a closed
/// stdout then ends the run before the verdict is known.
var running_tests_var = false;
const running_tests = split.cell(&running_tests_var, "runtime.running_tests");

fn runTestsHere(modules: []const TestModule) void {
    const w = stdout();
    running_tests.* = true;
    var leaked = false;
    for (modules) |m| for (m.tests) |t| {
        const name: TestName = .{ .module = m.module, .name = t.name };
        current_test.* = name;
        const before = usage();
        test_false.* = null;
        var slot: ErrData = undefined;
        const result = t.func(failSlot(&slot));
        current_test.* = null;
        flush();
        if (result) |_| {
            if (test_false.*) |report| {
                w.print("FAIL  {f}: {s}\n", .{ name, report }) catch {};
                tests_failed.* += 1;
            } else if (reportLeaks(before)) {
                w.print("FAIL  {f}: memory leak\n", .{name}) catch {};
                tests_failed.* += 1;
                leaked = true;
            } else {
                w.print("ok    {f}\n", .{name}) catch {};
                tests_passed.* += 1;
            }
        } else |err| {
            // A failure is shown with its fields, which are then dropped.
            w.print("FAIL  {f}: ", .{name}) catch {};
            if (error_glue) |g| g.print(err, &slot, w) catch {} else w.writeAll(errorShown(err)) catch {};
            w.writeAll("\n") catch {};
            writeFailureTrace(w, @errorReturnTrace());
            dropErrorData(err, &slot);
            tests_failed.* += 1;
        }
        flush();
    };
    running_tests.* = false;
    w.print("{d} passed, {d} failed\n", .{ tests_passed.*, tests_failed.* }) catch {};
    if (tests_failed.* > 0) printSeed(w);
    flush();
    releaseProcess();
    // Built with `RIG_LEAK_TRACE`, what the leaking tests left is still
    // live, and each allocation is shown with its trace, as `finish`
    // shows a program's.
    if (leak_trace and leaked) _ = trace_allocator.deinit();
    if (tests_failed.* > 0) std.process.exit(1);
}

/// After failing tests, the seed of a deterministic run: with it, the
/// tests run the same way again.
fn printSeed(w: *std.Io.Writer) void {
    if (!sched.deterministic.*) return;
    w.print("seed {d}: `rig test --seed={d}` runs these tests the same way again\n", .{ sched.seed_value.*, sched.seed_value.* }) catch {};
}

/// `?String`: a string literal (`*const [N:0]u8`) or a `?String` slice. An
/// array of bytes held by pointer is a list of numbers.
fn isStringView(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .slice => p.child == u8,
            .one => switch (@typeInfo(p.child)) {
                .array => |a| a.child == u8 and a.sentinel_ptr != null,
                else => false,
            },
            else => false,
        },
        else => false,
    };
}

/// A String read where it is, by address (`*String`, `*const String`).
fn isStringPlace(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .one and p.child == String,
        else => false,
    };
}

/// The Rig name of a declared type: `main.Wrap(i64)` is `Wrap`.
fn rigTypeName(comptime T: type) []const u8 {
    const full = @typeName(T);
    const end = comptime std.mem.findScalar(u8, full, '(') orelse full.len;
    const begin = comptime if (std.mem.findScalarLast(u8, full[0..end], '.')) |d| d + 1 else 0;
    return rigName(full[begin..end]);
}

/// The Rig name of a Zig name the emitter wrote (`names.rigName`).
pub const rigName = @import("names.zig").rigName;

/// Values nested deeper than this print as `...`: a structure that
/// reaches itself through handles would otherwise print forever.
const max_print_depth = 64;

/// A value as Rig writes it: text as its bytes at the top level, and
/// quoted and escaped inside other values (`writeQuoted`); a float in
/// its shortest form (`writeFloat`), `none` for an absent optional,
/// `Name(field: v)` for an object, `.variant` / `.variant(field: v)` for
/// an enum, `[a, b]` for arrays and Lists, and `{k: v}` and `{k}` for a
/// Map and a Set (`writeMap`, `writeSet`). A shared handle, a box, or
/// an API object prints its value as the value prints in its place, a
/// function `<fun>`. `top` is the one flag that
/// changes how a value is written: text at the top level is written as
/// is, and quoted everywhere else.
fn writeValue(w: *std.Io.Writer, value: anytype, top: bool) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    // A template's show slot, `{=e}`: the value as a part of another.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__rig_shown")) return writeValue(w, value.value, false);
    // A slot with a format spec, `{x:>8}`.
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "__rig_spec")) return writeSpec(w, value);
    if (comptime ownsApi(T, .own_print)) {
        var out: Printer = .{ .w = w };
        T.__rig_own_print(&value, &out);
        if (out.failed) return error.WriteFailed;
        return;
    }
    if (comptime isStringView(T)) {
        return if (top) w.writeAll(value) else writeQuoted(w, value);
    }
    if (comptime isOptStruct(T)) return if (some(value)) |v| writeValue(w, v, top) else w.writeAll("none");
    switch (@typeInfo(T)) {
        .int, .comptime_int => return w.print("{d}", .{value}),
        .float => return writeFloat(w, value),
        .comptime_float => return writeFloat(w, @as(f64, value)),
        .bool => return w.writeAll(if (value) "true" else "false"),
        .@"fn" => return w.writeAll("<fun>"),
        .@"struct" => {
            if (@hasDecl(T, "__rig_box")) return writeValue(w, value.value.*, top);
            // An API object prints its hidden value as that value prints
            // in its place, as a box does.
            if (@hasDecl(T, "__rig_api_object")) return value.__rig_print(w, top);
            if (@hasDecl(T, "__rig_string")) return writeValue(w, value.list.items, top);
            // A mask prints as the array of its lanes, as a vector does.
            if (@hasDecl(T, "__rig_mask")) return writeValue(w, maskArray(value), top);
        },
        .optional => return if (value) |v| writeValue(w, v, top) else w.writeAll("none"),
        .pointer => |p| {
            if (comptime isShared(T)) {
                // A Cell many tasks change is read as its `get` reads it,
                // and printed as any Cell is.
                if (comptime synchronized(@FieldType(p.child, "value"))) {
                    // A channel and an actor show nothing of what they
                    // hold, as a function shows no code.
                    if (comptime @hasDecl(@FieldType(p.child, "value"), "__rig_chan")) return w.writeAll("<chan>");
                    if (comptime @hasDecl(@FieldType(p.child, "value"), "__rig_actor")) return w.writeAll("<actor>");
                    // An object of word Cells prints as any object does.
                    if (comptime @hasDecl(@FieldType(p.child, "value"), decl(.synced))) return writeValue(w, value.value, top);
                    try w.writeAll("Cell(value: ");
                    try writeValue(w, value.value.get(), false);
                    return w.writeAll(")");
                }
                return writeValue(w, value.value, top);
            }
            if (@typeInfo(p.child) == .@"fn") return w.writeAll("<fun>");
            if (p.size != .slice) return writeValue(w, value.*, top);
        },
        .@"enum" => return if (comptime @hasDecl(T, decl(.symbol)))
            w.print(":{s}", .{T.text(value)})
        else
            w.print(".{s}", .{rigName(@tagName(value))}),
        .error_set => return w.writeAll(errorShown(value)),
        else => {},
    }
    const t = task();
    if (t.print_depth >= max_print_depth) return w.writeAll("...");
    t.print_depth += 1;
    defer t.print_depth -= 1;
    switch (@typeInfo(T)) {
        .pointer, .array => try writeList(w, value),
        // A vector prints as the array of its lanes.
        .vector => |v| try writeList(w, @as([v.len]v.child, value)),
        .@"union" => switch (value) {
            inline else => |payload, tag| {
                try w.print(".{s}", .{rigName(@tagName(tag))});
                const P = @TypeOf(payload);
                if (P == void) return;
                try w.writeAll("(");
                try writeFields(w, payload);
                try w.writeAll(")");
            },
        },
        .@"struct" => {
            if (@hasDecl(T, "__rig_print")) return value.__rig_print(w);
            if (comptime isBuiltin(T, "Map[") or isBuiltin(T, "HashMap[")) return writeMap(w, value);
            if (comptime isBuiltin(T, "Set[") or isBuiltin(T, "HashSet[")) return writeSet(w, value);
            try w.print("{s}(", .{rigTypeName(T)});
            try writeFields(w, value);
            try w.writeAll(")");
        },
        else => try w.print("{any}", .{value}),
    }
}

/// Text inside another value: in double quotes, escaped so that it reads
/// back as a Rig string literal of the same bytes, and so that no byte
/// of it moves the cursor, rings, or reorders what a terminal shows.
/// `"` and `\` take a backslash; a newline, tab, and carriage return are
/// `\n`, `\t`, `\r`; any other control byte (C0 and DEL) and every byte
/// of invalid UTF-8 is `\xHH`; a C1 control (U+0080 to U+009F) and a
/// bidirectional control (U+061C, U+200E, U+200F, U+202A to U+202E,
/// U+2066 to U+2069) is `\u{h}`. Every other character is written as is.
noinline fn writeQuoted(w: *std.Io.Writer, bytes: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    var run: usize = 0;
    var i: usize = 0;
    while (i < bytes.len) {
        const b = bytes[i];
        if (b >= 0x20 and b < 0x7f and b != '"' and b != '\\') {
            i += 1;
            continue;
        }
        var rune: ?u21 = null;
        var seq: usize = 1;
        if (b >= 0x80) {
            const n = std.unicode.utf8ByteSequenceLength(b) catch 0;
            if (n > 1 and i + n <= bytes.len) {
                if (std.unicode.utf8Decode(bytes[i..][0..n])) |r| {
                    rune = r;
                    seq = n;
                } else |_| {}
            }
            if (rune) |r| if (!escapedRune(r)) {
                i += seq;
                continue;
            };
        }
        try w.writeAll(bytes[run..i]);
        if (rune) |r| {
            try w.print("\\u{{{x}}}", .{r});
        } else switch (b) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            '\r' => try w.writeAll("\\r"),
            else => try w.print("\\x{x:0>2}", .{b}),
        }
        i += seq;
        run = i;
    }
    try w.writeAll(bytes[run..]);
    try w.writeByte('"');
}

/// A character `writeQuoted` writes as `\u{h}`: a C1 control, or a
/// bidirectional control, which reorders the text a terminal shows.
fn escapedRune(r: u21) bool {
    return switch (r) {
        0x80...0x9f, 0x061c, 0x200e, 0x200f, 0x202a...0x202e, 0x2066...0x2069 => true,
        else => false,
    };
}

/// A float as Rig writes it, which reads back as a Rig literal of the
/// same value: the shortest digits that do (`fp.shortest`, Zig's coming
/// `std.fmt.float`), laid out by Rig (`floatText`). A NaN is `nan`, the
/// infinities `inf` and `-inf`.
fn writeFloat(w: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    // A NaN's sign bit differs by platform and means nothing.
    if (std.math.isNan(value)) return w.writeAll("nan");
    if (std.math.isInf(value)) return w.writeAll(if (value < 0) "-inf" else "inf");
    var buf: [64]u8 = undefined;
    const negative = std.math.signbit(value);
    if (value == 0) return w.writeAll(floatText(&buf, negative, "0", 1));
    const d = fp.shortest(value);
    var digits: [40]u8 = undefined;
    const shown = std.fmt.bufPrint(&digits, "{d}", .{d.m}) catch unreachable;
    try w.writeAll(floatText(&buf, negative, shown, d.e + @as(i32, @intCast(shown.len))));
}

/// `writeFloat`'s layout of the shortest `digits` (no trailing zero, or
/// the one digit `0`), the value being 0.`digits` times ten to the `n`.
/// From 1e-6 up to below 1e21 it is written in decimal, with a point and
/// at least one digit after it (`1.0`, `0.001`, `123.5`); any other is
/// the digits with an exponent (`1e21`, `1.5e300`, `-2.5e-7`). Zero
/// keeps its sign, `-0.0`.
noinline fn floatText(buf: []u8, negative: bool, digits: []const u8, n: i32) []const u8 {
    var out = std.Io.Writer.fixed(buf);
    const k: i32 = @intCast(digits.len);
    if (negative) out.writeByte('-') catch unreachable;
    if (k <= n and n <= 21) {
        out.writeAll(digits) catch unreachable;
        out.splatByteAll('0', @intCast(n - k)) catch unreachable;
        out.writeAll(".0") catch unreachable;
    } else if (0 < n and n <= 21) {
        const point: usize = @intCast(n);
        out.print("{s}.{s}", .{ digits[0..point], digits[point..] }) catch unreachable;
    } else if (-6 < n and n <= 0) {
        out.writeAll("0.") catch unreachable;
        out.splatByteAll('0', @intCast(-n)) catch unreachable;
        out.writeAll(digits) catch unreachable;
    } else {
        out.writeAll(digits[0..1]) catch unreachable;
        if (k > 1) out.print(".{s}", .{digits[1..]}) catch unreachable;
        out.print("e{d}", .{n - 1}) catch unreachable;
    }
    return out.buffered();
}

/// `fp.shortest`'s digits and power of ten, against `fp.render`'s
/// shortest scientific text of the same float: its digits without the
/// point, and its exponent less the digits after the point.
fn expectShortestAsRender(f: anytype) !void {
    const d = fp.shortest(f);
    var buf: [64]u8 = undefined;
    const text = try fp.render(&buf, @abs(f), .{});
    const e_at = std.mem.findScalar(u8, text, 'e').?;
    var m: u128 = 0;
    var n: i32 = 0;
    for (text[0..e_at]) |c| if (c != '.') {
        m = m * 10 + (c - '0');
        n += 1;
    };
    const e = try std.fmt.parseInt(i32, text[e_at + 1 ..], 10) - (n - 1);
    try std.testing.expectEqual(m, @as(u128, d.m));
    try std.testing.expectEqual(e, d.e);
    try std.testing.expect(d.m % 10 != 0);
}

test "fp.shortest: the digits render shows, at the edges of each float type" {
    const cases = .{
        .{ @as(f64, 5e-324), 5, -324 }, // the least subnormal
        .{ @as(f64, 2.2250738585072014e-308), 22250738585072014, -324 }, // the least normal
        .{ std.math.floatMax(f64), 17976931348623157, 292 },
        .{ @as(f64, 100.0), 1, 2 }, // trailing zeros go to the exponent
        .{ @as(f64, 0.1), 1, -1 },
        .{ @as(f64, -1.5), 15, -1 }, // the sign is not the digits'
        .{ @as(f64, 9007199254740992.0), 9007199254740992, 0 },
        .{ @as(f32, 1e-45), 1, -45 },
        .{ std.math.floatMin(f32), 11754944, -45 },
        .{ std.math.floatMax(f32), 34028235, 31 },
        .{ @as(f32, 0.1), 1, -1 },
        .{ @as(f16, 6e-8), 6, -8 },
        .{ std.math.floatMax(f16), 655, 2 }, // 65504, whose neighbours are 32 apart
        .{ @as(f80, 1.0), 1, 0 },
        .{ @as(f128, 1.0), 1, 0 },
    };
    inline for (cases) |c| {
        const d = fp.shortest(c[0]);
        try std.testing.expectEqual(@as(u128, c[1]), @as(u128, d.m));
        try std.testing.expectEqual(@as(i32, c[2]), d.e);
        try expectShortestAsRender(c[0]);
    }
    inline for (.{ f16, f32, f64, f80, f128 }) |F| {
        try expectShortestAsRender(std.math.floatTrueMin(F));
        try expectShortestAsRender(std.math.floatMin(F));
        try expectShortestAsRender(std.math.floatMax(F));
        try expectShortestAsRender(-std.math.floatMax(F));
        // Random finite, nonzero bit patterns, every float type.
        const U = @Int(.unsigned, @bitSizeOf(F));
        var prng: std.Random.DefaultPrng = .init(0x5eed);
        var k: usize = 0;
        while (k < 20000) {
            var u = prng.random().int(U);
            // f80's explicit integer bit set exactly when its exponent is not 0.
            if (F == f80) u = if ((u >> 64) & 0x7fff != 0) u | (1 << 63) else u & ~@as(U, 1 << 63);
            const f: F = @bitCast(u);
            if (!std.math.isFinite(f) or f == 0) continue;
            try expectShortestAsRender(f);
            k += 1;
        }
    }
}

fn writeFields(w: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    inline for (@typeInfo(@TypeOf(value)).@"struct".field_names, 0..) |f, i| {
        if (i > 0) try w.writeAll(", ");
        try w.print("{s}: ", .{rigName(f)});
        try writeValue(w, @field(value, f), false);
    }
}

/// Whether `T` is the built-in type of std/prelude.rig whose
/// recorded spelling (`__rig_name`) starts `head`, `"Map["` or `"Set["`.
fn isBuiltin(comptime T: type, comptime head: []const u8) bool {
    if (!@hasDecl(T, decl(.name))) return false;
    const name = T.__rig_name;
    return std.mem.eql(u8, name.module, "std.prelude") and std.mem.eql(u8, name.name[0], head);
}

/// A Map as `{"a": 1, "b": 2}`: each entry it holds, in the order its
/// key was first put in (a HashMap's in its table's order), its key and
/// value each as an element of a List prints; `{}` when empty. Its
/// entries are its table's, `t` (`ordered.zig`, `unordered.zig`), which
/// says which are live.
fn writeMap(w: *std.Io.Writer, map: anytype) std.Io.Writer.Error!void {
    try w.writeAll("{");
    var n: usize = 0;
    for (0..map.t.walkEnd()) |j| if (map.t.isLive(j)) {
        const e = map.t.entryAt(j);
        if (n > 0) try w.writeAll(", ");
        try writeValue(w, e.key, false);
        try w.writeAll(": ");
        try writeValue(w, e.value, false);
        n += 1;
    };
    try w.writeAll("}");
}

/// A Set as `{1, 2}`: each key it holds, in the order it was first
/// added (a HashSet's in its table's order), as an element of a List
/// prints; `{}` when empty.
fn writeSet(w: *std.Io.Writer, set: anytype) std.Io.Writer.Error!void {
    try w.writeAll("{");
    var n: usize = 0;
    for (0..set.t.walkEnd()) |j| if (set.t.isLive(j)) {
        if (n > 0) try w.writeAll(", ");
        try writeValue(w, set.t.entryAt(j).key, false);
        n += 1;
    };
    try w.writeAll("}");
}

pub fn writeList(w: *std.Io.Writer, items: anytype) std.Io.Writer.Error!void {
    try w.writeAll("[");
    for (items, 0..) |x, i| {
        if (i > 0) try w.writeAll(", ");
        try writeValue(w, x, false);
    }
    try w.writeAll("]");
}

// -----------------------------------------------------------------------------
// Tests
// -----------------------------------------------------------------------------

const testing = std.testing;

// The tests allocate through `defaultAllocator`, like emitted programs;
// `expectNoLeaks` checks that everything since `before` was freed.

fn expectNoLeaks(before: Usage) !void {
    try testing.expectEqual(before, usage());
}

const Counter = struct {
    drops: *usize,
    pub fn __rig_drop(self: *Counter) void {
        self.drops.* += 1;
    }
};

/// Records the order values are dropped in.
const DropOrder = struct {
    log: *[16]u8,
    n: *usize,
    id: u8,
    pub fn __rig_drop(self: *DropOrder) void {
        self.log[self.n.*] = self.id;
        self.n.* += 1;
    }
};

test "addProven: the sum at and near both ends of Int, the assertion on or off" {
    const max = std.math.maxInt(Int);
    const min = std.math.minInt(Int);
    const cases = [_][3]Int{ .{ 2, 3, 5 }, .{ max - 1, 1, max }, .{ min + 1, -1, min }, .{ max, min, -1 }, .{ 0, max, max }, .{ min, 0, min }, .{ -7, 7, 0 } };
    for (cases) |c| {
        try testing.expectEqual(c[2], addProven(c[0], c[1]));
        try testing.expectEqual(c[2], addIf(c[0], c[1], true));
    }
}

test "bytesEql: every length to 200, every alignment, a difference at every byte" {
    var a: [264]u8 = undefined;
    var b: [264]u8 = undefined;
    for (&a, 0..) |*c, i| c.* = @truncate(i *% 31 +% 5);
    for (0..200) |n| for (0..8) |oa| for (0..8) |ob| {
        @memcpy(b[ob..][0..n], a[oa..][0..n]);
        const x = a[oa..][0..n];
        const y = b[ob..][0..n];
        try testing.expect(bytesEql(x, y));
        if (n > 0) try testing.expect(!bytesEql(x, b[ob..][0 .. n - 1]));
        for (0..n) |k| {
            b[ob + k] ^= 0x40;
            try testing.expect(!bytesEql(x, y));
            b[ob + k] ^= 0x40;
        }
    };
}

test "textOrder: as std.mem.order at every length to 40, a difference at every byte" {
    // textLess and textGreater through it.
    var a: [48]u8 = undefined;
    var b: [48]u8 = undefined;
    for (&a, 0..) |*c, i| c.* = @truncate(i *% 37 +% 11);
    for (0..41) |n| for (0..41) |m| {
        @memcpy(b[0..m], a[0..m]);
        const x = a[0..n];
        try testing.expectEqual(std.mem.order(u8, x, b[0..m]), textOrder(x, b[0..m]));
        for (0..@min(n, m)) |k| for ([_]u8{ 1, 0x80, 0xff }) |d| {
            b[k] = a[k] +% d;
            try testing.expectEqual(std.mem.order(u8, x, b[0..m]), textOrder(x, b[0..m]));
            try testing.expectEqual(std.mem.order(u8, b[0..m], x), textOrder(b[0..m], x));
            b[k] = a[k];
        };
    };
}

test "lenHeld: a Table's length, at most its slots, is held as a List's is" {
    try std.testing.expect(comptime lenHeld(Table(u32, 64)));
    try std.testing.expect(comptime lenHeld(*const Table(u32, 1 << 27)));
    try std.testing.expect(comptime !lenHeld(u64));
}

test "prefetch: any index, in range or not" {
    var a = [_]u64{ 1, 2, 3 };
    for ([_]i64{ -1, 0, 2, 3, std.math.minInt(i64), std.math.maxInt(i64) }) |i| prefetch(&a, i);
    prefetch(@as([]const u64, &a), @as(u8, 255));
    prefetch(&a, 2);
    prefetch(&a, -5);
    prefetch(&a, @as(i128, std.math.maxInt(i128)));
    prefetch(@as([]const u64, &.{}), @as(i64, 0));
    try testing.expectEqual(@as(u64, 6), a[0] + a[1] + a[2]);
}

test "maskTrueLanes: every form agrees" {
    const L = struct {
        bits: u64,
        shift: i64,
        fn walk(it: @This()) u64 {
            var r: u64 = 0;
            var b = it.bits;
            while (b != 0) : (b &= b - 1) r |= @as(u64, 1) << @intCast(@ctz(b) >> @intCast(it.shift));
            return r;
        }
    };
    var prng = std.Random.DefaultPrng.init(0x1a5e);
    const r = prng.random();
    inline for (.{ 2, 4, 8, 16, 32, 64 }) |n| {
        for (0..200) |_| {
            var lanes: [n]bool = undefined;
            for (&lanes) |*l| l.* = r.boolean();
            const w = maskOf(Mask(n), lanes);
            const want = maskBitsCast(n, lanes);
            try testing.expectEqual(want, maskTrueLanes(L, w).walk());
            if (n == 16) try testing.expectEqual(want, (L{ .bits = laneNibbles(maskBytes(w)), .shift = 2 }).walk());
            if (n == 8) try testing.expectEqual(want, (L{ .bits = laneBytes(maskBytes(w)), .shift = 3 }).walk());
        }
    }
}

test "maskBits: every form agrees" {
    @setEvalBranchQuota(10_000);
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const r = prng.random();
    inline for (.{ 2, 4, 8, 16, 32, 64 }) |n| {
        for (0..200) |_| {
            var lanes: [n]bool = undefined;
            for (&lanes) |*l| l.* = r.boolean();
            const m: @Vector(n, bool) = lanes;
            const w = maskOf(Mask(n), lanes);
            const bytes = maskBytes(m);
            var want: u64 = 0;
            for (lanes, 0..) |l, i| want |= @as(u64, @intFromBool(l)) << @intCast(i);
            try testing.expectEqual(want, maskBitsCast(n, m));
            if (n >= 8) try testing.expectEqual(want, maskBitsSwar(n, bytes));
            if (n >= 16) try testing.expectEqual(want, maskBitsPieces(n, bytes));
            if (n > 16) try testing.expectEqual(want, maskBitsOpaque(n, bytes));
            if (comptime (n == 32 or n == 64) and neon_intrinsics) try testing.expectEqual(want, maskBitsNeon(n, bytes));
            // A vector of `bool` and the mask of its lanes alike.
            inline for (.{ m, w }) |x| {
                try testing.expectEqual(want, maskBits(x));
                try testing.expectEqual(~want & std.math.maxInt(@Int(.unsigned, n)), maskBitsNot(x));
                try testing.expectEqual(want != 0, maskAny(x));
                try testing.expectEqual(if (want == 0) null else @as(?i64, @ctz(want)), maskFirst(x));
                try testing.expectEqual(want == std.math.maxInt(@Int(.unsigned, n)), maskAll(x));
                try testing.expectEqual(lanes, maskArray(x));
            }
        }
    }
}

/// An index for `lookup`'s tests: in the table, just past it, around
/// `pshufb`'s bit 7 and the saturating add of 0x70, or anything.
fn lookupIndex(r: std.Random, m: usize) u8 {
    const edges = [_]u8{ 0, 15, 16, 31, 32, 47, 48, 63, 64, 0x6F, 0x70, 0x7F, 0x80, 0x8F, 0x90, 0xEF, 0xF0, 0xFF };
    return switch (r.uintLessThan(u8, 4)) {
        0 => edges[r.uintLessThan(usize, edges.len)],
        1 => r.uintLessThan(u8, @intCast(m)),
        else => r.int(u8),
    };
}

test "lookup: every form agrees" {
    var prng = std.Random.DefaultPrng.init(0x7ab1e);
    const r = prng.random();
    inline for (.{ 16, 32, 64 }) |m| {
        inline for (.{ 2, 4, 8, 16, 32, 64 }) |n| {
            for (0..300) |_| {
                var t: [m]u8 = undefined;
                r.bytes(&t);
                var is: [n]u8 = undefined;
                for (&is) |*x| x.* = lookupIndex(r, m);
                var want: [n]u8 = undefined;
                for (is, &want) |j, *w| w.* = if (j < m) t[j] else 0;
                const table: @Vector(m, u8) = t;
                const idx: @Vector(n, u8) = is;
                try testing.expectEqual(want, @as([n]u8, lookup(table, idx)));
                try testing.expectEqual(want, @as([n]u8, lookupLanes(table, idx)));
            }
        }
    }
}

test "lookup: at compile time" {
    const t: @Vector(16, u8) = "0123456789abcdef".*;
    const idx: @Vector(4, u8) = .{ 0, 15, 16, 0x80 };
    const r = comptime lookup(t, idx);
    try testing.expectEqual([4]u8{ '0', 'f', 0, 0 }, @as([4]u8, r));
}

test "fold: as the plain loop, for every operator, type, and length to 1,100" {
    var prng = std.Random.DefaultPrng.init(0xf01d);
    const r = prng.random();
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64 }) |T| {
        // Two turns of a byte fold's widest vectors (`foldLanes`) and more.
        var xs: [1100]T = undefined;
        for (0..1100) |n| for (0..4) |shape| {
            for (xs[0..n], 0..) |*x, i| x.* = switch (shape) {
                0 => @intCast(i % 100),
                1 => r.int(T),
                // Elements near the type's size, so turns add one at a time.
                2 => if (i % 2 == 0) std.math.maxInt(T) else std.math.minInt(T) +% 1,
                else => r.intRangeAtMost(T, std.math.minInt(T) / 64, std.math.maxInt(T) / 64),
            };
            const s0: T = if (shape == 3) std.math.maxInt(T) / 2 else r.int(T);
            const ys = xs[0..n];
            var wrap = s0;
            var bxor = s0;
            var bor = s0;
            var band = s0;
            var wide: i128 = s0;
            var fits = true;
            for (ys) |x| {
                wrap +%= x;
                bxor ^= x;
                bor |= x;
                band &= x;
                wide += x;
                fits = fits and wide >= std.math.minInt(T) and wide <= std.math.maxInt(T);
            }
            var turns: u32 = tick_turns;
            try testing.expectEqual(wrap, fold(.add_wrap, s0, ys, &turns));
            try testing.expectEqual(bxor, fold(.bit_xor, s0, ys, null));
            try testing.expectEqual(bor, fold(.bit_or, s0, ys, null));
            try testing.expectEqual(band, fold(.bit_and, s0, ys, null));
            // Where the plain loop would not panic, the checked fold gives its sum.
            if (fits) try testing.expectEqual(wrap, fold(.add, s0, ys, null));
        };
    }
}

test "vecAddSat, vecSubSat: the wrapped forms agree with Zig's" {
    var prng = std.Random.DefaultPrng.init(0x5a7);
    const r = prng.random();
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64 }) |T| {
        inline for (.{ 2, 8, 16, 64 }) |n| {
            for (0..200) |_| {
                var xs: [n]T = undefined;
                var ys: [n]T = undefined;
                for (&xs, &ys) |*x, *y| {
                    x.* = r.int(T);
                    y.* = if (r.boolean()) r.int(T) else if (r.boolean()) 0 else std.math.minInt(T);
                }
                const add: [n]T = addSatWrapped(@as(@Vector(n, T), xs), @as(@Vector(n, T), ys));
                const sub: [n]T = subSatWrapped(@as(@Vector(n, T), xs), @as(@Vector(n, T), ys));
                for (xs, ys, add, sub) |x, y, s, d| {
                    try testing.expectEqual(x +| y, s);
                    try testing.expectEqual(x -| y, d);
                }
            }
        }
    }
}

test "lag: every amount and lane count" {
    inline for (.{ 2, 4, 8, 16, 32, 64 }) |n| {
        var p: [n]u16 = undefined;
        var c: [n]u16 = undefined;
        for (&p, &c, 0..) |*x, *y, i| {
            x.* = @intCast(i);
            y.* = @intCast(1000 + i);
        }
        inline for (1..n) |k| {
            const got: [n]u16 = lag(k, @as(@Vector(n, u16), c), @as(@Vector(n, u16), p));
            for (got, 0..) |g, i| try testing.expectEqual(if (i >= k) c[i - k] else p[n - k + i], g);
        }
    }
}

test "lane arithmetic: the unchecked form is the plain operator" {
    // Zig's fast mode runs the unchecked form; an overflowing lane is
    // undefined there, so only lanes that do not overflow are run, and the
    // two forms must agree on them.
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64 }) |T| {
        const a: @Vector(8, T) = .{ 9, 10, 11, 12, 13, 14, 15, 9 };
        const b: @Vector(8, T) = .{ 8, 7, 6, 5, 4, 3, 2, 1 };
        try testing.expectEqual(@as([8]T, addLanes(true, a, b)), @as([8]T, addLanes(false, a, b)));
        try testing.expectEqual(@as([8]T, subLanes(true, a, b)), @as([8]T, subLanes(false, a, b)));
        try testing.expectEqual(@as([8]T, mulLanes(true, a, b)), @as([8]T, mulLanes(false, a, b)));
        if (@typeInfo(T).int.signedness == .signed)
            try testing.expectEqual(@as([8]T, negLanes(true, a)), @as([8]T, negLanes(false, a)));
    }
    // The public helpers choose the unchecked form exactly when runtime
    // safety is off, the rule a scalar follows.
    try testing.expectEqual(builtin.optimize.runtimeSafety(), lane_checks);
}

test "vecShl, vecShlWrap, vecShr: every lane type and amount" {
    var prng = std.Random.DefaultPrng.init(0x5417);
    const r = prng.random();
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64 }) |T| {
        inline for (.{ 2, 16, 32, 64 }) |n| {
            for (0..@bitSizeOf(T)) |c| {
                var xs: [n]T = undefined;
                for (&xs) |*x| x.* = if (r.boolean()) r.int(T) else @truncate(r.int(T) >> @intCast(r.uintLessThan(usize, @bitSizeOf(T))));
                const v: @Vector(n, T) = xs;
                const k: std.math.Log2Int(T) = @intCast(c);
                var lost = false;
                for (xs, @as([n]T, vecShlWrap(v, c)), @as([n]T, vecShr(v, c))) |x, wrapped, right| {
                    try testing.expectEqual(x << k, wrapped);
                    try testing.expectEqual(x >> k, right);
                    if ((x << k) >> k != x) lost = true;
                }
                if (!lost) try testing.expectEqual(@as([n]T, vecShlWrap(v, c)), @as([n]T, vecShl(v, c)));
            }
        }
    }
}

test "mask helpers: a mask known at compile time" {
    // Every helper below runs at compile time, against this one quota.
    @setEvalBranchQuota(10_000);
    inline for (.{ 8, 16, 32, 64 }) |n| {
        const none = maskOf(Mask(n), @splat(false));
        const all = maskOf(Mask(n), @splat(true));
        comptime var lanes: [n]bool = @splat(false);
        lanes[n - 1] = true;
        const one = maskOf(Mask(n), lanes);
        try testing.expectEqual(@as(?i64, null), maskFirst(none));
        try testing.expectEqual(@as(?i64, 0), maskFirst(all));
        try testing.expectEqual(@as(?i64, n - 1), maskFirst(one));
        try testing.expect(!maskAny(none) and maskAny(one) and maskAny(all));
        try testing.expect(!maskAll(none) and !maskAll(one) and maskAll(all));
        try testing.expectEqual(@as(u64, 0), maskBits(none));
        try testing.expectEqual(@as(u64, 1) << (n - 1), maskBits(one));
        try testing.expectEqual(@as(u64, std.math.maxInt(@Int(.unsigned, n))), maskBits(all));
        try testing.expectEqual(maskBits(none), maskBitsNot(all));
        try testing.expectEqual(~(@as(u64, 1) << (n - 1)) & std.math.maxInt(@Int(.unsigned, n)), maskBitsNot(one));
        // Evaluated by Zig at compile time, the pieces take no `asm`.
        if (n > 16) try testing.expectEqual(@as(u64, 1) << (n - 1), comptime blk: {
            var bytes: [n]u8 = @splat(0);
            bytes[n - 1] = 0xFF;
            break :blk maskBitsOpaque(n, bytes);
        });
    }
}

test "maskFirst: every lane, every run, every lane count" {
    inline for (.{ 2, 4, 8, 16, 32, 64 }) |n| {
        const M = Mask(n);
        try testing.expectEqual(@as(?i64, null), maskFirst(maskOf(M, @splat(false))));
        for (0..n) |i| {
            var lanes: [n]bool = @splat(false);
            lanes[i] = true;
            try testing.expectEqual(@as(?i64, @intCast(i)), maskFirst(maskOf(M, lanes)));
            var run: [n]bool = @splat(false);
            for (i..n) |j| run[j] = true;
            try testing.expectEqual(@as(?i64, @intCast(i)), maskFirst(maskOf(M, run)));
            try testing.expectEqual(i == 0, maskAll(maskOf(M, run)));
            try testing.expect(maskAny(maskOf(M, lanes)));
            var hole: [n]bool = @splat(true);
            hole[i] = false;
            try testing.expect(!maskAll(maskOf(M, hole)));
        }
    }
}

test "mask operators: every lane count, against the lanes one by one" {
    var prng = std.Random.DefaultPrng.init(0x3a5c);
    const r = prng.random();
    inline for (.{ 2, 8, 16, 32, 64 }) |n| {
        const M = Mask(n);
        for (0..100) |_| {
            var a: [n]bool = undefined;
            var b: [n]bool = undefined;
            var c: [n]u8 = undefined;
            var d: [n]u8 = undefined;
            for (&a, &b, &c, &d) |*x, *y, *z, *t| {
                x.* = r.boolean();
                y.* = r.boolean();
                z.* = r.int(u8);
                t.* = r.int(u8);
            }
            const ma = maskOf(M, a);
            const mb = maskOf(M, b);
            var want: [6][n]bool = undefined;
            var pick: [n]u8 = undefined;
            var pick_mask: [n]bool = undefined;
            for (0..n) |i| {
                want[0][i] = a[i] and b[i];
                want[1][i] = a[i] or b[i];
                want[2][i] = a[i] != b[i];
                want[3][i] = a[i] == b[i];
                want[4][i] = !a[i];
                want[5][i] = c[i] < d[i];
                pick[i] = if (a[i]) c[i] else d[i];
                pick_mask[i] = if (a[i]) b[i] else !b[i];
            }
            try testing.expectEqual(want[0], maskArray(maskAnd(ma, mb)));
            try testing.expectEqual(want[1], maskArray(maskOr(ma, mb)));
            try testing.expectEqual(want[2], maskArray(maskXor(ma, mb)));
            try testing.expectEqual(want[2], maskArray(maskNe(ma, mb)));
            try testing.expectEqual(want[3], maskArray(maskEq(ma, mb)));
            try testing.expectEqual(want[4], maskArray(maskNot(ma)));
            try testing.expectEqual(want[5], maskArray(mask(@as(@Vector(n, u8), c) < @as(@Vector(n, u8), d))));
            try testing.expectEqual(pick, @as([n]u8, maskSelect(ma, @as(@Vector(n, u8), c), @as(@Vector(n, u8), d))));
            try testing.expectEqual(pick_mask, maskArray(maskSelect(ma, mb, maskNot(mb))));
            const k = r.uintLessThan(usize, n);
            try testing.expectEqual(a[k], lane(ma, @as(i64, @intCast(k))));
            var with = a;
            with[k] = !a[k];
            try testing.expectEqual(with, maskArray(withLane(ma, @as(i64, @intCast(k)), !a[k])));
            if (n > 1) {
                var lagged: [n]bool = undefined;
                for (0..n) |i| lagged[i] = if (i < 1) b[n - 1 + i] else a[i - 1];
                try testing.expectEqual(lagged, maskArray(lag(1, ma, mb)));
            }
        }
    }
}

test "simdRead and simdWrite: lanes in either byte order, one unaligned access" {
    var buf: [19]u8 = undefined;
    for (&buf, 0..) |*b, i| b.* = @intCast(i);
    const v = simdRead(@Vector(4, u16), buf[0..], 1, .little);
    try testing.expectEqual([4]u16{ 0x0201, 0x0403, 0x0605, 0x0807 }, @as([4]u16, v));
    const w = simdRead(@Vector(4, u16), buf[0..], 1, .big);
    try testing.expectEqual([4]u16{ 0x0102, 0x0304, 0x0506, 0x0708 }, @as([4]u16, w));
    simdWrite(@Vector(4, u16), buf[0..], 11, w, .big);
    try testing.expectEqualSlices(u8, buf[1..9], buf[11..19]);
    const bytes = simdRead(@Vector(16, u8), buf[0..], 3, .little);
    try testing.expectEqual(@as(u8, 3), lane(bytes, 0));
    try testing.expectEqual(@as(u8, 9), lane(withLane(bytes, 15, 9), 15));
}

test "simdRead and simdWrite: every 1 to 8 byte vector touches exactly its bytes" {
    inline for (.{ u8, i8, u16, i16, u32, i32, u64, i64, f32 }) |T| {
        inline for (.{ 1, 2, 4, 8 }) |n| {
            if (@sizeOf(T) * n > 8) continue;
            const V = @Vector(n, T);
            const size = @sizeOf(T) * n;
            inline for (.{ Endian.little, Endian.big }) |e| {
                var buf: [size + 2]u8 = undefined;
                for (&buf, 0..) |*b, k| b.* = @intCast(k * 7 + 1);
                const v = simdRead(V, buf[1..][0..size], 0, e);
                var out: [size + 2]u8 = @splat(0xEE);
                simdWrite(V, out[1..][0..size], 0, v, e);
                try testing.expectEqual(@as(u8, 0xEE), out[0]);
                try testing.expectEqual(@as(u8, 0xEE), out[size + 1]);
                try testing.expectEqualSlices(u8, buf[1..][0..size], out[1..][0..size]);
            }
        }
    }
}

test "simdRead and simdWrite: wide vectors touch exactly their bytes, padded ones too" {
    inline for (.{ u8, u16, u32, u64, f32 }) |T| {
        inline for (.{ 3, 5, 6, 12, 16, 24, 32, 64 }) |lanes| {
            const V = @Vector(lanes, T);
            const size = @sizeOf([lanes]T);
            inline for (.{ Endian.little, Endian.big }) |e| {
                var buf: [size + 2]u8 = undefined;
                for (&buf, 0..) |*b, k| b.* = @truncate(k * 7 + 1);
                const v = simdRead(V, buf[1..][0..size], 0, e);
                var out: [size + 2]u8 = @splat(0xEE);
                simdWrite(V, out[1..][0..size], 0, v, e);
                try testing.expectEqual(@as(u8, 0xEE), out[0]);
                try testing.expectEqual(@as(u8, 0xEE), out[size + 1]);
                try testing.expectEqualSlices(u8, buf[1..][0..size], out[1..][0..size]);
            }
        }
    }
}

test "viewedPtr reaches what a read view views, or the view's own copy" {
    const Pair = struct { a: i64, t: String };
    var p: Pair = .{ .a = 3, .t = .{} };
    const b: ReadView(Pair) = readView(&p);
    try std.testing.expect(viewedPtr(Pair, &b) == &p);
    const n: ReadView(i64) = 7;
    try std.testing.expect(viewedPtr(i64, &n) == &n);
}

test "strong and weak handles free the box once" {
    const before = usage();
    var drops: usize = 0;
    const a = shared(Counter{ .drops = &drops });
    const b = a.cloneStrong();
    const w = a.weakRef();
    a.dropStrong();
    try testing.expectEqual(0, drops);
    const up = w.upgrade().?;
    up.dropStrong();
    b.dropStrong();
    try testing.expectEqual(1, drops);
    try testing.expectEqual(null, w.upgrade());
    w.dropWeak();
    try expectNoLeaks(before);
}

test "a frozen value's allocation has no weak count" {
    // A strong count and the value, where a `*T`'s also has a weak count.
    try testing.expectEqual(@sizeOf(usize) + @sizeOf(i64), @sizeOf(Frozen(i64)));
    try testing.expectEqual(2 * @sizeOf(usize) + @sizeOf(i64), @sizeOf(Shared(i64)));
    const before = usage();
    var drops: usize = 0;
    const a = frozen(Counter{ .drops = &drops });
    const b = a.cloneStrong();
    a.dropStrong();
    try testing.expectEqual(0, drops);
    b.dropStrong();
    try testing.expectEqual(1, drops);
    try expectNoLeaks(before);
}

test "a Cell many tasks change has a cache line of its own" {
    // Cells made one after another would otherwise share a line, and
    // cores changing each its own would take it from one another.
    try testing.expect(@alignOf(Shared(Cell(Int))) >= std.atomic.cache_line);
    try testing.expect(@sizeOf(Shared(Cell(Int))) % std.atomic.cache_line == 0);
    try testing.expect(@alignOf(Shared(Cell(bool))) >= std.atomic.cache_line);
    // Every other `*T` keeps its size, a Cell of more than a word included.
    try testing.expectEqual(2 * @sizeOf(usize) + @sizeOf(i64), @sizeOf(Shared(i64)));
    try testing.expect(@sizeOf(Shared(Cell([2]Int))) < std.atomic.cache_line);
    const before = usage();
    const a = create(Shared(Cell(Int)));
    a.* = .{ .strong = 1, .weak = 1, .value = .{ .value = 0 } };
    const b = create(Shared(Cell(Int)));
    b.* = .{ .strong = 1, .weak = 1, .value = .{ .value = 0 } };
    try testing.expect(@intFromPtr(a) % std.atomic.cache_line == 0);
    try testing.expect(@intFromPtr(b) % std.atomic.cache_line == 0);
    a.dropStrong();
    b.dropStrong();
    try expectNoLeaks(before);
}

test "upgrading a taken weak handle drops it" {
    const before = usage();
    var drops: usize = 0;
    const a = shared(Counter{ .drops = &drops });
    const up = upgradeTaken(a.weakRef()).?;
    a.dropStrong();
    try testing.expectEqual(0, drops);
    const w = up.weakRef();
    up.dropStrong();
    try testing.expectEqual(1, drops);
    try testing.expectEqual(null, upgradeTaken(w));
    try expectNoLeaks(before);
}

test "dropping a shared handle to a shared handle drops the inner one" {
    const before = usage();
    var drops: usize = 0;
    shared(shared(Counter{ .drops = &drops })).dropStrong();
    try testing.expectEqual(1, drops);
    try expectNoLeaks(before);
}

test "optional handles drop, clone, and compare with none" {
    const before = usage();
    var drops: usize = 0;
    var held: ?*Shared(Counter) = shared(Counter{ .drops = &drops });
    var none: ?*Shared(Counter) = null;
    var other = cloneOptional(held);
    try testing.expectEqual(2, held.?.strong);
    try testing.expectEqual(null, cloneOptional(none));
    try testing.expect(!isNone(cloneOptional(held)));
    try testing.expect(isNone(none));
    drop(&none);
    drop(&held);
    try testing.expectEqual(0, drops);
    drop(&other);
    try testing.expectEqual(1, drops);
    try testing.expect(needsDrop(?*Shared(Counter)));
    try testing.expect(!needsDrop(?i32));
    try expectNoLeaks(before);
}

test "Cell.set stores the new value before dropping the old one" {
    const before = usage();
    const Probe = struct {
        cell: *Cell(?*Shared(@This())),
        seen_new: *bool,
        pub fn __rig_drop(self: *@This()) void {
            self.seen_new.* = self.cell.value != null;
        }
    };
    var seen_new = false;
    var cell: Cell(?*Shared(Probe)) = .{ .value = null };
    cell.value = shared(Probe{ .cell = &cell, .seen_new = &seen_new });
    cell.set(shared(Probe{ .cell = &cell, .seen_new = &seen_new }));
    try testing.expect(seen_new);
    cell.__rig_drop();
    try expectNoLeaks(before);
}

test "Cell.swap hands the old value back without dropping it" {
    const before = usage();
    var drops: usize = 0;
    var cell: Cell(*Shared(Counter)) = .{ .value = shared(Counter{ .drops = &drops }) };
    const old = cell.swap(shared(Counter{ .drops = &drops }));
    try testing.expectEqual(0, drops);
    old.dropStrong();
    try testing.expectEqual(1, drops);
    cell.__rig_drop();
    try testing.expectEqual(2, drops);
    try expectNoLeaks(before);
}

test "List owns and drops its elements, last first" {
    const before = usage();
    var log: [16]u8 = undefined;
    var n: usize = 0;
    var v: List(*Shared(DropOrder)) = .empty;
    for (1..11) |i| v.push(shared(DropOrder{ .log = &log, .n = &n, .id = @intCast(i) }));
    try testing.expectEqual(10, v.len);
    v.__rig_drop();
    try testing.expectEqualSlices(u8, &.{ 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 }, log[0..n]);
    try expectNoLeaks(before);
}

test "List of plain data" {
    const before = usage();
    var v: List(i32) = .initCapacity(2);
    v.push(4);
    v.push(9);
    v.push(16);
    try testing.expectEqual(9, v.at(1));
    try testing.expectEqual(16, v.get(2).?);
    try testing.expectEqual(null, v.get(3));
    try testing.expectEqual(null, v.get(-1));
    try testing.expectEqual(16, v.pop().?);
    try testing.expectEqual(2, v.len);
    v.__rig_drop();
    try expectNoLeaks(before);
}

test "List insert and remove move the elements after the index" {
    const before = usage();
    var v: List(i32) = .empty;
    v.insert_at(0, 3);
    v.insert_at(0, 1);
    v.insert_at(2, 4);
    v.insert_at(1, 2);
    try testing.expectEqualSlices(i32, &.{ 1, 2, 3, 4 }, v.items());
    try testing.expectEqual(2, v.remove_at(1));
    try testing.expectEqual(4, v.remove_at(2));
    try testing.expectEqualSlices(i32, &.{ 1, 3 }, v.items());
    v.__rig_drop();
    try expectNoLeaks(before);
}

test "a consuming loop left early drops the rest last first" {
    const before = usage();
    var log: [16]u8 = undefined;
    var n: usize = 0;
    var v: List(DropOrder) = .empty;
    for (1..5) |i| v.push(.{ .log = &log, .n = &n, .id = @intCast(i) });
    var it = v.intoIter();
    var first = it.next().?;
    first.__rig_drop();
    it.deinit();
    try testing.expectEqualSlices(u8, &.{ 1, 4, 3, 2 }, log[0..n]);
    try expectNoLeaks(before);
}

test "Signal takes ownership of subscribers and delivers reentrant sets" {
    const before = usage();
    const Env = struct {
        sig: *Signal(i32),
        seen: *[4]i32,
        n: *usize,
        pub fn __rig_invoke(self: *@This()) void {
            self.seen[self.n.*] = self.sig.value;
            self.n.* += 1;
            if (self.sig.value == 1) self.sig.set(2);
        }
    };
    var sig: Signal(i32) = .init(0);
    var seen: [4]i32 = undefined;
    var n: usize = 0;
    const env = create(Env);
    env.* = .{ .sig = &sig, .seen = &seen, .n = &n };
    sig.subscribe(shared(Callback.init(Env, env)));
    sig.set(1);
    try testing.expectEqualSlices(i32, &.{ 1, 2 }, seen[0..n]);
    sig.__rig_drop();
    try expectNoLeaks(before);
}

test "closures take any number of arguments and return values" {
    const before = usage();
    const Env = struct {
        base: i64,
        pub fn __rig_invoke(self: *@This(), a: i64, b: i64, c: bool) i64 {
            return if (c) self.base + a * b else self.base;
        }
    };
    const env = create(Env);
    env.* = .{ .base = 1 };
    var closure = Closure(&.{ i64, i64, bool }, i64).init(Env, env);
    try testing.expectEqual(7, closure.invoke(.{ 2, 3, true }));
    try testing.expectEqual(1, closure.invoke(.{ 2, 3, false }));
    closure.__rig_drop();
    try expectNoLeaks(before);
}

fn fnRefDouble(n: i64) i64 {
    return n * 2;
}

test "a callable view calls a stack closure, a function, or an owned closure" {
    const before = usage();
    const Ref = FnRef(&.{i64}, i64);
    const Env = struct {
        k: i64,
        pub fn __rig_invoke(self: *@This(), a: i64) i64 {
            return a + self.k;
        }
    };
    var env: Env = .{ .k = 3 };
    try testing.expectEqual(7, Ref.of(Env, &env).call(.{4}));
    try testing.expectEqual(8, Ref.ofFn(fnRefDouble).call(.{4}));
    const ptr: *const fn (i64) i64 = fnRefDouble;
    try testing.expectEqual(10, Ref.ofFn(ptr).call(.{5}));
    const heap = create(Env);
    heap.* = .{ .k = 10 };
    const handle = shared(Closure(&.{i64}, i64).init(Env, heap));
    try testing.expectEqual(11, Ref.ofClosure(handle).call(.{1}));
    try testing.expectEqual(12, Ref.ofClosure(&handle).call(.{2}));
    handle.dropStrong();
    try expectNoLeaks(before);
}

test "aggregates drop their parts" {
    const before = usage();
    var drops: usize = 0;
    const H = *Shared(Counter);
    const Pair = struct { n: i32, a: H, b: ?H };
    const Slot = union(enum) { full: H, pair: struct { x: H, y: i32 }, empty };
    try testing.expect(needsDrop(Pair));
    try testing.expect(needsDrop(Slot));
    try testing.expect(!needsDrop(struct { n: i32 }));
    try testing.expect(!needsDrop(union(enum) { a: i32, b }));

    var pair: Pair = .{ .n = 1, .a = shared(Counter{ .drops = &drops }), .b = shared(Counter{ .drops = &drops }) };
    drop(&pair);
    try testing.expectEqual(2, drops);

    var slot: Slot = .{ .pair = .{ .x = shared(Counter{ .drops = &drops }), .y = 0 } };
    drop(&slot);
    var empty: Slot = .empty;
    drop(&empty);
    try testing.expectEqual(3, drops);

    var arr: [2]H = .{ shared(Counter{ .drops = &drops }), shared(Counter{ .drops = &drops }) };
    drop(&arr);
    try testing.expectEqual(5, drops);
    try expectNoLeaks(before);
}

test "pack writes a flag optional in one store, as Zig's own ?T" {
    const Node = struct { id: u32 };
    const Kind = enum(u8) { a, b, c };
    try testing.expect(OneStore(?Node) == u64 and OneStore(?u16) == u32 and OneStore(?bool) == u16);
    try testing.expect(OneStore(?*u8) == void and OneStore(?i64) == void and OneStore(?[3]u32) == void);
    inline for (.{ Node{ .id = 7 }, @as(u32, 0), @as(u16, 9), @as(u8, 255), true, Kind.c, [3]u8{ 1, 2, 3 }, @as(f32, -1.5) }) |value| {
        const T = @TypeOf(value);
        var v: T = value;
        _ = &v;
        // Zig's `?T`: the payload, then the flag byte 1.
        const zig: ?T = v;
        try testing.expectEqual(1, std.mem.asBytes(&zig)[@sizeOf(T)]);
        const o = pack(?T, v);
        try testing.expect(o != null and std.meta.eql(o.?, v));
        try testing.expectEqualSlices(u8, std.mem.asBytes(&zig)[0 .. @sizeOf(T) + 1], std.mem.asBytes(&o)[0 .. @sizeOf(T) + 1]);
        var n: ?T = v;
        n = pack(?T, null);
        try testing.expect(n == null);
    }
}

test "pack writes none of a large ?T by its flag, which Zig reads" {
    const Big = struct { bytes: [148]u8, len: i64 };
    const Event = union(enum) { send: Big, done };
    try testing.expect(FlagNone(?Big) and FlagNone(?Event) and FlagNone(?[40]u8));
    try testing.expect(!FlagNone(?i64) and !FlagNone(?[]const u8) and !FlagNone(?*u8) and !FlagNone(?[2]u32));
    var big: Big = .{ .bytes = @splat(7), .len = 3 };
    _ = &big;
    inline for (.{ big, Event{ .send = big }, Event.done, @as([40]u8, @splat(1)) }) |value| {
        const T = @TypeOf(value);
        var v: T = value;
        _ = &v;
        // Zig's `?T`: the payload, then the flag byte, 1 or 0.
        const some_v: ?T = v;
        const none_v: ?T = null;
        try testing.expectEqual(1, std.mem.asBytes(&some_v)[@sizeOf(T)]);
        try testing.expectEqual(0, std.mem.asBytes(&none_v)[@sizeOf(T)]);
        // Set, cleared by its flag, and set again, each read back.
        var o = pack(?T, v);
        try testing.expect(o != null and std.meta.eql(o.?, v));
        o = pack(?T, null);
        try testing.expect(o == null);
        o = pack(?T, v);
        try testing.expect(o != null and std.meta.eql(o.?, v));
    }
}

test "an object's optional holds none in its niche, the size of the object" {
    const Leaf = struct {
        n: i64,
        pub const __rig_name = .{ .module = "", .name = .{"Leaf"} };
    };
    const Color = enum { red, green, blue };
    const Text = struct {
        name: []const u8,
        n: i64,
        pub const __rig_name = .{ .module = "", .name = .{"Text"} };
    };
    const Flagged = struct {
        n: i64,
        on: bool,
        pub const __rig_name = .{ .module = "", .name = .{"Flagged"} };
    };
    const Colored = struct {
        n: u32,
        c: Color,
        pub const __rig_name = .{ .module = "", .name = .{"Colored"} };
    };
    const Outer = struct {
        f: Opt(Flagged),
        n: i64,
        pub const __rig_name = .{ .module = "", .name = .{"Outer"} };
    };
    const Wrap = struct {
        t: Opt(Text),
        n: i64,
        pub const __rig_name = .{ .module = "", .name = .{"Wrap"} };
    };
    // A niche: a pointer's 0, a Bool's 2, an enum's first spare tag, the
    // next value of a field's own niche optional.
    inline for (.{ Text, Flagged, Colored, Outer, [3]Flagged }) |T| try testing.expectEqual(@sizeOf(T), @sizeOf(if (@typeInfo(T) == .array) T else Opt(T)));
    try testing.expectEqual(0, nicheOf(Text).?.value);
    try testing.expectEqual(2, nicheOf(Flagged).?.value);
    try testing.expectEqual(3, nicheOf(Colored).?.value);
    try testing.expectEqual(3, nicheOf(Outer).?.value);
    // None left: numbers only, or a pointer's one value used by a field.
    try testing.expect(Opt(Leaf) == ?Leaf and Opt(Wrap) == ?Wrap and nicheOf(Opt(Text)) == null);
    // `T??`: the next value while one is free, else a flag.
    try testing.expectEqual(@sizeOf(Flagged), @sizeOf(Opt(Opt(Flagged))));
    try testing.expect(Opt(Opt(Text)) == ?Opt(Text));
    // A type not written by the emitter keeps Zig's `?T`.
    try testing.expect(Opt(String) == ?String and Opt(bool) == ?bool and Opt(Color) == ?Color);

    const F = Opt(Flagged);
    const FF = Opt(F);
    const nested = [_]FF{ pack(FF, null), pack(FF, pack(F, null)), pack(FF, pack(F, Flagged{ .n = 7, .on = false })) };
    try testing.expect(some(nested[0]) == null);
    try testing.expect(some(some(nested[1]).?) == null);
    try testing.expectEqual(7, some(some(nested[2]).?).?.n);
    var o = pack(Opt(Outer), Outer{ .f = pack(F, null), .n = 4 });
    try testing.expect(some(some(o).?.f) == null);
    somePtr(&o).?.f = pack(F, Flagged{ .n = 1, .on = true });
    try testing.expect(some(some(o).?.f).?.on);
    try testing.expect(eql(pack(F, Flagged{ .n = 1, .on = true }), Flagged{ .n = 1, .on = true }) and isNone(pack(F, null)));
}

test "a niche optional is decided by its niche alone, whatever its other bytes hold" {
    const Flagged = struct {
        n: i64,
        on: bool,
        pub const __rig_name = .{ .module = "", .name = .{"Flagged"} };
    };
    const Text = struct {
        name: []const u8,
        pub const __rig_name = .{ .module = "", .name = .{"Text"} };
    };
    const F = Opt(Flagged);
    const n = F.__rig_niche;
    // `none` writes the niche and leaves the rest undefined, which a
    // debug build fills with 0xAA; it is `none` all the same.
    var none_f = pack(F, null);
    @memset(&none_f.bytes, 0xAA);
    none_f.bytes[n.offset] = n.value;
    try testing.expect(some(none_f) == null and somePtr(&none_f) == null);
    // A value's padding, undefined (0xAA), is no niche: it is a value.
    var held = pack(F, Flagged{ .n = 5, .on = false });
    const at_n = @offsetOf(Flagged, "n");
    for (&held.bytes, 0..) |*b, i| {
        if (i != n.offset and (i < at_n or i >= at_n + 8)) b.* = 0xAA;
    }
    try testing.expectEqual(5, some(held).?.n);
    // A Bool's niche value is 2, never a Bool's 0 or 1; a pointer's 0
    // is never an address, not even an empty slice's (Zig's is its
    // alignment).
    try testing.expect(n.value == 2 and @intFromPtr(@as([]const u8, &.{}).ptr) != 0);
    const T = Opt(Text);
    try testing.expectEqualStrings("", some(pack(T, Text{ .name = &.{} })).?.name);
    try testing.expect(some(pack(T, null)) == null);
}

test "an optional held as a struct drops, clones, compares, hashes, and prints as ?T does" {
    const before = usage();
    var drops: usize = 0;
    const H = *Shared(Counter);
    const Obj = struct {
        h: H,
        pub const __rig_strict_optional = {};
    };
    const Plain = struct {
        id: i64,
        pub const __rig_strict_optional = {};
    };
    const O = Opt(Obj);
    try testing.expect(isOptStruct(O) and needsDrop(O) and !needsDrop(Opt(Plain)));
    try testing.expect(Opt(i64) == ?i64 and Opt(O) == Strict(O));

    var held = pack(O, Obj{ .h = shared(Counter{ .drops = &drops }) });
    var none = pack(O, null);
    try testing.expect(some(none) == null and somePtr(&none) == null);
    var cloned = cloneValue(&held);
    try testing.expectEqual(2, some(held).?.h.strong);
    somePtr(&cloned).?.h.dropStrong();
    cloned = takeOut(&held);
    try testing.expect(isNone(held) and !isNone(pack(Opt(Plain), Plain{ .id = 1 })));
    drop(&none);
    drop(&held);
    try testing.expectEqual(0, drops);
    drop(&cloned);
    try testing.expectEqual(1, drops);

    const P = Opt(Plain);
    const a = pack(P, Plain{ .id = 3 });
    try testing.expect(eql(a, pack(P, Plain{ .id = 3 })) and !eql(a, pack(P, null)) and eql(a, Plain{ .id = 3 }));
    try testing.expect(eql(pack(P, null), @as(?Plain, null)) and !eql(a, pack(P, Plain{ .id = 4 })));
    try testing.expectEqual(hash(@as(?Plain, Plain{ .id = 3 })), hash(a));
    try testing.expectEqual(hash(@as(?Plain, null)), hash(pack(P, null)));
    var buf: [64]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try writeValue(&w, a, true);
    try w.writeAll(" ");
    try writeValue(&w, pack(?P, pack(P, null)), true);
    try testing.expectEqualStrings("Plain(id: 3) none", w.buffered());
    try expectNoLeaks(before);
}

test "dropping a long chain of boxes does not recurse per link" {
    const before = usage();
    const Link = struct {
        next: ?*Shared(@This()),
        drops: *usize,
        pub fn __rig_drop(self: *@This()) void {
            self.drops.* += 1;
            dropFields(self);
        }
    };
    var drops: usize = 0;
    var head: ?*Shared(Link) = null;
    for (0..100_000) |_| head = shared(Link{ .next = head, .drops = &drops });
    drop(&head);
    try testing.expectEqual(100_000, drops);
    try testing.expectEqual(0, task().drop_depth);
    try expectNoLeaks(before);
}

test "queued drops keep the order of a recursive release" {
    // At some depths the fields of the last node are released from the
    // queue; they still drop last first, before the node's child.
    const before = usage();
    const Tree = struct {
        next: ?*Shared(@This()),
        a: ?*Shared(DropOrder),
        b: ?*Shared(DropOrder),
    };
    var log: [16]u8 = undefined;
    var n: usize = 0;
    for ([_]usize{ 10, max_drop_depth - 1, max_drop_depth, max_drop_depth + 5 }) |depth| {
        n = 0;
        const child = shared(Tree{
            .next = null,
            .a = shared(DropOrder{ .log = &log, .n = &n, .id = 3 }),
            .b = shared(DropOrder{ .log = &log, .n = &n, .id = 4 }),
        });
        var head: ?*Shared(Tree) = shared(Tree{
            .next = child,
            .a = shared(DropOrder{ .log = &log, .n = &n, .id = 1 }),
            .b = shared(DropOrder{ .log = &log, .n = &n, .id = 2 }),
        });
        for (0..depth) |_| head = shared(Tree{ .next = head, .a = null, .b = null });
        drop(&head);
        try testing.expectEqualSlices(u8, &.{ 2, 1, 4, 3 }, log[0..n]);
        try testing.expectEqual(0, task().drop_depth);
    }
    try expectNoLeaks(before);
}

test "tasks on threads of their own each release their own deep chains" {
    // Each thread is a task: its drop depth and queue are its own, so
    // chains past `max_drop_depth` released at once never mix queues.
    const before = usage();
    const Link = struct {
        next: ?*Shared(@This()),
        drops: *usize,
        pub fn __rig_drop(self: *@This()) void {
            self.drops.* += 1;
            dropFields(self);
        }
    };
    const Run = struct {
        fn chain(drops: *usize, ok: *bool) void {
            for (0..20) |_| {
                var head: ?*Shared(Link) = null;
                for (0..5_000) |_| head = shared(Link{ .next = head, .drops = drops });
                drop(&head);
            }
            ok.* = task().drop_depth == 0 and task().drop_queue.items.len == 0;
        }
    };
    var drops: [8]usize = @splat(0);
    var ok: [8]bool = @splat(false);
    var threads: [8]std.Thread = undefined;
    for (&threads, &drops, &ok) |*t, *d, *k| t.* = try std.Thread.spawn(.{}, Run.chain, .{ d, k });
    for (threads) |t| t.join();
    for (drops, ok) |d, k| {
        try testing.expectEqual(100_000, d);
        try testing.expect(k);
    }
    try expectNoLeaks(before);
}

test "the leak checker counts allocations made by many tasks at once" {
    // A checker of its own, since a build other than Debug checks no
    // leaks; its table is shared by every task, behind `alloc_lock`.
    var checker: LeakChecker = .{};
    defer checker.live.deinit(LeakChecker.table_allocator);
    const Run = struct {
        fn churn(a: std.mem.Allocator) void {
            var kept: [64][]u8 = undefined;
            for (0..200) |round| {
                for (&kept, 0..) |*k, i| k.* = a.alloc(u8, 16 + (round + i) % 48) catch oom();
                for (kept) |k| a.free(k);
            }
        }
    };
    var threads: [8]std.Thread = undefined;
    for (&threads) |*t| t.* = try std.Thread.spawn(.{}, Run.churn, .{checker.allocator()});
    for (threads) |t| t.join();
    try testing.expectEqual(0, checker.live.count());
    try testing.expectEqual(0, checker.bytes);
}

test "values print the way Rig writes them" {
    const before = usage();
    var buf: [512]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    const P = struct { name: []const u8, n: ?i64 };
    const U = union(enum) { dot, circle: struct { r: i64 }, at: struct { p: P }, rect: struct { w: i64, h: i64 } };
    const h = shared(P{ .name = "b", .n = 1 });
    const weak = h.weakRef();
    const Env = struct {
        pub fn __rig_invoke(_: *@This()) void {}
    };
    var closure = Callback.init(Env, create(Env));
    const bytes = [3]u8{ 72, 105, 33 };
    try writeValue(&w, P{ .name = "a", .n = null }, true);
    try w.writeAll(" ");
    try writeValue(&w, U{ .rect = .{ .w = 2, .h = 3 } }, true);
    try w.writeAll(" ");
    try writeValue(&w, U{ .at = .{ .p = .{ .name = "c", .n = 2 } } }, true);
    try w.writeAll(" ");
    try writeValue(&w, [_][]const u8{ "x", "y" }, true);
    try w.writeAll(" ");
    try writeValue(&w, @as(?[]const u8, "hi"), true);
    inline for (.{ h, weak, closure, &bytes, @as(f64, 1), @as(f64, 2.5), @as(f64, -0.0), @as(f32, 1e10) }) |v| {
        try w.writeAll(" ");
        try writeValue(&w, v, true);
    }
    try testing.expectEqualStrings(
        "P(name: \"a\", n: none) .rect(w: 2, h: 3) .at(p: P(name: \"c\", n: 2)) [\"x\", \"y\"] hi " ++
            "P(name: \"b\", n: 1) ~(alive) <closure> [72, 105, 33] 1.0 2.5 -0.0 10000000000.0",
        w.buffered(),
    );
    h.dropStrong();
    w = .fixed(&buf);
    try writeValue(&w, weak, true);
    try testing.expectEqualStrings("~(gone)", w.buffered());
    weak.dropWeak();
    closure.__rig_drop();
    try expectNoLeaks(before);
}

test "a float prints its shortest digits, in decimal from 1e-6 to below 1e21" {
    const cases = .{
        .{ @as(f64, 0.0), "0.0" },                                         .{ @as(f64, -0.0), "-0.0" },
        .{ @as(f64, 1.0), "1.0" },                                         .{ @as(f64, 100.0), "100.0" },
        .{ @as(f64, 0.1), "0.1" },                                         .{ @as(f64, 123.5), "123.5" },
        .{ @as(f64, -2.5), "-2.5" },                                       .{ @as(f64, 0.000001), "0.000001" },
        .{ @as(f64, 1.5e-6), "0.0000015" },                                .{ @as(f64, 1e-7), "1e-7" },
        .{ @as(f64, -2.5e-7), "-2.5e-7" },                                 .{ @as(f64, 1e20), "100000000000000000000.0" },
        .{ @as(f64, 1e21), "1e21" },                                       .{ @as(f64, 1.5e300), "1.5e300" },
        .{ @as(f64, 123456789012345680000.0), "123456789012345680000.0" }, .{ @as(f64, 5e-324), "5e-324" },
        .{ @as(f64, 1.7976931348623157e308), "1.7976931348623157e308" },   .{ @as(f64, 0.30000000000000004), "0.30000000000000004" },
        .{ @as(f32, 0.1), "0.1" },                                         .{ @as(f32, 1e10), "10000000000.0" },
        .{ @as(f32, 3.4028235e38), "3.4028235e38" },                       .{ std.math.inf(f64), "inf" },
        .{ -std.math.inf(f64), "-inf" },                                   .{ std.math.nan(f64), "nan" },
        .{ 2.0, "2.0" },
    };
    inline for (cases) |c| {
        var buf: [64]u8 = undefined;
        var w = std.Io.Writer.fixed(&buf);
        try writeValue(&w, c[0], true);
        try testing.expectEqualStrings(c[1], w.buffered());
    }
}

test "text inside a value prints quoted and escaped" {
    const cases = .{
        .{ "plain", "\"plain\"" },
        .{ "a\"b\\c", "\"a\\\"b\\\\c\"" },
        .{ "l1\nl2\tx\r", "\"l1\\nl2\\tx\\r\"" },
        .{ "\x00\x1b[2J\x7f", "\"\\x00\\x1b[2J\\x7f\"" },
        .{ "caf\u{e9} \u{1F600}", "\"caf\u{e9} \u{1F600}\"" },
        .{ "\u{85}\u{202e}x\u{2066}\u{200f}\u{61c}", "\"\\u{85}\\u{202e}x\\u{2066}\\u{200f}\\u{61c}\"" },
        .{ "\xff\xc3", "\"\\xff\\xc3\"" },
        .{ "\xe2\x82", "\"\\xe2\\x82\"" },
        .{ "\xed\xa0\x80", "\"\\xed\\xa0\\x80\"" },
    };
    inline for (cases) |c| {
        var buf: [96]u8 = undefined;
        var w = std.Io.Writer.fixed(&buf);
        try writeValue(&w, [_][]const u8{c[0]}, true);
        try testing.expectEqualStrings("[" ++ c[1] ++ "]", w.buffered());
    }
}

test "String writes values as print does, and compares and frees its bytes" {
    const before = usage();
    const P = struct { name: []const u8, n: ?i64 };
    var t = String.of(.{ "n=", @as(i64, 42), " ", P{ .name = "a", .n = null }, " ", @as(f64, 2.0) });
    try testing.expectEqualStrings("n=42 P(name: \"a\", n: none) 2.0", t.bytes());
    var i: usize = 0;
    while (i < 1000) : (i += 1) t.add(.{ @as(i64, @intCast(i % 10)), "," });
    try testing.expectEqual(@as(Int, 2030), t.length());
    var u = t.clone();
    try testing.expect(eql(t, u) and !eql(t, "n=42"));
    u.clear();
    u.add(.{ "hi", true });
    try testing.expect(eql(u, "hi" ++ "true") and eql("hitrue", &u));
    const Holder = struct { t: String };
    var h = Holder{ .t = String.of(.{"in"}) };
    var buf: [64]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try writeValue(&w, h, true);
    try w.writeAll(" ");
    try writeValue(&w, h.t, true);
    try testing.expectEqualStrings("Holder(t: \"in\") in", w.buffered());
    drop(&h);
    u.__rig_drop();
    t.__rig_drop();
    try expectNoLeaks(before);
}

test "String of text pieces is one block of their summed length" {
    const before = usage();
    var a = String.of(.{ "dir", "/" });
    const view: []const u8 = "file.ts";
    // A literal, a view, a String by address and by value, and the same piece twice.
    var t = String.of(.{ &a, view, ".", a, view });
    try testing.expectEqualStrings("dir/file.ts.dir/file.ts", t.bytes());
    try testing.expectEqual(t.list.items.len, t.list.capacity);
    // Longer than the stack buffer of the other path.
    const xs: [700]u8 = @splat('x');
    const long: []const u8 = &xs;
    var l = String.of(.{ long, &t, long });
    try testing.expectEqual(@as(Int, 1423), l.length());
    try testing.expectEqual(l.list.items.len, l.list.capacity);
    try testing.expect(std.mem.eql(u8, l.bytes()[700..723], t.bytes()));
    // No bytes: no block.
    const none: []const u8 = "";
    var e = String.of(.{ none, none });
    try testing.expectEqual(@as(usize, 0), e.list.capacity);
    comptime std.debug.assert(String.allText(@TypeOf(.{ &a, view, "." })));
    // A number known at compile time is text; one known only at run time is not.
    var n: i64 = 1;
    n += 0;
    const maybe: ?[]const u8 = if (n == 1) view else null;
    comptime std.debug.assert(String.allText(@TypeOf(.{ view, @as(i64, 1) })));
    comptime std.debug.assert(!String.allText(@TypeOf(.{ view, n })));
    comptime std.debug.assert(!String.allText(@TypeOf(.{ view, maybe })));
    e.__rig_drop();
    l.__rig_drop();
    t.__rig_drop();
    a.__rig_drop();
    try expectNoLeaks(before);
}

test "printing stops past a nesting depth" {
    const before = usage();
    const Node = struct { next: ?*Shared(@This()) };
    var head: ?*Shared(Node) = null;
    for (0..100) |_| head = shared(Node{ .next = head });
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try writeValue(&w, head, true);
    try testing.expect(std.mem.endsWith(u8, w.buffered(), "Node(next: ...)" ++ &@as([max_print_depth - 1]u8, @splat(')'))));
    drop(&head);
    try expectNoLeaks(before);
}

test "the leak checker counts live allocations" {
    if (!leak_checked) return error.SkipZigTest;
    const a = defaultAllocator();
    const before = usage();
    const block = try a.alloc(u8, 10);
    try testing.expectEqual(before.count + 1, usage().count);
    try testing.expectEqual(before.bytes + 10, usage().bytes);
    const grown = try a.realloc(block, 4000);
    try testing.expectEqual(before.bytes + 4000, usage().bytes);
    a.free(grown);
    try expectNoLeaks(before);
}

/// Run `touch(addr)` in a child process, with the sanitizer's fault
/// handler when `handler` is set; true when a signal ended it, false
/// when it returned. What the child writes to stderr goes to `err`.
fn faultsInChild(addr: usize, comptime touch: fn (usize) void, handler: bool, err: []u8) !struct { faulted: bool, stderr: []u8 } {
    const sys = std.posix.system;
    var fds: [2]std.posix.fd_t = undefined;
    if (std.posix.errno(sys.pipe(&fds)) != .SUCCESS) return error.PipeFailed;
    const pid = sys.fork();
    if (pid == 0) {
        _ = sys.dup2(fds[1], std.posix.STDERR_FILENO);
        // Die of the fault itself, with no stack trace on the way.
        const dfl: std.posix.Sigaction = .{ .handler = .{ .handler = std.posix.SIG.DFL }, .mask = std.posix.sigemptyset(), .flags = 0 };
        std.posix.sigaction(.SEGV, &dfl, null);
        std.posix.sigaction(.BUS, &dfl, null);
        if (handler) Sanitizer.installHandler();
        touch(addr);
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
    const signaled = if (builtin.target.os.tag == .linux) blk: {
        var status: i32 = 0;
        if (std.posix.errno(sys.waitpid(@intCast(pid), &status, 0)) != .SUCCESS) return error.WaitFailed;
        break :blk status & 0x7f != 0;
    } else blk: {
        var status: c_int = 0;
        if (sys.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
        break :blk status & 0x7f != 0;
    };
    return .{ .faulted = signaled, .stderr = err[0..n] };
}

fn faults(addr: usize, comptime touch: fn (usize) void) !bool {
    var buf: [256]u8 = undefined;
    return (try faultsInChild(addr, touch, false, &buf)).faulted;
}

fn writeByte(addr: usize) void {
    @as(*volatile u8, @ptrFromInt(addr)).* = 1;
}

fn readByte(addr: usize) void {
    std.mem.doNotOptimizeAway(@as(*volatile u8, @ptrFromInt(addr)).*);
}

test "the program's stack is writable, and the guard below it and the page above it fault" {
    if (!own_stack) return error.SkipZigTest;
    const top = mapStack(&guard_sizes) orelse return error.TestUnexpectedResult;
    defer std.posix.munmap(@as([*]align(std.heap.page_size_min) u8, @ptrFromInt(task().stack_guard.lo()))[0 .. top + std.heap.pageSize() - task().stack_guard.lo()]);
    try std.testing.expectEqual(top - task_stack_size, task().stack_guard.hi);
    try std.testing.expect(task().stack_guard.hi - task().stack_guard.lo() >= guard_sizes[guard_sizes.len - 1]);
    writeByte(top - 1);
    writeByte(task().stack_guard.hi);
    try std.testing.expect(try faults(task().stack_guard.hi - 1, writeByte));
    try std.testing.expect(try faults(task().stack_guard.lo(), readByte));
    try std.testing.expect(try faults(top, readByte));
}

test "a call on the program's stack returns its value" {
    if (!own_stack) return error.SkipZigTest;
    const f = struct {
        fn depth(n: u32) u32 {
            var a: [4096]u8 = undefined;
            a[n % 4096] = 1;
            std.mem.doNotOptimizeAway(&a);
            return if (n == 0) 0 else 1 + depth(n - 1);
        }
    }.depth;
    // 8 MiB deep: more than a test thread's own stack may hold.
    try std.testing.expectEqual(2048, onOwnStack(f, .{2048}));
}

test "the sanitizer faults on freed memory and past a block's end" {
    if (!Sanitizer.supported) return error.SkipZigTest;
    var s: Sanitizer = .{};
    const a = s.allocator();
    const block = try a.alloc(u8, 100);
    @memset(block, 7);
    try testing.expect(!try faults(@intFromPtr(&block[99]), readByte));
    try testing.expect(try faults(@intFromPtr(&block[99]) + 1, readByte));
    try testing.expect(s.owns(@intFromPtr(block.ptr)));
    const freed = @intFromPtr(block.ptr);
    a.free(block);
    try testing.expect(try faults(freed, writeByte));
    try testing.expect(try faults(freed + 50, readByte));
    // Addresses are never handed out again.
    const again = try a.alloc(u8, 100);
    defer a.free(again);
    try testing.expect(@intFromPtr(again.ptr) > freed + 100);
    // Alignment is kept, and a block never resizes in place.
    const aligned = try a.alignedAlloc(u64, .@"64", 3);
    defer a.free(aligned);
    try testing.expect(std.mem.isAligned(@intFromPtr(aligned.ptr), 64));
    try testing.expect(!a.resize(aligned, 4));
    const page = try a.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_max * 2), 10);
    defer a.free(page);
    try testing.expect(std.mem.isAligned(@intFromPtr(page.ptr), std.heap.page_size_max * 2));
}

test "past its limit the sanitizer hands out unguarded blocks" {
    if (!Sanitizer.supported) return error.SkipZigTest;
    var s: Sanitizer = .{ .max_live = 2, .noted = true };
    const a = s.allocator();
    const one = try a.alloc(u8, 8);
    const two = try a.alloc(u8, 8);
    const three = try a.alloc(u8, 8);
    try testing.expect(s.owns(@intFromPtr(one.ptr)) and s.owns(@intFromPtr(two.ptr)));
    try testing.expect(!s.owns(@intFromPtr(three.ptr)));
    // An unguarded block grows like any other.
    const grown = try a.realloc(three, 4000);
    @memset(grown, 1);
    a.free(grown);
    const freed = @intFromPtr(one.ptr);
    a.free(one);
    try testing.expect(try faults(freed, readByte));
    a.free(two);
    try testing.expectEqual(0, s.live);
}

test "the sanitizer aligns a block as its type asks: a List of 64-byte vectors" {
    if (!Sanitizer.supported) return error.SkipZigTest;
    var s: Sanitizer = .{ .max_live = 8, .noted = true };
    const a = s.allocator();
    const V = @Vector(64, u8);
    const blocks = try a.alignedAlloc(V, .@"64", 3);
    try testing.expect(s.owns(@intFromPtr(blocks.ptr)));
    try testing.expectEqual(0, @intFromPtr(blocks.ptr) % 64);
    for (blocks, 0..) |*v, i| v.* = @splat(@intCast(i));
    try testing.expectEqual(@as(u8, 2), blocks[2][63]);
    a.free(blocks);
    const odd = try a.alloc(@Vector(16, u8), 5);
    try testing.expectEqual(0, @intFromPtr(odd.ptr) % @alignOf(@Vector(16, u8)));
    a.free(odd);
    try testing.expectEqual(0, s.live);
}

test "a fault in freed memory names it" {
    if (!Sanitizer.supported) return error.SkipZigTest;
    const a = sanitizer.allocator();
    const block = try a.alloc(u8, 16);
    const freed = @intFromPtr(block.ptr);
    a.free(block);
    var buf: [256]u8 = undefined;
    const got = try faultsInChild(freed, writeByte, true, &buf);
    try testing.expect(got.faulted);
    var want: [64]u8 = undefined;
    try testing.expectEqualStrings(try std.mem.print(&want, "error: rig: use of freed memory at address 0x{x}\n", .{freed}), got.stderr);
}

test "take clears the alive flag" {
    var alive = true;
    try testing.expectEqual(7, take(&alive, @as(i32, 7)));
    try testing.expect(!alive);
}

test "index bounds and division" {
    try testing.expectEqual(2, index(@as(i32, 2), 3));
    try testing.expectEqual(0, index(0, 1));
    try testing.expectEqual(2, index(@as(u8, 2), 3));
    try testing.expectEqual(2, indexHeld(@as(i64, 2), 3));
    try testing.expectEqual(0, indexHeld(@as(i32, 0), 1));
    try testing.expectEqual(2, indexHeld(@as(u8, 2), 3));
    try testing.expectEqual(@as(?usize, null), heldOffset(@as(i64, -1), 3));
    try testing.expectEqual(@as(?usize, null), heldOffset(@as(i64, std.math.minInt(i64)), 1 << 63));
    try testing.expectEqual(@as(?usize, null), heldOffset(@as(i64, 3), 3));
    try testing.expectEqual(@as(?usize, null), heldOffset(@as(i8, -1), 200));
    try testing.expectEqual(@as(?usize, (1 << 63) - 1), heldOffset(@as(i64, std.math.maxInt(i64)), 1 << 63));
    try testing.expectEqual('b', at(@as([]const u8, "abc"), @as(i64, 1)));
    try testing.expectEqual(2.5, div(@as(f64, 5), 2));
    try testing.expectEqual(-2, div(@as(i64, -5), 2));
}

test "a failure leaving main is shown through the glue, and its fields dropped" {
    // Compiled here, as emit calls them.
    _ = &reportFailure;
    _ = &failMainReported;
    TestErrorGlue.drops.store(0, .seq_cst);
    var data: ErrData = undefined;
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    showFailure(error.WithData, &data, &w);
    try std.testing.expectEqualStrings("error: WithData\n", w.buffered());
    dropErrorData(error.WithData, &data);
    dropErrorData(error.Plain, &data);
    try std.testing.expectEqual(@as(usize, 1), TestErrorGlue.drops.load(.seq_cst));
}

// -----------------------------------------------------------------
// the CPUs the program may run on
// -----------------------------------------------------------------

/// `task.cpus()`: the CPUs this process may run on. Every count is within
/// its affinity mask, capped at its container's CPU quota rounded up, and
/// at least 1, with `fast_cores <= cores <= threads` and
/// `fast_cores <= fast_threads <= threads`.
pub const Cpus = struct {
    /// Hardware threads: logical CPUs, one per thread of each core.
    threads: usize,
    /// Physical cores, the threads of one core counted once.
    cores: usize,
    /// The cores of the fastest kind it may run on: every core on a
    /// machine with one kind.
    fast_cores: usize,
    /// The threads of those cores.
    fast_threads: usize,
    /// The container's CPU quota in CPUs, or null outside one.
    quota: ?f64 = null,
};

/// `cpus()`'s answer once it is known: `[0]` is 1, then the four counts
/// and the quota's bits, 0 for none (a quota is never 0).
var cpus_known_var: [6]u64 = @splat(0);
const cpus_known = split.cell(&cpus_known_var, "runtime.cpus_known");

/// The CPUs this process may run on, worked out at the first call and
/// kept, so a program that never calls it pays nothing; first calls that
/// race each work it out and agree.
pub fn cpus() Cpus {
    if (@atomicLoad(u64, &cpus_known[0], .acquire) == 0) {
        const found = detectCpus();
        @atomicStore(u64, &cpus_known[1], found.threads, .monotonic);
        @atomicStore(u64, &cpus_known[2], found.cores, .monotonic);
        @atomicStore(u64, &cpus_known[3], found.fast_cores, .monotonic);
        @atomicStore(u64, &cpus_known[4], found.fast_threads, .monotonic);
        @atomicStore(u64, &cpus_known[5], if (found.quota) |q| @bitCast(q) else 0, .monotonic);
        @atomicStore(u64, &cpus_known[0], 1, .release);
        return found;
    }
    const quota = @atomicLoad(u64, &cpus_known[5], .monotonic);
    return .{
        .threads = @intCast(@atomicLoad(u64, &cpus_known[1], .monotonic)),
        .cores = @intCast(@atomicLoad(u64, &cpus_known[2], .monotonic)),
        .fast_cores = @intCast(@atomicLoad(u64, &cpus_known[3], .monotonic)),
        .fast_threads = @intCast(@atomicLoad(u64, &cpus_known[4], .monotonic)),
        .quota = if (quota == 0) null else @bitCast(quota),
    };
}

/// The CPUs by the system's own account; on a system this does not
/// read, its logical CPUs, each taken as a fast core of its own.
fn detectCpus() Cpus {
    return switch (builtin.os.tag) {
        .linux => linuxCpus(),
        .macos => macCpus(),
        else => sameCpus(std.Thread.getCpuCount() catch 1),
    };
}

/// `n` logical CPUs, each taken as a fast core of its own: what a system
/// that does not say gives.
fn sameCpus(n: usize) Cpus {
    const m = @max(1, n);
    return .{ .threads = m, .cores = m, .fast_cores = m, .fast_threads = m };
}

/// `c` with every count at least 1 and in order, capped at `quota`
/// rounded up. Capping `threads` caps the others, which are kept under it.
fn settleCpus(c: Cpus, quota: ?f64) Cpus {
    const cap: usize = if (quota) |q| @intFromFloat(@max(1, @min(@ceil(q), 1 << 20))) else std.math.maxInt(usize);
    const threads = @max(1, @min(c.threads, cap));
    const cores = std.math.clamp(c.cores, 1, threads);
    const fast_threads = std.math.clamp(c.fast_threads, 1, threads);
    const fast_cores = std.math.clamp(c.fast_cores, 1, @min(cores, fast_threads));
    return .{ .threads = threads, .cores = cores, .fast_cores = fast_cores, .fast_threads = fast_threads, .quota = quota };
}

/// macOS has no affinity masks and no quotas: its logical CPUs and
/// physical cores, and its performance cores (level 0) as the fast ones,
/// or every core on a machine without performance levels.
fn macCpus() Cpus {
    const threads = sysctlCount("hw.logicalcpu") orelse return sameCpus(std.Thread.getCpuCount() catch 1);
    const cores = sysctlCount("hw.physicalcpu") orelse threads;
    const fast: Cpus = if (macPerformanceCores()) |n|
        .{ .threads = threads, .cores = cores, .fast_cores = n, .fast_threads = sysctlCount("hw.perflevel0.logicalcpu") orelse n }
    else
        .{ .threads = threads, .cores = cores, .fast_cores = cores, .fast_threads = threads };
    return settleCpus(fast, null);
}

/// macOS's performance cores, when the machine has performance levels.
pub fn macPerformanceCores() ?u32 {
    if (builtin.os.tag != .macos) return null;
    return sysctlCount("hw.perflevel0.physicalcpu");
}

fn sysctlCount(name: [*:0]const u8) ?u32 {
    if (builtin.os.tag != .macos) return null;
    var n: c_int = 0;
    var size: usize = @sizeOf(c_int);
    if (std.c.sysctlbyname(name, &n, &size, null, 0) != 0 or n <= 0) return null;
    return @intCast(n);
}

/// Linux's CPUs by number, as wide as its affinity mask.
const CpuSet = std.bit_set.Static(1024);

/// The mask's own count stands in for `getCpuCount`, which a mask wider
/// than `CpuSet` would crash; such a mask gives 1. A topology file that
/// cannot be read leaves every allowed CPU a fast core of its own.
fn linuxCpus() Cpus {
    const linux = std.os.linux;
    const files: LinuxCpuFiles = .{};
    const quota = cgroupQuota(files);
    var allowed: CpuSet = .empty;
    if (linux.errno(linux.sched_getaffinity(0, @sizeOf(@TypeOf(allowed.masks)), &allowed.masks)) != .SUCCESS) return settleCpus(sameCpus(1), quota);
    const found = countCpus(&allowed, files, null) catch sameCpus(allowed.count());
    return settleCpus(found, quota);
}

/// One thread of each physical core among a mask, the first of each:
/// `all` holds every core's, `fast` the fast cores' (`countCpus`).
pub const CoreThreads = struct { all: CpuSet = .empty, fast: CpuSet = .empty };

/// Where the scheduler's workers run on Linux (`sched.placeWorkers`): the
/// process's affinity mask as its workers first started, and one thread
/// of each physical core in it.
pub const Placement = struct {
    allowed: CpuSet = .empty,
    cores: CoreThreads = .{},

    /// The CPUs `n` workers run on: one thread of each fast core while
    /// there are no more workers than fast cores, of each core while no
    /// more than cores, so no two workers share a core's threads while a
    /// core is free; past that, the whole mask. Each worker may run on
    /// any of them, and the kernel moves it off a busy one.
    pub fn cpusFor(p: *const Placement, n: usize) *const CpuSet {
        if (n <= p.cores.fast.count()) return &p.cores.fast;
        if (n <= p.cores.all.count()) return &p.cores.all;
        return &p.allowed;
    }
};

/// `workerPlacement`'s answer once read: `placement_state` is 0 before,
/// 1 once read, 2 when it could not be.
var placement_var: Placement = .{};
const placement = split.cell(&placement_var, "runtime.placement");
var placement_state_var: u8 = 0;
const placement_state = split.cell(&placement_state_var, "runtime.placement_state");

/// The workers' placement, read as the workers first start and kept;
/// null off Linux, or when the mask or a topology file cannot be read.
/// Called by one thread at a time (`sched.placeWorkers`, under its lock).
pub fn workerPlacement() ?*const Placement {
    if (builtin.os.tag != .linux) return null;
    if (placement_state.* == 0) {
        placement_state.* = 2;
        // `cpus()` reads the calling thread's mask once and keeps it:
        // read before the placement narrows any worker's, `main`'s among them.
        _ = @call(.never_inline, cpus, .{});
        const linux = std.os.linux;
        if (linux.errno(linux.sched_getaffinity(0, @sizeOf(@TypeOf(placement.allowed.masks)), &placement.allowed.masks)) == .SUCCESS) {
            if (countCpus(&placement.allowed, LinuxCpuFiles{}, &placement.cores)) |_| {
                placement_state.* = 1;
            } else |_| {}
        }
    }
    return if (placement_state.* == 1) placement else null;
}

/// Run the thread `tid` (0 for the calling one) on the CPUs `set`; a
/// failure leaves it where it was.
pub fn runThreadOn(tid: i32, set: *const CpuSet) void {
    if (builtin.os.tag != .linux) return;
    std.os.linux.sched_setaffinity(tid, &set.masks) catch {};
}

/// The threads and physical cores among `allowed`, and the fast ones:
/// those of the fast set `files` names, when `allowed` holds one of them,
/// or else all of them. A machine with no fast set, AMD's and ARM's among
/// them, has every core fast, since Linux names none there. A core counts
/// when any of its threads is allowed. Fails if a file that should be
/// read cannot be.
fn countCpus(allowed: *const CpuSet, files: anytype, firsts: ?*CoreThreads) error{Unreadable}!Cpus {
    var buffer: [512]u8 = undefined;
    var fast = allowed.*;
    if (files.fast(&buffer)) |text| {
        var named = parseCpuList(text) orelse return error.Unreadable;
        named.setIntersection(allowed.*);
        if (named.count() > 0) fast = named;
    } else |err| switch (err) {
        error.Absent => {},
        error.Unreadable => return error.Unreadable,
    }
    var counted: CpuSet = .empty;
    var cores: usize = 0;
    var fast_cores: usize = 0;
    var each = allowed.iterator(.{});
    while (each.next()) |cpu| {
        if (counted.isSet(cpu)) continue;
        const text = files.siblings(cpu, &buffer) catch return error.Unreadable;
        counted.setUnion(parseCpuList(text) orelse return error.Unreadable);
        cores += 1;
        if (fast.isSet(cpu)) fast_cores += 1;
        if (firsts) |f| {
            f.all.set(cpu);
            if (fast.isSet(cpu)) f.fast.set(cpu);
        }
    }
    return .{ .threads = allowed.count(), .cores = cores, .fast_cores = fast_cores, .fast_threads = fast.count() };
}

/// A list as Linux writes one, `0-3,8-11\n`, or null for anything else.
fn parseCpuList(text: []const u8) ?CpuSet {
    var set: CpuSet = .empty;
    const list = std.mem.trim(u8, text, " \t\r\n");
    if (list.len == 0) return set;
    var parts = std.mem.splitScalar(u8, list, ',');
    while (parts.next()) |part| {
        const dash = std.mem.indexOfScalar(u8, part, '-');
        const first = std.fmt.parseInt(usize, part[0 .. dash orelse part.len], 10) catch return null;
        const last = if (dash) |d| std.fmt.parseInt(usize, part[d + 1 ..], 10) catch return null else first;
        if (first > last or last >= CpuSet.bit_length) return null;
        set.setRangeValue(.{ .start = first, .end = last + 1 }, true);
    }
    return set;
}

/// The container's CPU quota in CPUs: the smallest any cgroup on the
/// process's path sets, from cgroup v2's `cpu.max` or v1's
/// `cpu.cfs_quota_us` over `cpu.cfs_period_us`, each directory from the
/// process's own up to the hierarchy's root. Walking up finds the
/// container's own files where its cgroup is the root it sees. Null when
/// none sets one, or `/proc/self/cgroup` cannot be read.
fn cgroupQuota(files: anytype) ?f64 {
    var buffer: [4096]u8 = undefined;
    const text = files.read("/proc/self/cgroup", &buffer) catch return null;
    var quota: ?f64 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        // `ID:CONTROLLERS:PATH`, v2's `0::PATH`.
        var parts = std.mem.splitScalar(u8, line, ':');
        const id = parts.next() orelse continue;
        const controllers = parts.next() orelse continue;
        const path = parts.rest();
        if (path.len == 0 or path[0] != '/') continue;
        if (std.mem.eql(u8, id, "0") and controllers.len == 0) {
            quota = smallerQuota(quota, walkQuota(files, "/sys/fs/cgroup", path, .v2));
            continue;
        }
        var names = std.mem.splitScalar(u8, controllers, ',');
        while (names.next()) |name| if (std.mem.eql(u8, name, "cpu")) {
            quota = smallerQuota(quota, walkQuota(files, "/sys/fs/cgroup/cpu", path, .v1));
            quota = smallerQuota(quota, walkQuota(files, "/sys/fs/cgroup/cpu,cpuacct", path, .v1));
        };
    }
    return quota;
}

fn smallerQuota(a: ?f64, b: ?f64) ?f64 {
    const x = a orelse return b;
    const y = b orelse return a;
    return @min(x, y);
}

const CgroupVersion = enum { v1, v2 };

/// The smallest quota set in `top ++ path` or a directory above it, up
/// to `top`. A path too long for the buffer gives none.
fn walkQuota(files: anytype, top: []const u8, path: []const u8, version: CgroupVersion) ?f64 {
    var dir: [512]u8 = undefined;
    const name_room = "/cpu.cfs_period_us".len + 1;
    if (top.len + path.len + name_room > dir.len) return null;
    @memcpy(dir[0..top.len], top);
    @memcpy(dir[top.len..][0..path.len], path);
    var end = top.len + path.len;
    while (end > top.len and dir[end - 1] == '/') end -= 1;
    var quota: ?f64 = null;
    while (true) {
        quota = smallerQuota(quota, readQuota(files, &dir, end, version));
        if (end == top.len) return quota;
        end = top.len + (std.mem.lastIndexOfScalar(u8, dir[top.len..end], '/') orelse 0);
    }
}

/// The quota the cgroup directory `dir[0..len]` sets, if any.
fn readQuota(files: anytype, dir: *[512]u8, end: usize, version: CgroupVersion) ?f64 {
    var buffer: [64]u8 = undefined;
    switch (version) {
        .v2 => {
            // `QUOTA PERIOD`, or `max PERIOD` for none.
            const text = files.read(cgroupFile(dir, end, "/cpu.max"), &buffer) catch return null;
            var words = std.mem.tokenizeAny(u8, text, " \n");
            const quota = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
            const period = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
            return quotaOf(quota, period);
        },
        .v1 => {
            // -1 for none.
            const quota_text = files.read(cgroupFile(dir, end, "/cpu.cfs_quota_us"), &buffer) catch return null;
            const quota = std.fmt.parseInt(i64, std.mem.trim(u8, quota_text, " \n"), 10) catch return null;
            if (quota <= 0) return null;
            const period_text = files.read(cgroupFile(dir, end, "/cpu.cfs_period_us"), &buffer) catch return null;
            const period = std.fmt.parseInt(u64, std.mem.trim(u8, period_text, " \n"), 10) catch return null;
            return quotaOf(@intCast(quota), period);
        },
    }
}

fn quotaOf(quota: u64, period: u64) ?f64 {
    if (quota == 0 or period == 0) return null;
    return @as(f64, @floatFromInt(quota)) / @as(f64, @floatFromInt(period));
}

/// `dir[0..len] ++ name` as a path the system takes.
fn cgroupFile(dir: *[512]u8, end: usize, comptime name: []const u8) [:0]const u8 {
    @memcpy(dir[end..][0..name.len], name);
    dir[end + name.len] = 0;
    return dir[0 .. end + name.len :0];
}

const CpuFileError = error{ Absent, Unreadable };

/// Where Linux says which CPUs are fast, on Intel's hybrid chips, and
/// which CPUs are one core's threads, and any other file by its path.
const LinuxCpuFiles = struct {
    fn fast(_: LinuxCpuFiles, buffer: []u8) CpuFileError![]const u8 {
        return readCpuFile("/sys/devices/cpu_core/cpus", buffer);
    }

    fn siblings(_: LinuxCpuFiles, cpu: usize, buffer: []u8) CpuFileError![]const u8 {
        var path: [80]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(&path, "/sys/devices/system/cpu/cpu{d}/topology/thread_siblings_list", .{cpu}, 0) catch return error.Unreadable;
        return readCpuFile(name, buffer);
    }

    fn read(_: LinuxCpuFiles, path: [:0]const u8, buffer: []u8) CpuFileError![]const u8 {
        return readCpuFile(path, buffer);
    }
};

/// A short file's text, read whole. A file that fills `buffer` may go on
/// past it, so it counts as unreadable.
fn readCpuFile(path: [*:0]const u8, buffer: []u8) CpuFileError![]const u8 {
    const linux = std.os.linux;
    const fd: i32 = while (true) {
        const rc = linux.openat(linux.AT.FDCWD, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => break @intCast(rc),
            .INTR => {},
            .NOENT, .NOTDIR => return error.Absent,
            else => return error.Unreadable,
        }
    };
    defer _ = linux.close(fd);
    var filled: usize = 0;
    while (filled < buffer.len) {
        const rc = linux.read(fd, buffer[filled..].ptr, buffer.len - filled);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return error.Unreadable,
        }
        if (rc == 0) return buffer[0..filled];
        filled += rc;
    }
    return error.Unreadable;
}

/// Linux's files as text: `fast` as `/sys/devices/cpu_core/cpus` holds
/// it, each CPU's siblings by `cpu_siblings[cpu]`, and any other file by
/// its path in `paths`. A null, or a path not listed, is a file that is
/// not there; `unreadable` is one that cannot be read.
const TestCpuFiles = struct {
    fast_text: ?[]const u8 = null,
    fast_unreadable: bool = false,
    cpu_siblings: []const ?[]const u8 = &.{},
    paths: []const [2][]const u8 = &.{},

    fn fast(self: TestCpuFiles, buffer: []u8) CpuFileError![]const u8 {
        _ = buffer;
        if (self.fast_unreadable) return error.Unreadable;
        return self.fast_text orelse error.Absent;
    }

    fn siblings(self: TestCpuFiles, cpu: usize, buffer: []u8) CpuFileError![]const u8 {
        _ = buffer;
        if (cpu >= self.cpu_siblings.len) return error.Absent;
        return self.cpu_siblings[cpu] orelse error.Absent;
    }

    fn read(self: TestCpuFiles, path: [:0]const u8, buffer: []u8) CpuFileError![]const u8 {
        _ = buffer;
        for (self.paths) |p| if (std.mem.eql(u8, p[0], path)) return p[1];
        return error.Absent;
    }
};

fn testCpuSet(text: []const u8) CpuSet {
    return parseCpuList(text).?;
}

/// `threads`, `cores`, `fast_cores`, `fast_threads`, as `countCpus` gives
/// them for `allowed`.
fn expectCpus(expected: [4]usize, allowed: []const u8, files: TestCpuFiles) !void {
    const c = try countCpus(&testCpuSet(allowed), files, null);
    try std.testing.expectEqual(expected, [4]usize{ c.threads, c.cores, c.fast_cores, c.fast_threads });
}

fn expectSettled(expected: [4]usize, c: Cpus, quota: ?f64) !void {
    const s = settleCpus(c, quota);
    try std.testing.expectEqual(expected, [4]usize{ s.threads, s.cores, s.fast_cores, s.fast_threads });
    try std.testing.expectEqual(quota, s.quota);
}

test "a CPU list is read as Linux writes it" {
    const set = testCpuSet("0-3,8-11\n");
    try std.testing.expectEqual(@as(usize, 8), set.count());
    try std.testing.expect(set.isSet(0) and set.isSet(3) and set.isSet(8) and set.isSet(11));
    try std.testing.expect(!set.isSet(4) and !set.isSet(7) and !set.isSet(12));
    try std.testing.expectEqual(@as(usize, 2), testCpuSet("0,5").count());
    try std.testing.expectEqual(@as(usize, 1), testCpuSet("7\n").count());
    try std.testing.expectEqual(@as(usize, 0), testCpuSet("\n").count());
    for ([_][]const u8{ "x", "1-", "-1", "3-1", "1,,2", "1:2", "0-1024", "2000" }) |bad|
        try std.testing.expect(parseCpuList(bad) == null);
}

/// A Core Ultra 9 185H (pup): six cores of two threads, 0 and 5 one of
/// them; ten single-thread slower cores, `cpu_core` naming none of those.
const test_hybrid_siblings = [_]?[]const u8{ "0,5", "1-2", "1-2", "3-4", "3-4", "0,5", "6-7", "6-7", "8-9", "8-9", "10-11", "10-11", "12", "13", "14", "15", "16", "17", "18", "19", "20", "21" };
const test_hybrid: TestCpuFiles = .{ .fast_text = "0-11\n", .cpu_siblings = &test_hybrid_siblings };

/// An EPYC 9B45 VM (burst): 48 cores of two threads, `i` and `i + 48`,
/// and no fast set.
const test_epyc_siblings = siblings: {
    @setEvalBranchQuota(100_000);
    var s: [96]?[]const u8 = undefined;
    for (&s, 0..) |*each, i| each.* = std.fmt.comptimePrint("{d},{d}", .{ i % 48, i % 48 + 48 });
    break :siblings s;
};
const test_epyc: TestCpuFiles = .{ .cpu_siblings = &test_epyc_siblings };

test "a hybrid machine with shared threads counts every core once, and its fast ones" {
    try expectCpus(.{ 22, 16, 6, 12 }, "0-21", test_hybrid);
    try expectCpus(.{ 12, 6, 6, 12 }, "0-11", test_hybrid);
    try expectCpus(.{ 1, 1, 1, 1 }, "3", test_hybrid);
}

test "a machine of one kind with shared threads has every core fast" {
    try expectCpus(.{ 96, 48, 48, 96 }, "0-95", test_epyc);
    try expectCpus(.{ 8, 8, 8, 8 }, "0-7", test_epyc);
    try expectCpus(.{ 8, 4, 4, 8 }, "0-3,48-51", test_epyc);
}

test "a core counts when any of its threads is allowed" {
    // 0 and 5 are one core; so are 3 and 4.
    try expectCpus(.{ 2, 1, 1, 2 }, "0,5", test_hybrid);
    try expectCpus(.{ 2, 2, 2, 2 }, "5,3", test_hybrid);
    try expectCpus(.{ 4, 3, 3, 4 }, "0,3,5,8", test_hybrid);
    try expectCpus(.{ 3, 2, 1, 2 }, "0,5,12", test_hybrid);
}

test "a fast core allowed leaves the slower ones out of the fast; none allowed makes them fast" {
    try expectCpus(.{ 9, 9, 1, 1 }, "0,12-19", test_hybrid);
    try expectCpus(.{ 8, 8, 8, 8 }, "12-19", test_hybrid);
    try expectCpus(.{ 1, 1, 1, 1 }, "20", test_hybrid);
}

test "a machine with no fast set has every physical core fast" {
    const siblings = [_]?[]const u8{ "0,4", "1,5", "2,6", "3,7", "0,4", "1,5", "2,6", "3,7" };
    const files: TestCpuFiles = .{ .cpu_siblings = &siblings };
    try expectCpus(.{ 8, 4, 4, 8 }, "0-7", files);
    try expectCpus(.{ 3, 2, 2, 3 }, "0,4,1", files);
}

test "a fast set that names nothing allowed, or nothing at all, makes every allowed core fast" {
    const siblings = [_]?[]const u8{ "0", "1", "2", "3" };
    try expectCpus(.{ 4, 4, 4, 4 }, "0-3", .{ .fast_text = "\n", .cpu_siblings = &siblings });
    try expectCpus(.{ 2, 2, 2, 2 }, "0,1", .{ .fast_text = "2-3", .cpu_siblings = &siblings });
}

test "a file that cannot be read gives up" {
    const missing = [_]?[]const u8{ "0", null };
    const files: TestCpuFiles = .{ .cpu_siblings = &missing };
    try std.testing.expectError(error.Unreadable, countCpus(&testCpuSet("0,1"), files, null));
    try expectCpus(.{ 1, 1, 1, 1 }, "0", files);
    const bad = [_]?[]const u8{"zero"};
    try std.testing.expectError(error.Unreadable, countCpus(&testCpuSet("0"), TestCpuFiles{ .cpu_siblings = &bad }, null));
    try std.testing.expectError(error.Unreadable, countCpus(&testCpuSet("0"), TestCpuFiles{ .fast_unreadable = true, .cpu_siblings = &missing }, null));
    try std.testing.expectError(error.Unreadable, countCpus(&testCpuSet("0"), TestCpuFiles{ .fast_text = "junk", .cpu_siblings = &missing }, null));
}

/// The placement of `n` workers on `allowed` by `files`, as a CPU list.
fn expectPlaced(expected: []const u8, n: usize, allowed: []const u8, files: TestCpuFiles) !void {
    var p: Placement = .{ .allowed = testCpuSet(allowed) };
    _ = try countCpus(&p.allowed, files, &p.cores);
    try std.testing.expect(std.meta.eql(testCpuSet(expected), p.cpusFor(n).*));
}

test "workers run on one thread of each fast core, then of each core, then on the whole mask" {
    // pup: six fast cores of two threads, ten slower cores of one.
    try expectPlaced("0,1,3,6,8,10", 4, "0-21", test_hybrid);
    try expectPlaced("0,1,3,6,8,10", 6, "0-21", test_hybrid);
    try expectPlaced("0,1,3,6,8,10,12-21", 7, "0-21", test_hybrid);
    try expectPlaced("0,1,3,6,8,10,12-21", 16, "0-21", test_hybrid);
    try expectPlaced("0-21", 17, "0-21", test_hybrid);
    // pup's fast cores alone (CPUs 0-11): six, then all twelve.
    try expectPlaced("0,1,3,6,8,10", 6, "0-11", test_hybrid);
    try expectPlaced("0-11", 8, "0-11", test_hybrid);
    // Its slower cores alone are the fast ones there, a thread each.
    try expectPlaced("12-19", 8, "12-19", test_hybrid);
    // A core with one thread allowed is placed on it.
    try expectPlaced("3,5", 2, "5,3,4", test_hybrid);
    // burst: 48 cores of two threads, `i` and `i + 48`, all fast.
    try expectPlaced("0-47", 4, "0-95", test_epyc);
    try expectPlaced("0-47", 48, "0-95", test_epyc);
    try expectPlaced("0-95", 49, "0-95", test_epyc);
    try expectPlaced("0-3", 4, "0-3,48-51", test_epyc);
}

test "every count is at least 1 and in order, and a quota caps them rounded up" {
    const pup: Cpus = .{ .threads = 22, .cores = 16, .fast_cores = 6, .fast_threads = 12 };
    const burst: Cpus = .{ .threads = 96, .cores = 48, .fast_cores = 48, .fast_threads = 96 };
    try expectSettled(.{ 22, 16, 6, 12 }, pup, null);
    try expectSettled(.{ 4, 4, 4, 4 }, burst, 4.0);
    try expectSettled(.{ 3, 3, 3, 3 }, burst, 2.5);
    try expectSettled(.{ 2, 2, 2, 2 }, burst, 1.01);
    try expectSettled(.{ 1, 1, 1, 1 }, burst, 0.5);
    try expectSettled(.{ 12, 12, 6, 12 }, pup, 12.0);
    try expectSettled(.{ 22, 16, 6, 12 }, pup, 64.0);
    try expectSettled(.{ 1, 1, 1, 1 }, .{ .threads = 0, .cores = 0, .fast_cores = 0, .fast_threads = 0 }, null);
    try expectSettled(.{ 4, 4, 2, 2 }, .{ .threads = 4, .cores = 9, .fast_cores = 3, .fast_threads = 2 }, null);
}

test "a cgroup v2 quota is read from cpu.max, the smallest on the path" {
    const whole: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "0::/docker/abc\n" },
        .{ "/sys/fs/cgroup/docker/abc/cpu.max", "400000 100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, 4.0), cgroupQuota(whole));
    const fractional: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "0::/kubepods.slice/pod1.slice/cri-1.scope\n" },
        .{ "/sys/fs/cgroup/kubepods.slice/pod1.slice/cri-1.scope/cpu.max", "max 100000\n" },
        .{ "/sys/fs/cgroup/kubepods.slice/pod1.slice/cpu.max", "250000 100000\n" },
        .{ "/sys/fs/cgroup/kubepods.slice/cpu.max", "800000 100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, 2.5), cgroupQuota(fractional));
    // A container whose own cgroup is the root it sees.
    const namespaced: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "0::/system.slice/docker-1.scope\n" },
        .{ "/sys/fs/cgroup/cpu.max", "150000 100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, 1.5), cgroupQuota(namespaced));
    const at_top: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "0::/\n" },
        .{ "/sys/fs/cgroup/cpu.max", "50000 100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, 0.5), cgroupQuota(at_top));
}

test "a cgroup v1 quota is read from cfs_quota_us over cfs_period_us" {
    const set: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "12:memory:/docker/abc\n4:cpu,cpuacct:/docker/abc\n1:name=systemd:/docker/abc\n" },
        .{ "/sys/fs/cgroup/cpu,cpuacct/docker/abc/cpu.cfs_quota_us", "300000\n" },
        .{ "/sys/fs/cgroup/cpu,cpuacct/docker/abc/cpu.cfs_period_us", "100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, 3.0), cgroupQuota(set));
    const unset: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "4:cpuacct,cpu:/\n" },
        .{ "/sys/fs/cgroup/cpu/cpu.cfs_quota_us", "-1\n" },
        .{ "/sys/fs/cgroup/cpu/cpu.cfs_period_us", "100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, null), cgroupQuota(unset));
}

test "no quota without a cgroup file, a limit, or a readable one" {
    try std.testing.expectEqual(@as(?f64, null), cgroupQuota(TestCpuFiles{}));
    const host: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "0::/user.slice/user-1000.slice/session-1.scope\n" },
        .{ "/sys/fs/cgroup/user.slice/cpu.max", "max 100000\n" },
    } };
    try std.testing.expectEqual(@as(?f64, null), cgroupQuota(host));
    const junk: TestCpuFiles = .{ .paths = &.{
        .{ "/proc/self/cgroup", "0::/a\nnonsense\n" },
        .{ "/sys/fs/cgroup/a/cpu.max", "lots 0\n" },
        .{ "/sys/fs/cgroup/cpu.max", "100000 0\n" },
    } };
    try std.testing.expectEqual(@as(?f64, null), cgroupQuota(junk));
    const long_path = "0::/" ++ @as([600]u8, @splat('a')) ++ "\n";
    try std.testing.expectEqual(@as(?f64, null), cgroupQuota(TestCpuFiles{ .paths = &.{.{ "/proc/self/cgroup", long_path }} }));
}

test "this machine's CPUs are each at least one, in order, and kept" {
    const c = cpus();
    try std.testing.expect(1 <= c.fast_cores and c.fast_cores <= c.cores and c.cores <= c.threads);
    try std.testing.expect(c.fast_cores <= c.fast_threads and c.fast_threads <= c.threads);
    if (c.quota == null) try std.testing.expect(c.threads <= @max(1, std.Thread.getCpuCount() catch 1));
    try std.testing.expectEqual(c, cpus());
}

test "orderIsIdentity: an enum's variant with fields counts its fields" {
    const name = .{ .module = "", .name = .{"Shape"} };
    const Shape = union(enum) {
        dot: void,
        circle: struct { r: i64 },
        pub const __rig_name = name;
    };
    const Holds = union(enum) {
        dot: void,
        at: struct { p: *i64 },
        pub const __rig_name = name;
    };
    try std.testing.expect(comptime orderIsIdentity(Shape));
    try std.testing.expect(!comptime orderIsIdentity(Holds));
    try std.testing.expect(!comptime orderIsIdentity(struct { r: i64 }));
}

/// Run `child` in a child process; its exit status.
fn statusOfChild(comptime child: fn () u8) !u8 {
    const sys = std.posix.system;
    const pid = sys.fork();
    if (pid == 0) sys.exit(child());
    var status: i32 = 0;
    if (builtin.target.os.tag == .linux) {
        if (std.posix.errno(sys.waitpid(@intCast(pid), &status, 0)) != .SUCCESS) return error.WaitFailed;
    } else if (sys.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    if (status & 0x7f != 0) return error.Signaled;
    return @intCast((status >> 8) & 0xff);
}

/// Fill the pipe `fd` writes to, through a flag cleared again; how many
/// bytes it took.
fn fillPipe(fd: i32) usize {
    const sys = std.posix.system;
    const nonblock: u32 = @bitCast(std.posix.O{ .NONBLOCK = true });
    _ = sys.fcntl(fd, std.posix.F.SETFL, @as(usize, nonblock));
    const chunk: [512]u8 = @splat('f');
    var filled: usize = 0;
    for ([_]usize{ chunk.len, 1 }) |size| while (true) {
        const rc = sys.write(fd, &chunk, size);
        if (std.posix.errno(rc) != .SUCCESS) break;
        filled += @intCast(rc);
    };
    _ = sys.fcntl(fd, std.posix.F.SETFL, @as(usize, 0));
    return filled;
}

/// Read `n` bytes from `fd` into `buf`, or fewer at its end.
fn readSome(fd: i32, buf: []u8) usize {
    var got: usize = 0;
    while (got < buf.len) {
        const n = std.posix.read(fd, buf[got..]) catch break;
        if (n == 0) break;
        got += n;
    }
    return got;
}

test "an edge of stdout's room read while the output lock is held is written by its holder" {
    if (builtin.os.tag != .linux and !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    const Child = struct {
        fn run() u8 {
            const sys = std.posix.system;
            var fds: [2]i32 = undefined;
            if (std.posix.errno(sys.pipe(&fds)) != .SUCCESS) return 1;
            _ = sys.dup2(fds[1], 1);
            const w = stdout();
            if (stdout_kind.* != .pipe) return 2;
            const filled = fillPipe(1);
            w.writeAll("room\n") catch return 3;
            // A worker on its way to sleep holds the lock: stdout is full,
            // so nothing is written and the bytes are left for its room.
            if (!tryLockOutput()) return 4;
            writeLeft();
            if (!stdout_left.* or w.end != 5) return 5;
            // The reader drains the pipe, and another worker reads the
            // edge while the lock is held.
            var drain: [4096]u8 = undefined;
            var drained: usize = 0;
            while (drained < filled) drained += readSome(fds[0], drain[0..@min(drain.len, filled - drained)]);
            stdoutRoom();
            if (w.end != 5) return 6;
            // Its holder writes for it as it lets go.
            unlockOutput();
            if (w.end != 0) return 7;
            var got: [5]u8 = undefined;
            if (readSome(fds[0], &got) != 5 or !std.mem.eql(u8, &got, "room\n")) return 8;
            return 0;
        }
    };
    try testing.expectEqual(0, try statusOfChild(Child.run));
}

test "a program started without stdin, stdout, or stderr gets /dev/null there, the other way" {
    if (builtin.os.tag != .linux and !builtin.os.tag.isDarwin()) return error.SkipZigTest;
    const Child = struct {
        fn run() u8 {
            const sys = std.posix.system;
            for (0..3) |fd| _ = sys.close(@intCast(fd));
            holdStandardDescriptors();
            for (0..3) |fd| {
                if (std.posix.errno(sys.fcntl(@intCast(fd), std.posix.F.GETFD, @as(usize, 0))) != .SUCCESS) return 1;
            }
            // A write of stdout or stderr fails as it does with them closed.
            if (std.posix.errno(sys.write(1, "x", 1)) != .BADF) return 2;
            if (std.posix.errno(sys.write(2, "x", 1)) != .BADF) return 3;
            var b: [1]u8 = undefined;
            if (std.posix.errno(sys.read(0, &b, 1)) != .BADF) return 4;
            // What the program opens next lands past them.
            var fds: [2]i32 = undefined;
            if (std.posix.errno(sys.pipe(&fds)) != .SUCCESS) return 5;
            if (fds[0] < 3 or fds[1] < 3) return 6;
            return 0;
        }
    };
    try testing.expectEqual(0, try statusOfChild(Child.run));
}

test "Linux's fstat gives a descriptor's type as statx does" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var fds: [2]i32 = undefined;
    try testing.expectEqual(.SUCCESS, std.posix.errno(std.os.linux.pipe(&fds)));
    defer for (fds) |fd| {
        _ = std.os.linux.close(fd);
    };
    const mode = linuxFstatMode(fds[0]) orelse return error.NoMode;
    try testing.expectEqual(std.posix.S.IFIFO, mode & std.posix.S.IFMT);
    try testing.expectEqual(linuxMode(fds[0]).?, mode);
    try testing.expectEqual(null, linuxMode(-1));
}
