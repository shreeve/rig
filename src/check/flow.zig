//! Typecheck's control flow: conditions and their bindings, `if`,
//! `while`, `for` (a `for` over an iterator checked as the `while` it
//! means), loops as values, and jumps.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const lowering = @import("../lower.zig");
const resolve = @import("../resolve.zig");
const diag = @import("../diag.zig");
const hoist = @import("../hoist.zig");
const fixits = @import("../fixits.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const Tag = rig.Tag;
const TypeId = sema.TypeId;
const Error = std.mem.Allocator.Error;
const tc = @import("../typecheck.zig");
const Checker = tc.Checker;
const CompatCheck = @import("compat.zig");
const BuiltinCheck = @import("builtins.zig");
const CallCheck = @import("calls.zig");
const ExprCheck = @import("expr.zig");
const PatternCheck = @import("patterns.zig");
const StdFormCheck = @import("stdforms.zig");
const StmtCheck = @import("stmt.zig");
const ViewCheck = @import("views.zig");
const Projection = @import("projection.zig");

/// `e`'s type, checked only to learn it (`beginQuiet`).
pub fn synthQuiet(self: *Checker, e: Sexp) Error!TypeId {
    const m = beginQuiet(self);
    const ty = try PatternCheck.synthExpr(self, e);
    _ = try endQuiet(self, m);
    return ty;
}

/// Start a quiet check, one run only to learn something: what it
/// records and reports is taken back at `endQuiet`
/// (`SemContext.rollback`), so the check that keeps them decides every
/// fact.
pub fn beginQuiet(self: *Checker) sema.Mark {
    self.ctx.quiet += 1;
    return self.ctx.mark();
}

/// End the quiet check started at `m`: how many diagnostics it made,
/// all taken back with its facts.
pub fn endQuiet(self: *Checker, m: sema.Mark) Error!usize {
    self.ctx.quiet -= 1;
    const made = self.ctx.diagnostics.items.len - m.diagnostics;
    try self.ctx.rollback(m);
    return made;
}

/// Whether `if` node `node` is the last line of the function body being
/// checked, or an `else if` of it, so its value is the function's.
fn endsFunction(self: *Checker, node: Sexp) bool {
    var at = self.expect.fn_tail;
    while (at != .nil and at.isKind(.@"if")) : (at = ir.If.@"else"(at)) {
        if (CompatCheck.sameNode(at, node)) return true;
    }
    return false;
}

/// Whether every branch of the `if` chain that ends the function body
/// being checked ends with `return`, so a value after the `if` would
/// be the function's when no branch is taken.
fn branchesReturn(self: *Checker) bool {
    var at = self.expect.fn_tail;
    while (at != .nil and at.isKind(.@"if")) : (at = ir.If.@"else"(at)) {
        const then = ir.If.then(at);
        const last = if (then.isKind(.block)) blk: {
            const stmts = ir.Block.stmts(then);
            if (stmts.len == 0) return false;
            break :blk stmts[stmts.len - 1];
        } else then;
        if (!last.isKind(.@"return")) return false;
    }
    return true;
}

/// Returns the if's type in value position.
pub fn checkIfValue(self: *Checker, node: Sexp, expected: ?TypeId, position: Checker.Position) Error!TypeId {
    // Leaves that meet only as a read view are each viewed.
    if (position == .value and expected == null and ir.If.@"else"(node) != .nil) return Projection.checkJoin(self, node, checkIfValueIn, .{ self, node, expected, position });
    // Every other `if` is checked here, as before the join's wrapper.
    return @call(.always_inline, checkIfValueIn, .{ self, node, expected, position });
}

fn checkIfValueIn(self: *Checker, node: Sexp, expected: ?TypeId, position: Checker.Position) Error!TypeId {
    const cond = ir.If.cond(node);
    const then_node = ir.If.then(node);
    const else_node = ir.If.@"else"(node);

    const prev = self.scope;
    // A ternary or a postfix guard has no block to hold what its
    // condition makes.
    const saved_hold = self.expect.no_hold;
    self.expect.no_hold = saved_hold or position == .value;
    const saved_cond = self.expect.ternary_cond;
    if (position == .value) self.expect.ternary_cond = cond;
    // An `if`, an `else if`, or a statement's guard narrows what it runs
    // (`plainTest`); a ternary does not.
    const saved_plain = self.expect.plain_cond;
    defer self.expect.plain_cond = saved_plain;
    self.expect.plain_cond = if (isBlockIf(self, node) or (position == .statement and else_node == .nil)) try BuiltinCheck.plainCondOf(self, cond, &.{then_node}) else null;
    // A ternary's names reach the value before `if`, as a block's
    // reach the block; a postfix guard, which has no `else`, binds
    // none.
    if (position == .statement and else_node == .nil and !isBlockIf(self, node) and rig.bindsInCondition(cond)) {
        try self.errAt(cond, "a postfix guard's condition binds no names; write an `if` block", .{});
    }
    // Only a block `if` of a lone `c as x` is one (`expect.as_if`); any
    // other leaves it as it was, which `cutAsSplit` matches against its
    // own call.
    const as_if = cond.isKind(.as) and position == .statement and isBlockIf(self, node);
    const saved_as_if = self.expect.as_if;
    if (as_if) self.expect.as_if = node;
    try checkCondition(self, cond);
    if (as_if) self.expect.as_if = saved_as_if;
    self.expect.plain_cond = saved_plain;
    self.expect.ternary_cond = saved_cond;
    self.expect.no_hold = saved_hold;
    const then_ty = try branch(self, then_node, expected, position);
    self.scope = prev;

    if (position == .statement) {
        if (else_node != .nil) _ = try elseBranch(self, cond, else_node, expected, position);
        return self.t().void_id;
    }
    if (else_node == .nil) {
        if (endsFunction(self, node)) {
            try self.errAt(node, "this `if` ends a function that returns `{s}`, and gives no value when no branch is taken: add an `else` branch{s}", .{ try self.tyName(self.expect.fn_ret), if (branchesReturn(self)) ", or a value after the `if`" else "" });
        } else try self.errAt(then_node, "`if` used as a value requires an `else` branch", .{});
        return self.t().invalid_id;
    }
    const else_ty = try elseBranch(self, cond, else_node, expected, position);
    if (expected) |e| return e;
    const u = (try BuiltinCheck.unify(self, then_ty, else_ty, self.startOf(else_node))) orelse return self.t().invalid_id;
    // All-literal branches take their type from the context later.
    if (u == self.t().int_literal_id or u == self.t().float_literal_id) return u;
    try adaptLiteral(self, then_node, then_ty, u);
    try adaptLiteral(self, else_node, else_ty, u);
    return u;
}

/// A branch or element whose value is a literal (`int_literal`) takes
/// the type the others settled on, and must fit it.
pub fn adaptLiteral(self: *Checker, node: Sexp, ty: TypeId, target: TypeId) Error!void {
    var value = node;
    while (value.isKind(.block) and ir.Block.stmts(value).len > 0) {
        const stmts = ir.Block.stmts(value);
        value = stmts[stmts.len - 1];
    }
    // All-literal branches still yield an `Int` (or `Float`).
    try ViewCheck.recordAdapted(self, value, ty, ExprCheck.canonical(self, target));
}

/// The `else` of an `if` whose condition is `cond`.
pub fn elseBranch(self: *Checker, cond: Sexp, node: Sexp, expected: ?TypeId, position: Checker.Position) Error!TypeId {
    const binds = rig.bindsInCondition(cond);
    if (binds) try self.else_conds.append(self.ctx.allocator, cond);
    defer if (binds) {
        _ = self.else_conds.pop();
    };
    return branch(self, node, expected, position);
}

/// Whether the binding condition `cond` binds `name`.
pub fn conditionBinds(self: *Checker, cond: Sexp, name: []const u8) Error!bool {
    for (try guardParts(self, cond)) |p| {
        const names: []const Sexp = switch (p.kind() orelse continue) {
            .as => (&ir.As.name(p))[0..1],
            .as_results => ir.AsResults.names(p).items(),
            .as_match => self.ctx.armPayloadBindings(ir.Arm.pattern(rig.asMatchArm(p))),
            else => continue,
        };
        for (names) |n| {
            const leaf = if (n.isKind(.set)) ir.Set.target(n) else n;
            if (leaf == .src and std.mem.eql(u8, self.text(leaf), name)) return true;
        }
    }
    return false;
}

pub fn branch(self: *Checker, node: Sexp, expected: ?TypeId, position: Checker.Position) Error!TypeId {
    if (position == .statement) {
        try StmtCheck.checkStmt(self, node);
        return self.t().void_id;
    }
    if (expected) |e| {
        try ViewCheck.checkExpr(self, node, e);
        return e;
    }
    return PatternCheck.synthExpr(self, node);
}

/// A Bool condition, or one that binds (`rig.bindsInCondition`): its
/// parts in order, each `(as expr name)` entering the scope that
/// binds `name`; the caller restores the scope.
pub fn checkCondition(self: *Checker, cond: Sexp) Error!void {
    const saved_hold = self.expect.no_hold;
    defer self.expect.no_hold = saved_hold;
    if (rig.isConditionJoin(cond)) self.expect.no_hold = true;
    const Parts = struct {
        c: *Checker,
        pub fn part(v: @This(), p: Sexp) Error!void {
            if (p.isKind(.as)) return checkOptionalBinding(v.c, p);
            if (p.isKind(.as_results)) return checkResultsBinding(v.c, p);
            if (p.isKind(.as_match)) return checkAsMatch(v.c, p);
            return ViewCheck.checkExpr(v.c, p, v.c.t().bool_id);
        }
        pub fn join(v: @This(), j: Sexp) Error!void {
            return v.c.ctx.recordType(j, v.c.t().bool_id);
        }
    };
    try rig.eachGuardPart(cond, Parts{ .c = self });
}

/// The guard parts of a condition (`rig.eachGuardPart`), in order.
pub fn guardParts(self: *Checker, cond: Sexp) Error![]const Sexp {
    const Parts = struct {
        list: std.ArrayList(Sexp) = .empty,
        a: std.mem.Allocator,
        pub fn part(v: *@This(), p: Sexp) Error!void {
            try v.list.append(v.a, p);
        }
    };
    var parts: Parts = .{ .a = self.ctx.arena.allocator() };
    try rig.eachGuardPart(cond, &parts);
    return parts.list.items;
}

/// The step of `while cond: step` cannot use a binding of `cond` that
/// moves, which the body owns and which ends before the step runs,
/// or a view the condition binds, which lives only in the body.
pub fn checkStepUses(self: *Checker, cond: Sexp, step: Sexp) Error!void {
    for (try guardParts(self, cond)) |p| {
        // The results `as` binds live only in the body.
        if (p.isKind(.as_results)) for (ir.AsResults.names(p).items()) |n| {
            if (!n.isKind(.set)) continue;
            const b = self.ctx.symbolOf(ir.Set.target(n)) orelse continue;
            const use = sema.findUse(self.ctx, step, b) orelse continue;
            try self.errAt(use, "the loop step cannot use `{s}`, a result the condition binds, which lives only in the body; use it at the end of the body instead", .{self.ctx.symbols.items[b].name});
        };
        // The fields a pattern binds live only in the body.
        if (p.isKind(.as_match)) {
            const pattern = ir.Arm.pattern(rig.asMatchArm(p));
            for (self.ctx.armPayloadBindings(pattern)) |n| {
                const b = self.ctx.symbolOf(n) orelse continue;
                const use = sema.findUse(self.ctx, step, b) orelse continue;
                try self.errAt(use, "the loop step cannot use `{s}`, a field the pattern binds, which lives only in the body; use it at the end of the body instead", .{self.ctx.symbols.items[b].name});
            }
            continue;
        }
        if (!p.isKind(.as)) continue;
        const b = self.ctx.symbolOf(ir.As.name(p)) orelse continue;
        const sym = self.ctx.symbols.items[b];
        const use = sema.findUse(self.ctx, step, b) orelse continue;
        if (sema.isReadOrWriteView(self.ctx, sym.ty)) {
            try self.errAt(use, "the loop step cannot use `{s}`: it is a view (`{s}`) that lives only in the body; use it at the end of the body instead", .{ sym.name, try self.tyName(sym.ty) });
        } else if (try ViewCheck.mustTake(self, sym.ty, self.startOf(use), "uses in a loop step a binding")) {
            try self.errAt(use, "the loop step cannot use `{s}`: the body owns this `{s}`, which ends with the body before the step runs", .{ sym.name, try self.tyName(sym.ty) });
        }
    }
}

/// Whether `node` is a block `if` (`if c` then a block), not a
/// ternary `a if c else b` or a postfix guard `stmt if c`, which
/// start with their value or statement.
pub fn isBlockIf(self: *Checker, node: Sexp) bool {
    // Without the Parser wrapper's spans, every `if` is taken for a
    // block.
    if (self.ctx.parser == null) return true;
    const at = self.ctx.span(node).start;
    const src = self.ctx.source;
    if (!std.mem.startsWith(u8, src[at..], "if")) return false;
    return at + 2 >= src.len or !(std.ascii.isAlphanumeric(src[at + 2]) or src[at + 2] == '_');
}

/// Whether the call on `recv`, returning `returns`, has a value that
/// is used: a task, whose value is always used, or a call anywhere
/// but a statement, alone or under `!`, `?`, or `catch`
/// (`isDiscardedCall`). Such a write call whose value is a `Bool`
/// is written `(!s).m(...)`, so its `!` never reads as negation
/// (`parenthesized`).
pub fn usesValue(self: *Checker, recv: Sexp, returns: TypeId) bool {
    if (self.expect.current_call) |c| if (ir.Call.task(c) != .nil) {
        const callee = ir.Call.callee(c);
        if (callee.isKind(.member) and CompatCheck.sameNode(ir.Member.object(callee), recv)) return true;
    };
    const result = self.ctx.types.get(returns);
    const value = if (result == .fallible) result.fallible.ok else returns;
    return value != self.t().void_id and !isDiscardedCall(self, recv);
}

/// Whether `ty`, a call's result, is a `Bool`, or a `Bool` that may
/// fail: the value a condition, `not`, `catch`, or `!` takes as one.
pub fn isBoolResult(self: *Checker, ty: TypeId) bool {
    const value = switch (self.ctx.types.get(ty)) {
        .fallible => |f| f.ok,
        else => ty,
    };
    return value == self.t().bool_id;
}

/// Whether a write call on `recv`, returning `returns`, is written
/// `(!s).m(...)`: its value is used (`usesValue`) and is a `Bool`
/// (`isBoolResult`), so its `!` never reads as `not`. The `!` of a self
/// that is an argument, `P.hit(!p, 2)`, stands before no call.
pub fn parenthesized(self: *Checker, recv: Sexp, returns: TypeId) bool {
    if (self.expect.current_call) |c| if (StdFormCheck.isOwnCall(self, c)) return false;
    return isBoolResult(self, returns) and usesValue(self, recv, returns);
}

/// The whole write call a hint writes for `method` on `recv`, as
/// written but for its self: `!v.push(1)`, or `(!s).add(k)` where
/// its `Bool` value is used (`parenthesized`).
pub fn writeCallText(self: *Checker, recv: Sexp, method: []const u8, returns: TypeId) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    const bare = ViewCheck.selfPlace(recv);
    const place = try ViewCheck.plainText(self, bare);
    const viewed = if (ViewCheck.sigilReaches(bare)) try a.print("!{s}", .{place}) else try a.print("!({s})", .{place});
    return callWith(self, recv, if (parenthesized(self, recv, returns)) try a.print("({s})", .{viewed}) else viewed, method);
}

