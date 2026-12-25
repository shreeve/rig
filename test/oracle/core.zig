//! The core the oracle checks: a function body lowered to vars and
//! straight-line ops in basic blocks, with every statement temporary a
//! hidden var and the evaluation order written out (lower.zig). The
//! dataflow (flow.zig) reads nothing else.

const std = @import("std");
const lib = @import("rig_lib");
const kinds = @import("kinds.zig");

pub const TypeId = lib.sema.TypeId;
pub const VarId = u32;
pub const LoanId = u32;
pub const BlockId = u32;

/// The checks, each named for the Core sentence it enforces (flow.zig).
pub const Rule = enum {
    /// s1, s2, §5: a name is used only while it holds a value, and a
    /// field moved out of it only once assigned again; no use touches
    /// all of a partly moved name but assigning it.
    C1,
    /// s1: a bare name of an owner, handle, or write view never copies.
    C2,
    /// s2, §5: `<` leaves its source done: a whole binding moves,
    /// `<p.f` takes an optional of a binding that can be assigned, a
    /// field of an object a local or parameter owns moves like a name,
    /// and no other place is moved out of.
    C3,
    /// s5, s6: no access conflicts with a live loan.
    C4,
    /// s3, s6, §3: nothing is dropped while a loan of it is live.
    C5,
    /// s7: a result views only what the function was given views of.
    C6,
    /// §5: nothing moves out through a view.
    C7,
    /// §6: parameters and fixed bindings are never reassigned.
    B1,
    /// §7: deferred code moves or drops only what it declares.
    B2,
    /// §7: a closure's body uses what it captured, and never moves,
    /// drops, or reassigns it: the closure may be called again.
    B3,
    /// §7: a stack closure is called, bound, or viewed; it never leaves
    /// the function that writes it.
    B4,
    /// s9: an owned closure, a Cell, or a Signal holds no value that
    /// carries a loan; nor does an actor's value or a channel, and none
    /// of them holds a task, which may always carry one
    /// (docs/design/concurrency.md, "Loans and structure", rule 3).
    C8,
    /// §5: a value never holds a view of itself: what is stored in a
    /// var carries no loan on that var, but the views it goes in by.
    C9,
    /// s3: no path of a body declared `-> Never` returns or reaches its
    /// end.
    N1,
    /// s4: `?` promises that nothing changes, so no marked call changes
    /// what a handle seen through a read view (a `?T`, or a `[]T` of its
    /// elements) reaches: a Cell's or Signal's change, an actor's `!@`
    /// method, and a select arm that receives or sends each need a
    /// handle the task holds (SPEC "Cell", "Actors", "Channels").
    C10,
    /// §4: an API object goes to a task only by the crossing bound its
    /// braces or API name, as its form's row says (`kinds.objectCrosses`).
    T1,
    /// SPEC §18, "Loans": a task given a write view keeps its write loan
    /// while it runs, and no value holds a write view (§5), so it is bound
    /// to a local where it is made and waited for there: nothing else
    /// moves it, but a stack closure that keeps it to itself. §5: one that
    /// gives a write view is waited for or dropped where it is bound, or
    /// given to a call that waits for it, `task.all` or a closure called
    /// once, whatever it was given.
    T2,
    /// s3, §7: a task, or a set of tasks, that can fail and that a name
    /// owns directly is not dropped unasked, nor is one no name owns yet:
    /// it is waited for, canceled, moved, or given up, by `<t`, or by
    /// `errdefer <t` where an error leaves the function.
    T3,
    /// §5: "Write views are not stored": a `!T` is a parameter, self, a
    /// result, or a local, and never a field, an element, a type argument,
    /// or what a handle or a box holds, whatever name the type goes by
    /// (`M.Item` of an `M` whose `Item` is a `!String`). A task does not
    /// store the write view it gives, but its type is never written, nor
    /// stands for a type parameter.
    W1,
};

pub const Finding = struct {
    rule: Rule,
    pos: u32,
    reason: []const u8,
};

