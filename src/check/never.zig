//! Typecheck's forms that never return (docs/SPEC.md, "Functions that
//! never return"): `panic`, and a direct call of a function declared
//! `-> Never` (`SemContext.never_fns`). Each stands only as a statement or
//! as a branch's value, where it fits any type, and ends its path.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const TypeId = sema.TypeId;
const Error = std.mem.Allocator.Error;
const Checker = @import("../typecheck.zig").Checker;
const CallCheck = @import("calls.zig");
const CompatCheck = @import("compat.zig");
const StdFormCheck = @import("stdforms.zig");

/// Where a `panic` or a call that never returns stands (`placeOf`).
pub const Place = enum {
    /// A statement, or a branch's value: allowed.
    statement,
    /// Where a value is needed.
    value,
    /// In a `defer` or `errdefer`.
    deferred,
};

/// `panic(a, b, ...)`: a message, written as `print` writes it, and
/// the end of the program, so it gives no value.
pub fn checkPanic(self: *Checker, e: Sexp) Error!TypeId {
    const args = ir.Panic.args(e);
    const at = try placeOf(self, e);
    switch (at) {
        .statement => {},
        .value => try self.errAt(e, "`panic` ends the program and gives no value, so it stands as a statement or as a branch's value", .{}),
        .deferred => try deferred(self, e, "panic"),
    }
    if (args.len == 0) try self.errAt(e, "`panic` needs a message: say what went wrong", .{});
    try StdFormCheck.checkFormatArgs(self, args, "`panic`", "print");
    // A misplaced `panic` is poison, so what uses it reports nothing more.
    return if (at == .statement) self.t().noreturn_id else self.t().invalid_id;
}

/// What call `e`, whose type is `Void`, gives: nothing, or, when it
/// calls a function declared `-> Never` directly, the end of its path.
pub fn checkCall(self: *Checker, e: Sexp, void_ty: TypeId) Error!TypeId {
    if (!callsNever(self, e)) return void_ty;
    const at = try placeOf(self, e);
    const name = CallCheck.sourceText(self, ir.Call.callee(e));
    switch (at) {
        .statement => {
            try self.ctx.record(.never_calls, e, {});
            return self.t().noreturn_id;
        },
        .value => try self.errAt(e, "`{s}` never returns, so it gives no value here; write `{s}` as a statement, or as a branch's value", .{ name, CallCheck.sourceText(self, e) }),
        .deferred => try deferred(self, e, name),
    }
    return self.t().invalid_id;
}

fn deferred(self: *Checker, e: Sexp, name: []const u8) Error!void {
    try self.errAt(e, "`{s}` cannot stand in deferred code, which runs as its scope ends; check before the scope ends instead", .{name});
}

/// Whether call `e` runs, in this task, the body of a function declared
/// `-> Never`. A task of one, an actor's call, and a call through an API
/// may all return to their caller, and so may a call of a function
/// value, whose type promises nothing.
pub fn callsNever(self: *Checker, e: Sexp) bool {
    if (!e.isKind(.call)) return false;
    const ctx = self.ctx;
    if (ir.Call.task(e) != .nil or ctx.isActorCall(e)) return false;
    if (ctx.dispatchOf(e)) |d| if (d.viaApi()) return false;
    // Before the call is checked (a `?` spread over a join's leaves),
    // no target is known yet, and its name says.
    if (ctx.callTargetOf(e)) |target| switch (target) {
        .function => |f| return (ctx.declaringContext(f) orelse return false).declaredNever(f.pos),
        // Std's Zig, which no body in Rig stands for.
        .none => {},
    };
    const callee = ctx.calleeOf(e);
    if (callee == .src) {
        if (ctx.never_fns.count() == 0) return false;
        const id = CallCheck.lookupQuiet(self, callee) orelse return false;
        return ctx.declaredNever(ctx.symbols.items[id].decl_pos);
    }
    if (!callee.isKind(.member) or ir.Member.object(callee) != .src) return false;
    const module = CallCheck.lookupQuiet(self, ir.Member.object(callee)) orelse return false;
    const f = CallCheck.foreignLookup(self, module, self.text(ir.Member.name(callee))) orelse return false;
    return f.ctx.declaredNever(f.sym.decl_pos);
}

/// Whether fallback `e`, which may not be typed yet, leaves: a jump, a
/// `panic`, or a call that never returns.
pub fn leaves(self: *Checker, e: Sexp) Error!bool {
    if (rig.leaves(e)) return true;
    return e.isKind(.call) and try CallCheck.argType(self, e) == self.t().noreturn_id;
}

/// `fun f(...) -> Never` returns at `at`, the end of its body or a
/// `return`.
pub const returns_here = "`{s}` is declared `-> Never`, but it returns here; end this path with `panic(...)`, `os.exit(...)`, or a `loop` with no `break`";

/// Where `e`, a `panic` or a call, stands in the body being checked
/// (`Checker.Body.root`), or in the module outside every body. A body is
/// walked when the first of them in it is checked, so one with none
/// costs nothing, and again only for one that stands where a value is
/// needed or that a rewrite made.
fn placeOf(self: *Checker, e: Sexp) Error!Place {
    const id = CompatCheck.nodeId(e);
    if (self.places.get(id)) |p| return p;
    const root = if (self.body.root != .nil) self.body.root else self.tree;
    try place(self, root, if (self.body.root != .nil) .statement else .value);
    return self.places.get(id) orelse .value;
}

/// Record where each `panic` and call under `e` stands, `e` standing at
/// `at`, by a positive list: a block's statement, the value of an `if` or
/// `match` branch, the right side of `??`, and the tail of a `catch`
/// handler stand as statements, and a body is a block. Everything else
/// needs a value, which is not recorded. Deferred code keeps `deferred`.
fn place(self: *Checker, e: Sexp, at: Place) Error!void {
    const kind = e.kind() orelse return;
    const stmt: Place = if (at == .deferred) .deferred else .statement;
    const value: Place = if (at == .deferred) .deferred else .value;
    switch (kind) {
        .panic, .call => {
            if (at != .value) try self.places.put(self.ctx.allocator, CompatCheck.nodeId(e), at);
            for (rig.children(e)) |a| try place(self, a, value);
        },
        .block => for (ir.Block.stmts(e)) |s| try place(self, s, stmt),
        .@"if" => {
            try place(self, ir.If.cond(e), value);
            try place(self, ir.If.then(e), stmt);
            try place(self, ir.If.@"else"(e), stmt);
        },
        .match => {
            try place(self, ir.Match.subject(e), value);
            for (ir.Match.arms(e)) |arm| {
                try place(self, ir.Arm.pattern(arm), value);
                try place(self, ir.Arm.guard(arm), value);
                try place(self, ir.Arm.body(arm), stmt);
            }
        },
        .@"??" => {
            try place(self, ir.@"??".left(e), value);
            try place(self, ir.@"??".right(e), stmt);
        },
        .@"catch" => {
            try place(self, ir.Catch.value(e), value);
            try place(self, ir.Catch.handler(e), stmt);
        },
        .labeled => try place(self, ir.Labeled.stmt(e), at),
        .@"defer", .@"errdefer" => try place(self, ir.get(e, .body), .deferred),
        .fun, .sub, .drop_decl, .@"test", .lambda => {
            const body = ir.get(e, .body);
            for (rig.children(e)) |c| try place(self, c, if (CompatCheck.sameNode(c, body)) .statement else .value);
        },
        else => for (rig.children(e)) |c| try place(self, c, value),
    }
}
