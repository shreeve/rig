//! A generic body's second walk, as at its instances.
//!
//! A generic body is checked once with no value of a type parameter's type
//! carrying a loan (`generic.zig`). What that walk leaves open only an
//! instance can say, and each such question is a `sema.Fact`: whether what a
//! parameter stands for can hold a view, runs a `drop` body that reads one, is
//! freed when dropped, is a task that can fail, or is what a call that can fail
//! gives, so that a `Task[T]` can fail; whether one type can own
//! what another views; whether a `$plain` branch is compiled.
//!
//!  1. `record` walks the body again with every fact true. That walk carries
//!     every loan and drops none for want of an answer, so a body it accepts
//!     breaks no rule at any instance, and nothing is recorded. It is not
//!     taken where the first walk met no question it answers another way
//!     (`unmet`): that walk was the same.
//!  2. A body it rejects is recorded on a parameter an instance binds
//!     (`PlainRequirement.again`), and each concrete instance walks it once
//!     more with that instance's own facts (`failureAt`), remembered by the
//!     facts the walk asked. The instance is refused where that walk finds an
//!     error, which says the line.
//!
//! Step 1 rests on one claim: a fact that turns true never removes an error. A
//! self-checking build tests it: it records every body, walks each instance,
//! and stops where a body step 1 accepted has an error at an instance, or
//! where a walk step 1 leaves out finds anything.

const std = @import("std");
const parser = @import("../parser.zig");
const sema = @import("../sema.zig");
const lower = @import("../lower.zig");
const ir = parser.ir;
const Sexp = parser.Sexp;
const SymbolId = sema.SymbolId;
const Fact = sema.Fact;
const Error = std.mem.Allocator.Error;
const state = @import("state.zig");
const types = @import("types.zig");
const notes = @import("notes.zig");
const generic = @import("generic.zig");
const transfer = @import("transfer.zig");
const exits = @import("exits.zig");
const Checker = state.Checker;
const self_check = @import("build_options").self_check;

/// The facts a second walk asks.
pub const Asks = struct {
    /// The instance that answers; null where every fact is true.
    at: ?Instance = null,
    asked: std.ArrayList(sema.FactAnswer) = .empty,
    /// The body walked.
    body: Sexp = .nil,
    /// The calls of function values: what they require of an instance is kept
    /// (`record`), since a second walk gives no value that could hold a view
    /// only in a type parameter's the views such a call may put in it.
    value_calls: std.ArrayList(u32) = .empty,
    /// The names that lose a task's error (`exits.checkLostTasks`), by where
    /// each is declared.
    lost: std.AutoHashMapUnmanaged(u32, sema.BodyFailure.Lost) = .empty,
};

/// An instance of a body of module `home`, as checker `by` sees it.
pub const Instance = struct {
    by: *Checker,
    home: *const sema.SemContext,
    subst: sema.TypeSubst,
};

/// Whether this is a first walk that has met no open question yet: each place
/// that reads `asks` looks there whether a walk with every fact true goes
/// another way, and says so (`differs`), but where the second only refuses
/// less than the first, which found nothing (`origins.checkOrigins` of a
/// function value, `generic.notItself`, and `origins.mayOwnView` of what a
/// closure holds). A first walk that met none is that
/// walk too, so `record` takes no second.
pub fn unmet(self: *const Checker) bool {
    return if (self.open) |o| !o.* else false;
}

/// Note that a walk with every fact true goes another way here than this
/// first walk.
pub fn differs(self: *const Checker) void {
    if (self.open) |o| o.* = true;
}

/// Whether `fact` is so: false in a body's first walk.
pub fn yes(self: *const Checker, fact: Fact) Error!bool {
    const asks = self.asks orelse return false;
    const at = asks.at orelse return true;
    for (asks.asked.items) |a| if (std.meta.eql(a.fact, fact)) return a.yes;
    const answer = try factAt(at.by, at.home, fact, at.subst);
    try asks.asked.append(self.gpa, .{ .fact = fact, .yes = answer });
    return answer;
}

/// Whether the code at `pos`, which `$plain` conditions guard, may be compiled
/// here. An instance compiles one side of an `if $plain(T)`, but every fact is
/// true in step 1, which walks and joins both, as it does any `if`'s.
pub fn compiled(self: *const Checker, pos: u32) Error!bool {
    const asks = self.asks orelse return true;
    if (asks.at == null) return true;
    for (self.sema.plain_regions.items) |r| {
        if (r.module_id != 0 and r.module_id != self.sema.module_id) continue;
        if (pos >= r.start and pos < r.end and !try yes(self, .{ .compiled = r.param })) return false;
    }
    return true;
}

