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
const ViewCheck = @import("views.zig");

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

/// `root`, the source of a chain (`xs.filter(..)`, a loop over it),
/// checked only to learn its type (`StdFormCheck.synthSource`, whose
/// facts are taken back): a place found to be a read view as it was
/// typed (`noteValue`) is the chain's self, `?xs.filter(..)`.
pub fn chainRoot(self: *Checker, root: Sexp) Error!void {
    if (!sema.projection or root != .list or root.list.id == 0) return;
    var i = self.projections.items.len;
    while (i > 0) {
        i -= 1;
        const f = self.projections.items[i];
        if (f.node != root.list.id) continue;
        if (!f.self) try self.projections.append(self.ctx.allocator, .{ .node = f.node, .self = true });
        return;
    }
}

/// Whether statement `s` has, outside the blocks it holds (whose
/// statements are checked each on its own), a field, an element, or a
/// slice: only such a statement may be rewritten, and so is checked under
/// a mark (`Checker.checkRewritten`).
pub fn mayFind(s: Sexp) bool {
    if (s != .list or s.isKind(.block)) return false;
    if (s.isKind(.member) or s.isKind(.index) or s.isKind(.inst)) return true;
    for (s.items()) |c| if (mayFind(c)) return true;
    return false;
}

/// Whether `e`, just typed, is a place the projection reads as a view.
pub fn reads(self: *Checker, e: Sexp) Error!bool {
    if (!sema.projection or e != .list or e.list.id == 0) return false;
    const ty = self.ctx.typeOf(e) orelse return false;
    return projectable(self, e, ty);
}

/// `loop`, a Map's or a Set's loop over a place the projection reads as
/// a view (`for v in r.m`), now walking `?r.m.items()`
/// (`rig.Parser.tableLoop`): its `?` and its source count as written, as
/// for `for v in ?r.m`, so its names are views.
pub fn noteTableLoop(self: *Checker, loop: Sexp) Error!void {
    const source = ir.For.source(loop);
    if (!source.isKind(.call)) return;
    const read = ir.Member.object(ir.Call.callee(source));
    if (!read.isKind(.read)) return;
    for ([_]Sexp{ source, read, ir.Read.operand(read) }) |n| if (n == .list and n.list.id != 0) try self.projected.put(self.ctx.allocator, n.list.id, {});
}

/// `source`, a slice a `for` walks where it stands, which the loop reads
/// as `?xs[a..b]` (its mode made `read`): its header's names are views
/// when the slice is of a place reached through a read view, as for the
/// `?` written (`made`).
pub fn noteSource(self: *Checker, source: Sexp) Error!void {
    if (!sema.projection or source != .list or source.list.id == 0) return;
    if (try through(self, source)) try self.projected.put(self.ctx.allocator, source.list.id, {});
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
/// view: the first part of it on the way to its root that is a view is
/// an existing read view (`isStart`).
fn through(self: *Checker, e: Sexp) Error!bool {
    var p = ir.get(e, .object);
    var depth: u32 = 0;
    while (depth < 64) : (depth += 1) {
        const ty = self.ctx.typeOf(p) orelse return false;
        if (self.isPoison(ty)) return false;
        if (isViewType(self, ty)) return isStart(self, p, 0);
        if (sema.isCell(self.ctx, sema.unwrapViews(self.ctx, ty))) return false;
        if (!p.isKind(.member) and !p.isKind(.index)) return false;
        p = ir.get(p, .object);
    }
    return false;
}

fn isViewType(self: *Checker, ty: TypeId) bool {
    return switch (self.ctx.types.get(ty)) {
        .read_view, .slice, .string_view => true,
        else => false,
    };
}

/// Whether `p`, a value whose type is a read view, is an existing read
/// view a path may start at: one written `?x`; a name (a parameter, a
/// local view, `@`) but one a header binds reading an owner bare
/// (`headerViews`); a field or element that holds a view, whatever holds
/// it (Q2), but a part of a loop's hidden item, which is its loop's
/// (`hiddenViews`); a slice of a read view, or of a place reached
/// through one; a call's result whose every viewed input is one (Q1,
/// `callViews`). A slice or a call's result made of an owner read bare
/// (`s[0..]`, `pass(rs)`, `s.reverse()`) is not.
fn isStart(self: *Checker, p: Sexp, depth: u8) Error!bool {
    if (depth > 16) return false;
    if (p.isKind(.read)) return readStarts(self, p, depth);
    const ty = self.ctx.typeOf(p) orelse return false;
    if (self.isPoison(ty)) return false;
    // A header's `as` unwraps what it reads: a `(?T)?` is a read view too.
    const viewed = sema.unwrapOptionals(self.ctx, ty);
    if (self.ctx.types.get(viewed) == .static) return true;
    if (!isViewType(self, viewed)) return false;
    if (p == .src) return headerViews(self, p, depth);
    if (p.isKind(.call)) return callViews(self, p, depth);
    if (rig.isRangeIndex(p)) {
        const object = ir.Index.object(p);
        const oty = self.ctx.typeOf(object) orelse return false;
        if (self.isPoison(oty)) return false;
        return if (isViewType(self, oty)) isStart(self, object, depth + 1) else through(self, p);
    }
    if (p.isKind(.member) or p.isKind(.index)) {
        // A part of a loop's hidden item (`for k, v in m` binds `v` to
        // `item.value`) is what the loop reads: Q2 is for a view a field
        // or an element holds, not one a loop's elaboration does.
        const root = sema.pathRoot(p);
        if (elaborated(self, root)) return hiddenViews(self, root, depth + 1);
        return true;
    }
    // A value that branches or a loop used as one (a chain's consumer
    // `find`, an `if`): every value it may give is (`none` aside).
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, p, &leaves);
    var any = false;
    for (leaves.items) |leaf| {
        if (CompatCheck.sameNode(leaf, p)) return false;
        const lty = self.ctx.typeOf(leaf) orelse return false;
        if (self.ctx.types.get(lty) == .none_literal) continue;
        if (!try isStart(self, leaf, depth + 1)) return false;
        any = true;
    }
    return any;
}

