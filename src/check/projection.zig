//! The implicit read-view projection, always on but where a self-check
//! build turns it off to compare (`sema.projection`): a place reached
//! through a read view is itself a read view, and plain data is still
//! copied. It is a spelling only: such a place `x` is read as if written
//! `?x`. It is decided in one pass, where the place is checked: once its
//! object is typed, and before anything of the place itself (`place`,
//! `slicePlace`), from the place's type, its path, and where it stands in
//! its statement (`contextOf`, the slots a `?x` could be written in). A
//! place found so is made `?x` where it stands, in the node every holder
//! of it has, and checked as that `?x` is (`project`): its object's type is
//! taken as it was found, and nothing is checked twice. Every later
//! pass, the loan check and emit among them, sees the `?x` a program
//! could have written, so the two mean one program: the same verdict,
//! the same loans, the same Zig. `RIG_PROJECTION_VERIFY=1` checks the
//! decision against the rule as the whole statement finds it (`verify`).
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
const NeverCheck = @import("never.zig");
const Checker = tc.Checker;
const CallCheck = @import("calls.zig");
const CompatCheck = @import("compat.zig");
const ViewCheck = @import("views.zig");
const ExprCheck = @import("expr.zig");
const FlowCheck = @import("flow.zig");
const StdFormCheck = @import("stdforms.zig");
const PatternCheck = @import("patterns.zig");

/// A place the rule finds to be a read view as the whole statement is
/// checked (`RIG_PROJECTION_VERIFY=1`): as a value, or as the self of a
/// method that reads it (`?x.m()`, whose `?` is the self's).
pub const Found = struct { node: parser.NodeId, self: bool };

/// Where a place stands in its statement: the slot that holds it, what
/// holds it there, and what holds that.
const At = struct { slot: *Sexp, parent: Sexp, at: usize, grand: Sexp, gat: usize };

/// What a place reached through a read view is read as where it stands
/// (`contextOf`): left as written, `?x`, a `for` that reads it, or the
/// self of method `receiver`, `?x.m()` when `m` reads it.
const Context = union(enum) { skip, value, for_source, receiver: []const u8 };

/// `e`, a field or an element, once its object is typed `obj_ty`: when
/// it is reached through a read view and is no plain data, made `?e`
/// and checked so (`project`), its type that view's. Null for a place
/// left as written, checked on as it is.
pub fn place(self: *Checker, e: Sexp, obj_ty: TypeId) Error!?TypeId {
    const root = self.stmt_root orelse return null;
    if (e.list.id == 0 or self.isPoison(obj_ty)) return null;
    // The object of a field or element being checked is read as that
    // path's object (`contextOf`), unless it is a method's self.
    if (CompatCheck.sameNode(e, self.expect.path_object) and !CompatCheck.sameNode(e, self.expect.self_obj)) return null;
    // An object that is a view is mostly a read view a path starts at,
    // and its place mostly plain data: that is looked up first. Any
    // other object is mostly no read view's part, left before its
    // place's type is looked up.
    const viewed = isViewType(self, obj_ty);
    if (!viewed and !try throughTyped(self, e, obj_ty)) return null;
    const ty = (try placeType(self, e, obj_ty)) orelse return null;
    if (!try plainless(self, ty, self.ctx.span(e).start)) return null;
    if (viewed and !try throughTyped(self, e, obj_ty)) return null;
    return decide(self, root, e, obj_ty, ty);
}

/// `slice`, `xs[a..b]`, once its object is typed `obj_ty`: as `place`,
/// for a slice of a value a slice views.
pub fn slicePlace(self: *Checker, slice: Sexp, obj_ty: TypeId) Error!?TypeId {
    const root = self.stmt_root orelse return null;
    if (slice.list.id == 0 or self.isPoison(obj_ty) or !CallCheck.sliceViewsObject(self, obj_ty)) return null;
    if (!try through(self, slice)) return null;
    return decide(self, root, slice, obj_ty, obj_ty);
}

/// Whether the read view place `e` is reached through is a field or an
/// element of a value made where it stands (`wrap(r).r`), not a view a
/// call gives (`first(rs)`, Q1).
fn heldByMade(self: *Checker, e: Sexp) bool {
    var p = ir.get(e, .object);
    var depth: u32 = 0;
    while (depth < 64) : (depth += 1) {
        const ty = self.ctx.typeOf(p) orelse return false;
        if (isViewType(self, ty)) {
            if (!p.isKind(.member) and !p.isKind(.index)) return false;
            return sema.handsOver(self.ctx, sema.pathRoot(p)).kind == .made;
        }
        if (!p.isKind(.member) and !p.isKind(.index)) return false;
        p = ir.get(p, .object);
    }
    return false;
}

/// What a place reached through a read view (`through`) is read as.
fn decide(self: *Checker, root: *Sexp, e: Sexp, obj_ty: TypeId, ty: TypeId) Error!?TypeId {
    // A header's subject reached through a view a made value holds
    // (`if wrap(r).r.o as v`, `match W(r: r).r.tk`) is left as written:
    // the header holds that value, which `?` would view as a temporary.
    if (self.header_subjects.contains(e.list.id) and heldByMade(self, e)) return null;
    // A part of a value a header's subject makes is walked in it
    // (`PatternCheck.madeBase`), as `?` would not have it: left as written.
    if (self.expect.held_base != .nil and CompatCheck.sameSite(sema.pathRoot(e), self.expect.held_base)) return null;
    const a = locate(root, .nil, 0, .nil, 0, e.list.ptr, 0) orelse return null;
    switch (contextOf(self, a)) {
        .skip => return null,
        .value => return try project(self, e, a, obj_ty, ty, false),
        .for_source => {
            @constCast(a.parent.items())[ir.slot(.@"for", .mode)] = .{ .tag = .read };
            try self.projected.put(self.ctx.allocator, e.list.id, {});
            return null;
        },
        .receiver => |method| {
            // A chain's source is found while it is typed to learn its
            // type, and is the chain's self (`chainRoot`).
            if (!CompatCheck.sameNode(e, self.expect.self_obj)) {
                if (rig.isChainStage(method) or rig.isChainConsumer(method)) self.chain_root = e;
                return null;
            }
            // A Cell's own calls read it as written: it is reached only
            // through them, never viewed.
            if (isCellValue(self, ty)) return null;
            if ((try selfMode(self, ty, method)) != .read) return null;
            return try project(self, e, a, obj_ty, ty, true);
        },
    }
}

/// The type of field or element `e` of an object of type `obj_ty`, as
/// `CallCheck.memberOf` or `CallCheck.indexInto` gives it, recording
/// nothing: a data field's, or a List's, an array's, or a slice's
/// element's. Null for anything else, which is left as written.
fn placeType(self: *Checker, e: Sexp, obj_ty: TypeId) Error!?TypeId {
    if (e.isKind(.member)) {
        const name = self.text(ir.Member.name(e));
        // A type of no parameters, local or imported: its field's type
        // as declared, which nothing substitutes.
        if (self.ctx.types.get(sema.unwrapAccess(self.ctx, obj_ty)) == .nominal) return if (sema.lookupDataFieldConst(self.ctx, obj_ty, name)) |f| f.ty else null;
        if (try sema.lookupDataField(self.ctx, obj_ty, name)) |f| return f.ty;
        const decl = sema.nominalDecl(self.ctx, sema.unwrapAccess(self.ctx, obj_ty)) orelse return null;
        const module_id = decl.module_id orelse return null;
        const f = (try CompatCheck.findDataField(self.ctx, decl.symbol().fields orelse &.{}, name)) orelse return null;
        return try sema.importType(self.ctx, self.ctx.foreign_semas.get(module_id).?, f.ty, module_id);
    }
    const peeled = sema.unwrapReadAccess(self.ctx, obj_ty);
    if (sema.tableElem(self.ctx, peeled) != null) return null;
    return switch (self.ctx.types.get(peeled)) {
        .array => |a| a.elem,
        .slice => |sl| sl.elem,
        else => sema.listElem(self.ctx, peeled),
    };
}

