//! The ownership checker's abstract state: vars, flows, loans, and their
//! join, and the `Checker` that holds them. Each other file of
//! src/ownership/ holds its part of the checker as functions whose first
//! parameter is the `*Checker`; docs/internals/INTERNALS.md ("Ownership")
//! says which file holds what.

const std = @import("std");
const stable = @import("../stable.zig");
const parser = @import("../parser.zig");
const lir = @import("../lir.zig");
const sema = @import("../sema.zig");
const lowering = @import("../lower.zig");
const diag = @import("../diag.zig");
const self_check = @import("build_options").self_check;
const Sexp = parser.Sexp;
const ir = parser.ir;
const TypeId = sema.TypeId;
const SymbolId = sema.SymbolId;
const Diagnostic = diag.Diagnostic;
const Error = std.mem.Allocator.Error;
const live = @import("live.zig");
const transfer = @import("transfer.zig");
const rules = @import("rules.zig");
const exits = @import("exits.zig");
const generic = @import("generic.zig");
const again = @import("again.zig");
const types = @import("types.zig");
const notes = @import("notes.zig");
const lowered = @import("lowered.zig");
const Place = transfer.Place;

pub const VarId = u32;
/// No var: an empty slot of `Checker.syms`.
const no_var = std.math.maxInt(VarId);

/// Which loans a query looks for: any, or only write loans.
pub const LoanQuery = enum { any, write };

pub const LoanKind = enum(u1) { read, write };

/// The part of a var a place names: the fields after the name (Core §5,
/// "A field is a place of its own"), decided by `resolvePlace` and kept
/// interned in `Paths`. `whole_path` is the var itself.
pub const PathId = u32;

pub const whole_path: PathId = 0;

/// The paths of the places the checker has met: a trie of fields, so a
/// path is a number and its prefixes are its ancestors.
pub const Paths = struct {
    /// The path `i + 1`: its parent and its last field.
    nodes: std.ArrayList(Node) = .empty,
    index: std.HashMapUnmanaged(Key, PathId, KeyContext, std.hash_map.default_max_load_percentage) = .empty,
    /// Each field step's path, by its node: decided by syntax and types
    /// alone, so `resolvePlace` classifies a step once (`extendsPath`).
    steps: std.AutoHashMapUnmanaged(u32, Step) = .empty,

    const Step = struct { path: PathId, ended: bool };

    /// A path is cut at this many fields, which only adds conflicts.
    pub const max_depth = sema.max_path_fields;

    const Node = struct { parent: PathId, field: []const u8, depth: u8 };
    const Key = struct { parent: PathId, field: []const u8 };
    const KeyContext = struct {
        pub fn hash(_: KeyContext, k: Key) u64 {
            var h = std.hash.Wyhash.init(k.parent);
            h.update(k.field);
            return h.final();
        }
        pub fn eql(_: KeyContext, a: Key, b: Key) bool {
            return a.parent == b.parent and std.mem.eql(u8, a.field, b.field);
        }
    };

    pub fn deinit(self: *Paths, gpa: std.mem.Allocator) void {
        self.nodes.deinit(gpa);
        self.index.deinit(gpa);
        self.steps.deinit(gpa);
    }

    /// The path `parent` and then `field`.
    pub fn child(self: *Paths, gpa: std.mem.Allocator, parent: PathId, field: []const u8) Error!PathId {
        const gop = try self.index.getOrPut(gpa, .{ .parent = parent, .field = field });
        if (gop.found_existing) return gop.value_ptr.*;
        errdefer self.index.removeByPtr(gop.key_ptr);
        try self.nodes.append(gpa, .{ .parent = parent, .field = field, .depth = self.depth(parent) + 1 });
        gop.value_ptr.* = @intCast(self.nodes.items.len);
        return gop.value_ptr.*;
    }

    pub fn depth(self: *const Paths, p: PathId) u8 {
        return if (p == whole_path) 0 else self.nodes.items[p - 1].depth;
    }

    /// Two places of one var conflict when one path is a prefix of the
    /// other (Core sentence 5): `p` and `p.a`, `p.a` and `p.a.b`, but not
    /// `p.a` and `p.b`.
    pub fn overlap(self: *const Paths, a: PathId, b: PathId) bool {
        var x = a;
        var y = b;
        while (self.depth(x) > self.depth(y)) x = self.nodes.items[x - 1].parent;
        while (self.depth(y) > self.depth(x)) y = self.nodes.items[y - 1].parent;
        return x == y;
    }

    /// Whether path `p` is `of` or below it: `p.a.b` is within `p.a`.
    pub fn within(self: *const Paths, p: PathId, of: PathId) bool {
        var x = p;
        while (self.depth(x) > self.depth(of)) x = self.nodes.items[x - 1].parent;
        return x == of;
    }

    /// Append the fields of path `p`, each after a `.`, to `out`.
    pub fn appendText(self: *const Paths, a: std.mem.Allocator, out: *std.ArrayList(u8), p: PathId) Error!void {
        if (p == whole_path) return;
        const n = self.nodes.items[p - 1];
        try self.appendText(a, out, n.parent);
        try out.append(a, '.');
        try out.appendSlice(a, n.field);
    }
};

/// What reads a value in place before the operands after it run: a call
/// argument, a method's self, the value a call calls, the left
/// operand of a binary operator, or a value that is no place being
/// indexed (see `holdRead`).
pub const Reader = enum(u3) { none, argument, self, callee, operand, base };

pub const Loan = struct {
    root: VarId,
    /// The place of the root the loan is on (`resolvePlace`).
    path: PathId = whole_path,
    kind: LoanKind,
    /// Source position of the view, for diagnostics.
    pos: u32,
    /// A loan provided by the caller through a parameter: may be
    /// returned and never conflicts.
    ext: bool = false,
    /// A slice of an array held in the root's own storage: it points
    /// into this function's frame even when the root is a parameter
    /// that carries the caller's views.
    frame: bool = false,
    /// What reads the root in place, by value, while the operands after
    /// it run; the value shares storage the root owns (see `holdRead`).
    held_read: Reader = .none,
    /// The root of a place whose address is being found while its
    /// indices run (see `walkIndicesHeld`).
    place_hold: bool = false,
    /// A write view that a view which only reads it keeps as a read loan
    /// (`carryLoan`), for diagnostics.
    read_of_write: bool = false,
    /// A write self's view, a read loan until its call starts (Core
    /// §6), for diagnostics.
    reserved: bool = false,
    /// A loan on a binding that holds a write view, made by a view
    /// through it (`!s.value` with `s: !Slot`; `throughBinding`): it
    /// keeps the binding unused while the view lives, and ends with the
    /// binding's scope, since the binding's own loans cover what the
    /// view sees (Core sentence 7). So it is never reported as leaving
    /// its scope or the function.
    deref: bool = false,
    /// Held by a task that may still run and writes through it. It stays what
    /// it is wherever the task goes in the function (`origins.carryAs`), and
    /// goes no further (`origins.checkRunning`): a caller keeps what a call
    /// gives as read loans.
    running: bool = false,

    pub fn sameAs(a: Loan, b: Loan) bool {
        return a.root == b.root and a.path == b.path and a.kind == b.kind and a.ext == b.ext and a.frame == b.frame and a.deref == b.deref and a.running == b.running;
    }
};

pub const Status = enum(u2) { live, moved, dropped };

/// A field moved out of a var that owns an object (Core §5, "A field of
/// an owned object moves like a name"): its path, and where it moved.
pub const Part = struct { path: PathId, at: u32 };

/// The flow-sensitive part of a var: joined at merges, compared for the
/// loop fixpoint.
pub const Flow = struct {
    status: Status = .live,
    /// Of a var moved or dropped on some paths here: another path still
    /// holds its value, which its scope's end drops there.
    kept: bool = false,
    /// Position of the move or drop that produced `status`.
    at: u32 = 0,
    /// Loans held by the var's current value. Arena-owned, immutable.
    loans: []const Loan = &.{},
    /// The fields moved out of a live var, until each is assigned again:
    /// the var is partly moved. Arena-owned, immutable.
    parts: []const Part = &.{},
    /// The optional fields known to hold `none`: taken with `<p.f` on
    /// every path here, and neither written nor given a write view since
    /// (`noneAt`). An assignment to one drops no old value
    /// (`SemContext.old_nones`). Arena-owned, immutable.
    nones: []const PathId = &.{},

    /// Whether some path here still holds the var's value.
    pub fn held(f: Flow) bool {
        return f.status == .live or f.kept;
    }
};

pub const VarKind = enum { local, param, capture, pattern, loop_elem, hidden };

/// How a var refers to its value: owned, or through a view.
pub const Ref = enum { none, read, write };

/// How a match payload binding reaches the scrutinee.
pub const Via = enum { owned, viewed, shared };