pub const Var = struct {
    name: []const u8,
    ty: TypeId,
    kind: kinds.Kind,
    /// Values of the type may carry a loan (a view, or something holding one).
    holds_views: bool,
    /// Values may hold a `?T`, `!T`, or slice: a loan that points at a
    /// place, which a value copied out through it does not carry.
    holds_pointers: bool,
    /// Values may hold a write view: a write loan flowing into it stays
    /// a write loan (a container of write views, Core §5).
    holds_writes: bool = false,
    /// What a write view here views changes by a marked call (a Cell, or a
    /// value that holds one): `!h` of it limits `h` as `?h` does (Core §4).
    marked: bool = false,
    /// Dropping it runs a user `drop` body, which reads what it views.
    drop_reads: bool,
    hidden: bool = false,
    param: bool = false,
    /// A value the body made, a `+x` or a call's result, that may be of
    /// a type parameter's type: a new owner of what it was made of, never
    /// a view of the place it was made from (lower.zig
    /// `madeOfTypeVars`, `Op.made`).
    made_t: bool = false,
    /// In a closure's body: what the closure captured, which its
    /// environment holds for the closure's life.
    capture: bool = false,
    /// In a closure's body: a parameter, whose views last one call.
    call_only: bool = false,
    /// A binding that sees an owner's payload through a view (`match s`,
    /// `if ?o as x`): it reads and views what it sees, never moves it.
    alias: bool = false,
    /// The source of a `for` that sees an array of views where it stands
    /// (`for x in ?a`), typed as the array: it points at the array, as
    /// well as into what the array's views see (`Func.keeps`).
    walks: bool = false,
    /// A task (`Task[T]`), whose write loans keep it where it is bound
    /// (T2).
    task: bool = false,
    /// A task whose wait gives a write view, `(!T)?` and `(!T)!` too (T2).
    gives_write: bool = false,
    /// Values hold a task or a set of tasks, which may always carry a
    /// loan, so no shared home takes one (C8).
    holds_task: bool = false,
    /// A task or a set of tasks that can fail (T3).
    can_fail: bool = false,
    /// A temporary that holds a task only for what takes it: its wait or
    /// cancel (`>t`, `<t.cancel()`), a `task.all`, or a stack closure.
    waits: bool = false,
    /// What a task's wait gives (`>t`, `>ts`): the result of the task's
    /// call, which views only what its type could hold (Core s7), a view
    /// reached through a write view included.
    waited: bool = false,
    pos: u32,

    /// Whether what it holds is a task or a set of tasks that can fail,
    /// its own: a view of one owes nothing, and what a closure called more
    /// than once captured is the closure's (T3).
    pub fn owes(v: Var) bool {
        return v.can_fail and v.kind == .owning and !v.alias and !v.capture;
    }
};

pub const Mode = enum { read, write, reserved };

/// One step of a place's path: a field by name, or any element. Two
/// places of one var conflict unless their paths part at a field (Core
/// s5): an element overlaps every element.
pub const Step = union(enum) { field: []const u8, elem };

/// A field moved out of an object a local or parameter owns (Core §5:
/// "a field of an owned object moves like a name"): the path stays
/// empty, as a moved name does, until it is assigned again.
pub const Hole = struct {
    root: VarId,
    path: []const Step,
};

/// A path of a var (`Op.paths`).
pub const PathOf = struct { v: VarId, path: []const Step };

/// The record of one view. A loan on a write view's referent (`!w` or
/// `?w` with `w: !T`, a view passed on) is `deref`: it limits `w`'s uses, but
/// `w` going out of scope does not end what it views.
pub const Loan = struct {
    root: VarId,
    path: []const Step,
    mode: Mode,
    deref: bool = false,
    /// The caller's loan a parameter carries: on nothing here.
    external: bool = false,
    /// An external loan that lasts one call of a closure: its
    /// parameter's (Core §7).
    call_only: bool = false,
    /// An external loan on what the value a write-view parameter views
    /// itself views, not on that value's place: what a value taken out
    /// through the parameter carries (`Op.untake`).
    held: bool = false,
    /// What a call may have stored in a task's place: the place views what
    /// the loan is on, to write (C4), but a task that writes never gets
    /// into a place, so the one there only reads (T2).
    stored: bool = false,
    /// What the viewed place holds can hold a view: a store through a
    /// write loan may leave one there.
    stores_views: bool = false,
    /// The view is a `?T` or `!T` pointing at the place (not a slice
    /// or a `?String`, which view its bytes).
    pointer: bool = true,
    /// The type of what is viewed: the place, or what a slice slices. A
    /// view carries the loan only where that type could hold what it
    /// views (`Func.keeps`); a loan without one, which marks where a view
    /// is usable (a header's or a match arm's), is carried always.
    ty: TypeId = lib.sema.type_invalid,
    pos: u32,
};