/// Whether a place of type `ty` is no plain data: no view,
/// and no value that copies.
fn plainless(self: *Checker, ty: TypeId, pos: u32) Error!bool {
    if (self.isPoison(ty)) return false;
    switch (self.ctx.types.get(ty)) {
        .read_view, .write_view, .slice, .string_view, .static, .function, .callable => return false,
        else => {},
    }
    return !try copiesAlways(self, ty, pos);
}

/// Whether a value of `ty` copies in every instance at `pos`: it copies,
/// or each instance decides and every type parameter it holds is bounded
/// `Copy` (an `Entry[K, V]` of `K, V: Copy`) or narrowed plain there
/// (`if $plain(T)`, `sema.copiesNarrowed`), which today's checker copies.
fn copiesAlways(self: *Checker, ty: TypeId, pos: u32) Error!bool {
    switch (sema.copies(self.ctx, ty)) {
        .yes => return true,
        .no => return false,
        .depends => {},
    }
    if (try sema.copiesNarrowed(self.ctx, ty, pos, self.ctx.allocator)) return true;
    var held: std.ArrayList(sema.SymbolId) = .empty;
    defer held.deinit(self.ctx.allocator);
    try sema.heldTypeVars(self.ctx, ty, &held, self.ctx.allocator);
    if (held.items.len == 0) return false;
    for (held.items) |p| if (!sema.boundApis(self.ctx, self.ctx.symbols.items[p]).contains(.Copy)) return false;
    return true;
}

/// Where the node `target` stands in what `slot` holds.
fn locate(slot: *Sexp, parent: Sexp, at: usize, grand: Sexp, gat: usize, target: [*]const Sexp, depth: u16) ?At {
    if (slot.* != .list) return null;
    if (slot.list.ptr == target) return .{ .slot = slot, .parent = parent, .at = at, .grand = grand, .gat = gat };
    if (depth > 1024) return null;
    for (@constCast(slot.items()), 0..) |*child, i| if (locate(child, slot.*, i, parent, at, target, depth + 1)) |found| return found;
    return null;
}

/// What a place is read as where `a` says it stands: left as written
/// where `?x` would mean something else (the object of a path, the
/// operand of a sigil, an assignment's target, what a closure
/// captures), a `for`'s source read (`for v in ?x`), the self of a
/// method, or `?x` anywhere else: what `??` and `e?` unwrap among them,
/// since unwrapping through a read view is a read (`?h.o ?? d`).
fn contextOf(self: *Checker, a: At) Context {
    const kind = a.parent.kind() orelse return .value;
    switch (kind) {
        .member => if (a.at == ir.slot(.member, .object)) {
            if (a.grand.isKind(.call) and a.gat == ir.slot(.call, .callee)) return .{ .receiver = self.text(ir.Member.name(a.parent)) };
            return .skip;
        },
        .index, .inst => if (a.at == ir.slot(.member, .object)) return .skip,
        .read, .write, .move, .share, .weak, .box, .drop, .gives_up, .propagate, .paren, .spread, .destructure => return .skip,
        .cap_clone, .cap_move, .cap_weak, .cap_read, .cap_write, .captures => return .skip,
        .set => if (a.at == ir.slot(.set, .target)) return .skip,
        .@"for" => if (a.at == ir.slot(.@"for", .source)) {
            const mode = a.parent.items()[ir.slot(.@"for", .mode)];
            if (mode != .nil and !(mode == .tag and mode.tag == .iter)) return .skip;
            return .for_source;
        },
        else => {},
    }
    return .value;
}

/// How method `method` of a value of type `ty` takes its self, found
/// as `CallCheck.methodOn` finds the method, recording nothing. Null
/// where that is not known here: the self is then left as written.
fn selfMode(self: *Checker, ty: TypeId, method: []const u8) Error!?sema.SelfMode {
    if (std.mem.eql(u8, method, "wait") or sema.actorOfHandle(self.ctx, ty) != null) return null;
    if (std.mem.eql(u8, method, "reduce")) return .read;
    const peeled = sema.unwrapViews(self.ctx, ty);
    if (std.meta.stringToEnum(sema.ElemOp, method)) |op| if (!(op.isBits() or op.isSimd() or op.isTypeFn() or op.isFloat() or op.isNumber() or op == .hash or op == .order or op == .push_bytes)) {
        const elems = switch (self.ctx.types.get(peeled)) {
            .slice, .array, .string_view, .static => true,
            .string => op == .prefetch,
            else => sema.listElem(self.ctx, peeled) != null,
        };
        if (elems) return switch (op) {
            .read, .sum, .prefetch => .read,
            else => .write,
        };
    };
    if (std.mem.eql(u8, method, "push_bytes")) return null;
    var held = peeled;
    while (sema.boxedType(self.ctx, held)) |inner| held = sema.unwrapViews(self.ctx, inner);
    if (held == self.t().string_id) if (std.meta.stringToEnum(sema.StringCall, method)) |op| switch (op) {
        .new, .push_int, .push_keep, .printer_value, .hasher_add => {},
        else => return .write,
    };
    if (try CallCheck.findMethod(self, ty, method)) |m| return m.field.self_mode;
    if ((std.mem.eql(u8, method, "hash") or std.mem.eql(u8, method, "order")) and !try StdFormCheck.boundGives(self, ty, method)) return .read;
    if (try CallCheck.builtinOwnerOfValue(self, ty)) |owner| if (try CallCheck.preludeMethodOf(self, owner, method)) |m| return m.field.self_mode;
    // A sequence's `get` and a length's `is_empty` read it.
    if (std.mem.eql(u8, method, "is_empty") and StdFormCheck.hasBuiltinLen(self, sema.unwrapAccess(self.ctx, ty))) return .read;
    if (std.mem.eql(u8, method, "get")) switch (self.ctx.types.get(peeled)) {
        .slice, .array, .string_view, .static => return .read,
        else => if (sema.listElem(self.ctx, peeled) != null) return .read,
    };
    return null;
}