/// Whether what runs where condition `cond` is false may be compiled here: not
/// past a `$plain(T)` alone where `T` is plain data.
pub fn elseCompiled(self: *const Checker, cond: Sexp) Error!bool {
    const asks = self.asks orelse return true;
    if (asks.at == null or !cond.isKind(.builtin)) return true;
    if (!std.mem.eql(u8, types.text(self, ir.Builtin.name(cond)), "plain")) return true;
    const args = ir.Builtin.args(cond);
    if (args.len != 1) return true;
    const a = args[0];
    const of = if (a.isKind(.builtin) and ir.Builtin.args(a).len >= 1) ir.Builtin.args(a)[0] else a;
    const ctx = self.sema;
    return switch (ctx.types.get(ctx.typeOf(of) orelse return true)) {
        .type_var => |r| !ctx.owns(r) or try yes(self, .{ .other = r.sym }),
        else => true,
    };
}

/// Whether call `node`, of method `callee` on a type parameter's iterator, may
/// give an item that views the iterator itself (`Fact.itself`): true for any
/// other call.
pub fn viewsItself(self: *const Checker, node: Sexp, callee: Sexp) Error!bool {
    if (self.asks == null or !callee.isKind(.member)) return true;
    if (!std.mem.eql(u8, types.text(self, ir.Member.name(callee)), "next")) return true;
    const ctx = self.sema;
    const obj = ir.Member.object(callee);
    const of = if (obj.isKind(.write) or obj.isKind(.read)) ir.get(obj, .operand) else obj;
    const base = switch (ctx.types.get(types.pointee(self, types.exprType(self, of)) orelse return true)) {
        .type_var => |r| if (ctx.owns(r)) r.sym else return true,
        else => return true,
    };
    const item = switch (ctx.types.get(types.exprType(self, node) orelse return true)) {
        .optional => |t| switch (ctx.types.get(t)) {
            .type_var => |r| if (ctx.owns(r)) r.sym else return true,
            else => return true,
        },
        else => return true,
    };
    const assoc = ctx.symbols.items[item].assoc_of orelse return true;
    return assoc.base != base or assoc.api != .iter or try yes(self, .{ .itself = item });
}

/// Whether a value of `ty` may be a task or a set of tasks that can fail here,
/// by what a type parameter or an associated type stands for: its own type, or
/// what a task of type `ty` gives. False in a first walk, and for a type that
/// copies, which no task does.
pub fn mayFail(self: *const Checker, ty: sema.TypeId) Error!bool {
    const ctx = self.sema;
    const given = sema.taskResult(ctx, ty);
    const s = switch (ctx.types.get(given orelse ty)) {
        .type_var => |r| if (ctx.owns(r)) r.sym else return false,
        else => return false,
    };
    if (given == null and sema.boundApis(ctx, ctx.symbols.items[s]).contains(.Copy)) return false;
    if (self.asks == null) differs(self);
    return yes(self, if (given == null) .{ .fails = s } else .{ .fallible = s });
}

/// Whether a value of `ty` holds an associated type's that is a write view
/// here, or holds one, which no type parameter's own is.
pub fn writes(self: *const Checker, ty: sema.TypeId) Error!bool {
    const ctx = self.sema;
    if (self.asks == null and !unmet(self)) return false;
    if (!ctx.typeInfo(ty).has_type_var) return false;
    var held: std.ArrayList(SymbolId) = .empty;
    defer held.deinit(self.gpa);
    try reached(self, ty, &held);
    for (held.items) |s| {
        if (ctx.symbols.items[s].assoc_of == null or !mayHold(ctx, s) or sema.boundApis(ctx, ctx.symbols.items[s]).contains(.Copy)) continue;
        if (self.asks == null) {
            differs(self);
            return false;
        }
        if (try yes(self, .{ .writes = s })) return true;
    }
    return false;
}