/// The call being checked (`current_call`), written with its
/// self `recv` (with any sigil before it) as `with`: `<c.take()`
/// for `c.take()`. Without that call, `with.method(...)`.
pub fn callWith(self: *Checker, recv: Sexp, with: []const u8, method: []const u8) Error![]const u8 {
    if (self.expect.current_call) |c| {
        const callee = ir.Call.callee(c);
        if (callee.isKind(.member) and CompatCheck.sameSite(ir.Member.object(callee), recv)) {
            // A self written in parentheses, `(mk() if c else
            // d).m()`: `with` takes their place.
            const call = self.ctx.span(c);
            const r = self.ctx.span(recv);
            const src = self.ctx.source;
            if (r.start > call.start and r.end + 1 < call.end and src[r.start - 1] == '(' and src[r.end] == ')' and src[r.end + 1] == '.') {
                return std.mem.concat(self.ctx.arena.allocator(), u8, &.{ src[call.start .. r.start - 1], with, src[r.end + 1 .. call.end] });
            }
            return ViewCheck.spliced(self, c, &.{recv}, &.{with});
        }
    }
    return self.ctx.arena.allocator().print("{s}.{s}(...)", .{ with, method });
}

/// Whether `recv` is the self of a call whose value is
/// discarded: the expression statement, or the value of `_ =`, or the
/// operand of a `!`, `?`, or `catch` that is, or is that operand in
/// turn.
pub fn isDiscardedCall(self: *const Checker, recv: Sexp) bool {
    var e = self.expect.discarded;
    while (true) switch (e.kind() orelse return false) {
        .propagate => e = ir.Propagate.value(e),
        .propagate_none => e = ir.PropagateNone.value(e),
        .@"catch" => e = ir.Catch.value(e),
        .call => {
            const callee = ir.Call.callee(e);
            return callee.isKind(.member) and CompatCheck.sameExpr(ir.Member.object(callee), recv);
        },
        else => return false,
    };
}

/// `if expr as name` / `while expr as name`: `expr` is an optional,
/// and `name` holds the value inside it. A resource moves into the
/// binding, which owns it; it cannot be copied out of a place. Over
/// a view of an optional (`?o`, `!o`, a `?T?` parameter), `name`
/// views the value inside the same way: a write view always, a
/// read view when the value owns a resource (plain data is copied).
pub fn checkOptionalBinding(self: *Checker, node: Sexp) Error!void {
    const expr = ir.As.value(node);
    const name = ir.As.name(node);
    // The header binds the value inside: it takes the optional.
    try ViewCheck.recordUse(self, expr, .take);
    // A part of a value made here is bound in that value, which the
    // `if` holds (`Header.held`).
    const saved_held = self.expect.held_base;
    defer self.expect.held_base = saved_held;
    if (!self.expect.no_hold) self.expect.held_base = if (sema.projection()) try Projection.madeBase(self, expr) else PatternCheck.madeBase(self, expr);
    const saved_as = self.expect.as_call;
    self.expect.as_call = CompatCheck.resultCall(expr) orelse .nil;
    const ty = try PatternCheck.synthExpr(self, expr);
    self.expect.as_call = saved_as;
    var inner = self.t().invalid_id;
    if (!self.isPoison(ty)) switch (self.ctx.types.get(sema.unwrapViews(self.ctx, ty))) {
        .optional => |i| inner = i,
        else => try self.errAt(expr, "`as` binds the value inside an optional; this expression has type `{s}`", .{try self.tyName(ty)}),
    };
    const through_view = sema.unwrapViews(self.ctx, ty) != ty;
    // A branch the header reads where it stands is viewed there.
    if (!self.isPoison(inner) and !try PatternCheck.headerViewsBranch(self, PatternCheck.headerSubject(expr))) inner = self.t().invalid_id;
    // How the binding reaches the value inside, from which its access
    // and type follow (`bindAsView`).
    var reach: sema.AsReach = .copied;
    if (through_view and !self.isPoison(inner) and !sema.isReadOrWriteView(self.ctx, inner)) {
        // `!o`, or a fresh write view (a call's result, `<w`).
        const writes = self.ctx.types.get(ty) == .write_view;
        if (try sema.makesWriteView(self.ctx, expr)) {
            reach = .written;
        } else if (!writes and sema.copies(self.ctx, inner) == .depends) {
            // A type parameter's value, which may own, is viewed where
            // it is in every instance, as an element `for` reads is.
            reach = .read;
        } else if (try ViewCheck.cannotCopy(self, inner, self.startOf(expr), "moves out of a view a value")) {
            if (writes) {
                // A held write view is passed on visibly, as `!o`; one a
                // temporary of the header holds ends with the header.
                if (sema.firstStmtTemp(self.ctx, expr)) |temp| {
                    try self.errAt(expr, "`as` over a write view in a header that makes a temporary, `{s}`, which ends with the header: bind it to a name first, then make a write view of the value inside with `!`", .{CallCheck.sourceText(self, temp)});
                } else try self.errAt(expr, "`as` over a write view passes it on: write `!{s}` to make a write view of the value inside", .{CallCheck.sourceText(self, expr)});
                try self.ctx.recordType(expr, self.t().invalid_id);
                inner = self.t().invalid_id;
            } else reach = .read;
        } else _ = try ViewCheck.reachThrough(self, expr, ty, sema.unwrapViews(self.ctx, ty));
    } else {
        _ = try ViewCheck.reachThrough(self, expr, ty, sema.unwrapViews(self.ctx, ty));
        // A view inside an optional is bound to write where the header
        // makes the write view (`!o`), and to read where it is reached
        // through a read view or a handle.
        if (through_view and !self.isPoison(inner) and sema.isReadOrWriteView(self.ctx, inner)) switch (self.ctx.types.get(ty)) {
            .read_view, .shared => reach = .read,
            .write_view => if (try sema.makesWriteView(self.ctx, expr)) {
                reach = .written;
            },
            else => {},
        };
    }
    // A place whose value is not plain data is bound where it stands,
    // as `if ?o as x` binds it; a part of a made value where the `if`
    // holds that value (docs/internals/INTERNALS.md, "Header subjects").
    var viewed = false;
    if (!through_view and !self.isPoison(inner) and sema.copies(self.ctx, inner) == .no) switch (ViewCheck.hands(self, expr).kind) {
        .place => {
            viewed = true;
            try self.ctx.recordHeader(node, .viewed, .nil);
            try self.ctx.record(.uses, expr, .view);
        },
        .part_of_made => if (self.expect.held_base != .nil) {
            if (try PatternCheck.holdsHeld(self, expr)) {
                viewed = true;
                try self.ctx.recordHeader(node, .held, self.expect.held_base);
            } else inner = self.t().invalid_id;
        } else {
            try self.errAt(expr, "`as` binds the value inside a place or takes one made here: bind this `{s}` to a name first", .{try self.tyName(ty)});
            inner = self.t().invalid_id;
        },
        .made, .view, .branches, .jump, .none => {},
    };
    // A part of plain data is read in the header, as any value is.
    if (!viewed and self.expect.held_base != .nil) try PatternCheck.releaseHeld(self);
    if (viewed) reach = .read;
    // The binding owns a value made here or taken with `<`.
    const owns = expr.isKind(.move) or (ViewCheck.hands(self, expr).kind == .made and !through_view);
    if (reach == .copied and owns) reach = .taken;
    const access = PatternCheck.asAccess(self, reach, inner);
    inner = try PatternCheck.viewOfAccess(self, access, inner);
    _ = self.enter(node);
    if (self.ctx.symbolOf(name)) |sym| {
        (try self.ctx.symbolMut(sym)).access = access;
        (try self.ctx.symbolMut(sym)).flags.access_decided = true;
        (try self.ctx.symbolMut(sym)).ty = inner;
        // A read binding of a place's value, which `if !o as x` writes.
        if (access == .read and viewed) try self.read_subjects.put(self.ctx.allocator, sym, .{ .place = expr, .kind = .as });
        // A `for` over an iterator is checked as the `while` it means.
        const loop = rig.isHiddenLeaf(name) or (expr.isKind(.call) and ir.Call.callee(expr).isKind(.member) and rig.isHiddenLeaf(ir.Member.name(ir.Call.callee(expr))));
        try self.header_names.put(self.ctx.allocator, sym, .{
            .subject = expr,
            .form = if (loop) .@"for" else .as,
            .marked = loop and ViewCheck.markedBefore(self, expr),
            .views = expr.isKind(.read) or ViewCheck.viewedSubject(self, expr),
            .last = name,
            .made = access != null,
        });
        try self.ctx.recordType(name, inner);
        if (!through_view and !viewed and ViewCheck.hands(self, expr).hasStorage()) try self.copied_from.put(self.ctx.allocator, sym, .{ .place = expr, .kind = .as });
    } else if (access == null and !self.isPoison(inner) and sema.mayBeTask(self.ctx, inner)) {
        // The `_` that takes the task, which the ownership checker asks
        // about (`exits.checkUnnamed`).
        try self.ctx.recordType(name, inner);
    }
}

/// `s matches .circle(r)` in a condition: the one-arm `match` it is
/// (`checkMatchIn`), whose names the rest of the condition and the
/// body see.
pub fn checkAsMatch(self: *Checker, part: Sexp) Error!void {
    _ = try PatternCheck.checkMatchIn(self, rig.asMatchOf(part), .statement, null, true);
}

/// `if f() as a, b` / `while f() as a, b`: `f()` gives several
/// results inside an optional, `(A, B)?`, and each name binds one of
/// them, taken, as a destructure's target does (`checkDestructure`);
/// `_` discards one that owns nothing.
pub fn checkResultsBinding(self: *Checker, node: Sexp) Error!void {
    const value = ir.AsResults.value(node);
    const names = ir.AsResults.names(node).items();
    var ok = try StmtCheck.checkResultTargets(self, names);
    try ViewCheck.recordUse(self, value, .take);
    const saved_ok = self.expect.results_ok;
    defer self.expect.results_ok = saved_ok;
    if (value.isKind(.call)) self.expect.results_ok = value;
    const ty = try PatternCheck.synthExpr(self, value);
    var parts: []const TypeId = &.{};
    if (ok and !self.isPoison(ty)) {
        const inner = switch (self.ctx.types.get(ty)) {
            .optional => |i| i,
            else => self.t().invalid_id,
        };
        switch (self.ctx.types.get(inner)) {
            .results => |r| parts = r,
            else => {
                try self.errAt(value, "`as` binds several names to the results inside an optional, `(A, B)?`, that a call gives; this expression has type `{s}`", .{try self.tyName(ty)});
                ok = false;
            },
        }
    }
    if (ok and parts.len > 0 and parts.len != names.len) {
        try self.errAt(value, "`{s}` gives {d} results, but {d} names are bound", .{ try StdFormCheck.calleeName(self, ir.Call.callee(value)), parts.len, names.len });
        ok = false;
    }
    // A header's temporaries end with it, before its body runs, and a
    // result `_` discarded there would be dropped after them: a result
    // that owns a value is bound to a name, which the body owns. A
    // poisoned value gives no parts, and nothing to check.
    if (ok and parts.len == names.len) for (names, parts) |n, part| {
        if (n.isKind(.set) or self.isPoison(part) or !mayOwn(self, part)) continue;
        const shown = try self.tyName(part);
        try self.errAt(n, "`as` binds a result that owns its value to a name, and this one is {s} `{s}`: name it, and where the body does not use it, discard it there with `_ = <name`", .{ CompatCheck.article(shown), shown });
        ok = false;
    };
    _ = self.enter(node);
    const saved_part = self.expect.part_ty;
    defer self.expect.part_ty = saved_part;
    for (names, 0..) |n, j| {
        if (!n.isKind(.set)) continue;
        self.expect.part_ty = if (ok and j < parts.len) parts[j] else self.t().invalid_id;
        if (ok) try StmtCheck.checkSet(self, n) else try StmtCheck.poisonTarget(self, n);
        if (self.ctx.symbolOf(ir.Set.target(n))) |sym| try self.header_names.put(self.ctx.allocator, sym, .{ .subject = value, .form = .as, .last = if (names[names.len - 1].isKind(.set)) ir.Set.target(names[names.len - 1]) else names[names.len - 1], .made = false });
    }
}