/// Makes place `e`, which `a` says where it stands, the `?e` it is read
/// as, in place: the node every holder of `e` has becomes the read, and
/// a new node, the place as written, its operand; then checks it as
/// that `?e` is checked (`ExprCheck.synthView`), the place's object
/// typed `obj_ty` as it was found (`typedObject`). As a method's self
/// (`self_sigil`), its `?` is the self's, `?e.m()`.
fn project(self: *Checker, e: Sexp, a: At, obj_ty: TypeId, ty: TypeId, as_self: bool) Error!TypeId {
    const p = self.ctx.parser.?;
    const items = @constCast(e.list.items());
    const inner = try p.base.newNode(e.kind().?, items[1..], p.span(e));
    // A holder keeps its length: the read's slots past its operand are
    // nil there; its own slot in the statement has the read's length.
    items[0] = .{ .tag = .read };
    items[1] = inner;
    for (items[2..]) |*rest| rest.* = .nil;
    const read: Sexp = .{ .list = .{ .ptr = e.list.ptr, .len = 2, .id = e.list.id } };
    a.slot.* = read;
    try self.projected.put(self.ctx.allocator, read.list.id, {});
    try self.projected.put(self.ctx.allocator, inner.list.id, {});
    try p.mark(.projected, read);
    if (as_self) try p.mark(.self_sigil, read);
    const saved = self.pretyped;
    const saved_ty = self.pretyped_ty;
    defer {
        self.pretyped = saved;
        self.pretyped_ty = saved_ty;
    }
    self.pretyped = ir.get(inner, .object);
    self.pretyped_ty = obj_ty;
    const view = try ExprCheck.synthView(self, read, .read);
    if (sema.projection_verify) if (self.ctx.typeOf(inner)) |got| if (got != ty and !(rig.isRangeIndex(inner))) try report(self, inner, "type");
    return view;
}

/// The type `project` found the object `obj` of the place it made a
/// read view of to have, taken once in place of checking it again.
pub fn typedObject(self: *Checker, obj: Sexp) ?TypeId {
    if (self.pretyped == .nil or !CompatCheck.sameSite(obj, self.pretyped)) return null;
    self.pretyped = .nil;
    return self.pretyped_ty;
}

/// `root`, a chain's source, typed to learn its type
/// (`StdFormCheck.synthSource`): when it was found to be a read view
/// there (`decide`), made the chain's self, `?xs.filter(..)`, where it
/// stands, and checked as that when the chain is.
pub fn chainRoot(self: *Checker, root: Sexp) Error!void {
    if (sema.projection_verify) try verifyChainRoot(self, root);
    const found = self.chain_root;
    self.chain_root = .nil;
    if (found == .nil or !CompatCheck.sameNode(root, found)) return;
    const stmt = self.stmt_root orelse return;
    const a = locate(stmt, .nil, 0, .nil, 0, root.list.ptr, 0) orelse return;
    const p = self.ctx.parser orelse return;
    const items = @constCast(root.list.items());
    const inner = try p.base.newNode(root.kind().?, items[1..], p.span(root));
    items[0] = .{ .tag = .read };
    items[1] = inner;
    for (items[2..]) |*rest| rest.* = .nil;
    const read: Sexp = .{ .list = .{ .ptr = root.list.ptr, .len = 2, .id = root.list.id } };
    a.slot.* = read;
    try self.projected.put(self.ctx.allocator, read.list.id, {});
    try self.projected.put(self.ctx.allocator, inner.list.id, {});
    try p.mark(.projected, read);
    try p.mark(.self_sigil, read);
}

/// `e`, a field, element, or slice just typed `ty`, as a value, as the
/// rule finds it (`RIG_PROJECTION_VERIFY=1`): noted when it is reached
/// through a read view and is no plain data.
pub fn noteValue(self: *Checker, e: Sexp, ty: TypeId) Error!void {
    if (e != .list or e.list.id == 0 or !(e.isKind(.member) or e.isKind(.index) or e.isKind(.inst))) return;
    if (try projectable(self, e, ty)) try self.projections.append(self.ctx.allocator, .{ .node = e.list.id, .self = false });
}

/// The method `callee` names, found to take its self `self_mode`, as
/// the rule finds it (`RIG_PROJECTION_VERIFY=1`): a self that reads,
/// written bare, is noted when it is reached through a read view and is
/// no plain data; a self made `?x` that does not read is reported.
pub fn verifyMethod(self: *Checker, callee: Sexp, self_mode: sema.SelfMode) Error!void {
    if (!callee.isKind(.member)) return;
    const recv = ir.Member.object(callee);
    if (recv != .list or recv.list.id == 0) return;
    if (recv.isKind(.read) and made(self, recv) and ViewCheck.isSelfSigil(self, recv)) {
        if (self_mode != .read) try report(self, recv, "over-self");
        return;
    }
    if (self_mode != .read or !(recv.isKind(.member) or recv.isKind(.index))) return;
    const ty = self.ctx.typeOf(recv) orelse return;
    if (try projectable(self, recv, ty)) try self.projections.append(self.ctx.allocator, .{ .node = recv.list.id, .self = true });
}

/// `chainRoot`'s check (`RIG_PROJECTION_VERIFY=1`): a source the rule
/// finds to be a read view as it was typed (`noteValue`) is the
/// chain's self.
fn verifyChainRoot(self: *Checker, root: Sexp) Error!void {
    if (root != .list or root.list.id == 0) return;
    var i = self.projections.items.len;
    while (i > 0) {
        i -= 1;
        const f = self.projections.items[i];
        if (f.node != root.list.id) continue;
        if (!f.self) try self.projections.append(self.ctx.allocator, .{ .node = f.node, .self = true });
        return;
    }
}

/// The base of header subject `subject` (`PatternCheck.madeBase`): a
/// value the subject is a part of, made there, which the header holds.
/// A place there is decided as its `?` twin's would be, with no such
/// base, before the subject is checked (a quiet check, whose facts are
/// taken back; the `?x` it makes stays): as `?x`, the subject is no
/// part of a made value.
pub fn madeBase(self: *Checker, subject: Sexp) Error!Sexp {
    if (subject == .list and subject.list.id != 0) try self.header_subjects.put(self.ctx.allocator, subject.list.id, {});
    const base = PatternCheck.madeBase(self, subject);
    if (base == .nil or self.stmt_root == null) return base;
    const saved = self.expect.held_base;
    defer self.expect.held_base = saved;
    self.expect.held_base = .nil;
    _ = try FlowCheck.synthQuiet(self, subject);
    return PatternCheck.madeBase(self, subject);
}

/// Whether the projection reads `e`, just typed, as a view: a `?x` it
/// made of a place found so.
pub fn reads(self: *Checker, e: Sexp) bool {
    return made(self, e);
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
    if (!sema.projection() or source != .list or source.list.id == 0) return;
    if (try through(self, source)) try self.projected.put(self.ctx.allocator, source.list.id, {});
}

/// Whether the source writes `e` as a view the projection made: a `?x`
/// it wrote, its place, or a `for`'s source it made read (`rewrite`).
pub fn made(self: *const Checker, e: Sexp) bool {
    return e == .list and self.projected.count() > 0 and self.projected.contains(e.list.id);
}

/// Whether place `e`, of type `ty`, is read as `?e`: a field or element
/// that is no plain data, and no view, or a slice of a value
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
    if (try copiesAlways(self, ty, self.ctx.span(e).start)) return false;
    return through(self, e);
}

/// Whether the path of `e`, a field, element, or slice, starts at a read
/// view: the first part of it on the way to its root that is a view is
/// an existing read view (`isStart`).
fn through(self: *Checker, e: Sexp) Error!bool {
    const p = ir.get(e, .object);
    const ty = self.ctx.typeOf(p) orelse return false;
    return throughFrom(self, p, ty);
}