pub const Var = struct {
    name: []const u8,
    decl: u32,
    /// For a binding of a match that reads a place, the place as
    /// written: taking it with `<` would give the binding its field to
    /// move (`reportAlias`).
    read_subject: []const u8 = "",
    ty: ?TypeId = null,
    kind: VarKind = .local,
    ref: Ref = .none,
    fixed: bool = false,
    closure: bool = false,
    /// The literal a closure's binding names.
    lambda: Sexp = .nil,
    /// A closure whose environment's drop may run a `drop` body
    /// (`sema.dropRunsBody`): dropping it at scope exit may read what it
    /// captured.
    env_drop_reads: bool = false,
    /// What an `e!` asks of it (`exits.checkPassedOn`): `given_up`, nothing,
    /// since `errdefer <u` stands straight after its declaration and gives up
    /// what it still holds where an error leaves the function; `told`, nothing
    /// more, since an error at an earlier `e!` names the line that mends all.
    at_error: enum(u8) { asked, told, given_up } = .asked,
    /// Element of `for x in ?list` over a resource List: a view of
    /// the slot.
    loop_view: bool = false,
    /// Element of a loop that does not consume its collection: a view of
    /// a slot the collection still owns.
    elem_view: bool = false,
    /// An element a loop binds where it stands, though its type may copy
    /// (`lir.Step.each.in_place`): the loans of a view of the slot.
    in_slot: ?[]const Loan = null,
    /// A type parameter's value an `as` binds where it stands, inside an
    /// optional a read view reaches (`bindNew`).
    as_view: bool = false,
    /// A loop element: the var holding the collection it walks, whose
    /// loans are the views its elements may hold.
    elem_of: ?VarId = null,
    /// The ctx symbol it binds, for its uses (see `holderLive`).
    sym: ?SymbolId = null,
    /// Resource captured into a closure environment (`|+x|`, `|~x|`,
    /// `|<x|`): the body sees a view of the env slot.
    capture_resource: bool = false,
    /// A parameter written `f: once ?fun() -> T`: a call of it, or a
    /// pass to another `once` parameter, uses it up (`walkCall`).
    once: bool = false,
    /// A match payload binding that does not own what it binds
    /// (`bindPayload`): the match reads or writes its subject rather
    /// than taking it, and the binding is no copy. It views the var
    /// `alias_of`, or a value no var holds (`matched`).
    payload_view: bool = false,
    /// A payload binding of a match whose subject carries no `?` or `!`
    /// (`match e`): for use, the owner's place under another name (or a
    /// view the subject already is), which `<` does not move.
    bare_match: bool = false,
    /// Match payload binding: the var the scrutinee is, or is a field
    /// of, and the field's path (empty for the whole var).
    alias_of: ?VarId = null,
    alias_path: []const u8 = "",
    /// A `payload_view` binding with no `alias_of`: the subject as
    /// written (`get(o)`, `a if c else b`).
    matched: []const u8 = "",
    /// The hidden var of a read match's arm that its bindings which are
    /// no plain data view: the subject the match reads, as written. A
    /// loan on it ends with the arm (`arm_view` bindings).
    arm_of: []const u8 = "",
    /// The name `match <name` would take, for a read match whose subject
    /// is an owner's name (`arm_of`); empty when no take would compile.
    arm_take: []const u8 = "",
    /// A self a call holds in storage of its own, which lives only
    /// while the call runs (a hidden var of life `call`,
    /// `holdForCall`).
    call_held: bool = false,
    /// The value a loop's header makes and the loop walks in place
    /// (`transfer.holdLoopTemp`): it lives until the loop ends.
    loop_temp: bool = false,
    /// An owning temporary its statement holds (`holdTemp`): in use while
    /// a value in flight views it, or its drop runs a `drop` body.
    temp_value: bool = false,
    /// When it was given the value it holds (`Checker.values_made`).
    value_made: u32 = 0,
    /// The changes to flows recorded when the var was made: those from
    /// there on are its own, not a var's that had its number before
    /// (`Checker.checkNoneLost`).
    made_at: if (self_check) usize else void = if (self_check) 0 else {},
    /// The copy an API object views (`sema.Erasure.copy`), a local of the
    /// erasing block: the view it copies, as written, and the object's
    /// type, for the error when a loan on it outlives the block.
    erased_of: []const u8 = "",
    erased_view: ?TypeId = null,
    /// The var of the same binding this one hides, for lookup.
    shadows: ?VarId = null,
    via: Via = .owned,
    /// A run-time parameter of the function or closure being checked:
    /// its index in the signature (a method's self is 0).
    param_index: ?u8 = null,

    /// Whether it names a value where it stands in a place that still owns
    /// it, by how what it is bound from is taken. A type that says so is a
    /// view; a type parameter's does not, in a generic body.
    pub fn standsInPlace(v: Var) bool {
        return v.payload_view or v.loop_view or v.elem_view or v.as_view or v.ref != .none;
    }
};

pub const ScopeKind = enum {
    block,
    /// A function body. Module-level names stay visible through it.
    function,
    /// A closure body: locals of enclosing functions must be captured.
    closure,
};

pub const Scope = struct {
    start: u32,
    kind: ScopeKind,
    defers: std.ArrayList(Deferred) = .empty,
    /// The code the scope covers, whose end is where its vars go out of
    /// scope; `.nil` when not known.
    node: Sexp = .nil,
    /// Where its vars' holders are asked whether they are live, when
    /// that is not past `node`'s end: a loop's head, for the temporary
    /// the loop's header makes.
    exit: ?live.Loc = null,
};

/// A `defer` or `errdefer` body, the region LIR made for it, and the
/// number of vars declared before it: the rest are dropped before it
/// runs. An `errdefer` runs only at an exit that fails. `moves` is the var
/// outside it that it is refused for moving.
pub const Deferred = struct { body: Sexp, r: ?lir.RegionId, vars: u32, err_only: bool, moves: ?VarId };

/// An error whose last part, from `cut` on, binds a temporary to a name
/// first, before a statement of the block that spans `lo`..`hi` of the
/// function `body`: it stands while no name that may hold a view of the
/// temporary (from `holders`, as values flow) is declared outside the
/// block, leaves by `break` or `return`, or is read by a `defer` of
/// `defers`, which runs after the bound name is dropped
/// (`notes.finishBinds`).
pub const BindPending = struct {
    message: [*]const u8,
    len: usize,
    cut: usize,
    lo: u32,
    hi: u32,
    body: Sexp,
    /// Whether `body` gives back a value that may hold a view: its
    /// last statement's, or a `return`'s.
    gives: bool,
    defers: []const Sexp,
    holders: []const SymbolId,
};

/// One change to a var's flow, kept so it can be undone.
pub const Change = struct { id: VarId, old: Flow };

/// A program point to come back to: the length of the change trail and
/// of the var stack there, the temporaries, and whether it is
/// reachable. Branches, loops, and jumps capture their states relative
/// to one, so a state costs what changed since, not the whole scope.
pub const Point = struct {
    trail: u32,
    vars: u32,
    temps: []const Loan,
    reachable: bool,
};

/// The flow of one var in a captured state.
pub const Entry = struct { id: VarId, flow: Flow };

/// The state at a program point, relative to an earlier `Point`: the
/// vars (of those in scope there) whose flow differs from it, sorted by
/// var, plus the temporaries and reachability. States relative to one
/// point are joined and compared only while the current state is that
/// point's.
pub const State = struct {
    changes: []const Entry = &.{},
    temps: []const Loan = &.{},
    reachable: bool = true,
};

/// The abstract value of an expression: the loans it carries.
pub const Value = struct {
    loans: []const Loan = &.{},
};

/// Where each parameter's loans were first returned or stored, by its
/// bit (`FnCtx.sites`).
pub const ParamSites = struct {
    returned_at: [@bitSizeOf(sema.ParamMask)]u32 = @splat(0),
    /// The expression each was first returned by, so the diagnostic
    /// points at the branch that gives the view (`resultPos`).
    returned_by: [@bitSizeOf(sema.ParamMask)]Sexp = @splat(.nil),
    stored_at: [@bitSizeOf(sema.ParamMask)]u32 = @splat(0),
    /// The name of the parameter each was first stored in.
    stored_in: [@bitSizeOf(sema.ParamMask)][]const u8 = @splat(""),
};

pub const WrittenReq = struct { pos: u32, callable: TypeId, in_result: bool = true, api: bool = false };