/// Whether a value of type `ty` may own what it must drop: it has drop
/// glue, or it names a type parameter that is not `Copy`, which some
/// instance may fill with one that does. A view owns nothing.
fn mayOwn(self: *Checker, ty: TypeId) bool {
    if (sema.typeHasDropGlue(self.ctx, ty)) return true;
    if (!sema.containsTypeVar(self.ctx, ty)) return false;
    if (sema.isReadOrWriteView(self.ctx, ty) or self.ctx.types.get(ty) == .slice) return false;
    return sema.copies(self.ctx, ty) != .yes;
}

/// The frame of the loop being entered, which takes the pending label
/// and value.
pub fn enterLoop(self: *Checker, frame: *Checker.LoopFrame, node: Sexp) Error!void {
    frame.* = .{ .label = self.expect.loop_label, .node = node, .value = self.expect.loop_value, .parent = self.body.loops };
    self.expect.loop_label = "";
    self.expect.loop_value = null;
    try enterFrame(self, frame);
}

/// Make `frame` the innermost around the code being checked, and
/// record the jumps that name its construct (`sema.eachJumpTo`).
pub fn enterFrame(self: *Checker, frame: *Checker.LoopFrame) Error!void {
    const Record = struct {
        c: *Checker,
        node: Sexp,
        pub fn jump(r: @This(), j: Sexp) Error!void {
            try r.c.jump_targets.put(r.c.ctx.allocator, CompatCheck.nodeId(j), r.node);
        }
    };
    try sema.eachJumpTo(self.ctx.source, frame.node, frame.label, Record{ .c = self, .node = frame.node });
    self.body.loops = frame;
}

pub fn checkWhile(self: *Checker, node: Sexp) Error!void {
    var frame: Checker.LoopFrame = undefined;
    try enterLoop(self, &frame, node);
    defer frame.cond_continues.deinit(self.ctx.allocator);
    const prev = self.scope;
    const cond = ir.While.cond(node);
    const step = ir.While.step(node);
    frame.has_step = step != .nil;
    frame.part = .cond;
    const saved_hold = self.expect.no_hold;
    self.expect.no_hold = true;
    const saved_plain = self.expect.plain_cond;
    self.expect.plain_cond = try BuiltinCheck.plainCondOf(self, cond, &.{ step, ir.While.body(node) });
    try checkCondition(self, cond);
    self.expect.plain_cond = saved_plain;
    self.expect.no_hold = saved_hold;
    frame.part = .step;
    const call_step = step.isKind(.call) or (step.isKind(.propagate) and ir.Propagate.value(step).isKind(.call));
    if (step != .nil and !step.isKind(.set) and !call_step) {
        try self.errAt(step, "a `while` step is an assignment or a call", .{});
    } else if (step != .nil) {
        try StmtCheck.checkStmt(self, step);
        // The step runs after the body, which would see a name it
        // declares before it has a value.
        if (step.isKind(.set) and ir.Set.target(step) == .src) if (self.ctx.symbolOf(ir.Set.target(step))) |id| {
            const target = ir.Set.target(step);
            if (self.ctx.symbols.items[id].decl_pos == target.src.pos) {
                try self.errAt(target, "a `while` step runs after the body, so it cannot declare `{s}`; declare it before the loop", .{self.text(target)});
            }
        };
        try checkStepUses(self, cond, step);
    }
    try settleConditionJumps(self, &frame);
    frame.part = .body;
    try StmtCheck.checkStmt(self, ir.While.body(node));
    self.scope = prev;
    self.body.loops = frame.parent;
}

/// `for i in 0..n.reverse()`, where the call is the bound's: reported,
/// with the range in parentheses as the fix, and true.
fn reversedBound(self: *Checker, range: Sexp) Error!bool {
    const to = ir.get(range, .right);
    if (!to.isKind(.call) or ir.Call.args(to).len != 0 or !ir.Call.callee(to).isKind(.member)) return false;
    const callee = ir.Call.callee(to);
    const name = ir.Member.name(callee);
    if (name != .src or !std.mem.eql(u8, self.text(name), "reverse")) return false;
    const bound = ir.Member.object(callee);
    const ty = CompatCheck.readValue(self.ctx, try synthQuiet(self, bound));
    if (self.isPoison(ty) or !sema.isInteger(self.ctx, ty)) return false;
    // The bound's type has a `reverse` of its own (`add Int: Rev`).
    if (!self.isPoison(try synthQuiet(self, to))) return false;
    const start = self.ctx.span(range).start;
    const end = self.ctx.span(bound).end;
    const row = comptime fixits.byId("chain.reverse_range");
    const text = diag.textBetween(self.ctx.source, start, end);
    try self.ctx.errAtEdits(name, row, &.{ .{ .start = start, .end = start, .text = "(" }, .{ .start = end, .end = end, .text = ")" } }, "a range is reversed in parentheses: write `({s}).reverse()`", .{text});
    return true;
}

/// `for xs`, a loop with no variable over anything but a range written
/// there (`for 0..8`, which repeats its body): reported, and true, with
/// `for _ in xs`, which means the same, as the fix; a source with an
/// error of its own is reported for that. The variable the parser put
/// there is the discard name at the `for` keyword
/// (`rig.Parser.bareFor`).
fn unnamedLoop(self: *Checker, node: Sexp) Error!bool {
    const binding = ir.For.@"var"(node);
    const source = ir.For.source(node);
    const mode = ir.For.mode(node).tag;
    if (source.isKind(.@"..") or binding != .src or !std.mem.eql(u8, self.text(binding), "_")) return false;
    const text = self.ctx.source;
    const start = self.ctx.span(node).start;
    if (self.startOf(binding) != start or !std.mem.startsWith(u8, text[start..], "for")) return false;
    const ty = try synthQuiet(self, source);
    if (self.isPoison(ty)) {
        const errors = self.ctx.diagnostics.items.len;
        const chains = self.chains.items.len;
        const saved = self.expect.chain_for;
        self.expect.chain_for = node;
        defer self.expect.chain_for = saved;
        _ = if (rig.isRangeIndex(source)) try ViewCheck.viewSlice(self, source, if (mode == .write) .write else .read) else try PatternCheck.synthExpr(self, source);
        // A chain found is not rewritten: its loop is an error.
        self.chains.shrinkRetainingCapacity(chains);
        if (self.ctx.diagnostics.items.len > errors or source == .src) return true;
    }
    // An iterator a name holds is advanced through a `!`.
    const advanced = !self.isPoison(ty) and (mode == .iter or mode == .read) and try iteratorShape(self, ty) == .iterator and ViewCheck.hands(self, source).kind == .place;
    // The source as written, with its sigil and its parentheses.
    var at = start + 3;
    while (at < text.len and (text[at] == ' ' or text[at] == '\t')) at += 1;
    var end = @max(at, self.ctx.span(source).end);
    var open = std.mem.count(u8, text[at..end], "(") -| std.mem.count(u8, text[at..end], ")");
    while (open > 0 and end < text.len and (text[end] == ')' or text[end] == ' ')) : (end += 1) {
        if (text[end] == ')') open -= 1;
    }
    const a = self.ctx.arena.allocator();
    const written = text[at..end];
    const shown = if (advanced) try a.print("!{s}", .{std.mem.trimStart(u8, written, "?")}) else if (std.mem.indexOfScalar(u8, written, '\n')) |line| try a.print("{s} ...", .{std.mem.trimEnd(u8, written[0..line], " \t\r")}) else written;
    // A name alone may be a loop whose variable was forgotten.
    const named = if (source == .src and self.ctx.symbolOf(source) != null) try a.print(", or `for {s} in {s}` to use each element", .{ if (std.mem.eql(u8, self.text(source), "x")) "e" else "x", shown }) else "";
    const edits = [1]diag.Edit{.{ .start = at, .end = at, .text = "_ in " }};
    try self.ctx.errAtEdits(source, comptime fixits.byId("loop.unnamed"), edits[0..@intFromBool(!advanced)], "a `for` names its variable: write `for _ in {s}`{s}; only a range written there, as in `for 0..8`, needs none", .{ shown, named });
    return true;
}

/// Whether the value the header holds (`expect.held_base`) is one made
/// there that does not copy, and no view a call returns.
fn holdsOwner(self: *Checker) bool {
    const ty = self.ctx.typeOf(self.expect.held_base) orelse return false;
    return !sema.isReadOrWriteView(self.ctx, ty) and sema.copies(self.ctx, ty) == .no;
}