/// `through` of `e`, whose object is typed `obj_ty`.
fn throughTyped(self: *Checker, e: Sexp, obj_ty: TypeId) Error!bool {
    return throughFrom(self, ir.get(e, .object), obj_ty);
}

/// `through` from object `p` of type `ty` toward its root: no Cell on
/// the way to the view found. A root that is no view (a name, a call)
/// ends it before a Cell is looked for.
fn throughFrom(self: *Checker, first: Sexp, first_ty: TypeId) Error!bool {
    var p = first;
    var ty = first_ty;
    var depth: u32 = 0;
    while (depth < 64) : (depth += 1) {
        if (self.isPoison(ty)) return false;
        if (isViewType(self, ty)) return !sigilBase(self, p) and try isStart(self, p, 0) and !cellBefore(self, first, first_ty, p);
        if (!p.isKind(.member) and !p.isKind(.index)) return false;
        p = ir.get(p, .object);
        ty = self.ctx.typeOf(p) orelse return false;
    }
    return false;
}

/// Whether a Cell value stands on the path from `first`, typed
/// `first_ty`, to `view`, a part of it (`throughFrom`).
fn cellBefore(self: *Checker, first: Sexp, first_ty: TypeId, view: Sexp) bool {
    var p = first;
    var ty = first_ty;
    while (!CompatCheck.sameSite(p, view)) {
        if (isCellValue(self, ty)) return true;
        p = ir.get(p, .object);
        ty = self.ctx.typeOf(p) orelse return false;
    }
    return false;
}

/// Whether `p`, a path's object, is a view of a place the source writes
/// as that path's base (`(?p).items`): the path is reported as written
/// (`ViewCheck.checkViewBases`), its hint the one `?` would give, so
/// nothing is read through it.
fn sigilBase(self: *Checker, p: Sexp) bool {
    if (!p.isKind(.read) or made(self, p)) return false;
    return ViewCheck.viewOf(self, p) != null;
}

/// Whether a value of type `ty` is a `Cell`, read through views,
/// handles, boxes, and optionals (`Cell[T]`, `*Cell[T]`, `(*Cell[T])?`):
/// the rule never reaches through one. A Cell's value is reached only
/// by its own calls; the Cell itself, reached through a read view, is a
/// read view of it, as `?r.c` is.
fn isCellValue(self: *Checker, ty: TypeId) bool {
    var t = ty;
    var n: u8 = 0;
    while (n < 16) : (n += 1) {
        const peeled = sema.unwrapAccess(self.ctx, sema.unwrapOptionals(self.ctx, t));
        if (peeled == t) break;
        t = peeled;
    }
    return sema.isCell(self.ctx, t);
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
    if (try isStart(self, h.subject, depth + 1)) return true;
    // A part the subject holds that is itself a read view is one,
    // whatever holds it (Q2): `for v in vs` of a `List[?R]`. Held, not
    // made: a call's result is a start only by its inputs (Q1), so
    // `if s.find(f) as v` over an owner `s` read bare binds for use.
    if (sema.handsOver(self.ctx, h.subject).kind != .place) return false;
    return partViews(self, h.subject);
}

/// Whether what a header binds from `subject` is a read view the
/// subject holds: its element (a List, an array, a slice) or the value
/// inside it (an optional) is typed one.
fn partViews(self: *Checker, subject: Sexp) bool {
    const ty = self.ctx.typeOf(subject) orelse return false;
    if (self.isPoison(ty)) return false;
    const peeled = sema.unwrapViews(self.ctx, ty);
    const part = switch (self.ctx.types.get(peeled)) {
        .slice => |sl| sl.elem,
        .array => |a| a.elem,
        .optional => |o| o,
        else => sema.listElem(self.ctx, peeled) orelse return false,
    };
    return isViewType(self, sema.unwrapOptionals(self.ctx, part));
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

/// `RIG_PROJECTION_VERIFY=1`: each place of `found`, what the rule
/// finds in statement `slot` as it was checked, that stands where the
/// rule writes `?x` but was left as written, is reported (`miss`): the
/// one-pass decision and the rule as the whole statement finds it must
/// agree. A place `project` made `?x` is no place there.
pub fn verify(self: *Checker, slot: *const Sexp, from: usize) Error!void {
    defer self.projections.shrinkRetainingCapacity(from);
    if (self.projections.items.len == from) return;
    try missed(self, slot.*, .nil, 0, self.projections.items[from..]);
}

fn missed(self: *Checker, node: Sexp, parent: Sexp, at: usize, found: []const Found) Error!void {
    if (node != .list) return;
    for (node.items(), 0..) |child, i| try missed(self, child, node, i, found);
    const id = node.list.id;
    if (id == 0) return;
    var hit: ?Found = null;
    for (found) |f| if (f.node == id and (hit == null or f.self)) {
        hit = f;
    };
    const f = hit orelse return;
    if (!node.isKind(.member) and !node.isKind(.index)) return;
    const kind = parent.kind() orelse {
        if (!f.self) try report(self, node, "miss");
        return;
    };
    if (f.self) {
        if (kind == .member and at == ir.slot(.member, .object)) try report(self, node, "miss-self");
        return;
    }
    switch (kind) {
        .member, .index, .inst => if (at == ir.slot(.member, .object)) return,
        .read, .write, .move, .share, .weak, .box, .drop, .gives_up, .propagate, .propagate_none, .paren, .spread, .destructure => return,
        .cap_clone, .cap_move, .cap_weak, .cap_read, .cap_write, .captures => return,
        .@"??" => if (at == ir.slot(.@"??", .left)) return,
        .set => if (at == ir.slot(.set, .target)) return,
        .@"for" => if (at == ir.slot(.@"for", .source)) {
            const mode = parent.items()[ir.slot(.@"for", .mode)];
            if (mode != .nil and !(mode == .tag and mode.tag == .iter)) return;
            try report(self, node, "miss-for");
            return;
        },
        else => {},
    }
    try report(self, node, "miss");
}

fn report(self: *Checker, node: Sexp, what: []const u8) Error!void {
    const src = self.ctx.source;
    const at = self.ctx.span(node).start;
    if (at >= src.len) return;
    const line = 1 + std.mem.count(u8, src[0..at], "\n");
    const start = if (std.mem.lastIndexOfScalar(u8, src[0..at], '\n')) |i| i + 1 else 0;
    const end = std.mem.indexOfScalarPos(u8, src, at, '\n') orelse src.len;
    std.debug.print("projection-verify: {s} {d}:{d}: {s}\n", .{ what, line, at - start + 1, std.mem.trim(u8, src[start..end], " ") });
}

/// A place the projection reads as a view, or a call's result that views
/// one, where a value of its own is expected (`String`, not `?String`):
/// a clone is the way out, never a view (Q11), and for a type with no
/// clone (`random.Random`) there is none to offer. True when reported.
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
    if (try hasNoClone(self, inner)) {
        try self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; `{s}` is reached through a read view, so it is one, and a `{s}` has no clone", .{ try self.tyName(expected), try self.tyName(actual), shown, try self.tyName(inner) });
        return true;
    }
    try self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; `{s}` is reached through a read view, so it is one: write `+{s}` to clone it", .{ try self.tyName(expected), try self.tyName(actual), shown, shown });
    return true;
}