/// Whether `read`, a `?x`, is an existing read view: one the source
/// writes, or the projection does. One a rewrite made (the iterator a
/// `for` holds, `?s.reverse()`) is what it reads: a call's result whose
/// inputs are (`callViews`), or a place reached through one.
fn readStarts(self: *Checker, read: Sexp, depth: u8) Error!bool {
    const at = self.ctx.span(read).start;
    const o = ir.Read.operand(read);
    // The `?` of `for k, v in ?m` goes to the loop, whose rewrite
    // (`rig.Parser.tableLoop`) reads `m` again: it stands before `m`.
    if ((at < self.ctx.source.len and self.ctx.source[at] == '?') or made(self, read) or ViewCheck.markedBefore(self, o)) return true;
    if (o.isKind(.call)) return callViews(self, o, depth + 1);
    if (o.isKind(.member) or o.isKind(.index)) {
        // A field or element that holds a view is one (Q2): `?hv.m`.
        if (self.ctx.typeOf(o)) |ty| if (!self.isPoison(ty) and isViewType(self, sema.unwrapOptionals(self.ctx, ty))) return isStart(self, o, depth + 1);
        return through(self, o);
    }
    return isStart(self, o, depth + 1);
}

/// Whether `name`, a view, is an existing read view: one no header
/// binds, or one whose header reads a read view, or writes its `?`
/// (`for r in ?rs`, `if ?r.o as v`, `match ?e`), as the projection does
/// for a place it reads as one. A name a header binds reading an owner
/// bare is for use (B+), no read view to start from.
fn headerViews(self: *Checker, name: Sexp, depth: u8) Error!bool {
    const id = self.ctx.symbolOf(name) orelse return true;
    // A name a rewritten loop holds its source in is that source.
    if (self.hidden_values.get(id)) |held| return isStart(self, held, depth + 1);
    const h = self.header_names.get(id) orelse return true;
    if (h.marked) return true;
    return isStart(self, h.subject, depth + 1);
}

/// Whether `name` is a loop's hidden name, or a name a loop binds to
/// what its hidden iterator gives (`for e in m` walks `?m.items()`):
/// the view fields of such an item are the loop's, not views a program
/// holds (Q2).
fn elaborated(self: *Checker, name: Sexp) bool {
    if (name != .src) return false;
    if (rig.isHiddenLeaf(name)) return true;
    const id = self.ctx.symbolOf(name) orelse return false;
    const h = self.header_names.get(id) orelse return false;
    var s = h.subject;
    if (s.isKind(.call)) {
        const callee = ir.Call.callee(s);
        if (!callee.isKind(.member)) return false;
        if (rig.isHiddenLeaf(ir.Member.name(callee))) return true;
        s = ir.Member.object(callee);
    }
    if (s.isKind(.read)) s = ir.Read.operand(s);
    return rig.isHiddenLeaf(sema.pathRoot(s));
}