/// Whether a value of `ty`, which names a type parameter, may hold a task or
/// a set of tasks here: by the type itself, or by what its type parameters and
/// associated types stand for.
pub fn tasks(self: *const Checker, ty: sema.TypeId) Error!bool {
    if (sema.holdsTask(self.sema, ty)) return true;
    if (self.asks == null) differs(self);
    return yes(self, .{ .tasks = ty });
}

/// The first type parameter or associated type a value of `ty` reaches that
/// may hold a view here; null for none, and in a first walk.
pub fn holder(self: *const Checker, ty: sema.TypeId) Error!?SymbolId {
    return firstHolder(self, ty, false);
}

/// Whether a value of `ty` reaches an associated type's that may hold a view
/// here.
pub fn holdsAssoc(self: *const Checker, ty: ?sema.TypeId) Error!bool {
    return try firstHolder(self, ty orelse return false, true) != null;
}

/// `holder`, of the associated types alone where `assoc`.
fn firstHolder(self: *const Checker, ty: sema.TypeId, assoc: bool) Error!?SymbolId {
    const ctx = self.sema;
    if (self.asks == null and !unmet(self)) return null;
    if (!ctx.typeInfo(ty).has_type_var) return null;
    var held: std.ArrayList(SymbolId) = .empty;
    defer held.deinit(self.gpa);
    try reached(self, ty, &held);
    for (held.items) |s| {
        if (assoc and ctx.symbols.items[s].assoc_of == null) continue;
        if (!mayHold(ctx, s)) continue;
        if (self.asks == null) {
            differs(self);
            return null;
        }
        if (try yes(self, .{ .holds = s })) return s;
    }
    return null;
}

/// The type parameters and associated types a value of `ty` reaches, or each
/// of several results (`-> (Int, T)`).
fn reached(self: *const Checker, ty: sema.TypeId, held: *std.ArrayList(SymbolId)) Error!void {
    const ctx = self.sema;
    const parts = sema.resultsOf(ctx, ty) orelse return sema.reachedTypeVars(ctx, ty, held, self.gpa);
    for (parts) |t| try sema.reachedTypeVars(ctx, t, held, self.gpa);
}

fn mayHold(ctx: *const sema.SemContext, s: SymbolId) bool {
    const sym = ctx.symbols.items[s];
    return !sym.flags.set_param and !sema.boundApis(ctx, sym).contains(.Owned);
}

/// Whether `fact` of a body of `home` is so at the instance `subst`; true
/// where the instance leaves it open.
fn factAt(by: *Checker, home: *const sema.SemContext, fact: Fact, subst: sema.TypeSubst) Error!bool {
    const ctx = by.sema;
    switch (fact) {
        .holds => |s| return types.mayCarryLoan(by, try generic.standsFor(by, home, s, subst) orelse return true),
        .reads => |s| {
            const t = try generic.standsFor(by, home, s, subst) orelse return true;
            return sema.argDropRunsBody(ctx, t) and types.mayCarryLoan(by, t);
        },
        .fails => |s| return sema.losesError(ctx, try generic.standsFor(by, home, s, subst) orelse return true),
        .fallible => |s| return ctx.types.get(try generic.standsFor(by, home, s, subst) orelse return true) == .fallible,
        .frees => |s| return sema.typeHasDropGlue(ctx, try generic.standsFor(by, home, s, subst) orelse return true),
        .compiled => |s| return sema.plainKnown(ctx, home.ref(s), subst.params, subst.args),
        .other => |s| return !(ctx.plain_answers.get(try generic.standsFor(by, home, s, subst) orelse return true) orelse false),
        .writes => |s| return types.carriesWriteView(by, try generic.standsFor(by, home, s, subst) orelse return true),
        .tasks => |given| {
            const ty = try sema.substituteType(by.interner, given, subst);
            return ctx.typeInfo(ty).has_type_var or sema.containsPoison(ctx, ty) or sema.holdsTask(ctx, ty);
        },
        .itself => |s| {
            const assoc = home.symbols.items[s].assoc_of.?;
            const item = try generic.standsFor(by, home, s, subst) orelse return true;
            const base = try generic.standsFor(by, home, assoc.base, subst) orelse return true;
            const ref = home.ref(assoc.base);
            return try sema.assocViewsBase(by.interner, &.{ref}, &.{base}, ref, assoc, item) != null;
        },
        .owns => |o| {
            const h = try sema.substituteType(by.interner, o.holder, subst);
            const v = try sema.substituteType(by.interner, o.view, subst);
            if (ctx.typeInfo(h).has_type_var or ctx.typeInfo(v).has_type_var) return true;
            if (sema.containsPoison(ctx, h) or sema.containsPoison(ctx, v)) return true;
            var scratch = std.heap.ArenaAllocator.init(by.gpa);
            defer scratch.deinit();
            return try sema.viewReach(ctx, scratch.allocator(), h, v) == .owned;
        },
    }
}