/// Whether `+` clones no `ty`: it has no clone, or it holds a type parameter
/// or an associated type whose bounds give none.
fn hasNoClone(self: *Checker, ty: TypeId) Error!bool {
    return sema.cloneable(self.ctx, ty) == .no or try sema.lacks(self.ctx, ty, .Clone) != null;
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
    if (try hasNoClone(self, inner)) return try self.ctx.arena.allocator().print("`{s}` is reached through a read view, so it is one, and a `{s}` has no clone", .{ shown, try self.tyName(inner) });
    return try self.ctx.arena.allocator().print("`{s}` is reached through a read view, so it is one: write `+{s}` to clone it", .{ shown, shown });
}

/// `e`, a `?x` of type `ty`: with `RIG_PROJECTION_STATS=1`, printed when
/// the source writes its `?` and the projection would read `x` so
/// without it, where it stands (`redundant`) (a count of the marks it makes redundant; nothing else
/// changes). A statement checked again prints again: the count is of
/// distinct places.
pub fn noteWritten(self: *Checker, e: Sexp, ty: TypeId) Error!TypeId {
    if (!sema.projection_stats or made(self, e)) return ty;
    const at = self.ctx.span(e).start;
    if (at >= self.ctx.source.len or self.ctx.source[at] != '?') return ty;
    const operand = ir.Read.operand(e);
    if (operand != .list or operand.list.id == 0) return ty;
    const place_ty = self.ctx.typeOf(operand) orelse return ty;
    if (!try redundant(self, e, operand, place_ty)) return ty;
    const src = self.ctx.source;
    const line = 1 + std.mem.count(u8, src[0..at], "\n");
    const start = if (std.mem.lastIndexOfScalar(u8, src[0..at], '\n')) |i| i + 1 else 0;
    const end = std.mem.indexOfScalarPos(u8, src, at, '\n') orelse src.len;
    std.debug.print("projection: redundant ? {d}:{d}:{d}: {s}\n", .{ src.len, line, at - start + 1, std.mem.trim(u8, src[start..end], " ") });
    return ty;
}

/// Whether `read`, a written `?x` of place `operand` (typed `ty`), is
/// one the projection makes redundant: `x` written bare where `?x`
/// stands is a place it reads as `?x` there, as `place` and `decide`
/// find it. A closure's capture, a path's object, and a header's subject
/// a made value holds are left as written, so their `?` is not.
fn redundant(self: *Checker, read: Sexp, operand: Sexp, ty: TypeId) Error!bool {
    const root = self.stmt_root orelse return false;
    if (!try projectable(self, operand, ty)) return false;
    if (self.header_subjects.contains(read.list.id) and heldByMade(self, operand)) return false;
    if (self.expect.held_base != .nil and CompatCheck.sameSite(sema.pathRoot(operand), self.expect.held_base)) return false;
    const a = locate(root, .nil, 0, .nil, 0, read.list.ptr, 0) orelse return false;
    return switch (contextOf(self, a)) {
        .skip => false,
        .value, .for_source => true,
        .receiver => |method| !isCellValue(self, ty) and (try selfMode(self, ty, method)) == .read,
    };
}

/// A `?` written over a value that is one of its parts, or over a field,
/// element, or method call of one, is a `?` on each part it may give:
/// `?(a if c else b).name` is `?(?a if c else ?b).name`, and an arm's
/// value of a `match` takes it as an `if`'s branch does. One `?` says
/// read for every way the value may come, so each of those values is
/// viewed where it is and the view loans them all. Made here, before the
/// operand is checked, so each part is typed as its view. Only where a
/// part is held by a name or is a part of one: a branch of values made
/// there is a temporary, viewed as it is. A part already a view, a jump,
/// `none`, a type's or module's name, and a function are left as written;
/// so is the result `catch` or `e!` takes, a call's value. The parts of
/// `??` and `e?` are reached too: `?(o ?? d)` is `?o ?? ?d`, and `?(o?)`
/// is `(?o)?`, since unwrapping through a read view is a read
/// (`ExprCheck.unwrapThrough`). `kind` is the view's: a write view takes
/// its `!` on each branch as written.
pub fn distribute(self: *Checker, operand: Sexp, kind: Checker.ViewKind) Error!void {
    if (!sema.projection() or kind != .read or operand != .list) return;
    const root = branchRoot(operand);
    if (root == .nil or made(self, operand)) return;
    try spread(self, root, true, false);
}

/// Whether `e` is a sigil written before a block `if`, `match`, or
/// `loop` (`rig.Parser.Mark.block_sigil`).
pub fn blockSigil(self: *const Checker, e: Sexp) bool {
    const p = self.ctx.parser orelse return false;
    return p.marked(.block_sigil, e);
}

/// `?J` of a block form `J` (`?match n`, `?if c`, `?loop`) is `J` with
/// a `?` on each leaf (CORE §8), as though written so: each is viewed
/// where it is, a value made there too, and `J` is checked. The
/// statement is then checked again as `J` alone
/// (`Checker.dropBlockSigils`), so the loan and keep checks, the
/// ownership checker, and emit see the per-leaf program and no other.
/// A check that is not the statement's own (a quiet one) only learns
/// `J`'s type.
pub fn synthBlockView(self: *Checker, e: Sexp) Error!TypeId {
    const block = ir.Read.operand(e);
    try spread(self, block, true, true);
    if (self.rewrites_open > 0 and self.ctx.quiet == 0 and self.tentative == 0) try self.block_views.append(self.ctx.allocator, e.list.id);
    const ty = try PatternCheck.synthExpr(self, block);
    try spreadResults(self, block);
    return ty;
}

/// `<J` and `!J` of a block form `J`, rejected: each changes its source,
/// so it is written on each leaf a name holds, which the message names.
pub fn rejectBlockSigil(self: *Checker, e: Sexp) Error!TypeId {
    const a = self.ctx.arena.allocator();
    const block = ir.get(e, .operand);
    const sigil: u8 = if (e.isKind(.move)) '<' else '!';
    const text = CallCheck.sourceText(self, block);
    const head = std.mem.trimEnd(u8, text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], " :");
    const part = if (block.isKind(.match)) "arm" else if (block.isKind(.@"if")) "branch" else "`break`";
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, block, &leaves);
    var each: std.ArrayList([]const u8) = .empty;
    next: for (leaves.items) |leaf| {
        if (partKind(self, leaf) != .held) continue;
        const shown = try a.print("`{c}{s}`", .{ sigil, CallCheck.sourceText(self, leaf) });
        for (each.items) |seen| if (std.mem.eql(u8, seen, shown)) continue :next;
        try each.append(a, shown);
    }
    const does = if (sigil == '<') "moves" else "changes";
    const what = if (sigil == '<') "value" else "source";
    if (each.items.len == 0) {
        try self.errAt(e, "`{c}` before `{s}` {s} each {s}'s {s}, and none is a name's: drop the `{c}`", .{ sigil, head, does, part, what, sigil });
    } else {
        try self.errAt(e, "`{c}` before `{s}` {s} each {s}'s {s}: write it on each {s}, {s}", .{ sigil, head, does, part, what, part, try std.mem.join(a, " and ", each.items) });
    }
    try readsOf(self, block, PatternCheck.synthExpr);
    return self.t().invalid_id;
}