pub fn checkFor(self: *Checker, node: Sexp) Error!void {
    var frame: Checker.LoopFrame = undefined;
    try enterLoop(self, &frame, node);
    frame.part = .source;
    var mode = ir.For.mode(node).tag;
    const binding = ir.For.@"var"(node);
    const index_binding = ir.For.index(node);
    const source = ir.For.source(node);

    if (index_binding != .nil and source.isKind(.@"..")) {
        try self.errAt(index_binding, "a range has no index binding; the element is already the position (`for i in a..b`)", .{});
    }

    var elem_ty = self.t().invalid_id;
    self.expect.loop_access = null;
    // The loop's mode once a bare source is classified.
    var eff = mode;
    // A held source was rejected (`holdsHeld`).
    var elem_poisoned = false;
    // A loop over an iterator, checked as the `while` it means.
    var rewrite: ?struct { how: rig.IterSource, mark: sema.Mark } = null;
    if (try unnamedLoop(self, node)) {
        // The body is checked as that of `for _ in`.
    } else if (source.isKind(.@"..")) {
        if (try reversedBound(self, source)) {
            elem_ty = self.t().invalid_id;
            elem_poisoned = true;
        } else elem_ty = try ExprCheck.checkIntDefaultOperands(self, source, if (rig.isInclusive(source)) "..=" else "..", .integer, null);
        try self.ctx.recordType(source, try self.ctx.intern(.{ .range = elem_ty }));
    } else {
        const peeled_source = if (source.isKind(.read)) ir.Read.operand(source) else source;
        // A part of a value made here is walked in that value, which
        // the loop holds (`Header.held`).
        const saved_held = self.expect.held_base;
        defer self.expect.held_base = saved_held;
        if (mode == .iter) {
            if (!sema.projection()) {
                self.expect.held_base = PatternCheck.madeBase(self, source);
            } else {
                const base = try Projection.madeBase(self, source);
                // Read as `for v in ?x`, the source is no part of a value
                // the loop holds.
                if (ir.For.mode(node).tag == .read) {
                    mode = .read;
                    eff = .read;
                } else self.expect.held_base = base;
            }
        }
        // `for x in ?xs[a..b]` walks a slice of `xs`.
        const saved_chain_for = self.expect.chain_for;
        self.expect.chain_for = node;
        defer self.expect.chain_for = saved_chain_for;
        // What checking the source records is taken back when the loop
        // is over an iterator (`elaborateFor`).
        const mark = self.ctx.mark();
        // A slice walked where it stands is walked as `?xs[a..b]` is.
        if (mode == .iter and rig.isRangeIndex(source)) {
            const sliced = try synthQuiet(self, ir.Index.object(source));
            if (!self.isPoison(sliced) and CallCheck.sliceViewsObject(self, sliced)) {
                mode = .read;
                eff = .read;
                @constCast(node.items())[ir.slot(.@"for", .mode)] = .{ .tag = .read };
            }
        }
        var source_ty = if ((mode == .read or mode == .write) and rig.isRangeIndex(source))
            try ViewCheck.viewSlice(self, source, if (mode == .read) .read else .write)
        else
            try PatternCheck.synthExpr(self, source);
        // A source the projection reads as a view is walked as `for v in
        // ?x` is: it made the loop's mode `read` (`Projection.place`).
        if (sema.projection() and mode == .iter and ir.For.mode(node).tag == .read) {
            mode = .read;
            eff = .read;
        }
        // A slice walked as `?xs[a..b]` is, of a place reached through a
        // read view, is one (`check/projection.zig`).
        if (mode == .read and rig.isRangeIndex(source)) try Projection.noteSource(self, source);
        // A Map or a Set is walked by the iterator its `items()` gives:
        // the loop is checked again over it (`tableLoop`).
        switch (try tableFor(self, node, source, mode, source_ty)) {
            .no => {},
            .rejected => source_ty = self.t().invalid_id,
            .rewrite => {
                const projected = sema.projection() and Projection.made(self, source);
                try self.ctx.rollbackRewritten(mark);
                const open = self.ctx.pauseTrail();
                try self.ctx.parser.?.tableLoop(node, (try CallCheck.hashTable(self, sema.unwrapViews(self.ctx, source_ty))) == .map);
                self.ctx.resumeTrail(open);
                if (projected) try Projection.noteTableLoop(self, node);
                leaveLoop(self, &frame);
                return checkFor(self, node);
            },
        }
        // Reported, the loop is checked no further.
        if (try itemsLoop(self, node, source)) source_ty = self.t().invalid_id;
        const iter = try iterLoop(self, node, source, mode, source_ty);
        if (iter == .counted) {
            // Checked again as the loop of the chain it was found to be.
            self.ctx.commit(mark);
            leaveLoop(self, &frame);
            return;
        }
        if (iter == .rewrite and self.ctx.diagnostics.items.len == mark.diagnostics) {
            rewrite = .{ .how = iter.rewrite, .mark = mark };
        } else self.ctx.commit(mark);
        if (iter != .not_iterator) {
            elem_ty = self.t().invalid_id;
        } else {
            // A value made here is walked as its type says: a write
            // view a call gives is walked for writing, as `!xs` walks
            // a place (`for x in (!b).items()`), and the loop's mode
            // says so for every pass after this one.
            if (mode == .iter and self.ctx.types.get(source_ty) == .write_view and ViewCheck.hands(self, source).kind == .made) {
                mode = .write;
                eff = .write;
                @constCast(node.items())[ir.slot(.@"for", .mode)] = .{ .tag = .write };
            }
            // `for x in <e` moves `e` as `<e` does.
            if (mode == .move and !self.isPoison(source_ty)) _ = try ViewCheck.rejectMadeParts(self, source, source);
            // A branch the loop walks where it stands is viewed there,
            // as its mode views it (`for x in ?S`, `for x in !S`) or
            // read.
            if (mode != .move and !self.isPoison(source_ty) and try mixedList(self, peeled_source, source_ty)) {
                try self.err(self.startOf(source), "a loop over a List of `{s}` walks a List that a name holds, or a field or element of one; bind the List to a name first", .{try self.tyName(sema.listElem(self.ctx, sema.unwrapViews(self.ctx, source_ty)).?)});
                source_ty = self.t().invalid_id;
                elem_poisoned = true;
            } else if (mode != .move and !self.isPoison(source_ty) and !try PatternCheck.headerViewsBranch(self, .{ .node = peeled_source, .sigil = switch (mode) {
                .read => .read,
                .write => .write,
                else => null,
            } })) {
                // Reported once: the loop has no source to walk.
                source_ty = self.t().invalid_id;
                elem_poisoned = true;
            }
            // How the loop has a bare source (docs/internals/INTERNALS.md, "Header
            // subjects"): a place is walked where it stands, as
            // `for x in ?p`; an array or a List made here whose elements
            // move is taken, as `for x in <e`; a part of a made value is
            // walked where the loop holds that value.
            const source_hands = ViewCheck.hands(self, source);
            if (mode == .iter and !self.isPoison(source_ty)) switch (source_hands.kind) {
                .place => {
                    eff = .read;
                    try self.ctx.recordHeader(node, .viewed, .nil);
                },
                // Plain data is read where nothing has a `drop` to run, and
                // walked where it is in a value that has one.
                .part_of_made => if (self.expect.held_base != .nil and (sema.copies(self.ctx, source_ty) == .no or (self.ctx.types.get(source_ty) == .array and holdsOwner(self)))) {
                    eff = .read;
                    if (try PatternCheck.holdsHeld(self, source)) {
                        try self.ctx.recordHeader(node, .held, self.expect.held_base);
                    } else elem_poisoned = true;
                },
                .made => if (self.ctx.types.get(source_ty) == .array and sema.copies(self.ctx, self.ctx.types.get(source_ty).array.elem) == .no) {
                    eff = .move;
                    try self.ctx.recordHeader(node, .taken, .nil);
                } else if (sema.listElem(self.ctx, source_ty)) |e| if (sema.moves(self.ctx, e) == .yes) {
                    eff = .move;
                },
                .view, .branches, .jump, .none => {},
            };
            // A part of plain data is read in the header, as any value is.
            if (self.expect.held_base != .nil and self.ctx.headerOf(node) != .held and !elem_poisoned) try PatternCheck.releaseHeld(self);
            // A loop walks a place, or takes a value made here. A branching
            // value that may be a name's (`o?`, `a if c else mk()`) may be
            // a place on one path and a new value on another, which one
            // loop cannot both view and take, unless its elements copy.
            const peeled_hands = ViewCheck.hands(self, peeled_source);
            const unbound = (!peeled_hands.hasStorage() and peeled_hands.kind != .made) or (mode == .iter and peeled_hands.kind == .part_of_made and self.expect.held_base == .nil);
            const list = sema.listElem(self.ctx, source_ty) != null or sema.tableElem(self.ctx, source_ty) != null;
            const moving = list or switch (self.ctx.types.get(sema.unwrapViews(self.ctx, source_ty))) {
                .array => |a| sema.copies(self.ctx, a.elem) == .no,
                else => false,
            };
            // A List whose elements move is reported by `elementTypeForLoop`.
            const list_moves = if (sema.listElem(self.ctx, sema.unwrapViews(self.ctx, source_ty)) orelse sema.tableElem(self.ctx, sema.unwrapViews(self.ctx, source_ty))) |e| sema.moves(self.ctx, e) == .yes else false;
            if (mode != .move and unbound and !list_moves and (if (mode == .iter) moving else list) and !self.isPoison(source_ty)) {
                const what = if (list) "a List held in a place or made by a call" else "a place or takes a value made here";
                try self.errAt(peeled_source, "a `for` walks {s}: bind this `{s}` to a name first", .{ what, try self.tyName(source_ty) });
            }
            self.expect.loop_access = null;
            // A `?` on a List of values that move, or on one in a value,
            // that the header makes: the loop has it with no `?`.
            const marked_made = mode == .read and list_moves and !self.isPoison(source_ty) and sema.listElem(self.ctx, source_ty) != null and !walksPlace(self, peeled_source);
            const made_owner = if (marked_made) PatternCheck.madeOwner(self, peeled_source) else null;
            if (made_owner) |owner| {
                try madePartMark(self, source, owner);
                elem_poisoned = true;
            } else if (marked_made and peeled_hands.kind == .made) {
                try madeMark(self, node, source);
                elem_poisoned = true;
            } else elem_ty = try elementTypeForLoop(self, source, peeled_source, source_ty, eff);
            if (elem_poisoned) elem_ty = self.t().invalid_id;
            // What the loop binds views the source, unless it takes it.
            // The source is a header: a temporary it reads into ends with
            // it, before the loop walks it.
            const walks_temp = if (eff != .move and !self.isPoison(elem_ty)) PatternCheck.tempBase(self, source) else null;
            // With no `?` the loop holds the value a List or an array is in.
            const unmarked = if (mode == .read and walks_temp != null and (list or self.ctx.types.get(source_ty) == .array)) PatternCheck.madeOwner(self, source) else null;
            if (unmarked) |owner| {
                try madePartMark(self, source, owner);
            } else if (walks_temp) |temp| {
                const shown = CallCheck.sourceText(self, temp);
                try self.errAt(temp, "the loop would walk the temporary `{s}` after its header drops it; {s}", .{ shown, try bindHint(self, temp, shown, '?', .it) });
            }
            // A `?` on a place in a value made here (`?mk().xs`) keeps
            // nothing, also where the value copies: the loop takes such
            // a value with no `?`, to the same meaning (Core §3).
            if (mode == .read and walks_temp == null and !self.isPoison(source_ty) and !self.isPoison(elem_ty) and !Projection.made(self, source)) {
                if (PatternCheck.madeOwner(self, source)) |owner| try madePartMark(self, source, owner);
            }
            // `for x in ?e` and `for x in !e` view `e`: one made here
            // would end with the header. A call's result is taken:
            // `for x in e`. A view a call returns, whose loans name only
            // places, is passed on (`?first(?ls)` is the view
            // `first(?ls)` gives).
            const views_on = sema.isReadOrWriteView(self.ctx, source_ty) and sema.livesIn(self.ctx, source).onlyPlaces();
            if ((mode == .read or mode == .write) and !views_on and !(unbound and list) and !source_hands.hasStorage() and !self.isPoison(source_ty) and !self.isPoison(elem_ty) and sema.moves(self.ctx, sema.unwrapViews(self.ctx, source_ty)) == .yes) {
                try madeMark(self, node, source);
            }
        }
    }
    if (rewrite) |r| {
        leaveLoop(self, &frame);
        return elaborateFor(self, node, r.how, r.mark);
    }

    {
        const prev = self.enter(node);
        defer self.scope = prev;
        if (self.ctx.symbolOf(binding)) |sym| {
            (try self.ctx.symbolMut(sym)).access = if (self.isPoison(elem_ty)) null else self.expect.loop_access;
            (try self.ctx.symbolMut(sym)).flags.access_decided = true;
            (try self.ctx.symbolMut(sym)).ty = elem_ty;
            try self.ctx.recordType(binding, elem_ty);
            if (sema.forViewsSlot(self.ctx, node)) (try self.ctx.symbolMut(sym)).flags.slot_view = true;
            if (!source.isKind(.@"..")) try self.header_names.put(self.ctx.allocator, sym, .{
                .subject = source,
                .form = .@"for",
                // A slice is walked as `?xs[a..b]` is, whether its `?` is
                // written or not, so the source says.
                .marked = mode == .write or mode == .move or ViewCheck.markedBefore(self, source),
                .views = mode != .write and mode != .move and (ViewCheck.markedBefore(self, source) or ViewCheck.viewedSubject(self, source)),
                .made = self.expect.loop_access != null,
            });
            // An element of an array the loop takes is the body's own.
            if (eff == .move and !source.isKind(.@"..")) try self.owned_bindings.put(self.ctx.allocator, sym, {});
            if ((mode == .iter or mode == .read) and !source.isKind(.@"..") and ViewCheck.hands(self, source).hasStorage() and !sema.isReadOrWriteView(self.ctx, elem_ty)) try self.copied_from.put(self.ctx.allocator, sym, .{ .place = source, .kind = .loop, .index = index_binding });
        } else if (binding == .src and self.expect.loop_access == null and !self.isPoison(elem_ty) and sema.mayBeTask(self.ctx, elem_ty)) {
            // The `_` that takes each task, which the ownership checker
            // asks about (`exits.checkUnnamed`).
            try self.ctx.recordType(binding, elem_ty);
        }
        if (self.ctx.symbolOf(index_binding)) |sym| {
            (try self.ctx.symbolMut(sym)).ty = self.t().int_id;
            try self.ctx.recordType(index_binding, self.t().int_id);
            if (self.ctx.symbolOf(binding)) |elem| {
                const pair: Checker.LoopPair = .{ .elem = elem, .index = sym, .source = source };
                try self.loop_pairs.put(self.ctx.allocator, elem, pair);
                try self.loop_pairs.put(self.ctx.allocator, sym, pair);
            }
        }
        frame.part = .body;
        try StmtCheck.checkStmt(self, ir.For.body(node));
        // After the body: its names are bound as it is checked.
        if (index_binding != .nil and !source.isKind(.@"..") and !self.isPoison(elem_ty)) try loopOrderWarnings(self, node, elem_ty);
    }
    self.body.loops = frame.parent;
}

// ---- The loop-order warnings, through 0.9: delete at 1.0 -----------------
// 0.7 put a `for`'s index first (`for i, x in xs`, was `for x, i in xs`).
// A loop swapped by hand, or merged in from 0.6, still checks when its
// body does not care which name is which (`print(i, x)`). Two warnings
// catch it until 1.0 (0.7 decisions, item 1). At 1.0 delete this
// section, its call in `checkFor`, the rows `loop.indexes_source` and
// `loop.index_name` (src/fixits.zig; their ids stay in
// test/cli/fixits.ids), and their cases.