/// Walk the generic body `root` declares with every fact true (step 1), and
/// record it for its instances where that finds an error. The walk reports
/// nothing. `requires`: whether the first walk left something for each
/// instance to meet (`PlainRequirement`), which the build is to stop at an
/// instance not asked for too (`rig.asked`).
/// A first walk that met no question the second answers another way (`open`)
/// was that walk: only a self-checking build takes the second then, and stops
/// where it finds anything.
pub fn record(self: *Checker, body: sema.BodyAgain, tvars: []const SymbolId, requires: bool, open: bool) Error!void {
    if (!open and !requires and !self_check) return;
    const ctx = self.sema;
    const param = tvars[0];
    const reqs = self.plain_reqs.items.len;
    const diags = self.diagnostics.items.len;
    const found = self.errors_found;
    var asks: Asks = .{};
    defer asks.lost.deinit(self.gpa);
    defer asks.value_calls.deinit(self.gpa);
    self.asks = &asks;
    const walked = if (open or self_check) transfer.walkFunOnce(self, body.root, body.name, body.tparams, body.params, body.returns, body.body);
    self.asks = null;
    try walked;
    const failed = self.errors_found != found;
    for (self.diagnostics.items[diags..]) |d| self.gpa.free(d.message);
    self.diagnostics.shrinkRetainingCapacity(diags);
    self.errors_found = found;
    // What a function value's call requires stays: it may be passed a view
    // the first walk saw in no type parameter's value.
    var kept = reqs;
    for (self.plain_reqs.items[reqs..]) |r| if (r.callable != null and std.mem.findScalar(u32, asks.value_calls.items, r.pos) != null) {
        self.plain_reqs.items[kept] = r;
        kept += 1;
    };
    self.plain_reqs.shrinkRetainingCapacity(kept);
    if (!open and (failed or kept > reqs)) std.debug.panic("{s}: internal error: the generic body at {d} met no open question, and its second walk finds more", .{ ctx.name, notes.startOf(self, body.root) });
    const asks_each = failed or requires or kept > reqs;
    if (!asks_each and !self_check) return;
    if (asks_each) try self.interner.asking.put(self.interner.allocator, sema.decisionKeyOf(body.root).?, tvars);
    const a = self.interner.arena.allocator();
    const again = try a.create(sema.BodyAgain);
    again.* = body;
    again.accepted = !failed;
    again.tvars = tvars;
    // An API's default and an addition's method are walked where the program
    // reaches them (`checkReaches`), and any other body at each instance of
    // its type or function.
    const reached_at: ?u32 = if (addedBy(ctx, body) != null) body.name.src.pos else if (body.owner) |o| (if (ctx.symbols.items[o].kind == .api) body.method else null) else null;
    try self.plain_reqs.append(self.gpa, .{ .param = param, .pos = notes.startOf(self, body.root), .again = again, .method = reached_at });
}

/// The type parameters an instance binds, its own before its type's (for an
/// API's default, `Self`): the first is bound with the last, so the body is
/// recorded on it. Null where it has none.
pub fn typeParams(self: *Checker, body: sema.BodyAgain) Error!?[]const SymbolId {
    const ctx = self.sema;
    var out: std.ArrayList(SymbolId) = .empty;
    const a = self.interner.arena.allocator();
    for (body.tparams.items()) |n| {
        const s = ctx.symbolOf(if (n.isKind(.@":")) ir.get(n, .name) else n) orelse continue;
        if (ctx.symbols.items[s].kind != .generic_param) continue;
        try out.append(a, s);
    }
    const outer = if (addedBy(ctx, body)) |c| c.params else if (body.owner) |o| sema.bodyParams(ctx, o, body.method) else &.{};
    for (outer) |s| if (ctx.symbols.items[s].kind != .param) {
        try out.append(a, s);
    };
    return if (out.items.len > 0) out.items else null;
}