/// `block`, whose sigil was rejected, checked (`check`) quietly, only for
/// the names it reads, so none is reported as never read: what else it
/// reports waits until the sigil is mended.
pub fn readsOf(self: *Checker, block: Sexp, comptime check: anytype) Error!void {
    var names: std.ArrayList(Use) = .empty;
    defer names.deinit(self.ctx.allocator);
    const before = self.ctx.symbols.items.len;
    const m = FlowCheck.beginQuiet(self);
    _ = try check(self, block);
    try usesIn(self, block, before, &names);
    _ = try FlowCheck.endQuiet(self, m);
    for (names.items) |n| try self.ctx.recordName(n.leaf, n.sym);
}

const Use = struct { leaf: Sexp, sym: sema.SymbolId };

/// Each name in `e` of a symbol declared before number `end`.
fn usesIn(self: *Checker, e: Sexp, end: usize, out: *std.ArrayList(Use)) Error!void {
    if (e == .src) {
        if (self.ctx.symbolOf(e)) |sym| if (sym < end) try out.append(self.ctx.allocator, .{ .leaf = e, .sym = sym });
    } else if (e == .list) for (e.items()) |c| try usesIn(self, c, end, out);
}

/// A branch given bare where a read view goes, `ln(a if c else b)` with
/// `ln(s: ?String)`, is `ln(?a if c else ?b)`, as a bare name there is
/// `ln(?a)`: each part is viewed for the call (a `?T` of a `T` that
/// does not copy, or a `?String`). The `?`s are not written,
/// so a result kept that may view the argument still asks for them, as
/// for a bare owner (`id(a)`: "write `id(?a)`"). Each argument in
/// `values` whose parameter in `params` is a read view, before it is
/// checked.
pub fn distributeArgs(self: *Checker, values: []const Sexp, params: []const TypeId) Error!void {
    if (!sema.projection()) return;
    for (values, params) |v, param| {
        if (!spreads(v) or v.list.id == 0) continue;
        // A view of plain data takes a branch of it as a copy, as today.
        if (self.isPoison(param)) continue;
        switch (self.ctx.types.get(param)) {
            .string_view => {},
            .read_view => |inner| if (try copiesAlways(self, inner, self.ctx.span(v).start)) continue,
            else => continue,
        }
        // Typed already (a generic call's inference): left as it is,
        // unless its leaves met as a view (`BuiltinCheck.viewMeet`).
        if (self.ctx.typeOf(v) != null) continue;
        if (self.arg_types.get(v.list.id)) |found| if (!isViewType(self, found.ty)) continue;
        try spread(self, v, false, false);
    }
}

/// A join used as a value where its context gives no type (`a if c else
/// b`, a `match`, a `loop`'s `break` values) whose leaves meet only as a
/// read view (`BuiltinCheck.viewMeet`: an owner beside a view of its
/// value, a value made there beside a view, text beside a literal): each
/// leaf a name holds or the statement makes is read where it stands, as
/// `?` there reads it, with no `?` written (`bare_parts`). Used, the join
/// needs no mark; kept, it asks for one (M1). A quiet check learns
/// whether they meet so, made only where one leaf may be a view and
/// another an owner (`mayMeet`); before `node` is checked. For a
/// fallback's join (`viewHeldFallback`); one checked by its own form
/// learns it from that check (`checkJoin`).
pub fn meetJoin(self: *Checker, node: Sexp) Error!void {
    if (self.ctx.quiet != 0 or self.tentative != 0) return;
    if (!try meetsAsView(self, node)) return;
    if (try literalsOwned(self, node)) return;
    try spread(self, node, false, true);
}

/// `check(args)` of join `node`, used as a value where its context gives
/// no type (`a if c else b`, a `match`, a `loop`'s `break` values), as
/// `meetJoin` then `check` would: checked once, and only where two of
/// its leaves met as a read view (`BuiltinCheck.unify`, where
/// "incompatible types" would be), what that check recorded is taken
/// back, each leaf is viewed (or its literals made `String`s), and it is
/// checked again. A join whose leaves meet as a value is checked once.
pub fn checkJoin(self: *Checker, node: Sexp, comptime check: anytype, args: anytype) Error!TypeId {
    if (self.ctx.quiet != 0 or self.tentative != 0 or !sema.projection() or node != .list or node.list.id == 0 or !try mayMeet(self, node)) return @call(.auto, check, args);
    const outer = self.join_meets;
    const before = self.recorded();
    const quiet_meets = self.view_meets;
    self.join_meets = .{ .open = true };
    const first = @call(.auto, check, args) catch |err| {
        self.join_meets = outer;
        return err;
    };
    const seen = self.join_meets.seen or self.view_meets != quiet_meets;
    // A join around this one would have met where this one did.
    self.join_meets = .{ .open = outer.open, .seen = outer.seen or seen };
    if (!seen) {
        self.ctx.commit(before.mark);
        return first;
    }
    try self.takeBack(before);
    if (!try literalsOwned(self, node)) try spread(self, node, false, true);
    // Checked again as it is now: a meet left is the error it was.
    const again = self.join_meets;
    self.join_meets = .{};
    defer self.join_meets = again;
    return @call(.auto, check, args);
}

/// A join of `String`s made there and string literals, with no leaf
/// that views or names a place, is text of its own: each literal is
/// made a `String` where it stands (`ViewCheck.ownedString`), so
/// `mk() if c else "lit"` is a `String`, as `mk_opt() ?? "none"` is.
fn literalsOwned(self: *Checker, node: Sexp) Error!bool {
    if (self.rewrites_open == 0) return false;
    var lits: std.ArrayList(Sexp) = .empty;
    defer lits.deinit(self.ctx.allocator);
    if (!try textOfItsOwn(self, node, &lits)) return false;
    for (lits.items) |lit| _ = try ViewCheck.ownedString(self, lit, self.t().string_id);
    return true;
}

/// Whether join `node` is made `String`s and string literals, with no
/// leaf that views or names a place, and at least one literal: text of
/// its own (`literalsOwned`), a `String` wherever it stands, the
/// fallback of a `??` or `catch` too. Its literals go in `lits`.
pub fn textOfItsOwn(self: *Checker, node: Sexp, lits: *std.ArrayList(Sexp)) Error!bool {
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, node, &leaves);
    if (leaves.items.len < 2) return false;
    // The literals and the leaves' kinds first, by their spelling: only
    // a join with a literal and no place has its made leaves checked.
    for (leaves.items) |leaf| {
        if (leaf == .src and sema.isStringLiteralText(self.text(leaf))) try lits.append(self.ctx.allocator, leaf);
    }
    if (lits.items.len == 0) return false;
    var owned: std.ArrayList(Sexp) = .empty;
    defer owned.deinit(self.ctx.allocator);
    for (leaves.items) |leaf| {
        if (leaf == .src and (sema.isStringLiteralText(self.text(leaf)) or std.mem.eql(u8, self.text(leaf), "none"))) continue;
        if (NeverCheck.callsNever(self, leaf)) continue;
        switch (sema.handsOver(self.ctx, leaf).kind) {
            .jump => continue,
            .made => if (leaf == .src) return false,
            else => return false,
        }
        try owned.append(self.ctx.allocator, leaf);
    }
    for (owned.items) |leaf| if (try FlowCheck.synthQuiet(self, leaf) != self.t().string_id) return false;
    return true;
}

