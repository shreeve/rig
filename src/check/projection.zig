//! The implicit read-view projection, behind `RIG_PROJECTION=1`
//! (`sema.projection`): a place reached through a read view is itself a
//! read view, and plain data is still copied. It is a spelling only:
//! such a place `x` is read as if written `?x`. A statement is checked
//! as written; each place the check finds so is then written `?x` in
//! the tree (`rewrite`), what the check recorded is taken back, and the
//! statement is checked again (`Checker.checkUnderMark`). Every later
//! pass, the loan check and emit among them, sees the `?x` a program
//! could have written, so the two mean one program: the same verdict,
//! the same loans, the same Zig.
//!
//! A place is reached through a read view when its path starts at a
//! value whose type is a read view (a `?T` parameter or name, `@` of a
//! `?@` method, a name a header binds over a view, a field or element
//! that holds a view, or a call's `?T` result whose every viewed input
//! is a view or written with `?`) and takes only fields, elements, and
//! slices, reading through handles and never into a `Cell`.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const TypeId = sema.TypeId;
const Error = std.mem.Allocator.Error;
const tc = @import("../typecheck.zig");
const Checker = tc.Checker;
const CallCheck = @import("calls.zig");
const CompatCheck = @import("compat.zig");

/// A place found to be a read view, to be written `?x`: as a value, or
/// as the self of a method that reads it (`?x.m()`, whose `?` is the
/// self's).
pub const Found = struct { node: parser.NodeId, self: bool };

/// `e`, a field, element, or slice just typed `ty`, as a value: noted
/// when it is reached through a read view and is no plain data.
pub fn noteValue(self: *Checker, e: Sexp, ty: TypeId) Error!TypeId {
    if (!sema.projection or e != .list or e.list.id == 0) return ty;
    if (try projectable(self, e, ty)) try self.projections.append(self.ctx.allocator, .{ .node = e.list.id, .self = false });
    return ty;
}

/// `recv`, the self of a method that reads it, written bare: noted when
/// it is reached through a read view and is no plain data.
pub fn noteSelf(self: *Checker, recv: Sexp) Error!void {
    if (!sema.projection or recv != .list or recv.list.id == 0) return;
    if (!recv.isKind(.member) and !recv.isKind(.index)) return;
    const ty = self.ctx.typeOf(recv) orelse return;
    if (try projectable(self, recv, ty)) try self.projections.append(self.ctx.allocator, .{ .node = recv.list.id, .self = true });
}

/// Whether the source writes `e` as a view the projection made: a `?x`
/// it wrote, its place, or a `for`'s source it made read (`rewrite`).
pub fn made(self: *const Checker, e: Sexp) bool {
    return e == .list and self.projected.count() > 0 and self.projected.contains(e.list.id);
}

/// Whether place `e`, of type `ty`, is read as `?e`: a field or element
/// that is no plain data, no view, and no `Cell`, or a slice of a value
/// a slice views, reached through a read view.
fn projectable(self: *Checker, e: Sexp, ty: TypeId) Error!bool {
    // A slice a view must be written for is reported and typed invalid
    // (`CallCheck.synthSlice`): it is found by what it slices.
    if (rig.isRangeIndex(e)) {
        const sliced = self.ctx.typeOf(ir.Index.object(e)) orelse return false;
        if (self.isPoison(sliced) or !CallCheck.sliceViewsObject(self, sliced)) return false;
        return through(self, e);
    }
    if (self.isPoison(ty)) return false;
    if (!e.isKind(.member) and !e.isKind(.index)) return false;
    switch (self.ctx.types.get(ty)) {
        .read_view, .write_view, .slice, .string_view, .static, .function, .callable => return false,
        else => {},
    }
    if (sema.isCell(self.ctx, sema.unwrapViews(self.ctx, ty))) return false;
    if (sema.copies(self.ctx, ty) == .yes) return false;
    return through(self, e);
}

/// Whether the path of `e`, a field, element, or slice, starts at a read
/// view: a part of it on the way to its root is one.
fn through(self: *Checker, e: Sexp) Error!bool {
    var p = ir.get(e, .object);
    var depth: u32 = 0;
    while (depth < 64) : (depth += 1) {
        const ty = self.ctx.typeOf(p) orelse return false;
        if (self.isPoison(ty)) return false;
        switch (self.ctx.types.get(ty)) {
            .read_view, .slice, .string_view => return if (p.isKind(.call)) try callViews(self, p) else headerViews(self, p),
            else => {},
        }
        if (sema.isCell(self.ctx, sema.unwrapViews(self.ctx, ty))) return false;
        if (!p.isKind(.member) and !p.isKind(.index)) return false;
        p = ir.get(p, .object);
    }
    return false;
}