pub const FnCtx = struct {
    /// The return type can carry views: returned values are checked
    /// for loans on locals.
    ret_may_view: bool = false,
    /// The return type, when the body returns a value.
    ret_ty: ?TypeId = null,
    /// Checking a closure body.
    in_closure: bool = false,
    /// In a closure body, the first var declared in it: a returned
    /// view of an enclosing function's value is carried by the closure
    /// into its call's result.
    closure_base: VarId = 0,
    /// Which arguments a call of this function passes loans on from: what
    /// its body may return and store (`checkOrigins`).
    origins: sema.Origins = .{},
    /// The parameters whose loans the body returns, and those whose loans
    /// it stores in what a parameter leads to (`recordResult`,
    /// `recordStore`).
    returned: sema.ParamMask = 0,
    stored: sema.ParamMask = 0,
    /// Those of `stored` kept somewhere whose own type may hold a view,
    /// not only through a type parameter: bounding that parameter
    /// `Owned` would not stop the store (`checkOrigins`'s hint).
    stored_viewing: sema.ParamMask = 0,
    /// Where each was first returned or stored, for the diagnostic,
    /// made at the first (`Checker.paramSites`).
    sites: ?*ParamSites = null,
    /// The parameters whose loans reached a value of a type parameter's
    /// type, which carries no loan in a generic body (`taintGeneric`),
    /// and where the body first returns such a value.
    generic: sema.ParamMask = 0,
    generic_returned_at: ?u32 = null,
    /// Where the body first stores a value of a type parameter's type in
    /// what each parameter leads to, past the parameter itself
    /// (`noteGenericStore`).
    generic_stores: [4]GenericStore = undefined,
    generic_store_count: u8 = 0,
    /// The body writes through one of its write view parameters, or
    /// hands one on (`rules.conflictingLoan`), anywhere.
    writes_param: bool = false,
    /// Where its entries in `Checker.written_reqs` start.
    written_reqs_start: u32 = 0,
    /// A method whose `from` names paths of self (`from @text`): its
    /// self, and those paths, which the loans the caller handed in
    /// through self are tagged with where a place of self is viewed or
    /// read (`tagSelf`), so the body is checked against them.
    self_var: ?VarId = null,
    self_paths: []const PathId = &.{},
    /// The first view of self the body returns, or lets reach a value of
    /// a type parameter's type it returns, outside those paths.
    self_escape: ?SelfEscape = null,
    generic_self_path: ?SelfEscape = null,
    /// The run-time parameters bound so far.
    params: u32 = 0,
    /// Binding run-time parameters (`bindParam`), which get an index.
    binding_params: bool = false,
};

/// A view of self a method returns outside the paths its `from` names:
/// the path, and where.
pub const SelfEscape = struct { path: PathId, at: u32 };

/// `e` without a view or move sigil written on it.
pub fn unsigiled(e: Sexp) Sexp {
    return if (e.isKind(.write) or e.isKind(.read) or e.isKind(.move)) ir.get(e, .operand) else e;
}

/// A store in a generic body, of a value whose type mentions a type
/// parameter, in what parameter `param` leads to.
pub const GenericStore = struct { param: u8, pos: u32, name: []const u8 };

/// A loop, or a labeled block, that `break` / `continue` can leave.
pub const LoopCtx = struct {
    /// The construct a jump's `JumpDest` names: the `while` or `for`, or
    /// a labeled block's `match` or `raw` block.
    node: Sexp,
    /// The state at loop entry; `breaks` and `conts` are relative to it.
    /// Its var count is the number of vars in scope at loop entry.
    point: Point,
    /// Number of scopes open at loop entry.
    scope_depth: usize,
    breaks: std.ArrayList(State) = .empty,
    conts: std.ArrayList(State) = .empty,
    /// While the body of a `while` whose step runs after it is walked
    /// (`lir.StepPoint.after_body`): the state after the bindings,
    /// with `step_depth` scopes open, where a `continue` to the step goes.
    /// `step_conts` are relative to it.
    step_point: ?Point = null,
    step_depth: usize = 0,
    step_conts: std.ArrayList(State) = .empty,
    /// The loans of the values `break` gives a loop used as a value.
    value: Value = .{},
    parent: ?*LoopCtx,
    /// False for a labeled block: only `break $label` leaves it.
    is_loop: bool = true,
    /// Its value is read through (`SemContext.readsThrough`), so a
    /// `break` value that is a view of a Copy value is copied.
    reads: bool = false,
};

/// Where a value is being consumed, for alias diagnostics.
pub const Sink = enum {
    binding,
    argument,
    field,
    element,
    allocation,
    box,
    ret,
    brk,

    pub fn text(s: Sink) []const u8 {
        return switch (s) {
            .binding => "binding",
            .argument => "call argument",
            .field => "field assignment",
            .element => "array element",
            .allocation => "shared allocation",
            .box => "box",
            .ret => "return value",
            .brk => "`break` value",
        };
    }
};

/// Owning kinds that cannot be copied implicitly.
pub const Owning = union(enum) {
    shared,
    weak,
    list,
    box,
    text,
    drop_glue: []const u8, // type name
    /// A unique value that needs no cleanup (`sema.isUnique`).
    unique: []const u8, // type name
    /// A value inside a generic body whose type holds type parameters:
    /// it owns a resource if an instantiation's argument does.
    generic,
};

/// The consuming context of a value that yields through its parts
/// (`sema.eachTailPart`); `node` is its list.
/// What passes a value through whole (`Tail.passed`): the left of `??`
/// and the value of `catch`, or the operand of `e!` and `e?`.
pub const Passed = enum { no, fallback, propagated };

pub const Tail = struct {
    /// The node (`if`, `match`, block, ...) consumed by `sink`.
    node: parser.NodeId,
    sink: Sink,
    /// The vars `>= vars` are declared inside the value, after `sink`
    /// checked its names: a tail name among them moves out.
    vars: u32,
    /// The node is what a form passes through: a name there does not move
    /// out, and one that would copy an owner is reported
    /// (`Checker.checkNoImplicitCopy`). The tail of a branch, an arm, or a
    /// block there moves out as any (`takeTail`).
    passed: Passed = .no,
    /// A node around the name reads the value a view reaches
    /// (`SemContext.readsThrough`).
    reads: bool = false,
};

pub const PlainRequirement = sema.PlainRequirement;

/// The vars dropped before deferred code runs at an exit: those declared
/// after its `defer`, from `from` on, and before the exit, below `to`; a
/// var from `to` on is the deferred code's own. A `defer` in deferred code
/// runs with those of the code it is in dropped too (`outer`).
pub const DroppedBefore = struct {
    from: u32,
    to: u32,
    outer: ?*const DroppedBefore,

    pub fn has(d: *const DroppedBefore, id: VarId) bool {
        var at: ?*const DroppedBefore = d;
        while (at) |x| : (at = x.outer) if (id >= x.from and id < x.to) return true;
        return false;
    }
};

/// A view a call kept (`kept_views`): the callee, the parameter its
/// `keeps` names, and the var the call stored it in.
pub const KeptView = struct { callee: []const u8, param: []const u8, holder: []const u8 };

/// What is done to a var, for a loan conflict.
pub const Access = union(enum) {
    read,
    write,
    /// Moving it (the verb: "move", "move-capture").
    consume: []const u8,
};

pub const ReachKey = struct { holder: TypeId, view: TypeId };

pub const Held = struct { base: Sexp, id: VarId };

/// The steps of a path (`sema.decisionKeyOf`) that each start from a
/// value, or read through a view, and the loans those values hold, noted
/// as they are walked (`noteReached`); `outer`, of the walk this one is
/// part of.
pub const PathReads = struct { steps: []const u64, loans: []const Loan = &.{}, outer: ?*PathReads = null };

