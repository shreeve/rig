//! Exits: the one exit primitive every path leaves a scope through
//! (docs/CORE.md section 9), which runs defers, reports the loans it
//! would drop, and rewinds when the path goes on.

const std = @import("std");
const self_check = @import("build_options").self_check;
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const fixits = @import("../fixits.zig");
const sema = @import("../sema.zig");
const diag = @import("../diag.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const Error = std.mem.Allocator.Error;
const state = @import("state.zig");
const live = @import("live.zig");
const generic = @import("generic.zig");
const again = @import("again.zig");
const transfer = @import("transfer.zig");
const lowered = @import("lowered.zig");
const lowering = @import("../lower.zig");
const lir = @import("../lir.zig");
const rules = @import("rules.zig");
const notes = @import("notes.zig");
const types = @import("types.zig");
const typecheck = @import("../typecheck.zig");
const returns_here = @import("../check/never.zig").returns_here;
const Checker = state.Checker;
const Loan = state.Loan;
const Point = state.Point;
const State = state.State;
const TypeId = sema.TypeId;
const Value = state.Value;
const VarId = state.VarId;
const containsLoan = state.containsLoan;
const partSetEql = state.partSetEql;
const sameNode = state.sameNode;

/// An exit at which defers run, and so are re-checked (`exitTo`).
pub const Exit = union(enum) {
    /// The innermost scope's end, where the path falls through.
    scope_end,
    /// `break` / `continue`, leaving the scopes at this index and above.
    jump: usize,
    /// `return`, and whether it fails the function (`SemContext.exitFails`).
    @"return": sema.Fails,
    /// `e!` or `e?`: the path that leaves the function, and whether it
    /// fails it.
    propagate: sema.Fails,

    /// Whether the path being checked goes on past the exit. Where it
    /// ends, the defers run on it and what they do stays, so a view
    /// one stores is reported where it outlives what it views. Where
    /// it goes on, they run only on a path that leaves there: they are
    /// checked, and their effects undone.
    pub fn goesOn(e: Exit) bool {
        return switch (e) {
            .scope_end, .jump, .@"return" => false,
            .propagate => true,
        };
    }
};

// -----------------------------------------------------------------------------
// Core section 9: per path, one exit primitive
// -----------------------------------------------------------------------------

/// How a path ends (`exitTo`).
pub const ExitTo = struct {
    /// The point the path leaves for: on it, the vars declared since
    /// leave scope, and its state is relative to this point. Null
    /// where the path leaves the function (`return`, `e!`, `e?`, a
    /// failing result) or falls out of the innermost scope, whose end
    /// reports and drops its own vars (`popScope`).
    to: ?Point = null,
    /// The exit, whose defers run first; null where none run.
    exit: ?Exit = null,
    /// Where the path goes on, for liveness: a point of the body's
    /// flow, or after the walk's point when null.
    resume_at: ?live.Loc = null,
    /// The loans of the value the path leaves with: a result, a
    /// `break` value, a block's value. It is formed before the
    /// defers run and lives after them, so they run while it views
    /// what it views (`runDefers`).
    result: []const Loan = &.{},
};

/// The one way a path ends. It runs the defers its exit runs (their
/// effects stay only where the path ends, `Exit.goesOn`), reports
/// each loan the path drops that a holder still live where it goes
/// on keeps (`reportDropped`), and gives the path's state relative to
/// `x.to`.
pub fn exitTo(self: *Checker, x: ExitTo) Error!State {
    if (x.exit) |e| {
        // The defers that `e` runs, re-checked against the state here.
        const back: ?Point = if (e.goesOn()) try self.here() else null;
        const top = self.scopes.items.len - 1;
        const held = if (e == .scope_end) null else try dropPendingHolds(self, x.to);
        const at = self.point;
        defer self.point = at;
        switch (e) {
            .scope_end => try runDefers(self, top, false, x.result),
            .jump => |depth| try runDefersTo(self, depth, false, x.result),
            .@"return", .propagate => |fails| try runEachWay(self, fails, x.result),
        }
        if (held) |h| {
            self.temps.clearRetainingCapacity();
            try self.temps.appendSlice(self.gpa, h);
        }
        if (back) |p| try self.rewind(p);
    }
    const to = x.to orelse return .{ .reachable = false };
    try notes.reportDropped(self, to.vars, x.resume_at);
    var s = try self.capture(to);
    // A jump leaves the statements it is in, which end there: the
    // loans they took and keep for their own ends (`temps`) do not go
    // on with it; the point it goes to has its own.
    if (x.exit) |e| if (e == .jump) {
        s.temps = to.temps;
    };
    return s;
}

/// Run the defers of an exit that leaves the function. Where it may fail
/// or not, they run each way from the state here, and what holds after is
/// what holds on both.
fn runEachWay(self: *Checker, fails: sema.Fails, result: []const Loan) Error!void {
    if (fails != .may or !hasErrdefer(self)) return runDefersTo(self, 0, fails != .no, result);
    const p = try self.here();
    try runDefersTo(self, 0, true, result);
    const failed = try self.capture(p);
    try self.rewind(p);
    try runDefersTo(self, 0, false, result);
    const went = try self.capture(p);
    try self.rewind(p);
    try self.apply(try self.join(failed, went));
}

/// Whether an exit from here that leaves the function passes an
/// `errdefer` (`runDefersTo`).
fn hasErrdefer(self: *const Checker) bool {
    var si = self.scopes.items.len;
    while (si > self.defer_scope) {
        si -= 1;
        for (self.scopes.items[si].defers.items) |d| if (d.err_only) return true;
        if (self.scopes.items[si].kind != .block) break;
    }
    return false;
}

/// Before the defers of an exit that leaves the statement it is in
/// run (a `return`, `e!`, `e?`, a jump), drop the statement's
/// temporary loans: the values that carry them are left unfinished,
/// and the operations that would take them never run (a call after
/// its arguments, `f(!v, g()!)`; a write self's call; a consumer of a
/// value read in place). Those views have had their last use; none
/// holds a value with a `drop` body, which is a var of its own. Each
/// hold the point a jump goes to keeps stays (`to`). Returns the
/// temporaries to restore after.
pub fn dropPendingHolds(self: *Checker, to: ?Point) Error!?[]const Loan {
    var any = false;
    for (self.temps.items) |l| if (!(if (to) |p| containsLoan(p.temps, l) else false)) {
        any = true;
        break;
    };
    if (!any) return null;
    const held = try self.arena().dupe(Loan, self.temps.items);
    var n: usize = 0;
    for (held) |l| {
        if (!(if (to) |p| containsLoan(p.temps, l) else false)) continue;
        self.temps.items[n] = l;
        n += 1;
    }
    self.temps.shrinkRetainingCapacity(n);
    return held;
}

// -----------------------------------------------------------------------------
// Defer
// -----------------------------------------------------------------------------

/// `defer` / `errdefer`: the body runs at scope exit. It is checked
/// where it is written (and may not change outer state), then again
/// at each exit of its scope against the state there.
pub fn walkDefer(self: *Checker, e: lowered.Expr) Error!void {
    const node = e.node;
    const body = ir.get(node, .body);
    const r = lowered.lastRegion(lowered.stepsIn(self, e));
    const moves = try checkDeferBody(self, body, r, node.kind().?);
    try self.scopes.items[self.scopes.items.len - 1].defers.append(self.gpa, .{ .body = body, .r = r, .vars = @intCast(self.vars.items.len), .err_only = node.isKind(.@"errdefer"), .moves = moves });
}

/// `errdefer <u`: it moves nothing and runs nothing. From here on, an error
/// that leaves the function gives `u` up, whatever `u` then holds. It is said
/// of the var, not of its name: a `new u` later is another.
pub fn walkGivesUp(self: *Checker, node: Sexp) Error!void {
    const sym = self.sema.givenUp(node) orelse return;
    const id = self.varOf(sym) orelse return;
    const v = &self.vars.items[id];
    const pos = ir.GivesUp.name(node).src.pos;
    if (self.sema.symbols.items[sym].kind == .capture and !self.sema.isOnceCapture(sym)) return notes.err(self, pos, "cannot give up captured `{s}`: the closure keeps what it captures for every call", .{v.name});
    if (v.standsInPlace()) return notes.err(self, pos, "cannot give up `{s}`: it is a view of a value that another place owns, and drops", .{v.name});
    v.at_error = .given_up;
}

/// Walk a `defer` body, which region `r` runs: where it is written
/// (`written`, as a `defer` or an `errdefer`), and its effects undone; at an
/// exit, where it runs (null), leaving them to `exitDefers`. Gives the var
/// outside it that it is refused for moving, where it is written.
pub fn checkDeferBody(self: *Checker, body: Sexp, r: ?lir.RegionId, written: ?rig.Tag) Error!?VarId {
    const snap = try self.here();
    const saved_loop = self.loop;
    const saved_in_defer = self.in_defer;
    const saved_scope = self.defer_scope;
    const saved_point = self.point;
    self.loop = null;
    self.in_defer = true;
    self.defer_scope = self.scopes.items.len;
    _ = try transfer.walkStmtValueE(self, lowered.bodyStmt(self, body, r orelse lowered.uncovered(self, body)), null);
    self.point = saved_point;
    self.loop = saved_loop;
    self.in_defer = saved_in_defer;
    self.defer_scope = saved_scope;
    const kind = written orelse return null;
    // A body that moves an outer binding and assigns it again
    // (`defer x = f(<x)`) leaves it as it was, and still moved it.
    const moved = movedInDefer(self, snap);
    const m: Moved = moved orelse for ((try self.leave(snap, null)).changes) |e| {
        if (e.flow.status != self.flows.items[e.id].status) break .{ .id = e.id, .part = false };
        if (!partSetEql(e.flow.parts, self.flows.items[e.id].parts)) break .{ .id = e.id, .part = true };
    } else return null;
    const v = &self.vars.items[m.id];
    const what = if (m.part) "move a field out of" else "move or drop";
    const loses = if (v.ty) |ty| sema.losesError(self.sema, ty) else false;
    if (kind == .@"errdefer" and !m.part and !std.mem.eql(u8, v.name, "@")) {
        try notes.errAt(self, body, "an `errdefer` body cannot {s} `{s}`; of the names outside it, an `errdefer` may only give one up, alone on its line, straight after it is declared: `errdefer <{s}`", .{ what, v.name, v.name });
        // One error: this line was meant to give it up.
        v.at_error = .given_up;
    } else if (kind == .@"defer" and loses and body.isKind(.drop)) {
        try notes.errAt(self, body, "`defer <{s}` would throw the error of `{s}` away on every way out, so a forgotten `>{s}!` would go unseen: write `<{s}`, or wait for it, before each way out, and for an error that leaves the function `errdefer <{s}`, straight after `{s}` is declared", .{ v.name, v.name, v.name, v.name, v.name, v.name });
        v.at_error = .given_up;
    } else try notes.errAt(self, body, "{s} body cannot {s} `{s}`; it runs when the scope exits", .{ if (kind == .@"errdefer") "an `errdefer`" else "a `defer`", what, v.name });
    if (moved != null) try self.rewind(snap);
    return m.id;
}

/// A var a `defer` body moved or dropped, or moved a field out of (`part`).
const Moved = struct { id: VarId, part: bool };

/// The first var in scope at `p` that the code walked since moved,
/// dropped, or moved a field out of at some point, whatever it
/// holds now: each change on the trail since `p` records the flow it
/// replaced, which is compared with the var's flow at `p`.
pub fn movedInDefer(self: *Checker, p: Point) ?Moved {
    const changes = self.trail.items[p.trail..];
    for (changes, 0..) |c, i| {
        if (c.id >= p.vars) continue;
        const first = for (changes[0..i]) |d| {
            if (d.id == c.id) break d.old;
        } else continue;
        if (first.status != .live) continue;
        if (c.old.status != .live) return .{ .id = c.id, .part = false };
        if (c.old.parts.len > first.parts.len) return .{ .id = c.id, .part = true };
    }
    return null;
}

/// Re-check the defers of scope `scope_idx` at an exit, with its
/// `errdefer`s when the exit `fails`. A `defer` runs after the value
/// the path leaves with is formed, and before it is used: the loans
/// that value carries (`result`) are in force while it runs, so it
/// may not touch what the value views. An `errdefer` runs only where
/// that value is an error, which views nothing.
pub fn runDefers(self: *Checker, scope_idx: usize, fails: bool, result: []const Loan) Error!void {
    // The body sees the names of its own scope, not those of scopes
    // opened after the defer.
    const saved = self.hidden;
    self.hidden = .{ .lo = scope_idx, .hi = self.scopes.items.len - 1 };
    defer self.hidden = saved;
    const outer = self.dropped_before;
    defer self.dropped_before = outer;
    var ended: std.ArrayList(state.Entry) = .empty;
    var i = self.scopes.items[scope_idx].defers.items.len;
    while (i > 0) {
        i -= 1;
        const d = self.scopes.items[scope_idx].defers.items[i];
        if (d.err_only and !fails) continue;
        // Refused where it is written for moving `id`: where `id` is gone by
        // now, that it is moved twice would be the same error again.
        if (d.moves) |id| if (self.flows.items[id].status != .live) continue;
        const dropped: state.DroppedBefore = .{ .from = d.vars, .to = @intCast(self.vars.items.len), .outer = outer };
        self.dropped_before = &dropped;
        try endYoungerTemps(self, d, &ended);
        const held = self.temps.items.len;
        if (!d.err_only) for (result) |l| if (!l.ext) try live.addTemp(self, l);
        _ = try checkDeferBody(self, d.body, d.r, null);
        self.temps.shrinkRetainingCapacity(@min(held, self.temps.items.len));
    }
    for (ended.items) |e| try self.setFlow(e.id, e.flow);
}

/// The statement temporaries made since `defer` `d` was reached, from var
/// `d.vars` on, are dropped before it runs (CORE §3), whatever statement
/// the exit leaves: their slots are declared after it. So they hold
/// nothing while it is checked. An older one, of a statement the `defer`
/// is in, is still held. What still views one of them may not be read by
/// the deferred code (`rules.checkDeferredReach`). Each is added to
/// `ended` as it was, for `checkDropOrder`, which asks what it views.
fn endYoungerTemps(self: *Checker, d: state.Deferred, ended: *std.ArrayList(state.Entry)) Error!void {
    for (self.vars.items[d.vars..], d.vars..) |v, i| {
        const id: VarId = @intCast(i);
        if (!v.temp_value or !self.flowLive(id)) continue;
        // The order of the vars says it is younger; so must the code that
        // declares its slot, which the `defer` is then no part of.
        if (self_check) if (lowered.slotScope(self, id)) |code| {
            const in = notes.span(self, code);
            const at = notes.startOf(self, d.body);
            if (at >= in.start and at < in.end) {
                const lc = diag.lineCol(self.source, v.decl);
                std.debug.panic("{s}:{d}:{d}: internal error: the temporary `{s}` is ended for deferred code that runs before it is dropped", .{ self.sema.name, lc.line, lc.col, v.name });
            }
        };
        try ended.append(self.arena(), .{ .id = id, .flow = self.flows.items[id] });
        try self.setFlow(id, .{ .status = .dropped, .at = v.decl });
    }
}

/// Run the defers of the scopes an early exit leaves (every scope at
/// index `scope_depth` or above, up to the enclosing function), and
/// check the order their vars are dropped in.
pub fn runDefersTo(self: *Checker, scope_depth: usize, fails: bool, result: []const Loan) Error!void {
    // An exit inside a deferred body leaves scopes of that body only.
    const first = @max(scope_depth, self.defer_scope);
    var si = self.scopes.items.len;
    while (si > first) {
        si -= 1;
        if (self.scopes.items[si].defers.items.len > 0) try runDefers(self, si, fails, result);
        if (self.scopes.items[si].kind != .block) break;
    }
    if (si < self.scopes.items.len) try checkDropOrder(self, self.scopes.items[si].start);
}

/// Leaving scopes drops vars `>= start`, youngest first. A value whose
/// drop runs a user `drop` body must not view, directly or through
/// what it views, a younger value dropped (or out of scope) before
/// it: the body could read it after. A value moved on some paths here is
/// dropped on the others (`Checker.mayDrop`). What a type parameter
/// stands for answers at each instance (`generic.dropReads`).
pub fn checkDropOrder(self: *Checker, start: u32) Error!void {
    const ctx = self.sema;
    const len: u32 = @intCast(self.vars.items.len);
    var reach: std.ArrayList(VarId) = .empty;
    for (start..len) |i| {
        const h = self.vars.items[i];
        if (!self.mayDrop(@intCast(i)) or h.payload_view or h.loop_view or h.ref != .none) continue;
        const ty = h.ty orelse continue;
        if (!try generic.dropReads(self, @intCast(i), ty, false)) continue;
        reach.clearRetainingCapacity();
        try reach.append(self.arena(), @intCast(i));
        var k: usize = 0;
        while (k < reach.items.len) : (k += 1) {
            for (self.flows.items[reach.items[k]].loans) |l| {
                if (l.ext or l.root < start or std.mem.findScalar(VarId, reach.items, l.root) != null) continue;
                try reach.append(self.arena(), l.root);
                const x = self.vars.items[l.root];
                if (l.root < i or !self.mayDrop(l.root)) continue;
                const glue = if (x.ty) |t| sema.typeHasDropGlue(ctx, t) else true;
                const same = !x.temp_value and scopeOf(self, l.root) == scopeOf(self, @intCast(i));
                // A local with nothing to drop keeps its storage to its
                // scope's end; a temporary's slot ends with its drop.
                if (!glue and same and !try generic.dropFrees(self, x.ty.?)) {
                    // Emit declares both in one Zig block, which
                    // `Emitter.checkOlderViews` holds it to.
                    if (h.sym) |older| if (x.sym) |younger| try self.interner.noteOlderView(older, younger);
                    continue;
                }
                if (x.temp_value and h.temp_value) {
                    try notes.reportTempOutlived(self, l, @intCast(i));
                    continue;
                }
                try notes.err(self, l.pos, "`{s}` is dropped before `{s}`, whose `drop` body could still read it through this view", .{ x.name, h.name });
                try notes.note(self, x.decl, "`{s}` is declared after `{s}`, so it is dropped first; declare it before `{s}`", .{ x.name, h.name, h.name });
            }
        }
    }
}

/// What `checkLostTasks` says of a generic body's value, up to the way out: a
/// method Rig calls by itself has another (`again.unwritten`).
const lost_what = " is dropped where its scope ends without being waited for, so its error would be lost";
/// The same where only some paths there still hold the value.
const lost_partly = " is dropped on some paths where its scope ends without being waited for, so its error would be lost there";
/// The same where a new value is written over it.
const lost_over = " is written over without being waited for, so its error would be lost";
/// The way out where the program writes the call, which ends each of these
/// errors: a walk at an instance knows them by it (`again.zig`).
pub const lost_call = "wait for it before the call, and pass what it gives";

/// A task or a set of tasks that can fail, which some path still holds where
/// its scope ends, would be dropped there without being waited for, and its
/// error lost (docs/design/concurrency.md, "Tasks"). So too at a `return`, a
/// `break`, a `continue`, or an `e?` that gives `none` (`checkLeft`). Where an
/// error passes on (`e!`) the drop is what cancels it: `checkPassedOn`.
pub fn checkLostTasks(self: *Checker, start: u32) Error!void {
    const ctx = self.sema;
    for (self.taskVarsFrom(start)) |id| {
        const h = &self.vars.items[id];
        const ty = h.ty.?;
        // A temporary is reported where it is made, and a parameter named `_`
        // where it is declared (`checkUnnamed`).
        if (!self.mayDrop(id) or h.temp_value or std.mem.eql(u8, h.name, "_")) continue;
        const partly = !self.flowLive(id);
        // What another place owns is not dropped here.
        if (!h.standsInPlace() and try again.mayFail(self, ty)) {
            if (partly) {
                try notes.err(self, h.decl, "`{s}`" ++ lost_partly ++ ": throw it away there, `<{s}`, or " ++ lost_call, .{ h.name, h.name });
                try notes.notePartly(self, id);
            } else try notes.err(self, h.decl, "`{s}`" ++ lost_what ++ ": " ++ lost_call, .{h.name});
            if (self.quiet == 0) if (self.asks) |a| try a.lost.put(self.gpa, h.decl, .{ .name = h.name, .where = if (partly) .some_paths else .end, .discard = partly or canDiscard(self, id, a.body) });
            continue;
        }
        if (!sema.losesError(ctx, ty)) continue;
        const set = sema.isTaskSet(ctx, ty);
        if (partly) {
            if (set) {
                try notes.err(self, h.decl, "the tasks of `{s}` can fail, and some path drops them where its scope ends without waiting for them, so their errors would be lost there: wait for them there too, `>{s}!`, or throw them away there, `<{s}`", .{ h.name, h.name, h.name });
            } else try notes.err(self, h.decl, "the task `{s}` can fail, and some path drops it where its scope ends without waiting for it, so its error would be lost there: wait for it there too, `>{s}!`, or throw it away there, `<{s}`", .{ h.name, h.name, h.name });
            try notes.notePartly(self, id);
        } else if (set) {
            try notes.err(self, h.decl, "the tasks of `{s}` can fail, and they are dropped where its scope ends without being waited for, so their errors would be lost: wait for them, `>{s}!`, or handle the error with `catch`", .{ h.name, h.name });
        } else try notes.err(self, h.decl, "the task `{s}` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>{s}!`, or handle its error with `catch`", .{ h.name, h.name });
    }
}

/// `checkLeft` for the `return` or `e?` (`way`) `node`, which leaves the
/// function or closure the walk is in.
pub fn checkGivenUp(self: *Checker, node: Sexp, way: []const u8) Error!void {
    try checkLeft(self, self.scopes.items[bodyScope(self)].start, node, way);
}

/// The scope of the function or closure the walk is in.
fn bodyScope(self: *const Checker) usize {
    var si = self.scopes.items.len - 1;
    while (si > 0 and self.scopes.items[si].kind == .block) si -= 1;
    return si;
}

/// The error `node`, an `e!`, passes on leaves the function or closure, and
/// drops each task or set of tasks that can fail and some path there still
/// holds, whose own error would be lost: `errdefer <u`, straight after `u` is
/// declared, says that it may (`Var.at_error`). One line mends every `!`, so
/// each var is told once, and all that one `!` drops in one error.
pub fn checkPassedOn(self: *Checker, node: Sexp) Error!void {
    if (!self.reachable) return;
    const ctx = self.sema;
    const scope = self.scopes.items[bodyScope(self)];
    const body = if (scope.kind == .closure) scope.node else self.fn_body;
    var held: std.ArrayList(VarId) = .empty;
    defer held.deinit(self.gpa);
    const sp = stmtSpan(self, node);
    // The `!` itself.
    const at: diag.Span = if (sp.end > sp.start) .{ .start = sp.end - 1, .end = sp.end } else sp;
    for (self.taskVarsFrom(scope.start)) |id| {
        const v = self.vars.items[id];
        if (v.at_error != .asked or !self.mayDrop(id) or v.temp_value or v.standsInPlace() or std.mem.eql(u8, v.name, "_")) continue;
        if (try again.mayFail(self, v.ty.?)) {
            const place = try linePlace(self, v, body, node);
            const some = if (self.flowLive(id)) "" else ", which some path there still holds,";
            try notes.errSpan(self, at, "an error passed on by this `!` drops `{s}`{s} without waiting for it, so its own error would be lost: {s}, or " ++ lost_call, .{ v.name, some, place });
            if (self.quiet == 0) {
                self.vars.items[id].at_error = .told;
                if (self.asks) |a| {
                    const gop = try a.lost.getOrPut(self.gpa, at.start);
                    if (!gop.found_existing) gop.value_ptr.* = .{ .name = v.name, .where = .passed_on, .discard = true };
                }
            }
        } else if (sema.losesError(ctx, v.ty.?)) try held.append(self.gpa, id);
    }
    if (held.items.len == 0) return;
    if (held.items.len == 1) {
        const v = self.vars.items[held.items[0]];
        const place = try linePlace(self, v, body, node);
        const partly = !self.flowLive(held.items[0]);
        if (sema.isTaskSet(ctx, v.ty.?)) {
            try notes.errSpan(self, at, "the tasks of `{s}` can fail, and an error passed on by this `!` drops them{s}, so their own errors would be lost: {s}", .{ v.name, if (partly) " where some path still holds them" else "", place });
        } else try notes.errSpan(self, at, "the task `{s}` can fail, and an error passed on by this `!` drops it{s}, so its own error would be lost: {s}", .{ v.name, if (partly) " where some path still holds it" else "", place });
        if (partly) try notes.notePartly(self, held.items[0]);
    } else {
        var names: std.ArrayList(u8) = .empty;
        for (held.items, 0..) |id, i| {
            const sep = if (i == 0) "" else if (i + 1 == held.items.len) " and " else ", ";
            try names.print(self.arena(), "{s}`{s}`", .{ sep, self.vars.items[id].name });
        }
        try notes.errSpan(self, at, "{s} can fail, and an error passed on by this `!` drops them, so their own errors would be lost: write an `errdefer` for each, straight after it is declared", .{names.items});
        for (held.items) |id| {
            const v = self.vars.items[id];
            try notes.note(self, v.decl, "`{s}`: {s}", .{ v.name, try linePlace(self, v, body, node) });
        }
    }
    if (self.quiet == 0) for (held.items) |id| {
        self.vars.items[id].at_error = .told;
    };
}

/// Where the line `errdefer <v` goes, for an error at `node`, in `body`, that
/// drops `v`; or, where no line can stand between the two, what makes room.
fn linePlace(self: *Checker, v: state.Var, body: Sexp, node: Sexp) Error![]const u8 {
    const a = self.arena();
    const line = self.sema.lineOf(v.decl);
    const sym = if (v.sym) |s| self.sema.symbols.items[s] else return a.print("write `errdefer <{s}` straight after `{s}` is declared, line {d}", .{ v.name, v.name, line });
    const headed = sym.kind != .local or sym.flags.pattern_bound or sym.flags.as_bound;
    if (!headed) return a.print("write `errdefer <{s}` on the line after `{s}` is declared, line {d}", .{ v.name, v.name, line });
    var block = body;
    if (sym.kind == .local) {
        const head = headOf(self, body, v.decl) orelse return a.print("write `errdefer <{s}` as the first line of the block that `{s}`, on line {d}, heads", .{ v.name, v.name, line });
        if (!holds(head, node)) return a.print("the `!` stands before the block that `{s}` heads, where `errdefer <{s}` could be written: bind what may fail to a name before that, or ask for it inside the block, after the line", .{ v.name, v.name });
        block = head;
    }
    // On one line with its header, or no block at all.
    const starts = if (block.isKind(.block) and ir.Block.stmts(block).len > 0) notes.startOf(self, ir.Block.stmts(block)[0]) else v.decl;
    if (self.sema.lineOf(starts) == line) return a.print("write what `{s}`, on line {d}, heads as a block, and `errdefer <{s}` first in it", .{ v.name, line, v.name });
    if (sym.kind != .local) return a.print("write `errdefer <{s}` as the first line of the {s}", .{ v.name, if (self.scopes.items[bodyScope(self)].kind == .closure) "closure" else "function" });
    return a.print("write `errdefer <{s}` as the first line of the block that `{s}`, on line {d}, heads", .{ v.name, v.name, line });
}

/// What the name declared at `decl` heads, in `node`: the body of the `if`,
/// loop, arm, or `catch` whose header binds it.
fn headOf(self: *const Checker, node: Sexp, decl: u32) ?Sexp {
    const kind = node.kind() orelse return null;
    const sp = notes.extent(self, node);
    if (decl < sp.lo or decl > sp.hi) return null;
    for (rig.children(node)) |c| if (headOf(self, c, decl)) |b| return b;
    return switch (kind) {
        .@"if" => ir.If.then(node),
        .@"while" => ir.While.body(node),
        .@"for" => ir.For.body(node),
        .arm => ir.Arm.body(node),
        .@"catch" => ir.Catch.handler(node),
        else => null,
    };
}

/// The `return`, `break`, `continue`, or `e?` (`way`) `node` leaves the scopes of the
/// vars `>= start`, and drops each task or set of tasks that can fail and some
/// path there still holds, as its scope's end does (`checkLostTasks`).
fn checkLeft(self: *Checker, start: u32, node: Sexp, way: []const u8) Error!void {
    if (!self.reachable) return;
    const ctx = self.sema;
    for (self.taskVarsFrom(start)) |id| {
        const v = &self.vars.items[id];
        const ty = v.ty.?;
        if (!self.mayDrop(id) or v.temp_value or v.standsInPlace() or std.mem.eql(u8, v.name, "_")) continue;
        // An error that leaves the function gives it up.
        if (v.at_error == .given_up and self.sema.exitFails(node) == .yes) continue;
        const may_fail = try again.mayFail(self, ty);
        if (!may_fail and !sema.losesError(ctx, ty)) continue;
        const partly = !self.flowLive(id);
        const at = stmtSpan(self, node);
        if (may_fail) {
            const held = if (partly) ", which some path there still holds," else "";
            try notes.errSpan(self, at, "a `{s}` drops `{s}`{s} without waiting for it, so its error would be lost: throw it away before the `{s}`, `<{s}`, or " ++ lost_call, .{ way, v.name, held, way, v.name });
            if (self.quiet == 0) if (self.asks) |a| {
                const gop = try a.lost.getOrPut(self.gpa, at.start);
                if (!gop.found_existing) gop.value_ptr.* = .{ .name = v.name, .where = .earlier, .discard = true };
            };
        } else {
            const set = sema.isTaskSet(ctx, ty);
            if (partly) {
                if (set) {
                    try notes.errSpan(self, at, "the tasks of `{s}` can fail, and some path still holds them where this `{s}` drops them, so their errors would be lost there: before the `{s}`, wait for them there too, `>{s}!`, or throw them away there, `<{s}`", .{ v.name, way, way, v.name, v.name });
                } else try notes.errSpan(self, at, "the task `{s}` can fail, and some path still holds it where this `{s}` drops it, so its error would be lost there: before the `{s}`, wait for it there too, `>{s}!`, or throw it away there, `<{s}`", .{ v.name, way, way, v.name, v.name });
            } else if (set) {
                try notes.errSpan(self, at, "the tasks of `{s}` can fail, and this `{s}` drops them without waiting for them, so their errors would be lost: before the `{s}`, wait for them, `>{s}!`, or throw them away, `<{s}`", .{ v.name, way, way, v.name, v.name });
            } else try notes.errSpan(self, at, "the task `{s}` can fail, and this `{s}` drops it without waiting for it, so its error would be lost: before the `{s}`, wait for it, `>{s}!`, or throw it away, `<{s}`", .{ v.name, way, way, v.name, v.name });
        }
        if (partly) try notes.notePartly(self, id);
        if (v.at_error == .given_up) try notes.note(self, v.decl, "`errdefer <{s}` gives `{s}` up only where an error surely leaves the function, not at this `{s}`", .{ v.name, v.name, way });
    }
}

/// A later part `node` of a binding condition fails, which drops what the parts
/// before it bound, the vars from `start` to `end`: a task that can fail would
/// lose its error there (`if <o as t and n > 0`).
pub fn checkUnbound(self: *Checker, start: u32, end: u32, node: Sexp) Error!void {
    if (!self.reachable) return;
    for (self.taskVarsFrom(start)) |id| {
        if (id >= end) break;
        const v = &self.vars.items[id];
        const ty = v.ty.?;
        if (!self.mayDrop(id) or v.temp_value or v.standsInPlace()) continue;
        const may_fail = try again.mayFail(self, ty);
        if (!may_fail and !sema.losesError(self.sema, ty)) continue;
        const pos = notes.startOf(self, node);
        if (may_fail) {
            try notes.err(self, pos, "`{s}` is dropped where this condition fails, without being waited for, so its error would be lost: ask it inside, where `<{s}` throws it away, or " ++ lost_call, .{ v.name, v.name });
            if (self.quiet == 0) if (self.asks) |a| try a.lost.put(self.gpa, pos, .{ .name = v.name, .where = .earlier, .discard = false });
        } else try notes.err(self, pos, "the task `{s}` can fail, and it is dropped where this condition fails, without being waited for, so its error would be lost: ask it inside, where `{s}` can be waited for, `>{s}!`, or thrown away, `<{s}`", .{ v.name, v.name, v.name, v.name });
    }
}

/// Each of `parts`, a call's arguments, an array's elements, or a `return`'s
/// results, is made before the next: a task that can fail, made or moved
/// there, would be dropped, and its error lost, where a later one leaves by a
/// `return`, a `break`, a `continue`, an `e?`, or an `e!`.
pub fn checkMadeBefore(self: *Checker, parts: []const Sexp) Error!void {
    // Only a list leaves: the parts before the last one that is a list.
    var end = parts.len;
    while (end > 1 and lowering.argValue(parts[end - 1]) != .list) end -= 1;
    if (end < 2) return;
    for (parts[0 .. end - 1], 1..) |part, next| {
        const node = lowering.argValue(part);
        // A view is no task.
        if (node.isKind(.read) or node.isKind(.write)) continue;
        const ty = types.exprType(self, node) orelse continue;
        switch (self.sema.types.get(sema.taskResult(self.sema, ty) orelse ty)) {
            .type_var, .fallible => {},
            else => continue,
        }
        const way = for (parts[next..]) |p| {
            if (givesUp(self, p, p)) break leaves(self, lowering.argValue(p));
        } else continue;
        const moved = node.isKind(.move);
        const text = notes.spanText(self, if (moved) ir.Move.operand(node) else node);
        const made = if (moved) "moved" else "made";
        const pos = notes.startOf(self, way);
        const after = notes.spanText(self, way);
        if (try again.mayFail(self, ty)) {
            try notes.err(self, pos, "`{s}` is {s} before `{s}` leaves, which drops it without waiting for it, so its error would be lost: bind `{s}` to a name first, or " ++ lost_call, .{ text, made, after, after });
            if (self.quiet == 0) if (self.asks) |a| try a.lost.put(self.gpa, pos, .{ .name = text, .where = .earlier, .discard = false });
        } else if (sema.losesError(self.sema, ty)) try notes.err(self, pos, "the task `{s}` can fail, and it is {s} before `{s}` leaves, which drops it without waiting for it, so its error would be lost: bind `{s}` to a name first", .{ text, made, after, after });
    }
}

/// What to bind first of `node`, which may leave: `node`, or, of a task
/// `f(a, b!)&`, whose name would be moved into its place, its argument.
fn leaves(self: *const Checker, node: Sexp) Sexp {
    if (!node.isKind(.call) or ir.Call.task(node) == .nil) return node;
    for (ir.Call.args(node)) |arg| if (givesUp(self, arg, arg)) return leaves(self, lowering.argValue(arg));
    return node;
}

/// Whether `node`, in `part`, may leave `part` other than with a value.
fn givesUp(self: *const Checker, node: Sexp, part: Sexp) bool {
    switch (node.kind() orelse return false) {
        .lambda => return false,
        .@"return", .propagate, .propagate_none => return true,
        .@"break", .@"continue" => return if (self.sema.jumpDestOf(node)) |d| !holds(part, d.target) else true,
        else => {},
    }
    if (givenTypes(self, node)) return rig.isBracketList(node) and givesUp(self, ir.get(node, .object), part);
    for (rig.children(node)) |c| if (givesUp(self, c, part)) return true;
    return false;
}

/// Whether what `node` is given is read as the program compiles and never
/// runs, so that an `Int?` or an `Int!` there is a type and no way out: the
/// arguments of a bracket list sema made an instance of (`List[Int?]`,
/// `f[Int?]`), whose object does run, and those of a builtin such as
/// `$size(Int?)`. A list sema made none of is an index, whose parts run.
pub fn givenTypes(self: *const Checker, node: Sexp) bool {
    if (!node.isKind(.builtin)) return self.sema.instanceOf(node) != null;
    const name = std.meta.stringToEnum(typecheck.Checker.Builtin, types.text(self, ir.Builtin.name(node))) orelse return false;
    return name.compiles();
}

/// Whether `node` is `target` or holds it.
fn holds(node: Sexp, target: Sexp) bool {
    if (node != .list) return false;
    if (sameNode(node, target)) return true;
    for (rig.children(node)) |c| if (holds(c, target)) return true;
    return false;
}

/// How the value `checkUnnamed` asks about is dropped: with the temporaries of
/// its statement, by `_ = e`, by a `_` among the names several results get, by
/// the `_` of a loop, an `as`, or a parameter, or as a payload field a pattern
/// gives no name.
const Unnamed = enum { statement, discarded, result, bound, field };

/// The value of `node`, of type `ty`, which no name holds, is dropped as `how`
/// says: a task or a set of tasks that can fail would lose its error.
pub fn checkUnnamed(self: *Checker, node: Sexp, ty: sema.TypeId, comptime how: Unnamed) Error!void {
    const ctx = self.sema;
    if (!sema.mayBeTask(ctx, ty)) return;
    const may_fail = try again.mayFail(self, ty);
    if (!may_fail and !sema.losesError(ctx, ty)) return;
    const pos = notes.startOf(self, node);
    const text = notes.spanText(self, node);
    const task = switch (how) {
        .statement, .discarded => "the task `{s}` can fail",
        .result, .bound => "the task `{s}` takes can fail",
        .field => "a task `{s}` gives no name can fail",
    };
    const tasks = switch (how) {
        .statement, .discarded => "the tasks of `{s}` can fail",
        .result, .bound => "the tasks `{s}` takes can fail",
        .field => "the tasks of a set `{s}` gives no name can fail",
    };
    const name_task = if (how == .bound or how == .field) "name it, `t`," else "name it, `t = ...`,";
    const name_set = if (how == .bound or how == .field) "name the set, `ts`," else "name the set, `ts = ...`,";
    const drop = switch (how) {
        .statement => "dropped where its statement ends",
        .discarded => "dropped by `_ =`",
        .result, .bound, .field => "dropped at once",
    };
    if (may_fail) {
        try notes.err(self, pos, (if (how == .field) "what `{s}` gives no name is " else "`{s}` is ") ++ drop ++ " without being waited for, so its error would be lost: name it and throw it away, `<t`, or " ++ lost_call, .{text});
        if (self.quiet == 0) if (self.asks) |a| try a.lost.put(self.gpa, pos, .{ .name = text, .where = .earlier, .discard = false });
        return;
    }
    if (sema.isTaskSet(ctx, ty)) {
        try notes.err(self, pos, tasks ++ ", and the set is " ++ drop ++ " without being waited for, so their errors would be lost: " ++ name_set ++ " and wait for them, `>ts!`, or throw them away, `<ts`", .{text});
    } else try notes.err(self, pos, task ++ ", and it is " ++ drop ++ " without being waited for, so its error would be lost: " ++ name_task ++ " and wait for it, `>t!`, or throw it away, `<t`", .{text});
}

/// A new value written over var `id` at `pos` drops the old one: a task or a
/// set of tasks that can fail, which some path there still holds, would lose
/// its error as at its scope's end (`checkLostTasks`). Through a write view
/// (`viewed`) the place always holds one.
pub fn checkOverwritten(self: *Checker, id: VarId, pos: u32, viewed: bool) Error!void {
    const ctx = self.sema;
    const v = &self.vars.items[id];
    const ty = (if (viewed) types.pointee(self, v.ty) else v.ty) orelse return;
    if (!sema.mayBeTask(ctx, ty)) return;
    if (!self.mayDrop(id) or (!viewed and v.standsInPlace())) return;
    const partly = !self.flowLive(id);
    if (try again.mayFail(self, ty)) {
        if (viewed) {
            try notes.err(self, pos, "what `{s}` views" ++ lost_over ++ ": " ++ lost_call, .{v.name});
        } else try notes.err(self, pos, "`{s}`" ++ lost_over ++ ": throw it away first, `<{s}`, or " ++ lost_call, .{ v.name, v.name });
        if (self.quiet == 0) if (self.asks) |a| try a.lost.put(self.gpa, pos, .{ .name = v.name, .where = .earlier, .discard = !viewed });
    } else {
        if (!sema.losesError(ctx, ty)) return;
        const set = sema.isTaskSet(ctx, ty);
        if (viewed) {
            if (set) {
                try notes.err(self, pos, "the tasks of the set `{s}` views can fail, and this writes over them without waiting for them, so their errors would be lost: wait for them first where the set is held, since a view cannot", .{v.name});
            } else try notes.err(self, pos, "the task `{s}` views can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first where it is held, since a view cannot", .{v.name});
        } else if (partly) {
            if (set) {
                try notes.err(self, pos, "the tasks of `{s}` can fail, and some path still holds them where this writes over them, so their errors would be lost there: wait for them there too, `>{s}!`, or throw them away there, `<{s}`", .{ v.name, v.name, v.name });
            } else try notes.err(self, pos, "the task `{s}` can fail, and some path still holds it where this writes over it, so its error would be lost there: wait for it there too, `>{s}!`, or throw it away there, `<{s}`", .{ v.name, v.name, v.name });
        } else if (set) {
            try notes.err(self, pos, "the tasks of `{s}` can fail, and this writes over them without waiting for them, so their errors would be lost: wait for them first, `>{s}!`, or throw them away, `<{s}`", .{ v.name, v.name, v.name });
        } else try notes.err(self, pos, "the task `{s}` can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first, `>{s}!`, or throw it away, `<{s}`", .{ v.name, v.name, v.name });
    }
    if (partly) try notes.notePartly(self, id);
}

/// Whether `<x` is accepted for var `id`, which owns its value, as the last
/// statement of its scope, which ends here in the generic body `body`: it is
/// no closure's capture, nothing still in use views it, and no `defer` reads
/// it, or a name declared after it that may view it.
fn canDiscard(self: *Checker, id: VarId, body: Sexp) bool {
    return !self.vars.items[id].capture_resource and
        self.findLoan(id, state.whole_path, .any, null) == null and
        !deferReads(self, body, self.vars.items[id], false);
}

/// Whether a `defer` in `node` reads `x`, or a name declared after it whose
/// type may view it; `deferred`, whether `node` is in one.
fn deferReads(self: *const Checker, node: Sexp, x: state.Var, deferred: bool) bool {
    switch (node) {
        .src => {
            if (!deferred) return false;
            const sym = self.sema.symbolOf(node) orelse return false;
            if (x.sym == sym) return true;
            const s = self.sema.symbols.items[sym];
            return s.decl_pos > x.decl and types.mayCarryLoan(self, s.ty);
        },
        .list => for (node.items()) |c| {
            if (deferReads(self, c, x, deferred or node.isKind(.@"defer") or node.isKind(.@"errdefer"))) return true;
        },
        else => {},
    }
    return false;
}

/// The index of the innermost scope var `id` is declared in.
pub fn scopeOf(self: *const Checker, id: VarId) usize {
    var si = self.scopes.items.len;
    while (si > 0) {
        si -= 1;
        if (self.scopes.items[si].start <= id) return si;
    }
    return 0;
}

// -----------------------------------------------------------------------------
// Jumps
// -----------------------------------------------------------------------------

pub const Jump = enum { brk, cont };

/// `(break value-or-_ label?)` / `(continue label?)`: the state here
/// flows to where the jump goes, as the type checker resolved it
/// (`sema.JumpDest`): past the construct it names, to the loop's step,
/// or to the loop's head.
pub fn walkJump(self: *Checker, e: lowered.Expr, jump: Jump) Error!void {
    const node = e.node;
    const value = if (jump == .brk) ir.Break.value(node) else .nil;
    const dest = self.sema.jumpDestOf(node);
    var target = self.loop;
    if (dest) |d| while (target) |t| : (target = t.parent) {
        if (sameNode(t.node, d.target)) break;
    };
    // A `break` value leaves the loop like a returned value leaves the
    // function: it is consumed, and it may not view what the loop
    // declared.
    if (target) |t| self.value_reads = t.reads;
    // A name declared in the loop leaves its scope with the value:
    // `break x` moves it, as `return x` does, before the scopes the
    // jump leaves run their defers. Any other name stays in scope
    // after the jump, so one that owns is written `<x`.
    const moved = if (target) |t| try transfer.breakMovesName(self, value, t.point.vars) else null;
    const v: Value = if (value == .nil) .{} else if (moved) |id|
        (if (self.vars.items[id].payload_view and !transfer.payloadHoldsView(self, self.vars.items[id])) try transfer.movePayload(self, id, value.src.pos, "move") else try transfer.moveVar(self, id, value.src.pos, .move))
    else blk: {
        const value_e = lowered.stepValue(self, lowered.stepsIn(self, e), value);
        if (self_check) transfer.expectRole(self, value_e, .{ .sink = .brk });
        break :blk try transfer.walkConsumedE(self, value_e, .brk);
    };
    self.value_reads = false;
    live.atJump(self, lowered.stepsIn(self, e));
    const t = target orelse {
        // The type checker resolves every jump of a module it accepts.
        try notes.errSpan(self, stmtSpan(self, node), "internal error: this `{s}` goes to no construct the checker is walking", .{if (jump == .brk) "break" else "continue"});
        self.reachable = false;
        return;
    };
    const left_with = try rules.escapeVarsFrom(self, v, t.point.vars);
    t.value = try self.valueUnion(t.value, left_with);
    // A `continue` to a step that runs in the condition's bindings'
    // scope goes to that point; any other goes back to the loop's
    // head, through a step that is the loop's continue expression.
    const to_step = if (dest.?.to == .step) t.step_point else null;
    const depth = if (to_step != null) t.step_depth else t.scope_depth;
    if (depth < self.scopes.items.len) try checkLeft(self, self.scopes.items[depth].start, node, if (jump == .brk) "break" else "continue");
    const s = try exitTo(self, .{ .to = to_step orelse t.point, .exit = .{ .jump = depth }, .result = try self.withDerefs(left_with, v) });
    switch (dest.?.to) {
        .exit => try t.breaks.append(self.arena(), s),
        .step, .head => try (if (to_step != null) &t.step_conts else &t.conts).append(self.arena(), s),
    }
    self.reachable = false;
}

/// Whether the walk of block statements `stmts` stops before statement
/// `i`, which no path reaches; either way the statements it does not
/// walk are checked as `checkAfterJump` and `checkRestAfterJump` check them.
pub fn unreached(self: *Checker, stmts: lowered.Stmts, i: usize) Error!bool {
    if (i > 0) try checkAfterJump(self, stmts.node(i - 1), stmts.node(i), stmts.node(stmts.len() - 1));
    if (self.reachable) return false;
    try checkRestAfterJump(self, stmts, i);
    return true;
}

/// Code right after `return`, `break`, `continue`, or `panic` in the
/// same block never runs; Zig rejects it, and so does Rig: `stmt`,
/// after `prev`, in a block whose last statement is `last`. So does code
/// after a call that never returns.
fn checkAfterJump(self: *Checker, prev: Sexp, stmt: Sexp, last: Sexp) Error!void {
    if (!self.sema.leaves(prev)) return;
    if (!prev.isKind(.call)) return notes.errSpan(self, stmtSpan(self, stmt), "unreachable code: this statement follows a `{s}`", .{@tagName(prev.kind().?)});
    const n = self.diagnostics.items.len;
    try notes.errSpan(self, stmtSpan(self, stmt), "unreachable code: this statement follows `{s}`, which never returns", .{notes.spanText(self, prev)});
    if (self.diagnostics.items.len == n) return;
    // The fix deletes the rest of the block, which never ran, and keeps a
    // comment on the call's own line.
    const a = self.arena_state.allocator();
    const end = notes.span(self, prev).end;
    const line = std.mem.findScalarPos(u8, self.source, end, '\n') orelse end;
    const from: u32 = if (line < notes.span(self, stmt).start) @intCast(line) else end;
    const edits = try a.dupe(diag.Edit, &.{.{ .start = from, .end = notes.span(self, last).end, .text = "" }});
    const fix = try a.create(diag.Fix);
    fix.* = .{ .rule = comptime fixits.byId("never.after").id, .kind = .exact, .edits = edits };
    self.diagnostics.items[n].fix = fix;
}

/// The end of the body of `name`, declared `-> Never`, is reached: an
/// error at its last statement.
pub fn neverEnded(self: *Checker, name: Sexp, body: Sexp) Error!void {
    const stmts = if (body.isKind(.block)) ir.Block.stmts(body) else &.{};
    const last = if (stmts.len > 0) stmts[stmts.len - 1] else name;
    try notes.errSpan(self, stmtSpan(self, last), returns_here, .{types.text(self, name)});
}

/// Statements from `i` on, which are not walked: the one before `i`
/// never finishes (a `loop` no `break` leaves, or a jump, reported
/// already). Emit still writes them, so a statement right after a
/// jump among them, or in a block inside one, is reported as
/// `checkAfterJump` reports it.
fn checkRestAfterJump(self: *Checker, stmts: lowered.Stmts, i: usize) Error!void {
    if (self_check) for (i..stmts.len()) |j| try transfer.noteUnwalked(self, stmts.node(j));
    if (i > 0 and self.sema.leaves(stmts.node(i - 1))) return;
    for (i..stmts.len()) |j| {
        if (j > i) try checkAfterJump(self, stmts.node(j - 1), stmts.node(j), stmts.node(stmts.len() - 1));
        try checkJumpsUnder(self, stmts.node(j));
    }
}

/// `checkAfterJump` for each block under `e`, which is not walked.
pub fn checkJumpsUnder(self: *Checker, e: Sexp) Error!void {
    if (e.isKind(.block)) {
        const stmts = ir.Block.stmts(e);
        for (stmts, 0..) |s, j| {
            if (j > 0) try checkAfterJump(self, stmts[j - 1], s, stmts[stmts.len - 1]);
            try checkJumpsUnder(self, s);
        }
        return;
    }
    for (rig.children(e)) |c| try checkJumpsUnder(self, c);
}

/// A statement's range: its span, or the last statement position
/// when it has none (a bare `break` checked without the parser's
/// spans).
pub fn stmtSpan(self: *const Checker, s: Sexp) diag.Span {
    const sp = notes.span(self, s);
    return if (sp.isEmpty()) .{ .start = self.anchor, .end = self.anchor } else sp;
}