/// Warn about a `for` over a List, an array, a slice or text whose two
/// names read as the 0.6 order, once its body is checked:
///   - its second name, the element, indexes the loop's own source
///     (`perm[p]`), unless the first is named as an index is and the
///     second is not (`for i, p in parent` with `parent[p]`);
///   - or the element is named as an index is (`i`, `j`, `idx`, `index`,
///     `pos`, `*_i`, `*_idx`), the first is not, and the element is an
///     integer, which checks in either order, or the body uses it only
///     where any type goes (`print(i)`, a template's slot): one that uses
///     a non-integer element as its own type (`i.name`, `i == k`) wrote
///     the loop in 0.7 order. The fix swaps the names: exact when
///     the swapped loop checks too, both names used only where any type
///     goes and the element text, a number, or a Bool; a suggestion
///     otherwise.
fn loopOrderWarnings(self: *Checker, node: Sexp, elem_ty: TypeId) Error!void {
    const first = ir.For.index(node);
    const second = ir.For.@"var"(node);
    const elem = self.ctx.symbolOf(second) orelse return;
    const a = self.ctx.span(first);
    const b = self.ctx.span(second);
    if (b.end > self.ctx.source.len or a.end > b.start) return;
    const k = self.text(first);
    const v = self.text(second);
    const body = ir.For.body(node);
    const shown = CallCheck.sourceText(self, ir.For.source(node));
    const header = try headerSource(self, node);
    if (!(indexLike(k) and !indexLike(v)) and indexesSource(self, body, shown, elem)) {
        const row = comptime fixits.byId("loop.indexes_source");
        try self.ctx.warnAtEdits(second, row, &.{}, "`{s}` is the element here, and indexes `{s}` itself: since 0.7 a `for` names the index first, `for {s}, {s} in {s}`{s}", .{ v, shown, v, k, header, row.says });
        return;
    }
    if (!indexLike(v) or indexLike(k)) return;
    // An integer element checks in either order, however it is used.
    const int = sema.isInteger(self.ctx, elem_ty);
    if (!int and typedUse(self, body, elem)) return;
    const row = comptime fixits.byId("loop.index_name");
    const index = self.ctx.symbolOf(first);
    const swaps = !int and CallCheck.receives(self, elem_ty, .Shown) and (index == null or !typedUse(self, body, index.?));
    const edits: []const diag.Edit = if (!swaps) &.{} else &.{
        .{ .start = a.start, .end = a.end, .text = v },
        .{ .start = b.start, .end = b.end, .text = k },
    };
    try self.ctx.warnAtEdits(second, row, edits, "`{s}` is the element here, though named as an index: since 0.7 a `for` names the index first, `for {s}, {s} in {s}`{s}", .{ v, v, k, header, row.says });
}

/// Whether `node` uses the name bound to `sym` anywhere but where any
/// type goes: an argument of `print` or `String`, or a template's slot.
/// A use in double-quoted text is no node, and so is no such use.
fn typedUse(self: *Checker, node: Sexp, sym: sema.SymbolId) bool {
    if (node != .list) return false;
    const any_type = node.isKind(.template) or (node.isKind(.call) and anyTypeCallee(self, ir.Call.callee(node)));
    for (node.items()) |child| {
        if (child == .src) {
            if (!any_type and self.ctx.symbolOf(child) == sym) return true;
        } else if (typedUse(self, child, sym)) return true;
    }
    return false;
}

fn anyTypeCallee(self: *Checker, callee: Sexp) bool {
    if (callee != .src) return false;
    const name = self.text(callee);
    return std.mem.eql(u8, name, "print") or std.mem.eql(u8, name, "String");
}

/// The source of `for` loop `node` as written after its `in`, its sigil
/// with it (`?xs`), which the loop's mode may hold.
pub fn headerSource(self: *Checker, node: Sexp) Error![]const u8 {
    const text = CallCheck.sourceText(self, ir.For.source(node));
    const name = self.ctx.span(ir.For.@"var"(node));
    const end = self.ctx.span(ir.For.source(node)).end;
    if (name.end >= end or end > self.ctx.source.len) return text;
    const between = std.mem.trimStart(u8, self.ctx.source[name.end..end], " \t");
    if (!std.mem.startsWith(u8, between, "in ")) return text;
    return std.mem.trimStart(u8, between["in ".len..], " \t");
}

/// Whether `body` reads `SOURCE[x]`, where `SOURCE` is written as
/// `shown` and `x` is the name bound to `elem`.
fn indexesSource(self: *Checker, body: Sexp, shown: []const u8, elem: sema.SymbolId) bool {
    if (body != .list) return false;
    if (body.isKind(.index)) {
        const at = ir.Index.index(body);
        if (at == .src and self.ctx.symbolOf(at) == elem) {
            const object = ir.Index.object(body);
            if (std.mem.eql(u8, diag.textOf(self.ctx.source, self.ctx.span(CompatCheck.stripSigil(object))), shown)) return true;
        }
    }
    for (body.items()) |child| if (indexesSource(self, child, shown, elem)) return true;
    return false;
}

/// A name as an index is named: `i`, `j`, `idx`, `index`, `pos`, or one
/// ending `_i` or `_idx`.
fn indexLike(name: []const u8) bool {
    for ([_][]const u8{ "i", "j", "idx", "index", "pos" }) |w| if (std.mem.eql(u8, name, w)) return true;
    return std.mem.endsWith(u8, name, "_i") or std.mem.endsWith(u8, name, "_idx");
}

/// Leave a loop's `frame` before its `for` is checked in another form,
/// which enters its own.
fn leaveLoop(self: *Checker, frame: *const Checker.LoopFrame) void {
    self.body.loops = frame.parent;
    self.expect.loop_label = frame.label;
    self.expect.loop_value = frame.value;
}

/// Whether a `for`'s source is a Map or a Set, which the loop walks by
/// its `items()` (`rig.Parser.tableLoop`): read where a name, a field, or
/// a view holds it. One written for writing or taken, or one made where
/// it stands, is rejected.
fn tableFor(self: *Checker, node: Sexp, source: Sexp, mode: Tag, source_ty: TypeId) Error!enum { no, rejected, rewrite } {
    if (self.isPoison(source_ty)) return .no;
    const kind = (try CallCheck.hashTable(self, sema.unwrapViews(self.ctx, source_ty))) orelse return .no;
    const what = if (kind == .map) "Map" else "Set";
    const shown = try ViewCheck.plainText(self, source);
    const names = if (kind == .map) "k, v" else "x";
    if (mode == .write or mode == .move) {
        const change = if (kind == .map) "to change a value, `!m.edit(k)` after the loop, or put the changes in a List first" else "to take its members, `!s.take(x)` after the loop";
        try self.errAt(source, "a `for` over a {s} reads it: write `for {s} in {s}`; {s}", .{ what, names, shown, change });
        return .rejected;
    }
    _ = node;
    const hands = ViewCheck.hands(self, source);
    if (hands.kind == .made or !hands.hasStorage()) {
        try self.errAt(source, "a `for` over a {s} walks one a name holds: {s}", .{ what, try bindHint(self, source, shown, '?', .named) });
        return .rejected;
    }
    return .rewrite;
}

/// The error for a `for` over a Map's or a Set's `items()`, which the
/// loop walks over the table itself: `for e in ?m.items()` is `for e in
/// m`, exactly, as is a Set's with two names, which count either way; a
/// Map's with two names would take them as each key and value, so its
/// fix is a suggestion. A loop the checker wrote so (`tableLoop`) is
/// none of these, nor is `Map.items(m)`. True when reported.
fn itemsLoop(self: *Checker, node: Sexp, source: Sexp) Error!bool {
    if (self.ctx.parser) |p| if (p.marked(.table_loop, node)) return false;
    if (!source.isKind(.call) or ir.Call.args(source).len != 0 or StdFormCheck.isOwnCall(self, source)) return false;
    const callee = ir.Call.callee(source);
    if (!callee.isKind(.member) or !std.mem.eql(u8, self.text(ir.Member.name(callee)), "items")) return false;
    const object = ir.Member.object(callee);
    const plain = CompatCheck.stripSigil(object);
    const kind = (try CallCheck.hashTable(self, sema.unwrapViews(self.ctx, self.ctx.typeOf(plain) orelse return false))) orelse return false;
    const row = comptime fixits.byId("loop.items");
    const shown = try ViewCheck.plainText(self, plain);
    const index = ir.For.index(node);
    const names = if (index != .nil) try self.ctx.arena.allocator().print("{s}, {s}", .{ self.text(index), self.text(ir.For.@"var"(node)) }) else self.text(ir.For.@"var"(node));
    if (kind == .map and index != .nil) {
        try self.ctx.errAtEdits(source, row, &.{}, "`for {s} in {s}` counts the entries: `for {s} in {s}` gives each key and value; to count the entries, keep a count in the loop", .{ names, try ViewCheck.plainText(self, source), names, shown });
        return true;
    }
    // A table made where it stands is bound first: the loop walks one a
    // name holds.
    if (!isFieldPath(plain)) {
        try self.ctx.errAtEdits(source, row, &.{}, "a `for` walks a Map or a Set itself: bind `{s}` to a name, then write `for {s} in` it", .{ shown, names });
        return true;
    }
    const from = @min(self.startOf(object), self.startOf(source));
    const edit: diag.Edit = .{ .start = from, .end = self.ctx.span(source).end, .text = shown };
    try self.ctx.errAtEdits(source, row, &.{edit}, "write `for {s} in {s}`{s}", .{ names, shown, row.says });
    return true;
}

/// The `for` over an iterator `node`, checked as the `while` it means
/// (docs/internals/INTERNALS.md, "Loops over an iterator"): what
/// checking its source recorded since `mark` is taken back, the tree
/// is rewritten where the loop stands (`rig.Parser.elaborateIterLoop`),
/// the new nodes get their names and scopes (`resolve.resolveIterWhile`),
/// and the statement that stands there now is checked.
pub fn elaborateFor(self: *Checker, node: Sexp, how: rig.IterSource, mark: sema.Mark) Error!void {
    try self.ctx.rollbackRewritten(mark);
    const p = self.ctx.parser.?;
    const w = (try p.elaborateIterLoop(self.tree, node, how)).?;
    // The rewritten tree stays, inside a check an open mark may take
    // back, and so do the names and scopes of its new nodes.
    const open = self.ctx.pauseTrail();
    try resolve.resolveIterWhile(self.ctx, node, w);
    self.ctx.resumeTrail(open);
    try StmtCheck.checkStmt(self, w.stmt);
}

pub fn iteratorShape(self: *Checker, ty: TypeId) Error!Checker.IterShape {
    return switch (try sema.iterItem(self.ctx, ty)) {
        .not_iterator => .not_iterator,
        .malformed => |why| .{ .malformed = why },
        .item => .iterator,
    };
}

/// What to write for a `for` over an iterator made here. One that
/// holds no view is held by the loop (`for x in mk()`), as is one of a
/// view a call gives (`pass(m).values()`), where a `?` before it would
/// view the iterator itself; one that views a place (`b.each()`) keeps
/// it viewed, so it is bound first with the view written, then advanced
/// in place.
pub fn madeIteratorFix(self: *Checker, head: []const u8, shown: []const u8, source: Sexp, source_ty: TypeId) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    var root = source;
    while (root.isKind(.member) or root.isKind(.index) or (root.isKind(.call) and ir.Call.callee(root).isKind(.member)))
        root = if (root.isKind(.call)) ir.Member.object(ir.Call.callee(root)) else ir.get(root, .object);
    if (root == .src and sema.holdsMarkedView(self.ctx, source_ty)) return a.print("it views a place it keeps read-only, so bind it first: `it = ?{s}`, then `{s}!it`", .{ shown, head });
    return a.print("write `{s}{s}`, which holds it for the loop", .{ head, shown });
}

/// A name, or fields from one: the places a loop over an iterator
/// advances where they stand.
pub fn isFieldPath(e: Sexp) bool {
    return e == .src or (e.isKind(.member) and isFieldPath(ir.Member.object(e)));
}

/// What to write for `node`, written as `shown` in a `for`'s header,
/// which a name must hold: "bind `mk()` to a name first: `t = mk()`,
/// then `for x in ?t`", the name in its place marked with `sigil` (`it`
/// for a message that has named the value). The code is left out where
/// the binding would change the order the header runs in
/// (`hoist.hoistable`). A name deferred code binds and views is rejected
/// there, so it is bound before the `defer`; and a value that views
/// another made in the header needs that one bound too.
fn bindHint(self: *Checker, node: Sexp, shown: []const u8, sigil: u8, it: enum { it, named }) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    const name = if (it == .it) "it" else try a.print("`{s}`", .{shown});
    const sp = self.ctx.span(node);
    const found = hoist.stmtAround(self.ctx, self.tree, sp.start, null, false, false, .{});
    if (found.deferred) return a.print("hold {s} in a name bound before the `defer`", .{name});
    const own_line = found.stmt != .nil and hoist.lineStart(self.ctx.source, sp.start) == hoist.lineStart(self.ctx.source, self.startOf(found.stmt));
    const fix = if (own_line and hoist.hoistable(self.ctx, found.stmt, sp.start, sp.end, false))
        try hoist.boundFirst(self.ctx, a, found.stmt, .{ .pos = sp.start, .text = shown, .sigil = sigil })
    else
        "";
    if (fix.len == 0) if (hoist.viewedMade(self.ctx, if (node.isKind(.read) or node.isKind(.write)) node.items()[1] else node)) |inner|
        return a.print("{s} views `{s}`, so give each a name before the loop", .{ name, diag.textOf(self.ctx.source, self.ctx.span(inner)) });
    return a.print("bind {s} to a name first{s}", .{ name, fix });
}