pub const AccessKind = enum {
    /// Copy or read in place: conflicts with a live write or reserved
    /// write loan that is active.
    read,
    /// A reserved write view (a write receiver, two-phase): conflicts
    /// with a live write or reserved loan.
    reserve,
    /// Write, write view, take, or assign: conflicts with any live loan.
    write,
    /// Move or drop of the whole var: conflicts with any live loan.
    whole,
};

pub const Access = struct {
    root: VarId,
    path: []const Step = &.{},
    deref: bool = false,
    kind: AccessKind,
    /// The loan an activation of a reserved view ignores: its own.
    except: ?LoanId = null,
};

/// One of the several results a call gives (`Op.parts`): the var that
/// holds it, and which of the call's vars it carries. Each result
/// carries the loans of only the arguments whose types could hold what
/// its own type views (Core s7, per result).
pub const Part = struct {
    v: VarId,
    /// As `Op.no_result`, for this result.
    no_result: []const VarId = &.{},
    /// As `Op.result_loan`, for this result.
    result_loan: bool = true,
};

/// One op. Its effect, in order: every var in `reads`, `moves`, and
/// `uses` must hold a value (C1); `access` is checked against the loans
/// live here (C4); the loans of `reads` and `moves` and the new `loan`
/// flow into `def` (replacing what it held), into each of `parts`, or
/// `weak` (added to it),
/// filtered by whether its type can hold a view; `moves` are left
/// empty; after a call, each var in `gains` takes the flowing loans (the
/// call may have stored a view in it); `kill` drops a var (C5); `ret`
/// checks what leaves the function (C6).
pub const Op = struct {
    pos: u32,
    what: What,
    reads: []const VarId = &.{},
    moves: []const VarId = &.{},
    uses: []const VarId = &.{},
    /// Vars a return hands back to the caller when they hold a value: the
    /// write-view parameters (live to the end, never required to hold one).
    keep: []const VarId = &.{},
    def: ?VarId = null,
    /// A call that gives several results defines each in its own var,
    /// as it would define `def`.
    parts: []const Part = &.{},
    weak: ?VarId = null,
    loan: ?LoanId = null,
    access: ?Access = null,
    gains: []const VarId = &.{},
    /// Write views the op stores through, or hands to a call: the vars
    /// their write loans are on take the flowing loans too.
    through: []const VarId = &.{},
    kill: ?VarId = null,
    /// For a kill: the end of a statement or scope ("does not live long
    /// enough"), rather than `-x`.
    scope_end: bool = false,
    /// For an op of deferred code: the names with nothing to drop that
    /// are declared after its `defer`, which it may not reach (Core §7).
    later: []const VarId = &.{},
    /// A view reached through a slice or `?String` view stored in `reads`:
    /// it carries that view's loans, not the loans that point at their
    /// holder (Core s7). The flow leaves out pointer loans.
    carry: bool = false,
    /// A call, or a slice made through a view: a slice in what it gives or
    /// stores may view the elements of a place a pointer loan it hands on
    /// is on, where the callee sliced that place (`Vo(r: ?xs[0..])` of an
    /// `xs: ?List[Int]`). What takes such a loan takes the loan on the
    /// elements too (`Func.elems`), which `carry` keeps.
    slices: bool = false,
    /// A deep clone through a view (Core s2): what it makes is a new
    /// owner of what the view sees, carrying what that holds, not the
    /// loan that reaches it. The flow replaces each pointer loan on a
    /// place by the loans that place carries.
    unpoint: bool = false,
    /// A generic body's call whose every write place holds views only
    /// through type parameters: what it stores there carries only the
    /// caller's loans, each loan on a place here standing for what that
    /// place holds (`flow.callerLoans`); a store of a view of a place
    /// here is left to the instance check (lower.zig `typeVarStores`).
    caller_only: bool = false,
    /// A call or `+x` in a generic body that makes a value holding views
    /// only through type parameters (lower.zig `madeOfTypeVars`): each
    /// loan flowing into `def` on a place here stands for what that
    /// place holds (`flow.callerLoans`), as the value is made.
    made: bool = false,
    /// A value taken out of a place (`<p.f`, `swap(!p, v)`), whose
    /// root is `reads[0]` (Core §5: `<` leaves its source done): it
    /// carries what the place's value held and no loan on the place. The
    /// flow replaces each write loan the root's view of the place holds
    /// by what its target holds, and the caller's loan on a write-view
    /// parameter that path reaches by its `held` twin.
    untake: bool = false,
    /// The part of a var in `reads` the op reaches when it reaches less
    /// than all of it and has no access saying so: the places `swap`
    /// exchanges, read through the views the call was given (Core §5:
    /// "A use touches the path it names").
    paths: []const PathOf = &.{},
    /// A take of a field that leaves it moved out (`Func.holes`), not
    /// `none`: an object's field that is not optional.
    hole: ?u32 = null,
    /// What the op makes holds no value that carries a loan (Core s9:
    /// an owned closure's captures); a flowing loan is C8.
    no_loans: bool = false,
    /// A call's result carries the loans of none of these vars of
    /// `reads` and `moves` (Core s7: only of the arguments whose
    /// parameters could hold what it views), nor its own `loan` when
    /// not `result_loan`.
    no_result: []const VarId = &.{},
    result_loan: bool = true,
    /// What a call may store in what it was given write views of (`gains`,
    /// `through`) carries the loans of none of these, nor its own `loan`
    /// (its receiver's) when not `store_loan`.
    no_store: []const VarId = &.{},
    store_loan: bool = true,
    /// A call's write receiver: the write view it is reached through and
    /// its root, which the call's own view of it is not stored in.
    recv_view: ?VarId = null,
    recv_root: ?VarId = null,
    /// A task's call (`f(!x)&`): the task keeps what its call was given
    /// write views of as a write loan until it is waited for (SPEC §18).
    task_writes: bool = false,
    /// Binds the task a task's call made, where it is made (`t = f(!x)&`):
    /// the one move a task given a write view takes but its wait (T2).
    binds_task: bool = false,
    /// For a kill: the program gives the var's task up here, with `<t` or an
    /// `errdefer <t`, or nothing is dropped: a failed guard leaves a payload
    /// where it was (T3).
    given_up: bool = false,
    /// Makes a stack closure: the tasks it took that its body lets out,
    /// into its result or what outlives it (`Func.lets_out`).
    lets_out: []const VarId = &.{},
    /// Writes over a task through a view of it, which cannot wait for it (T3).
    writes_over: bool = false,
    /// Vars that from here on hold a task that can fail with nothing around
    /// it: an optional's or a fallible's, once it is known to be there (T3).
    asks: []const VarId = &.{},
    /// Vars that hold nothing on this path: the results of a call that
    /// failed, or gave `none` (T3).
    absent: []const VarId = &.{},

    pub const What = enum { copy, move, take, view, make, call, assign, use, kill, ret };
};