pub const Checker = struct {
    gpa: std.mem.Allocator,
    /// Allocations that outlive a function: module-level walks and the
    /// instantiation checks.
    arena_state: std.heap.ArenaAllocator,
    /// Allocations made while checking one module-level function (loans,
    /// captured states, message text): reset when it is done, so memory
    /// follows the function being checked, not the whole module.
    fn_arena_state: std.heap.ArenaAllocator,
    /// Depth of `walkFun` calls; `arena()` is the function arena inside one.
    fn_depth: u32 = 0,
    source: []const u8,
    sema: *const sema.SemContext,
    /// The same context, through which the instance check of a function
    /// value's type (`PlainRequirement.callable`) makes the type at the
    /// instance's arguments, and the module's compile-time body's LIR is
    /// freed once walked (`lowered.dropConstants`); and emit is told each
    /// view of a younger name (`noteOlderView`). Nothing else is written
    /// through it.
    interner: *sema.SemContext,
    diagnostics: std.ArrayList(Diagnostic) = .empty,

    vars: std.ArrayList(Var) = .empty,
    /// The innermost var of each binding sema resolved (see
    /// `Var.shadows`), by symbol id; `no_var` where none is visible.
    syms: std.ArrayList(VarId) = .empty,
    /// What generic bodies copy: this module's, found while walking them,
    /// then those of other modules' bodies its instances use.
    plain_reqs: std.ArrayList(PlainRequirement) = .empty,
    /// What a function value's result, held as a value of a type
    /// parameter's type, requires of each instance where it views only
    /// what a write view parameter sees: required at the body's end if
    /// the body writes through one (`FnCtx.writes_param`), as what it
    /// views may then change while the value lives.
    written_reqs: std.ArrayList(WrittenReq) = .empty,
    /// A value that yields through its parts (`if`, `match`, a block,
    /// ...) whose result is taken (bound, passed, returned): the tails
    /// of its parts leave them. Set just before walking that node; see
    /// `takeTail`.
    tail: ?Tail = null,
    /// The paths of the places met so far (`resolvePlace`), shared by
    /// every function the checker walks.
    paths: *Paths,
    /// The extents `notes.extent` found last, of lists of three items or
    /// more, by their items' address: a statement's or a scope's is
    /// asked again at each liveness check in it.
    extents: *[notes.extent_slots]notes.ExtentSlot,
    /// `mayOwnView`'s answers, by holder and view type.
    reaches: std.AutoHashMapUnmanaged(ReachKey, sema.ViewReach) = .empty,
    /// The struct or enum whose members are being walked: the owner of a
    /// method (`declOrigins`).
    decl_owner: ?SymbolId = null,
    /// The next statement of the module's compile-time body to walk
    /// (`walkConstant`).
    const_at: u32 = 0,
    /// The method of a generic type being walked, by its name's position
    /// (`PlainRequirement.method`).
    method_pos: ?u32 = null,
    /// A call of a function value is storing what it is passed through
    /// one of its write arguments (`genericStoreIn`): the value's type,
    /// where the call is, and that argument's own loans, which are the
    /// path, not something stored.
    held_store: ?struct { callable: TypeId, pos: u32, own: []const Loan, asked: bool } = null,
    /// The match arm being bound: its read arm's hidden var
    /// (`Var.arm_of`), made when a binding first needs it; its subject,
    /// as written; and the owner's name that subject could take instead
    /// (`Var.arm_take`).
    arm: struct { hidden: ?VarId = null, subject: []const u8 = "", take: []const u8 = "" } = .{},
    /// The binding each loan on an arm's hidden var stands for, by the
    /// loan's position (`notes.reportArmView`).
    arm_binds: sema.FastMap(u32, SymbolId) = .empty,
    /// The value a header holds for its construct (`Header.held`): the
    /// node that makes it, read as the hidden var `id` holding it.
    held: ?Held = null,
    /// The place `walkMember` is reading: its base (the root's name, or
    /// a header's held value) and its path. Reading that base there reads
    /// only that place (`takePlaceRead`), whose path is decided only where
    /// a write loan on the root could conflict (`checkReadable`).
    place_read: ?struct { base: Sexp, place: Sexp } = null,
    /// The steps whose objects start a path from a value that is no
    /// place, whose loans `walkMember` notes as it walks them: of the
    /// subject a match with a guard reads in place
    /// (`transfer.walkReadInPlace`), and of a method's self or a `for`'s
    /// source reached through a view (`transfer.walkThroughViews`).
    path_reads: ?*PathReads = null,
    /// A source position at or before the statement being walked, for
    /// statements without one of their own (`break`, `continue`).
    anchor: u32 = 0,
    flows: std.ArrayList(Flow) = .empty,
    /// For each var, the number of loans on it that flows hold, so the
    /// checks can skip a scan for an unviewed var.
    loan_counts: std.ArrayList(u32) = .empty,
    /// The vars whose type may be a task or a set of tasks that can fail
    /// (`sema.mayBeTask`), oldest first, so a way out asks no other.
    task_vars: std.ArrayList(VarId) = .empty,
    /// Every change to `flows`, so a branch can be undone back to a
    /// `Point` instead of copying the whole state (see `setFlow`).
    trail: std.ArrayList(Change) = .empty,
    /// Scratch space for `capture`.
    scratch: std.ArrayList(VarId) = .empty,
    /// Views end at their last use (see `holderLive`): liveness is
    /// asked in the function being checked.
    nll: bool = false,
    /// Where the walk is in the flow of the body walked (`live.Flow`):
    /// the point of the expression, step, or statement end it is at.
    point: live.Loc = .{},
    /// Where the statement being walked ends.
    stmt_out: live.Loc = .{},
    /// The innermost statement being walked.
    cur_stmt: Sexp = .nil,
    /// While a `while` loop's step is walked: where it runs, after the
    /// body (`stepAt`), for the notes that say a use runs again.
    step_at: ?u32 = null,
    scopes: std.ArrayList(Scope) = .empty,
    /// The values given to vars so far, which says whether one was made
    /// since a point of the walk. A var's number does not: a temporary's
    /// var may be made before the part that makes its value
    /// (`transfer.beforeParts`).
    values_made: u32 = 0,
    /// Loans taken by the current statement and not stored in a var.
    temps: std.ArrayList(Loan) = .empty,
    /// The views a call kept because its callee's `keeps` names their
    /// parameter, by where each was made: what a conflict's note says
    /// (`noteLoan`).
    kept_views: std.AutoHashMapUnmanaged(u32, KeptView) = .empty,
    /// The positions where a `once` parameter is used as it may be: the
    /// callee of a call, or an argument to another `once` parameter.
    once_uses: std.ArrayList(u32) = .empty,
    /// The views of a value in itself reported where a closure being
    /// walked is made (`walkLambda`), as "`into` <- `viewed`": its body's
    /// stores of the same are not reported again.
    closure_self_views: std.ArrayList([]const u8) = .empty,
    /// True while a closure's captures are walked where it is made.
    capturing: bool = false,
    reachable: bool = true,
    /// Walking what a builtin such as `$size` is given, which never runs
    /// (`exits.givenTypes`): an `Int?` there is no way out.
    unrun: bool = false,
    /// Non-zero while computing a loop fixpoint: diagnostics suppressed.
    quiet: u32 = 0,
    /// The lowered body being walked, whose LIR gives each expression's
    /// operands (`lowered.operand`).
    lir_body: ?*lowered.Body = null,
    /// Which of a module's declarations the walk takes: its compile-time
    /// body (`values`: constants, and what types declare by value), or
    /// its code (functions, methods, tests); `all` inside a body.
    decl_phase: enum { all, values, code } = .all,
    /// The module's compile-time body's index, freed once that body is
    /// walked (`lowered.dropConstants`).
    const_arena_state: std.heap.ArenaAllocator,

    func: FnCtx = .{},
    /// The body of the function being walked, at whose end its own scope
    /// ends: where a conflict's note says a var of that scope is dropped
    /// (`scopeEnd`).
    fn_body: Sexp = .nil,
    /// Where the function being walked is declared: its names (its
    /// parameters' too) are declared from here to the end of `fn_body`.
    fn_start: u32 = 0,
    loop: ?*LoopCtx = null,
    /// Set immediately before walking a lambda literal that sits in an
    /// allowed position (binding RHS, call callee, view argument, `*|...|`).
    lambda_ok: bool = false,
    /// The loans each of a call's several results carries, by result
    /// (`callResults`), for the destructure that binds them.
    results_of: ?struct { node: Sexp, parts: []const Value } = null,
    /// The loans the `result_part` being walked takes: its result's.
    part_value: Value = .{},
    /// The binding whose value is being walked, for its diagnostics.
    binding: ?struct { name: []const u8, value: Sexp, rejected: bool = false } = null,
    /// The innermost call being walked that waits for tasks it is given:
    /// `<t.wait()`, `<t.cancel()`, `task.all` (`origins.keepsWriter`).
    waits: Sexp = .nil,
    /// Walking the arguments of a call the type checker rejected.
    in_rejected_call: bool = false,
    /// The call being walked reaches its method through an API's witness
    /// (`sema.Dispatch.static`): what its declaration keeps, it stores,
    /// in a value of a type parameter's type too (`genericStoreIn`).
    api_call: bool = false,
    /// The call whose arguments are being walked, for the diagnostic of
    /// an argument that would copy a value that moves.
    arg_call: ?Sexp = null,
    /// The value a view of it is being walked of (`walkView`, `walkElems`),
    /// by its key: reached again on the way, it is the value viewed,
    /// not another view of it (`bareView`).
    viewing: ?u64 = null,
    /// The implicit views walked, and the statements no path reaches, by
    /// node: a self-checking build's record that no implicit view is
    /// missed (`transfer.expectViewsWalked`).
    views_walked: if (self_check) std.AutoHashMapUnmanaged(u64, void) else void = if (self_check) .empty else {},
    /// `checkNoImplicitCopy` is inside an expression whose context reads
    /// the value a view reaches (`SemContext.readsThrough`).
    copy_reads: bool = false,
    /// How the name `checkNoImplicitCopy` is asked about, declared inside
    /// the value, passes through it (`Tail.passed`): a view of it would not
    /// outlive the value, so no message offers one. `.no` for any other.
    inner_name: Passed = .no,
    /// The next value `walkConsumedE` takes is read the same way: a
    /// `break` or `else` value of a loop whose value is read.
    value_reads: bool = false,
    /// The loop about to be walked is labeled, and its value is read.
    pending_reads: bool = false,
    /// Scopes `(lo, hi]` are invisible to name lookup (while re-checking
    /// a deferred body at a scope exit).
    hidden: ?struct { lo: usize, hi: usize } = null,
    /// Walking a deferred body.
    in_defer: bool = false,
    /// The index the first scope of that body has: an exit in it leaves
    /// scopes from there on only. 0 outside deferred code.
    defer_scope: usize = 0,
    /// Re-checking a deferred body at a scope exit: the vars dropped before
    /// it runs.
    dropped_before: ?*const DroppedBefore = null,
    /// Whether the last error was recorded (notes attach only to a
    /// recorded error; duplicates from re-walked code are dropped).
    last_err_kept: bool = false,
    /// Errors that end by binding a temporary to a name first, each kept
    /// only if no view of it reaches past the name's block or a `defer`
    /// before it, which the rest of the function decides
    /// (`notes.finishBinds`).
    binds: std.ArrayList(BindPending) = .empty,
    /// How many copies of an owner `notes.reportAlias` has reported: a
    /// kept join's leaves' reports become one (M1, `rules.checkBindingCopy`).
    alias_reports: u32 = 0,
    /// Errors found so far, reported or not (quiet walks count too), so a
    /// step can tell whether an earlier one already reported a mistake.
    errors_found: u32 = 0,
    /// How many of `plain_reqs` this module's own bodies record.
    own_plain_reqs: usize = 0,
    /// Each assignment to a field, by its node's id: whether the field
    /// held `none` on every walk that reached it (`Flow.nones`), so its
    /// store drops no old value (`oldNones`).
    old_nones: std.AutoHashMapUnmanaged(u32, OldNone) = .empty,
    /// While a generic body is walked again as at an instance whose
    /// associated type `item` (`S.Item`) may view memory its base owns
    /// (`walkItemInstances`): a value of a type that reaches it is a view
    /// that only reads, which keeps viewed what the call that gave it was
    /// passed.
    item: ?SymbolId = null,
    /// The associated types the calls of the module-level function being
    /// walked give values of (`noteItems`), each walked again so.
    items_seen: std.ArrayList(SymbolId) = .empty,
    /// The facts a generic body's second walk asks (`again.zig`); null in a
    /// first.
    asks: ?*again.Asks = null,
    /// The key of an instance asked, or looked for (`again.assertAsked`), in
    /// a self-checking build.
    asked_key: sema.InstanceKey = .{},
    /// In a generic body's first walk: whether it met a question the second
    /// answers another way (`again.differs`).
    open: ?*bool = null,
    /// A requirement an instance does not meet has been reported: the second
    /// walks, which mostly find the same mistake again, report nothing more.
    instance_said: bool = false,
    /// The instances of methods `generic.checkReaches` reported a call of.
    reach_said: std.HashMapUnmanaged(sema.FnInstance, void, sema.FnInstance.Context, 80) = .empty,

    // -------------------------------------------------------------------------
    // The checker: its life, and the module it checks
    // -------------------------------------------------------------------------

    /// A checker of `source`, whose names, types, and facts sema has
    /// recorded in `ctx`.
    pub fn init(allocator: std.mem.Allocator, source: []const u8, ctx: *sema.SemContext) Error!Checker {
        const paths = try allocator.create(Paths);
        paths.* = .{};
        const extents = try allocator.create([notes.extent_slots]notes.ExtentSlot);
        @memset(extents, .{});
        var c = Checker{
            .gpa = allocator,
            .arena_state = std.heap.ArenaAllocator.init(allocator),
            .fn_arena_state = std.heap.ArenaAllocator.init(allocator),
            .const_arena_state = std.heap.ArenaAllocator.init(allocator),
            .source = source,
            .paths = paths,
            .extents = extents,
            .sema = ctx,
            .interner = ctx,
        };
        errdefer c.deinit();
        try c.scopes.append(allocator, .{ .start = 0, .kind = .function });
        return c;
    }

    /// The copies this module's generic bodies make, for the modules that
    /// import it (`sema.SemContext.plain_reqs`).
    pub fn ownPlainReqs(self: *const Checker) []const PlainRequirement {
        return self.plain_reqs.items[0..self.own_plain_reqs];
    }

    /// An assignment to a field, and whether the field held `none` on
    /// every walk that reached it.
    pub const OldNone = struct { set: Sexp, none: bool };

    /// The assignments whose old value is `none` wherever they run, for
    /// emit, which drops nothing there (`sema.SemContext.old_nones`).
    pub fn oldNones(self: *const Checker, gpa: std.mem.Allocator) Error![]const Sexp {
        var out: std.ArrayList(Sexp) = .empty;
        var it = self.old_nones.valueIterator();
        while (it.next()) |o| if (o.none) try out.append(gpa, o.set);
        return out.toOwnedSlice(gpa);
    }

    pub fn deinit(self: *Checker) void {
        for (self.diagnostics.items) |d| self.gpa.free(d.message);
        self.diagnostics.deinit(self.gpa);
        self.binds.deinit(self.gpa);
        self.vars.deinit(self.gpa);
        self.syms.deinit(self.gpa);
        self.plain_reqs.deinit(self.gpa);
        self.written_reqs.deinit(self.gpa);
        self.old_nones.deinit(self.gpa);
        if (self_check) self.views_walked.deinit(self.gpa);
        self.items_seen.deinit(self.gpa);
        self.kept_views.deinit(self.gpa);
        self.reach_said.deinit(self.gpa);
        self.once_uses.deinit(self.gpa);
        self.flows.deinit(self.gpa);
        self.loan_counts.deinit(self.gpa);
        self.task_vars.deinit(self.gpa);
        self.trail.deinit(self.gpa);
        self.scratch.deinit(self.gpa);
        for (self.scopes.items) |*s| s.defers.deinit(self.gpa);
        self.scopes.deinit(self.gpa);
        self.temps.deinit(self.gpa);
        self.asked_key.deinit(self.sema.allocator);
        self.reaches.deinit(self.gpa);
        self.arm_binds.deinit(self.gpa);
        self.paths.deinit(self.gpa);
        self.gpa.destroy(self.paths);
        self.gpa.destroy(self.extents);
        self.fn_arena_state.deinit();
        self.const_arena_state.deinit();
        self.arena_state.deinit();
    }

    pub fn check(self: *Checker, sexp: Sexp) Error!void {
        try transfer.walkDecl(self, sexp);
        const found = self.errors_found;
        try generic.checkReaches(self);
        try generic.checkDefaults(self);
        self.instance_said = self.errors_found != found;
        if (!self.instance_said) try again.checkReaches(self);
        self.own_plain_reqs = self.plain_reqs.items.len;
        try generic.checkBoundedCopies(self);
        try generic.checkInstantiations(self);
        if (@import("build_options").self_check) try again.assertAsked(self);
    }

    pub fn hasErrors(self: *const Checker) bool {
        return diag.hasErrorsIn(self.diagnostics.items);
    }

    /// The function's `ParamSites`, made at the first ask.
    pub fn paramSites(self: *Checker) Error!*ParamSites {
        if (self.func.sites) |at| return at;
        const at = try self.arena().create(ParamSites);
        at.* = .{};
        self.func.sites = at;
        return at;
    }

    pub fn arena(self: *Checker) std.mem.Allocator {
        if (self.fn_depth > 0) return self.fn_arena_state.allocator();
        return self.arena_state.allocator();
    }

    // -------------------------------------------------------------------------
    // Vars and scopes
    // -------------------------------------------------------------------------

    /// A scope covering `node` (`.nil` when not known).
    pub fn pushScopeFor(self: *Checker, kind: ScopeKind, node: Sexp) Error!void {
        try self.scopes.append(self.gpa, .{ .start = @intCast(self.vars.items.len), .kind = kind, .node = node });
    }

    /// Leave the innermost scope: run its defers, check that nothing that
    /// survives holds a loan on a var declared in it, then drop its vars.
    pub fn popScope(self: *Checker) Error!void {
        return self.popScopeWith(&.{});
    }

    /// Leave the innermost scope with `v`, the value it gives: `v` may not
    /// view a var declared in it, and what else `v` views is in use while
    /// the scope's defers run (`ExitTo.result`). Gives what `v` keeps.
    pub fn leaveScope(self: *Checker, v: Value) Error!Value {
        const kept = if (self.reachable) try rules.escapeVarsFrom(self, v, self.scopes.items[self.scopes.items.len - 1].start) else Value{};
        try self.popScopeWith(try self.withDerefs(kept, v));
        return kept;
    }

    /// The loans `kept`, what value `v` keeps past a scope, and `v`'s
    /// loans on the scope's write-view bindings (`Loan.deref`): the
    /// scope's defers run while the value lives, so they may not use a
    /// binding it is viewed through.
    pub fn withDerefs(self: *Checker, kept: Value, v: Value) Error![]const Loan {
        var out = kept.loans;
        for (v.loans) |l| if (l.deref) {
            out = try self.unionLoans(out, try self.oneLoan(l));
        };
        return out;
    }

    /// `popScope`, where the path leaves with a value carrying `result`.
    pub fn popScopeWith(self: *Checker, result: []const Loan) Error!void {
        const idx = self.scopes.items.len - 1;
        if (self.reachable) {
            _ = try exits.exitTo(self, .{ .exit = .scope_end, .result = result });
            try exits.checkDropOrder(self, self.scopes.items[idx].start);
            try exits.checkLostTasks(self, self.scopes.items[idx].start);
        }
        var scope = self.scopes.pop().?;
        defer scope.defers.deinit(self.gpa);
        // Its vars are dropped once its defers have run.
        if (scope.exit) |x| {
            self.point = x;
        } else live.atScopeEnd(self, if (scope.kind == .function or scope.kind == .closure) .nil else scope.node);
        const start = scope.start;
        const ext = notes.extent(self, scope.node);
        try self.releaseVarsFrom(start, self.reachable, if (ext.hi >= ext.lo) ext.hi +| 1 else null, scope.node);
        self.truncateVars(start);
    }

    /// Remove every loan on vars `>= start` from vars below `start` and
    /// from the temporaries, reporting each surviving loan when `report`
    /// and its holder is still live at position `end`, where the scope
    /// ends (or after the current statement when null). The scope
    /// covers `node`, at whose end its vars are dropped.
    pub fn releaseVarsFrom(self: *Checker, start: u32, report: bool, end: ?u32, node: Sexp) Error!void {
        if (self.viewedFrom(start)) {
            if (report) for (self.flows.items[0..@min(start, self.flows.items.len)], 0..) |f, holder| {
                if (hasLoanFrom(f.loans, start)) _ = try notes.reportHolder(self, f, @intCast(holder), start, null, if (end != null) node else .nil, end);
            };
            for (0..@min(start, self.flows.items.len)) |holder| {
                var f = self.flows.items[holder];
                if (!hasLoanFrom(f.loans, start)) continue;
                f.loans = try self.filterLoansBelow(f.loans, start);
                try self.setFlow(@intCast(holder), f);
            }
        }
        // A `temps` entry reserves a var for the statement in flight (a
        // returned `?user.name`, an arm's `o = ?t[..]`); it holds nothing
        // past the statement, which every holder's own loans cover, so
        // the scope's end removes it, and a reused var id is not left
        // reserved.
        var i: usize = 0;
        while (i < self.temps.items.len) {
            if (self.temps.items[i].root >= start) {
                _ = self.temps.orderedRemove(i);
            } else i += 1;
        }
    }

    /// Var `v` is given a value here.
    pub fn valueMade(self: *Checker, v: *Var) void {
        self.values_made += 1;
        v.value_made = self.values_made;
    }

    pub fn addVar(self: *Checker, var_: Var, flow: Flow) Error!VarId {
        const id: VarId = @intCast(self.vars.items.len);
        var v = var_;
        if (self_check) v.made_at = self.trail.items.len;
        const ctx = self.sema;
        // Emit holds a binding as lowering made its var
        // (`lower.bindingDrop`): the checker treats as owning exactly
        // the bindings whose var holds a value that moves.
        if (self_check) if (v.sym) |sym| if (v.ty) |t| {
            const drop = lowering.bindingDrop(ctx, sym);
            switch (ctx.symbols.items[sym].kind) {
                .param, .local, .capture => if ((drop != null) != (types.owningKind(self, t) != null))
                    try notes.err(self, v.decl, "internal error: the checker holds `{s}` as {s}, but its var holds {s}", .{ v.name, if (types.owningKind(self, t) != null) "owning" else "owning nothing", if (drop) |h| @tagName(h) else "nothing to drop" }),
                else => {},
            }
        };
        if (v.sym) |sym| {
            if (sym >= self.syms.items.len) try self.syms.appendNTimes(self.gpa, no_var, @max(sym + 1, self.sema.symbols.items.len) - self.syms.items.len);
            const slot = &self.syms.items[sym];
            v.shadows = if (slot.* == no_var) null else slot.*;
            slot.* = id;
        }
        self.valueMade(&v);
        try self.vars.append(self.gpa, v);
        try self.flows.append(self.gpa, flow);
        try self.loan_counts.append(self.gpa, 0);
        if (v.ty) |t| if (sema.mayBeTask(ctx, t)) try self.task_vars.append(self.gpa, id);
        self.countLoans(flow.loans, true);
        return id;
    }

    /// Drop the vars `>= start`, youngest first, so each var they hid
    /// is visible again.
    pub fn truncateVars(self: *Checker, start: u32) void {
        while (self.task_vars.getLastOrNull()) |id| {
            if (id < start) break;
            _ = self.task_vars.pop();
        }
        var i = self.vars.items.len;
        while (i > start) {
            i -= 1;
            const v = self.vars.items[i];
            self.countLoans(self.flows.items[i].loans, false);
            const sym = v.sym orelse continue;
            self.syms.items[sym] = v.shadows orelse no_var;
        }
        self.vars.shrinkRetainingCapacity(start);
        self.flows.shrinkRetainingCapacity(start);
        self.loan_counts.shrinkRetainingCapacity(start);
    }

    /// The binding name `node` declares or reads, as sema resolved it.
    pub fn bindingOf(self: *const Checker, node: Sexp) ?SymbolId {
        return self.sema.symbolOf(node);
    }

    /// The innermost visible var of the binding leaf `node` names.
    pub fn find(self: *const Checker, node: Sexp) ?VarId {
        return self.varOf(self.bindingOf(node) orelse return null);
    }

    /// The innermost visible var of binding `sym`. A local of a
    /// function enclosing the current closure body is not visible:
    /// typecheck reports its use.
    pub fn varOf(self: *const Checker, sym: SymbolId) ?VarId {
        if (sym >= self.syms.items.len) return null;
        var id = self.syms.items[sym];
        if (id == no_var) return null;
        while (self.isHiddenVar(id)) id = self.vars.items[id].shadows orelse return null;
        var crossed = false;
        var si = self.scopes.items.len;
        while (si > 0) {
            si -= 1;
            const sc = self.scopes.items[si];
            if (sc.start <= id) break;
            if (sc.kind == .closure and !self.isHiddenScope(si)) crossed = true;
        }
        return if (crossed and si > 0) null else id;
    }

    pub fn isHiddenScope(self: *const Checker, si: usize) bool {
        const h = self.hidden orelse return false;
        return si > h.lo and si <= h.hi;
    }

    pub fn isHiddenVar(self: *const Checker, id: VarId) bool {
        const h = self.hidden orelse return false;
        if (h.hi <= h.lo) return false;
        const scopes = self.scopes.items;
        const end = if (h.hi + 1 < scopes.len) scopes[h.hi + 1].start else self.vars.items.len;
        return id >= scopes[h.lo + 1].start and id < end;
    }

    /// A module-level binding seen from inside a function body.
    pub fn isGlobal(self: *const Checker, id: VarId) bool {
        return self.scopes.items.len > 1 and id < self.scopes.items[1].start;
    }

    /// Whether var `id` holds a statement's temporary (`holdTemp`).
    pub fn isStmtTemp(self: *const Checker, id: VarId) bool {
        if (id >= self.vars.items.len) return false;
        const v = self.vars.items[id];
        return v.kind == .hidden and v.name.len > 0 and !v.call_held;
    }

    // -------------------------------------------------------------------------
    // Flows: points, captured states, join
    // -------------------------------------------------------------------------

    /// Every write to a var's flow goes through here, so it can be undone.
    pub fn setFlow(self: *Checker, id: VarId, flow: Flow) Error!void {
        try self.trail.append(self.gpa, .{ .id = id, .old = self.flows.items[id] });
        self.replaceFlow(id, flow);
    }

    pub fn replaceFlow(self: *Checker, id: VarId, flow: Flow) void {
        self.countLoans(self.flows.items[id].loans, false);
        self.countLoans(flow.loans, true);
        self.flows.items[id] = flow;
    }

    pub fn markInvalid(self: *Checker, id: VarId, status: Status, pos: u32) Error!void {
        try self.setFlow(id, .{ .status = status, .at = pos });
    }

    pub fn flowLive(self: *Checker, id: VarId) bool {
        return self.flows.items[id].status == .live;
    }

    /// The vars from `start` whose type may be a task that can fail.
    pub fn taskVarsFrom(self: *const Checker, start: u32) []const VarId {
        const all = self.task_vars.items;
        var i = all.len;
        while (i > 0 and all[i - 1] >= start) i -= 1;
        if (self_check) {
            var k = i;
            for (self.vars.items[@min(start, self.vars.items.len)..], start..) |v, id| if (v.ty) |t| if (sema.mayBeTask(self.sema, t)) {
                if (k == all.len or all[k] != id) std.debug.panic("internal error: `{s}` may be a task, and `task_vars` leaves it out", .{v.name});
                k += 1;
            };
            if (k != all.len) std.debug.panic("internal error: `task_vars` holds a var that is gone", .{});
        }
        return all[i..];
    }

    /// Whether leaving var `id`'s scope here may drop its value: some path
    /// here still holds it. A use asks `flowLive`, that every path does.
    pub fn mayDrop(self: *const Checker, id: VarId) bool {
        return self.flows.items[id].held();
    }

    /// Add (or remove) `loans` to (from) `loan_counts`.
    pub fn countLoans(self: *Checker, loans: []const Loan, add: bool) void {
        for (loans) |l| {
            if (l.root >= self.loan_counts.items.len) continue;
            if (add) self.loan_counts.items[l.root] += 1 else self.loan_counts.items[l.root] -= 1;
        }
    }

    /// Whether some var's flow holds a loan on a var `>= start`.
    pub fn viewedFrom(self: *const Checker, start: u32) bool {
        return for (self.loan_counts.items[@min(start, self.loan_counts.items.len)..]) |n| {
            if (n > 0) break true;
        } else false;
    }

    /// Whether some var's flow holds a loan on `root` (a temporary may
    /// still).
    pub fn isViewed(self: *const Checker, root: VarId) bool {
        return self.loan_counts.items[root] > 0;
    }

    /// The current program point.
    pub fn here(self: *Checker) Error!Point {
        return .{
            .trail = @intCast(self.trail.items.len),
            .vars = @intCast(self.vars.items.len),
            .temps = try self.arena().dupe(Loan, self.temps.items),
            .reachable = self.reachable,
        };
    }

    /// Go back to point `p`: undo every change since. Scopes are
    /// balanced, so every var declared since `p` has left scope, except
    /// hidden ones no scope holds (a statement's temporaries, a match's
    /// `hold` var); changes to vars that have left are skipped.
    pub fn rewind(self: *Checker, p: Point) Error!void {
        std.debug.assert(self.vars.items.len >= p.vars);
        for (self.vars.items[p.vars..]) |v| std.debug.assert(v.kind == .hidden);
        if (self_check and self.reachable) self.checkNoneLost(p);
        var i = self.trail.items.len;
        while (i > p.trail) {
            i -= 1;
            const c = self.trail.items[i];
            if (c.id < self.flows.items.len) self.replaceFlow(c.id, c.old);
        }
        self.trail.shrinkRetainingCapacity(p.trail);
        // A temporary made since is gone, not back to the value it had.
        for (self.vars.items[p.vars..], p.vars..) |*v, id| if (v.temp_value) self.replaceFlow(@intCast(id), .{ .status = .dropped, .at = v.decl });
        self.temps.clearRetainingCapacity();
        try self.temps.appendSlice(self.gpa, p.temps);
        self.reachable = p.reachable;
    }

    /// Going back to `p` undoes what the path did to every var, and the
    /// state it leaves with (`capture`) says nothing of a var made since.
    /// A temporary made since that its statement still holds would lose
    /// the views the path gave it, and what they are of could change,
    /// move, or drop before its `drop` body reads it. So none is: its
    /// var is made before `p` (`transfer.beforeParts`).
    fn checkNoneLost(self: *const Checker, p: Point) void {
        for (self.vars.items[p.vars..], p.vars..) |v, id| {
            const f = self.flows.items[id];
            if (f.status != .live) continue;
            const made_with = for (self.trail.items[@min(v.made_at, self.trail.items.len)..]) |c| {
                if (c.id == id) break c.old;
            } else f;
            for (f.loans) |l| if (v.temp_value or !containsLoan(made_with.loans, l)) {
                const at = diag.lineCol(self.source, v.decl);
                std.debug.panic("{s}:{d}:{d}: internal error: `{s}`, made in a part that runs on some paths only, loses the views it holds where the part ends", .{ self.sema.name, at.line, at.col, v.name });
            };
        }
    }

    /// The state at point `p` itself.
    pub fn stateAt(p: Point) State {
        return .{ .temps = p.temps, .reachable = p.reachable };
    }

    /// The current state relative to point `p`: of the vars in scope
    /// there, and of the loans on them. A path that leaves the scopes
    /// opened since carries nothing else: `exitTo`, its only caller,
    /// reports what it loses.
    pub fn capture(self: *Checker, p: Point) Error!State {
        const len = p.vars;
        self.scratch.clearRetainingCapacity();
        for (self.trail.items[p.trail..]) |c| {
            if (c.id < len and c.id < self.flows.items.len) try self.scratch.append(self.gpa, c.id);
        }
        try stable.sort(VarId, self.gpa, self.scratch.items, {}, std.sort.asc(VarId));
        var entries: std.ArrayList(Entry) = .empty;
        var prev: ?VarId = null;
        for (self.scratch.items) |id| {
            if (prev == id) continue;
            prev = id;
            var f = self.flows.items[id];
            f.loans = try self.filterLoansBelow(f.loans, len);
            try entries.append(self.arena(), .{ .id = id, .flow = f });
        }
        return .{
            .changes = entries.items,
            .temps = try self.arena().dupe(Loan, try self.filterLoansBelow(self.temps.items, len)),
            .reachable = self.reachable,
        };
    }

    /// Make state `s` current. The current state must be its point's.
    pub fn apply(self: *Checker, s: State) Error!void {
        for (s.changes) |e| try self.setFlow(e.id, e.flow);
        self.temps.clearRetainingCapacity();
        try self.temps.appendSlice(self.gpa, s.temps);
        self.reachable = s.reachable;
    }

    /// Leave the current path for point `p`, going on at `resume_at`
    /// (`exitTo`): its state relative to `p`, after going back to `p`.
    pub fn leave(self: *Checker, p: Point, resume_at: ?live.Loc) Error!State {
        try self.endPart(p.vars);
        const s = try exits.exitTo(self, .{ .to = p, .resume_at = resume_at });
        try self.rewind(p);
        return s;
    }

    /// A part of a statement that runs on some paths only ends, which made
    /// the vars `>= start`, before its scopes are left. The copy
    /// an API object views (`Var.erased_of`) is a local of its block, which
    /// ends after every temporary of the statement in it: a temporary that
    /// views one keeps, past the part, what the copy views.
    pub fn endPart(self: *Checker, start: u32) Error!void {
        // Its temporaries are the statement's, with vars made before it
        // (`transfer.beforeParts`), and a header's in it have ended: a
        // scope or path that ends with it takes none. Lowering makes no var
        // for a method's self with no slot that starts where another
        // temporary does (`mk().part()` in `mk().part().sum()`), so no
        // region ends the one made for it: it holds no view and nothing
        // views it, so none is lost.
        if (self_check and self.reachable) for (self.vars.items[start..], start..) |v, id| if (v.temp_value and self.flowLive(@intCast(id))) {
            if (!lowered.hasRegion(self, @intCast(id)) and self.flows.items[id].loans.len == 0 and !self.isViewed(@intCast(id))) continue;
            const at = diag.lineCol(self.source, v.decl);
            std.debug.panic("{s}:{d}:{d}: internal error: the temporary `{s}` ends with a part of its statement", .{ self.sema.name, at.line, at.col, v.name });
        };
        if (self.sema.facts.erasures.count() == 0 or !self.viewedFrom(start)) return;
        for (self.vars.items[0..start], 0..) |*v, id| {
            if (!v.temp_value) continue;
            var f = self.flows.items[id];
            while (for (f.loans) |l| {
                if (l.root >= start and self.vars.items[l.root].erased_of.len > 0) break l.root;
            } else null) |copy| {
                var kept: std.ArrayList(Loan) = .empty;
                for (f.loans) |l| if (l.root != copy) try kept.append(self.arena(), l);
                f.loans = try self.unionLoans(kept.items, self.flows.items[copy].loans);
            }
            if (f.loans.ptr != self.flows.items[id].loans.ptr) try self.setFlow(@intCast(id), f);
        }
    }

    /// Make current the join of the current state, which goes on at
    /// `resume_at`, with `states`, all relative to point `p`.
    pub fn joinAt(self: *Checker, p: Point, states: []const State, resume_at: ?live.Loc) Error!void {
        var out = try self.leave(p, resume_at);
        for (states) |s| out = try self.join(out, s);
        try self.apply(out);
    }

    /// The single merge operator of the analysis: moved or dropped on
    /// either path is moved or dropped, and `kept` where the other still
    /// holds the value, and loans are unioned. `a` and `b`
    /// are relative to one point, which must be the current state.
    pub fn join(self: *Checker, a: State, b: State) Error!State {
        if (!a.reachable) return b;
        if (!b.reachable) return a;
        var out: std.ArrayList(Entry) = .empty;
        var pairs: Pairs = .{ .a = a.changes, .b = b.changes };
        while (pairs.next(self)) |p| {
            const joined = try self.joinFlow(p.fa, p.fb);
            if (!flowEql(joined, self.flows.items[p.id])) try out.append(self.arena(), .{ .id = p.id, .flow = joined });
        }
        return .{ .changes = out.items, .temps = try self.unionLoans(a.temps, b.temps), .reachable = true };
    }

    pub fn joinFlow(self: *Checker, fa: Flow, fb: Flow) Error!Flow {
        const status: Status = @fromBackingInt(@intCast(@max(@backingInt(fa.status), @backingInt(fb.status))));
        return .{
            .status = status,
            .kept = status != .live and (fa.held() or fb.held()),
            .at = if (fa.status == status) fa.at else fb.at,
            .loans = try self.unionLoans(fa.loans, fb.loans),
            .parts = try self.unionParts(fa.parts, fb.parts),
            .nones = try self.intersectNones(fa.nones, fb.nones),
        };
    }

    /// The fields known to hold `none` on both paths.
    pub fn intersectNones(self: *Checker, a: []const PathId, b: []const PathId) Error![]const PathId {
        if (a.len == 0 or pathSetEql(a, b)) return a;
        var out: std.ArrayList(PathId) = .empty;
        for (a) |p| if (std.mem.findScalar(PathId, b, p) != null) try out.append(self.arena(), p);
        return out.items;
    }

    /// Whether field `path` of var `id` holds `none` here (`Flow.nones`).
    pub fn noneAt(self: *const Checker, id: VarId, path: PathId) bool {
        return std.mem.findScalar(PathId, self.flows.items[id].nones, path) != null;
    }

    /// Place `place`, just taken with `<p.f`, holds `none`: a field of
    /// its root reached by fields alone, through no index, shared
    /// handle, or path cut short.
    pub fn markNone(self: *Checker, place: Place) Error!void {
        if (place.path == whole_path or place.path_ended or place.indexed or place.through_shared) return;
        if (self.noneAt(place.root, place.path)) return;
        var f = self.flows.items[place.root];
        const out = try self.arena().alloc(PathId, f.nones.len + 1);
        @memcpy(out[0..f.nones.len], f.nones);
        out[f.nones.len] = place.path;
        f.nones = out;
        try self.setFlow(place.root, f);
    }

    /// Place `path` of var `id` is written, given a write view, or moved: no
    /// field it overlaps is known to hold `none` any more.
    pub fn clearNones(self: *Checker, id: VarId, path: PathId) Error!void {
        const f = self.flows.items[id];
        if (f.nones.len == 0) return;
        var out: std.ArrayList(PathId) = .empty;
        for (f.nones) |p| if (!self.paths.overlap(p, path)) try out.append(self.arena(), p);
        if (out.items.len == f.nones.len) return;
        var g = f;
        g.nones = out.items;
        try self.setFlow(id, g);
    }

    /// The fields moved out on either path: moved out after the join.
    pub fn unionParts(self: *Checker, a: []const Part, b: []const Part) Error![]const Part {
        if (b.len == 0) return a;
        if (a.len == 0) return b;
        var out: std.ArrayList(Part) = .empty;
        try out.appendSlice(self.arena(), a);
        for (b) |pb| {
            if (!hasPart(a, pb.path)) try out.append(self.arena(), pb);
        }
        if (out.items.len == a.len) return a;
        return out.items;
    }

    /// Walks the vars two states relative to the current point change,
    /// in order, with each var's flow in both (its current flow in a
    /// state that does not change it).
    pub const Pairs = struct {
        a: []const Entry,
        b: []const Entry,
        i: usize = 0,
        j: usize = 0,

        fn next(p: *Pairs, c: *const Checker) ?struct { id: VarId, fa: Flow, fb: Flow } {
            const in_a = p.i < p.a.len;
            const in_b = p.j < p.b.len;
            if (!in_a and !in_b) return null;
            const id = if (!in_b or (in_a and p.a[p.i].id < p.b[p.j].id)) p.a[p.i].id else p.b[p.j].id;
            var fa = c.flows.items[id];
            var fb = fa;
            if (p.i < p.a.len and p.a[p.i].id == id) {
                fa = p.a[p.i].flow;
                p.i += 1;
            }
            if (p.j < p.b.len and p.b[p.j].id == id) {
                fb = p.b[p.j].flow;
                p.j += 1;
            }
            return .{ .id = id, .fa = fa, .fb = fb };
        }
    };

    /// Whether two states relative to the current point are the same.
    pub fn statesEql(self: *const Checker, a: State, b: State) bool {
        if (a.reachable != b.reachable) return false;
        if (!loanSetEql(a.temps, b.temps)) return false;
        var pairs: Pairs = .{ .a = a.changes, .b = b.changes };
        while (pairs.next(self)) |p| if (!flowEql(p.fa, p.fb)) return false;
        return true;
    }

    pub fn unionLoans(self: *Checker, a: []const Loan, b: []const Loan) Error![]const Loan {
        if (b.len == 0) return a;
        if (a.len == 0) return b;
        var extra: usize = 0;
        for (b) |lb| {
            if (!containsLoan(a, lb)) extra += 1;
        }
        if (extra == 0) return a;
        const out = try self.arena().alloc(Loan, a.len + extra);
        @memcpy(out[0..a.len], a);
        var i = a.len;
        for (b) |lb| {
            if (!containsLoan(a, lb)) {
                out[i] = lb;
                i += 1;
            }
        }
        return out;
    }

    pub fn filterLoansBelow(self: *Checker, loans: []const Loan, len: u32) Error![]const Loan {
        if (!hasLoanFrom(loans, len)) return loans;
        var out: std.ArrayList(Loan) = .empty;
        for (loans) |l| if (l.root < len) try out.append(self.arena(), l);
        return out.items;
    }

    /// A loan set holding just `l`.
    pub fn oneLoan(self: *Checker, l: Loan) Error![]const Loan {
        const one = try self.arena().alloc(Loan, 1);
        one[0] = l;
        return one;
    }

    pub fn valueUnion(self: *Checker, a: Value, b: Value) Error!Value {
        return .{ .loans = try self.unionLoans(a.loans, b.loans) };
    }

    // -------------------------------------------------------------------------
    // Loans: which loan a var holds
    // -------------------------------------------------------------------------

    /// A live, non-external loan on a place of `root` that overlaps
    /// `path` (`Paths.overlap`), held by a var or a temporary. Vars that
    /// view `skip_alias_of` (payload bindings of that scrutinee) are
    /// ignored.
    pub fn findLoan(self: *Checker, root: VarId, path: PathId, q: LoanQuery, skip_alias_of: ?VarId) ?Loan {
        if (self.isViewed(root)) for (self.flows.items, self.vars.items, 0..) |f, v, holder| {
            if (skip_alias_of != null and v.alias_of == skip_alias_of) continue;
            for (f.loans) |l| if (self.loanMatches(l, root, path, q)) {
                if (live.holderLive(self, @intCast(holder), null)) return l;
                break;
            };
        };
        for (self.temps.items) |l| if (self.loanMatches(l, root, path, q)) return l;
        return null;
    }

    /// Whether `l` is a loan `q` asks for on a place of `root` that
    /// overlaps `path`. Only this compares paths.
    pub fn loanMatches(self: *const Checker, l: Loan, root: VarId, path: PathId, q: LoanQuery) bool {
        return l.root == root and !l.ext and (q == .any or l.kind == .write) and self.paths.overlap(l.path, path);
    }
};