/// Report the `?` a `for` writes on `source`, a part of `owner`, which
/// its header makes. Its fix removes the mark.
fn madePartMark(self: *Checker, source: Sexp, owner: Sexp) Error!void {
    const text = self.ctx.source;
    // Before the source, or the parentheses it starts with.
    var at = self.ctx.span(source).start;
    while (at > 0 and (text[at - 1] == '(' or text[at - 1] == ' ')) at -= 1;
    const written = at > 0 and text[at - 1] == '?';
    const edits = [1]diag.Edit{.{ .start = if (written) at - 1 else at, .end = at, .text = "" }};
    const row = comptime fixits.byId("loop.made_part");
    const shown = CallCheck.sourceText(self, owner);
    try self.ctx.errAtEdits(source, row, edits[0..@intFromBool(written)], "this `?` views a part of `{s}`, which the loop's header makes and no name holds: remove the `?`; to keep a view past the loop, {s}", .{ shown, try bindHint(self, owner, shown, '?', .named) });
}

/// Whether `source`, a List of values that move, is on one branch a value
/// made there and on another what a name holds: no sigil on each branch
/// (`ViewCheck.viewsBranch`) makes a loop of it.
fn mixedList(self: *Checker, source: Sexp, source_ty: TypeId) Error!bool {
    const elem = sema.listElem(self.ctx, sema.unwrapViews(self.ctx, source_ty)) orelse return false;
    if (sema.moves(self.ctx, elem) != .yes) return false;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.valueLeaves(self.ctx.allocator, source, &leaves);
    var made = false;
    var place = false;
    for (leaves.items) |leaf| switch (ViewCheck.hands(self, leaf).kind) {
        .made => made = true,
        .place => place = true,
        else => {},
    };
    return made and place;
}

/// Report the sigil a `for` writes on `source`, a value its header makes.
fn madeMark(self: *Checker, node: Sexp, source: Sexp) Error!void {
    const shown = CallCheck.sourceText(self, source);
    const binding = ir.For.@"var"(node);
    const name = if (binding == .src) self.text(binding) else "_";
    const index = ir.For.index(node);
    const names = if (index != .nil) try self.ctx.arena.allocator().print("{s}, {s}", .{ self.text(index), name }) else name;
    try self.errAt(source, "the loop would walk a view of the temporary `{s}` after its header drops it; take it with `for {s} in {s}`, or bind it to a name first", .{ shown, names, shown });
}

/// Whether a `for` is a loop over an iterator `it`, which is the
/// `while` it means, and how it walks its source.
pub fn iterLoop(self: *Checker, node: Sexp, source: Sexp, mode: Tag, source_ty: TypeId) Error!Checker.IterFor {
    if (self.isPoison(source_ty)) return .not_iterator;
    switch (try iteratorShape(self, source_ty)) {
        .not_iterator => return .not_iterator,
        .malformed => |why| {
            try self.errAt(source, "cannot iterate over `{s}`: a `for` walks a type with `next(!@) -> T?`, but its `next` {s}", .{ try self.tyName(source_ty), why });
            return .rejected;
        },
        .iterator => {},
    }
    const shown = CallCheck.sourceText(self, source);
    const name = self.text(ir.For.@"var"(node));
    const head = if (ir.For.index(node) != .nil)
        try self.ctx.arena.allocator().print("for {s}, {s} in ", .{ self.text(ir.For.index(node)), name })
    else
        try self.ctx.arena.allocator().print("for {s} in ", .{name});
    // A place is evaluated again for each `next`, so it is a name or a
    // field path, which names one place however the body runs; an
    // element, whose index the body may change, is bound first.
    const kind = ViewCheck.hands(self, source).kind;
    if (kind == .place and !isFieldPath(source)) {
        try self.errAt(source, "a `for` advances an iterator named by a name or a field path (`it`, `a.b`); {s}", .{try bindHint(self, source, shown, '!', .named)});
        return .rejected;
    }
    const how: rig.IterSource = switch (mode) {
        .read => {
            if (kind == .made) {
                try self.errAt(source, "`{s}?{s}` would only read an iterator made here, which `next` cannot advance; {s}", .{ head, shown, try madeIteratorFix(self, head, shown, source, source_ty) });
            } else try self.errAt(source, "`{s}?{s}` would only read an iterator, which `next` cannot advance; write `{s}!{s}` to advance it in place", .{ head, shown, head, shown });
            return .rejected;
        },
        .write => if (kind == .place) .place else {
            if (kind == .made) {
                try self.errAt(source, "`!{s}` advances a place, and this is a value made here; {s}", .{ shown, try madeIteratorFix(self, head, shown, source, source_ty) });
            } else try self.errAt(source, "a `for` walks an iterator that is a place or a value made here; {s}", .{try bindHint(self, source, shown, '!', .named)});
            return .rejected;
        },
        .move => if (kind == .place) .moved else if (kind == .made) .made else {
            try self.errAt(source, "a `for` takes an iterator that is a place or a value made here; {s}", .{try bindHint(self, source, shown, '<', .named)});
            return .rejected;
        },
        else => switch (kind) {
            // A bare `for x in it` does not advance a place: the
            // advance is written, `for x in !it`.
            .place => {
                try self.errAt(source, "write `{s}!{s}`: the loop advances `{s}`", .{ head, shown, shown });
                return .rejected;
            },
            .made => .made,
            else => {
                try self.errAt(source, "a `for` walks an iterator that is a place or a value made here; {s}", .{try bindHint(self, source, shown, '!', .named)});
                return .rejected;
            },
        },
    };
    if (self.ctx.parser == null) {
        try self.errAt(source, "a `for` over an iterator needs the module graph, which rewrites it", .{});
        return .rejected;
    }
    if (ir.For.index(node) != .nil) return countedLoop(self, node);
    return .{ .rewrite = how };
}

/// A `for` with two names over an iterator, `for i, x in it`: the loop
/// of a chain with no stage of its own, which counts the items, or, over
/// a Map (`rig.Parser.tableLoop`), binds each entry's key and value
/// (`rig.Parser.lowerForChain`). Found (`chains`) for its statement to be
/// checked again rewritten.
fn countedLoop(self: *Checker, node: Sexp) Error!Checker.IterFor {
    // Every `for` with two names is checked under a mark
    // (`rig.Parser.rewrite`).
    if (self.rewrites_open == 0) {
        try self.errAt(node, "internal error: this loop is outside any statement checked again", .{});
        return .rejected;
    }
    const id = node.list.id;
    for (self.chains.items) |c| if (c.node == id) return .counted;
    try self.chains.append(self.ctx.allocator, .{ .node = id, .source = .iterator, .stages = 0, .scope = self.scope, .entries = self.ctx.parser.?.marked(.entries_loop, node) });
    return .counted;
}

/// The hint for a value of the wrong type that is a binding of
/// `for i, x in xs` whose other binding has the type wanted: the loop
/// was likely written element first, as Rig wrote it before 0.7.
pub fn loopOrderHint(self: *Checker, e: Sexp, wanted: TypeId) Error![]const u8 {
    if (e != .src) return "";
    const sym = self.ctx.symbolOf(e) orelse return "";
    const pair = self.loop_pairs.get(sym) orelse return "";
    const other = if (sym == pair.elem) pair.index else pair.elem;
    const other_ty = self.ctx.symbols.items[other].ty;
    const fits = if (sym == pair.elem) sema.isInteger(self.ctx, wanted) else CompatCheck.compatible(self.ctx, other_ty, wanted);
    if (!fits) return "";
    const elem = self.ctx.symbols.items[pair.elem].name;
    const index = self.ctx.symbols.items[pair.index].name;
    return self.ctx.arena.allocator().print("; `{s}` is the index here: Rig writes the index first, `for {s}, {s} in {s}`", .{ index, elem, index, CallCheck.sourceText(self, pair.source) });
}

/// A `loop` with a `break` that carries a value: its value is used.
/// No other loop gives one (`checkBreak`, `noLoopValue`).
pub fn isValueLoop(self: *Checker, e: Sexp) bool {
    return sema.isLoop(self.ctx.source, e) and sema.hasValueBreaks(self.ctx.source, e);
}

/// A loop where a value is needed whose `break`s carry none: a `for`
/// or a `while`, which gives no value, or a `loop` some plain `break`
/// leaves, each of which is reported (`checkBreak`). Null for
/// anything else, a `loop` no `break` leaves among them.
pub fn noLoopValue(self: *Checker, e: Sexp, expected: ?TypeId) Error!?TypeId {
    if (sema.isLoop(self.ctx.source, e)) {
        if (!sema.breaksOut(self.ctx.source, e, false)) return null;
        return try checkLoopValue(self, e, expected, true);
    }
    const loop = if (e.isKind(.labeled)) ir.Labeled.stmt(e) else e;
    if (!loop.isKind(.@"while") and !loop.isKind(.@"for")) return null;
    try self.errAt(loop, "a `for` or `while` loop gives no value; use `loop` with `break v`, a chain such as `xs.find(f) ?? d`, or `return` from a function", .{});
    try StmtCheck.checkStmt(self, e);
    return self.t().invalid_id;
}

/// A statement that yields no value: a binding, a jump, a loop other
/// than a value loop.
pub fn yieldsNoValue(self: *Checker, e: Sexp) bool {
    const h = e.kind() orelse return false;
    return switch (h) {
        .set, .@"while", .@"for", .drop, .gives_up, .pass, .rarely, .@"defer", .@"errdefer", .@"return", .@"break", .@"continue", .panic, .labeled => !isValueLoop(self, e),
        else => false,
    };
}

/// A `loop` used as a value: its `break` values meet in one type
/// (`expected`, when the context gives one). It ends only by a jump,
/// so every `break` that leaves it gives its value.
pub fn checkLoopValue(self: *Checker, node: Sexp, expected_in: ?TypeId, used: bool) Error!TypeId {
    // Made `String`s and literals are text of its own (decision 3), as
    // a `String` expected makes them: each literal a `String`.
    const expected = expected_in orelse own: {
        var lits: std.ArrayList(Sexp) = .empty;
        defer lits.deinit(self.ctx.allocator);
        break :own if (try Projection.textOfItsOwn(self, node, &lits)) self.t().string_id else null;
    };
    if (expected == null) return Projection.checkJoin(self, node, checkLoopValueIn, .{ self, node, expected, used });
    return checkLoopValueIn(self, node, expected, used);
}

fn checkLoopValueIn(self: *Checker, node: Sexp, expected: ?TypeId, used: bool) Error!TypeId {
    const loop = if (node.isKind(.labeled)) ir.Labeled.stmt(node) else node;
    var lv: Checker.LoopValue = .{ .expected = expected };
    defer lv.values.deinit(self.ctx.allocator);
    if (node.isKind(.labeled)) self.expect.loop_label = self.text(ir.Labeled.label(node));
    self.expect.loop_value = &lv;
    try checkWhile(self, loop);
    const ty = if (expected) |e| e else ExprCheck.canonical(self, lv.ty orelse self.t().invalid_id);
    if (expected == null) for (lv.values.items) |v| try adaptLiteral(self, v.node, v.ty, ty);
    if (used and ty == self.t().void_id) try self.errAt(node, "a loop used as a value cannot yield `Void`", .{});
    try self.ctx.recordType(loop, ty);
    return ty;
}

/// A `break` value of a loop used as a value.
pub fn loopValue(self: *Checker, lv: *Checker.LoopValue, value: Sexp) Error!void {
    // A `break` value leaves the loop: its tail is taken.
    try ViewCheck.recordUse(self, value, .take);
    try ViewCheck.recordUse(self, sema.tailOf(value), .take);
    if (lv.expected) |e| return ViewCheck.checkExpr(self, value, e);
    const ty = try PatternCheck.synthExpr(self, value);
    try lv.values.append(self.ctx.allocator, .{ .node = value, .ty = ty });
    lv.ty = if (lv.ty) |cur| (try BuiltinCheck.unify(self, cur, ty, self.startOf(value))) orelse self.t().invalid_id else ty;
}

/// `(break value? label?)`: a `loop` used as a value takes a value
/// from every `break` that leaves it, and no other `break` carries
/// one.
pub fn checkBreak(self: *Checker, node: Sexp) Error!void {
    const value = ir.Break.value(node);
    const target = try resolveJump(self, node);
    const lv: ?*Checker.LoopValue = if (target) |f| f.value else null;
    if (value == .nil) {
        if (lv != null) try self.errAt(node, "this `break` leaves a loop used as a value; give it the value (`break value`)", .{});
        return;
    }
    if (lv) |v| return loopValue(self, v, value);
    _ = try PatternCheck.synthExpr(self, value);
    if (target) |f| {
        if (f.is_loop) {
            try self.errAt(value, "`break` in a `for` or `while` loop carries no value; give the value with `loop` and `break v`, or assign it to a name declared before the loop and `break`", .{});
        } else try self.errAt(value, "a labeled block has no value; `break ${s}` cannot carry one", .{f.label});
    }
}