/// The addition whose method `body` is (`add Wrap[T]: Shape`); null for any
/// other body.
fn addedBy(ctx: *const sema.SemContext, body: sema.BodyAgain) ?sema.Conformance {
    if (body.owner != null or body.name != .src) return null;
    for (ctx.conformances.items) |c| for (c.methods) |f| if (f.decl_pos == body.name.src.pos) return c;
    return null;
}

/// Whether an instance decides a fact of one of `tvars` (`isOpen`): where it
/// decides none, all it answers is what the first walk left it to meet.
pub fn anyOpen(ctx: *const sema.SemContext, tvars: []const SymbolId) bool {
    for (tvars) |s| if (isOpen(ctx, s)) return true;
    return false;
}

/// Whether an instance decides a fact of `s`: not for one that copies and owns
/// what it holds, unless an associated type's, but for whether it is what a
/// call that can fail gives (`Fact.fallible`).
fn isOpen(ctx: *const sema.SemContext, s: SymbolId) bool {
    const sym = ctx.symbols.items[s];
    if (sym.assoc.len > 0) return true;
    if (sym.flags.set_param) return false;
    const apis = sema.boundApis(ctx, sym);
    return !(apis.contains(.Copy) and apis.contains(.Owned));
}

/// An instance's error, and the facts of the instance its walk asked.
pub const Refusal = struct { failure: sema.BodyFailure, asked: []const sema.FactAnswer };

fn outcome(self: *Checker, home: *const sema.SemContext, body: *const sema.BodyAgain, subst: sema.TypeSubst, w: sema.BodyAgain.PastWalk) Error!?Refusal {
    if (w.failure) |f| return .{ .failure = f, .asked = w.asked };
    try noteAsked(self, home, body, subst);
    return null;
}

/// What the type parameters of `body`, a generic body of `home`, are at the
/// instance `subst`; null where it leaves one open.
fn argsAt(self: *Checker, home: *const sema.SemContext, body: *const sema.BodyAgain, subst: sema.TypeSubst) Error!?[]const sema.TypeId {
    const args = try self.interner.arena.allocator().alloc(sema.TypeId, body.tvars.len);
    for (body.tvars, args) |s, *t| t.* = try generic.standsFor(self, home, s, subst) orelse return null;
    return args;
}

/// Record that this module asked the instance `subst` of `body`
/// (`SemContext.asked_bodies`).
fn noteAsked(self: *Checker, home: *const sema.SemContext, body: *const sema.BodyAgain, subst: sema.TypeSubst) Error!void {
    if (home.asking.get(sema.decisionKeyOf(body.root).?) == null) return;
    const ctx = self.interner;
    const args = try argsAt(self, home, body, subst) orelse return;
    const gop = try ctx.asked_bodies.getOrPut(ctx.allocator, .{ .module = home.module_id, .pos = home.startOf(body.root) });
    if (!gop.found_existing) gop.value_ptr.* = .empty;
    for (gop.value_ptr.items) |x| if (std.mem.eql(sema.TypeId, x, args)) return;
    try gop.value_ptr.append(ctx.arena.allocator(), args);
}

/// Why the instance `subst` of `body`, a generic body of `home`, breaks a
/// rule, or null; null too where it still names a type parameter, which the
/// instance that binds that answers.
pub fn failureAt(self: *Checker, home: *const sema.SemContext, body: *sema.BodyAgain, subst: sema.TypeSubst) Error!?Refusal {
    const ctx = self.sema;
    for (subst.args) |t| if (ctx.typeInfo(t).has_type_var or sema.containsPoison(ctx, t)) return null;
    // Asked with one of them open, whose facts would all be true, the body
    // would break a rule that no instance of it breaks: the instance of a
    // method with parameters of its own asks it, not where the method is
    // reached or its API's method called.
    const args = try argsAt(self, home, body, subst) orelse return null;
    if (self_check) _ = try sema.checkedBefore(ctx, try self.asked_key.ofBody(ctx, home.module_id, home.startOf(body.root), args));
    if (body.accepted and !self_check) {
        try noteAsked(self, home, body, subst);
        return null;
    }
    for (body.walks.items) |w| {
        for (w.asked) |q| {
            if (try factAt(self, home, q.fact, subst) != q.yes) break;
        } else return outcome(self, home, body, subst, w);
    }
    const w = try walkAt(self, home, body, subst);
    if (body.accepted and w.failure != null) std.debug.panic("{s}: internal error: the generic body at {d} breaks a rule at an instance and none with every fact true: {s}", .{ home.name, w.failure.?.pos, w.failure.?.message });
    try body.walks.append(mutable(self, home).arena.allocator(), w);
    return outcome(self, home, body, subst, w);
}