pub const Block = struct {
    ops: std.ArrayList(Op) = .empty,
    succs: std.ArrayList(BlockId) = .empty,
};

pub const Func = struct {
    vars: std.ArrayList(Var) = .empty,
    loans: std.ArrayList(Loan) = .empty,
    blocks: std.ArrayList(Block) = .empty,
    /// Vars that hold a value on entry: the parameters.
    params: std.ArrayList(VarId) = .empty,
    /// The fields moved out of owned objects (`Op.hole`), one each.
    holes: std.ArrayList(Hole) = .empty,
    /// The first finding the lowering made (C2, C3, C7).
    early: ?Finding = null,
    /// A copy no bound allows (SPEC "Generic bodies"), which rejects the
    /// function where no other rule does.
    uncopied: ?Finding = null,
    /// Why no accept can be given: a form read here as the nearest one the
    /// core has. The rest of the function is checked all the same, and a
    /// finding in it rejects the function.
    unsure: ?[]const u8 = null,
    /// Of a closure's body, found by its check: the parameters whose loans a
    /// task may carry out of it, in its result or in what it was given or
    /// captured to write: tasks it took, or what they are held in (T2).
    lets_out: std.ArrayList(VarId) = .empty,
    /// What a `from` clause says the result views (Core s7), a bit per
    /// parameter in `params`' order; null when the function writes none.
    from: ?u64 = null,
    /// What a `keeps` clause names (Core s7), and which parameters are
    /// views, a bit each in `params`' order; null for a closure.
    keeps_named: ?u64 = null,
    viewed: u64 = 0,
    /// The function is declared `-> Never`.
    never: bool = false,
    /// Per var and loan (var-major, `loans.len` to a var): whether the
    /// var may carry the loan itself. A view carries the loans of only
    /// what could hold what it views (Core s7): a loan on a place whose
    /// type cannot own that memory, nor reach it through a write view,
    /// is not its own; the read views the place holds see the memory,
    /// and the var carries their loans, which its flow brings too.
    /// Empty: every var may carry every loan.
    keep: []const bool = &.{},
    /// The loans `keep` covers per var.
    keep_loans: usize = 0,

    /// Per loan: for a pointer loan, the same loan as a slice of its place
    /// carries it (`Op.slices`), which is no pointer; else null. Empty
    /// where no op may slice.
    elems: []const ?LoanId = &.{},
    /// Per var and loan, as `keep`: whether a slice in the var's value may
    /// view elements that the place the loan is on owns.
    slice_keep: []const bool = &.{},

    /// The loan on the elements that `v` takes with loan `l` (`Op.slices`).
    pub fn elemsOf(f: *const Func, v: VarId, l: usize) ?LoanId {
        if (l >= f.elems.len) return null;
        const e = f.elems[l] orelse return null;
        return if (f.slice_keep[v * f.keep_loans + l]) e else null;
    }

    pub fn keeps(f: *const Func, v: VarId, l: usize) bool {
        if (f.keep.len == 0 or l >= f.keep_loans) return true;
        return f.keep[v * f.keep_loans + l];
    }
};