/// Where `break` or `continue` `node` goes (`sema.JumpDest`), which
/// emit and the ownership checker read: the construct it names, as
/// recorded when that construct was entered (`sema.eachJumpTo`), and
/// the point of it the part of the loop being checked sends it to. A
/// `continue` from a `while`'s condition is recorded once the step's
/// point is decided (`settleConditionJumps`). Null for a jump that
/// names nothing it can leave, which is reported here.
pub fn resolveJump(self: *Checker, node: Sexp) Error!?*Checker.LoopFrame {
    const brk = node.isKind(.@"break");
    const label = ir.get(node, .label);
    var target = self.body.loops;
    if (self.jump_targets.get(CompatCheck.nodeId(node))) |named| {
        while (target) |f| : (target = f.parent) if (CompatCheck.sameNode(f.node, named)) break;
    } else target = null;
    const word = if (brk) "break" else "continue";
    const f = target orelse {
        const where = if (self.body.in_closure) " (a closure body cannot leave a loop around it)" else "";
        if (label == .nil) {
            try self.errAt(node, "`{s}` is not inside a loop{s}", .{ word, where });
        } else {
            try self.errAt(node, "`{s} ${s}` names no enclosing loop or block{s}", .{ word, self.text(label), where });
        }
        return null;
    };
    if (brk) {
        try self.ctx.record(.jump_dests, node, .{ .target = f.node, .to = .exit });
        return f;
    }
    if (!f.is_loop) {
        try self.errAt(node, "`continue ${s}` names a block, not a loop", .{f.label});
        return null;
    }
    const to: sema.JumpDest.To = switch (f.part) {
        .source => unreachable,
        // Where it goes from the condition depends on where the step
        // runs, which is decided once the step is checked.
        .cond => if (f.has_step) {
            try f.cond_continues.append(self.ctx.allocator, node);
            return f;
        } else .head,
        .body => if (f.has_step) .step else .head,
        .step => .head,
    };
    try self.ctx.record(.jump_dests, node, .{ .target = f.node, .to = to });
    return f;
}

/// The `continue`s in the condition of `while` loop `frame`: to the
/// step when it is the loop's continue expression, or else to the
/// head, past a step that reads a binding they would leave unbound
/// (`lower.Lowerer.stepBindings` rejects that).
pub fn settleConditionJumps(self: *Checker, frame: *const Checker.LoopFrame) Error!void {
    if (frame.cond_continues.items.len == 0) return;
    const to: sema.JumpDest.To = switch (lowering.stepPoint(self.ctx, frame.node)) {
        .continue_expr => .step,
        .after_body => .head,
    };
    for (frame.cond_continues.items) |c| try self.ctx.record(.jump_dests, c, .{ .target = frame.node, .to = to });
}

/// The element of `for x in !xs`: a write view of each slot. The
/// source must be a place the loop may write.
pub fn writeElement(self: *Checker, source: Sexp, inner_source: Sexp, elem: TypeId) Error!TypeId {
    const place = StmtCheck.placeOf(self, inner_source);
    // A write view a call returns, whose loans name only places
    // (`first_mut(!ls)`), is written through where it points.
    if (!place.named() and writeViewOfPlaces(self, inner_source)) return loopElement(self, .write, elem);
    if (!place.named()) {
        try self.errAt(source, "`for x in !xs` writes each element in place; `xs` must be a binding, or a field or element of one", .{});
    } else _ = try StmtCheck.requireAccess(self, place, .write_iterate, source);
    return loopElement(self, .write, elem);
}

/// The type of a loop's element binding, of an element of type
/// `elem` the loop writes, takes, or reads: its access
/// (`sema.decideBindingAccess`, kept in `loop_access` for `checkFor`
/// to record) gives a write view of it, a read view of it, or, with
/// no access, the copy or the element taken.
pub fn loopElement(self: *Checker, mode: sema.LoopMode, elem: TypeId) Error!TypeId {
    if (self.isPoison(elem)) return elem;
    const access = sema.decideBindingAccess(self.ctx, .{ .loop = .{ .mode = mode, .elem = elem } });
    self.expect.loop_access = access;
    return PatternCheck.viewOfAccess(self, access, elem);
}

/// The element of a loop over the List or array `walked` that a
/// shared handle holds (`sema.loopWalks`): `?h` views the value the
/// handle holds, so the loop reads each element where it stands,
/// with the loan on `h`. Nothing is written through a handle, or
/// taken out through one.
pub fn sharedLoopElement(self: *Checker, source: Sexp, inner_source: Sexp, walked: TypeId, mode: ?Tag) Error!TypeId {
    const elem, const what = if (sema.listElem(self.ctx, walked)) |e| .{ e, "a List" } else .{ self.ctx.types.get(walked).array.elem, "an array" };
    const pos = self.startOf(source);
    const shown = try ViewCheck.plainText(self, inner_source);
    if (mode == .write) {
        try self.err(pos, "cannot write-iterate through a shared handle (`*T`); other handles may exist. To change a value that handles share, hold it in a `Cell[T]`.", .{});
        return self.t().invalid_id;
    }
    if (mode == .move) {
        try self.err(pos, "`<{s}` would move the elements out of {s} that a shared handle (`*T`) holds; loop over `?{s}`", .{ shown, what, shown });
        return self.t().invalid_id;
    }
    if (!walksPlace(self, inner_source)) {
        try self.err(pos, "a loop through a shared handle walks one that a name holds, or a field or element of one; bind `{s}` to a name first", .{shown});
        return self.t().invalid_id;
    }
    return try loopElement(self, .read, elem);
}

/// A `for` over text, rejected (0.7 item 17): its bytes are no text's
/// parts, and a reader may expect its chars. The suggestion names
/// both walks and the bytes' (`utf8.loop`), which is exact, the index
/// loop the walk was (`byteLoop`), over text that has a name. (The
/// standard library walks bytes where it means bytes, as its Zig does,
/// and so may code inside `raw`, the checker's boundary.)
fn textLoop(self: *Checker, inner_source: Sexp) Error!TypeId {
    const row = comptime fixits.byId("utf8.loop");
    const shown = try ViewCheck.plainText(self, CompatCheck.stripSigil(inner_source));
    const says = try fixits.says(self.ctx.arena.allocator(), row, .{ .self = shown });
    if (try byteLoop(self, shown)) |fix| {
        if (std.mem.eql(u8, fix.byte, "_"))
            try self.ctx.errAtEdits(inner_source, row, fix.edits, "a `for` walks no text: count its bytes, `for {s} in 0..{s}.len`", .{ fix.index, shown })
        else
            try self.ctx.errAtEdits(inner_source, row, fix.edits, "a `for` walks no text: walk its bytes by index, `for {s} in 0..{s}.len` with `{s} = {s}[{s}]`, or its chars, `for c in {s}.chars()`, or its runes, `for r in {s}.runes()`", .{ fix.index, shown, fix.byte, shown, fix.index, shown, shown });
    } else try self.ctx.errAtEdits(inner_source, row, &.{}, "a `for` walks no text{s}", .{says});
    return self.t().invalid_id;
}

/// `for b in s` (or `for k, b in s`) over text `shown`, a name or a
/// literal, read again at each index: the edits that make it the index
/// loop over its bytes it was, `for i in 0..s.len` whose body starts
/// `b = s[i]`. Null for a loop of another shape, or a body not on lines
/// of its own.
fn byteLoop(self: *Checker, shown: []const u8) Error!?struct { edits: []const diag.Edit, index: []const u8, byte: []const u8 } {
    const node = self.expect.chain_for;
    if (!node.isKind(.@"for")) return null;
    if (!sema.isStringLiteralText(shown) and !isName(shown)) return null;
    const v = ir.For.@"var"(node);
    if (v != .src or !isName(self.text(v))) return null;
    const byte = self.text(v);
    const body = ir.For.body(node);
    if (!body.isKind(.block)) return null;
    const stmts = ir.Block.stmts(body);
    if (stmts.len == 0) return null;
    const src = self.ctx.source;
    // The body's first line, whose statement may start with a sigil the
    // statement's span leaves out (`!buf.append(...)`).
    var line = self.ctx.span(stmts[0]).start;
    while (line > 0 and src[line - 1] != '\n') line -= 1;
    var first = line;
    while (first < src.len and src[first] == ' ') first += 1;
    if (first == line or line <= self.ctx.span(ir.For.source(node)).end) return null;
    const indent = src[line..first];
    const a = self.ctx.arena.allocator();
    const k = ir.For.index(node);
    // An index named `_` is read now, so it gets a name, unless no
    // element is bound either.
    const named = k != .nil and !std.mem.eql(u8, self.text(k), "_");
    const unread = std.mem.eql(u8, byte, "_");
    const index = if (named) (if (k == .src and isName(self.text(k))) self.text(k) else return null) else if (unread) "_" else freshIndex(self, node) orelse return null;
    const loop = self.ctx.span(node);
    try self.byte_loops.append(a, .{ .start = loop.start, .end = loop.end, .name = index });
    const edits = try a.alloc(diag.Edit, if (unread) 1 else 2);
    // `for k, b in s` names its index first.
    const head = if (k != .nil) @min(self.ctx.span(k).start, self.ctx.span(v).start) else self.ctx.span(v).start;
    edits[0] = .{ .start = head, .end = self.ctx.span(ir.For.source(node)).end, .text = try std.fmt.allocPrint(a, "{s} in 0..{s}.len", .{ index, shown }) };
    if (edits.len == 2) edits[1] = .{ .start = first, .end = first, .text = try std.fmt.allocPrint(a, "{s} = {s}[{s}]\n{s}", .{ byte, shown, index, indent }) };
    return .{ .edits = edits, .index = index, .byte = byte };
}

fn isName(t: []const u8) bool {
    if (t.len == 0 or !(std.ascii.isAlphabetic(t[0]) or t[0] == '_')) return false;
    for (t) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    return true;
}

/// A name for the index of `loop` that nothing in it or around it uses,
/// nor the fix of a loop around it (`Checker.byte_loops`).
fn freshIndex(self: *Checker, loop: Sexp) ?[]const u8 {
    const span = self.ctx.span(loop);
    const text = self.ctx.source[span.start..span.end];
    next: for ([_][]const u8{ "i", "j", "k", "at", "pos", "byte_index" }) |name| {
        if (CallCheck.lookupAt(self, self.scope, name, span.start) != null) continue;
        if (usesWord(text, name)) continue;
        for (self.byte_loops.items) |b| {
            if (b.start <= span.start and span.end <= b.end and b.end - b.start > span.end - span.start and std.mem.eql(u8, b.name, name)) continue :next;
        }
        return name;
    }
    return null;
}

fn usesWord(text: []const u8, word: []const u8) bool {
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, word)) |p| {
        const before = p == 0 or !(std.ascii.isAlphanumeric(text[p - 1]) or text[p - 1] == '_');
        const end = p + word.len;
        const after = end == text.len or !(std.ascii.isAlphanumeric(text[end]) or text[end] == '_');
        if (before and after) return true;
        at = p + 1;
    }
    return false;
}

/// Whether `e` is a write view whose loans name only places
/// (`sema.livesIn`): what it points at outlives the statement.
pub fn writeViewOfPlaces(self: *Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    return self.ctx.types.get(ty) == .write_view and sema.livesIn(self.ctx, e).onlyPlaces();
}

/// Whether a loop over `source` walks memory that outlives its header,
/// so it reads the elements where they are: a place a name holds, or
/// a field or element of one, or a view whose loans name only places
/// (`sema.livesIn`, CORE §9): `first(?ls)` views `ls`.
pub fn walksPlace(self: *Checker, source: Sexp) bool {
    return StmtCheck.placeOf(self, source).named() or sema.livesIn(self.ctx, source).onlyPlaces();
}

/// Whether `source` is a part of the value the loop being checked holds
/// (`Header.held`): it lives until the loop ends, so the loop reads the
/// elements where they are, as a place's.
fn holdsSource(self: *Checker, source: Sexp) bool {
    const base = self.expect.held_base;
    return base != .nil and CompatCheck.sameNode(sema.pathRoot(source), base);
}