// -----------------------------------------------------------------------------
// Helpers
// -----------------------------------------------------------------------------

pub fn containsLoan(set: []const Loan, l: Loan) bool {
    for (set) |x| if (x.sameAs(l)) return true;
    return false;
}

/// Two flows agree for the analysis (the position of a move is only
/// for messages).
pub fn flowEql(a: Flow, b: Flow) bool {
    return a.status == b.status and a.kept == b.kept and loanSetEql(a.loans, b.loans) and partSetEql(a.parts, b.parts) and pathSetEql(a.nones, b.nones);
}

pub fn pathSetEql(a: []const PathId, b: []const PathId) bool {
    if (a.len != b.len) return false;
    for (a) |p| if (std.mem.findScalar(PathId, b, p) == null) return false;
    return true;
}

pub fn hasPart(parts: []const Part, path: PathId) bool {
    for (parts) |p| if (p.path == path) return true;
    return false;
}

pub fn partSetEql(a: []const Part, b: []const Part) bool {
    if (a.len != b.len) return false;
    for (a) |p| if (!hasPart(b, p.path)) return false;
    return true;
}

pub fn loanSetEql(a: []const Loan, b: []const Loan) bool {
    for (a) |l| if (!containsLoan(b, l)) return false;
    for (b) |l| if (!containsLoan(a, l)) return false;
    return true;
}

pub fn hasLoanFrom(loans: []const Loan, start: u32) bool {
    for (loans) |l| if (l.root >= start) return true;
    return false;
}

/// The same IR node: the same leaf, or the same list.
pub fn sameNode(a: Sexp, b: Sexp) bool {
    return switch (a) {
        .src => |s| b == .src and b.src.pos == s.pos,
        .list => b == .list and a.items().ptr == b.items().ptr,
        else => false,
    };
}