fn vn(func: *const Func, v: VarId, buf: []u8) []const u8 {
    return std.mem.print(buf, "{s}#{d}", .{ func.vars.items[v].name, v }) catch "?";
}

pub fn dump(func: *const Func, w: *std.Io.Writer) !void {
    var nb: [128]u8 = undefined;
    try w.print("vars:", .{});
    for (func.vars.items, 0..) |v, i| try w.print(" {d}={s}:{s}", .{ i, v.name, @tagName(v.kind) });
    try w.print("\nloans:", .{});
    for (func.loans.items, 0..) |l, i| {
        try w.print(" L{d}={s}{s}", .{ i, @tagName(l.mode), if (l.deref) "*" else "" });
        if (l.external) try w.writeAll("(caller)") else try w.print("({s})", .{vn(func, l.root, &nb)});
    }
    try w.writeAll("\n");
    if (func.early) |f| try w.print("early: {s} @{d} {s}\n", .{ @tagName(f.rule), f.pos, f.reason });
    for (func.blocks.items, 0..) |b, bi| {
        try w.print("b{d}:\n", .{bi});
        for (b.ops.items) |op| {
            try w.print("  @{d} {s}", .{ op.pos, @tagName(op.what) });
            if (op.def) |d| try w.print(" def={s}", .{vn(func, d, &nb)});
            for (op.parts) |p| try w.print(" part={s}", .{vn(func, p.v, &nb)});
            if (op.weak) |d| try w.print(" weak={s}", .{vn(func, d, &nb)});
            if (op.kill) |d| try w.print(" kill={s}", .{vn(func, d, &nb)});
            if (op.loan) |l| try w.print(" new=L{d}", .{l});
            if (op.hole) |h| try w.print(" hole=H{d}", .{h});
            for (op.reads) |v| try w.print(" r:{s}", .{vn(func, v, &nb)});
            for (op.moves) |v| try w.print(" m:{s}", .{vn(func, v, &nb)});
            for (op.uses) |v| try w.print(" u:{s}", .{vn(func, v, &nb)});
            for (op.gains) |v| try w.print(" g:{s}", .{vn(func, v, &nb)});
            for (op.keep) |v| try w.print(" k:{s}", .{vn(func, v, &nb)});
            if (op.access) |acc| try w.print(" {s}({s}{s})", .{ @tagName(acc.kind), vn(func, acc.root, &nb), if (acc.deref) "*" else "" });
            try w.writeAll("\n");
        }
        try w.writeAll("  ->");
        for (b.succs.items) |s| try w.print(" b{d}", .{s});
        try w.writeAll("\n");
    }
}