pub fn elementTypeForLoop(self: *Checker, source: Sexp, inner_source: Sexp, source_ty: TypeId, mode: ?Tag) Error!TypeId {
    const pos = self.startOf(source);
    if (self.isPoison(source_ty)) return self.t().invalid_id;
    const walked = sema.loopWalks(self.ctx, source_ty);
    if (walked != sema.unwrapViews(self.ctx, source_ty)) return sharedLoopElement(self, source, inner_source, walked, mode);
    const peeled = sema.unwrapViews(self.ctx, source_ty);
    switch (self.ctx.types.get(peeled)) {
        // A table's pushed slots, `0..len`, read or written in place, as
        // a List's elements are; a loop takes none of them out.
        .parameterized_nominal => if (sema.tableElem(self.ctx, peeled)) |elem| {
            if (mode == .move) {
                const shown = try ViewCheck.plainText(self, inner_source);
                try self.err(pos, "a loop takes no slot out of a table; loop over `?{s}` or `!{s}`", .{ shown, shown });
                return self.t().invalid_id;
            }
            if (sema.moves(self.ctx, elem) == .yes and !walksPlace(self, inner_source)) {
                try self.err(pos, "a loop over a table of `{s}` walks a table that a name holds, or a field or element of one; bind it to a name first", .{try self.tyName(elem)});
                return self.t().invalid_id;
            }
            if (mode == .write) return writeElement(self, source, inner_source, elem);
            return loopElement(self, .read, elem);
        } else if (sema.listElem(self.ctx, peeled)) |elem| {
            // Elements that move (handles and boxes) are walked by
            // view; every other element is plain data.
            const is_resource = sema.moves(self.ctx, elem) == .yes;
            if (is_resource) {
                // The one diagnostic for such a loop over any other
                // source; `checkFor` reports nothing more of it.
                const taken = mode == .move and ViewCheck.hands(self, inner_source).kind == .made;
                if (!taken and !walksPlace(self, inner_source) and !holdsSource(self, inner_source)) {
                    // What to bind: the value made here that the
                    // source is, is a part of, or views (`mk()` in
                    // `first(?mk())`, `sema.madeIn`); a branching
                    // source is bound with each name taken
                    // (`<a if c else <b`).
                    const made = sema.madeIn(self.ctx, inner_source) orelse PatternCheck.madeBase(self, inner_source);
                    const bind = if (made != .nil) made else inner_source;
                    const shown = CallCheck.sourceText(self, bind);
                    const hint = if (ViewCheck.hands(self, bind).kind == .branches) "bind the List to a name first" else try bindHint(self, bind, shown, '?', .named);
                    try self.err(pos, "a loop over a List of `{s}` walks a List that a name holds, or a field or element of one; {s}", .{ try self.tyName(elem), hint });
                    return self.t().invalid_id;
                }
            }
            if (mode == .write) return writeElement(self, source, inner_source, elem);
            // `for x in <v` hands each element over, which only the
            // List's owner can do.
            if (mode == .move) {
                if (peeled == source_ty) return loopElement(self, .take, elem);
                const shown = try ViewCheck.plainText(self, inner_source);
                try self.err(pos, "`<{s}` would move the elements out of a List that `{s}` only views; loop over `?{s}` or `!{s}`, or move the List itself", .{ shown, shown, shown, shown });
                return self.ctx.intern(.{ .read_view = elem });
            }
            return loopElement(self, .read, elem);
        },
        .array => |a| {
            if (mode == .write) return writeElement(self, source, inner_source, a.elem);
            if (mode != .move) return loopElement(self, .read, a.elem);
            return loopElement(self, .take, a.elem);
        },
        .slice, .string_view, .static => {
            if (mode == .write) {
                if (sema.writeSliceElem(self.ctx, source_ty)) |elem| {
                    if (!rig.isRangeIndex(inner_source)) _ = try StmtCheck.requireAccess(self, StmtCheck.placeOf(self, inner_source), .write_iterate, source);
                    return loopElement(self, .write, elem);
                }
                try self.err(pos, "cannot write-iterate a `{s}`; its elements are read-only", .{try self.tyName(source_ty)});
                return self.t().invalid_id;
            }
            return switch (self.ctx.types.get(peeled)) {
                .slice => |sl| try loopElement(self, .read, sl.elem),
                else => if (self.ctx.is_std or self.raw_depth > 0) try ViewCheck.byteType(self) else try textLoop(self, inner_source),
            };
        },
        else => {},
    }
    // `for b in ?t` would walk the bytes of the `?String` `?t` makes.
    if (mode == .read and CompatCheck.stringOrBoxed(self.ctx, peeled) == self.t().string_id) {
        if (!self.ctx.is_std and self.raw_depth == 0) return textLoop(self, inner_source);
        if (!StmtCheck.placeOf(self, source).named()) try ViewCheck.viewTemp(self, source);
        return ViewCheck.byteType(self);
    }
    // In `raw`, a String's bytes; elsewhere, its chars or runes.
    const text_hint = if (sema.unwrapViews(self.ctx, source_ty) != self.t().string_id)
        ""
    else if (self.ctx.is_std or self.raw_depth > 0)
        "; walk a String's bytes through its `?String` view: `for b in ?t`"
    else
        "; walk a String's chars, `for c in t.chars()`, or its runes, `for r in t.runes()`";
    try self.err(pos, "cannot iterate over `{s}`; a `for` source must be a range `a..b`, an array, a `?String`, a `List`, or an iterator (a type with `next(!@) -> T?`){s}", .{ try self.tyName(source_ty), text_hint });
    return self.t().invalid_id;
}

/// The subject of `match` `node`, or of the one-arm `match` an `as`
/// with a pattern is (`rig.asMatchOf`): how the match reaches it, and
/// the type its patterns are checked against. The caller restores
/// `held_base` and `in_place`, which the arms' checks may read.
pub fn checkMatchSubject(self: *Checker, node: Sexp) Error!Checker.MatchSubject {
    const subject = ir.Match.subject(node);
    var mode: tc.MatchMode = if (subject.isKind(.write)) .write else if (subject.isKind(.move)) .consume else .read;
    // `<e` names the value it moves, and a value made here is taken
    // as `<e` would take it. A subject is a header: a temporary it
    // reads ends with it.
    // A part of a value made here is matched in that value, which the
    // match holds (`Header.held`).
    if (mode == .read) self.expect.held_base = if (sema.projection()) try Projection.madeBase(self, subject) else PatternCheck.madeBase(self, subject);
    // A header's subject is matched where it stands, which
    // `headerViewsBranch` decides for a branch.
    self.expect.in_place = subject;
    self.expect.view_used = subject;
    var scrutinee = if (mode == .write) try ViewCheck.synthOperand(self, subject) else try PatternCheck.synthExpr(self, subject);
    const subject_hands = ViewCheck.hands(self, subject);
    if (mode == .read and !self.isPoison(scrutinee)) switch (subject_hands.kind) {
        // A value made here that owns or is unique is the match's
        // own (`sema.moves`); a view it yields, a write view
        // included, stays a view.
        .made => if (try ViewCheck.mustTake(self, scrutinee, self.startOf(subject), "matches")) {
            mode = .consume;
            try self.ctx.recordHeader(node, .taken, .nil);
        },
        // A place is matched where it stands, as `match ?p` would,
        // and a part of a made value that is not plain data where the
        // match holds that value. (A part of plain data is read in the
        // header, and a part of a branching value, which may be a
        // name's part, is checked below as a branching value is.)
        .place, .part_of_made => if (subject_hands.kind == .place or self.expect.held_base != .nil) {
            const reached = sema.unwrapAccess(self.ctx, scrutinee);
            const plain = sema.copies(self.ctx, reached) != .no;
            const held = subject_hands.kind == .part_of_made and !plain;
            if (subject_hands.kind == .part_of_made and plain) try PatternCheck.releaseHeld(self);
            if (!held) try ViewCheck.readLeaf(self, subject);
            const views_inner = reached != sema.unwrapViews(self.ctx, scrutinee);
            // A held write view given bare is only read (Core sentence
            // 4): what it views is the place, matched where it stands
            // as `match ?w` matches it.
            const through_write = !plain and self.ctx.types.get(scrutinee) == .write_view;
            if (held and !try PatternCheck.holdsHeld(self, subject)) {
                scrutinee = self.t().invalid_id;
            } else if (held or views_inner or through_write or (!plain and !sema.isReadOrWriteView(self.ctx, scrutinee))) {
                try self.ctx.recordHeader(node, if (held) .held else .viewed, if (held) self.expect.held_base else .nil);
                // A box or a handle gives a view of the value it holds:
                // plain data is read as its value, anything else
                // viewed.
                if (plain and views_inner) {
                    scrutinee = reached;
                } else if (!sema.isReadOrWriteView(self.ctx, scrutinee) or views_inner or through_write) scrutinee = try self.ctx.intern(.{ .read_view = reached });
            }
        } else try ViewCheck.readLeaf(self, subject),
        .view, .branches, .jump, .none => try ViewCheck.readLeaf(self, subject),
    };
    if (mode == .read and subject.isKind(.read) and !self.isPoison(scrutinee)) {
        // `match ?h` of a handle views the value it holds.
        const reached = sema.unwrapAccess(self.ctx, scrutinee);
        if (self.ctx.types.get(sema.unwrapViews(self.ctx, scrutinee)) == .shared) scrutinee = try self.ctx.intern(.{ .read_view = reached });
    }
    if (mode == .write and subject.isKind(.write) and !self.isPoison(scrutinee)) {
        // `match !h` of a handle that changes by a marked call makes a
        // write view of the value it holds.
        const reached = sema.unwrapAccess(self.ctx, scrutinee);
        if (self.ctx.types.get(sema.unwrapViews(self.ctx, scrutinee)) == .shared and sema.changesByMark(self.ctx, reached)) scrutinee = try self.ctx.intern(.{ .write_view = reached });
    }
    try ViewCheck.recordUse(self, subject, switch (mode) {
        .read => .read,
        .consume => .take,
        .write => .view,
    });
    const scrut_pos = self.startOf(subject);
    // A value that may be a name's, or a part of one, is matched
    // where it is, and one made here is taken: a branching value
    // that may be either is bound to a name first.
    const branching = subject_hands.kind == .branches or (subject_hands.kind == .part_of_made and self.expect.held_base == .nil);
    if (mode == .read and branching and !self.isPoison(scrutinee) and sema.moves(self.ctx, scrutinee) != .no) {
        try self.errAt(subject, "a `match` reads a place or takes a call's result; bind this `{s}` to a name first", .{try self.tyName(scrutinee)});
        scrutinee = self.t().invalid_id;
    }
    // A branch the match reads where it stands is viewed there.
    if (mode != .consume and !self.isPoison(scrutinee) and !try PatternCheck.headerViewsBranch(self, PatternCheck.headerSubject(subject))) scrutinee = self.t().invalid_id;
    // `match <e` takes the fields of a value `e` owns.
    if (subject.isKind(.move)) if (self.ctx.typeOf(ir.Move.operand(subject))) |held| switch (self.ctx.types.get(held)) {
        .read_view, .write_view => {
            const shown = try ViewCheck.plainText(self, ir.Move.operand(subject));
            if (self.ctx.types.get(held) == .write_view) {
                try self.errAt(subject, "`match <{s}` consumes an owned value, and `{s}` is a write view (`{s}`); write the payload in place with `match !{s}`, or read it with `match {s}`", .{ shown, shown, try self.tyName(held), shown, shown });
            } else try self.errAt(subject, "`match <{s}` consumes an owned value, and `{s}` is a view (`{s}`); match what it views with `match {s}`", .{ shown, shown, try self.tyName(held), shown });
        },
        else => {},
    };
    // A boxed enum is matched where it is, through a view of the box.
    if (sema.boxedType(self.ctx, sema.unwrapViews(self.ctx, scrutinee)) != null) if (sema.boxedNominal(self.ctx, scrutinee)) |inner| {
        switch (self.ctx.types.get(scrutinee)) {
            .read_view => scrutinee = try self.ctx.intern(.{ .read_view = inner }),
            // A box of a read view (`^?E`) reaches its value only to
            // read it.
            .write_view => if (sema.boxedReadView(self.ctx, scrutinee)) |view| {
                try self.errAt(subject, "cannot make a write view through a read view `{s}`, which the box holds; match it with `match {s}` to read it", .{ try self.tyName(view), CallCheck.sourceText(self, if (subject.isKind(.write)) ir.Write.operand(subject) else subject) });
                scrutinee = self.t().invalid_id;
            } else if (sema.accessThroughShared(self.ctx, scrutinee) and !sema.changesByMark(self.ctx, inner)) {
                const shown = CallCheck.sourceText(self, if (subject.isKind(.write)) ir.Write.operand(subject) else subject);
                try self.errAt(subject, "cannot `match !{s}`: the box holds a shared handle (`*T`), and other handles may exist; match it with `match {s}` to read it, and to change a value that handles share, hold it in a `Cell[T]`", .{ shown, shown });
                scrutinee = self.t().invalid_id;
            } else {
                scrutinee = try self.ctx.intern(.{ .write_view = inner });
            },
            else => {
                const place = if (subject.isKind(.move)) ir.Move.operand(subject) else subject;
                const shown = try ViewCheck.plainText(self, place);
                if (mode == .consume) {
                    try self.errAt(subject, "a `match` reaches the value inside a box through a view of the box: `match ?{s}` or `match !{s}`; to take the value out, bind it first: `v = <{s}.unbox()`", .{ shown, shown, shown });
                    scrutinee = inner;
                } else {
                    try self.errAt(subject, "a `match` reaches the value inside a box through a view of the box: `match ?{s}`", .{shown});
                    scrutinee = self.t().invalid_id;
                }
            },
        }
    };
    if (scrutinee == self.t().int_literal_id) try ViewCheck.defaultIntLiteral(self, subject);
    // A value of a set parameter is matched as an error of any set.
    scrutinee = try PatternCheck.setParamAsError(self, scrutinee);
    // A slice, an array, or a List is matched by slice patterns.
    const matchable = CompatCheck.isText(self.ctx, scrutinee) or (sema.matchesSlices(node) and sema.slicePatternElem(self.ctx, scrutinee) != null) or switch (self.ctx.types.get(sema.unwrapViews(self.ctx, scrutinee))) {
        .int, .int_literal, .bool, .symbol, .invalid, .unknown, .any_error => true,
        .nominal, .parameterized_nominal => sema.enumVariantCount(self.ctx, scrutinee) != null or sema.isErrorUnion(self.ctx, sema.unwrapViews(self.ctx, scrutinee)),
        else => false,
    };
    return .{ .mode = mode, .scrutinee = scrutinee, .hands = subject_hands, .pos = scrut_pos, .matchable = matchable };
}