/// Whether the leaves of join `node` meet only as a read view
/// (`BuiltinCheck.viewMeet`), which a quiet check learns.
pub fn meetsAsView(self: *Checker, node: Sexp) Error!bool {
    if (!sema.projection() or node != .list or node.list.id == 0) return false;
    if (!try mayMeet(self, node)) return false;
    const before = self.view_meets;
    _ = try FlowCheck.synthQuiet(self, node);
    return self.view_meets != before;
}

/// Whether the leaves of join `node` may meet as a read view: one may be
/// a view (a `?x` or `!x`, text, a call, or a name or path from a name
/// whose type is a view or not known yet), and another an owner (a value
/// made there, a name whose type is not a view, a path from a name but one
/// of text, or a `!String`, which meets a `?String` as a `String` does).
/// By the names' types alone, before the join is checked.
fn mayMeet(self: *Checker, node: Sexp) Error!bool {
    const Leaves = struct {
        c: *Checker,
        view: bool = false,
        owner: bool = false,
        /// How many leaves may be a view or an owner: two meet, never
        /// one alone (`f() if c else 0`).
        some: u32 = 0,
        pub fn leaf(v: *@This(), s: *Sexp, via: ?sema.ValuePart.Via) Error!void {
            _ = via;
            var one: @This() = .{ .c = v.c };
            try one.see(s.*);
            if (one.view or one.owner) v.some += 1;
            v.view = v.view or one.view;
            v.owner = v.owner or one.owner;
        }
        /// What call `e` gives, by its callee's declaration: a value
        /// that copies, a value of its own (a type's constructor, a
        /// function whose result holds no view), a view, or not known
        /// (a generic result, a method, a function value).
        fn gives(v: *@This(), e: Sexp) enum { scalar, owner, view, unknown } {
            const callee = ir.Call.callee(e);
            if (callee != .src) return .unknown;
            const ctx = v.c.ctx;
            const id = ctx.symbolOf(callee) orelse CallCheck.lookupQuiet(v.c, callee) orelse
                return if (std.mem.eql(u8, v.c.text(callee), "String")) .owner else .unknown;
            const sym = ctx.symbols.items[id];
            const ty = switch (sym.kind) {
                .nominal_type, .type_alias => sym.ty,
                .function => switch (ctx.types.get(sym.ty)) {
                    .function => |f| if (sema.isGenericFn(ctx, f) or sema.containsTypeVar(ctx, f.returns)) return .unknown else f.returns,
                    else => return .unknown,
                },
                else => return .unknown,
            };
            if (ty == v.c.t().unknown_id or v.c.isPoison(ty)) return .unknown;
            if (sema.givesView(ctx, ty)) return .view;
            if (sema.copies(ctx, ty) == .yes) return .scalar;
            return .owner;
        }
        fn see(v: *@This(), e: Sexp) Error!void {
            // A chain's own values are no leaves the program wrote.
            if (rig.isHiddenLeaf(sema.pathRoot(e))) return;
            if (e.isKind(.read) or e.isKind(.write)) {
                v.view = true;
                return;
            }
            if (e == .src and sema.isStringLiteralText(v.c.text(e))) {
                v.view = true;
                return;
            }
            if (NeverCheck.callsNever(v.c, e)) return;
            switch (sema.handsOver(v.c.ctx, e).kind) {
                .jump, .none, .branches => {},
                .view => v.view = true,
                .made => {
                    if (e == .src or e.isKind(.neg)) return;
                    v.owner = true;
                    if (e.isKind(.call)) switch (v.gives(e)) {
                        .scalar => v.owner = false,
                        .owner => {},
                        .view, .unknown => v.view = true,
                    };
                },
                .place, .part_of_made => {
                    const root = sema.pathRoot(e);
                    // Not checked yet, a name is looked up as its check would.
                    const sym = v.c.ctx.symbolOf(root) orelse (if (root == .src) CallCheck.lookupQuiet(v.c, root) else null);
                    // One of no type known yet may be either.
                    const ty = if (sym) |id| v.c.ctx.symbols.items[id].ty else v.c.t().unknown_id;
                    if (ty == v.c.t().unknown_id or v.c.isPoison(ty)) {
                        v.view = true;
                        v.owner = true;
                        return;
                    }
                    switch (v.c.ctx.types.get(ty)) {
                        .read_view, .write_view => |inner| {
                            v.view = true;
                            // A part of what it views may be an owner.
                            if (e != .src or inner == v.c.t().string_id) v.owner = true;
                        },
                        .string_view, .static => v.view = true,
                        else => {
                            // A value that copies, and every part of it, meets nothing as a view.
                            if (sema.copies(v.c.ctx, ty) == .yes) return;
                            v.owner = true;
                            // A part of an owner may be a view it holds.
                            if (e != .src) v.view = true;
                        },
                    }
                },
            }
        }
    };
    var leaves: Leaves = .{ .c = self };
    var at = node;
    try sema.eachYieldedLeaf(self.ctx.allocator, self.ctx.source, &at, null, &leaves);
    return leaves.view and leaves.owner and leaves.some >= 2;
}

/// The `?` on each part of `root` (`distribute`): `written` when the
/// program wrote it over the branch, so it counts as written there. The
/// parts are the leaves the loan and keep checks see (`sema.eachYieldedLeaf`).
/// With `made_alone`, the `?` is a block form's, which goes: they are
/// viewed where only made ones are (`meetJoin`), too, and each `?` is as
/// one written on its part (`Checker.writtenRead`).
fn spread(self: *Checker, root: Sexp, written: bool, made_alone: bool) Error!void {
    const Parts = struct {
        c: *Checker,
        slots: std.ArrayList(*Sexp) = .empty,
        unwraps: std.ArrayList(Sexp) = .empty,
        held: bool = false,
        /// The `?` is a block form's.
        block: bool,
        pub fn join(v: *@This(), node: Sexp) Error!void {
            if (node.isKind(.@"??") or node.isKind(.propagate_none)) try v.unwraps.append(v.c.ctx.allocator, node);
        }
        pub fn leaf(v: *@This(), s: *Sexp, via: ?sema.ValuePart.Via) Error!void {
            // A result `catch` or `e!` takes is a call's value: no `?` goes on it.
            const kind = if (!sema.spreadsTo(via)) .keep else partKind(v.c, s.*);
            if (kind == .keep) return;
            if (kind == .held) v.held = true;
            try v.slots.append(v.c.ctx.allocator, s);
        }
    };
    var parts: Parts = .{ .c = self, .block = written and made_alone };
    defer parts.slots.deinit(self.ctx.allocator);
    defer parts.unwraps.deinit(self.ctx.allocator);
    var at = root;
    try sema.eachYieldedLeaf(self.ctx.allocator, self.ctx.source, &at, null, &parts);
    if (!parts.held and !(made_alone and parts.slots.items.len > 0)) return;
    if (written) for (parts.unwraps.items) |u| if (u.list.id != 0) try self.viewed_unwraps.put(self.ctx.allocator, u.list.id, {});
    const p = self.ctx.parser orelse return;
    for (parts.slots.items) |s| {
        var read = try p.base.newNode(.read, &.{s.*}, p.span(s.*));
        s.* = read;
        // `?x.f()` is a `?` on `x`, a method's self, so a block's `?` is
        // too; a module's or a type's function has none.
        if (parts.block and !calledOnNoValue(self, chainHead(ir.Read.operand(read)))) {
            s.* = try p.selfSigil(read);
            read = chainHead(s.*);
        }
        if (written) {
            try self.projected.put(self.ctx.allocator, read.list.id, {});
            if (made_alone) try p.mark(.leaf_viewed, read);
        } else try self.bare_parts.put(self.ctx.allocator, read.list.id, {});
    }
}