/// `home`, which this checker's module may be, to lower and walk its bodies.
fn mutable(self: *Checker, home: *const sema.SemContext) *sema.SemContext {
    return if (home == self.sema) self.interner else self.sema.foreign_semas.get(home.module_id).?;
}

/// Walk `body` with the facts of the instance `subst` (step 2), in a checker
/// of its own module. A module's constants are in no scope there: they live as
/// long as the program and never change, so no view of one breaks a rule.
fn walkAt(self: *Checker, home: *const sema.SemContext, body: *const sema.BodyAgain, subst: sema.TypeSubst) Error!sema.BodyAgain.PastWalk {
    const in = mutable(self, home);
    // A module's LIR is freed once it is checked: lower this body again.
    const lowers = in.lowered == null;
    if (lowers) in.lowered = try lower.lowerModule(self.gpa, in, body.root, .{ .checked = true, .only = body.root });
    defer if (lowers) {
        in.lowered.?.deinit();
        in.lowered = null;
    };
    var c = try Checker.init(self.gpa, home.source, in);
    defer c.deinit();
    var asks: Asks = .{ .at = .{ .by = self, .home = home, .subst = subst }, .body = body.body };
    defer asks.asked.deinit(self.gpa);
    defer asks.value_calls.deinit(self.gpa);
    defer asks.lost.deinit(self.gpa);
    c.asks = &asks;
    c.decl_phase = .code;
    c.decl_owner = body.owner;
    c.method_pos = body.method;
    try transfer.walkFunOnce(&c, body.root, body.name, body.tparams, body.params, body.returns, body.body);
    const a = in.arena.allocator();
    var failure: ?sema.BodyFailure = null;
    for (c.diagnostics.items, 0..) |d, i| if (d.severity == .@"error") {
        // A lost error is said only where nothing else is wrong: a method may
        // never be called, and then loses none (`checkInstance`).
        const lost: ?sema.BodyFailure.Lost = if (std.mem.endsWith(u8, d.message, exits.lost_call)) asks.lost.get(d.pos) orelse .{ .name = "", .where = .end, .discard = false } else null;
        if (lost != null and failure != null) continue;
        var said: std.ArrayList(sema.BodyFailure.Note) = .empty;
        for (c.diagnostics.items[i + 1 ..]) |n| {
            if (n.severity != .note) break;
            try said.append(a, .{ .pos = n.pos, .message = try a.dupe(u8, n.message) });
        }
        failure = .{ .pos = d.pos, .message = try a.dupe(u8, d.message), .notes = said.items, .lost = if (lost) |l| .{ .name = try a.dupe(u8, l.name), .where = l.where, .discard = l.discard } else null };
        if (lost == null) break;
    };
    return .{ .asked = try a.dupe(sema.FactAnswer, asks.asked.items), .failure = failure };
}

/// Report the instance `shown`, made at `site`, of each body recorded on
/// `param` that breaks a rule there. Whether one was.
pub fn checkInstance(self: *Checker, site: u32, shown: []const u8, param: sema.SymbolRef, subst: sema.TypeSubst) Error!bool {
    const ctx = self.sema;
    const on = generic.reqsOf(self, param);
    for (on.list) |r0| {
        const r = on.on(ctx, r0, param) orelse continue;
        const body = r.again orelse continue;
        const f = try failureAt(self, on.home, body, subst) orelse continue;
        if (f.failure.lost != null and whereReached(on.home, body)) continue;
        if (try unwritten(self, on.home, body, f.failure)) |u| {
            try notes.err(self, site, "`{s}.{s}` breaks a rule in the generic body{s}: {s}", .{ shown, u.method, try where(self, on.home, f, subst), u.message });
        } else try notes.err(self, site, "`{s}` breaks a rule in the generic body{s}: {s}", .{ shown, try where(self, on.home, f, subst), f.failure.message });
        try noteFailure(self, r.module_id, f.failure);
        return true;
    }
    return false;
}