/// Whether `name`, when a header binds it, is a view: its header reads
/// a view, or writes its `?` (`for r in ?rs`, `if ?r.o as v`), as the
/// projection does for a place it reads as one. A name a header binds
/// reading an owner bare is for use (B+), no read view to start from.
fn headerViews(self: *Checker, name: Sexp) bool {
    if (name != .src) return true;
    const id = self.ctx.symbolOf(name) orelse return true;
    const h = self.header_names.get(id) orelse return true;
    if (h.marked) return true;
    if (h.form != .@"for" and h.subject.isKind(.read)) return true;
    const ty = self.ctx.typeOf(h.subject) orelse return false;
    return switch (self.ctx.types.get(ty)) {
        .read_view, .slice, .string_view => true,
        else => false,
    };
}

/// Whether `call`'s read view result is an existing read view: each
/// input its result may view is a view, or written with `?`, or a place
/// the projection reads as one.
fn callViews(self: *Checker, call: Sexp) Error!bool {
    const params = self.ctx.callParamsOf(call);
    const callee = ir.Call.callee(call);
    const has_recv = if (params) |p| p.fills.len > 0 and p.fills[0] == .self else false;
    if (callee.isKind(.member) and has_recv and params.?.resultCarriesSelf()) {
        if (!try viewedInput(self, ir.Member.object(callee))) return false;
    }
    for (ir.Call.args(call), 0..) |a, i| {
        if (params) |p| if (!p.resultCarries(i)) continue;
        if (!try viewedInput(self, if (a.isKind(.kwarg)) ir.Kwarg.value(a) else a)) return false;
    }
    return true;
}

fn viewedInput(self: *Checker, a: Sexp) Error!bool {
    if (a.isKind(.read)) return true;
    const ty = self.ctx.typeOf(a) orelse return false;
    if (self.isPoison(ty)) return false;
    switch (self.ctx.types.get(ty)) {
        .read_view, .slice, .string_view, .static => return true,
        else => {},
    }
    return a == .list and (a.isKind(.member) or a.isKind(.index)) and try projectable(self, a, ty);
}

/// Writes each place of `found` in what `slot` holds as the read view it
/// is: `?x` where it stands, or a `for`'s source read (`for v in ?x`),
/// or the self of a method that reads it (`?x.m()`). A place that stands
/// where `?x` means something else is left as written: the object of a
/// path, the operand of a sigil, an assignment's target, what `??` or a
/// postfix `?` unwraps, what a closure captures. How many it wrote.
pub fn rewrite(self: *Checker, slot: *const Sexp, found: []const Found) Error!u32 {
    if (found.len == 0) return 0;
    var n: u32 = 0;
    try walk(self, @constCast(slot), .nil, 0, found, &n);
    return n;
}

fn walk(self: *Checker, slot: *Sexp, parent: Sexp, at: usize, found: []const Found, n: *u32) Error!void {
    if (slot.* != .list) return;
    for (@constCast(slot.items()), 0..) |*child, i| try walk(self, child, slot.*, i, found, n);
    const id = slot.list.id;
    if (id == 0) return;
    // A self found so is a value found so too (`noteValue`): the self wins.
    var hit: ?Found = null;
    for (found) |f| if (f.node == id and (hit == null or f.self)) {
        hit = f;
    };
    const f = hit orelse return;
    // A statement that is the place, as a function's last value is.
    const kind = parent.kind() orelse {
        if (f.self) return;
        _ = try wrap(self, slot);
        n.* += 1;
        return;
    };
    if (f.self) {
        if (kind != .member or at != ir.slot(.member, .object)) return;
        const read = try wrap(self, slot);
        const p = self.ctx.parser.?;
        const bits = p.marks.getPtr(.self_sigil);
        if (read.list.id >= bits.bit_length) try bits.resize(p.base.allocator(), @max(read.list.id + 1, 2 * bits.bit_length), false);
        bits.set(read.list.id);
        n.* += 1;
        return;
    }
    switch (kind) {
        .member, .index, .inst => if (at == ir.slot(.member, .object)) return,
        .read, .write, .move, .share, .weak, .box, .drop, .propagate, .propagate_none, .paren, .spread, .destructure => return,
        .cap_clone, .cap_move, .cap_weak, .cap_read, .cap_write, .captures => return,
        .@"??" => if (at == ir.slot(.@"??", .left)) return,
        .set => if (at == ir.slot(.set, .target)) return,
        .@"for" => if (at == ir.slot(.@"for", .source)) {
            const items = @constCast(parent.items());
            const mode = items[ir.slot(.@"for", .mode)];
            if (mode != .nil and !(mode == .tag and mode.tag == .iter)) return;
            items[ir.slot(.@"for", .mode)] = .{ .tag = .read };
            try self.projected.put(self.ctx.allocator, id, {});
            n.* += 1;
            return;
        },
        else => {},
    }
    _ = try wrap(self, slot);
    n.* += 1;
}