/// A block's `?` on each `e catch h` and `e!` that gives no view, whole,
/// as `?(e catch h)` puts it: no `?` goes on the result it takes
/// (`sema.spreadsTo`), so `spread` left it a value made there that nothing
/// views. `block` was just checked, so each has its type. A
/// method's `x.f()!` is not one: a `?` before it is on `x`.
fn spreadResults(self: *Checker, block: Sexp) Error!void {
    const Results = struct {
        c: *Checker,
        slots: std.ArrayList(*Sexp) = .empty,
        pub fn whole(v: *@This(), e: Sexp) bool {
            if (!e.isKind(.@"catch") and !e.isKind(.propagate)) return false;
            const ty = v.c.ctx.typeOf(e) orelse return false;
            if (v.c.isPoison(ty) or sema.givesView(v.c.ctx, ty)) return false;
            if (e.isKind(.@"catch")) return true;
            const call = ir.get(e, .value);
            return !(call.isKind(.call) and ir.Call.callee(call).isKind(.member)) or calledOnNoValue(v.c, chainHead(call));
        }
        pub fn leaf(v: *@This(), s: *Sexp, _: ?sema.ValuePart.Via) Error!void {
            if (v.whole(s.*)) try v.slots.append(v.c.ctx.allocator, s);
        }
    };
    var results: Results = .{ .c = self };
    defer results.slots.deinit(self.ctx.allocator);
    var at = block;
    try sema.eachYieldedLeaf(self.ctx.allocator, self.ctx.source, &at, null, &results);
    const p = self.ctx.parser orelse return;
    for (results.slots.items) |s| {
        const read = try p.base.newNode(.read, &.{s.*}, p.span(s.*));
        s.* = read;
        try self.projected.put(self.ctx.allocator, read.list.id, {});
        try p.mark(.leaf_viewed, read);
    }
}

/// What a chain of calls and paths starts at: `x` of `x.f().name`, the
/// `(read x)` of `(?x).f().name` (`Parser.selfSigil`'s), or `e` itself.
fn chainHead(e: Sexp) Sexp {
    var at = e;
    while (true) at = switch (at.kind() orelse return at) {
        .propagate, .propagate_none => ir.get(at, .value),
        .member, .index, .inst => ir.get(at, .object),
        .call => ir.Call.callee(at),
        else => return at,
    };
}

/// The value that is one of its parts (`a if c else b`, a `match`, and
/// where the `?` is written, `a ?? b`, `e catch h`, `e?`) a view of
/// `operand` views, or a field, element, or method call of one does;
/// `.nil` for none.
fn branchRoot(operand: Sexp) Sexp {
    var e = operand;
    while (true) {
        if (e.isKind(.member) or e.isKind(.index)) {
            e = ir.get(e, .object);
        } else if (e.isKind(.call) and ir.Call.callee(e).isKind(.member)) {
            e = ir.Member.object(ir.Call.callee(e));
        } else break;
    }
    return if (spreads(e) or e.isKind(.@"??") or e.isKind(.@"catch") or e.isKind(.propagate_none)) e else .nil;
}

/// Whether a `?` over `e` goes on to its parts: an `if` with an `else`,
/// or a `match`.
pub fn spreads(e: Sexp) bool {
    if (e.isKind(.match)) return true;
    return e.isKind(.@"if") and ir.If.@"else"(e) != .nil;
}

/// What a part a `?` goes on to is: a value a name holds, or a part of
/// one (`held`); a value made there (`made`), which takes the `?` too
/// where another part does; or what keeps its spelling (`keep`).
fn partKind(self: *Checker, part: Sexp) enum { held, made, keep } {
    if (part.isKind(.read) or part.isKind(.write)) return .keep;
    // A chain's consumer is a call the program wrote, rewritten into a
    // loop whose values are the compiler's own names: a `?` over it is
    // the call's, as `?ps.min_by(f)` writes it, never one on those names.
    if (rig.isHiddenLeaf(sema.pathRoot(part))) return .keep;
    if (part == .src and std.mem.eql(u8, self.text(part), "none")) return .keep;
    // A call that never returns ends its path, as `return` does: no leaf.
    if (NeverCheck.callsNever(self, part)) return .keep;
    switch (sema.handsOver(self.ctx, part).kind) {
        .jump, .none, .view => return .keep,
        .made => return .made,
        // A branching value is walked to its leaves (`spread`).
        .branches => return .keep,
        .place, .part_of_made => {},
    }
    if (namesNoValue(self, sema.pathRoot(part))) return .keep;
    return .held;
}

/// Whether `head`, what a chain of calls starts at, is a module or a type
/// (`P.of(x)`), a built-in one too, not a value. Not checked yet, a name
/// is looked up as its check would.
fn calledOnNoValue(self: *Checker, head: Sexp) bool {
    if (head != .src) return false;
    const text = self.text(head);
    if (sema.isStringLiteralText(text) or sema.isLiteralLeafText(text)) return false;
    if (self.ctx.symbolOf(head) != null) return namesNoValue(self, head);
    const sym = CallCheck.lookupQuiet(self, head) orelse return true;
    return kindNamesNoValue(self.ctx.symbols.items[sym].kind);
}

/// Whether `root`, the name a path starts at, is a module's, a type's, or
/// a function's, no value's.
fn namesNoValue(self: *Checker, root: Sexp) bool {
    const sym = self.ctx.symbolOf(root) orelse return false;
    return kindNamesNoValue(self.ctx.symbols.items[sym].kind);
}

fn kindNamesNoValue(kind: sema.SymbolKind) bool {
    return switch (kind) {
        .type_alias, .generic_type, .nominal_type, .module, .api, .function, .@"extern" => true,
        else => false,
    };
}

/// Whether `leaf`, a value a branch may give, is a read view already
/// (its type, or what `??` or `e?` unwraps of it, is one): a view of the
/// branch, or of a part of it, then views what that view does, not a
/// copy of a value a name holds, as `?a` of a `?R` is `a`.
pub fn viewLeaf(self: *Checker, leaf: Sexp) bool {
    if (!sema.projection()) return false;
    const ty = self.ctx.typeOf(leaf) orelse return false;
    if (self.isPoison(ty)) return false;
    const viewed = sema.unwrapOptionals(self.ctx, ty);
    return self.ctx.types.get(viewed) == .static or isViewType(self, viewed);
}

/// The parts of `arg`, a branch given bare where a read view goes, that
/// it views with no `?` written (`distributeArgs`), appended to `out`.
pub fn bareParts(self: *Checker, arg: Sexp, out: *std.ArrayList(Sexp)) Error!void {
    if (self.bare_parts.count() == 0 or !spreads(arg)) return;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, arg, &leaves);
    for (leaves.items) |leaf| if (leaf == .list and self.bare_parts.contains(leaf.list.id)) try out.append(self.ctx.allocator, ir.Read.operand(leaf));
}