/// For an error lost in a method no call names, which its type is refused for
/// where it is made: that method, and the message, up to its `:`, with a way
/// out that fits.
fn unwritten(self: *Checker, home: *const sema.SemContext, body: *const sema.BodyAgain, f: sema.BodyFailure) Error!?struct { method: []const u8, message: []const u8 } {
    const lost = f.lost orelse return null;
    if (body.tparams.items().len > 0) return null;
    const method = sema.unwrittenMethod(home, body.owner orelse return null, body.method orelse return null) orelse return null;
    const a = self.arena();
    const discard: []const u8 = if (!lost.discard) "" else switch (lost.where) {
        .end => try a.print("throw it away with `<{s}` where that scope ends, or ", .{lost.name}),
        .some_paths => try a.print("throw it away on each path that still holds it, `<{s}`, or ", .{lost.name}),
        .earlier => try a.print("throw it away before that, `<{s}`, or ", .{lost.name}),
        .passed_on => try a.print("write `errdefer <{s}` straight after it is declared, or ", .{lost.name}),
    };
    return .{ .method = method, .message = try a.print("{s}. Rig calls `{s}` by itself, so it is checked where the type is made, used or not: {s}wait for the task first, and make the type of what it gives", .{ f.message[0..std.mem.findScalarLast(u8, f.message, ':').?], method, discard }) };
}

/// Whether an error `body` loses is asked for where the program reaches it
/// (`checkReaches`), not at each instance of its type: a generic type's method
/// with no type parameter of its own, which a call names.
fn whereReached(home: *const sema.SemContext, body: *const sema.BodyAgain) bool {
    const owner = body.owner orelse return false;
    const pos = body.method orelse return false;
    return home.symbols.items[owner].kind == .generic_type and body.tparams.items().len == 0 and !sema.methodCalledUnwritten(home, owner, pos);
}

/// What of the instance `subst` makes the generic body of `home` break the
/// rule, as `, where ...`: what is a write view, holds a view, is a task that
/// can fail, or is freed; empty for none.
pub fn where(self: *Checker, home: *const sema.SemContext, f: Refusal, subst: sema.TypeSubst) Error![]const u8 {
    const kinds: []const std.meta.Tag(Fact) = if (f.failure.lost != null) &.{ .fails, .fallible } else &.{ .writes, .holds, .frees };
    for (kinds) |kind| for (f.asked) |q| {
        if (!q.yes or q.fact != kind) continue;
        const s = switch (q.fact) {
            .writes, .holds, .fails, .fallible, .frees => |s| s,
            else => unreachable,
        };
        const t = try generic.standsFor(self, home, s, subst) orelse continue;
        const sym = home.symbols.items[s];
        return std.fmt.allocPrint(self.arena(), ", where `{s} = {s}` {s}", .{ sym.name, try sema.formatTypeIn(self.sema, self.arena(), t), switch (kind) {
            .writes => "is a write view, or holds one",
            .holds => "can hold a view",
            .fails => if (sema.isTaskSet(self.sema, t)) "is a set of tasks that can fail" else "is a task that can fail",
            .fallible => "is what a call that can fail gives",
            else => "owns what it frees",
        } });
    };
    return "";
}

/// Report each API's default and addition's method the program reaches
/// (`sema.BodyReach`) that breaks a rule at the type it is reached on, and
/// each method of a generic type's own that loses an error there.
pub fn checkReaches(self: *Checker) Error!void {
    const ctx = self.sema;
    var reported: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer reported.deinit(self.gpa);
    for (ctx.body_reaches.items) |reach| {
        if (reported.contains(reach.site)) continue;
        const home = sema.bodyHome(ctx, reach.fun) orelse continue;
        for (if (home == ctx) self.plain_reqs.items else home.plainReqs()) |r| {
            const body = r.again orelse continue;
            if (r.module_id != 0) continue;
            const own = r.method == null and body.method == reach.fun.pos and whereReached(home, body);
            if (!own and r.method != reach.fun.pos) continue;
            const subst: sema.TypeSubst = .{ .params = reach.params, .args = reach.args };
            const f = try failureAt(self, home, body, subst) orelse continue;
            if (own and f.failure.lost == null) continue;
            try reported.put(self.gpa, reach.site, {});
            const tname = try sema.formatTypeIn(ctx, self.arena(), reach.recv);
            if (own) {
                try notes.err(self, reach.site, "`{s}.{s}` breaks a rule in the generic body{s}: {s}", .{ tname, reach.method, try where(self, home, f, subst), f.failure.message });
                try noteFailure(self, home.module_id, f.failure);
                continue;
            }
            try notes.err(self, reach.site, "`{s}.{s}`, which {s} gives `{s}`, breaks a rule in the generic body{s}: {s}; give `{s}` its own `{s}`", .{ tname, reach.method, if (addedBy(home, body.*) != null) "an `add`" else "an API", tname, try where(self, home, f, subst), f.failure.message, tname, reach.method });
            try noteFailure(self, home.module_id, f.failure);
        }
    }
}