/// `?x` of the place `slot` holds, spanning it, in its place.
fn wrap(self: *Checker, slot: *Sexp) Error!Sexp {
    const p = self.ctx.parser.?;
    const place = slot.*;
    const read = try p.base.newNode(.read, &.{place}, p.span(place));
    try self.projected.put(self.ctx.allocator, place.list.id, {});
    try self.projected.put(self.ctx.allocator, read.list.id, {});
    slot.* = read;
    return read;
}

/// A place the projection reads as a view, where a value of its own is
/// expected (`String`, not `?String`): a clone is the way out, never a
/// view. True when reported.
pub fn ownerExpected(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    if (!e.isKind(.read) or !made(self, e)) return false;
    const inner = switch (self.ctx.types.get(actual)) {
        .read_view => |t| t,
        .string_view => self.t().string_id,
        else => return false,
    };
    if (!CompatCheck.compatible(self.ctx, inner, expected)) return false;
    const shown = CallCheck.sourceText(self, ir.Read.operand(e));
    try self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; `{s}` is reached through a read view, so it is one: write `+{s}` to clone it", .{ try self.tyName(expected), try self.tyName(actual), shown, shown });
    return true;
}

/// Where a generic call's argument `arg` (counted from 1), a place the
/// projection reads as a view, gives a type parameter `ty`, a view, and
/// its result goes where a `wanted` of its own does: the way out, a
/// clone of the argument. Null for any other argument.
pub fn argHint(self: *Checker, call: Sexp, arg: u32, ty: TypeId, wanted: TypeId) Error!?[]const u8 {
    if (self.projected.count() == 0 or !call.isKind(.call)) return null;
    const args = ir.Call.args(call);
    if (arg == 0 or arg > args.len) return null;
    const a = args[arg - 1];
    const value = if (a.isKind(.kwarg)) ir.Kwarg.value(a) else a;
    if (!value.isKind(.read) or !made(self, value)) return null;
    const inner = switch (self.ctx.types.get(ty)) {
        .read_view => |t| t,
        .string_view => self.t().string_id,
        else => return null,
    };
    if (!CompatCheck.compatible(self.ctx, inner, wanted)) return null;
    const shown = CallCheck.sourceText(self, ir.Read.operand(value));
    return try self.ctx.arena.allocator().print("`{s}` is reached through a read view, so it is one: write `+{s}` to clone it", .{ shown, shown });
}

/// `e`, a `?x` of type `ty`: with `RIG_PROJECTION_STATS=1`, printed when
/// the source writes its `?` and the projection would read `x` so
/// without it (a count of the marks it makes redundant; nothing else
/// changes). A statement checked again prints again: the count is of
/// distinct places.
pub fn noteWritten(self: *Checker, e: Sexp, ty: TypeId) Error!TypeId {
    if (!sema.projection_stats or made(self, e)) return ty;
    const at = self.ctx.span(e).start;
    if (at >= self.ctx.source.len or self.ctx.source[at] != '?') return ty;
    const place = ir.Read.operand(e);
    if (place != .list or place.list.id == 0) return ty;
    const place_ty = self.ctx.typeOf(place) orelse return ty;
    if (!try projectable(self, place, place_ty)) return ty;
    const src = self.ctx.source;
    const line = 1 + std.mem.count(u8, src[0..at], "\n");
    const start = if (std.mem.lastIndexOfScalar(u8, src[0..at], '\n')) |i| i + 1 else 0;
    const end = std.mem.indexOfScalarPos(u8, src, at, '\n') orelse src.len;
    std.debug.print("projection: redundant ? {d}:{d}:{d}: {s}\n", .{ src.len, line, at - start + 1, std.mem.trim(u8, src[start..end], " ") });
    return ty;
}

/// `?o` of an `o: T?` where a generic `(?P)?` goes: the view of an
/// optional meets an optional view, as it does a concrete one
/// (`CompatCheck.compatible`), so `f(?r.o)` infers what `f(r.o)` does,
/// the bare place viewed where the view goes. `?T` for `?(T?)`; any
/// other type as it is. (On main a written `?r.o`
/// there infers nothing: the projection's twin would be rejected.)
pub fn viewOfOptional(self: *Checker, actual: TypeId) Error!TypeId {
    return switch (self.ctx.types.get(actual)) {
        .read_view => |inner| switch (self.ctx.types.get(inner)) {
            .optional => |o| try self.ctx.intern(.{ .read_view = o }),
            else => actual,
        },
        else => actual,
    };
}