/// Whether `item`, a name `elaborated` finds, is a read view: what its
/// loop holds or walks reads one, or writes its `?`. An iterator is no
/// view itself, so what it was made of is asked (`sourceViews`).
fn hiddenViews(self: *Checker, item: Sexp, depth: u8) Error!bool {
    if (depth > 16) return false;
    const id = self.ctx.symbolOf(item) orelse return true;
    if (self.hidden_values.get(id)) |held| return sourceViews(self, held, depth + 1);
    const h = self.header_names.get(id) orelse return true;
    if (h.marked) return true;
    return sourceViews(self, h.subject, depth + 1);
}

/// Whether what a loop walks, or its hidden name holds, reads a read
/// view: a call (`?m.items()`, `it.next()`) whose viewed inputs do, a
/// `?x`, or a start.
fn sourceViews(self: *Checker, e: Sexp, depth: u8) Error!bool {
    if (e.isKind(.call)) return callViews(self, e, depth);
    if (e.isKind(.read)) return readStarts(self, e, depth);
    return isStart(self, e, depth);
}

/// Whether `call`'s read view result is an existing read view: each
/// input its result may view is one, or written with `?`, or a place
/// the projection reads as one (Q1).
fn callViews(self: *Checker, call: Sexp, depth: u8) Error!bool {
    const params = self.ctx.callParamsOf(call);
    const callee = ir.Call.callee(call);
    // A call with no parameters recorded (a chain's stage, a built-in
    // method) may view its self and each argument.
    const carries_self = if (params) |p| p.fills.len > 0 and p.fills[0] == .self and p.resultCarriesSelf() else true;
    if (callee.isKind(.member) and carries_self and !try isNamespace(self, ir.Member.object(callee))) {
        if (!try viewedInput(self, ir.Member.object(callee), depth)) return false;
    }
    for (ir.Call.args(call), 0..) |a, i| {
        if (params) |p| if (!p.resultCarries(i)) continue;
        if (!try viewedInput(self, if (a.isKind(.kwarg)) ir.Kwarg.value(a) else a, depth)) return false;
    }
    return true;
}

/// Whether `e`, the object of a call's callee, names a module or a type
/// (`m.f(x)`, `T.f(x)`): no self.
fn isNamespace(self: *Checker, e: Sexp) Error!bool {
    return (try CallCheck.moduleNamed(self, e)) != null or (try CallCheck.namedType(self, e)) != null;
}

fn viewedInput(self: *Checker, a: Sexp, depth: u8) Error!bool {
    if (a.isKind(.read)) return readStarts(self, a, depth);
    // A loop's hidden iterator, advanced as `(!it).next()`, views what
    // it was made of.
    const it = if (a.isKind(.write)) ir.Write.operand(a) else a;
    if (it == .src and rig.isHiddenLeaf(it)) return hiddenViews(self, it, depth + 1);
    const ty = self.ctx.typeOf(a) orelse return false;
    if (self.isPoison(ty)) return false;
    const viewed = sema.unwrapOptionals(self.ctx, ty);
    if (self.ctx.types.get(viewed) == .static or isViewType(self, viewed)) return isStart(self, a, depth + 1);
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

/// A place the projection reads as a view, or a call's result that views
/// one, where a value of its own is expected (`String`, not `?String`):
/// a clone is the way out, never a view (Q11). True when reported.
pub fn ownerExpected(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    if (self.projected.count() == 0 or !viewsProjected(self, e)) return false;
    // A type parameter's bound says how a `T` is had (`[T: Copy]`).
    if (self.ctx.types.get(expected) == .type_var) return false;
    const inner = switch (self.ctx.types.get(actual)) {
        .read_view => |t| t,
        .string_view => self.t().string_id,
        else => return false,
    };
    if (!CompatCheck.compatible(self.ctx, inner, expected)) return false;
    const shown = CallCheck.sourceText(self, if (e.isKind(.read)) ir.Read.operand(e) else e);
    try self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; `{s}` is reached through a read view, so it is one: write `+{s}` to clone it", .{ try self.tyName(expected), try self.tyName(actual), shown, shown });
    return true;
}

/// Whether `e` is a view the projection made, or a call's result that
/// views one: its self or an argument (`r.name.trim()`, `first(r.xs)`).
fn viewsProjected(self: *Checker, e: Sexp) bool {
    if (e.isKind(.read)) return made(self, e);
    if (!e.isKind(.call)) return false;
    // A generic call's result says what to clone itself (`argHint`).
    if (e.list.id != 0 and self.result_hints.contains(e.list.id)) return false;
    const callee = ir.Call.callee(e);
    if (callee.isKind(.member) and made(self, ir.Member.object(callee))) return true;
    for (ir.Call.args(e)) |a| if (made(self, if (a.isKind(.kwarg)) ir.Kwarg.value(a) else a)) return true;
    return false;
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