/// Where the body of module `module_id` breaks the rule, and why.
pub fn noteFailure(self: *Checker, module_id: u32, f: sema.BodyFailure) Error!void {
    try notes.noteIn(self, module_id, f.pos, "here", .{});
    for (f.notes) |n| try notes.noteIn(self, module_id, n.pos, "{s}", .{n.message});
}

/// A self-checking build stops where the program makes an instance, or
/// reaches a method, whose body no module asked there. A call's instance of
/// an API's method is one of no body: the implementation's is.
pub fn assertAsked(self: *Checker) Error!void {
    const ctx = self.sema;
    if (self.errors_found > 0 or ctx.hasErrors() or ctx.failed_elsewhere) return;
    for (ctx.fn_instances.items) |f| try assertAskedOf(self, f.inst.params, f.inst.subst(), f.inst.body, !isReach(ctx, f.inst));
    for (ctx.repeat_instances.items) |inst| try assertAskedOf(self, inst.params, inst.subst(), inst.body, !isReach(ctx, inst));
    for (ctx.body_reaches.items) |r| try assertAskedOf(self, r.params, .{ .params = r.params, .args = r.args }, r.fun, false);
    for (ctx.instantiation_sites.keys()) |ty| switch (ctx.types.get(ty)) {
        .parameterized_nominal => |pn| {
            const params = sema.paramRefs(ctx, pn.sym);
            if (params.len == pn.args.len) try assertAskedOf(self, params, .{ .params = params, .args = pn.args }, null, false);
        },
        else => {},
    };
}

/// Whether `inst` is the one the reach of a method under bounds makes
/// (`recordBodyReach`), of the parameters that stand for its type's alone:
/// a call of one with others besides makes the instance that binds all.
fn isReach(ctx: *const sema.SemContext, inst: sema.FnInstance) bool {
    const fun = inst.body orelse return false;
    const home = sema.bodyHome(ctx, fun) orelse return false;
    const own = home.owner_methods.get(fun.pos) orelse return false;
    return inst.params.len == own.params.len;
}

/// Each body recorded in the modules of `params` that `subst` is an instance
/// of was asked there: the body `fun`, all of whose parameters an instance
/// that `binds` them gives; or, for null, each on one of `params` that no
/// reach asks and whose parameters are all given.
fn assertAskedOf(self: *Checker, params: []const sema.SymbolRef, subst: sema.TypeSubst, fun: ?sema.FnRef, binds: bool) Error!void {
    const ctx = self.sema;
    for (subst.args) |t| if (ctx.typeInfo(t).has_type_var or sema.containsPoison(ctx, t)) return;
    if (params.len == 0) return;
    const home = if (fun) |f| sema.bodyHome(ctx, f) orelse return else sema.homeOf(ctx, params[params.len - 1]);
    for (if (home == ctx) self.plain_reqs.items else home.plainReqs()) |r| {
        const body = r.again orelse continue;
        if (r.module_id != 0 and r.module_id != home.module_id) continue;
        if (fun) |f| {
            if (body.name != .src or body.name.src.pos != f.pos) continue;
        } else if (r.method != null or for (params) |p| {
            if (p == home.ref(r.param)) break false;
        } else true) continue;
        const args = try argsAt(self, home, body, subst) orelse {
            if (fun != null and binds) std.debug.panic("{s}: internal error: an instance of the generic method at {d} leaves a parameter of its body open", .{ ctx.name, home.startOf(body.root) });
            continue;
        };
        if (ctx.program_types.checked.contains(try self.asked_key.ofBody(ctx, home.module_id, home.startOf(body.root), args))) continue;
        std.debug.panic("{s}: internal error: the program makes an instance of the generic body at {d} of `{s}` that the ownership check was not asked about", .{ ctx.name, home.startOf(body.root), home.name });
    }
}
