//! Typecheck's views: read and write views and the loans they make,
//! temporaries, erasure, kept views, view bases, and checking a value
//! against an expected type.

const std = @import("std");
const stable = @import("../stable.zig");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const diag = @import("../diag.zig");
const fixits = @import("../fixits.zig");
const sema = @import("../sema.zig");
const arith = @import("../arith.zig");
const Wide = sema.Wide;
const resolve = @import("../resolve.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;
const SymbolRef = sema.SymbolRef;
const TypeId = sema.TypeId;
const Type = sema.Type;
const Field = sema.Field;
const SelfMode = sema.SelfMode;
const TypeSubst = sema.TypeSubst;
const Requirement = sema.Requirement;
const Error = std.mem.Allocator.Error;
const srcPos = sema.srcPos;
const tc = @import("../typecheck.zig");
const Checker = tc.Checker;
const ApiCheck = @import("apis.zig");
const CompatCheck = @import("compat.zig");
const GenericCheck = @import("generics.zig");
const BuiltinCheck = @import("builtins.zig");
const CallCheck = @import("calls.zig");
const ClosureCheck = @import("closures.zig");
const ExprCheck = @import("expr.zig");
const FlowCheck = @import("flow.zig");
const NeverCheck = @import("never.zig");
const PatternCheck = @import("patterns.zig");
const StdFormCheck = @import("stdforms.zig");
const StmtCheck = @import("stmt.zig");
const Projection = @import("projection.zig");

/// What `!x`, `e`, puts on `x`, given the view it makes (Core §4): a
/// read loan when that is a write view of a value that changes by a
/// marked call (`sema.loanOfView`), a write loan otherwise. A
/// method's self reached through a handle is the value the handle
/// holds, which the method is called on; a handle viewed where a view
/// of its value goes is decided again there (`viewByRows`).
pub fn recordLoan(self: *Checker, e: Sexp, view: TypeId) Error!void {
    var viewed = switch (self.ctx.types.get(view)) {
        .write_view => |base| base,
        else => return self.ctx.record(.loans, e, .write),
    };
    if (CompatCheck.sameNode(e, self.expect.self_obj)) switch (self.ctx.types.get(viewed)) {
        .shared => |inner| viewed = inner,
        else => {},
    };
    try self.ctx.record(.loans, e, sema.loanOfView(self.ctx, viewed));
}

pub fn makeViewOf(self: *Checker, e: Sexp, kind: Checker.ViewKind) Error!TypeId {
    const operand = ir.get(e, .operand);
    if (sema.projection()) try Projection.distribute(self, operand, kind);
    try recordUse(self, operand, .view);
    const saved_in_place = self.expect.in_place;
    defer self.expect.in_place = saved_in_place;
    self.expect.in_place = operand;
    // A sigil's operand is read as written, never as `?x`.
    const saved_path_object = self.expect.path_object;
    defer self.expect.path_object = saved_path_object;
    self.expect.path_object = operand;
    if (rig.isRangeIndex(operand)) {
        return viewSlice(self, operand, kind);
    }
    const saved_use = self.expect.index_use;
    defer self.expect.index_use = saved_use;
    if (operand.isKind(.index)) self.expect.index_use = .{ .at = operand, .form = if (kind == .write) .write_view else .read };
    const saved_outer = self.expect.outer_write;
    defer self.expect.outer_write = saved_outer;
    if (kind == .write and operand.isKind(.call)) self.expect.outer_write = operand;
    // A viewed temporary lives until its statement ends, which drops
    // it; the ownership checker keeps a view of it from outliving
    // the statement.
    var inner = if (!hands(self, operand).hasStorage())
        try PatternCheck.synthExpr(self, operand)
    else
        try synthOperand(self, operand);
    if (self.isPoison(inner)) return inner;
    // A literal is static data (`?0` views a constant): a view of one
    // views a value of its own type, which a branch joins with others.
    if (kind == .read and inner == self.t().int_literal_id) {
        try defaultIntLiteral(self, operand);
        inner = self.t().int_id;
    } else if (kind == .read and inner == self.t().float_literal_id) {
        try recordLiteralType(self, operand, self.t().float_id);
        inner = self.t().float_id;
    }
    if (try StdFormCheck.rejectLane(self, operand, if (kind == .write) .write_viewed else .read_viewed)) return self.t().invalid_id;
    // A branch is a value, never a place: viewed only where it is made.
    if (!try viewsBranch(self, operand, .nil, kind)) return self.t().invalid_id;
    // `?!x` only reads what `!x` views.
    if (kind == .read and try writeViewRead(self, operand, inner, .read_view_of_write)) return self.t().invalid_id;
    // `e.text` is a name the enum's type holds, no part of `e`: there
    // is nothing of `e` to view.
    if (kind == .read and self.ctx.isEnumText(operand)) {
        try self.errAt(e, "`{s}` is a variant's name, a `Static`, not a part of the value to view; pass it as it is: `{s}`", .{ CallCheck.sourceText(self, operand), CallCheck.sourceText(self, operand) });
        return self.t().invalid_id;
    }
    const place = StmtCheck.placeOf(self, operand);
    if (place.cell_list_elem != null) {
        try self.errAt(operand, "cannot make a view of an element of a Cell's List: the cell may change while the view lives; copy the element out with `c[i]`", .{});
        return self.t().invalid_id;
    }
    // `?f` of a stack closure passes it as a callable view.
    if (closureBinding(self, operand)) {
        if (kind == .read) return sema.callableOfFn(self.ctx, inner);
        try self.errAt(e, "a call never changes what a closure captures, so a closure is passed as a read view: write `?{s}`", .{CallCheck.sourceText(self, operand)});
        return self.t().invalid_id;
    }
    // Anywhere but where a `!Bool` is expected, `!flag` is read as
    // a `Bool`: the habit of `!` as negation.
    if (kind == .write and CompatCheck.readValue(self.ctx, inner) == self.t().bool_id and !CompatCheck.sameNode(e, self.expect.viewed_write)) {
        try self.errAt(e, "`!` makes a write view; use `not` for negation (a `Bool` gets a write view only where a `!Bool` is expected: `f(!flag)`)", .{});
        return self.t().invalid_id;
    }
    // A constant lives for the whole program and never changes.
    if (kind == .write and try isConstant(self, operand)) {
        try self.errAt(operand, "cannot change constant `{s}`: it lives for the whole program and never changes; bind its value to a name first", .{CallCheck.sourceText(self, operand)});
        return self.t().invalid_id;
    }
    // `![]T` is a writable slice, which a read-only `[]T` cannot give.
    if (kind == .write and self.ctx.types.get(inner) == .slice) {
        try self.errAt(operand, "cannot make a write view of a `{s}`: its elements are read-only; take a writable slice of the array or List it views with `!xs[a..b]`", .{try self.tyName(inner)});
        return self.t().invalid_id;
    }
    if (kind == .write and inner == self.t().string_view_id) {
        try self.errAt(operand, "cannot make a write view of `{s}`: it holds a read view of text, `?String`, which is pointed at other text by assigning to it; to change text in place, hold a `String`", .{CallCheck.sourceText(self, operand)});
        return self.t().invalid_id;
    }
    if (kind == .write and self.ctx.types.get(inner) == .read_view) {
        // The name was bound to a kept join M1 reported: the write view
        // is that one mistake, and its fix is M1's (`set(!k)`).
        if (place.sym) |sym| if (self.ctx.m1_kept.contains(sym)) return self.t().invalid_id;
        const handle_hint: []const u8 = if (StmtCheck.viewsHandle(self, place)) "; take a write view, or share a handle of your own with `+h`" else "";
        try self.errAt(operand, "cannot make a write view through a read view `{s}`{s}{s}", .{ try self.tyName(inner), try PatternCheck.readMatchHint(self, place.sym), handle_hint });
        return self.t().invalid_id;
    }
    // Where only the binding may not be written, the view keeps its
    // type, so what it is passed to is checked too.
    if (kind == .write and !try StmtCheck.requireAccess(self, place, .write_viewed, operand) and (place.blocked != null or place.root == .temporary)) return self.t().invalid_id;
    // A number literal, negated too (`?-1`), or a value each of whose
    // leaves is one (`?(1 if c else -2)`), is a constant: no
    // statement's temporary holds it (Core sentence 7).
    if (kind == .read and !numberLiterals(self, operand)) try checkReadView(self, operand);
    if (kind == .write and !try checkWriteView(self, operand)) return self.t().invalid_id;
    // `!c` views the handle itself, which a callee may point elsewhere,
    // only where `c` may be written (`handleWritable`, the one fact
    // `requireAccess` decides). Anywhere else, and as a self never
    // matters, it views what the handle holds: that value's write view.
    if (kind == .write and StmtCheck.viewsHandle(self, place) and !CompatCheck.sameNode(e, self.expect.self_obj) and !try StmtCheck.handleWritable(self, place, operand)) {
        const handle = sema.unwrapViews(self.ctx, inner);
        const view = try self.ctx.intern(.{ .write_view = self.ctx.types.get(handle).shared });
        if (sema.viewAs(self.ctx, handle, .write, view)) |made| try self.ctx.recordView(e, made);
        return view;
    }
    switch (self.ctx.types.get(inner)) {
        // (A write view of a `?T` was rejected above.)
        .read_view => return inner,
        .write_view => |base| {
            if (kind == .write) return inner;
            const view = try readViewOf(self, e, base);
            // A `!{Shape}` gives its `?{Shape}`, a value of another Zig
            // type (`rig.ApiView`), by the view table's `read_only` row.
            if (sema.apiObject(self.ctx, base) != null) if (sema.viewAs(self.ctx, base, .write, view)) |made| try self.ctx.recordView(e, made);
            return view;
        },
        else => {},
    }
    return if (kind == .read) readViewOf(self, e, inner) else self.ctx.intern(.{ .write_view = inner });
}

/// Whether each leaf `e` may give is a number literal, negated or not
/// (`-1`, `1 if c else -2.5`). Only a negated literal or a branch is
/// asked: a bare literal makes no temporary anyway (`viewTempIn`), and
/// any other form is no literal.
fn numberLiterals(self: *Checker, e: Sexp) bool {
    if (!e.isKind(.neg) and !sema.isBranchingForm(e)) return false;
    const n = literalLeaves(self, e) orelse return false;
    return n > 0;
}

/// `numberLiterals`'s walk of the leaves (`sema.valueLeaves`), with no
/// list made: how many there are, all number literals; null when one
/// is not.
fn literalLeaves(self: *Checker, e: Sexp) ?usize {
    if (sema.isBranchingForm(e)) {
        var parts = sema.valueParts(e);
        var n: usize = 0;
        while (parts.next()) |p| n += literalLeaves(self, p.node) orelse return null;
        return n;
    }
    const lit = if (e.isKind(.neg)) ir.Neg.operand(e) else e;
    if (lit != .src or !(sema.isIntLiteralText(self.text(lit)) or sema.isFloatLiteralText(self.text(lit)))) return null;
    return 1;
}

/// The read view `?x` of a value of type `base`, made by the view
/// table's rows. The view of a `String` is its bytes, `?String`, so
/// the view records its `text` row.
pub fn readViewOf(self: *Checker, e: Sexp, base: TypeId) Error!TypeId {
    const view = try self.ctx.intern(.{ .read_view = base });
    if (base == self.t().string_id) {
        if (sema.viewAs(self.ctx, base, .read, view)) |made| try self.ctx.recordView(e, made);
    }
    return view;
}

/// The first of a branching value's `leaves` that a binding holds,
/// by a positive list of what may stand there instead: a value made
/// there, a view, a jump, or a constant (`Color.red`), which no
/// binding holds. `.nil` when there is none.
pub fn heldLeaf(self: *Checker, leaves: []const Sexp) Error!Sexp {
    return heldLeafIn(self, leaves, false);
}

/// `heldLeaf`; with `views_ok` (a read view of the branch), a leaf that
/// is a read view already holds no value the view would copy
/// (`Projection.viewLeaf`).
fn heldLeafIn(self: *Checker, leaves: []const Sexp, views_ok: bool) Error!Sexp {
    for (leaves) |leaf| switch (hands(self, leaf).kind) {
        .made, .view, .jump => {},
        .place, .part_of_made, .branches, .none => if (!try isConstant(self, leaf) and !(views_ok and Projection.viewLeaf(self, leaf))) return leaf,
    };
    return .nil;
}

/// Each of `leaves` as a fix writes it: viewed with `sigil` where a
/// binding may hold it (`namedLeaf`), as written elsewhere.
pub fn viewedLeaves(self: *Checker, leaves: []const Sexp, sigil: u8) Error![]const []const u8 {
    const a = self.ctx.arena.allocator();
    const withs = try a.alloc([]const u8, leaves.len);
    for (leaves, withs) |leaf, *w| w.* = switch (hands(self, leaf).kind) {
        .made, .view, .jump => CallCheck.sourceText(self, leaf),
        else => try a.print("{c}{s}", .{ sigil, CallCheck.sourceText(self, leaf) }),
    };
    return withs;
}

/// Whether a view (`?` or `!`, `kind`) of `operand` may stand, by a
/// positive list: an operand that is a branch (`a if c else b`,
/// `a ?? b`, `e catch h`, `e?`, `e!`), or a path of fields, elements,
/// and method calls from one (`?(a if c else b).e`), is viewed only
/// where every leaf (`sema.valueLeaves`) is a value made there (a
/// call's result, a literal, a constructor), a constant, a view
/// itself, or a jump.
/// A branch is a value, never a place: a view of one with a leaf a
/// place holds would view a copy of that leaf's value, a write view
/// included (Core §3, planned). Each branch is viewed instead, which
/// the error writes out in `whole` (the operand, or the slice it is
/// the object of). Decided once per branch (`SemContext.branch_views`),
/// so a view that asks again, as a slice's object does, reports nothing
/// new; a verdict a check that is taken back reached goes with its error.
/// False after reporting.
pub fn viewsBranch(self: *Checker, operand: Sexp, whole: Sexp, kind: Checker.ViewKind) Error!bool {
    const viewed = viewedBranch(operand);
    if (viewed == .nil) return true;
    // A handle that changes by a marked call is viewed, not what holds
    // it: the branch is only read.
    if (kind == .write and StmtCheck.viewsPath(self, StmtCheck.placeOf(self, operand))) return true;
    if (self.ctx.branch_views.get(CompatCheck.nodeId(viewed))) |ok| return ok;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.valueLeaves(self.ctx.allocator, viewed, &leaves);
    const views_ok = kind == .read;
    const place = try heldLeafIn(self, leaves.items, views_ok);
    try self.ctx.putIn(.check, .branch_views, CompatCheck.nodeId(viewed), place == .nil);
    if (place == .nil) return true;
    const a = self.ctx.arena.allocator();
    const sigil: u8 = if (kind == .write) '!' else '?';
    const withs = try viewedLeaves(self, leaves.items, sigil);
    const to = if (kind == .write) "a write view" else "a view";
    // What `o?` or `o ?? d` unwraps is viewed and unwrapped in a header
    // instead, and each other leaf a name holds is viewed where it is.
    var opened: std.ArrayList([]const u8) = .empty;
    var others: std.ArrayList([]const u8) = .empty;
    for (leaves.items) |leaf| {
        if (try heldLeafIn(self, &.{leaf}, views_ok) == .nil) continue;
        const shown = CallCheck.sourceText(self, leaf);
        if (unwrapped(self, leaf) or coalescedLeaf(self, viewed, leaf)) {
            try opened.append(a, try a.print("`if {c}{s} as x`", .{ sigil, shown }));
        } else try others.append(a, try a.print("`{c}{s}`", .{ sigil, shown }));
    }
    // A value made there takes no write view that writes it anywhere:
    // no sigil on each branch compiles.
    const made: Sexp = if (kind == .write) for (leaves.items) |leaf| {
        if (hands(self, leaf).kind == .made and !NeverCheck.callsNever(self, leaf)) break leaf;
    } else .nil else .nil;
    const fix = if (made != .nil)
        try a.print("a write view reaches only a place, and `{s}` is a value made here", .{CallCheck.sourceText(self, made)})
    else if (try bareArgCopies(self, operand, viewed, kind))
        try a.print("drop the sigil: passed bare, `{s}` is plain data, which the call views as a copy", .{CallCheck.sourceText(self, viewed)})
    else if (opened.items.len > 0 and others.items.len == 0)
        try a.print("make a view of what it unwraps, and unwrap it in a header: {s}", .{try std.mem.join(a, ", ", opened.items)})
    else if (opened.items.len > 0)
        try a.print("view each branch: {s}, and what it unwraps in a header, {s}", .{ try std.mem.join(a, ", ", others.items), try std.mem.join(a, ", ", opened.items) })
    else if (whole != .nil or CompatCheck.sameNode(operand, viewed))
        try a.print("put the sigil on each branch: `{s}`", .{try spliced(self, if (whole != .nil) whole else operand, leaves.items, withs)})
    else
        // A path keeps its view, now through each branch's view.
        try a.print("put the sigil on each branch: `{c}{s}`", .{ sigil, try spliced(self, operand, leaves.items, withs) });
    if (hands(self, place).kind == .part_of_made) {
        try self.errAt(viewed, "cannot make {s} of `{s}`: it may be `{s}`, a part of the temporary `{s}`, which a view of the branching value would copy; {s}", .{ to, CallCheck.sourceText(self, viewed), CallCheck.sourceText(self, place), CallCheck.sourceText(self, StmtCheck.placeOf(self, place).base), fix });
    } else try self.errAt(viewed, "cannot make {s} of `{s}`: it may be `{s}`, a value a name holds, which a view of the branching value would copy; {s}", .{ to, CallCheck.sourceText(self, viewed), CallCheck.sourceText(self, place), fix });
    return false;
}

/// Whether `leaf` is the operand of a postfix `?` or `!` as written.
pub fn unwrapped(self: *Checker, leaf: Sexp) bool {
    const end = self.ctx.span(leaf).end;
    return end < self.ctx.source.len and (self.ctx.source[end] == '?' or self.ctx.source[end] == '!');
}

/// Whether a read view written on an argument, `?(o ?? 2)`, views
/// `operand`, a branch of plain data, where the parameter is a read view
/// of plain data, `?T`: passed bare, the branch is a copy the call views
/// (`plainArgValue`), so the sigil is dropped. Where the parameter is
/// anything else (`(?T)?`, a slice), the bare branch is no view of it,
/// and each branch is viewed instead.
pub fn bareArgCopies(self: *Checker, operand: Sexp, viewed: Sexp, kind: Checker.ViewKind) Error!bool {
    if (kind != .read or !CompatCheck.sameNode(operand, viewed)) return false;
    const arg = self.expect.view_arg;
    if (!arg.isKind(.read) or !CompatCheck.sameNode(ir.Read.operand(arg), operand)) return false;
    if (!CompatCheck.sameNode(self.expect.slot.value, arg)) return false;
    const param = switch (self.ctx.types.get(self.expect.slot.declared)) {
        .read_view => |inner| inner,
        else => return false,
    };
    return try isPlainData(self, param) and try isPlainData(self, self.ctx.typeOf(viewed) orelse return false);
}

/// Whether `leaf` is the optional a `??` of branch `root` unwraps, of
/// a value that is no view: a view of the optional (`?o ?? d`) views
/// no value of it, so the hint unwraps it in a header instead.
pub fn coalescedLeaf(self: *Checker, root: Sexp, leaf: Sexp) bool {
    if (root.isKind(.@"??") and CompatCheck.sameSite(ir.@"??".left(root), leaf)) {
        const ty = self.ctx.typeOf(leaf) orelse return false;
        return switch (self.ctx.types.get(ty)) {
            .optional => |inner| !sema.isReadOrWriteView(self.ctx, inner),
            else => false,
        };
    }
    if (!sema.isBranchingForm(root)) return false;
    var parts = sema.valueParts(root);
    while (parts.next()) |part| if (coalescedLeaf(self, part.node, leaf)) return true;
    return false;
}

/// The branch view operand `operand` is, or a path of fields,
/// elements, and method calls starts from; `.nil` for none.
pub fn viewedBranch(operand: Sexp) Sexp {
    var e = operand;
    while (true) {
        if (e.isKind(.member) or e.isKind(.index)) {
            e = ir.get(e, .object);
        } else if (e.isKind(.call) and ir.Call.callee(e).isKind(.member)) {
            e = ir.Member.object(ir.Call.callee(e));
        } else break;
    }
    return if (sema.isBranchingForm(e)) e else .nil;
}

/// A read view of `operand`, written `?e` or not: a temporary is held
/// to its statement's end.
pub fn checkReadView(self: *Checker, operand: Sexp) Error!void {
    if (isTemporary(self, operand)) try viewTemp(self, operand);
}

/// Whether `e` is a constant, a value that lives for the whole
/// program and never changes (Core sentence 7), by what it means: a
/// literal or `none`; a function, or a module's constant, named here
/// (`f`, `K`) or in another module (`lib.twice`, `lib.K`); a member
/// of a type, here or in another module (an enum variant that holds
/// no payload, `Color.red`; an error value, `E.bad`; a number type's
/// limit, `Int.max`; a type's function, `P.origin`); an enum or error
/// literal with no payload (`.red`); an operator applied to constants
/// (`2 + 3`, `-5`, `Int.max - 1`); or a value that branches, every
/// value of which is a constant. A local binding is no constant,
/// whatever it holds: `g = f` may be given a write view.
pub fn isConstant(self: *Checker, e: Sexp) Error!bool {
    switch (e) {
        .src => {
            const id = self.ctx.symbolOf(e) orelse return hands(self, e).kind == .made;
            const sym = self.ctx.symbols.items[id];
            return sym.kind == .function or StmtCheck.rootOf(self, sym) == .constant;
        },
        .list => {},
        else => return false,
    }
    {
        var leaves: std.ArrayList(Sexp) = .empty;
        defer leaves.deinit(self.ctx.allocator);
        try sema.valueLeaves(self.ctx.allocator, e, &leaves);
        // A value that branches.
        if (leaves.items.len != 1 or !CompatCheck.sameNode(leaves.items[0], e)) {
            for (leaves.items) |leaf| if (!try isConstant(self, leaf)) return false;
            return leaves.items.len > 0;
        }
    }
    return switch (e.kind() orelse return false) {
        .enum_lit, .symbol => true,
        .member => self.ctx.isErrorMember(e) or try namesTypeConstant(self, e) or namesModuleConstant(self, e),
        .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .neg, .not, .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=", .@"or", .@"and", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>" => for (rig.children(e)) |c| {
            if (!try isConstant(self, c)) break false;
        } else true,
        else => false,
    };
}

/// `T.name` of a type `T` (a number type, an object, enum, or error
/// set, an alias, here or in another module): a constant the type
/// holds, a variant, an error value, a limit, or a function.
pub fn namesTypeConstant(self: *Checker, e: Sexp) Error!bool {
    const obj = ir.Member.object(e);
    if ((try numberType(self, obj)) != null) return true;
    const nt = (try CallCheck.namedType(self, obj)) orelse return false;
    // An object's constant (`Point.origin`) is computed where it is read.
    const members = nt.sym.fields orelse return true;
    const i = (try sema.findMember(self.ctx, members, self.text(ir.Member.name(e)), .any)) orelse return true;
    return !members[i].is_constant;
}

/// `m.name` of another module's function or constant.
pub fn namesModuleConstant(self: *Checker, e: Sexp) bool {
    const sym = CallCheck.foreignMember(self, e) orelse return false;
    return sym.kind == .function or (sym.kind == .local and sym.flags.fixed);
}

/// A write view of `operand` (Core sentence 4: `!` makes a write view
/// of any value, named or temporary): a temporary, or the value a part
/// of one starts from, is held in its statement's slot until the
/// statement ends (`viewTemp`), where the change is seen and dropped
/// with it. A branching value that may be a name's would be viewed as
/// a copy, which the change would miss: each branch is viewed instead.
/// (A constant is never given a write view: `isConstant`.) False when
/// the view is rejected (reported).
pub fn checkWriteView(self: *Checker, operand: Sexp) Error!bool {
    if (!isTemporary(self, operand)) return true;
    // A handle that changes by a marked call is viewed, not what holds
    // it: what holds it is only read, in place, as a read self's
    // value is.
    if (StmtCheck.viewsPath(self, StmtCheck.placeOf(self, operand))) {
        if (!hands(self, operand).hasStorage()) try readLeafAs(self, operand, false);
        return true;
    }
    const base = if (hands(self, operand).hasStorage()) StmtCheck.placeOf(self, operand).base else operand;
    if (!try viewsBranch(self, operand, .nil, .write)) return false;
    try viewTemp(self, operand);
    if (base == .list) try self.ctx.record(.written_temps, base, {});
    return true;
}

/// `U8`, a `?String`'s byte.
pub fn byteType(self: *Checker) Error!TypeId {
    return self.ctx.intern(.{ .int = .{ .bits = 8, .signed = false } });
}

/// Whether `e` names a stack closure binding: one bound to a closure
/// literal, whose type is that function type (a binding declared as
/// another type keeps that type, and the literal was rejected).
pub fn closureBinding(self: *Checker, e: Sexp) bool {
    if (e != .src) return false;
    const id = self.ctx.symbolOf(e) orelse return false;
    const sym = self.ctx.symbols.items[id];
    return sym.flags.closure and self.ctx.types.get(sym.ty) == .function;
}

/// What `f`, of type `ty`, is as a function value (`FnArg`).
pub fn fnArg(self: *Checker, f: Sexp, ty: TypeId) Checker.FnArg {
    if (f.isKind(.lambda)) return .literal;
    if (closureBinding(self, f)) return .binding;
    if (sema.callableFnTy(self.ctx, ty) != null or sema.ownedClosureFn(self.ctx, ty) != null) return .view;
    return if (self.ctx.types.get(ty) == .function) .named else .other;
}

/// A value no binding holds, or a part of one: a view of it lives
/// only until the end of its statement. A view made here views
/// what it views, which outlives the statement.
pub fn isTemporary(self: *Checker, e: Sexp) bool {
    return switch (hands(self, e).kind) {
        .part_of_made => true,
        .made, .branches => if (self.ctx.typeOf(e)) |ty| !sema.isReadOrWriteView(self.ctx, ty) else false,
        .place, .view, .jump, .none => false,
    };
}

/// What the context of `e` does with it (`sema.Use`), recorded for a
/// name and for a value that yields one of its parts: emit moves a
/// name at a tail of the value out of its binding only where the
/// value is taken.
pub fn recordUse(self: *Checker, e: Sexp, use: sema.Use) Error!void {
    const yields = switch (e) {
        .src => hands(self, e).kind == .place,
        .list => sema.yieldsPart(e),
        else => false,
    };
    if (yields) try self.ctx.recordUse(e, use);
}

/// Whether `e`'s value needs cleanup.
pub fn ownsResource(self: *Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    return !self.isPoison(ty) and sema.typeHasDropGlue(self.ctx, ty);
}

/// Whether `e` is a view whose value is copied out where a value is
/// expected (`sema.copiedThrough`).
pub fn copiesThrough(self: *const Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    return sema.copiedThrough(self.ctx, ty) != null;
}

/// Whether `e`'s value copies (`sema.copies`).
pub fn copiesValue(self: *const Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    return sema.copies(self.ctx, ty) == .yes;
}

/// How self `recv` is written (`SelfShape`).
pub fn selfShape(self: *const Checker, recv: Sexp) CompatCheck.SelfShape {
    if (recv.isKind(.read)) return .read_explicit;
    if (recv.isKind(.write)) return .write_explicit;
    if (recv.isKind(.move)) return .move_explicit;
    return switch (hands(self, recv).kind) {
        .made => .made,
        .branches => .branches,
        .place, .part_of_made, .view, .jump, .none => .place,
    };
}

/// What `e` hands over to its context (`sema.handsOver`).
pub fn hands(self: *const Checker, e: Sexp) sema.Hands {
    return sema.handsOver(self.ctx, e);
}

/// `?xs[a..b]`: a read-only slice `[]T`; `!xs[a..b]`: a writable one,
/// `![]T`.
pub fn viewSlice(self: *Checker, slice: Sexp, kind: Checker.ViewKind) Error!TypeId {
    const ty = if (kind == .read) try CallCheck.synthSlice(self, slice, true) else try writeSlice(self, slice);
    try self.ctx.recordType(slice, ty);
    // A slice of a branch views each branch's elements.
    if (!self.isPoison(ty) and !try viewsBranch(self, ir.Index.object(slice), slice, kind)) return self.t().invalid_id;
    return ty;
}

/// `!xs[a..b]`: a write view of the elements from `a` up to `b`, of
/// an array or a List of plain data the code may write, or of a
/// `![]T`. A `?String` and a `[]T` are read-only.
pub fn writeSlice(self: *Checker, slice: Sexp) Error!TypeId {
    const object = ir.Index.object(slice);
    const range = ir.Index.index(slice);
    // A temporary sliced is held in its statement's slot (below).
    const obj_ty = if (!hands(self, object).hasStorage()) try PatternCheck.synthExpr(self, object) else try synthOperand(self, object);
    try CallCheck.checkSliceRange(self, range);
    if (self.isPoison(obj_ty)) return obj_ty;
    if (sema.sliceView(self.ctx, obj_ty)) |view| try self.ctx.recordSliceView(slice, view);
    const peeled = sema.unwrapViews(self.ctx, obj_ty);
    var len: ?u64 = null;
    const elem: TypeId = switch (self.ctx.types.get(peeled)) {
        .string_view, .static => {
            try self.errAt(object, "cannot make a write view of a slice of a `?String`; a `?String` is read-only", .{});
            return self.t().invalid_id;
        },
        .string => {
            try self.errAt(object, "cannot make a write view of a slice of a String; a String changes only through its methods (`!t.append(...)`, `!t.append_rune(r)`, `!t.clear()`)", .{});
            return self.t().invalid_id;
        },
        .slice => |s| blk: {
            if (sema.writeSliceElem(self.ctx, obj_ty) == null) {
                try self.errAt(object, "cannot make a write view of a slice of a `{s}`; a `[]T` is read-only (a writable slice is a `![]T`)", .{try self.tyName(obj_ty)});
                return self.t().invalid_id;
            }
            break :blk s.elem;
        },
        .array => |a| blk: {
            len = sema.arrayLen(self.ctx, a);
            break :blk a.elem;
        },
        else => (try CallCheck.listSliceElem(self, object, obj_ty, peeled)) orelse return self.t().invalid_id,
    };
    try CallCheck.checkSliceBounds(self, range, len);
    // The binding it reaches may be one no view can write (a
    // parameter, a fixed or loop binding): reported, nothing viewed.
    const place = StmtCheck.placeOf(self, slice);
    if (!try StmtCheck.requireAccess(self, place, .write_viewed, object)) return self.t().invalid_id;
    // A `![]T` may be resliced wherever it comes from; an array or a
    // List is sliced where it is stored, a temporary's in its
    // statement's slot.
    if (place.root == .temporary) {
        if (!try checkWriteView(self, object)) return self.t().invalid_id;
    } else if (sema.writeSliceElem(self.ctx, obj_ty) == null and place.base != .src) {
        try self.errAt(object, CompatCheck.slice_of_temporary, .{});
        return self.t().invalid_id;
    }
    return self.ctx.intern(.{ .write_view = try self.ctx.intern(.{ .slice = .{ .elem = elem } }) });
}

/// `<x`. What it does to its source is `sema.moveSource`: of a field
/// or element holding an optional, `<p.f` takes the value out and
/// leaves `none` behind, so the place is written, and must be
/// reachable for writing. A part of a value made here is reported
/// (`rejectMadeParts`); the ownership checker decides the rest.
pub fn synthMove(self: *Checker, e: Sexp) Error!TypeId {
    const operand = ir.Move.operand(e);
    if (Projection.blockSigil(self, e)) return Projection.rejectBlockSigil(self, e);
    // A join one of whose leaves is a view gives no value `<` can take
    // (`<` stays on each leaf): a view cannot give up what it views.
    if (Projection.spreads(operand) and self.ctx.quiet == 0 and self.tentative == 0 and try Projection.meetsAsView(self, operand)) {
        const shown = CallCheck.sourceText(self, operand);
        try self.errAt(e, "`({s})` may give a view, which `<` cannot take, since a view cannot give up what it views: write `+({s})` for a value of its own", .{ shown, shown });
        return self.t().invalid_id;
    }
    const ty = try PatternCheck.synthExpr(self, operand);
    if (operand == .src) if (self.ctx.symbolOf(operand)) |id| try self.ctx.recordWrite(e, id, .move);
    if (try PatternCheck.payloadViewTaken(self, operand, "move")) return self.t().invalid_id;
    if (self.isPoison(ty)) return ty;
    if (try StdFormCheck.rejectLane(self, operand, .take)) return self.t().invalid_id;
    if (try rejectMadeParts(self, e, operand)) return self.t().invalid_id;
    if (sema.moveSource(self.ctx, operand) != .optional_part) return ty;
    try self.ctx.record(.takes, e, {});
    const place = StmtCheck.placeOf(self, operand);
    if (place.cell_list_elem != null) {
        try self.errAt(e, "an element of a Cell's List is read and written whole: copy it out with `c[i]`, then write `c[i] = none`", .{});
        return ty;
    }
    if (!try StmtCheck.requireAccess(self, place, .take, e)) return ty;
    // The owner changes: it lives in mutable storage. (Through a
    // view or handle, the place is the owner's.)
    if (!place.indirect) if (place.sym) |id| {
        try self.ctx.recordWrite(e, id, .take);
    };
    return ty;
}

/// `<operand` (at `at`) of a part of a value made here, as the whole
/// operand or as a leaf of a branching one (`sema.moveSource`): the
/// statement drops the value, so nothing would see the part ended or
/// emptied. Reported; whether it was.
pub fn rejectMadeParts(self: *Checker, at: Sexp, operand: Sexp) Error!bool {
    switch (sema.moveSource(self.ctx, operand)) {
        .made_part => {
            try rejectMadePart(self, at, operand);
            return true;
        },
        .branches => {
            var leaves: std.ArrayList(sema.MoveLeaf) = .empty;
            try sema.moveLeaves(self.ctx.arena.allocator(), self.ctx, operand, &leaves);
            for (leaves.items) |leaf| if (leaf.source == .made_part) {
                try rejectMadePart(self, leaf.node, leaf.node);
                return true;
            };
            return false;
        },
        else => return false,
    }
}

pub fn rejectMadePart(self: *Checker, at: Sexp, part: Sexp) Error!void {
    const ty = self.ctx.typeOf(part) orelse return;
    if (self.isPoison(ty)) return;
    const optional = self.ctx.types.get(ty) == .optional;
    // A handle made here reaches a box other handles may see.
    if (!optional and sema.copies(self.ctx, ty) == .yes) {
        try self.errAt(at, "cannot move out of `{s}`: it copies, so `<` would leave it as it was; remove the `<` to copy it", .{CallCheck.sourceText(self, part)});
    } else if (handleOnPath(self, part)) |handle| {
        try self.errAt(at, "cannot {s} `{s}`: it is reached through the shared handle `{s}`, and other handles may still use it", .{ if (optional) "take out of" else "move out of", CallCheck.sourceText(self, part), CallCheck.sourceText(self, handle) });
    } else if (optional) {
        try self.errAt(at, "cannot take out of a temporary: nothing would see it emptied; bind it to a name first", .{});
    } else {
        // A view of a temporary names the temporary.
        const root = sema.pathRoot(part);
        const temp = if (root.isKind(.read) or root.isKind(.write)) ir.get(root, .operand) else root;
        try self.errAt(at, "cannot move a part out of the temporary `{s}`, which its statement drops; bind it to a name first", .{CallCheck.sourceText(self, temp)});
    }
}

/// The shared handle a field or element path passes through, by the
/// type of each value on it.
pub fn handleOnPath(self: *Checker, e: Sexp) ?Sexp {
    var p = e;
    while (p.isKind(.member) or p.isKind(.index)) {
        p = ir.get(p, .object);
        const ty = self.ctx.typeOf(p) orelse continue;
        if (self.ctx.types.get(ty) == .shared) return p;
    }
    return null;
}

pub fn synthShare(self: *Checker, e: Sexp) Error!TypeId {
    const operand = ir.Share.operand(e);
    if (try shareOfNone(self, e, null)) return self.t().invalid_id;
    if (operand.isKind(.lambda)) return ClosureCheck.ownedClosure(self, operand, null);
    const ty = try shareOperand(self, operand, null);
    if (try weakUpgrade(self, e, ty)) |upgraded| return upgraded;
    // A literal takes its default type.
    if (ty == self.t().int_literal_id) try defaultIntLiteral(self, operand);
    const inner = ExprCheck.canonical(self, ty);
    if (self.isPoison(inner)) return inner;
    if (self.ctx.types.get(inner) == .function) {
        try self.errAt(operand, "`*` makes an owned closure only from a closure literal: `*|...| body`", .{});
        return self.t().invalid_id;
    }
    if (self.ctx.types.get(inner) == .shared) {
        try self.errAt(operand, "this value is already a shared handle `{s}`; `*` would nest handles. Clone it with `+x` for another handle", .{try self.tyName(inner)});
        return self.t().invalid_id;
    }
    // A box of an API object holds a value whose size is erased, which
    // no new allocation could take.
    if (sema.objectHeld(self.ctx, inner)) |h| if (h.form == .box) {
        var shared = h.object;
        shared.builtins.remove(.Sends);
        shared.builtins.remove(.Clone);
        try self.errAt(e, "`{s}` would move a value whose type is erased: share the value before erasing it, `*<x` where a `*{s}` goes", .{ CallCheck.sourceText(self, e), try sema.objectSpelling(self.ctx, self.ctx.arena.allocator(), shared) });
        return self.t().invalid_id;
    };
    if (sema.heapStacked(self.ctx, inner)) {
        // `*o` of an optional weak handle: `*` upgrades the handle
        // inside, once it is taken out.
        if (self.ctx.types.get(sema.unwrapOptionals(self.ctx, inner)) == .weak) {
            const shown = try plainText(self, CompatCheck.stripSigil(operand));
            try self.errAt(operand, "`{s}` is an optional weak handle `{s}`, and `*` upgrades a weak handle, not an optional: take the handle out first, `if {s} as w`, then `*w`", .{ shown, try self.tyName(inner), shown });
            return self.t().invalid_id;
        }
        try self.errAt(operand, "this value is already `{s}`; `*` would hold it twice; " ++ sema.heap_stacked_rule, .{try self.tyName(inner)});
        return self.t().invalid_id;
    }
    switch (self.ctx.types.get(inner)) {
        .read_view, .write_view => {
            try self.errAt(operand, "a handle holds a value, not a view; `{s}` is a view: share an owned value instead", .{try self.tyName(inner)});
            return self.t().invalid_id;
        },
        else => {},
    }
    try sema.requireHandleOf(self.ctx, self.nominal, StdFormCheck.bodyRef(self), inner, self.startOf(e), "`*`");
    return self.ctx.intern(.{ .shared = inner });
}

/// `*w` of `w`, of type `ty`, where it upgrades a weak handle: the
/// `*T?` it makes, else null. `*` of a `~T`, or of a view of one,
/// upgrades it; a `T` a generic body sees is no weak handle, so `*x`
/// there makes a counted handle in every instance. Whether `*` reads
/// `w` or takes it is decided by a positive list (`sema.Upgrade`):
/// it reads a view, a place, a part of a value, `?x` or `!x`, or a
/// branching value, and takes a weak handle made there (`*<w`, `*~h`,
/// `*f()`), which is dropped once upgraded. Recorded
/// (`Facts.upgrades`), which the ownership checker and emit
/// read: a read is `w`'s, as a `?@` method's self is read; a
/// take moves `w` as `*<x` moves `x`.
pub fn weakUpgrade(self: *Checker, e: Sexp, ty: TypeId) Error!?TypeId {
    const operand = ir.Share.operand(e);
    if (self.isPoison(ty)) return null;
    const inner = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, ty))) {
        .weak => |inner| inner,
        else => return null,
    };
    const how: sema.Upgrade = if (sema.isReadOrWriteView(self.ctx, ty)) .reads else switch (hands(self, operand).kind) {
        .place, .part_of_made, .view, .branches => .reads,
        .made => .takes,
        .jump, .none => return null,
    };
    if (operand.isKind(.write)) {
        const shown = try plainText(self, CompatCheck.stripSigil(operand));
        try self.errAt(operand, "`*` only reads the weak handle it upgrades: write `*{s}`", .{shown});
        return self.t().invalid_id;
    }
    if (how == .reads) {
        // A branching value that may be a name's is viewed branch by
        // branch, `*(?a if c else ?b)`, as a self is.
        if (hands(self, operand).kind == .branches and !try viewsBranch(self, operand, e, .read)) return self.t().invalid_id;
        try rejectResourceTemporary(self, operand, ty);
    }
    try self.ctx.record(.upgrades, e, how);
    return try self.ctx.intern(.{ .optional = try self.ctx.intern(.{ .shared = inner }) });
}

/// Whether `e`'s type is its own wherever it stands, whatever is
/// expected of it, by a positive list: a name, a field or element
/// path, a view, or a move (`checkContextual` types none of them).
pub fn typedWhereItStands(self: *Checker, e: Sexp) bool {
    return switch (e) {
        .src => blk: {
            const s = self.text(e);
            break :blk s.len > 0 and (std.ascii.isAlphabetic(s[0]) or s[0] == '_') and
                !std.mem.eql(u8, s, "none") and !std.mem.eql(u8, s, "true") and !std.mem.eql(u8, s, "false");
        },
        .list => if (e.kind()) |k| switch (k) {
            .member, .index => true,
            .read, .write, .move => typedWhereItStands(self, ir.get(e, .operand)),
            else => false,
        } else false,
        else => false,
    };
}

/// `*none` where no handle of an optional is expected (`target`, a
/// `*(T?)`, holds `none`), which would make a handle of nothing, is
/// rejected (reported): an optional handle with no value is `none`
/// itself.
pub fn shareOfNone(self: *Checker, e: Sexp, target: ?TypeId) Error!bool {
    const operand = ir.Share.operand(e);
    if (operand != .src or !std.mem.eql(u8, self.text(operand), "none")) return false;
    // Where the expected type was reported, nothing more is.
    if (self.expect.under_poison) return false;
    if (target) |want| switch (self.ctx.types.get(want)) {
        .shared => |inner| if (self.ctx.types.get(inner) == .optional) return false,
        else => {},
    };
    try self.errAt(e, "`*none` makes a handle of nothing; write `none` where a `(*T)?` is expected", .{});
    return true;
}

/// The operand of `*x`, checked against `expected` when given: the
/// one place a `Signal(...)` constructor may stand.
pub fn shareOperand(self: *Checker, operand: Sexp, expected: ?TypeId) Error!TypeId {
    const prev = self.expect.shared_operand;
    defer self.expect.shared_operand = prev;
    self.expect.shared_operand = operand;
    const e = expected orelse return PatternCheck.synthExpr(self, operand);
    try checkExpr(self, operand, e);
    return e;
}

/// The type `sigil` over `inner` would be, as a diagnostic spells it.
pub fn stackedSpelling(self: *Checker, sigil: u8, inner: TypeId) Error![]const u8 {
    // A suffix binds tighter than a holding sigil: `*(~T?)`.
    const shown = try self.tyName(inner);
    if (self.ctx.types.get(inner) == .optional) return self.ctx.arena.allocator().print("{c}({s})", .{ sigil, shown });
    return self.ctx.arena.allocator().print("{c}{s}", .{ sigil, shown });
}

/// `^x`: `x` moved into a new box, checked against the box's value
/// type when `target` is a box.
pub fn synthBox(self: *Checker, e: Sexp, target: ?TypeId) Error!TypeId {
    const operand = ir.Box.operand(e);
    if (try boxOfNone(self, e, target)) return self.t().invalid_id;
    if (operand.isKind(.lambda)) {
        try self.errAt(e, "`^` boxes a value, not a closure: an owned closure is `*|...| body`", .{});
        return self.t().invalid_id;
    }
    const want = if (target) |tt| sema.boxedType(self.ctx, tt) else null;
    const ty = if (want) |w| blk: {
        try checkExpr(self, operand, w);
        break :blk w;
    } else try PatternCheck.synthExpr(self, operand);
    if (ty == self.t().int_literal_id) try defaultIntLiteral(self, operand);
    const inner = ExprCheck.canonical(self, ty);
    if (self.isPoison(inner)) return inner;
    if (self.ctx.types.get(inner) == .function) {
        try self.errAt(operand, sema.boxed_function, .{});
        return self.t().invalid_id;
    }
    if (sema.heapStacked(self.ctx, inner)) {
        try self.errAt(operand, "this value is already `{s}`; `^` would hold it twice; " ++ sema.heap_stacked_rule, .{try self.tyName(inner)});
        return self.t().invalid_id;
    }
    // A task, or a set of them, is a handle to work the runtime holds,
    // waited or canceled where it is held, never through a box.
    const held = sema.unwrapOptionals(self.ctx, inner);
    if (sema.isTask(self.ctx, held) or sema.isTaskSet(self.ctx, held)) {
        try self.errAt(operand, "`^` boxes a value, and a `{s}` is a handle to work the runtime holds already: hold it as it is", .{try self.tyName(inner)});
        return self.t().invalid_id;
    }
    var r = self.resolver();
    return r.boxOf(inner, self.startOf(e));
}

/// `^none` where no box of an optional is expected (`target`, a
/// `^(T?)`, holds `none`) makes a box of nothing, which is
/// rejected (reported): an optional box with no value is `none`
/// itself.
pub fn boxOfNone(self: *Checker, e: Sexp, target: ?TypeId) Error!bool {
    const operand = ir.Box.operand(e);
    if (operand != .src or !std.mem.eql(u8, self.text(operand), "none")) return false;
    if (self.expect.under_poison) return false;
    if (target) |want| if (sema.boxedType(self.ctx, want)) |inner| if (self.ctx.types.get(inner) == .optional) return false;
    try self.errAt(e, "`^none` makes a box of nothing; write `none` where a `^T?` is expected", .{});
    return true;
}

pub fn synthWeak(self: *Checker, e: Sexp) Error!TypeId {
    const operand = ir.Weak.operand(e);
    const inner = try synthOperand(self, operand);
    if (self.isPoison(inner)) return inner;
    switch (self.ctx.types.get(inner)) {
        .shared => |target| {
            // A frozen value is kept by any handle, from any task.
            if (sema.frozenValue(self.ctx, target) != null) {
                try self.errAt(operand, "a frozen value has no weak handle: `+{s}` shares it", .{CallCheck.sourceText(self, operand)});
                return self.t().invalid_id;
            }
            // A `*{A + Syncs}` holds one.
            if (sema.frozenObject(self.ctx, target)) {
                try self.errAt(e, "`{s}` of a `{s}`: a frozen value has no weak handle", .{ CallCheck.sourceText(self, e), try self.tyName(inner) });
                return self.t().invalid_id;
            }
            return self.ctx.intern(.{ .weak = target });
        },
        else => {
            try self.errAt(operand, "`~` weak reference requires a shared handle `*T`; got `{s}`", .{try self.tyName(inner)});
            return self.t().invalid_id;
        },
    }
}

/// `+e` reads `e` (Core §3): a value made there is a temporary its
/// statement drops, and a branching value's names are read in place.
pub fn synthClone(self: *Checker, e: Sexp) Error!TypeId {
    const operand = ir.Clone.operand(e);
    if (try rejectSharedTemporary(self, operand)) return self.t().invalid_id;
    const spreads = spreadsClone(self, e, operand);
    // `+` over a join is `+` on each leaf: checked whole first, so a
    // `+` no leaf may take is reported as written, over the join.
    const before = self.ctx.diagnostics.items.len;
    const inner = try synthReadTemp(self, operand);
    if (Projection.blockSigil(self, e) and try blockCloneFails(self, operand, inner)) return self.t().invalid_id;
    const ty = try cloneOf(self, e, operand, inner);
    if (spreads and !diag.hasErrorsIn(self.ctx.diagnostics.items[before..])) try cloneEachLeaf(self, e, operand);
    return ty;
}

/// Whether `+` over block form `block` (`+match n`), a `ty`, clones a value
/// that has no clone: reported on each leaf, where the `+` would be written.
fn blockCloneFails(self: *Checker, block: Sexp, ty: TypeId) Error!bool {
    if (self.isPoison(ty)) return true;
    if (sema.cloneable(self.ctx, ty) != .no) return false;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, block, &leaves);
    const before = self.ctx.diagnostics.items.len;
    // `?match n` views each where every value is a place's or a view.
    const text = CallCheck.sourceText(self, block);
    const head: ?[]const u8 = for (leaves.items) |l| {
        const leaf = if (self.madeRead(l)) ir.Read.operand(l) else l;
        switch (hands(self, leaf).kind) {
            .place, .view, .jump => {},
            else => break null,
        }
    } else std.mem.trimEnd(u8, text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], " :");
    for (leaves.items) |l| {
        const leaf = if (self.madeRead(l)) ir.Read.operand(l) else l;
        const leaf_ty = self.ctx.typeOf(leaf) orelse continue;
        if (hands(self, leaf).kind == .jump or NeverCheck.callsNever(self, leaf)) continue;
        _ = try cloneOfLeaf(self, leaf, leaf, leaf_ty, head);
    }
    return diag.hasErrorsIn(self.ctx.diagnostics.items[before..]);
}

/// Whether `+operand`, `e`, may be a `+` over a join written again with
/// a `+` on each leaf (`cloneEachLeaf`): a statement's, checked under a
/// mark that takes back its check, not a quiet one.
fn spreadsClone(self: *Checker, e: Sexp, operand: Sexp) bool {
    if (!sema.projection() or operand != .list or e.list.id == 0 or cloneJoin(self, operand) == null) return false;
    return self.rewrites_open > 0 and self.untyped_params == 0 and self.ctx.quiet == 0 and self.tentative == 0 and self.ctx.parser != null and !self.clone_whole.contains(e.list.id);
}

/// The join a `+` over `operand` goes on to the leaves of: `operand`
/// itself, or the `if` with an `else` or the `match` a path from it
/// starts at (`(a if c else b).name`, `.p.name`, `.label()`, `[i]`),
/// which goes on each leaf with the `+` (`Checker.spreadClones`). A `?`
/// the check put on the path is no step (`Checker.madeRead`). A path
/// whose argument or index opens a scope gives none (`opensScope`).
pub fn cloneJoin(self: *const Checker, operand: Sexp) ?Sexp {
    if (sema.yieldsPart(operand)) return operand;
    var e = operand;
    var steps: u32 = 0;
    while (true) : (steps += 1) {
        if (self.madeRead(e)) {
            e = ir.Read.operand(e);
            if (steps == 0 and sema.yieldsPart(e)) return null;
        } else if (e.isKind(.member) or e.isKind(.index)) {
            if (e.isKind(.index) and opensScope(self, e.items()[2])) return null;
            e = e.items()[1];
        } else if (e.isKind(.call) and ir.Call.task(e) == .nil and ir.Call.callee(e).isKind(.member)) {
            for (e.items()[3..]) |arg| if (opensScope(self, arg)) return null;
            e = ir.Member.object(ir.Call.callee(e));
        } else if (e.isKind(.paren) and steps > 0) {
            e = ir.Paren.value(e);
        } else break;
    }
    if (steps == 0) return null;
    return if (e.isKind(.match) or (e.isKind(.@"if") and ir.If.@"else"(e) != .nil)) e else null;
}

/// Whether the step of the path `operand` that `join` is the object of
/// is a field or an element (`(a if c else b).e`, `[i]`), not a method
/// call: the steps `cloneJoin` walks.
fn joinPart(self: *const Checker, operand: Sexp, join: Sexp) bool {
    var e = operand;
    var part = false;
    while (e.list.ptr != join.list.ptr) {
        if (self.madeRead(e)) {
            e = ir.Read.operand(e);
        } else if (e.isKind(.member) or e.isKind(.index)) {
            part = true;
            e = e.items()[1];
        } else if (e.isKind(.call)) {
            part = false;
            e = ir.Member.object(ir.Call.callee(e));
        } else if (e.isKind(.paren)) {
            e = ir.Paren.value(e);
        } else return false;
        if (e != .list) return false;
    }
    return part;
}

/// Whether the tree under `e` opens a scope: a closure, a block, or
/// another node that declares names. A path's arguments and indices are
/// copied onto each leaf with the original's leaves and scopes
/// (`Checker.freshTree`), so a name one declares would be one symbol in
/// every copy, typed as the last copy checked; such a path keeps its
/// `+` on the whole join.
fn opensScope(self: *const Checker, e: Sexp) bool {
    if (e != .list) return false;
    if (self.ctx.get(.scopes, e) != null) return true;
    for (e.items()) |item| if (opensScope(self, item)) return true;
    return false;
}

/// `+J` of a join `J` is `J` with a `+` on each leaf (CORE §3):
/// `+(a if c else mk())` is `+a if c else +mk()`, and `+(o ?? b)` is
/// `+o ?? +b`, so only the leaf chosen is cloned, once, as written so.
/// Found here, once `+J` checks whole; the statement is checked again
/// written so (`Checker.spreadClones`). A jump, `none`, a literal (a
/// string literal is a `String` beside the others' `+`s, as written so),
/// and a call that never returns take no `+`. A join stays cloned whole where
/// a leaf's `+` would clone something else than the value it gives: the
/// result `catch` or `e!` takes, which no `+` is written on, and an
/// optional or result that gives a view (`m.get(k) ?? d`), whose clone
/// is a copy of the view.
fn cloneEachLeaf(self: *Checker, e: Sexp, operand: Sexp) Error!void {
    const join = cloneJoin(self, operand) orelse return;
    const Leaves = struct {
        c: *Checker,
        /// The leaves take a path from the join (`(a if c else b).name`).
        path: bool,
        /// The path's first step is a field or an element, which takes
        /// no view written on its base (`(!a).e`, `viewBase`).
        part: bool,
        slots: std.ArrayList(*Sexp) = .empty,
        /// Literals behind a `?` the check put on them.
        bare: std.ArrayList(*Sexp) = .empty,
        stays: bool = false,
        /// The `+` is a block form's, which goes on a fallback whole,
        /// `+(o ?? d)`, as one written there does: it is spread over that,
        /// or stays whole there, when it is checked again.
        block: bool,
        pub fn whole(v: *@This(), _: Sexp) bool {
            return v.block;
        }
        pub fn leaf(v: *@This(), s: *Sexp, via: ?sema.ValuePart.Via) Error!void {
            if (v.stays) return;
            // A path goes only on a branch's own value, not on an operand
            // `??` unwraps or a result `catch` takes.
            if (!sema.spreadsTo(via) or (v.path and via != .tail)) {
                v.stays = true;
                return;
            }
            const l = s.*;
            // `+(!a if c else !b).e` stays whole: `+(!a).e` on a leaf
            // would put the view on the path's base.
            if (v.part and (l.isKind(.read) or l.isKind(.write)) and !v.c.madeRead(l)) {
                v.stays = true;
                return;
            }
            // A `?` the check put on a leaf (`Checker.madeRead`).
            const at = if (v.c.madeRead(l)) ir.Read.operand(l) else l;
            if (rig.isHiddenLeaf(sema.pathRoot(at))) return;
            if (at == .src) {
                const text = v.c.text(at);
                // A literal takes no `+`: a number or a Bool is a value of
                // its own already, and a string literal (`+"lit"` is a
                // Static) is a `String` beside the `+`s on the others
                // where they are (`Projection.textOfItsOwn`).
                if (sema.isStringLiteralText(text) or sema.isLiteralLeafText(text) or std.mem.eql(u8, text, "none")) {
                    // A path from a literal stays on the whole join.
                    if (v.path) v.stays = true;
                    // Bare, as written beside the `+`s (`?"lit"` is a view).
                    if (v.c.madeRead(l)) try v.bare.append(v.c.ctx.allocator, s);
                    return;
                }
            }
            if (NeverCheck.callsNever(v.c, at)) return;
            const kind = hands(v.c, at).kind;
            if (kind == .jump) return;
            const ty = v.c.ctx.typeOf(l) orelse {
                v.stays = true;
                return;
            };
            // An optional or result of a view (`m.get(k)`), read in place
            // or through a view of it.
            const value = sema.unwrapViews(v.c.ctx, ty);
            const wrapped = switch (v.c.ctx.types.get(value)) {
                .optional, .fallible => true,
                else => false,
            };
            // A made value holding views (h18c): its clone is a temporary's
            // view either way, rejected as the whole is, with its message.
            // A call that gives a `?String` is no value holding views: it is
            // one, and its clone is a `String` (`cloneOf`).
            const made_views = kind != .place and kind != .view and value != v.c.t().string_view_id and sema.mayHoldView(v.c.ctx, value);
            if (v.c.isPoison(ty) or made_views or (wrapped and sema.givesView(v.c.ctx, value))) {
                v.stays = true;
                return;
            }
            try v.slots.append(v.c.ctx.allocator, s);
        }
    };
    var leaves: Leaves = .{ .c = self, .path = join.list.ptr != operand.list.ptr, .part = joinPart(self, operand, join), .block = Projection.blockSigil(self, e) };
    defer leaves.slots.deinit(self.ctx.allocator);
    defer leaves.bare.deinit(self.ctx.allocator);
    var at = join;
    try sema.eachYieldedLeaf(self.ctx.allocator, self.ctx.source, &at, null, &leaves);
    if (leaves.stays or leaves.slots.items.len == 0) return;
    // A form that gives no part of itself (a loop with no `break` value).
    for (leaves.slots.items) |s| if (s == &at) return;
    const slots = try self.ctx.arena.allocator().dupe(*Sexp, leaves.slots.items);
    const bare = try self.ctx.arena.allocator().dupe(*Sexp, leaves.bare.items);
    try self.clone_spreads.append(self.ctx.allocator, .{ .clone = e.list.id, .leaves = slots, .bare = bare });
}

/// The name `+operand` would move instead, as `<name`: a name, read as
/// it is, not through a view (`inner` its type), that a move may take
/// there (`movesHere`); else null, and the message offers no move.
fn moveName(self: *Checker, operand: Sexp, inner: TypeId) ?[]const u8 {
    if (sema.unwrapViews(self.ctx, inner) != inner) return null;
    const at = clonedName(self, operand) orelse return null;
    return if (movesHere(self, at)) CallCheck.sourceText(self, at) else null;
}

/// The name `+operand` clones: `x` of `+x`, `+?x` a check wrote, and
/// `+(x)`.
fn clonedName(self: *Checker, operand: Sexp) ?Sexp {
    var at = operand;
    while (true) {
        if (self.madeRead(at)) at = ir.Read.operand(at) else if (at.isKind(.paren)) at = ir.Paren.value(at) else break;
    }
    if (at != .src) return null;
    const name = CallCheck.sourceText(self, at);
    return if (name.len > 0 and rig.isIdentStart(name[0])) at else null;
}

/// Whether `<name` may take the binding here: not a capture, which its
/// closure keeps for every call, nor a name from outside a loop around
/// the code, which the next turn would find moved.
fn movesHere(self: *Checker, name: Sexp) bool {
    const id = self.ctx.symbolOf(name) orelse return true;
    const sym = self.ctx.symbols.items[id];
    if (sym.kind == .capture and !self.ctx.isOnceCapture(id)) return false;
    var frame = self.body.loops;
    while (frame) |f| : (frame = f.parent) {
        if (f.is_loop and f.part != .source and sym.decl_pos < self.startOf(f.node)) return false;
    }
    return true;
}

/// `+x`, the clone `e` of `operand`, as written: `+(a if c else b)` with
/// its parentheses, and a `+` the check put on a leaf as `+a`.
fn cloneText(self: *Checker, e: Sexp, operand: Sexp) Error![]const u8 {
    const text = try oneLine(self, CallCheck.sourceText(self, e));
    if (text.len > 0 and text[0] == '+') return text;
    return std.fmt.allocPrint(self.ctx.arena.allocator(), "+{s}", .{try oneLine(self, CallCheck.sourceText(self, operand))});
}

/// `text`, source written over several lines, as one: without its
/// comments, and with each line's end and indentation one space, or
/// none beside a bracket.
fn oneLine(self: *Checker, text: []const u8) Error![]const u8 {
    if (std.mem.findScalar(u8, text, '\n') == null) return text;
    var out: std.ArrayList(u8) = .empty;
    const a = self.ctx.arena.allocator();
    var quote: u8 = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\\' and i + 1 < text.len) {
                try out.append(a, c);
                i += 1;
            } else if (c == quote) quote = 0;
            try out.append(a, text[i]);
            continue;
        }
        if (c == '"' or c == '\'') quote = c;
        if (c != '\n' and c != '#') {
            try out.append(a, c);
            continue;
        }
        // To the next line's text, past this one's comment.
        while (i < text.len and text[i] != '\n') i += 1;
        while (i < text.len and std.mem.findScalar(u8, " \t\r\n", text[i]) != null) i += 1;
        while (out.items.len > 0 and std.mem.findScalar(u8, " \t\r", out.items[out.items.len - 1]) != null) _ = out.pop();
        const before: u8 = if (out.items.len > 0) out.items[out.items.len - 1] else '(';
        const after: u8 = if (i < text.len) text[i] else ')';
        if (std.mem.findScalar(u8, "([{", before) == null and std.mem.findScalar(u8, ")]}", after) == null and after != '#') try out.append(a, ' ');
        i -= 1;
    }
    return out.items;
}

/// `+operand`, the clone `e`, of type `inner`: the clone of the value it
/// reads.
fn cloneOf(self: *Checker, e: Sexp, operand: Sexp, inner: TypeId) Error!TypeId {
    return cloneOfLeaf(self, e, operand, inner, null);
}

/// `cloneOf`, of a leaf of a block whose `+` is written before it
/// (`+match n`): `block` is the block's first line where a `?` there views
/// each leaf, which a value with no clone is told instead of a fix on the
/// one leaf, whose `+` is not written there.
fn cloneOfLeaf(self: *Checker, e: Sexp, operand: Sexp, inner: TypeId, block: ?[]const u8) Error!TypeId {
    if (self.isPoison(inner)) return inner;
    // A `![]T` reaches elements it does not own; a copy of the view
    // would be a second path to them.
    if (sema.writeSliceElem(self.ctx, inner) != null) {
        const plus = try cloneText(self, e, operand);
        if (clonedName(self, operand)) |at| {
            const n = CallCheck.sourceText(self, at);
            const move = if (movesHere(self, at)) try self.ctx.arena.allocator().print("move it with `<{s}`, or ", .{n}) else "";
            try self.errAt(operand, "`{s}` cannot clone a `{s}`: it is a write view of elements it does not own; {s}take a read slice with `?{s}[..]`", .{ plus, try self.tyName(inner), move, n });
        } else
            try self.errAt(operand, "`{s}` cannot clone a `{s}`: it is a write view of elements it does not own; take a read slice of it", .{ plus, try self.tyName(inner) });
        return self.t().invalid_id;
    }
    // An API object's value has no type a clone could make; only a
    // box of one clones, through its table (docs/design/apis.md,
    // Stage 4).
    if (sema.objectView(self.ctx, inner)) |ov| {
        const shown = CallCheck.sourceText(self, operand);
        const fix = if (ov.form == .write) try std.fmt.allocPrint(self.ctx.arena.allocator(), "pass it on as a read view with `?{s}`", .{shown}) else try std.fmt.allocPrint(self.ctx.arena.allocator(), "a view copies, so `{s}` itself views the value again", .{shown});
        try self.errAt(operand, "`+{s}` would make a value of no size of its own: only a `^{s}` has `+`; {s}", .{ shown, try sema.objectSpelling(self.ctx, self.ctx.arena.allocator(), ov.object), fix });
        return self.t().invalid_id;
    }
    // A box of an API object clones through its table's `Clone`,
    // which only its braces or API name.
    if (sema.objectHeld(self.ctx, sema.unwrapViews(self.ctx, inner))) |h| if (!sema.objectMeets(self.ctx, h.object, h.form, .Clone)) {
        const shown = CallCheck.sourceText(self, operand);
        const api = try sema.apiName(self.ctx, h.object.api);
        var with = h.object;
        with.builtins.insert(.Clone);
        try self.errAt(operand, "`+{s}` makes a new owner, and a `{s}` is not cloned: its type is erased; write `^{s}`, or build `{s}` on `Clone`", .{ shown, try self.tyName(sema.unwrapViews(self.ctx, inner)), try sema.objectSpelling(self.ctx, self.ctx.arena.allocator(), with), api });
        return self.t().invalid_id;
    };
    // A clone reads the value a view reaches.
    const value = try readThrough(self, operand, inner, sema.unwrapViews(self.ctx, inner));
    switch (sema.cloneable(self.ctx, inner)) {
        .copy, .bump, .text, .deep => {},
        .depends => try requireOf(self, value, .clones, self.startOf(operand), "clones a value"),
        .no => {
            // An optional of a view clones what the view reaches.
            const what = sema.viewedThroughOptional(self.ctx, value) orelse value;
            const shown = try self.tyName(what);
            const plus = try cloneText(self, e, operand);
            // A value made or moved there is one of its own already; an
            // optional of a view a call gives is not.
            if (what == value and try ownValue(self, operand)) {
                try self.errAt(operand, "`{s}` cannot clone a `{s}`, which has no clone; `{s}` is a value of its own already: drop the `+`", .{ plus, shown, try oneLine(self, CallCheck.sourceText(self, operand)) });
                return self.t().invalid_id;
            }
            // Why, and whether a view of it may be passed instead: not of
            // a value that holds a write view or is unique, which has one
            // holder.
            const why: struct { []const u8, bool } = if (sema.tableElem(self.ctx, sema.unwrapViews(self.ctx, what)) != null)
                .{ "a table has no clone, since a copy would make every slot", true }
            else if (!sema.typeHasDropGlue(self.ctx, what) and sema.holdsWriteView(self.ctx, what))
                .{ "it holds a write view, which has one holder", false }
            else if (!sema.typeHasDropGlue(self.ctx, what))
                .{ "it is unique, and a copy would duplicate it", false }
            else if (sema.isUnique(self.ctx, what))
                .{ "it holds a unique value, which a copy would duplicate", true }
            else if (sema.containsTypeVar(self.ctx, what))
                .{ "a type parameter has no deep clone in a generic body", true }
            else
                .{ "a value with a `drop` body, or holding a Signal or a write view, has no clone", true };
            const viewed = why[1];
            const n = if (what == value) moveName(self, operand, inner) else null;
            if (viewed and block != null) {
                try self.errAt(operand, "`{s}` cannot clone a `{s}`: {s}; write `?{s}` to view each", .{ plus, shown, why[0], block.? });
            } else if (n) |name| {
                if (viewed)
                    try self.errAt(operand, "`{s}` cannot clone a `{s}`: {s}; move it with `<{s}`, or pass a view of it", .{ plus, shown, why[0], name })
                else
                    try self.errAt(operand, "`{s}` cannot clone a `{s}`: {s}; move it with `<{s}`", .{ plus, shown, why[0], name });
            } else if (viewed)
                try self.errAt(operand, "`{s}` cannot clone a `{s}`: {s}; pass a view of it", .{ plus, shown, why[0] })
            else
                try self.errAt(operand, "`{s}` cannot clone a `{s}`: {s}", .{ plus, shown, why[0] });
            return self.t().invalid_id;
        },
    }
    // A `?String` view clones into the `String` that owns a copy of its
    // bytes, and an optional of a view into an optional of a clone of what
    // the view reaches (`R?` of a `(?R)?`).
    if (value == self.t().string_view_id) return self.t().string_id;
    return clonedType(self, value);
}

/// The type `+x` gives of a `value` read through the views around it: an
/// optional of a view gives an optional of what the view reaches
/// (`sema.clonedThrough`), and any other `value` itself.
pub fn clonedType(self: *Checker, value: TypeId) Error!TypeId {
    if (sema.viewedThroughOptional(self.ctx, value) == null) return value;
    return sema.clonedThrough(self.ctx, value);
}

/// Whether `operand` is a value of its own: made there (`mk()`), moved
/// (`<a`), or a join each leaf of which is (`mk(1) if c else <b`).
fn ownValue(self: *Checker, operand: Sexp) Error!bool {
    if (!sema.yieldsPart(operand)) return ownLeaf(self, operand);
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, operand, &leaves);
    for (leaves.items) |l| if (!ownLeaf(self, l)) return false;
    return leaves.items.len > 0;
}

fn ownLeaf(self: *Checker, l: Sexp) bool {
    return l.isKind(.move) or (l == .list and hands(self, l).kind == .made);
}

/// The value an operator reads from `e` (`operandValue`). An operand that
/// yields one of its parts, `(a if c else b) + 1`, is read, which emit asks
/// of it (`recordUse`); a name alone is read where it is. A branching
/// number literal, `x + (1 if c else 2)`, owns nothing, and is checked
/// again once the operand beside it gives its type, which records its use.
pub fn synthOperandValue(self: *Checker, e: Sexp) Error!TypeId {
    const ty = try PatternCheck.synthExpr(self, e);
    if (e == .list and !self.isPoison(ty) and !StdFormCheck.isLiteralType(self, ty)) try recordUse(self, e, .read);
    return readThrough(self, e, ty, CompatCheck.operandValue(self.ctx, ty));
}

/// The value a view `e` reaches, or `e`'s own value.
pub fn synthReached(self: *Checker, e: Sexp) Error!TypeId {
    self.expect.view_used = e;
    const ty = try PatternCheck.synthExpr(self, e);
    return readThrough(self, e, ty, sema.unwrapViews(self.ctx, ty));
}

/// The value `e` gives where a value is read: a viewed Copy value
/// reads as the value (`readValue`).
pub fn synthValue(self: *Checker, e: Sexp) Error!TypeId {
    const ty = try PatternCheck.synthExpr(self, e);
    return readThrough(self, e, ty, CompatCheck.readValue(self.ctx, ty));
}

/// `value`, the value `e` of type `ty` gives where it is read; when
/// that is what a view reaches, `e` reads through it (`readOf`).
pub fn readThrough(self: *Checker, e: Sexp, ty: TypeId, value: TypeId) Error!TypeId {
    if (value != ty) try readOf(self, e, ty, .{ .value = value });
    return value;
}

/// `e`, of type `ty`, a view through which a place is reached (an
/// element of a viewed slice or `?String`, a header's optional): read
/// through, as no value but the place it reaches.
pub fn reachThrough(self: *Checker, e: Sexp, ty: TypeId, value: TypeId) Error!TypeId {
    if (value != ty) try readOf(self, e, ty, .reach);
    return value;
}

/// Synthesize the operand of a view, clone, member access, index,
/// or method call. The operand is not bound to a name, so a fresh
/// value that owns a resource there would never be dropped.
pub fn synthOperand(self: *Checker, operand: Sexp) Error!TypeId {
    if (try rejectSharedTemporary(self, operand)) return self.t().invalid_id;
    const ty = try PatternCheck.synthExpr(self, operand);
    try rejectResourceTemporary(self, operand, ty);
    return ty;
}

/// `*Name(...)` where nothing binds it: a new allocation whatever its
/// type turns out to be. True when reported.
pub fn rejectSharedTemporary(self: *Checker, operand: Sexp) Error!bool {
    if (!operand.isKind(.share) or !ir.Share.operand(operand).isKind(.call) or ir.Call.callee(ir.Share.operand(operand)) != .src) return false;
    try self.errAt(operand, "this `*{s}` is a temporary that owns a resource, and nothing would drop it; bind it to a name first", .{self.text(ir.Call.callee(ir.Share.operand(operand)))});
    return true;
}

/// Whether a value of `ty` does not copy (`sema.copies`), for a
/// check that rejects `op`, which copies one. Inside a generic body a
/// type holding type parameters may or may not: `op` is then allowed,
/// and every instantiation must supply values that copy
/// (`Requirement.copies`).
pub fn cannotCopy(self: *Checker, ty: TypeId, pos: u32, op: []const u8) Error!bool {
    return switch (sema.copies(self.ctx, ty)) {
        .no => true,
        .yes => false,
        .depends => {
            try requireOf(self, ty, .copies, pos, op);
            return false;
        },
    };
}

/// Whether a value of `ty` moves (`sema.moves`), for a construct
/// that takes such a value rather than reading a copy of it. Inside
/// a generic body a type holding type parameters may or may not: the
/// construct reads it, and every instantiation must supply values
/// that copy (`Requirement.copies`).
pub fn mustTake(self: *Checker, ty: TypeId, pos: u32, op: []const u8) Error!bool {
    return switch (sema.moves(self.ctx, ty)) {
        .yes => true,
        .no => false,
        .depends => {
            try requireOf(self, ty, .copies, pos, op);
            return false;
        },
    };
}

/// Whether a value of `ty` needs cleanup (`sema.typeHasDropGlue`),
/// for a check that rejects `op`, which discards one or keeps it
/// where nothing drops it. Inside a generic body a type holding type
/// parameters may or may not: `op` is then allowed, and every
/// instantiation must supply values that need no cleanup
/// (`Requirement.no_cleanup`).
pub fn needsCleanup(self: *Checker, ty: TypeId, pos: u32, op: []const u8) Error!bool {
    if (sema.typeHasDropGlue(self.ctx, ty)) return true;
    if (sema.maybeDropGlue(self.ctx, ty)) try requireOf(self, ty, .no_cleanup, pos, op);
    return false;
}

/// What the built-in method `m` of the type `owner_sym` declares it
/// needs of the type's parameter `T` (`sema.Needs`, from
/// `resolve.registerBuiltins`), checked at a call on either route it
/// takes, `xs.m(...)` and `List.m(xs, ...)` through the type, where
/// `args` are the type's arguments at the call. A `T` that may or may
/// not meet it, inside a generic body, makes it a requirement on
/// each instance (`Requirement.copies`). An instance the type itself
/// rejects (`resolve.builtinElementError`) was reported where it is
/// spelled or made. False after a diagnostic.
pub fn meetsNeeds(self: *Checker, m: Field, owner_sym: SymbolId, args: []const TypeId, pos: u32, values: []const Sexp) Error!bool {
    const needs = m.needs orelse return true;
    // Only a built-in generic's method declares needs, and every call
    // of one has the type's arguments: a call without them is
    // rejected, never passed unchecked.
    if (args.len == 0) {
        try self.err(pos, "internal error: `{s}.{s}` declares what it needs of `T`, and the call has no type arguments to check", .{ self.ctx.symbols.items[owner_sym].name, m.name });
        return false;
    }
    if (self.isPoison(args[0])) return true;
    const param = args[0];
    switch (needs.t) {
        .copies => if (!try cannotCopy(self, param, pos, needs.op)) return true,
        // A copy kept where no loan is tracked holds no view; one in a
        // generic body asks each instance for none (`Checker.requireNoView`
        // in the ownership checker).
        .plain => if (sema.mayHoldView(self.ctx, param)) {
            const shown = try self.tyName(param);
            try self.err(pos, "{s}, and {s} `{s}` holds a view, which the List would not track: push each element, `!xs.push(y)`", .{ needs.says.into_elements.what, CompatCheck.article(shown), shown });
            return false;
        } else if (!try cannotCopy(self, param, pos, needs.op)) return true,
        .records => return readsRecords(self, m.name, param, pos, if (values.len > 0 and !values[0].isKind(.kwarg)) values[0] else null),
    }
    if ((try resolve.builtinElementError(self.ctx, owner_sym, args)) != null) return true;
    const owner = self.ctx.symbols.items[owner_sym].name;
    const shown = try self.tyName(param);
    switch (needs.says) {
        .element_out => |advice| try self.err(pos, "`{s}.{s}` would copy an element out of a `{s}` of `{s}`, which a copy cannot share; {s}", .{ owner, m.name, owner, shown, advice }),
        .value_out => |advice| try self.err(pos, "`{s}.{s}` returns a copy of the value, and {s} `{s}` {s}, so it can't be copied; {s}", .{ owner, m.name, CompatCheck.article(shown), shown, if (sema.typeHasDropGlue(self.ctx, param)) "owns what it must release" else movesBecause(self, param), advice }),
        .into_elements => |d| try notDuplicated(self, pos, d.what, param, d.loop, d.tail),
        .from_bytes => unreachable,
    }
    return false;
}

/// Whether `elem`, the element of a List that method `method` makes
/// from the bytes `bytes`, is a record (`sema.bytesRecord`); in a
/// generic body, a type parameter's instances must be
/// (`Requirement.records`). Bytes known where the call is written, a
/// string literal or an embedded file, must be a whole number of
/// records: the file's size is known once the module graph finds it
/// (`SemContext.recordEmbedRecord`). False after a diagnostic.
pub fn readsRecords(self: *Checker, method: []const u8, elem: TypeId, pos: u32, bytes: ?Sexp) Error!bool {
    // Bytes written `$embed(path)` here are the file's bytes, not text.
    if (bytes) |b| if (isEmbedCall(self, b)) try self.ctx.recordEmbedBytes(b);
    if (self.ctx.types.get(elem) == .type_var) {
        try ExprCheck.require(self, self.ctx.localSym(self.ctx.types.get(elem).type_var), .records, pos, method);
        return true;
    }
    const shown = try self.tyName(elem);
    var held: std.ArrayList(SymbolId) = .empty;
    try sema.heldTypeVars(self.ctx, elem, &held, self.ctx.arena.allocator());
    if (held.items.len > 0) {
        try self.err(pos, "`{s}` makes each `{s}` from bytes, which takes a type known here or a type parameter, `List[T]`: whether every bit pattern of a `{s}` is one depends on its instance", .{ method, shown, shown });
        return false;
    }
    const head = "`{s}` makes each `{s}` from bytes, so every bit pattern must be {s} `{s}`";
    const a = self.ctx.arena.allocator();
    // A record of `Bool`s or enums is made only from an embedded
    // file's bytes, whose values the module graph checks.
    var checked = false;
    const not = switch (try sema.bytesRecord(self.ctx, elem)) {
        .record => |r| not: {
            const embedded = if (bytes) |b| isEmbedCall(self, b) else false;
            if (r.checks.len > 0 and !embedded) {
                checked = true;
                break :not r.checks[0].not;
            }
            if (bytes) |b| try recordsIn(self, method, shown, r, b);
            return true;
        },
        .not => |n| n,
    };
    const subject = if (not.field.len == 0) try a.print(", and {s} `{s}`", .{ CompatCheck.article(not.shown), not.shown }) else try a.print("; field `{s}` of `{s}` is {s} `{s}`,", .{ not.field, not.owner, CompatCheck.article(not.shown), not.shown });
    const which = if (not.field.len == 0) "" else " which";
    const embed_hint: []const u8 = if (checked) "; an `$embed(path)`'s bytes may make one, since the compiler checks their values" else "";
    switch (not.why) {
        .boolean => try self.err(pos, head ++ "{s}{s} is only 0 or 1{s}", .{ method, shown, CompatCheck.article(shown), shown, subject, which, embed_hint }),
        .enumeration => if (not.field.len == 0)
            try self.err(pos, head ++ ", and `{s}` is an enum, whose values are only its variants'{s}", .{ method, shown, CompatCheck.article(shown), shown, not.shown, embed_hint })
        else
            try self.err(pos, head ++ "; field `{s}` of `{s}` is an enum, whose values are only its variants'{s}", .{ method, shown, CompatCheck.article(shown), shown, not.field, not.owner, embed_hint }),
        .other => try self.err(pos, head ++ "{s}{s} is not an integer, a float, or an object or array of them", .{ method, shown, CompatCheck.article(shown), shown, subject, which }),
        .not_plain => try self.err(pos, head ++ ", and `{s}` is not plain data: it does not copy, or has a `drop`", .{ method, shown, CompatCheck.article(shown), shown, not.shown }),
        .generic => try self.err(pos, head ++ ", and `{s}` is an instance of a generic object; declare an object of its field types", .{ method, shown, CompatCheck.article(shown), shown, not.shown }),
        .not_exact => |obj| if (not.field.len == 0)
            try self.err(pos, head ++ ", and `{s}` is not `exact`, so Zig may lay out its fields in an order of its own: add `exact` to `obj {s}`", .{ method, shown, CompatCheck.article(shown), shown, not.shown, obj })
        else
            try self.err(pos, head ++ "; field `{s}` of `{s}` is {s} `{s}`, which is not `exact`: add `exact` to `obj {s}`", .{ method, shown, CompatCheck.article(shown), shown, not.field, not.owner, CompatCheck.article(not.shown), not.shown, obj }),
        .empty => try self.err(pos, head ++ ", and `{s}` holds no bytes", .{ method, shown, CompatCheck.article(shown), shown, not.shown }),
        .private => |module| try self.err(pos, head ++ "; field `{s}` of `{s}` is private to module `{s}`, which sets it", .{ method, shown, CompatCheck.article(shown), shown, not.field, not.owner, module }),
        .padding_before => |p| try self.err(pos, head ++ ", and `{s}` has padding before field `{s}`: it starts at byte {d}, and {s} `{s}` starts at a multiple of {d}; order the fields so that none needs padding", .{ method, shown, CompatCheck.article(shown), shown, not.owner, not.field, p.at, CompatCheck.article(not.shown), not.shown, p.alignment }),
        .named_none => |none| {
            const value = if (none.variant) |v| try a.print(".{s}", .{v}) else try a.print("{d}", .{none.value});
            try self.err(pos, head ++ "{s}{s} names its none (`none {s} == {s}`), a value no `{s}` holds", .{ method, shown, CompatCheck.article(shown), shown, subject, which, none.field, value, not.shown });
        },
        .padding_after => |p| try self.err(pos, head ++ ", and `{s}` has {d} {s} of padding after field `{s}`, to a multiple of {d}; add a field that fills them", .{ method, shown, CompatCheck.article(shown), shown, not.owner, p.bytes, if (p.bytes == 1) "byte" else "bytes", not.field, p.alignment }),
    }
    return false;
}

/// The bytes `bytes` a call makes records of `size` bytes from, when
/// they are known where it is written: a string literal's, checked
/// here, and an embedded file's, checked once the file is found.
pub fn recordsIn(self: *Checker, method: []const u8, shown: []const u8, record: sema.Record, bytes: Sexp) Error!void {
    const size = record.size;
    if (bytes == .src) {
        const lit = self.text(bytes);
        if (lit.len < 2 or (lit[0] != '"' and lit[0] != '\'')) return;
        const held = CompatCheck.textLiteralBytes(self.ctx.arena.allocator(), lit) orelse return;
        if (held.len % size != 0) try self.errAt(bytes, "`{s}` reads whole `{s}`s, {d} bytes each, and the literal holds {d} bytes", .{ method, shown, size, held.len });
        return;
    }
    if (isEmbedCall(self, bytes)) {
        try self.ctx.recordEmbedRecord(bytes, .{ .size = size, .method = method, .shown = shown, .checks = record.checks });
    }
}

/// Whether `bytes` is written `$embed(path)`: an embedded file's
/// bytes, whole, known where the call is written.
pub fn isEmbedCall(self: *Checker, bytes: Sexp) bool {
    return bytes.isKind(.builtin) and std.mem.eql(u8, self.text(ir.Builtin.name(bytes)), "embed");
}

/// A call of method `m` of a generic type (`owner`, declared in
/// module `module`, null for this one) at the type's arguments `args`
/// meets the bounds the method adds to them (`fun Wrap[T: Print].show(?@)`)
/// and records the witnesses it passes for those that name APIs of a
/// program's own. An argument that holds a type parameter with no
/// bound meets none: each instance would decide, and a call on one
/// reaches no method under a bound. False after a diagnostic.
pub fn meetsOwnerBounds(self: *Checker, m: Field, owner: sema.Symbol, module: ?u32, args: []const TypeId, pos: u32, self_arg: bool) Error!bool {
    if (m.own.bounds.len == 0) return true;
    const a = self.ctx.arena.allocator();
    const home: *const SemContext = if (module) |id| sema.moduleAt(self.ctx, id) orelse self.ctx else self.ctx;
    const home_sym = owner;
    const tparams = home_sym.type_params orelse &.{};
    if (args.len < tparams.len) {
        try self.err(pos, "internal error: `{s}.{s}` is declared under bounds on its type's parameters, and the call has no type arguments to check", .{ owner.name, m.name });
        return false;
    }
    for (args) |arg| if (self.isPoison(arg)) return true;
    var inst_text: std.ArrayList(u8) = .empty;
    try inst_text.print(a, "{s}[", .{owner.name});
    for (args, 0..) |arg, i| try inst_text.print(a, "{s}{s}", .{ if (i > 0) ", " else "", try self.tyName(arg) });
    try inst_text.print(a, "].{s}", .{m.name});
    const inst = inst_text.items;
    for (try goneOnBounds(self, m, module)) |b| {
        if (b.param >= tparams.len) continue;
        const arg = args[b.param];
        const pname = home.symbols.items[tparams[b.param]].name;
        const shown = try self.tyName(arg);
        // In `if $plain(T)` a `T` has what a plain value has.
        const narrowed = try sema.copiesNarrowed(self.ctx, arg, pos, a);
        if (narrowed and b.user_apis.len == 0 and sema.plainApis().supersetOf(sema.implied(b.apis))) continue;
        // A type parameter not checked by its bounds, which each
        // instance decides; a generic declaration's is checked by its
        // bounds, below.
        var held: std.ArrayList(SymbolId) = .empty;
        try sema.reachedTypeVars(self.ctx, arg, &held, a);
        for (held.items) |p| {
            const psym = self.ctx.symbols.items[p];
            if (sema.checkedByBounds(psym) or psym.flags.set_param) continue;
            const needed = try sema.ownerBoundsText(self.ctx, home, a, tparams, &.{b});
            try self.err(pos, "`{s}` needs `{s}`, and `{s}` has no bound: a call reaches a method under a bound only where the bounds of its type's arguments give it; write `[{s}: {s}]`", .{ inst, needed, psym.name, psym.name, needed[std.mem.find(u8, needed, ": ").? + 2 ..] });
            return false;
        }
        const unmet = (try sema.ownerBoundUnmet(self.ctx, b, arg, narrowed)) orelse continue;
        if (unmet == .user) {
            const u = unmet.user;
            const uname = try sema.apiName(self.ctx, u);
            if (try sema.reportStatedUser(self.ctx, pos, arg, u, try a.print("calls `{s}`, which needs `{s}: {s}`", .{ inst, pname, uname }))) return false;
            try self.err(pos, "`{s}` needs `{s}: {s}`, and `{s}` does not provide `{s}`{s}", .{ inst, pname, uname, shown, uname, try sema.unprovidedFix(self.ctx, arg, u) });
            return false;
        }
        const api = unmet.builtin.api;
        const lack = unmet.builtin.lack;
        if (try sema.reportStatedLack(self.ctx, pos, api, lack, try a.print("calls `{s}`, which needs `{s}: {s}`", .{ inst, pname, @tagName(api) }))) {
            // Reported at the parameter.
        } else if (lack.own_eq) {
            try self.err(pos, "`{s}` needs `{s}: {s}`: {s}", .{ inst, pname, @tagName(api), try sema.ownEqUnhashed(self.ctx, lack.ty) });
        } else try self.err(pos, "`{s}` needs `{s}: {s}`, and `{s}` {s}{s}", .{ inst, pname, @tagName(api), shown, sema.cannotDo(api), try sema.lackDetail(self.ctx, a, arg, api, lack) });
        return false;
    }
    const ws = (try sema.argWitnesses(self.ctx, home, m.own.params, args)) orelse return false;
    if (self.expect.current_call) |call| {
        const params = try a.alloc(sema.SymbolRef, m.own.params.len);
        for (m.own.params, params) |p, *out| out.* = home.ref(p);
        try self.ctx.record(.owner_witnesses, call, .{ .params = params, .args = args, .witnesses = ws, .self_arg = self_arg });
    }
    return true;
}

/// The bounds a call of method `m` is checked against: the ones it
/// declares, and each its body was reported for not stating, with which
/// the check goes on as though written (`sema.reportStatedBound`).
fn goneOnBounds(self: *Checker, m: Field, module: ?u32) Error![]const sema.OwnerBound {
    if (module != null) return m.own.bounds;
    const a = self.ctx.arena.allocator();
    var out: std.ArrayList(sema.OwnerBound) = .empty;
    for (m.own.params, 0..) |p, i| {
        if (!self.ctx.stated_errors.contains(p)) continue;
        if (out.items.len == 0) try out.appendSlice(a, m.own.bounds);
        const apis = self.ctx.symbols.items[p].apis;
        for (out.items) |*b| {
            if (b.param == i) {
                b.apis = b.apis.unionWith(apis);
                break;
            }
        } else try out.append(a, .{ .param = @intCast(i), .apis = apis });
    }
    return if (out.items.len > 0) out.items else m.own.bounds;
}

/// The one diagnostic of a form that writes copies of a value it
/// leaves in place (`copy`, `fill`, `[n of x]`, `List.filled`, and
/// `resize`) when the element `elem` does not copy (docs/CORE.md §5,
/// "Only a value that copies is duplicated without `+`"), at `at`, a
/// node or a position. `what` says what the form copies, and `loop`
/// is the loop that makes each element with `+x` instead, which the
/// diagnostic offers, followed by `tail`, when `+x` clones `elem`.
pub fn notDuplicated(self: *Checker, at: anytype, what: []const u8, elem: TypeId, loop: []const u8, tail: []const u8) Error!void {
    const shown = try self.tyName(elem);
    const why = movesBecause(self, elem);
    const args = .{ what, CompatCheck.article(shown), shown, why };
    const plain = "{s}, and {s} `{s}` {s}, so it cannot be copied";
    if (sema.holdsWriteView(self.ctx, elem)) {
        if (@TypeOf(at) == Sexp) return self.errAt(at, plain, args);
        return self.err(at, plain, args);
    }
    if (sema.cloneable(self.ctx, elem) == .no) {
        const fmt = plain ++ ", and it has no clone: write a loop that makes each element anew";
        if (@TypeOf(at) == Sexp) return self.errAt(at, fmt, args);
        return self.err(at, fmt, args);
    }
    const fmt = plain ++ ": write a loop that makes each element with `+x` ({s}){s}";
    const with_loop = .{ what, CompatCheck.article(shown), shown, why, loop, tail };
    if (@TypeOf(at) == Sexp) return self.errAt(at, fmt, with_loop);
    return self.err(at, fmt, with_loop);
}

/// Why a value of `ty`, which does not copy (`sema.copies`), cannot
/// be copied, as a diagnostic says it.
pub fn movesBecause(self: *const Checker, ty: TypeId) []const u8 {
    if (sema.typeHasDropGlue(self.ctx, ty)) return "owns a resource";
    if (sema.holdsWriteView(self.ctx, ty)) return "holds a write view, which has one holder";
    if (self.ctx.types.get(ty) == .any_error) return "is owning";
    if (sema.holdsAnyError(self.ctx, ty)) return "holds an `error`, which is owning";
    return "is unique";
}

/// Every type parameter `ty` holds must meet `req` in each instance.
pub fn requireOf(self: *Checker, ty: TypeId, req: Requirement, pos: u32, op: []const u8) Error!void {
    var held: std.ArrayList(SymbolId) = .empty;
    defer held.deinit(self.ctx.allocator);
    try sema.heldTypeVars(self.ctx, ty, &held, self.ctx.allocator);
    for (held.items) |param| try ExprCheck.require(self, param, req, pos, op);
}

/// The temporary a read view of `operand` (or a slice of it) views,
/// the value itself or the value a field path starts from: it lives
/// in a slot until its statement ends. A view of a branching value
/// that may be a name's value, or a part of a temporary, would copy
/// that value into the slot, which a value that moves (an owner, or
/// a unique value such as one holding a Cell) or a write view must
/// not be: each branch is viewed instead.
pub fn viewTemp(self: *Checker, operand: Sexp) Error!void {
    return viewTempIn(self, operand, .nil);
}

/// `viewTemp` of `operand`, the object of the slice `whole` (or
/// `.nil`), which the hint writes with each branch viewed.
pub fn viewTempIn(self: *Checker, operand: Sexp, whole: Sexp) Error!void {
    const base = if (hands(self, operand).hasStorage()) StmtCheck.placeOf(self, operand).base else operand;
    if (base != .list) return;
    const ty = self.ctx.typeOf(base) orelse return;
    // With the projection, a join that is a read view already
    // (`?(a if c else b)` of `a, b: ?String`) views what each branch
    // views, as `?a if c else ?b` does (Rule J): no slot holds it.
    if (sema.projection() and Projection.spreads(base)) switch (self.ctx.types.get(ty)) {
        .read_view, .string_view => return,
        else => {},
    };
    if (sema.moves(self.ctx, ty) == .yes or self.ctx.types.get(ty) == .write_view) if (!try viewsBranch(self, operand, whole, .read)) return;
    if (viewsArgsOf(self, base, ty)) return;
    try self.ctx.record(.temp_drops, base, {});
}

/// Whether `base` is a call whose result is a read view (`[]T`, `?T`,
/// `?String`, or an optional of one, `(?T)?`) of what it is passed: its
/// callee's `from`, or with none every argument whose type could hold it
/// (CORE §5), or self of a `?@` method (`@pragmas()[i].name` with
/// `pragmas(?@) -> []Pragma from @`; `first(rs).inn.get()`; `m.get(k)`).
/// Such a view holds nothing of its own to drop, so no slot holds it
/// (slow-rows row 9b). What keeps the viewed memory alive is each
/// temporary's own slot: a temporary argument's (`readLeaf`) and a
/// temporary self's (calls.zig), which its statement drops at its end
/// (`make().pragmas()[i]`, `first(mklist())`). A view with no `from` may
/// view any argument, and every temporary argument keeps its slot, so the
/// view lives no longer than any of them. A `?` of such an optional is a
/// copy of it, and keeps the same loans (`sema.TargetWalk.copied`). A call
/// through a function value is typed by its type's parameters as a named
/// callee's is, and is taken alike (`c(mklist()).inn.get()`,
/// `c: ?fun(?List[R]) -> ?R`). Only `[]T!E`, which is not a view, keeps
/// its no-op slot. With the rule on or off alike.
fn viewsArgsOf(self: *Checker, base: Sexp, ty: TypeId) bool {
    if (!base.isKind(.call)) return false;
    const view = switch (self.ctx.types.get(ty)) {
        .optional => |inner| inner,
        else => ty,
    };
    switch (self.ctx.types.get(view)) {
        .slice, .read_view, .string_view => {},
        else => return false,
    }
    return self.ctx.callParamsOf(base) != null;
}

/// A leaf of `e` that is a value a name holds, where `e` hands over
/// branches (`sema.handsOver`): a place, a part of one, or a view.
pub fn namedLeaf(self: *Checker, e: Sexp) ?Sexp {
    if (hands(self, e).kind != .branches) return null;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    sema.valueLeaves(self.ctx.allocator, e, &leaves) catch return e;
    for (leaves.items) |leaf| if (hands(self, leaf).hasStorage()) return leaf;
    return null;
}

/// Synthesize `operand` where its value is only read (`readLeaf`).
pub fn synthReadTemp(self: *Checker, operand: Sexp) Error!TypeId {
    const ty = try PatternCheck.synthExpr(self, operand);
    if (!self.isPoison(ty)) try readLeaf(self, operand);
    return ty;
}

/// `e`, synthesized, is only read. Reading never moves a name: a
/// read passes through a branching value (`a if c else b`, `??`,
/// `catch`, `e!`, `e?`) to its leaves (`sema.valueLeaves`). A value
/// made where it is only read (a call's result, a constructor, `+x`,
/// `<x`, a block or `match` value) is a temporary: one that owns a
/// resource is dropped when its statement ends.
pub fn readLeaf(self: *Checker, e: Sexp) Error!void {
    return readLeafAs(self, e, true);
}

/// `readLeaf`, recording the use of `e` as a read only if `record_use`
/// (a handle given a write view has its use recorded as a view).
pub fn readLeafAs(self: *Checker, e: Sexp, record_use: bool) Error!void {
    // A value a header holds is taken there, not read as a temporary.
    if (e == .list and CompatCheck.sameNode(e, self.expect.held_base)) return recordUse(self, e, .take);
    if (record_use) try recordUse(self, e, .read);
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    // A branching value whose every leaf is made here is itself a
    // value made here: one temporary.
    if (hands(self, e).kind == .branches) try sema.valueLeaves(self.ctx.allocator, e, &leaves) else try leaves.append(self.ctx.allocator, e);
    for (leaves.items) |leaf| {
        const leaf_hands = hands(self, leaf);
        // A name's value, or a part of one, is read where it is.
        if (leaf_hands.hasStorage()) {
            if (leaves.items.len > 1) try self.ctx.record(.in_place_reads, leaf, {});
            continue;
        }
        if (leaf_hands.kind != .made) continue;
        // A literal, `none`, or a function lives for the whole program.
        if (leaf == .src) continue;
        const ty = self.ctx.typeOf(leaf) orelse continue;
        if (self.isPoison(ty) or sema.isReadOrWriteView(self.ctx, ty)) continue;
        // A fallible value's temporary holds what it gives on success.
        const held = switch (self.ctx.types.get(ty)) {
            .fallible => |inner| inner.ok,
            else => ty,
        };
        if (try needsCleanup(self, held, self.startOf(leaf), "leaves a temporary")) try self.ctx.record(.temp_drops, leaf, {});
    }
}

/// A fresh value (a call result, `*x`, `+x`, `<x`, ...) that owns a
/// resource, where nothing takes ownership of it.
pub fn rejectResourceTemporary(self: *Checker, operand: Sexp, ty: TypeId) Error!void {
    if (hands(self, operand).hasStorage() or !(try needsCleanup(self, ty, self.startOf(operand), "leaves a temporary"))) return;
    if (try writeEachLeaf(self, operand)) |fix| return self.errAt(operand, "this `{s}` may be {s}, which a write view reaches only through each leaf: write `{s}`", .{ try self.tyName(ty), fix.leaves, fix.join });
    try self.errAt(operand, "this `{s}` is a temporary that owns a resource, and nothing would drop it; bind it to a name first", .{try self.tyName(ty)});
}

/// For an inline join `operand` whose every leaf a name holds, the
/// join with a `!` on each leaf, `(!a if c else !b)`, and the leaves
/// named (`` `a` or `b` ``); null for any other value, and for one that
/// unwraps on the way (`o ?? b`): a write view cannot give up what an
/// optional holds, so only a name bound first reaches it.
fn writeEachLeaf(self: *Checker, operand: Sexp) Error!?struct { join: []const u8, leaves: []const u8 } {
    if (!Projection.spreads(operand)) return null;
    const a = self.ctx.arena.allocator();
    const sp = self.ctx.span(operand);
    const text = self.ctx.source[sp.start..sp.end];
    if (std.mem.indexOfScalar(u8, text, '\n') != null) return null;
    const Unwraps = struct {
        found: bool = false,
        pub fn join(v: *@This(), node: Sexp) Error!void {
            if (node.isKind(.@"??") or node.isKind(.@"catch") or node.isKind(.propagate_none)) v.found = true;
        }
        pub fn leaf(_: *@This(), _: *Sexp, _: ?sema.ValuePart.Via) Error!void {}
    };
    var unwraps: Unwraps = .{};
    var root = operand;
    try sema.eachYieldedLeaf(a, self.ctx.source, &root, null, &unwraps);
    if (unwraps.found) return null;
    var leaves: std.ArrayList(Sexp) = .empty;
    try sema.yieldedLeaves(a, self.ctx.source, operand, &leaves);
    var places: std.ArrayList(Sexp) = .empty;
    var written: std.ArrayList([]const u8) = .empty;
    var named: std.ArrayList(u8) = .empty;
    for (leaves.items) |leaf| {
        const x = if (leaf.isKind(.read) and self.ctx.source[self.ctx.span(leaf).start] != '?') ir.Read.operand(leaf) else leaf;
        switch (hands(self, x).kind) {
            .jump, .none => continue,
            .place => {},
            else => return null,
        }
        const shown = CallCheck.sourceText(self, x);
        try places.append(a, x);
        try written.append(a, try std.fmt.allocPrint(a, "!{s}", .{shown}));
        try named.print(a, "{s}`{s}`", .{ if (named.items.len > 0) " or " else "", shown });
    }
    if (places.items.len == 0) return null;
    return .{ .join = try std.fmt.allocPrint(a, "({s})", .{try spliced(self, operand, places.items, written.items)}), .leaves = named.items };
}

pub fn synthMember(self: *Checker, e: Sexp) Error!TypeId {
    const obj = ir.Member.object(e);
    // The place the projection made `?e` of, its object typed as found,
    // where it was found no module, number type, or type to name.
    if (sema.projection()) if (Projection.typedObject(self, obj)) |obj_ty| {
        const saved = self.expect.in_place;
        defer self.expect.in_place = saved;
        self.expect.in_place = obj;
        self.expect.view_used = obj;
        return CallCheck.memberOf(self, e, obj, obj_ty);
    };
    const field_node = ir.Member.name(e);
    const field = self.text(field_node);
    const pos = srcPos(field_node, self.startOf(obj));
    if (try dotBeforeMember(self, obj)) return self.t().invalid_id;
    const saved_in_place = self.expect.in_place;
    defer self.expect.in_place = saved_in_place;
    self.expect.in_place = obj;

    if (try CallCheck.moduleMember(self, obj, field, pos)) |ty| return ty;
    if (try numberType(self, obj)) |ty| return numberLimit(self, obj, ty, field, pos);
    if (try CallCheck.namedType(self, obj)) |nt| {
        const ty = try CallCheck.typeMember(self, e, nt, field, pos);
        if (nt.sym.flags.error_set and !self.isPoison(ty)) try self.ctx.record(.error_members, e, {});
        return ty;
    }
    // A field of a temporary is read where it stands, and the
    // statement drops the temporary. Taking an owning field out of it
    // is taking a part of its parent, which the ownership checker
    // rejects.
    self.expect.view_used = obj;
    const saved_path_object = self.expect.path_object;
    defer self.expect.path_object = saved_path_object;
    self.expect.path_object = obj;
    if (!hands(self, obj).hasStorage()) {
        const obj_ty = try synthReadTemp(self, obj);
        self.expect.path_object = saved_path_object;
        if (sema.projection()) if (try Projection.place(self, e, obj_ty)) |ty| return ty;
        return CallCheck.memberOf(self, e, obj, obj_ty);
    }
    // A field read of a group as written reads the field's parameter
    // once the group is rewritten (`rig.GroupUse`).
    if (self.in_group_body and obj == .src) if (CallCheck.lookupQuiet(self, obj)) |id| if (self.ctx.symbols.items[id].flags.group) {
        const saved = self.expect.group_member;
        defer self.expect.group_member = saved;
        self.expect.group_member = obj.src.pos;
        const mark = self.ctx.diagnostics.items.len;
        const ty = try CallCheck.memberOf(self, e, obj, try synthOperand(self, obj));
        const read = self.ctx.diagnostics.items.len == mark and e.list.id != 0;
        try self.group_uses.append(self.ctx.allocator, .{ .group = self.ctx.symbols.items[id].decl_pos, .pos = obj.src.pos, .member = if (read) e.list.id else 0 });
        return ty;
    };
    const obj_ty = try synthOperand(self, obj);
    self.expect.path_object = saved_path_object;
    if (sema.projection()) if (try Projection.place(self, e, obj_ty)) |ty| return ty;
    return CallCheck.memberOf(self, e, obj, obj_ty);
}

/// `U8.max`, `Int.min`, `F64.max`: the greatest or least value of a
/// number type, a constant of it. A float's least is the most
/// negative finite value. A float type's `nan` and `inf` are constants
/// too: its NaN and its positive infinity.
pub fn numberLimit(self: *Checker, obj: Sexp, ty: TypeId, field: []const u8, pos: u32) Error!TypeId {
    if (self.isPoison(ty)) return ty;
    if (std.mem.eql(u8, field, "min") or std.mem.eql(u8, field, "max")) return ty;
    if (self.ctx.types.get(ty) == .float and (std.mem.eql(u8, field, "nan") or std.mem.eql(u8, field, "inf"))) return ty;
    // `Int.parse` uncalled: a function the prelude declares on the type.
    if (try CallCheck.builtinOwnerOfValue(self, ty)) |owner| if (try CallCheck.preludeMethodOf(self, owner, field)) |m| if (m.field.self_mode == .none) {
        try self.err(pos, "`{s}.{s}` is a function of the type, not a value: call it, `{s}.{s}(...)`, or write a closure that does", .{ CallCheck.sourceText(self, obj), field, CallCheck.sourceText(self, obj), field });
        return self.t().invalid_id;
    };
    try self.err(pos, "a number type has no member `{s}`; its limits are `{s}.min` and `{s}.max`", .{ field, CallCheck.sourceText(self, obj), CallCheck.sourceText(self, obj) });
    return self.t().invalid_id;
}

/// The number type `obj` names: a built-in one (`U8`), or an alias
/// of one (`type Byte = U8`); null for anything else.
pub fn numberType(self: *Checker, obj: Sexp) Error!?TypeId {
    if (obj.isKind(.member)) return CallCheck.importedNumberAlias(self, obj);
    if (obj != .src) return null;
    const id = CallCheck.lookupQuiet(self, obj) orelse {
        if (!resolve.isNumericTypeName(self.text(obj))) return null;
        var r = self.resolver();
        return try r.resolveType(obj);
    };
    const sym = self.ctx.symbols.items[id];
    if (sym.kind != .type_alias or !sema.isNumeric(self.ctx, sym.ty)) return null;
    try self.ctx.recordName(obj, id);
    return sym.ty;
}

/// The instance of generic `sym_id` at `args`, checked like a spelled
/// one: the built-in generics' element rules, and every generic's
/// requirements (through its instantiation site).
pub fn instantiate(self: *Checker, gref: SymbolRef, args: []const TypeId, pos: u32) Error!TypeId {
    if (gref == self.ctx.builtins.simd) return resolve.simdInstance(self.ctx, args, pos);
    if (gref == self.ctx.builtins.slot) return resolve.slotInstance(self.ctx, args, pos);
    if (self.ctx.owns(gref)) if (try resolve.builtinElementError(self.ctx, gref.sym, args)) |msg| try self.err(pos, "{s}", .{msg});
    const ty = try self.ctx.intern(.{ .parameterized_nominal = .{ .sym = gref, .args = try self.ctx.dupeIds(args) } });
    if (!sema.containsTypeVar(self.ctx, ty)) {
        // An instance first made here, in an expression, is checked as a
        // written one is (`resolve`'s `instance_stacking`).
        if (try self.ctx.addInstance(ty, pos)) try sema.checkInstanceStacked(self.ctx, ty, pos);
    } else {
        // Made in a generic body at its type parameters: each instance of
        // the body makes this one, which meets its bounds by the body's
        // (as `resolve` checks a spelled one).
        if (sema.symbolAt(self.ctx, gref).type_params != null) _ = try sema.checkBounds(self.ctx, sema.paramRefs(self.ctx, gref), self.ctx.types.get(ty).parameterized_nominal.args, pos, .{ .type = ty });
        _ = try self.ctx.addUse(ty, StdFormCheck.bodyRef(self), pos);
    }
    return ty;
}

/// Record the instance `ty` of a generic type a constructor makes from the
/// type expected of it (`Wrap(v: 3)` passed to a generic function), which a
/// check taken back may alone have spelled.
fn noteMade(self: *Checker, gref: SymbolRef, ty: TypeId, pos: u32) Error!void {
    if (!sema.containsTypeVar(self.ctx, ty)) {
        if (try self.ctx.addInstance(ty, pos)) try sema.checkInstanceStacked(self.ctx, ty, pos);
    } else if (try self.ctx.addUse(ty, StdFormCheck.bodyRef(self), pos)) {
        if (sema.symbolAt(self.ctx, gref).type_params != null) _ = try sema.checkBounds(self.ctx, sema.paramRefs(self.ctx, gref), self.ctx.types.get(ty).parameterized_nominal.args, pos, .{ .type = ty });
    }
}

/// `module.function(args)` or `module.Type(fields)`.
pub fn crossModuleCall(self: *Checker, module_sym: SymbolId, name: []const u8, pos: u32, args: []const Sexp, ct: ?Sexp) Error!TypeId {
    const module_name = self.ctx.symbols.items[module_sym].name;
    const found = (try CallCheck.foreignSymbol(self, module_sym, name, pos)) orelse return CallCheck.skipCall(self, args);
    const qualified = try self.ctx.arena.allocator().print("{s}.{s}", .{ module_name, name });
    switch (found.sym.kind) {
        .type_alias => return StdFormCheck.aliasCall(self, self.expect.current_call orelse Sexp.nil, self.expect.callee_node orelse Sexp.nil, qualified, try sema.importType(self.ctx, found.ctx, found.sym.ty, found.module_id), args, pos),
        .function, .@"extern" => {
            const local = try sema.importType(self.ctx, found.ctx, found.sym.ty, found.module_id);
            const fty = self.ctx.types.get(local);
            if (fty != .function) return CallCheck.badCall(self, args, pos, "`{s}` cannot be called", .{qualified});
            var info = CallCheck.paramsOf(found.sym, found.ctx.source);
            info.waits = sema.duration.waits(found.ctx, name);
            const f = (try CallCheck.instantiateCall(self, fty.function, ct, args, info, 0, qualified, pos, false, .empty, null)) orelse return CallCheck.skipCall(self, args);
            if (found.sym.kind == .function) try StdFormCheck.noteTarget(self, found.module_id, found.sym.decl_pos, found.sym.flags.inline_marked, .empty);
            // A generic function's callee has the instance's signature.
            try StdFormCheck.noteCallee(self, f);
            self.expect.view_call = true;
            const mark = self.ctx.diagnostics.items.len;
            try CallCheck.checkArgs(self, args, f, info, qualified, pos, .{ .origins = found.sym.origins, .declared = fty.function.params });
            // `time.duration` of a form that cannot fail gives the
            // plain `Duration` (docs/design/datetime.md §5.2), unwrapped
            // as a maker's call of constants is (`sema.ConstMaker`); one
            // whose form has an error of its own asks for no `!` besides.
            if (sema.duration.isMaker(found.ctx, name) and self.ctx.diagnostics.items.len > mark) return self.t().invalid_id;
            if (sema.duration.isMaker(found.ctx, name)) if (self.expect.current_call) |call| if (!StdFormCheck.formFolds(self, call, args) and ir.Call.task(call) == .nil) {
                try self.ctx.record(.const_makers, call, f.returns);
                return switch (self.ctx.types.get(f.returns)) {
                    .fallible => |fl| fl.ok,
                    else => f.returns,
                };
            };
            return f.returns;
        },
        .nominal_type => if (ct == null) return CallCheck.construct(self, found.id, args, pos, TypeSubst.empty, .{ .ctx = found.ctx, .module_id = found.module_id }) else return CallCheck.badCall(self, args, ct.?, "`{s}` is not a generic type; it takes no type arguments", .{qualified}),
        .generic_type => {
            const nt = try CallCheck.foreignGeneric(self, found);
            return StdFormCheck.constructGeneric(self, self.expect.callee_node orelse Sexp.nil, nt.ref(self.ctx), args, qualified, pos);
        },
        else => return CallCheck.badCall(self, args, pos, "`{s}` cannot be called", .{qualified}),
    }
}

/// Whether `node` is the `?p`, `!p`, or `<p` of `?p.m(...)`,
/// `!p.m(...)`, or `<p.m(...)`, written before the call rather than
/// in parentheses.
pub fn isSelfSigil(self: *Checker, node: Sexp) bool {
    const p = self.ctx.parser orelse return false;
    return p.marked(.self_sigil, node);
}

/// Whether `recv`'s `?` is one a `?` before a block (`?match n`) put on
/// a leaf's self, which the source does not write there.
fn blockSelf(self: *const Checker, recv: Sexp) bool {
    return recv.isKind(.read) and self.madeRead(recv) and self.writtenRead(recv);
}

/// `?p.m(...)`, `!p.m(...)`, or `<p.m(...)` where `m` takes no
/// self the sigil could apply to.
pub fn misplacedSigil(self: *Checker, recv: Sexp, method: []const u8, why: []const u8) Error!void {
    const which = if (blockSelf(self, recv)) " before the block" else "";
    try self.errAt(recv, "`{s}` {s}; remove the `{s}`{s}", .{ method, why, CompatCheck.sigilText(recv), which });
}

/// `!p.f(...)` or `<p.f[i](...)`, where `f` is a field holding
/// functions: there is no self for the sigil. A `!` before a call
/// whose value is a `Bool` was meant as negation.
pub fn fieldCallSigil(self: *Checker, recv: Sexp, field: []const u8, what: []const u8, fn_ty: TypeId) Error!void {
    const returns: ?TypeId = if (sema.ownedClosureFn(self.ctx, fn_ty)) |f| f.returns else switch (self.ctx.types.get(sema.unwrapViews(self.ctx, fn_ty))) {
        .function => |f| f.returns,
        else => null,
    };
    if (recv.isKind(.write) and returns == self.t().bool_id) {
        return self.errAt(recv, "`{s}` is {s}, not a method that takes `self`; for negation use `not`", .{ field, what });
    }
    if (recv.isKind(.read)) return self.errAt(recv, "`{s}` is {s}, not a method that takes `self`; remove the `?`, or make a view of the call's result with `?({s})`", .{ field, what, try FlowCheck.callWith(self, recv, CallCheck.sourceText(self, ir.Read.operand(recv)), field) });
    try self.errAt(recv, "`{s}` is {s}, not a method that takes `self`; remove the `{s}`", .{ field, what, CompatCheck.sigilText(recv) });
}

/// `?p.m(...)`, `!p.m(...)`, and `<p.m(...)` (see
/// `Parser.selfSigil`): the sigil is the self mode of `m`, so
/// a `!` before a method that only reads is the habit of `!` as
/// negation, and a `!` call whose `Bool` value is used is written
/// `(!p).m(...)` so it never reads as one: a `!` is rejected wherever
/// reading it as `not` would also type-check. `returns` is the result
/// with self's type arguments applied, so `!flags.remove(0)` on a
/// `List[Bool]` is a `Bool`, while inside a generic body, where they
/// are parameters, a `T` stays a `T`. A `?` spells out the read self
/// a call takes anyway. Returns whether it reported an error.
pub fn checkSelfSigil(self: *Checker, recv: Sexp, mode: SelfMode, returns: TypeId, method: []const u8) Error!bool {
    if (!isSelfSigil(self, recv)) return false;
    const place = ir.get(recv, .operand);
    const at = self.ctx.span(place);
    const name = diag.textOf(self.ctx.source, at);
    if (recv.isKind(.read)) {
        if (mode == .read) return false;
        if (blockSelf(self, recv)) {
            try self.errAt(recv, "`{s}` {s} `self`, which the `?` before the block only reads: remove that `?`", .{ method, if (mode == .write) "writes" else "consumes" });
            return true;
        }
        const hint = if (returns == self.t().void_id) "" else try self.ctx.arena.allocator().print("; to make a view of the call's result, write `?({s})`", .{try FlowCheck.callWith(self, recv, name, method)});
        if (mode == .write) {
            try self.errAt(recv, "`{s}` writes `self`: write `{s}`{s}", .{ method, try FlowCheck.writeCallText(self, recv, method, returns), hint });
        } else try self.errAt(recv, "`{s}` consumes `self`: write `{s}`{s}", .{ method, try FlowCheck.callWith(self, recv, try self.ctx.arena.allocator().print("<{s}", .{name}), method), hint });
    } else if (recv.isKind(.write)) switch (mode) {
        .write => {
            if (!FlowCheck.usesValue(self, recv, returns)) return false;
            // `!(!b).m(...)` whose value is used: self is a write
            // view already, so the outer `!` is the one to remove,
            // not to parenthesize.
            if (place.isKind(.write)) {
                const viewed = CallCheck.sourceText(self, ir.get(place, .operand));
                const call = if (self.expect.current_call) |c| try spliced(self, c, &.{recv}, &.{CallCheck.sourceText(self, recv)[1..]}) else try self.ctx.arena.allocator().print("(!{s}).{s}(...)", .{ viewed, method });
                try self.errAt(recv, "`(!{s})` already makes a write view of `{s}`: remove the outer `!` and write `{s}`", .{ viewed, viewed, call });
                return true;
            }
            if (!FlowCheck.parenthesized(self, recv, returns)) return false;
            const long = try self.ctx.arena.allocator().print("({s})", .{CallCheck.sourceText(self, recv)});
            const call = if (self.expect.current_call) |c| try spliced(self, c, &.{recv}, &.{long}) else try self.ctx.arena.allocator().print("{s}.{s}(...)", .{ long, method });
            // Under `not` the negation is meant: only its long form.
            if (self.expect.current_call) |c| if (CompatCheck.sameSite(c, self.expect.not_operand)) {
                try self.errAt(recv, "`!` makes a write view of `{s}` and never negates: write `not {s}`", .{ name, call });
                return true;
            };
            try self.errAt(recv, "`!` makes a write view of `{s}` and never negates: write `{s}` for what `{s}` returns, or `not {s}` for its opposite", .{ name, call, method, call });
        },
        else => if (returns == self.t().bool_id) {
            try self.errAt(recv, "`{s}` does not write `self`; for negation use `not`", .{method});
        } else try self.errAt(recv, "`{s}` does not write `self`; remove the `!`", .{method}),
    } else switch (mode) {
        .value => return false,
        .write => try self.errAt(recv, "`{s}` does not consume `self`; it writes it: `{s}`, and its result needs no `<`", .{ method, try FlowCheck.writeCallText(self, recv, method, returns) }),
        else => try self.errAt(recv, "`{s}` does not consume `self`; remove the `<`: a call's result moves without it", .{method}),
    }
    return true;
}

/// Whether a write self `recv` of kind `kind` is a write view,
/// which a write method writes through.
pub fn writesThrough(self: *Checker, recv: Sexp, kind: CompatCheck.SelfTypeKind) bool {
    if (kind == .write_view) return true;
    const ty = self.ctx.typeOf(recv) orelse return false;
    return self.ctx.types.get(ty) == .write_view;
}

/// A write method called on a temporary (a value made here, a part
/// of one, or a branching value made in every branch) with no `!`:
/// every change is marked by `!` (Core sentences 4 and 9), which
/// makes a write view of the temporary.
pub fn writeOfTemporary(self: *Checker, recv: Sexp, method: []const u8, returns: TypeId) Error!void {
    const shown = try plainText(self, recv);
    const a = self.ctx.arena.allocator();
    const viewed = if (sigilReaches(recv)) try a.print("!{s}", .{shown}) else try a.print("!({s})", .{shown});
    const call = try FlowCheck.callWith(self, recv, if (FlowCheck.parenthesized(self, recv, returns)) try a.print("({s})", .{viewed}) else viewed, method);
    // A `!` that is there but does not reach self.
    const outer = self.expect.outer_write;
    if (outer.isKind(.call) and CompatCheck.sameNode(ir.Call.callee(outer), self.expect.self_of)) {
        return self.errAt(recv, "`{s}` changes `self`, a temporary no name holds; the `!` here makes a write view of what `{s}` returns, not of `self`: write `{s}`", .{ method, method, call });
    }
    try self.errAt(recv, "`{s}` changes `self`, a temporary no name holds; add `!`: `{s}`", .{ method, call });
}

/// Whether `!` written before `recv` followed by a method call views
/// `recv` as self (self-sigil rule, `rig.Parser`): a
/// postfix chain with no method call in it, or else `recv` must be
/// parenthesized (`!(+s).bump()`, `!(a.make()).bump()`).
pub fn sigilReaches(recv: Sexp) bool {
    switch (recv.kind() orelse return true) {
        .call, .member, .index, .inst, .array => {},
        else => return false,
    }
    var p = recv;
    while (true) switch (p.kind() orelse return true) {
        .member, .index, .inst => p = ir.get(p, .object),
        .call => return !rig.isMethodCallee(ir.Call.callee(p)),
        else => return true,
    };
}

/// Whether `e`, a value that branches, is a write view: each of its
/// branches is a write view (`!a if c else !b`), a handle included.
pub fn isWriteViewValue(self: *Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    return self.ctx.types.get(ty) == .write_view;
}

/// Why a self that changes through a shared handle is marked, for
/// a diagnostic that asks for the mark; empty for any other self.
pub fn markNote(self: *Checker, recv: Sexp) []const u8 {
    const ty = self.ctx.typeOf(recv) orelse return "";
    if (!sema.changesByMark(self.ctx, ty)) return "";
    const held = sema.unwrapAccess(self.ctx, ty);
    if (sema.chanValue(self.ctx, held) != null) return ": a channel changes as it sends and receives, and a change through a shared handle is marked with `!`";
    return switch (self.ctx.types.get(held)) {
        .parameterized_nominal => |pn| if (pn.sym == self.ctx.builtins.cell)
            ": changing a shared Cell is marked with `!`"
        else if (pn.sym == self.ctx.builtins.signal)
            ": changing a shared Signal is marked with `!`"
        else
            ": changing a Cell it holds is marked with `!`",
        else => ": changing a Cell it holds is marked with `!`",
    };
}

/// Self rules: `?@` is viewed implicitly; `!@` needs an explicit
/// `!x.m()`; a consuming `<@` needs an explicit `<x.m()`. Write and
/// consuming selves are refused through `?T` and `*T`.
pub fn checkSelfMode(self: *Checker, recv: Sexp, mode: SelfMode, kind: CompatCheck.SelfTypeKind, method: []const u8, pos: u32, returns: TypeId) Error!void {
    const shape = selfShape(self, recv);
    switch (mode) {
        .read => if (shape == .move_explicit) {
            try self.err(pos, "method `{s}` takes `self` as a read view; cannot move", .{method});
        } else if (self.ctx.typeOf(recv)) |ty| {
            _ = try writeViewRead(self, recv, ty, .{ .read_self = method });
        },
        .write => {
            if (kind == .read_view) return self.err(pos, "method `{s}` needs a write view of `self`; a read view cannot become a write view", .{method});
            if (kind == .shared and !sema.changesByMark(self.ctx, self.ctx.typeOf(recv) orelse sema.type_invalid)) return self.err(pos, "cannot call method `{s}`, which writes `self`, through a shared handle (`*T`); other handles may exist. To change a value that handles share, hold it in a `Cell[T]`.", .{method});
            switch (shape) {
                .write_explicit => {},
                // A value made here, or a part of one, is a temporary
                // no name holds, which a write method changes only
                // where `!` views it (`!mk().bump()`). A write view
                // made here writes through.
                .made => if (!writesThrough(self, recv, kind)) try writeOfTemporary(self, recv, method, returns),
                // A branch that is a write view writes through it; one
                // that is a name's value would be written as a copy.
                // (One that owns a resource is reported as a temporary
                // nothing drops.)
                .branches => if (kind != .write_view and !isWriteViewValue(self, recv) and !ownsResource(self, recv)) {
                    const leaf = namedLeaf(self, recv) orelse recv;
                    try self.errAt(recv, "method `{s}` writes `self`, and `{s}` may be `{s}`, a value a name holds, which the call would write as a copy; call `{s}` on the name in each branch", .{ method, CallCheck.sourceText(self, recv), CallCheck.sourceText(self, leaf), method });
                },
                .read_explicit => try self.err(pos, "method `{s}` needs a write view of `self`, not a read view; write `{s}`{s}", .{ method, try FlowCheck.writeCallText(self, recv, method, returns), markNote(self, recv) }),
                .move_explicit => try self.err(pos, "method `{s}` needs a write view of `self`, not a move; write `{s}`", .{ method, try FlowCheck.writeCallText(self, recv, method, returns) }),
                // A binding that already holds a write view (`x: !T`,
                // `!@`) passes it on visibly too.
                .place => if (kind != .write_view and hands(self, recv).kind == .part_of_made) {
                    try writeOfTemporary(self, recv, method, returns);
                } else if (kind != .write_view) {
                    try self.err(pos, "method `{s}` needs a write view of `self`; write `{s}`{s}", .{ method, try FlowCheck.writeCallText(self, recv, method, returns), markNote(self, recv) });
                } else {
                    const name = CallCheck.sourceText(self, recv);
                    try self.errAt(recv, "write `{s}`: the call writes `{s}`", .{ try FlowCheck.writeCallText(self, recv, method, returns), name });
                },
            }
        },
        .value => {
            switch (kind) {
                // A view of a value that copies is copied out, as
                // where a value is expected (Core §4).
                .read_view, .write_view => if (!copiesThrough(self, recv)) {
                    // An API object's view: only its box gives the
                    // value up.
                    if (self.ctx.typeOf(recv)) |rt| if (sema.objectHeld(self.ctx, sema.unwrapViews(self.ctx, rt)) orelse sema.objectHeld(self.ctx, rt)) |ov| {
                        const call = CallCheck.sourceText(self, self.expect.current_call orelse recv);
                        const box = try sema.objectSpelling(self.ctx, self.ctx.arena.allocator(), ov.object);
                        return self.err(pos, "`{s}{s}` consumes self, and `{s}` is a `{s}`, a view: only a box, `^{s}`, gives its value up", .{ if (std.mem.startsWith(u8, call, "<")) "" else "<", call, CallCheck.sourceText(self, CompatCheck.stripSigil(recv)), try self.tyName(rt), box });
                    };
                    return self.err(pos, "method `{s}` consumes `self`; cannot consume through a view", .{method});
                },
                .shared => return self.err(pos, "method `{s}` consumes `self`; cannot consume the inner value through a shared handle (`*T`) — other handles may still reference it", .{method}),
                else => {},
            }
            switch (shape) {
                // A branching value is taken leaf by leaf: a name
                // there is moved with `<` (the ownership checker).
                .move_explicit, .made, .branches => {},
                .read_explicit, .write_explicit => try self.err(pos, "method `{s}` consumes `self`; a view cannot give it up; write `{s}`", .{ method, try FlowCheck.callWith(self, recv, try self.ctx.arena.allocator().print("<{s}", .{try plainText(self, selfPlace(recv))}), method) }),
                // A place whose value copies is read, as an argument
                // is: the call takes a copy (Core sentence 1).
                .place => if (!copiesValue(self, recv) and !copiesThrough(self, recv)) switch (sema.moveSource(self.ctx, recv)) {
                    .binding, .capture => try self.err(pos, "method `{s}` consumes `self`; write `{s}`", .{ method, try FlowCheck.callWith(self, recv, try self.ctx.arena.allocator().print("<{s}", .{CallCheck.sourceText(self, recv)}), method) }),
                    .made_part => try self.errAt(recv, "method `{s}` consumes `self`, and `{s}` is a part of a temporary its statement drops; bind the value to a name first", .{ method, CallCheck.sourceText(self, recv) }),
                    else => try self.errAt(recv, "method `{s}` takes its self with `<@`, and `<` cannot move `{s}` out of the value that holds it; exchange it out first: `swap(!{s}, v).{s}(...)`", .{ method, CallCheck.sourceText(self, recv), CallCheck.sourceText(self, recv), method }),
                },
            }
        },
        .none => {},
    }
}

pub fn checkExpr(self: *Checker, e: Sexp, expected: TypeId) Error!void {
    const mark = self.ctx.diagnostics.items.len;
    try checkExprAgainst(self, e, expected);
    // A branching value, or a path from one, that goes where it
    // stands as a view is viewed there (`viewedInPlace`); a function's
    // result hands its views to the caller. A branch reported with an
    // exact fix names what to write.
    if (viewedBranch(e) == .nil or StmtCheck.isReturnLeaf(self, e)) return;
    for (self.ctx.diagnostics.items[@min(mark, self.ctx.diagnostics.items.len)..]) |d| if (d.fix) |f| if (f.kind == .exact) return;
    if (viewedInPlace(self, e, expected)) |kind| {
        if (kind == .read and try plainArgCopy(self, e)) return;
        _ = try viewsBranch(self, e, .nil, kind);
    }
}

/// Whether `e`, an argument passed bare where a read view goes, is a
/// branching value of plain data, or a path from one (`viewedBranch`):
/// a value made there, a copy of whichever leaf it gives, which the call
/// views as a temporary, as it views a call's result (`viewByRows`).
/// The copy is the value a view of the leaf would read: plain data
/// owns nothing and views nothing. A sigil written on the branch,
/// `?(a if c else b)`, still views it in place (`viewsBranch`).
pub fn plainArgCopy(self: *Checker, e: Sexp) Error!bool {
    if (!CompatCheck.sameExpr(e, self.expect.view_arg)) return false;
    const root = viewedBranch(e);
    if (root == .nil) return false;
    return isPlainData(self, self.ctx.typeOf(root) orelse return false);
}

/// Whether `ty` is plain data (`sema.isPlain`) in every instance: it
/// holds no type parameter.
pub fn isPlainData(self: *Checker, ty: TypeId) Error!bool {
    return !self.ctx.typeInfo(ty).has_type_var and try sema.isPlain(self.ctx, ty);
}

/// The plain data `T` that `e` is checked as where a read view `?T`
/// goes (`expected`): `e` is an argument passed bare whose value its
/// leaves give, each checked against the type its context gives (an
/// `if`, a `match`, `??`, `catch`, a block, or a loop's value), and
/// whose value is no view of its own (`?a if c else ?b` goes as the
/// view it is). The value is made there, and the call views it as a
/// temporary (`plainArgCopy`). Null for any other.
pub fn plainArgValue(self: *Checker, e: Sexp, expected: TypeId) Error!?TypeId {
    if (!CompatCheck.sameExpr(e, self.expect.view_arg)) return null;
    switch (e.kind() orelse return null) {
        .@"if", .match, .@"??", .@"catch", .block, .raw_block, .@"while", .@"for", .labeled => {},
        else => return null,
    }
    const inner = switch (self.ctx.types.get(expected)) {
        .read_view => |inner| inner,
        else => return null,
    };
    if (!try isPlainData(self, inner)) return null;
    if (sema.isReadOrWriteView(self.ctx, try FlowCheck.synthQuiet(self, e))) return null;
    return inner;
}

/// How `e`, checked against `expected`, goes where it stands as a
/// view, by a positive list: passed on to write where a write view goes
/// (bound, passed, or stored as one), and viewed to read where a read
/// view goes (`?T`, `[]T`, `?String`) and it is read in place
/// (`readsInPlace`). Null where it is copied or read as a value.
pub fn viewedInPlace(self: *Checker, e: Sexp, expected: TypeId) ?Checker.ViewKind {
    if (self.isPoison(expected)) return null;
    return switch (self.ctx.types.get(liftTarget(self, expected))) {
        .write_view => .write,
        .read_view, .slice, .string_view => if (readsInPlace(self, e)) .read else null,
        else => null,
    };
}

/// Whether a branching value `e`, or a path from one (`viewedBranch`),
/// is read where it stands when a view of it is used: a leaf of the
/// branch (`sema.valueLeaves`) is a write view, which narrows, or a
/// value that is no view. A branch whose every leaf is a read view (a
/// `?T`, a `[]T`, a `?String`, or an optional of one) copies the view it
/// takes, so it is read as a value.
pub fn readsInPlace(self: *Checker, e: Sexp) bool {
    const root = viewedBranch(e);
    if (root == .nil) return false;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    sema.valueLeaves(self.ctx.allocator, root, &leaves) catch return true;
    for (leaves.items) |leaf| {
        const ty = self.ctx.typeOf(leaf) orelse continue;
        switch (self.ctx.types.get(liftTarget(self, ty))) {
            .read_view, .slice, .string_view, .static, .none_literal, .noreturn, .invalid, .unknown => {},
            else => return true,
        }
    }
    return false;
}

pub fn checkExprAgainst(self: *Checker, e: Sexp, expected: TypeId) Error!void {
    try checkExprAgainstType(self, e, expected);
    if (self.ctx.typeOf(e)) |actual| try recordLift(self, e, actual, expected);
}

pub fn checkExprAgainstType(self: *Checker, e: Sexp, expected: TypeId) Error!void {
    // A value checked against the type its context gives it is taken
    // there: a typed binding, an argument, a field, an element, a
    // result.
    try recordUse(self, e, .take);
    if (e == .list and self.ctx.quiet == 0) try self.expected.put(self.ctx.allocator, CompatCheck.nodeId(e), expected);
    const prev_viewed = self.expect.viewed_write;
    defer self.expect.viewed_write = prev_viewed;
    if (e.isKind(.write) and self.ctx.types.get(expected) == .write_view) self.expect.viewed_write = e;
    const saved_result = self.expect.result_expected;
    defer self.expect.result_expected = saved_result;
    if (CompatCheck.resultCall(e)) |call| self.expect.result_expected = .{ .call = call, .ty = expected, .value = e };
    // A poisoned expected type still reaches a generic call's
    // inference, which then reports nothing more.
    if (self.isPoison(expected)) {
        // `[]` has no type of its own to report on.
        if (e.isKind(.array) and ir.Array.elems(e).len == 0) return;
        const saved = self.expect.under_poison;
        defer self.expect.under_poison = saved;
        self.expect.under_poison = true;
        _ = try PatternCheck.synthExpr(self, e);
        return;
    }
    if (e.isKind(.template)) return StdFormCheck.checkTemplateAgainst(self, e, expected);
    if (try viewedTempLiteral(self, e, expected)) return;
    if (try plainArgValue(self, e, expected)) |inner| {
        try checkExprAgainstType(self, e, inner);
        const ty = self.ctx.typeOf(e) orelse return;
        if (self.isPoison(ty)) return;
        return checkActual(self, e, ty, expected);
    }
    // A variant literal where a view held by address goes is the value
    // `E.v(...)` is, which goes there as that value goes.
    const viewed = try variantUnderView(self, e, expected) orelse dotUnderView(self, e, expected);
    if (try checkContextual(self, e, viewed orelse expected)) |ty| {
        if (try PatternCheck.cellMadeAway(self, e, ty)) return self.ctx.recordType(e, self.t().invalid_id);
        try self.ctx.recordType(e, ty);
        if (self.isPoison(ty)) return;
        // A member of a set without fields (`.name`, `checkShortForm`)
        // where one that may carry them goes becomes an error value,
        // as `E.name` does there.
        if (viewed == null) return recordCodeWidening(self, e, ty, expected);
        return checkActual(self, e, ty, expected);
    }

    return checkActual(self, e, try PatternCheck.synthExpr(self, e), expected);
}

/// `e`, of type `actual` (`synthExpr`), where `expected` goes: adapted
/// or viewed as it, or reported.
pub fn checkActual(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!void {
    // A written `!x` where a read view goes only reads.
    if (readViewSlot(self, expected) and try writeViewRead(self, e, actual, .{ .read_view = expected })) return;
    if (actual != expected and try unmarkedView(self, e, actual, expected)) return;
    const into = erasureTarget(self, actual, expected);
    if (try viewByRows(self, e, actual, into)) return;
    if (try arrayAsSlice(self, e, actual, expected)) return;
    if (try stringAsStringView(self, e, actual, expected)) return;
    if (self.ctx.types.get(expected) == .function and sema.callableFnTy(self.ctx, actual) == expected) {
        return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; a view of a closure goes to a parameter declared `{s}`", .{ try self.tyName(expected), try self.tyName(actual), try self.tyName(actual) });
    }
    if (CompatCheck.compatible(self.ctx, actual, expected)) {
        try recordAdapted(self, e, actual, expected);
        return;
    }
    if (try Projection.ownerExpected(self, e, actual, expected)) return;
    if (try eraseBox(self, e, actual, into)) return;
    if (try eraseShared(self, e, actual, into)) return;
    if (try handleThroughView(self, e, actual, into)) return;
    // Failing is written: an error value meets a `T!` only as the
    // operand of `return`.
    if (self.ctx.types.get(expected) == .fallible and sema.isErrorValue(self.ctx, actual)) {
        if (StmtCheck.isReturnLeaf(self, e)) return ExprCheck.checkReturnedError(self, e, actual, expected);
        const ok = self.ctx.types.get(expected).fallible.ok;
        const held = if (sema.isErrorValue(self.ctx, sema.unwrapOptionals(self.ctx, ok))) try self.ctx.arena.allocator().print("; to give it as the result, hold it first, `x: {s} = {s}`", .{ try self.tyName(ok), CallCheck.sourceText(self, e) }) else "";
        return self.errAt(e, "an error value meets `{s}` only as the operand of `return`: write `return {s}`{s}", .{ try self.tyName(expected), CallCheck.sourceText(self, e), held });
    }
    // A fallible call where its value is expected: `synthCall`
    // reported the missing `!` / `catch`.
    const at = self.ctx.types.get(actual);
    if (at == .fallible and CompatCheck.compatible(self.ctx, at.fallible.ok, expected)) return;
    if (CompatCheck.sameExpr(e, self.expect.ignored_in)) return;
    if (CompatCheck.resultCall(e)) |call| if (call.list.id != 0) if (self.result_hints.get(call.list.id)) |hint| {
        return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; {s}", .{ try self.tyName(expected), try self.tyName(actual), hint });
    };
    // Only a value that copies is copied out of a view (`copiedOut`).
    switch (at) {
        .read_view, .write_view => |inner| if (CompatCheck.compatible(self.ctx, inner, expected)) {
            if (try PatternCheck.payloadViewTaken(self, e, "move")) return;
            if (try PatternCheck.payloadOwnerHint(self, e)) return;
            // A bounded `T` copies only where its bounds name `Copy`.
            switch (self.ctx.types.get(inner)) {
                .type_var => |param| if (sema.checkedByBounds(sema.symbolAt(self.ctx, param).*))
                    return GenericCheck.reportUnbounded(self.ctx, self.startOf(e), self.ctx.localSym(param), .Copy, "a copy", false),
                else => {},
            }
            const name = try self.tyName(inner);
            const why = if (sema.copies(self.ctx, inner) == .depends) "may not copy in every instance" else movesBecause(self, inner);
            return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; only a value that copies is copied out of a view, and `{s}` {s}: pass it on as a view where it goes (`?{s}` or `!{s}`)", .{ try self.tyName(expected), try self.tyName(actual), name, why, name, name });
        },
        else => {},
    }
    // An array or a slice viewed where a view of a List goes: a slice
    // views either.
    if (self.ctx.types.get(expected) == .read_view) if (sema.listElem(self.ctx, self.ctx.types.get(expected).read_view)) |elem| {
        const given: ?TypeId = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, actual))) {
            .array => |a| a.elem,
            .slice => |sl| sl.elem,
            else => null,
        };
        if (given == elem) {
            const shown = try self.tyName(elem);
            return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; a `{s}` views a List alone: declare `[]{s}`, which views an array or a List", .{ try self.tyName(expected), try self.tyName(actual), try self.tyName(expected), shown });
        }
    };
    // A number is a duration form only as an argument of a call that
    // names its function (`sema.duration`).
    if (sema.durationParam(self.ctx, expected) != null and sema.isNumeric(self.ctx, actual)) {
        const shown = try plainText(self, e);
        return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; a number is a duration only as an argument of a call that names its function: write `time.duration({s})`", .{ try self.tyName(expected), try self.tyName(actual), shown });
    }
    if (((isText(self, actual) and listsBytes(self, expected)) or (listsBytes(self, actual) and isText(self, expected))) and try bytesArgBranch(self, e)) {
        const found = try CallCheck.argFound(self, self.expect.bytes_arg);
        const is, const other = if (isText(self, actual)) .{ "text", "bytes" } else .{ "bytes", "text" };
        if (found.text and found.bytes) return self.errAt(e, "type mismatch: `{s}` is {s}, and another branch of the argument is {s}; the branches of an argument are all text or all bytes, so choose between two calls, one with the text and one with the bytes", .{ CallCheck.sourceText(self, e), is, other });
    }
    try mismatch(self, e, expected, actual);
}

/// Whether `ty` is text to read: a `String`, a `?String`, or a `Static`.
pub fn isText(self: *Checker, ty: TypeId) bool {
    const t = sema.unwrapViews(self.ctx, ty);
    return t == self.t().string_view_id or t == self.t().static_id or CompatCheck.stringOrBoxed(self.ctx, t) == self.t().string_id;
}

/// Whether `ty` is bytes to read, and no text: a slice, an array, or a
/// List of `U8`.
pub fn listsBytes(self: *Checker, ty: TypeId) bool {
    const t = sema.unwrapViews(self.ctx, ty);
    return CompatCheck.isU8(self.ctx, switch (self.ctx.types.get(t)) {
        .slice => |sl| sl.elem,
        .array => |a| a.elem,
        else => sema.listElem(self.ctx, t) orelse return false,
    });
}

/// Whether `e` is a branch (a leaf of `sema.yieldedLeaves`) of the
/// `[]U8` argument being checked, where text passes too
/// (`Expect.bytes_arg`).
fn bytesArgBranch(self: *Checker, e: Sexp) Error!bool {
    const arg = self.expect.bytes_arg;
    if (!sema.yieldsPart(arg)) return false;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, arg, &leaves);
    return for (leaves.items) |leaf| {
        if (CompatCheck.sameExpr(leaf, e)) break true;
    } else false;
}

/// Whether `e` is an `$embed(path)` in a branch of an argument whose
/// other branches are bytes: the file's bytes, which live as long as
/// the program, so they are the `[]U8` expected there.
pub fn embeddedBytes(self: *Checker, e: Sexp, expected: TypeId) Error!bool {
    if (!isEmbedCall(self, e) or self.ctx.types.get(expected) != .slice or !listsBytes(self, expected)) return false;
    return bytesArgBranch(self, e);
}

/// The set an error of set `from` widens to where a read view of it
/// goes, `?S` of a set or union `S` that holds `from`, when neither
/// has fields: a code, which copies and is viewed by value, with no
/// temporary to outlive. Null for any other (`mismatch` says how to
/// view it).
pub fn widenedError(self: *Checker, from: TypeId, expected: TypeId) ?TypeId {
    const want = unionViewed(self, from, expected) orelse return null;
    return if (!sema.setHasFields(self.ctx, from) and !sema.setHasFields(self.ctx, want)) want else null;
}

/// The set or union `S` of a `?S` that `expected` is, which holds
/// the other set `from`; null for any other.
pub fn unionViewed(self: *Checker, from: TypeId, expected: TypeId) ?TypeId {
    if (!sema.isErrorSet(self.ctx, from)) return null;
    const want = switch (self.ctx.types.get(expected)) {
        .read_view => |inner| inner,
        else => return null,
    };
    if (want == from or !sema.isErrorSet(self.ctx, want)) return null;
    return if (sema.errorSubset(self.ctx, from, want)) want else null;
}

/// An array literal or fill viewed as a `[]T` argument: its elements
/// take the slice's element type. True when handled.
pub fn viewedTempLiteral(self: *Checker, e: Sexp, expected: TypeId) Error!bool {
    if (!e.isKind(.array) and !e.isKind(.array_fill)) return false;
    if (!CompatCheck.sameNode(e, self.expect.viewed_temp)) return false;
    const elem = switch (self.ctx.types.get(expected)) {
        .slice => |sl| sl.elem,
        else => return false,
    };
    const synth = try FlowCheck.synthQuiet(self, e);
    const len = switch (self.ctx.types.get(synth)) {
        .array => |a| a.len,
        else => return false,
    };
    const array = try self.ctx.intern(.{ .array = .{ .elem = elem, .len = len } });
    try checkExpr(self, e, array);
    try viewTempArray(self, e, array, expected);
    return true;
}

/// `e`, of type `actual`, where a view of type `expected` goes, viewed
/// by the rows of the view table that make it (`sema.viewAs`): from
/// a view written here (`?a`, `!b`), a view `e` already is (a `?String`
/// a call returns, a held `![]T`), or a function. True when handled.
pub fn viewByRows(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    const kind: sema.ViewKind, var from: TypeId = switch (self.ctx.types.get(actual)) {
        .read_view => |inner| .{ .read, inner },
        .write_view => |inner| .{ .write, inner },
        else => .{ .read, actual },
    };
    // An error where a view of a set or union that holds it goes is a
    // value of that set, viewed as one is: `m.get(B.y)` for a
    // `Map[L, Int]` of `error L = A | B`.
    if (kind == .read and actual == from) if (widenedError(self, from, expected)) |set| {
        try recordCodeWidening(self, e, from, set);
        from = set;
    };
    // A slice argument is viewed the way its name is: `total(w[1..3])`
    // is `total(?w[1..3])`, whose slice `synthSlice` made, so the
    // view goes where its own type does.
    // An error with fields made here is bound before it is viewed as
    // `error` or a union, so no view outlives it (`unionViewed`); one a
    // place holds is viewed where it is.
    if (kind == .read and actual == from and sema.errorValueViewed(self.ctx, from, expected) and hands(self, e).kind != .place) return false;
    const sliced = CallCheck.slicedArg(self, e);
    var made = (if (sliced) CompatCheck.sliceArgView(self.ctx, actual, expected) else sema.viewAs(self.ctx, from, kind, expected) orelse try heldRead(self, e, kind, from, expected)) orelse
        return sliced and try sliceArgRejected(self, e, actual, expected);
    // `!h` of a handle views the handle itself where a `!*T` goes, and
    // makes a write view of the value it holds where the view goes
    // through the handle (`recordLoan`).
    if (e.isKind(.write) and !sliced) switch (self.ctx.types.get(from)) {
        .shared => |inner| try self.ctx.record(.loans, e, if (made.has(.handle)) sema.loanOfView(self.ctx, inner) else .write),
        else => {},
    };
    const view = sema.isReadOrWriteView(self.ctx, actual);
    // A bare value where a view argument goes is viewed to read where
    // it is, as `?e` would view it (Core sentence 1): a place, or a
    // value made here, which its statement holds. A function views
    // itself.
    const function = made.callable() != null and self.ctx.types.get(from) == .function and !closureBinding(self, e);
    // (A temporary array viewed as a `[]T` by a call that keeps no view
    // of it lives in a slot of the call: `arrayAsSlice`.)
    const temp_array = CompatCheck.sameNode(e, self.expect.viewed_temp) and self.ctx.types.get(from) == .array;
    if ((!view or readsHeldWrite(self, e, kind, expected, made)) and CompatCheck.sameExpr(e, self.expect.view_arg) and !function and !temp_array) {
        switch (hands(self, e).kind) {
            .place, .part_of_made, .made => {},
            .branches => if (!try plainArgCopy(self, e)) return false,
            .view, .jump, .none => return false,
        }
        // A slice held its own temporary, as `?xs[a..b]` does; a code
        // views a constant, which no temporary holds, unless a handle
        // or a box made here holds the code (`*X.one`): its statement
        // holds that, and drops it.
        if (!sliced and !made.codeAlone()) try checkReadView(self, e);
        if (made.has(.erase) and !try erase(self, e, actual, from, made)) return true;
        made.implicit = true;
        try self.ctx.record(.uses, e, .view);
        try self.ctx.recordView(e, made);
        return true;
    }
    // `?x` where a `(?T)?` is expected is a view the context admits as
    // it is.
    if (made.onlyLifts()) return false;
    if (made.callable() != null) {
        if (sema.ownedClosureFn(self.ctx, from) != null and !view) {
            // The handle is viewed from its binding; reported once.
            const place = switch (e.kind() orelse .lambda) {
                .move, .clone => ir.get(e, .operand),
                else => e,
            };
            if (hands(self, place).hasStorage()) {
                try self.errAt(e, "an owned closure is passed to a `{s}` parameter as a view: write `?{s}`", .{ try self.tyName(expected), CallCheck.sourceText(self, place) });
            } else try self.errAt(e, "an owned closure is passed to a `{s}` parameter as a view of a binding: bind it first (`cb = ...`), then pass it with `?cb`", .{try self.tyName(expected)});
            try self.ctx.recordType(e, self.t().invalid_id);
            return true;
        }
    } else if (made.has(.read_only)) {
        try recordAdapted(self, e, actual, expected);
    } else {
        // Every other row views a value written `?x` or `!x` here, or
        // what a view `e` already is views.
        if (!view) return false;
        // A String made here is a temporary its statement drops.
        if (made.has(.text) and e.isKind(.read) and !StmtCheck.placeOf(self, ir.Read.operand(e)).named()) try viewTemp(self, ir.Read.operand(e));
        // A view written here of an array's or a String's own elements
        // is the view it makes.
        if (e.isKind(.read) or e.isKind(.write)) for (made.steps()) |step| switch (step) {
            .lift => {},
            .elems => try self.ctx.recordType(e, expected),
            .text => try self.ctx.recordType(e, self.t().string_view_id),
            else => break,
        };
        if (made.has(.erase) and !try erase(self, e, actual, from, made)) return true;
    }
    try self.ctx.recordView(e, made);
    return true;
}

/// Whether `e`, a write view a place holds (`p`, a `!T` parameter), given
/// bare where `expected`, a read view, goes, is only read there: it is
/// viewed as `?p` views it (Core sentence 4), so two such arguments of
/// one call only read. A `![]T` and a `!{A}` are passed on to read by
/// their own row (`read_only`), and a callable as it is.
fn readsHeldWrite(self: *Checker, e: Sexp, kind: sema.ViewKind, expected: TypeId, made: sema.View) bool {
    if (kind != .write or e.isKind(.write) or made.has(.read_only) or made.callable() != null) return false;
    return readViewSlot(self, expected) and switch (hands(self, e).kind) {
        .place, .part_of_made => true,
        .made, .view, .branches, .jump, .none => false,
    };
}

/// The read view made of `e`, a write view of a `from` a place holds,
/// given bare where `expected` goes, which no write view is viewed as:
/// `s`, a `!String`, where a `?String` goes, as `?s` would be.
fn heldRead(self: *Checker, e: Sexp, kind: sema.ViewKind, from: TypeId, expected: TypeId) Error!?sema.View {
    if (kind != .write or !CompatCheck.sameExpr(e, self.expect.view_arg)) return null;
    const made = sema.viewAs(self.ctx, from, .read, expected) orelse return null;
    return if (readsHeldWrite(self, e, kind, expected, made)) made else null;
}

/// The type a value of `actual` is erased into where `expected` goes:
/// `expected`, or, for a value that is no `T!` (a result's last
/// expression, `return`'s operand, `f()!`), the value a `(^{A})!`,
/// `(*{A})!`, or `(?{A})!` holds, which the value meets as it is.
/// The one place every erasure (`viewByRows`, `eraseBox`,
/// `eraseShared`, `handleThroughView`) reads through a `!`; an
/// optional is each one's own row.
pub fn erasureTarget(self: *Checker, actual: TypeId, expected: TypeId) TypeId {
    const types = self.ctx.types;
    const ok = switch (types.get(expected)) {
        .fallible => |f| f.ok,
        else => return expected,
    };
    if (types.get(actual) == .fallible or sema.isErrorValue(self.ctx, actual)) return expected;
    return if (self.ctx.typeInfo(ok).object) ok else expected;
}

pub fn heldInto(self: *Checker, actual: TypeId, expected: TypeId, form: sema.ObjectForm) ?Checker.HeldInto {
    const types = self.ctx.types;
    if (self.isPoison(actual)) return null;
    const want = switch (types.get(expected)) {
        .optional => |inner| inner,
        else => expected,
    };
    const h = sema.objectHeld(self.ctx, want) orelse return null;
    if (h.form != form) return null;
    const optional = types.get(actual) == .optional;
    if (optional and want == expected) return null;
    return .{ .want = want, .object = h.object, .optional = optional, .value = if (optional) types.get(actual).optional else actual };
}

/// `e`, of type `actual`, erased to an API object by the rows of
/// `made` from `from` (docs/design/apis.md, Stage 4): the value they
/// reach provides the object's API, by a witness, and meets the
/// built-in APIs its braces name, where the type is still known.
/// Recorded once (`sema.Erasure`), with whether the object views a
/// copy, a local of the erasing block: of a read view `e` holds of
/// plain data or of a type parameter's value, which may have no
/// address of its own. False after reporting.
pub fn erase(self: *Checker, e: Sexp, actual: TypeId, from: TypeId, made: sema.View) Error!bool {
    const types = self.ctx.types;
    var reached = from;
    var view = made.ty;
    var only_erase = true;
    for (made.steps()) |step| switch (step) {
        .lift => view = types.get(view).optional,
        .optional => {
            reached = types.get(reached).optional;
            view = types.get(view).optional;
            only_erase = false;
        },
        .unbox => {
            reached = sema.boxedType(self.ctx, reached) orelse return true;
            only_erase = false;
        },
        .handle => {
            const inner = types.get(reached).shared;
            reached = sema.frozenValue(self.ctx, inner) orelse inner;
            only_erase = false;
        },
        .erase => break,
        else => only_erase = false,
    };
    if (reached == types.int_literal_id) reached = types.int_id;
    if (reached == types.float_literal_id) reached = types.float_id;
    if (self.isPoison(reached)) return false;
    const ov = sema.objectView(self.ctx, view) orelse return true;
    const viewed = if (e.isKind(.read) or e.isKind(.write)) ir.get(e, .operand) else e;
    const witness = (try erasable(self, e, viewed, actual, reached, view, ov.object)) orelse return false;
    // A read view `e` holds, of plain data or of a type parameter's
    // value, may be a copy with no address of its own: the object
    // views a copy, a local of the erasing block.
    const held = self.ctx.typeOf(viewed) orelse actual;
    const copy = only_erase and ov.form == .read and switch (self.ctx.types.get(held)) {
        .read_view => |inner| self.ctx.types.get(inner) == .type_var or sema.holdsNoLoanButText(self.ctx, inner),
        else => false,
    };
    try self.ctx.record(.erasures, e, .{ .api = ov.object.api, .from = reached, .view = view, .witness = witness, .form = ov.form, .copy = copy });
    return true;
}

/// `e`, a box `^T` (or a `^T?`) moved where a box of an API object
/// goes, `^{A}` (or `^{A}?`): the box keeps its allocation, and its
/// value's type is erased (Core §4, "A `^T` moves into a `^{A}` and
/// keeps its box"). Only the value a box holds is erased, never a
/// List's or another container's element. True when handled.
pub fn eraseBox(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    const into = heldInto(self, actual, expected, .box) orelse return false;
    const reached = sema.boxedType(self.ctx, into.value) orelse return false;
    const witness = (try erasable(self, e, e, actual, reached, into.want, into.object)) orelse return true;
    try self.ctx.record(.erasures, e, .{ .api = into.object.api, .from = reached, .view = into.want, .witness = witness, .form = .box, .optional = into.optional });
    try recordLift(self, e, if (into.optional) expected else into.want, expected);
    return true;
}

/// `e`, a counted handle (or an optional one) moved where a shared API
/// object goes, `*{A}` (or `*{A}?`): the handle keeps its allocation
/// and its count, and its value's type is erased (Core §4, "A `*T`
/// moves into a `*{A}`, keeping its allocation, and a frozen value's
/// handle only into a `*{A + Syncs}`"). The holding follows from the
/// braces (`sema.frozenObject`): a `*T`'s allocation counts plainly,
/// a frozen value's atomically, and neither becomes the other. An
/// actor's, a channel's, and a Cell's handles are none: their methods
/// are messages, or change what they hold. True when handled.
pub fn eraseShared(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    const types = self.ctx.types;
    const into = heldInto(self, actual, expected, .shared) orelse return false;
    const want = into.want;
    const handle = into.value;
    const inner = switch (types.get(handle)) {
        .shared => |inner| inner,
        else => return false,
    };
    // Another object, or an owned closure, mismatches.
    if (sema.apiObject(self.ctx, inner) != null or types.get(inner) == .function) return false;
    const shown = try self.tyName(handle);
    const shown_view = try self.tyName(want);
    const what: ?[]const u8 = if (sema.actorValue(self.ctx, inner) != null)
        "an actor's handle, whose methods are messages"
    else if (sema.chanValue(self.ctx, inner) != null)
        "a channel's handle, whose methods are messages"
    else if (sema.isCell(self.ctx, inner))
        "a Cell's handle, which changes what it holds"
    else
        null;
    if (what) |w| {
        try self.errAt(e, "`{s}` is {s}, so it is no `{s}`", .{ shown, w, shown_view });
        return true;
    }
    const syncs = sema.frozenObject(self.ctx, types.get(want).shared);
    const frozen = sema.frozenValue(self.ctx, inner);
    if (frozen != null and !syncs) {
        // A frozen value holds no view, so `Owned` is no longer written.
        var with = into.object;
        with.builtins.insert(.Syncs);
        with.builtins.remove(.Owned);
        const fixed = try sema.objectSpelling(self.ctx, self.ctx.arena.allocator(), with);
        try self.errAt(e, "a frozen value's handle is erased only to `*{s}`, which counts atomically: write `*{s}`", .{ fixed, fixed });
        return true;
    }
    if (frozen == null and syncs) {
        const by_api = !into.object.builtins.contains(.Syncs);
        const why = if (by_api) try std.fmt.allocPrint(self.ctx.arena.allocator(), " (`{s}` builds on `Syncs`)", .{try sema.apiName(self.ctx, into.object.api)}) else "";
        // A word-Cell object's count is atomic: what keeps it out is
        // that its Cells change, where `Syncs` erases only what never
        // does.
        if (sema.cellObject(self.ctx, inner)) {
            try self.errAt(e, "`{s}` is erased to `{s}`, which holds only a frozen value{s}, and `{s}` changes through its Cells", .{ shown, shown_view, why, try self.tyName(inner) });
            return true;
        }
        try self.errAt(e, "`{s}` is erased to `{s}`, which several tasks read{s}, but its count is not atomic: freeze the value, `*Frozen(...)`", .{ shown, shown_view, why });
        return true;
    }
    const reached = frozen orelse inner;
    const witness = (try erasable(self, e, e, actual, reached, want, into.object)) orelse return true;
    try self.ctx.record(.erasures, e, .{ .api = into.object.api, .from = reached, .view = want, .witness = witness, .form = .shared, .holding = if (frozen != null) .frozen else .counted, .optional = into.optional });
    try recordLift(self, e, if (into.optional) expected else want, expected);
    return true;
}

/// `e`, a view of a handle (`?h`, `!h`) where a view of a handle of
/// an API object goes, `?*{A}`: rejected (reported), as a handle is
/// erased only as it moves or counts (the adversary's A5). A `!h`
/// viewed as a `!*{Shape}` would let a `Circle` be written into a
/// `*Square`, and a `?*Square` read as a `?*{Shape}` read 8 bytes as
/// 16. True when reported.
pub fn handleThroughView(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    const types = self.ctx.types;
    if (self.isPoison(actual)) return false;
    const want = switch (types.get(expected)) {
        .optional => |inner| inner,
        else => expected,
    };
    const viewed = switch (types.get(want)) {
        .read_view, .write_view => |inner| inner,
        else => return false,
    };
    const h = sema.objectHeld(self.ctx, viewed) orelse return false;
    if (h.form != .shared and h.form != .weak) return false;
    const got = sema.unwrapViews(self.ctx, sema.unwrapOptionals(self.ctx, actual));
    switch (types.get(got)) {
        .shared, .weak => |inner| if (sema.apiObject(self.ctx, inner) != null) return false,
        else => return false,
    }
    const operand = if (e.isKind(.read) or e.isKind(.write)) ir.get(e, .operand) else e;
    try self.errAt(e, "`{s}` would view a `{s}` as a `{s}`: a handle is erased only as it moves or counts, never through a view; pass `+{s}`", .{ CallCheck.sourceText(self, e), try self.tyName(got), try self.tyName(viewed), try plainText(self, operand) });
    return true;
}

/// Whether the value `reached`, `viewed` (of type `actual`) being where
/// it is written, may be erased to `object` held as `view`: it is no
/// object itself, provides the object's API, by the witness given, and
/// meets the built-in APIs the braces name, checked on its type (Core
/// §4). Null after reporting.
pub fn erasable(self: *Checker, e: Sexp, viewed: Sexp, actual: TypeId, reached: TypeId, view: TypeId, object: sema.ApiObject) Error!?sema.Witness {
    const shown_view = try self.tyName(view);
    const api_name = try sema.apiName(self.ctx, object.api);
    // An object's type is fixed where its value is erased: no other
    // object gives a view of one (open question 10).
    if (sema.apiObject(self.ctx, reached) != null) {
        try self.errAt(e, "`{s}` is a `{s}`, which gives no view of another API object: an object's API and braces are fixed where its value is erased", .{ CallCheck.sourceText(self, viewed), try self.tyName(self.ctx.typeOf(viewed) orelse actual) });
        return null;
    }
    // An actor is reached only through its handle (`sema.actorMisplaced`):
    // its value is never viewed, as an object or otherwise.
    if (sema.actorValue(self.ctx, reached) != null) {
        try self.errAt(e, "an actor is reached only through its handle, whose methods are messages, so `{s}` is no `{s}`", .{ CallCheck.sourceText(self, viewed), shown_view });
        return null;
    }
    const witness = (try sema.witnessFor(self.ctx, reached, object.api)) orelse {
        if (self.ctx.types.get(reached) == .type_var) {
            const param = self.ctx.types.get(reached).type_var;
            const pname = sema.symbolAt(self.ctx, param).name;
            if (sema.symbolAt(self.ctx, param).user_apis.len == 0) {
                try self.errAt(e, "`{s}` is a `{s}` with no bound, so it is no `{s}`: write `[{s}: {s}]`", .{ CallCheck.sourceText(self, viewed), pname, shown_view, pname, api_name });
            } else try self.errAt(e, "`{s}` is a `{s}`, whose bounds do not name `{s}`, so it is no `{s}`: write `[{s}: {s}]`", .{ CallCheck.sourceText(self, viewed), pname, api_name, shown_view, pname, api_name });
            return null;
        }
        const tname = try self.tyName(reached);
        const fix = try sema.unprovidedFix(self.ctx, reached, object.api);
        if (self.expect.current_call) |call| {
            try self.errAt(e, "`{s}` cannot make a view of `{s}` as a `{s}`: `{s}` does not provide `{s}`{s}", .{ CallCheck.sourceText(self, call), CallCheck.sourceText(self, viewed), shown_view, tname, api_name, fix });
        } else try self.errAt(e, "`{s}` cannot be viewed as a `{s}`: `{s}` does not provide `{s}`{s}", .{ CallCheck.sourceText(self, viewed), shown_view, tname, api_name, fix });
        return null;
    };
    // A task, or a set of tasks, is waited for where its type shows
    // it (`task.isolate`, an error's field, a crossing): erased, no
    // rule would see it.
    if (!try StdFormCheck.hidesNoTask(self, e, reached, .erased, shown_view)) return null;
    // Its table holds every method the API names, which Zig compiles.
    if (self.tentative == 0) _ = try self.ctx.recordBodyReach(.{ .fun = .{ .module = 0, .pos = 0 }, .in = StdFormCheck.bodyRef(self), .params = &.{}, .args = &.{}, .recv = reached, .method = "", .site = self.startOf(e), .erase = object.api });
    // The built-in APIs the braces name, checked on the value's type.
    // The built-in APIs its braces and API name (`sema.objectBounds`):
    // Stage 3 checks an API's of each type that provides it, but a
    // generic type may provide it only where its arguments do.
    const bounds = sema.objectBounds(self.ctx, object);
    var it = bounds.iterator();
    while (it.next()) |b| if (b != .Sends and b != .Syncs) if (try sema.lacks(self.ctx, reached, b)) |_| {
        // `Owned`: the value holds no loan, which a part of it may.
        if (b == .Owned) {
            const why = if (try ApiCheck.fieldLacking(self.ctx, sema.nominalDecl(self.ctx, reached), .Owned)) |f| f[2..] else try std.fmt.allocPrint(self.ctx.arena.allocator(), "a `{s}` may hold a view", .{try self.tyName(reached)});
            try self.errAt(e, "`{s}` is erased to `{s}`, which holds no view, but {s}", .{ try self.tyName(reached), shown_view, why });
            return null;
        }
        if (!object.builtins.contains(b)) {
            try self.errAt(e, "`{s}` is erased to `{s}`, whose API builds on `{s}`, and `{s}` is not `{s}`", .{ CallCheck.sourceText(self, viewed), shown_view, @tagName(b), try self.tyName(reached), @tagName(b) });
            return null;
        }
        try self.errAt(e, "`{s}` is erased to `{s}`, which names `{s}`, and `{s}` is not `{s}`", .{ CallCheck.sourceText(self, viewed), shown_view, @tagName(b), try self.tyName(reached), @tagName(b) });
        return null;
    };
    // The crossing bounds its braces and API name, facts of the hidden
    // value (docs/design/apis.md, Stage 5): after this, the object
    // crosses by its braces alone.
    for ([_]sema.Crossing{ .moves, .shares }) |how| {
        const b = sema.crossingBound(how);
        if (!bounds.contains(b)) continue;
        if (try sema.lacks(self.ctx, reached, b) == null) continue;
        try self.errAt(e, "{s}", .{try crossingLack(self, reached, shown_view, how)});
        return null;
    }
    // A type parameter the value holds whose bounds do not decide a
    // bound is decided by each instance, as a known type is above:
    // `^Wrap[U](...)` in a generic body hides each `U` it is made of.
    if (self.ctx.typeInfo(reached).has_type_var) {
        const a = self.ctx.arena.allocator();
        const pos = self.startOf(e);
        var bit = bounds.iterator();
        while (bit.next()) |b| switch (b) {
            .Sends, .Syncs => try StdFormCheck.requireTask(self, reached, if (b == .Sends) .moves else .shares, pos, try a.print("is erased to `{s}`", .{shown_view}), false),
            else => {
                var held: std.ArrayList(SymbolId) = .empty;
                defer held.deinit(self.ctx.allocator);
                try sema.reachedTypeVars(self.ctx, reached, &held, self.ctx.allocator);
                for (held.items) |param| {
                    if (sema.checkedByBounds(self.ctx.symbols.items[param])) continue;
                    try ExprCheck.require(self, param, .{ .meets = b }, pos, try a.print("erases a value that holds a `{s}` to `{s}`, whose braces or API name `{s}`", .{ self.ctx.symbols.items[param].name, shown_view, @tagName(b) }));
                }
            },
        };
    }
    return witness;
}

/// Why `reached`, erased to `shown_view`, whose braces or API name the
/// crossing bound `how` needs, does not meet it: a type parameter's
/// bounds, or the part of the value that keeps it from crossing.
pub fn crossingLack(self: *Checker, reached: TypeId, shown_view: []const u8, how: sema.Crossing) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    const b = sema.crossingBound(how);
    const blocker = (try sema.crossingBlocker(self.ctx, reached, how)) orelse reached;
    if (self.ctx.types.get(blocker) == .type_var) {
        const sym = sema.symbolAt(self.ctx, self.ctx.types.get(blocker).type_var).*;
        return a.print("`{s}` is erased to `{s}`, but `{s}` is not bounded by `{s}`: write `[{s}: {s}]`", .{ try self.tyName(reached), shown_view, sym.name, @tagName(b), sym.name, try sema.formatBounds(self.ctx, a, sym, b) });
    }
    const goes = if (how == .moves) "goes to other tasks" else "several tasks read";
    const shared = how == .shares;
    if (sema.nominalDecl(self.ctx, reached)) |d| if (d.ctx == @as(*const SemContext, self.ctx)) {
        for (d.symbol().fields orelse &.{}) |f| {
            if (f.is_method or f.is_variant) continue;
            const fb = (try sema.crossingBlocker(self.ctx, f.ty, how)) orelse continue;
            const why = if (fb == f.ty) (try GenericCheck.crossingReason(self.ctx, fb, shared, "is"))[3..] else try a.print("which {s}", .{try GenericCheck.crossingReason(self.ctx, fb, shared, null)});
            return a.print("`{s}` is erased to `{s}`, which {s}, but its field `{s}` is a `{s}`, {s}", .{ try self.tyName(reached), shown_view, goes, f.name, try self.tyName(f.ty), why });
        }
    };
    return a.print("`{s}` is erased to `{s}`, which {s}, but `{s}` {s}", .{ try self.tyName(reached), shown_view, goes, try self.tyName(reached), try GenericCheck.crossingReason(self.ctx, blocker, shared, if (blocker == reached) "is" else null) });
}

/// `stmt`, a binding or an assignment, keeps the value it is given.
pub fn checkKeptSet(self: *Checker, stmt: Sexp) Error!void {
    const target = ir.Set.target(stmt);
    if (target == .src and std.mem.eql(u8, self.text(target), "_")) return;
    // What a loop or a chain holds while it runs (`for l in t.lines()`,
    // `n = t.lines().count()`) is used there, not kept: the program binds
    // no name to it. What a chain's own result keeps is checked where
    // that is kept (`keptLeaf`).
    if (rig.isHiddenLeaf(target)) {
        if (self.ctx.symbolOf(target)) |id| try self.hidden_values.put(self.ctx.allocator, id, ir.Set.value(stmt));
        return;
    }
    if (rig.bindingKindOf(ir.Set.op(stmt)).operator() != null) return;
    // The names of `for i, x in t.lines()` and `for k, v in m` are bound
    // to the hidden item, or its parts: the loop binds them.
    const value = ir.Set.value(stmt);
    const item = if (value.isKind(.read)) ir.Read.operand(value) else value;
    if (rig.isHiddenLeaf(sema.pathRoot(item))) {
        if (self.ctx.symbolOf(target)) |id| try self.header_names.put(self.ctx.allocator, id, .{ .subject = item, .form = .@"for", .whole = true, .made = false });
        return;
    }
    try keptViews(self, value, .{ .binding = target });
}

/// Where the name that `target`, a name or a place in one, is of is
/// declared.
fn declaredAt(self: *Checker, target: Sexp) u32 {
    const id = self.ctx.symbolOf(sema.pathRoot(target)) orelse return 0;
    return self.ctx.symbols.items[id].decl_pos;
}

/// The one decider of a lasting view (Core sentence 4: a view kept
/// in a binding is written). `value`, which holds a view and is kept
/// (`Kept`), is a call whose result carries what an argument or the
/// self views (`CallParams.resultCarries`); if that is viewed
/// implicitly, the loan outlives the statement, so the view is
/// written: `r = head(?v)`, `xs = ?b.all()`. A call whose result is
/// used only within its statement views implicitly, since its loan
/// ends with the statement.
pub fn keptViews(self: *Checker, value: Sexp, kept: Checker.Kept) Error!void {
    if (value == .src) {
        // A name keeps no view but one its header made.
        const id = self.ctx.symbolOf(value) orelse return;
        if (!self.header_names.contains(id)) return;
    } else if (value != .list) return;
    if (self.expect.under_poison) return;
    // A value that holds no view keeps no loan, whatever views were
    // read to make it: `m.get(k) ?? 0`, or a view read through where
    // its value is expected.
    if (self.ctx.typeOf(value)) |ty| {
        const kept_ty = if (self.ctx.readsThrough(value)) sema.unwrapViews(self.ctx, ty) else ty;
        if (!self.isPoison(kept_ty) and !sema.mayHoldView(self.ctx, kept_ty)) return;
    }
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, value, &leaves);
    // A view of a value made in the statement ends with it, whatever the
    // other leaves keep: the ownership checker reports that (M3), with
    // the fix that clones the whole value.
    for (leaves.items) |leaf| if (leaf.isKind(.read) and ir.Read.operand(leaf) == .list and hands(self, ir.Read.operand(leaf)).kind == .made) return;
    // A leaf read in place with no `?` written (`Projection.meetJoin`):
    // the view kept needs its one `?` (M1).
    if (self.bare_parts.count() != 0) {
        var bare: std.ArrayList(Sexp) = .empty;
        defer bare.deinit(self.ctx.allocator);
        for (leaves.items) |leaf| if (leaf.isKind(.read) and leaf.list.id != 0 and self.bare_parts.contains(leaf.list.id)) {
            // A view leaf or a literal reads as it is: only an owner's
            // leaf needs the `?`.
            const x = ir.Read.operand(leaf);
            if (x == .src and sema.isLiteralLeafText(self.text(x))) continue;
            if (Projection.viewLeaf(self, x)) continue;
            try bare.append(self.ctx.allocator, x);
        };
        if (bare.items.len > 0) return reportKeptJoin(self, value, bare.items);
    }
    // The payload of `a ?? b` or `a catch b` that copies what it views
    // out keeps only what that value holds (`copiedPayloadLeaves`).
    var copied: std.ArrayList(Sexp) = .empty;
    defer copied.deinit(self.ctx.allocator);
    try copiedPayloadLeaves(self, value, &copied);
    var names: std.ArrayList(KeptName) = .empty;
    defer names.deinit(self.ctx.allocator);
    leaf: for (leaves.items) |leaf| {
        for (copied.items) |c| if (CompatCheck.sameSite(c, leaf)) continue :leaf;
        if (try keptWriteName(self, value, leaf)) continue;
        try keptLeaf(self, leaf, kept, &names);
    }
    for (names.items) |n| try reportKeptName(self, n, kept);
}

/// M1 for kept value `value`, which may give `owned`, leaves a name
/// holds read in place with no `?` written (`sema.keptJoinText`).
fn reportKeptJoin(self: *Checker, value: Sexp, owned: []const Sexp) Error!void {
    const ty = self.ctx.typeOf(value) orelse self.t().invalid_id;
    const clones = !self.isPoison(ty) and switch (sema.cloneable(self.ctx, ty)) {
        .copy, .bump, .text, .deep => true,
        .no, .depends => false,
    };
    const root: Sexp = if (self.stmt_root) |r| r.* else .nil;
    const bound = sema.bindsNewName(self.ctx, root, value);
    // The `?` is offered only where the name bound is never written or
    // moved from: a view there would not compile.
    const viewable = !bound or if (self.ctx.symbolOf(ir.Set.target(root))) |sym| !sema.writtenElsewhere(self.ctx, if (self.body.root != .nil) self.body.root else self.tree, sym, ir.Set.target(root)) else true;
    try self.errAt(value, "{s}", .{try sema.keptJoinText(self.ctx, self.ctx.arena.allocator(), value, owned, false, clones, bound, false, viewable)});
    // A write through the name bound is this mistake again (v13).
    if (bound) if (self.ctx.symbolOf(ir.Set.target(root))) |sym| try self.ctx.putIn(.check, .m1_kept, sym, {});
}

/// Reports `leaf`, a branch of kept value `value`, when it is the write
/// view a `!` header binds (`if !o as v`, `match !xs`), or a name a
/// branch binds to one (`w = !dp` / `w`), and the branches
/// meet as a read view (`keep = if !o as v: v else ?d`): the read view
/// kept is made there, so it is written `?v` (Core sentence 4), as where
/// the binding's type is given. True when reported.
fn keptWriteName(self: *Checker, value: Sexp, leaf: Sexp) Error!bool {
    if (leaf != .src or CompatCheck.sameSite(value, leaf)) return false;
    const id = self.ctx.symbolOf(leaf) orelse return false;
    if (self.header_names.get(id)) |h| {
        if (!h.subject.isKind(.write)) return false;
    } else {
        // A write view a branch binds (`w = !dp` / `w`) is the same:
        // the join made it there (item 1's cause C).
        if (self.ctx.symbols.items[id].kind != .local or sema.declaredWithin(self.ctx, value, leaf) == null) return false;
    }
    const ty = self.ctx.typeOf(leaf) orelse return false;
    const joined = self.ctx.typeOf(value) orelse return false;
    if (self.isPoison(ty) or self.isPoison(joined) or self.ctx.types.get(ty) != .write_view) return false;
    switch (self.ctx.types.get(sema.unwrapOptionals(self.ctx, joined))) {
        .read_view, .slice, .string_view => {},
        else => return false,
    }
    const shown = try plainText(self, leaf);
    const at = self.ctx.span(leaf).start;
    const edits = [_]diag.Edit{.{ .start = at, .end = at, .text = "?" }};
    try self.ctx.errAtEdits(leaf, comptime fixits.byId("view.kept"), &edits, "a view of `{s}` is kept here, so it is written `?{s}`", .{ shown, shown });
    return true;
}

/// An owner a header reads with no `?` written: the place, slice, or
/// argument `?` goes before, in the header that binds `name`. `own` is
/// one its header makes or takes, which ends with it, and which no `?`
/// in the header views.
const Unmarked = struct { at: Sexp, header: tc.HeaderName, own: bool };

/// Whether header subject `e` is a view already: a read view, a slice,
/// or a `?String` (Core sentence 4).
pub fn viewedSubject(self: *const Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    return switch (self.ctx.types.get(ty)) {
        .read_view, .slice, .string_view => true,
        else => false,
    };
}

/// Whether the source writes `?` right before `e`: a `for`'s own, which
/// its mode holds.
pub fn markedBefore(self: *const Checker, e: Sexp) bool {
    if (Projection.made(self, e)) return true;
    const at = self.ctx.span(e).start;
    return at > 0 and self.ctx.source[at - 1] == '?' and (at == 1 or self.ctx.source[at - 2] != '?');
}

/// The owners that `e`, a name a header binds, a slice of one, or a
/// value that holds what one views, views with no `?` written: those its
/// header reads so, and, where that reads another header's name, those
/// that one reads so. None for a name that is no header's, whose own
/// binding has its `?`. Only a spelling: the ownership checker never
/// asks.
fn unmarked(self: *Checker, e: Sexp, out: *std.ArrayList(Unmarked)) Error!void {
    return unmarkedIn(self, e, null, false, 0, out);
}

/// `unmarked` of `e`, which header `of` reads when it is a subject, or
/// a part of one; with `inside`, of the views held in what `e` reaches,
/// not of one made of `e`.
fn unmarkedIn(self: *Checker, e: Sexp, of: ?tc.HeaderName, inside: bool, depth: u8, out: *std.ArrayList(Unmarked)) Error!void {
    if (depth == 32) return;
    const a = self.ctx.allocator;
    const d = depth + 1;
    if (e == .src) {
        const id = self.ctx.symbolOf(e) orelse return;
        if (self.hidden_values.get(id)) |held| return unmarkedIn(self, held, of, inside, d, out);
        if (self.header_names.get(id)) |h| {
            // A header over a name another header bound reads it bare as
            // it reads a local, whatever that header's own `?`, `!`, or `<`.
            if (of != null and !inside and heldPlace(self, e, h)) return readBare(self, e, of.?, out);
            if (h.marked) return;
            // A chain's result is a view the loop makes of an item of what
            // it walks: the name holds it as one its header made.
            const made = h.made or chainResult(h);
            if (made and !inside) try unmarkedIn(self, h.subject, h, false, d, out);
            return unmarkedIn(self, h.subject, h, inside or made or !h.whole, d, out);
        }
    }
    if (e != .src and e != .list) return;
    switch (if (e == .list) e.kind() orelse return else @as(parser.Tag, .member)) {
        // A sigil a rewrite wrote marks nothing: `?m.items()`, which a Map's
        // loop walks (`rig.Parser.tableLoop`), and the `!` of the iterator a
        // loop holds, `(!h).next()`.
        .read => {
            if (self.ctx.source[self.ctx.span(e).start] == '?' or Projection.made(self, e)) return;
            return unmarkedIn(self, ir.Read.operand(e), of, inside, d, out);
        },
        .write => if (rig.isHiddenLeaf(ir.Write.operand(e))) return unmarkedIn(self, ir.Write.operand(e), of, inside, d, out),
        .move => {
            const from = out.items.len;
            try unmarkedIn(self, ir.Move.operand(e), of, inside, d, out);
            for (out.items[from..]) |*u| u.own = u.own or CompatCheck.sameNode(u.at, ir.Move.operand(e));
        },
        .clone => return unmarkedIn(self, ir.Clone.operand(e), of, inside, d, out),
        .array => for (ir.Array.elems(e)) |el| try unmarkedIn(self, el, of, inside, d, out),
        .call => {
            if (!inside) if (of) |h| if (hands(self, e).kind == .made and !carriesOnlyViews(self, e)) if (self.ctx.typeOf(e)) |ty| if (!self.isPoison(ty) and !sema.isViewType(self.ctx, sema.unwrapOptionals(self.ctx, ty)) and sema.tableElem(self.ctx, ty) == null) try readBare(self, e, h, out);
            const callee = ir.Call.callee(e);
            const params = self.ctx.callParamsOf(e);
            const has_recv = if (params) |p| p.fills.len > 0 and p.fills[0] == .self else false;
            if (callee.isKind(.member) and has_recv and params.?.resultCarriesSelf()) {
                const recv = ir.Member.object(callee);
                if (of != null and (try implicitSelf(self, recv) or implicitArgument(self, recv))) {
                    try readBare(self, recv, of.?, out);
                } else try unmarkedIn(self, recv, of, inside and !holdsOnlyView(self, recv), d, out);
            }
            for (ir.Call.args(e), 0..) |arg, i| {
                if (params) |p| if (!p.resultCarries(i)) continue;
                const value = if (arg.isKind(.kwarg)) ir.Kwarg.value(arg) else arg;
                if (of != null and implicitArgument(self, value)) {
                    try readBare(self, value, of.?, out);
                } else try unmarkedIn(self, value, of, inside and !holdsOnlyView(self, value), d, out);
            }
        },
        .member, .index => {
            const ty = self.ctx.typeOf(e) orelse return;
            if (self.isPoison(ty)) return;
            if (rig.isRangeIndex(e)) {
                const object = ir.Index.object(e);
                const sliced = self.ctx.typeOf(object) orelse return;
                if (!inside and !self.isPoison(sliced) and CallCheck.sliceViewsObject(self, sliced)) {
                    if (of) |h| try readBare(self, e, h, out);
                    return;
                }
                return unmarkedIn(self, object, of, inside, d, out);
            }
            // An owner, or a held write view, whose views are written. An
            // element of what a rewritten loop holds is read where that is.
            if (!inside and (e == .src or !rig.isHiddenLeaf(sema.pathRoot(e))) and (self.ctx.types.get(ty) == .write_view or !sema.isViewType(self.ctx, ty))) {
                if (of) |h| try readBare(self, e, h, out);
                return;
            }
            // A part that is a view is copied: it views what the value
            // that holds it was made to.
            if (e == .list) try unmarkedIn(self, ir.get(e, .object), of, inside or sema.isViewType(self.ctx, ty), d, out);
        },
        else => {
            var leaves: std.ArrayList(Sexp) = .empty;
            defer leaves.deinit(a);
            try sema.yieldedLeaves(a, self.ctx.source, e, &leaves);
            for (leaves.items) |leaf| if (!CompatCheck.sameNode(leaf, e)) try unmarkedIn(self, leaf, of, inside, d, out);
        },
    }
}

/// Whether `e`, a name header `h` binds, is a place a header over it
/// reads as it reads a local: an owner of what `h` took or copied (`if
/// mko() as v0`, `for v in <xs`, `while !xs.pop() as v`), or a write view
/// (`if !o as v`, `for v in !xs`).
fn heldPlace(self: *Checker, e: Sexp, h: tc.HeaderName) bool {
    const ty = self.ctx.typeOf(e) orelse return false;
    if (self.isPoison(ty)) return false;
    if (self.ctx.types.get(ty) == .write_view) return true;
    return !h.made and !sema.isViewType(self.ctx, ty);
}

/// Whether header `h` binds a chain's result (`if xs.find(f) as v`):
/// typecheck rewrites the chain into a `while` loop, which becomes the
/// header's subject. No header written in source has a `while` subject.
fn chainResult(h: tc.HeaderName) bool {
    return h.subject.isKind(.@"while");
}

/// Adds to `out` the owner `at` header `h` reads, unless the source writes
/// its `?`, which a rewritten loop holds apart from it.
fn readBare(self: *Checker, e: Sexp, h: tc.HeaderName, out: *std.ArrayList(Unmarked)) Error!void {
    const at = if (e.isKind(.read)) ir.Read.operand(e) else e;
    if (markedBefore(self, at)) return;
    const start = self.ctx.span(at).start;
    const taken = start > 0 and self.ctx.source[start - 1] == '<';
    try out.append(self.ctx.allocator, .{ .at = at, .header = h, .own = taken or sema.pathRoot(at) != .src });
}

/// Whether `e` is a view, so what a call's result keeps of it is what it
/// views; any other value goes into the result, with the views it holds.
fn holdsOnlyView(self: *Checker, e: Sexp) bool {
    return sema.isViewType(self.ctx, self.ctx.typeOf(e) orelse return true);
}

/// Whether call `e`'s result holds only views it was given: it carries a
/// receiver or an argument, and each it carries is a view (`vw.values()`,
/// `f(?m).values()`). It holds only existing views, so the names a header
/// binds over it are views, forwarded bare (Core sentence 4).
fn carriesOnlyViews(self: *Checker, e: Sexp) bool {
    const params = self.ctx.callParamsOf(e) orelse return false;
    const callee = ir.Call.callee(e);
    var any = false;
    if (callee.isKind(.member) and params.fills.len > 0 and params.fills[0] == .self and params.resultCarriesSelf()) {
        if (!holdsOnlyView(self, ir.Member.object(callee))) return false;
        any = true;
    }
    for (ir.Call.args(e), 0..) |arg, i| {
        if (!params.resultCarries(i)) continue;
        if (!holdsOnlyView(self, if (arg.isKind(.kwarg)) ir.Kwarg.value(arg) else arg)) return false;
        any = true;
    }
    return any;
}

/// A leaf of a kept value that keeps a view a header's name holds, and
/// whether a `?` before it, or in place of its `<`, keeps it: a name that
/// holds a view among other things (`?Pair` of a `Pair`) would be viewed
/// itself.
const KeptName = struct { leaf: Sexp, by: Unmarked, marks: bool };

/// Adds to `out` leaf `e`, a name or a slice, when it keeps a view a
/// header made with no `?` written.
fn keptName(self: *Checker, e: Sexp, out: *std.ArrayList(KeptName)) Error!void {
    if (self.header_names.count() == 0 or (e != .src and !rig.isRangeIndex(e) and !e.isKind(.member) and !e.isKind(.index) and !e.isKind(.move) and !e.isKind(.clone))) return;
    const ty = self.ctx.typeOf(e) orelse return;
    if (self.isPoison(ty) or !sema.mayHoldView(self.ctx, ty) or self.ctx.readsThrough(e)) return;
    // What a chain's result keeps is checked where its source is read.
    if (rig.isHiddenLeaf(sema.pathRoot(e))) return;
    const marks = sema.isViewType(self.ctx, ty) and !e.isKind(.clone);
    var found: std.ArrayList(Unmarked) = .empty;
    defer found.deinit(self.ctx.allocator);
    try unmarked(self, e, &found);
    // A value the header made is named last: what the header read to make
    // it is what a `?` there views.
    var own: ?Unmarked = null;
    for (found.items) |u| {
        // A value of the owner's type that only views hold what `e`
        // views gives it nothing of its own.
        const owner = sema.unwrapViews(self.ctx, self.ctx.typeOf(u.at) orelse continue);
        if (!rig.isRangeIndex(u.at) and !self.isPoison(owner) and !try sema.ownsViewed(self.ctx, self.ctx.arena.allocator(), owner, ty)) continue;
        if (!u.own) return out.append(self.ctx.allocator, .{ .leaf = e, .by = u, .marks = marks });
        if (own == null) own = u;
    }
    if (own) |u| try out.append(self.ctx.allocator, .{ .leaf = e, .by = u, .marks = marks });
}

/// Reports leaf `n`, a header's name or a part of one that a value keeps
/// with no `?` written: the `?` that keeps it goes before the leaf, or on
/// the header.
fn reportKeptName(self: *Checker, n: KeptName, kept: Checker.Kept) Error!void {
    const a = self.ctx.arena.allocator();
    if (kept == .returned and try endsWithFunction(self, n.by.at)) return;
    // A view of what the header made or took never outlives it: where one
    // is kept past it, the ownership checker says so. A part of a view a
    // call returns is a place of what that view views, which outlives
    // the header.
    const call_view = callView(self, n.by.at);
    if (n.by.own and !call_view and (!n.marks or switch (kept) {
        .returned => true,
        .binding => |target| declaredAt(self, target) < self.ctx.span(n.by.at).start,
        .stored => false,
    })) return;
    const row = comptime fixits.byId("view.kept");
    const at = self.ctx.span(if (n.marks) n.leaf else n.by.at).start;
    const edits = [_]diag.Edit{.{ .start = at, .end = if (n.marks and n.leaf.isKind(.move)) at + 1 else at, .text = "?" }};
    const of = if (n.leaf.isKind(.move) or n.leaf.isKind(.clone)) ir.get(n.leaf, .operand) else n.leaf;
    const name = CallCheck.sourceText(self, sema.pathRoot(of));
    const shown = CallCheck.sourceText(self, if (n.marks) of else n.leaf);
    const what = if (std.mem.eql(u8, name, shown)) "it" else try a.print("`{s}`", .{shown});
    const where = switch (kept) {
        .binding => |target| try a.print("in `{s}`", .{CallCheck.sourceText(self, target)}),
        .returned => "in the value returned",
        .stored => |callee| try a.print("in what `{s}` stores", .{callee}),
    };
    // A name whose header reads another header's name is a part of what
    // that one reads.
    // A bare match's binding of a name another header bound (`match x`
    // of `if o as x`) is for use whatever that header writes: the `?`
    // goes on the match.
    const by = if (try bareMatchOver(self, sema.pathRoot(of), n.by)) |m| m else n.by;
    const binds = if (self.ctx.symbolOf(sema.pathRoot(of))) |id| (if (self.header_names.get(id)) |h| CompatCheck.sameSite(h.subject, by.header.subject) or rig.isHiddenLeaf(sema.pathRoot(h.subject)) else false) else false;
    const form = if (forWord(self, by) == null and by.header.form == .@"for") "chain" else try a.print("`{s}`", .{@tagName(by.header.form)});
    const reads = try a.print("the {s} {s} reads `{s}` with no `?`", .{ form, if (binds) "that binds it" else "it comes from", try CompatCheck.oneLine(a, try CompatCheck.withoutComments(a, try plainText(self, by.at))) });
    const marked = try a.print("`?{s}`", .{shown});
    // A part of a view a call returns (`pass(xs)[0]`) is a place of what
    // the view views, which the header's `?` keeps as well.
    const by_header = !n.by.own or call_view;
    const header = if (by_header) try a.print("`{s}`", .{try headerMarked(self, by)}) else "";
    const fix = if (!by_header) marked else if (n.marks) try a.print("{s}, or {s}", .{ marked, header }) else header;
    try self.ctx.errAtEdits(n.leaf, row, &edits, "`{s}` is for use: {s}; to keep {s} {s}, write {s}", .{ name, reads, what, where, fix });
}

/// The bare match whose binding `root` is, as an unmarked read of its
/// subject, when the read `by` names another header: that header's `?`
/// leaves the binding for use.
fn bareMatchOver(self: *Checker, root: Sexp, by: Unmarked) Error!?Unmarked {
    if (!try PatternCheck.forUsePayload(self, root)) return null;
    const h = self.header_names.get(self.ctx.symbolOf(root) orelse return null) orelse return null;
    if (h.form != .match or CompatCheck.sameSite(h.subject, by.header.subject)) return null;
    return .{ .at = h.subject, .header = h, .own = false };
}

/// Whether place `e` is a part of a read view a call returns, which views
/// only places, with no `<` before it: `pass(xs)[0]`, `pass(ps)[0].name`.
/// One of a temporary (`pass(mk())[0]`) ends with the header, `?` or not.
fn callView(self: *Checker, e: Sexp) bool {
    if (!e.isKind(.member) and !e.isKind(.index)) return false;
    const start = self.ctx.span(e).start;
    if (start > 0 and self.ctx.source[start - 1] == '<') return false;
    const root = sema.pathRoot(e);
    if (!root.isKind(.call)) return false;
    const ty = self.ctx.typeOf(root) orelse return false;
    return self.ctx.types.get(ty) == .read_view and sema.livesIn(self.ctx, root).onlyPlaces();
}

/// The header of `u` as it is written, with its `?`: `match ?t`,
/// `for x in ?xs`, `?t matches .name(n)`, `?o as v`.
fn headerMarked(self: *Checker, u: Unmarked) Error![]const u8 {
    const source = self.ctx.source;
    const at = self.ctx.span(u.at).start;
    var from = at;
    var to = self.ctx.span(u.at).end;
    switch (u.header.form) {
        // Back to the `for`, over its names; a chain no `for` walks
        // starts at its source. A loop's subject may be one a rewrite
        // made, so its header ends where its line does, outside brackets.
        .@"for" => {
            from = forWord(self, u) orelse @min(at, self.ctx.span(u.header.subject).start);
            to = @max(to, headerEnd(source, from));
        },
        .match => {
            from = keywordBefore(source, at, "match") orelse at;
            to = self.ctx.span(u.header.subject).end;
        },
        .as, .matches => {
            from = self.ctx.span(u.header.subject).start;
            to = self.ctx.span(u.header.last).end;
            // A subject in parentheses, `(a if c else b) as x`, starts
            // at its `(`, which its node's span leaves out.
            var depth: usize = 0;
            var close: usize = 0;
            for (source[from..to]) |ch| switch (ch) {
                '(' => depth += 1,
                ')' => if (depth > 0) {
                    depth -= 1;
                } else {
                    close += 1;
                },
                else => {},
            };
            while (close > 0 and from > 0 and source[from - 1] == '(') {
                from -= 1;
                close -= 1;
            }
        },
    }
    const a = self.ctx.arena.allocator();
    const text = try a.print("{s}?{s}", .{ source[from..at], source[at..to] });
    return CompatCheck.oneLine(a, try CompatCheck.withoutComments(a, text));
}

/// Where the `for` that walks header `u`'s source is written; null for a
/// chain, which a rewrite walks with a loop of its own
/// (`if xs.find(f) as v`).
fn forWord(self: *Checker, u: Unmarked) ?u32 {
    return keywordBefore(self.ctx.source, self.ctx.span(u.at).start, "for");
}

/// Where the last `word` before `at` is written in the statement that
/// holds `at`, over all its lines: one in a comment, a string, a bracket
/// closed before `at`, or a statement above is not its own. The text is
/// read from the file's top, which knows where each of those ends.
fn keywordBefore(source: []const u8, at: u32, word: []const u8) ?u32 {
    // What each bracket open at `i` holds, the file itself first: its
    // last `word`, and whether it holds a closure's body, whose lines are
    // statements, as the file's are.
    const Level = struct { word: ?u32 = null, body: bool };
    var levels: [64]Level = undefined;
    levels[0] = .{ .body = true };
    var depth: usize = 0;
    var last: u8 = 0;
    var i: u32 = 0;
    while (i < at) {
        const c = source[i];
        const top = &levels[@min(depth, levels.len - 1)];
        switch (c) {
            '#' => {
                while (i < at and source[i] != '\n') i += 1;
                continue;
            },
            '"', '\'', '`' => {
                i = stringEnd(source, i);
                last = c;
                continue;
            },
            '(', '[', '{' => {
                depth += 1;
                if (depth < levels.len) levels[depth] = .{ .body = false };
            },
            ')', ']', '}' => depth -|= 1,
            '\n' => {
                // A line that ends in a closure's `|` opens its body.
                if (last == '|') top.body = true;
                if (top.body) top.word = null;
            },
            else => if (std.mem.startsWith(u8, source[i..], word) and !rig.isIdentCont(source[i + word.len]) and (i == 0 or !rig.isIdentCont(source[i - 1]))) {
                top.word = i;
            },
        }
        if (!std.ascii.isWhitespace(c)) last = c;
        i += 1;
    }
    var d = @min(depth, levels.len - 1) + 1;
    while (d > 0) {
        d -= 1;
        if (levels[d].word) |w| return w;
        if (levels[d].body) return null;
    }
    return null;
}

/// The end of the string that opens at `start`: past its closing quote,
/// or a block's three, or the end of the line of one left open.
fn stringEnd(source: []const u8, start: u32) u32 {
    const q = source[start];
    for ([_][]const u8{ "'''", "\"\"\"" }) |block| if (std.mem.startsWith(u8, source[start..], block)) {
        const close = std.mem.findPos(u8, source, start + 3, block) orelse return @intCast(source.len);
        return @intCast(close + 3);
    };
    var i = start + 1;
    while (i < source.len) : (i += 1) switch (source[i]) {
        '\\' => i += 1,
        '\n' => if (q != '`') return i,
        else => |c| if (c == q) return i + 1,
    };
    return @intCast(source.len);
}

/// The end of the loop's header that starts at `start`: before its
/// `=>`, its comment, or the end of its line, outside brackets.
fn headerEnd(source: []const u8, start: u32) u32 {
    var i = start;
    var depth: u32 = 0;
    while (i < source.len) switch (source[i]) {
        '"', '\'', '`' => i = stringEnd(source, i),
        '#' => {
            if (depth == 0) break;
            while (i < source.len and source[i] != '\n') i += 1;
        },
        else => |c| {
            if (depth == 0 and (c == '\n' or std.mem.startsWith(u8, source[i..], "=>"))) break;
            if (std.mem.findScalar(u8, "([{", c) != null) depth += 1;
            if (std.mem.findScalar(u8, ")]}", c) != null) depth -|= 1;
            i += 1;
        },
    };
    return @intCast(std.mem.trimEnd(u8, source[0..i], " \r").len);
}

/// The leaves of every operand in `e` whose payload a `??` or `catch`
/// copies out (`SemContext.copiesPayload`): its view is read there,
/// not kept, so what the copy keeps is what the value it views holds,
/// as a binding `v` of `if a as v` keeps what `v` holds.
pub fn copiedPayloadLeaves(self: *Checker, e: Sexp, out: *std.ArrayList(Sexp)) Error!void {
    if (e != .list) return;
    if (self.ctx.copiesPayload(e)) {
        const holder = if (e.isKind(.@"??")) ir.@"??".left(e) else ir.Catch.value(e);
        try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, holder, out);
    }
    for (e.items()) |c| try copiedPayloadLeaves(self, c, out);
}

/// The chain `call`, reported, is not rewritten into its loop, so the
/// report is the last word on it.
fn dropChain(self: *Checker, call: Sexp) void {
    for (self.chains.items, 0..) |c, i| if (c.node == call.list.id) {
        _ = self.chains.orderedRemove(i);
        return;
    };
}

/// Reports leaf `e` of a kept value where it keeps a view no `?` is
/// written for, and adds to `names` those a header's name holds, which
/// `keptViews` reports once.
fn keptLeaf(self: *Checker, e: Sexp, kept: Checker.Kept, names: *std.ArrayList(KeptName)) Error!void {
    if (e == .src) return keptName(self, e, names);
    if (e != .list) return;
    // A chain whose result holds views of its source's items keeps
    // the source viewed, as a call keeps an argument it carries:
    // `vs = ?names.filter(f).collect()`.
    if (self.chain_views.count() > 0 and e.isKind(.call)) if (self.chain_views.get(CompatCheck.nodeId(e))) |source| {
        const root = source.root;
        if (self.ctx.kept_reported.contains(CompatCheck.nodeId(e))) return;
        const second = source.others[0];
        const viewed = if (try implicitSelfOf(self, root, source.ty) or implicitArgument(self, root))
            root
        else if (second != .nil and try implicitSelfOf(self, second, try StdFormCheck.synthSource(self, second)))
            second
        else
            .nil;
        if (viewed == .nil) {
            // A source that is a call was only tried so far (`chainSource`):
            // checked here, it records what its result views.
            const mark = self.ctx.diagnostics.items.len;
            for ([_]Sexp{ root, source.others[0], source.others[1] }) |s| {
                if (s.isKind(.call) and self.ctx.typeOf(s) == null) _ = try PatternCheck.synthExpr(self, s);
                try keptLeaf(self, s, kept, names);
            }
            if (self.ctx.diagnostics.items.len > mark) dropChain(self, e);
            return;
        }
        if (self.ctx.quiet != 0) return;
        try self.ctx.putIn(.check, .kept_reported, CompatCheck.nodeId(e), {});
        dropChain(self, e);
        return reportKept(self, e, viewed, kept);
    };
    const ty = self.ctx.typeOf(e) orelse return;
    if (self.isPoison(ty) or !sema.mayHoldView(self.ctx, ty)) return;
    switch (e.kind() orelse return) {
        // A part of a value a call made keeps what the call's
        // result carries.
        .member, .index => if (sema.pathRoot(e) == .src) try keptName(self, e, names) else try keptLeaf(self, ir.get(e, .object), kept, names),
        .move, .clone => try keptName(self, e, names),
        .array => for (ir.Array.elems(e)) |el| try keptLeaf(self, el, kept, names),
        .call => {
            // Marked reported only where the report is kept: a quiet
            // check's is dropped, and the check that keeps it reports.
            if (self.ctx.kept_reported.contains(CompatCheck.nodeId(e))) return;
            if (self.ctx.quiet == 0) try self.ctx.putIn(.check, .kept_reported, CompatCheck.nodeId(e), {});
            const callee = ir.Call.callee(e);
            const params = self.ctx.callParamsOf(e);
            const has_recv = if (params) |p| p.fills.len > 0 and p.fills[0] == .self else false;
            if (callee.isKind(.member) and has_recv and params.?.resultCarriesSelf()) {
                const recv = ir.Member.object(callee);
                if (try implicitSelf(self, recv) or implicitArgument(self, recv)) return reportKept(self, e, recv, kept);
                try keptLeaf(self, recv, kept, names);
            }
            for (ir.Call.args(e), 0..) |a, i| {
                if (params) |p| if (!p.resultCarries(i)) continue;
                const arg = if (a.isKind(.kwarg)) ir.Kwarg.value(a) else a;
                if (implicitArgument(self, arg)) return reportKept(self, e, arg, kept);
                if (sema.projection()) {
                    var parts: std.ArrayList(Sexp) = .empty;
                    defer parts.deinit(self.ctx.allocator);
                    try Projection.bareParts(self, arg, &parts);
                    if (parts.items.len > 0) return reportKeptParts(self, e, parts.items, kept);
                }
                try keptLeaf(self, arg, kept, names);
            }
        },
        else => {},
    }
}

/// Whether `arg` is a place viewed to read where a view goes, with no
/// `?` written (`View.implicit`), a held write view (`head(q)`,
/// `q: !List[Int]`) too.
pub fn implicitArgument(self: *Checker, arg: Sexp) bool {
    const view = self.ctx.viewOf(arg) orelse return false;
    if (hands(self, arg).kind != .place) return false;
    if (view.implicit) return true;
    // A `![]T`, or a `!{A}`, passed on to read by its own row.
    return view.has(.read_only) and self.ctx.types.get(self.ctx.typeOf(arg) orelse return false) == .write_view;
}

/// Whether `recv`, the self of a method that reads it, is a place
/// the call views to read with no `?` written: an owner, a held write
/// view of one, or a slice of either, not a read view, which is copied.
pub fn implicitSelf(self: *Checker, recv: Sexp) Error!bool {
    return implicitSelfOf(self, recv, self.ctx.typeOf(recv) orelse return false);
}

/// `implicitSelf` of a `recv` of type `ty`.
pub fn implicitSelfOf(self: *Checker, recv: Sexp, ty: TypeId) Error!bool {
    if (recv.isKind(.read) or recv.isKind(.write) or recv.isKind(.move)) return false;
    if (self.isPoison(ty)) return false;
    if (rig.isRangeIndex(recv)) {
        // A chain's source was only tried so far (`chainSource`).
        const object = ir.Index.object(recv);
        const sliced = self.ctx.typeOf(object) orelse try FlowCheck.synthQuiet(self, object);
        return !self.isPoison(sliced) and CallCheck.sliceViewsObject(self, sliced) and StmtCheck.placeOf(self, object).named();
    }
    switch (self.ctx.types.get(ty)) {
        .read_view, .slice, .string_view, .static => return false,
        else => {},
    }
    return hands(self, recv).kind == .place and StmtCheck.placeOf(self, recv).named();
}

pub fn reportKept(self: *Checker, call: Sexp, viewed: Sexp, kept: Checker.Kept) Error!void {
    return reportKeptParts(self, call, &.{viewed}, kept);
}

/// `reportKept` of a call that keeps views of each of `parts`, read
/// with no `?` written: the fix writes the `?` on each.
pub fn reportKeptParts(self: *Checker, call: Sexp, parts: []const Sexp, kept: Checker.Kept) Error!void {
    const a = self.ctx.arena.allocator();
    const viewed = parts[0];
    if (kept == .returned and try endsWithFunction(self, viewed)) return;
    const shown = try plainText(self, viewed);
    const withs = try a.alloc([]const u8, parts.len);
    const edits = try a.alloc(diag.Edit, parts.len);
    for (parts, withs, edits) |p, *w, *ed| {
        w.* = try a.print("?{s}", .{try plainText(self, p)});
        const at = self.ctx.span(p).start;
        ed.* = .{ .start = at, .end = at, .text = "?" };
    }
    const fixed = try spliced(self, call, parts, withs);
    const call_text = CallCheck.sourceText(self, call);
    const row = comptime fixits.byId("view.kept");
    switch (kept) {
        .binding => |target| try self.ctx.errAtEdits(viewed, row, edits, "`{s}` keeps a view of `{s}` while `{s}` lives; write `{s}`", .{ call_text, shown, CallCheck.sourceText(self, target), fixed }),
        .returned => try self.ctx.errAtEdits(viewed, row, edits, "`{s}` keeps a view of `{s}` in the value it returns; write `{s}`", .{ call_text, shown, fixed }),
        .stored => |callee| try self.ctx.errAtEdits(viewed, row, edits, "`{s}` keeps a view of `{s}` in what `{s}` stores; write `{s}`", .{ call_text, shown, callee, fixed }),
    }
}

/// A slice argument (`slicedArg`) where its context takes no read
/// view of that type: a write view, `!xs[a..b]`, where a `![]T`
/// goes, and a copy where a value of its own does. True when
/// reported; any other type is a mismatch, as for `?xs[a..b]`.
pub fn sliceArgRejected(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    const a = self.ctx.arena.allocator();
    const slot = self.expect.slot;
    const in_call = CompatCheck.sameExpr(e, slot.value) and slot.call != .nil and !slot.field and argOf(slot.call, e);
    const shown = try plainText(self, e);
    const callee = if (in_call) try a.print("`{s}`", .{try StdFormCheck.calleeName(self, ir.Call.callee(slot.call))}) else "the call";
    const object = try plainText(self, ir.Index.object(e));
    if (sema.writeSliceElem(self.ctx, expected)) |elem| {
        if (self.ctx.types.get(actual) != .slice or self.ctx.types.get(actual).slice.elem != elem) return false;
        const viewed = try a.print("!{s}", .{shown});
        const fix = if (in_call) try spliced(self, slot.call, &.{e}, &.{viewed}) else viewed;
        try self.errAt(e, "{s} writes the elements of `{s}`, and a slice is a read view unless it is written `!`; write `{s}`", .{ callee, shown, fix });
        return true;
    }
    if ((actual == self.t().string_view_id or actual == self.t().static_id) and liftTarget(self, expected) == self.t().string_id) {
        const copy = try a.print("String(?{s})", .{shown});
        const fix = if (in_call) try spliced(self, slot.call, &.{e}, &.{copy}) else copy;
        try self.errAt(e, "{s} takes a `String`, which owns its bytes, and `{s}` only views `{s}`'s; write `{s}` to pass a copy", .{ callee, shown, object, fix });
        return true;
    }
    const elem = switch (self.ctx.types.get(actual)) {
        .slice => |sl| sl.elem,
        else => return false,
    };
    const target = liftTarget(self, expected);
    const owns = switch (self.ctx.types.get(target)) {
        .array => |arr| arr.elem == elem,
        else => sema.listElem(self.ctx, target) == elem,
    };
    if (!owns) return false;
    try self.errAt(e, "{s} takes a `{s}`, which owns its elements, and `{s}` only views `{s}`'s", .{ callee, try self.tyName(expected), shown, object });
    return true;
}

/// A temporary array `e` of `elem`s viewed as a `[]T` argument, with no
/// `?` written (`total([1, 2])`). One whose elements need no cleanup
/// lives where Zig holds it for the call; any other is held and
/// dropped in its statement's slot, as `?[...]` holds it
/// (`checkReadView`).
pub fn viewTempArray(self: *Checker, e: Sexp, array: TypeId, expected: TypeId) Error!void {
    const elem = self.ctx.types.get(array).array.elem;
    if (!sema.typeHasDropGlue(self.ctx, elem) and !sema.maybeDropGlue(self.ctx, elem)) return self.ctx.record(.temp_arrays, e, {});
    var view = sema.viewAs(self.ctx, array, .read, expected) orelse return self.ctx.record(.temp_arrays, e, {});
    try checkReadView(self, e);
    view.implicit = true;
    try self.ctx.record(.uses, e, .view);
    try self.ctx.recordView(e, view);
}

/// An array where a slice is expected: a temporary array as a `[]T`
/// argument of a call that keeps no view of it. A bare named array
/// is rejected with the write view. True when handled.
pub fn arrayAsSlice(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    const want_write = sema.writeSliceElem(self.ctx, expected) != null;
    const elem = sema.writeSliceElem(self.ctx, expected) orelse switch (self.ctx.types.get(expected)) {
        .slice => |sl| sl.elem,
        else => return false,
    };
    switch (self.ctx.types.get(actual)) {
        .array => |a| if (a.elem == elem or (!want_write and sema.readsAsStringView(self.ctx, a.elem, elem))) {
            if (hands(self, e).hasStorage()) {
                const shown = try plainText(self, e);
                const sigil: u8 = if (want_write) '!' else '?';
                try self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; write `{c}{s}` or `{c}{s}[..]`", .{ try self.tyName(expected), try self.tyName(actual), sigil, shown, sigil, shown });
                return true;
            }
            if (!want_write and CompatCheck.sameNode(e, self.expect.viewed_temp)) {
                try viewTempArray(self, e, actual, expected);
                return true;
            }
            if (!want_write) {
                try self.errAt(e, "a temporary array is passed as a `{s}` only to a call that keeps no view of it; bind it to a name and pass `?name`", .{try self.tyName(expected)});
                return true;
            }
        },
        else => {},
    }
    return false;
}

/// A place `e` given bare where a read view of it goes and is kept: bound,
/// stored in a field, an element, or a payload, or returned, whole or by
/// a branch. The view is made there, so it is written, whether the place
/// owns its value or holds a write view of it (Core sentence 4). An
/// argument's is only used (`viewByRows`), unless the call keeps it
/// (`keptViews`). True when reported, with its `?` as the fix.
fn unmarkedView(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    if (e.isKind(.read) or e.isKind(.write) or e.isKind(.move)) return false;
    const types = self.ctx.types;
    var want = expected;
    while (true) switch (types.get(want)) {
        .optional => |inner| want = inner,
        // (An error is returned as one.)
        .fallible => |f| {
            if (sema.isErrorSet(self.ctx, sema.unwrapViews(self.ctx, actual))) return false;
            want = f.ok;
        },
        .read_view, .slice, .string_view => break,
        else => return false,
    };
    const kind: sema.ViewKind, const from: TypeId = switch (types.get(actual)) {
        .read_view, .slice, .string_view, .static => return false,
        .write_view => |inner| .{ .write, inner },
        else => .{ .read, actual },
    };
    // (A sigil on the path's base is reported as misplaced.)
    if (sema.pathRoot(e) != .src) return false;
    const place = StmtCheck.placeOf(self, e);
    if (!place.named() or place.sym == null or hands(self, e).kind != .place) return false;
    const made = sema.viewAs(self.ctx, from, kind, want) orelse sema.viewAs(self.ctx, from, .read, want) orelse return false;
    // A function views itself, and an error's value is bound first.
    if (made.callable() != null or made.has(.code) or sema.errorValueViewed(self.ctx, from, want)) return false;
    if (self.expect.view_arg != .nil and try mayYield(self, self.expect.view_arg, e)) return false;
    // A type parameter's value a header binds over a view is a view of
    // its place already, read where it stands: forwarded bare, viewed as
    // `?x` views it.
    if (e == .src and kind == .read and sema.copies(self.ctx, actual) == .depends) if (self.header_names.get(place.sym.?)) |h| if (h.views) {
        (try self.ctx.symbolMut(place.sym.?)).flags.kept_bare = true;
        var view = sema.viewAs(self.ctx, from, .read, expected) orelse return false;
        view.implicit = true;
        try self.ctx.record(.uses, e, .view);
        try self.ctx.recordView(e, view);
        return true;
    };
    const shown = try plainText(self, e);
    const at = self.ctx.span(e).start;
    const edits = [_]diag.Edit{.{ .start = at, .end = at, .text = "?" }};
    if (try mayYield(self, self.expect.return_operand, e) or try mayYield(self, self.expect.fn_tail, e)) {
        if (!try endsWithFunction(self, e)) try self.ctx.errAtEdits(e, comptime fixits.byId("view.returned"), &edits, "returning a view of `{s}` keeps it, so it is written `?{s}`", .{ shown, shown });
    } else try self.ctx.errAtEdits(e, comptime fixits.byId("view.kept"), &edits, "a view of `{s}` is kept here, so it is written `?{s}`", .{ shown, shown });
    return true;
}

/// Whether `value` is `e`, or a branch of it yields `e`.
fn mayYield(self: *Checker, value: Sexp, e: Sexp) Error!bool {
    if (value == .nil) return false;
    if (CompatCheck.sameSite(value, e)) return true;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, value, &leaves);
    for (leaves.items) |leaf| if (CompatCheck.sameSite(leaf, e)) return true;
    return false;
}

/// Whether a view of `e`, which is returned, ends with the function: reports
/// it, as the ownership checker reports the view written out
/// (`checkEscape`).
fn endsWithFunction(self: *Checker, e: Sexp) Error!bool {
    const sym = try ownLocal(self, e) orelse return false;
    if (sym.kind == .param) {
        try self.errAt(e, "cannot return a view of `{s}`: a parameter taken by value belongs to this function and ends with it; take `{s}: ?{s}` to return a view of the caller's value", .{ sym.name, sym.name, try self.tyName(sym.ty) });
    } else try self.errAt(e, "cannot return a view of `{s}`, which belongs to this function", .{sym.name});
    return true;
}

/// The local or parameter that owns place `e`, so that a view of `e` ends
/// with the function; null when a view or a slice lies on the way to it.
fn ownLocal(self: *Checker, e: Sexp) Error!?*const sema.Symbol {
    var p = e;
    while (p.isKind(.member) or p.isKind(.index)) {
        p = ir.get(p, .object);
        const ty = self.ctx.typeOf(p) orelse return null;
        if (sema.isReadOrWriteView(self.ctx, ty)) return null;
        switch (self.ctx.types.get(ty)) {
            .slice, .string_view, .static => return null,
            else => {},
        }
    }
    const id = self.ctx.symbolOf(p) orelse return null;
    const sym = &self.ctx.symbols.items[id];
    // An element a `for` binds where it stands is a part of the place the
    // loop walks, so what owns that place owns it.
    if (self.header_names.get(id)) |h| if (h.form == .@"for" and !self.owned_bindings.contains(id)) {
        const walked = if (h.subject.isKind(.read)) ir.Read.operand(h.subject) else h.subject;
        if (hands(self, walked).kind == .place and !rig.isHiddenLeaf(sema.pathRoot(walked))) {
            if (sema.isReadOrWriteView(self.ctx, self.ctx.typeOf(walked) orelse return null)) return null;
            switch (self.ctx.types.get(self.ctx.typeOf(walked).?)) {
                .slice, .string_view, .static => return null,
                else => return ownLocal(self, walked),
            }
        }
    };
    // A module's constant lasts.
    if ((sym.kind != .local and sym.kind != .param) or sym.scope == sema.module_scope) return null;
    // What views something else may be returned while that lives.
    if (sema.mayHoldView(self.ctx, self.ctx.typeOf(p) orelse return null)) return null;
    return sym;
}

/// A String, or a write view of one, where a `?String` is expected: it
/// is viewed as a `?String` to read, `?t`. True when handled.
pub fn stringAsStringView(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!bool {
    // Where a `(?String)?` is expected, too: the view is lifted.
    const want = switch (self.ctx.types.get(expected)) {
        .optional => |inner| inner,
        else => expected,
    };
    if (want != self.t().string_view_id) return false;
    const string_ty = self.t().string_id;
    const is_text = switch (self.ctx.types.get(actual)) {
        .string => true,
        .write_view => |inner| inner == string_ty,
        else => false,
    };
    if (!is_text) return false;
    if (e.isKind(.template)) {
        try self.errAt(e, "a template is a `?String` only as an argument a parameter reads, a temporary of its statement; elsewhere bind its String to a name first", .{});
        return true;
    }
    const shown = try plainText(self, CompatCheck.stripSigil(e));
    if (hands(self, e).kind == .place) {
        const at = self.ctx.span(e).start;
        const row = comptime fixits.byId("view.kept");
        try self.ctx.errAtEdits(e, row, &.{.{ .start = at, .end = at, .text = "?" }}, "type mismatch: expected `?String`, got `{s}`; pass it as a `?String` with `?{s}` or `?{s}[..]`", .{ try self.tyName(actual), shown, shown });
        return true;
    }
    try self.errAt(e, "type mismatch: expected `?String`, got `{s}`; pass it as a `?String` with `?{s}` or `?{s}[..]`", .{ try self.tyName(actual), shown, shown });
    return true;
}

pub fn mismatch(self: *Checker, e: Sexp, expected: TypeId, actual: TypeId) Error!void {
    // `o or 0` for an optional `o`: a fallback, which `??` writes.
    if (std.mem.eql(u8, self.expect.logic_op, "or") and CompatCheck.sameSite(e, self.expect.logic_operands[0]) and expected == self.t().bool_id and self.ctx.types.get(actual) == .optional) {
        return self.errAt(e, "`or` joins Bools; an optional's fallback is `{s} ?? {s}`", .{ CallCheck.sourceText(self, e), CallCheck.sourceText(self, self.expect.logic_operands[1]) });
    }
    // `!c` of a handle that may not be written here views what it holds
    // (`synthView`), which a `!*T` parameter cannot take.
    if (e.isKind(.write)) if (self.ctx.types.get(expected) == .write_view and self.ctx.types.get(actual) == .write_view) {
        const want = self.ctx.types.get(expected).write_view;
        if (self.ctx.types.get(want) == .shared and self.ctx.types.get(want).shared == self.ctx.types.get(actual).write_view) {
            return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`: this handle is read-only here; pass `+{s}` to share a new handle, or pass a view of the contents", .{ try self.tyName(expected), try self.tyName(actual), CallCheck.sourceText(self, ir.Write.operand(e)) });
        }
    };
    // `?p.m()` reads `p`; where a view of the call's result is
    // expected, the view goes around the call.
    if (e.isKind(.call) and self.ctx.types.get(expected) == .read_view and CompatCheck.compatible(self.ctx, actual, sema.unwrapViews(self.ctx, expected))) {
        const callee = ir.Call.callee(e);
        if (callee.isKind(.member) and ir.Member.object(callee).isKind(.read) and isSelfSigil(self, ir.Member.object(callee))) {
            const recv = ir.Member.object(callee);
            const start = self.ctx.span(ir.Read.operand(recv)).start;
            const end = self.ctx.span(e).end;
            const call = diag.textBetween(self.ctx.source, start, end);
            return self.errAt(recv, "type mismatch: expected `{s}`, got `{s}`: `?{s}` reads `{s}` for the call; write `?({s})` to make a view of the call's result", .{ try self.tyName(expected), try self.tyName(actual), call, CallCheck.sourceText(self, ir.Read.operand(recv)), call });
        }
    }
    // An error with fields where a view of `error` or of a union goes:
    // a value of either is bound first, and viewed. (A code views its
    // error value, `sema.codeViewed`.)
    const any_error = sema.isErrorSet(self.ctx, actual) and self.ctx.types.get(expected) == .read_view and self.ctx.types.get(expected).read_view == self.t().any_error_id;
    if (unionViewed(self, actual, expected) orelse if (any_error) self.t().any_error_id else null) |set| {
        // A place whose value moves is moved into the binding.
        const moved = hands(self, e).kind == .place and sema.moves(self.ctx, actual) == .yes;
        const src = if (moved) try std.fmt.allocPrint(self.ctx.arena.allocator(), "<{s}", .{CallCheck.sourceText(self, e)}) else CallCheck.sourceText(self, e);
        return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; bind it first, `k: {s} = {s}`, then pass `?k`", .{ try self.tyName(expected), try self.tyName(actual), try self.tyName(set), src });
    }
    // A place where a view of it is expected: the sigil is missing.
    // (A literal is no place to view.)
    const place = StmtCheck.placeOf(self, e);
    switch (self.ctx.types.get(expected)) {
        .read_view, .write_view => |inner| if (place.named() and place.sym != null and CompatCheck.compatible(self.ctx, actual, inner)) {
            const write = self.ctx.types.get(expected) == .write_view;
            // A read match's binding is written through `match !e`.
            if (write) {
                const hint = try PatternCheck.readMatchHint(self, place.sym);
                if (hint.len > 0) return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`{s}", .{ try self.tyName(expected), try self.tyName(actual), hint });
            }
            return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`; make a {s} view of it: `{c}{s}`", .{ try self.tyName(expected), try self.tyName(actual), if (write) "write" else "read", @as(u8, if (write) '!' else '?'), try plainText(self, e) });
        },
        else => {},
    }
    // A mask is no `Bool`: it is reduced or combined.
    if (expected == self.t().bool_id and sema.isMask(self.ctx, actual)) return StdFormCheck.maskAsBool(self, e, sema.unwrapViews(self.ctx, actual));
    // `not n` of an integer: the complement is a method.
    if (CompatCheck.sameSite(e, self.expect.not_operand) and expected == self.t().bool_id and sema.isInteger(self.ctx, sema.unwrapViews(self.ctx, actual))) {
        return self.errAt(e, "`not` takes a Bool; for the bitwise complement write `x.bit_not()`", .{});
    }
    if (try portAsInt(self, e, expected, actual)) return;
    const match_hint = if (self.ctx.types.get(expected) == .write_view) try PatternCheck.readMatchHint(self, place.sym) else "";
    if (match_hint.len > 0) return self.errAt(e, "type mismatch: expected `{s}`, got `{s}`{s}", .{ try self.tyName(expected), try self.tyName(actual), match_hint });
    try self.errAt(e, "type mismatch: expected `{s}`, got {s}{s}{s}{s}{s}{s}", .{ try self.tyName(expected), try gotText(self, e, actual), try FlowCheck.loopOrderHint(self, e, expected), staticHint(self, e, expected, actual), try ownerHint(self, e, expected, actual), try optionalHint(self, e, expected, actual), try elementHint(self, e, expected, actual) });
}

/// Where a view of an array or a slice of `String` goes and a view of
/// an array of literals is given, `!["a", "b"]`: a literal element is
/// a `String` where the array itself goes (`ownedString`), not inside a
/// view of it, so each is written as the `String` it makes.
fn elementHint(self: *Checker, e: Sexp, expected: TypeId, actual: TypeId) Error![]const u8 {
    const lit = CompatCheck.stripSigil(e);
    if (CompatCheck.sameNode(lit, e) or !lit.isKind(.array)) return "";
    const elems = ir.Array.elems(lit);
    if (elems.len == 0 or elems[0] != .src or !sema.isStringLiteralText(self.text(elems[0]))) return "";
    if (elemOf(self, sema.unwrapViews(self.ctx, expected)) != self.t().string_id) return "";
    if (elemOf(self, sema.unwrapViews(self.ctx, actual)) != self.t().static_id) return "";
    return self.ctx.arena.allocator().print("; a literal element is a `String` where the array goes, not inside a view of it: write each one `String({s})`", .{self.text(elems[0])});
}

/// The element type of an array or a slice `ty`; null for any other.
fn elemOf(self: *Checker, ty: TypeId) ?TypeId {
    return switch (self.ctx.types.get(ty)) {
        .array => |a| a.elem,
        .slice => |sl| sl.elem,
        else => null,
    };
}

/// What a mismatch got, `e` of type `actual`: its type, and for a
/// string literal, what the `Static` is.
fn gotText(self: *Checker, e: Sexp, actual: TypeId) Error![]const u8 {
    const literal = actual == self.t().static_id and e == .src and sema.isStringLiteralText(self.text(e));
    return self.ctx.arena.allocator().print("`{s}`{s}", .{ try self.tyName(actual), if (literal) " (a string literal)" else "" });
}

/// Where a `T` or a view of one is expected and `e` is a `T?` (or a
/// view of one, `?o` of an `o: T?`): it may be `none`, so it is
/// unwrapped first, `if o as v`, or viewed, `if ?o as s`.
pub fn optionalHint(self: *Checker, e: Sexp, expected: TypeId, actual: TypeId) Error![]const u8 {
    const inner = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, actual))) {
        .optional => |o| o,
        else => return "",
    };
    // An optional goes where an optional its value fits goes.
    if (self.ctx.types.get(expected) == .optional and CompatCheck.compatible(self.ctx, inner, expected)) return "";
    const view = switch (self.ctx.types.get(expected)) {
        .read_view, .write_view, .string_view => true,
        else => false,
    };
    const fits = if (view)
        CompatCheck.compatible(self.ctx, inner, sema.unwrapViews(self.ctx, expected)) or (expected == self.t().string_view_id and (inner == self.t().string_id or inner == self.t().static_id))
    else
        CompatCheck.compatible(self.ctx, inner, expected);
    if (!fits) return "";
    const shown = try plainText(self, CompatCheck.stripSigil(e));
    const text = switch (self.ctx.types.get(inner)) {
        .string, .string_view, .static => true,
        else => false,
    };
    const name: []const u8 = if (text) "s" else "v";
    const sigil: []const u8 = if (!view) "" else if (self.ctx.types.get(expected) == .write_view) "!" else "?";
    return self.ctx.arena.allocator().print("; `{s}` may be `none`: unwrap it first, `if {s}{s} as {s}`, and use `{s}`", .{ shown, sigil, shown, name, name });
}

/// A `U16`, what `net.Listener.port()` gives since 0.7, where an `Int`
/// is expected: the error's exact fix widens it, `Int(p)`, which loses
/// nothing. False for any other mismatch.
fn portAsInt(self: *Checker, e: Sexp, expected: TypeId, actual: TypeId) Error!bool {
    if (expected != self.t().int_id) return false;
    // A `port()` call's, which 0.6 gave as an `Int`: another `U16` is
    // no such spelling.
    if (!e.isKind(.call) or ir.Call.args(e).len != 0) return false;
    const callee = ir.Call.callee(e);
    if (!callee.isKind(.member) or !std.mem.eql(u8, self.text(ir.Member.name(callee)), "port")) return false;
    switch (self.ctx.types.get(actual)) {
        .int => |i| if (i.signed or i.bits != 16) return false,
        else => return false,
    }
    const plain = CallCheck.sourceText(self, e);
    const widened = try std.fmt.allocPrint(self.ctx.arena.allocator(), "Int({s})", .{plain});
    const span = self.ctx.span(e);
    const row = comptime fixits.byId("net.Listener.port");
    try self.ctx.errAtEdits(e, row, &.{.{ .start = span.start, .end = span.end, .text = widened }}, "type mismatch: expected `Int`, got `U16`; widen it, `{s}`", .{widened});
    return true;
}

/// Where a `String` is expected and a `?String` (or a `Static`) is
/// given: a `String` owns its text, so the way out is a copy, or a
/// place that only reads, `?String`.
pub fn ownerHint(self: *Checker, e: Sexp, expected: TypeId, actual: TypeId) Error![]const u8 {
    if (expected != self.t().string_id) return "";
    if (actual != self.t().string_view_id and actual != self.t().static_id) return "";
    // A bare match's binding is the owner's place, which `<` does not
    // move: the copy reads it bare.
    const shown = if (e.isKind(.move) and try PatternCheck.forUsePayload(self, ir.Move.operand(e))) ir.Move.operand(e) else e;
    return self.ctx.arena.allocator().print("; a `String` owns its text: write `String({s})` to copy it, or declare the place `?String` to only read it", .{try plainText(self, shown)});
}

/// Why a `?String` is not a `Static`, and the way out, when `actual`
/// is the text of a `?String` (or a `String`) and `expected` a `Static`
/// (also in an optional): the text may view a `String`, which a
/// `Static` never does.
pub fn staticHint(self: *Checker, e: Sexp, expected: TypeId, actual: TypeId) []const u8 {
    const want = switch (self.ctx.types.get(expected)) {
        .optional => |inner| inner,
        else => expected,
    };
    if (want != self.t().static_id) return "";
    const got = sema.unwrapViews(self.ctx, switch (self.ctx.types.get(actual)) {
        .optional => |inner| inner,
        else => actual,
    });
    if (got != self.t().string_view_id and got != self.t().string_id) return "";
    // A local's type is fixed where it is first bound: one bound to a
    // literal that is meant to own its text is declared `String`, which
    // makes the literal one.
    if (self.expect.static_target.len > 0 and CompatCheck.sameSite(e, self.expect.static_target_value)) return (if (got == self.t().string_id)
        self.ctx.arena.allocator().print("; `{s}` is a `Static`, bound to a literal's text: declare it `{s}: String = ...` to own its text", .{ self.expect.static_target, self.expect.static_target })
    else
        self.ctx.arena.allocator().print("; `{s}` is a `Static`, bound to a literal's text, and a `?String` may view a `String`: declare it `{s}: ?String = ...` to hold other text", .{ self.expect.static_target, self.expect.static_target })) catch "";
    return "; a `Static` is a literal, or text derived only from literals, and a `?String` may view a `String`. A parameter or field that only reads its text is declared `?String`, which takes a `Static` too";
}

/// The type a variant literal (`.V`, `.V(...)`) takes where a view
/// held by address goes (`?Val`, `!Color`, `(?Val)?`): the viewed
/// type, as `Val.V(...)` has, so the literal is a value made where it
/// stands, viewed as one is or rejected. A view that holds a copy of
/// the value (`?Color`, `sema.viewByValue`) takes the literal itself.
/// Any view of `error` or of a union takes the error union or `error`,
/// whose member the literal names (`checkShortForm`).
/// Null for any other form or expected type, and for a name that is
/// no variant of the viewed enum, which `checkContextual` reports
/// (an error's name where a `T!` goes, too).
pub fn variantUnderView(self: *Checker, e: Sexp, expected: TypeId) Error!?TypeId {
    const name = if (e.isKind(.enum_lit))
        ir.EnumLit.name(e)
    else if (e.isKind(.call) and ir.Call.callee(e).isKind(.enum_lit))
        ir.EnumLit.name(ir.Call.callee(e))
    else
        return null;
    const view = liftTarget(self, expected);
    switch (self.ctx.types.get(view)) {
        .read_view, .write_view => {},
        else => return null,
    }
    const viewed = sema.unwrapViews(self.ctx, view);
    // A member where a view of `error` or of a union goes is of its
    // own set, as `E.name` is, and is viewed as that value is.
    if (viewed == self.t().any_error_id or sema.isErrorUnion(self.ctx, viewed)) return viewed;
    if (!sema.viewHeldAsPointer(self.ctx, view)) return null;
    if (try sema.lookupVariant(self.ctx, viewed, self.text(name)) == null) return null;
    return viewed;
}

/// The object `.(fields)` makes where a view of it goes: the viewed
/// type, as `Pos(fields)` has, so the value is made where it stands and
/// then goes as that value goes: a `?Pos` views it, and a `!Pos` or a
/// `?Pos?` rejects it, as it rejects `Pos(fields)`. Null for any other
/// form or expected type.
pub fn dotUnderView(self: *Checker, e: Sexp, expected: TypeId) ?TypeId {
    if (!e.isKind(.call) or !ir.Call.callee(e).isKind(.dot_type)) return null;
    const view = liftTarget(self, expected);
    return switch (self.ctx.types.get(view)) {
        .read_view, .write_view => sema.unwrapViews(self.ctx, view),
        else => null,
    };
}

/// A string literal where a `U8` goes is its one byte, and where a
/// `[N]U8` goes, its bytes, as an integer literal takes the type its
/// context gives it: found (`bytes`) for its statement to be checked
/// again with the literal written as the integer or array literal it
/// is (`checkRewritten`). Null where `target` is neither, so the literal
/// stays text.
pub fn byteString(self: *Checker, e: Sexp, target: TypeId) Error!?TypeId {
    const len: ?u64 = switch (self.ctx.types.get(target)) {
        .array => |a| if (CompatCheck.isU8(self.ctx, a.elem)) (sema.arrayLen(self.ctx, a) orelse return null) else return null,
        else => if (CompatCheck.isU8(self.ctx, target)) null else return null,
    };
    const lit = self.text(e);
    const mark = self.ctx.diagnostics.items.len;
    try ExprCheck.checkByteEscapes(self, e);
    if (self.ctx.diagnostics.items.len > mark) return self.t().invalid_id;
    const bytes = CompatCheck.textLiteralBytes(self.ctx.arena.allocator(), lit) orelse return self.t().invalid_id;
    if (len) |n| {
        if (bytes.len != n) {
            try self.errAt(e, "string literal `{s}` is {d} byte{s}; `{s}` needs {d}", .{ lit, bytes.len, CompatCheck.plural(bytes.len), try self.tyName(target), n });
            return self.t().invalid_id;
        }
    } else if (bytes.len != 1) {
        try self.errAt(e, "{s}", .{try notOneByte(self, lit, bytes.len)});
        return self.t().invalid_id;
    }
    // Every statement and declaration that holds a string literal is
    // checked under a mark (`checkRewritten`).
    if (self.rewrites_open == 0) {
        try self.errAt(e, "internal error: string literal `{s}` is a byte here, outside any statement checked again", .{lit});
        return self.t().invalid_id;
    }
    for (self.bytes.items) |l| if (l.pos == e.src.pos) return target;
    try self.bytes.append(self.ctx.allocator, .{ .pos = e.src.pos, .bytes = bytes, .array = len != null });
    return target;
}

/// A string literal where a `String` goes, its one candidate type (a
/// `String` place, field, or argument, or the `String` of a `String?`
/// or a `String!`), makes that `String` where it stands, as
/// `String("…")` does: found (`owned_strings`) for its statement to be
/// checked again with the literal written so (`checkRewritten`). Null
/// where `target` is no `String`, so the literal stays a `Static`.
pub fn ownedString(self: *Checker, e: Sexp, target: TypeId) Error!?TypeId {
    if (target != self.t().string_id) return null;
    // Every statement and declaration that holds a string literal is
    // checked under a mark (`checkRewritten`).
    if (self.rewrites_open == 0) {
        try self.errAt(e, "internal error: string literal `{s}` is a `String` here, outside any statement checked again", .{self.text(e)});
        return self.t().invalid_id;
    }
    // One rewritten already is checked from a copy of the tree the
    // rewrite did not reach; checking it again would never end.
    if (self.owned_done.contains(e.src.pos)) {
        try self.errAt(e, "internal error: string literal `{s}` is a `String` here, in a copy its rewrite does not reach", .{self.text(e)});
        return self.t().invalid_id;
    }
    for (self.owned_strings.items) |pos| if (pos == e.src.pos) return target;
    try self.owned_strings.append(self.ctx.allocator, e.src.pos);
    return target;
}

/// Why string literal `lit`, of `n` bytes, is no `U8`: its size, a
/// raw escape's bytes and the double-quoted literal that is the byte,
/// or the bytes of a character outside ASCII.
pub fn notOneByte(self: *Checker, lit: []const u8, n: usize) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    const body = lit[1 .. lit.len - 1];
    if (lit[0] == '\'' and std.mem.findScalar(u8, body, '\\') != null) {
        const quoted = try std.fmt.allocPrint(a, "\"{s}\"", .{body});
        const escaped = std.zig.string_literal.parseAlloc(a, quoted) catch null;
        if (escaped != null and escaped.?.len == 1) {
            const b = escaped.?[0];
            const what = switch (b) {
                '\n' => "a newline",
                '\t' => "a tab",
                '\r' => "a carriage return",
                '\\' => "a backslash",
                else => try std.fmt.allocPrint(a, "the byte 0x{x:0>2}", .{b}),
            };
            const raw = if (body.len == 2) try std.fmt.allocPrint(a, "the two bytes `\\` and `{c}`", .{body[1]}) else try std.fmt.allocPrint(a, "the {d} bytes `{s}`", .{ n, body });
            return std.fmt.allocPrint(a, "`{s}` is raw, {s}; for {s} write `{s}`", .{ lit, raw, what, quoted });
        }
        return std.fmt.allocPrint(a, "`{s}` is {d} bytes, and raw: a `U8` is one byte, and a `\\` is a byte of its own in single quotes; write the literal in double quotes for its escapes", .{ lit, n });
    }
    if (n > 1 and body.len == n and body[0] >= 0x80 and (std.unicode.utf8ByteSequenceLength(body[0]) catch 0) == n)
        return std.fmt.allocPrint(a, "`{s}` is one character of {d} bytes; a `U8` is one byte", .{ lit, n });
    if (n == 0) return std.fmt.allocPrint(a, "`{s}` holds no bytes; a `U8` is one byte", .{lit});
    return std.fmt.allocPrint(a, "`{s}` is {d} bytes; a `U8` is one byte", .{ lit, n });
}

/// `c == 'A'`, `c - '0'`: a string literal beside a `U8` goes where a
/// `U8` does (`byteString`). The `U8`, or null.
pub fn byteBeside(self: *Checker, operands: [2]Sexp, a: TypeId, b: TypeId) Error!?TypeId {
    for (operands, [2]TypeId{ b, a }) |o, other| {
        if (o != .src or !sema.isStringLiteralText(self.text(o))) continue;
        const ty = sema.unwrapViews(self.ctx, other);
        if (!CompatCheck.isU8(self.ctx, ty)) continue;
        try checkExpr(self, o, ty);
        return ty;
    }
    return null;
}

/// A short form, `.name` or `.name(fields)`, which names a variant
/// or a member of the type its context gives, `target`: the type
/// recorded for it, which emit reads. Where any error or a union goes,
/// it is the member of the one set that has it (the set's type, as
/// `E.name` has); where a `T!` goes, a variant of `T`, since a function
/// fails only by naming the error set. The member's fields are then
/// checked against its set's, as `E.name(fields)`'s are.
pub fn checkShortForm(self: *Checker, e: Sexp, expected: TypeId, target: TypeId) Error!TypeId {
    const call: ?Sexp = if (e.isKind(.call)) e else null;
    const name = ir.EnumLit.name(if (call) |c| ir.Call.callee(c) else e);
    const ty = if (target == self.t().any_error_id)
        try BuiltinCheck.resolveErrorName(self, name)
    else if (sema.isErrorUnion(self.ctx, target))
        try BuiltinCheck.unionMemberSet(self, target, name)
    else blk: {
        if (self.ctx.types.get(expected) == .fallible and !self.isPoison(target) and
            (try sema.lookupVariant(self.ctx, target, self.text(name))) == null)
        {
            const sets = try sema.errorSetsWith(self.ctx, self.text(name));
            if (sets.len > 0) {
                try BuiltinCheck.bareErrorName(self, name, target, sets);
                break :blk self.t().invalid_id;
            }
        }
        break :blk target;
    };
    // `.no` where a `(E?)!` goes names no failure, and an error value is
    // no result there.
    if (self.ctx.types.get(expected) == .fallible and sema.isErrorValue(self.ctx, ty)) {
        const set = try self.tyName(ty);
        try self.errAt(e, "`{s}` is an error, which meets `{s}` only as the failure, named with its set: write `return {s}{s}`", .{ CallCheck.sourceText(self, e), try self.tyName(expected), set, CallCheck.sourceText(self, e) });
        if (call) |x| try CallCheck.synthArgs(self, ir.Call.args(x));
        return self.t().invalid_id;
    }
    const c = call orelse {
        try BuiltinCheck.checkEnumLit(self, name, ty);
        return ty;
    };
    try self.checkShorthands(ir.Call.args(c));
    if (self.isPoison(ty)) {
        try CallCheck.synthArgs(self, ir.Call.args(c));
        return ty;
    }
    try BuiltinCheck.checkPayloadVariant(self, c, ty);
    try self.ctx.recordType(ir.Call.callee(c), ty);
    return ty;
}

/// A constructor call `C(...)` or `.v(...)` typed by the type its
/// context gives it (`checkContextual`); null for any other call.
pub fn contextualCall(self: *Checker, e: Sexp, expected: TypeId, target: TypeId) Error!?TypeId {
    const callee = ir.Call.callee(e);
    if (callee.isKind(.enum_lit)) return try checkShortForm(self, e, expected, target);
    if (callee.isKind(.dot_type)) return try checkDotConstructor(self, e, target);
    // `Wrap(...)` where a `Wrap[Int]` is expected.
    const tt = self.ctx.types.get(target);
    if (callee != .src or tt != .parameterized_nominal) return null;
    const id = CallCheck.lookupQuiet(self, callee) orelse return null;
    if (self.ctx.ref(id) != tt.parameterized_nominal.sym) return null;
    // `Frozen(x)` and `Actor(x)` take their types from `x`
    // (`frozenMake`, `actorMake`).
    if (self.ctx.ref(id) == self.ctx.builtins.frozen or self.ctx.ref(id) == self.ctx.builtins.actor) return null;
    _ = try ExprCheck.useName(self, callee);
    try self.checkShorthands(ir.Call.args(e));
    if (self.ctx.ref(id) == self.ctx.builtins.signal and !CompatCheck.sameNode(e, self.expect.shared_operand)) {
        try self.errAt(callee, Checker.stack_signal, .{});
        try CallCheck.synthArgs(self, ir.Call.args(e));
    } else if (self.ctx.ref(id) == self.ctx.builtins.list) {
        try BuiltinCheck.checkListConstruction(self, e, target);
    } else if (self.ctx.ref(id) == self.ctx.builtins.table) {
        try StdFormCheck.checkTableConstruction(self, e);
    } else {
        const r = self.ctx.ref(id);
        const foreign: ?Checker.ForeignFields = if (self.ctx.owns(r)) null else .{ .ctx = self.ctx.foreign_semas.get(r.module_id).?, .module_id = r.module_id };
        try noteMade(self, r, target, callee.src.pos);
        // `Map(capacity: n)` where a `Map[K, V]` is expected: written
        // through the maker its type has.
        if (try CallCheck.genericMaker(self, e, r, ir.Call.args(e), callee.src.pos)) |_| return target;
        _ = try CallCheck.construct(self, r.sym, ir.Call.args(e), callee.src.pos, .{ .params = sema.paramRefs(self.ctx, r), .args = tt.parameterized_nominal.args }, foreign);
    }
    return target;
}

/// `.(fields)` where its context gives the object type `target` (the
/// expected type without its `?` and `!`): the constructor call
/// `T(fields)`, checked as that call is, by the same rules and with
/// the same messages. Where no object type goes, it is reported.
pub fn checkDotConstructor(self: *Checker, e: Sexp, target: TypeId) Error!TypeId {
    const callee = ir.Call.callee(e);
    const args = ir.Call.args(e);
    try self.checkShorthands(args);
    if (self.isPoison(target)) {
        try CallCheck.synthArgs(self, args);
        return target;
    }
    const decl = sema.nominalDecl(self.ctx, target);
    if (!sema.isObject(self.ctx, target) or fromPrelude(self, decl)) {
        const name = try self.tyName(target);
        const kind = self.ctx.types.get(target);
        if (kind == .type_var or kind == .ct_param) {
            _ = try CallCheck.badCall(self, args, callee, "`.(...)` needs a known object type, and `{s}` is a type parameter: write the type's name, `Type(...)`", .{name});
        } else if (sema.isPlainEnum(self.ctx, target) or sema.enumVariantCount(self.ctx, target) != null) {
            _ = try CallCheck.badCall(self, args, callee, "`.(...)` makes an object, and `{s}` is an enum: name a variant, `.name` or `.name(...)`", .{name});
        } else if (heldObject(self, target)) |held| {
            _ = try CallCheck.badCall(self, args, callee, "`.(...)` makes an object, and `{s}` is {s}: write `{s}.(...)`", .{ name, held.what, held.sigil });
        } else if (decl) |d| {
            const maker = d.symbol().name;
            if (builtInMaker(self, target, decl)) {
                _ = try CallCheck.badCall(self, args, callee, "`.(...)` makes an object a program declares, and `{s}` is built in: write `{s}(...)`", .{ name, maker });
            } else _ = try CallCheck.badCall(self, args, callee, "`.(...)` makes an object, and `{s}` is built in", .{name});
        } else {
            _ = try CallCheck.badCall(self, args, callee, "`.(...)` makes an object, and `{s}` is not an object type", .{name});
        }
        return self.t().invalid_id;
    }
    const foreign: ?Checker.ForeignFields = if (decl.?.module_id) |m| .{ .ctx = self.ctx.foreign_semas.get(m).?, .module_id = m } else null;
    const subst: TypeSubst = switch (self.ctx.types.get(target)) {
        .parameterized_nominal => |pn| .{ .params = sema.paramRefs(self.ctx, pn.sym), .args = pn.args },
        else => TypeSubst.empty,
    };
    if (!subst.isEmpty()) try noteMade(self, self.ctx.types.get(target).parameterized_nominal.sym, target, self.startOf(callee));
    return CallCheck.construct(self, decl.?.sym, args, self.startOf(callee), subst, foreign);
}

/// `.(...).x` or `.(...).f()`: the value a member is read of gets no
/// type from where the member goes. Reported, its arguments checked on
/// their own; true when `obj` is one.
pub fn dotBeforeMember(self: *Checker, obj: Sexp) Error!bool {
    if (!obj.isKind(.call) or !ir.Call.callee(obj).isKind(.dot_type)) return false;
    _ = try CallCheck.badCall(self, ir.Call.args(obj), ir.Call.callee(obj), "`.(...)` takes its type from where it goes, and a value whose member is read goes nowhere: write `Type(...)`", .{});
    try self.ctx.recordType(obj, self.t().invalid_id);
    return true;
}

/// A box or a shared handle of an object, `^Pos` or `*Pos`, which
/// `^.(...)` or `*.(...)` makes: what it is, and its sigil; null for any
/// other type.
fn heldObject(self: *Checker, ty: TypeId) ?struct { what: []const u8, sigil: []const u8 } {
    if (sema.boxedType(self.ctx, ty)) |inner| return if (sema.isObject(self.ctx, inner)) .{ .what = "a box", .sigil = "^" } else null;
    return switch (self.ctx.types.get(ty)) {
        .shared => |inner| if (sema.isObject(self.ctx, inner)) .{ .what = "a shared handle", .sigil = "*" } else null,
        else => null,
    };
}

/// Whether the built-in type `ty` is made by a call of its name, as
/// `List()`, `Cell(0)`, `Map()`, `Set()`, `HashMap()`, and `HashSet()`
/// are; a `Task` or a `Chan` is made otherwise.
fn builtInMaker(self: *Checker, ty: TypeId, decl: ?sema.NominalDecl) bool {
    if (sema.listElem(self.ctx, ty) != null) return true;
    if (self.ctx.types.get(ty) == .parameterized_nominal and self.ctx.types.get(ty).parameterized_nominal.sym == self.ctx.builtins.cell) return true;
    if (!fromPrelude(self, decl)) return false;
    const name = decl.?.symbol().name;
    for ([_][]const u8{ "Map", "Set", "HashMap", "HashSet" }) |m| if (std.mem.eql(u8, name, m)) return true;
    return false;
}

/// Whether `decl` is a type of std.prelude (`Map`, `Set`, their
/// iterators), which a program names without declaring.
fn fromPrelude(self: *Checker, decl: ?sema.NominalDecl) bool {
    const m = (decl orelse return false).module_id orelse return false;
    for (self.ctx.imports) |imp| if (std.mem.eql(u8, imp.local_name, rig.builtin_binding_name)) return imp.module_id == m;
    return false;
}

/// The number type `inner` when `e` is a constant of literals
/// (`4 + 1`, `-1`) given where a view argument `?inner` goes.
fn literalsViewArg(self: *Checker, e: Sexp, expected: TypeId) Error!?TypeId {
    if (!CompatCheck.sameExpr(e, self.expect.view_arg) or !CompatCheck.isArithmetic(e)) return null;
    const inner = switch (self.ctx.types.get(expected)) {
        .read_view => |i| i,
        else => return null,
    };
    if (!sema.isNumeric(self.ctx, inner)) return null;
    const ty = try FlowCheck.synthQuiet(self, e);
    return if (ty == self.t().int_literal_id or ty == self.t().float_literal_id) inner else null;
}

/// A form whose type comes from context: its type, or null when `e`
/// is not one.
pub fn checkContextual(self: *Checker, e: Sexp, expected: TypeId) Error!?TypeId {
    const target = liftTarget(self, expected);
    switch (e) {
        .src => {
            const s = self.text(e);
            if (std.mem.eql(u8, s, "none")) return try checkNone(self, e, expected);
            // A number literal where a view argument `?N` goes is viewed
            // as `?5` is: a copy of the number.
            if (CompatCheck.sameExpr(e, self.expect.view_arg) and (sema.isIntLiteralText(s) or sema.isFloatLiteralText(s))) switch (self.ctx.types.get(expected)) {
                .read_view => |inner| if (sema.isNumeric(self.ctx, inner)) {
                    try checkExpr(self, e, inner);
                    return inner;
                },
                else => {},
            };
            if (sema.isStringLiteralText(s)) return try ownedString(self, e, target) orelse byteString(self, e, target);
            if (!sema.isIntLiteralText(s) or !(sema.isInteger(self.ctx, target) or self.ctx.types.get(target) == .slot)) return null;
            try BuiltinCheck.checkLiteralFits(self, e, target);
            return target;
        },
        // A constant of literals there (`f(4 + 1)`, `f(-1)`) is a number
        // made in the statement: it takes the viewed type, and the call
        // views it as the temporary it is, as it views `f(y + 1)` (Core
        // §3), so no view of it outlives the statement.
        .list => if (try literalsViewArg(self, e, expected)) |inner| {
            try checkExpr(self, e, inner);
            try checkActual(self, e, inner, expected);
            return inner;
        },
        else => return null,
    }
    const head = e.kind() orelse return null;
    switch (head) {
        // `?5` where a `?Int` is expected: the literal takes the
        // viewed type, as it would bare.
        .read => {
            const operand = ir.Read.operand(e);
            // `?.red` where a `?C` is expected: the enum literal takes
            // the viewed enum, a constant, as it would bare; and so does
            // a variant made there, `?.line(v: xs)`, as a temporary of its
            // statement (`readLeaf`).
            if (operand.isKind(.enum_lit) or (operand.isKind(.call) and ir.Call.callee(operand).isKind(.enum_lit))) switch (self.ctx.types.get(expected)) {
                .read_view => |inner| {
                    try checkExpr(self, operand, inner);
                    if (operand.isKind(.call)) try readLeaf(self, operand);
                    return expected;
                },
                else => return null,
            };
            const lit = if (operand.isKind(.neg)) ir.Neg.operand(operand) else operand;
            if (lit != .src or !(sema.isIntLiteralText(self.text(lit)) or sema.isFloatLiteralText(self.text(lit)))) return null;
            const inner = switch (self.ctx.types.get(expected)) {
                .read_view => |i| i,
                else => return null,
            };
            if (!sema.isNumeric(self.ctx, inner)) return null;
            try checkExpr(self, operand, inner);
            return expected;
        },
        .neg => {
            const operand = ir.Neg.operand(e);
            if (operand != .src or !sema.isIntLiteralText(self.text(operand)) or !sema.isInteger(self.ctx, target)) return null;
            try BuiltinCheck.checkLiteralFits(self, e, target);
            try self.ctx.recordType(operand, target);
            return target;
        },
        .enum_lit => return try checkShortForm(self, e, expected, target),
        .call => {
            // A call marked `&` gives a task of what the call gives,
            // which `taskOf` types and checks, whatever the context.
            const made = try contextualCall(self, e, expected, target) orelse return null;
            return if (ir.Call.task(e) != .nil) try CallCheck.taskOf(self, e, made) else made;
        },
        .builtin => {
            const ty = try BuiltinCheck.synthBuiltin(self, e, target);
            return if (ty == self.t().int_literal_id) target else ty;
        },
        .lambda => {
            if (self.ctx.types.get(target) == .function) {
                const ty = try ClosureCheck.checkLambda(self, e, target);
                if (!CompatCheck.sameNode(e, self.expect.viewed_callable) and !CompatCheck.sameNode(e, self.expect.callable_kept)) return ty;
                // Reported here; the closure is not checked as escaping.
                try self.errAt(e, "a closure literal is not a function value `{s}`; declare the parameter `?{s}` to pass the closure to the call as a view", .{ try self.tyName(target), try self.tyName(target) });
                return self.t().invalid_id;
            }
            if (sema.callableFn(self.ctx, target) != null) return try ClosureCheck.viewedLambda(self, e, target);
            const fn_ty = ClosureCheck.ownedClosureType(self, target) orelse return null;
            try self.errAt(e, "`{s}` is an owned closure; write `*|...| body` to make one", .{try self.tyName(target)});
            _ = try ClosureCheck.checkLambda(self, e, fn_ty);
            return self.t().invalid_id;
        },
        .share => {
            const operand = ir.Share.operand(e);
            if (try shareOfNone(self, e, target)) return target;
            if (operand.isKind(.lambda) and sema.callableFn(self.ctx, target) != null) {
                try self.errAt(e, "`{s}` views a closure for the call; write the closure without `*` (remove the `*`)", .{try self.tyName(target)});
                _ = try ClosureCheck.checkLambda(self, operand, sema.callableFnTy(self.ctx, target).?);
                return target;
            }
            if (operand.isKind(.lambda)) {
                const ty = try ClosureCheck.ownedClosure(self, operand, ClosureCheck.ownedClosureType(self, target));
                if (!CompatCheck.compatible(self.ctx, ty, expected)) try mismatch(self, e, expected, ty);
                return ty;
            }
            const tt = self.ctx.types.get(target);
            if (tt != .shared) return null;
            // A handle made where a shared API object goes is made of
            // its own type, then erased (`eraseShared`).
            if (sema.apiObject(self.ctx, tt.shared) != null) return null;
            // An owned closure is made only from a closure literal,
            // where a handle's value is a function as where `*f`
            // stands alone (`synthShare`).
            if (self.ctx.types.get(tt.shared) == .function) {
                try self.errAt(operand, "`*` makes an owned closure only from a closure literal: `*|...| body`", .{});
                return self.t().invalid_id;
            }
            // `*` of a weak handle upgrades it whatever is expected
            // (`weakUpgrade`), so it makes no `*~T`: synthesized, it
            // mismatches. An operand typed where it stands is typed
            // first, and checked against the handle's value only where
            // it is no weak handle.
            if (self.ctx.types.get(sema.unwrapViews(self.ctx, tt.shared)) == .weak) return null;
            if (typedWhereItStands(self, operand)) {
                const ty = try shareOperand(self, operand, null);
                if (try weakUpgrade(self, e, ty)) |upgraded| {
                    if (!CompatCheck.compatible(self.ctx, upgraded, expected)) try mismatch(self, e, expected, upgraded);
                    return upgraded;
                }
                if (self.isPoison(ty)) return target;
                try recordUse(self, operand, .take);
                if (operand == .list and self.ctx.quiet == 0) try self.expected.put(self.ctx.allocator, CompatCheck.nodeId(operand), tt.shared);
                try checkActual(self, operand, ty, tt.shared);
                return target;
            }
            _ = try shareOperand(self, operand, tt.shared);
            return target;
        },
        .box => {
            if (sema.boxedType(self.ctx, target) == null) return null;
            // A box made where a box of an API object goes is made of
            // its own type, then erased (`eraseBox`).
            if (sema.objectHeld(self.ctx, target) != null) return null;
            const ty = try synthBox(self, e, target);
            return if (self.isPoison(ty)) ty else target;
        },
        .array => return CallCheck.checkArray(self, e, target),
        .array_fill => return if (self.ctx.types.get(target) == .array) try CallCheck.checkArrayFill(self, e, target) else null,
        .@"if" => _ = try FlowCheck.checkIfValue(self, e, expected, .value),
        .match => _ = try PatternCheck.checkMatch(self, e, .value, expected),
        .@"while", .@"for", .labeled => {
            if (!FlowCheck.isValueLoop(self, e)) return try FlowCheck.noLoopValue(self, e, expected);
            _ = try FlowCheck.checkLoopValue(self, e, expected, true);
        },
        .block => _ = try ExprCheck.synthBlock(self, e, expected),
        .raw_block => {
            self.raw_depth += 1;
            defer self.raw_depth -= 1;
            try checkExpr(self, ir.RawBlock.body(e), expected);
        },
        .@"??", .@"catch" => {
            const ty = if (head == .@"??") try ExprCheck.synthCoalesce(self, e, expected) else try ExprCheck.synthCatch(self, e, expected);
            // A view either branch gives is copied out where its
            // value is expected (`copiedOut`).
            if (CompatCheck.compatible(self.ctx, ty, expected)) try recordAdapted(self, e, ty, expected) else try mismatch(self, e, expected, ty);
            return ty;
        },
        else => return null,
    }
    return expected;
}

/// `none` where `expected` is required: an optional (possibly
/// fallible). Returns the optional type.
pub fn checkNone(self: *Checker, e: Sexp, expected: TypeId) Error!TypeId {
    var ty = expected;
    while (true) {
        switch (self.ctx.types.get(ty)) {
            .optional => return ty,
            .fallible => |i| ty = i.ok,
            else => break,
        }
    }
    // `?T?` is a view of a `T?`, which `none` is no value of; a view
    // that may be missing is `(?T)?`.
    switch (self.ctx.types.get(expected)) {
        .read_view, .write_view => |viewed| if (self.ctx.types.get(viewed) == .optional) {
            const payload = self.ctx.types.get(viewed).optional;
            const view = try self.ctx.intern(if (self.ctx.types.get(expected) == .read_view) .{ .read_view = payload } else .{ .write_view = payload });
            const fixed = try self.ctx.intern(.{ .optional = view });
            try self.errAt(e, "`none` needs an optional type; `{s}` is a view of an optional, not an optional view (write `{s}`)", .{ try self.tyName(expected), try self.tyName(fixed) });
            return self.t().invalid_id;
        },
        else => {},
    }
    // Spelled as a type is: `*B?`, `([2]Int)?`.
    const optional = try self.ctx.intern(.{ .optional = expected });
    try self.errAt(e, "`none` needs an optional type; `{s}` is not optional (write `{s}`)", .{ try self.tyName(expected), try self.tyName(optional) });
    return self.t().invalid_id;
}

/// What a contextual form (literal, `.variant`, constructor) should
/// produce when `expected` may lift it: `T` for `T?` and `T!`.
pub fn liftTarget(self: *Checker, expected: TypeId) TypeId {
    var ty = expected;
    while (true) {
        switch (self.ctx.types.get(ty)) {
            .optional => |i| ty = i,
            .fallible => |i| ty = i.ok,
            else => return ty,
        }
    }
}

/// Record how `e`, of type `actual`, adapts to the `expected` its
/// context gives: a view copied out (`copiedOut`) is read through
/// (`readOf`), and so is a write view passed where a read view that
/// copies its value is expected; a literal takes a concrete type.
pub fn recordAdapted(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!void {
    try recordAdaptedType(self, e, actual, expected);
    try recordLift(self, e, self.ctx.typeOf(e) orelse actual, expected);
    // A view copied out adapts as the value it copies: `?B.y` where
    // an error with fields goes widens as `B.y` does.
    const value = if (CompatCheck.copiedOut(self.ctx, actual, expected)) sema.copiedThrough(self.ctx, actual) orelse actual else actual;
    try recordCodeWidening(self, e, value, expected);
}

/// An error whose set has no fields, where an error that may carry
/// them goes (`error`, or a set or union with fields), through any
/// optionals: a code that becomes a `rig.ErrorValue` with no fields.
pub fn recordCodeWidening(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!void {
    if (!sema.isErrorSet(self.ctx, actual) or sema.setHasFields(self.ctx, actual)) return;
    const into = sema.unwrapOptionals(self.ctx, expected);
    if (into == self.t().any_error_id or (sema.isErrorSet(self.ctx, into) and sema.setHasFields(self.ctx, into))) try self.ctx.record(.code_widenings, e, {});
}

/// Record the optional `e`'s value becomes where `expected` goes
/// (`SemContext.recordLift`): `none`, which needs the optional's type,
/// and a value of type `actual` (or the value a view of that type
/// copies out, `copiedOut`) with fewer levels of optional than the
/// optional `expected` is or holds, which Zig lifts into it on its own.
/// Emit writes either explicitly where an optional is not Zig's `?T`
/// (`sema.optionalRouted`). Any other value is no lift.
pub fn recordLift(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!void {
    const ts = self.ctx.types;
    var into = expected;
    while (ts.get(into) == .fallible) into = ts.get(into).fallible.ok;
    if (ts.get(into) != .optional) return self.ctx.recordLift(e, null);
    if (sema.isNoneLeaf(self.ctx, e)) {
        return self.ctx.recordLift(e, .{ .into = into, .from = self.t().none_id });
    }
    var from = actual;
    while (!CompatCheck.meets(self.ctx, from, into)) from = sema.copiedThrough(self.ctx, from) orelse return self.ctx.recordLift(e, null);
    switch (ts.get(from)) {
        // `?none` copies out the `none` it views, and `<none` and
        // `+none` are the `none` they move or clone: each becomes the
        // optional as `none` does.
        .none_literal => return self.ctx.recordLift(e, if (from != actual or e.isKind(.move) or e.isKind(.clone)) .{ .into = into, .from = self.t().none_id } else null),
        .noreturn, .invalid, .unknown => return self.ctx.recordLift(e, null),
        else => {},
    }
    if (CompatCheck.optionalDepth(self.ctx, from) >= CompatCheck.optionalDepth(self.ctx, into)) return self.ctx.recordLift(e, null);
    try self.ctx.recordLift(e, .{ .into = into, .from = from });
}

pub fn recordAdaptedType(self: *Checker, e: Sexp, actual: TypeId, expected: TypeId) Error!void {
    const lifted = liftTarget(self, expected);
    if (CompatCheck.copiedOut(self.ctx, actual, expected)) return readOf(self, e, actual, .{ .slot = expected });
    if (self.ctx.types.get(actual) == .write_view) switch (self.ctx.types.get(lifted)) {
        .read_view => |inner| if (sema.viewByValue(self.ctx, inner)) return readOf(self, e, actual, .narrow),
        else => {},
    };
    if (actual != self.t().int_literal_id and actual != self.t().float_literal_id) return;
    const target = lifted;
    // A literal below `n` is a `Slot[n]`, checked as it is given one.
    if (self.ctx.types.get(target) == .slot and actual == self.t().int_literal_id) {
        try self.ctx.recordType(e, target);
        try recordLiteralType(self, e, target);
        return BuiltinCheck.checkLiteralFits(self, e, target);
    }
    if (!sema.isNumeric(self.ctx, target)) return;
    if (self.ctx.types.get(target) == .float) if (integerOnlyOp(e)) |op| {
        return self.errAt(op, "operator `{s}` is for integers, and its literal operands here take the type `{s}`", .{ @tagName(op.kind().?), try self.tyName(target) });
    };
    try self.ctx.recordType(e, target);
    try recordLiteralType(self, e, target);
    if (actual == self.t().int_literal_id) try BuiltinCheck.checkLiteralFits(self, e, target);
    if (self.ctx.types.get(target) == .float) try checkWholeDivision(self, e);
    try checkFloatConstant(self, e, target);
}

/// Whether `e` hands over a write view to a binding: each leaf of the
/// value it gives (`sema.yieldedLeaves`: through an `if`, `match`,
/// block, `??`, `catch`, `e!`, `e?`, and a loop used as a value) is a
/// call's result, `!x`, `<w`, or a jump.
pub fn yieldsWriteView(self: *Checker, e: Sexp) Error!bool {
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, e, &leaves);
    if (leaves.items.len == 0) return false;
    for (leaves.items) |leaf| switch (leaf.kind() orelse return false) {
        .call, .result_part, .write, .move, .@"return", .@"break", .@"continue", .panic => {},
        else => return false,
    };
    return true;
}

/// Every path in `decl` with a view of a place as its base (`(!p).x`,
/// `(?arr)[0]`, `(<(!p)).x`, `(?t).f(1)`): reported, in one walk over
/// the typed tree that visits each field, element, and slice once, so
/// no typing routine can route a path around the rule. The view goes
/// on the whole path (`!p.x`), and an assignment shows the write
/// itself (`p.x = 5`). What a base is comes from `viewOf`. Not this
/// rule's: a method's self (the positive fact `methods`), a value
/// that branches (`(!a if c else !b).x`), which `viewOf` calls no
/// view, and a view of a slice (`(?t[..])[0]`), whose written `!`
/// only read is decided as any such read (`writeViewRead`).
pub fn checkViewBases(self: *Checker, n: Sexp, root: Sexp, in_block: bool, module_level: bool) Error!void {
    if (n != .list) return;
    if (n.isKind(.member) or n.isKind(.index)) try viewBase(self, n, root, in_block, module_level);
    // A statement's parts are hinted at as that statement: each of a
    // block's statements, and an expression a function, a closure, or
    // a `match` arm has for its body. Only a block's statement can
    // have a binding put before it.
    const kind = n.kind() orelse .module;
    for (n.items()) |x| {
        const body = (kind == .lambda or kind == .fun or kind == .sub or kind == .arm) and x == .list and !x.isKind(.block) and isBodyOf(n, x);
        if (kind == .block or body) {
            try checkViewBases(self, x, x, kind == .block, false);
        } else try checkViewBases(self, x, root, in_block, module_level);
    }
}

/// Every view of C data in `n`, in one walk over the typed tree: a view
/// of it is only a call's argument or self, where the call keeps no view
/// of it and gives none back (SPEC §15). No loan is kept on C data, so
/// nothing would end a view that lasted. An argument that branches gives
/// what its leaves do.
pub fn checkCViews(self: *Checker, n: Sexp) Error!void {
    var passed: std.ArrayList(parser.NodeId) = .empty;
    defer passed.deinit(self.ctx.allocator);
    try cViewsIn(self, n, &passed);
}

/// `checkCViews` of `n`, but for the views in `passed`, each an argument
/// or a self that its call was asked about.
fn cViewsIn(self: *Checker, n: Sexp, passed: *std.ArrayList(parser.NodeId)) Error!void {
    if (n != .list) return;
    const mark = passed.items.len;
    defer passed.shrinkRetainingCapacity(mark);
    if (n.isKind(.call)) try cViewsOfCall(self, n, passed);
    if (n.isKind(.read) or n.isKind(.write)) if (std.mem.findScalar(parser.NodeId, passed.items, n.list.id) == null) if (try viewsCData(self, n)) |name| {
        const shown = try CompatCheck.oneLine(self.ctx.arena.allocator(), CallCheck.sourceText(self, n));
        return self.errAt(n, "`{s}` is a view of C data, which Rig cannot check, so it can only be a call's argument or self: copy the value, `new_{s} = {s}`, and use the copy", .{ shown, name, name });
    };
    for (n.items()) |x| try cViewsIn(self, x, passed);
}

/// Asks call `n` about each view of C data it is given, and adds those it
/// is given with a sigil to `passed`.
fn cViewsOfCall(self: *Checker, n: Sexp, passed: *std.ArrayList(parser.NodeId)) Error!void {
    const params = self.ctx.callParamsOf(n);
    const callee = ir.Call.callee(n);
    const has_self = if (params) |p| p.fills.len > 0 and p.fills[0] == .self else callee.isKind(.member);
    if (has_self and callee.isKind(.member)) try cViewsGiven(self, n, ir.Member.object(callee), .self, params, passed);
    for (ir.Call.args(n), 0..) |arg, i| {
        try cViewsGiven(self, n, if (arg.isKind(.kwarg)) ir.Kwarg.value(arg) else arg, .{ .arg = @intCast(i) }, params, passed);
    }
}

/// The views of C data that `value`, which fills `what` of call `n`, may
/// give it: reported where the call keeps one or gives one back.
fn cViewsGiven(self: *Checker, n: Sexp, value: Sexp, what: sema.ParamFill, params: ?sema.CallParams, passed: *std.ArrayList(parser.NodeId)) Error!void {
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, value, &leaves);
    for (leaves.items) |leaf| {
        const name = (try viewsCData(self, leaf)) orelse cDataName(self, leaf) orelse continue;
        // A bare name is viewed where a view parameter takes it, and is
        // copied anywhere else.
        if (leaf == .list) {
            try passCView(self, leaf, passed);
        } else if (self.ctx.viewOf(leaf) == null and self.ctx.viewOf(value) == null and !(if (params) |p| p.fillsView(what) else false)) continue;
        const how = cViewLasts(self, n, what, params) orelse continue;
        const shown = try CompatCheck.oneLine(self.ctx.arena.allocator(), CallCheck.sourceText(self, ir.Call.callee(n)));
        try self.errAt(leaf, "{s}{s}{s} view of `{s}`, which is C data that Rig cannot check: copy the value, `new_{s} = {s}`, and pass the copy", .{ if (how == .task) "" else "`", if (how == .task) "a task" else shown, switch (how) {
            .task => " keeps a",
            .kept => "` keeps a",
            .given => "` gives back a",
        }, name, name, name });
    }
}

/// Adds view `e` to `passed`, and each view that a `?` over a branching
/// value puts on its leaves.
fn passCView(self: *Checker, e: Sexp, passed: *std.ArrayList(parser.NodeId)) Error!void {
    if (!e.isKind(.read) and !e.isKind(.write)) return;
    try passed.append(self.ctx.allocator, e.list.id);
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, ir.get(e, .operand), &leaves);
    for (leaves.items) |leaf| try passCView(self, leaf, passed);
}

/// How a view of C data that fills `what` of call `n` would outlast the
/// call, or null: the call is a task, keeps it, or gives it back. A call
/// with no parameters recorded is a form of the language's own, or makes
/// a value of its arguments: it keeps what its result can hold.
fn cViewLasts(self: *Checker, n: Sexp, what: sema.ParamFill, params: ?sema.CallParams) ?enum { task, kept, given } {
    if (ir.Call.task(n) != .nil) return .task;
    const ty = self.ctx.typeOf(n) orelse sema.type_invalid;
    const holds = !self.isPoison(ty) and (sema.mayHoldView(self.ctx, ty) or sema.mayHoldMarkedView(self.ctx, ty));
    const p = params orelse return if (holds) .kept else null;
    if (if (what == .self) p.storesSelf() else p.stores(what.arg)) return .kept;
    if (holds and (if (what == .self) p.resultCarriesSelf() else p.resultCarries(what.arg))) return .given;
    return null;
}

/// The C data that `e`, a `?` or a `!` over a name or over a value that
/// may give one, views.
fn viewsCData(self: *Checker, e: Sexp) Error!?[]const u8 {
    if (!e.isKind(.read) and !e.isKind(.write)) return null;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, ir.get(e, .operand), &leaves);
    for (leaves.items) |leaf| if (cDataName(self, leaf) orelse try viewsCData(self, leaf)) |name| return name;
    return null;
}

/// The name of the C data `e` names, or null: also where the name was
/// reported outside `raw`, which is what is wrong there.
fn cDataName(self: *Checker, e: Sexp) ?[]const u8 {
    if (e != .src or std.mem.findScalar(u32, self.c_outside.items, e.src.pos) != null) return null;
    const id = self.ctx.symbolOf(e) orelse return null;
    return if (ExprCheck.isCData(self, self.ctx.symbols.items[id])) self.text(e) else null;
}

/// Whether `x` is the body of `n`: a function's, a closure's, or an
/// arm's.
pub fn isBodyOf(n: Sexp, x: Sexp) bool {
    const body = switch (n.kind() orelse return false) {
        .lambda => ir.Lambda.body(n),
        .fun => ir.get(n, .body),
        .sub => ir.get(n, .body),
        .arm => ir.get(n, .body),
        else => return false,
    };
    return CompatCheck.sameExpr(body, x);
}

/// `e`, a field, element, or slice, in statement `root` (a block's
/// statement where `in_block`, or a module-level declaration):
/// reported where its object is a view of a place (`checkViewBases`).
pub fn viewBase(self: *Checker, e: Sexp, root: Sexp, in_block: bool, module_level: bool) Error!void {
    const obj = ir.get(e, .object);
    const view = viewOf(self, obj) orelse return;
    if (self.methods.contains(CompatCheck.nodeId(e))) return;
    // The element of a Cell's List, assigned: the view marks the Cell,
    // whose elements are copies and cannot be viewed.
    if (e.isKind(.index) and view.isKind(.write) and CompatCheck.cellListElement(self.ctx, self.ctx.typeOf(obj) orelse sema.type_invalid) != null) return;
    if (CompatCheck.isCallee(root, e)) {
        // Self sigil the parser moved onto a call of a field
        // holding functions (`!p.f[0]()`) is the call's to report, and
        // so is a method the call did not find (`(!s).nope()`).
        if (isSelfSigil(self, obj)) return;
        if (!namesField(self, obj, e)) return;
    }
    var fix: Checker.ViewBaseFix = .{ .c = self, .root = root };
    if (CompatCheck.viewsSlice(view)) {
        const ty = self.ctx.typeOf(obj) orelse return;
        if (writtenWriteView(self, obj, ty) == null) return;
        if ((try fix.useOf(e, obj)).writes) return;
        _ = try writeViewRead(self, obj, ty, .{ .path = e });
        return;
    }
    try fix.collect(fix.root);
    const own = fix.edit(obj) orelse try fix.add(e, obj);
    const shown = try CompatCheck.oneLine(self.ctx.arena.allocator(), CallCheck.sourceText(self, e));
    const head = "`{s}`: put the sigil on the whole path, not its base";
    // No rewrite compiles where the path writes through a read view
    // or a shared handle, takes a part that is no optional, or binds
    // a temporary where no statement can go first; each says why.
    if (own.writes and view.isKind(.read)) return self.errAt(obj, head ++ "; and nothing is written through a read view", .{shown});
    if (own.shared and (own.writes or std.mem.findScalar(u8, own.open, '!') != null)) return self.errAt(obj, head ++ "; and nothing is written through a shared handle (`*T`), which other handles may see", .{shown});
    if (own.taken and !own.temp and !own.optional) return self.errAt(obj, head ++ "; and `<` takes out only an optional field or element, leaving `none`", .{shown});
    // The hint is the line the statement is on: a statement spread
    // over lines, or a module-level value, which no plain path makes
    // constant, gets none. A view its own check rejected gets none,
    // and so does a context no plain form fits.
    const src = self.ctx.source;
    const sp = self.ctx.span(obj);
    var ws: parser.Span = .{ .start = own.at, .end = own.at };
    while (ws.start > 0 and src[ws.start - 1] != '\n') ws.start -= 1;
    while (ws.start < own.at and (src[ws.start] == ' ' or src[ws.start] == '\t')) ws.start += 1;
    while (ws.end < src.len and src[ws.end] != '\n') ws.end += 1;
    var stmt = ownSpan(self, root);
    stmt.start = fix.start(root, stmt.start);
    const spread = stmt.start < ws.start or std.mem.trimEnd(u8, src[stmt.start..@max(stmt.start, stmt.end)], " \t\n").len > ws.end - stmt.start;
    if (own.none or own.to > ws.end or spread or module_level) return self.errAt(obj, head, .{shown});
    // An error inside the view, or in the path after it (a field it
    // does not have, an index out of bounds, a method it lacks), is
    // what the path still needs: it gets no rewrite.
    for (self.ctx.diagnostics.items) |d| {
        if (d.severity != .@"error" or d.lint or d.module != 0) continue;
        if ((d.pos > sp.start and d.pos < sp.end) or (d.pos >= own.end and d.pos < own.reach)) return self.errAt(obj, head, .{shown});
    }
    // A part of a temporary assigned, taken, or bound by a header: the
    // temporary is bound to a name first, in a statement put before
    // this one, where one can go.
    if (own.temp and (own.assigned or own.header or own.taken)) {
        if (!in_block or stmt.start != ws.start) return self.errAt(obj, head ++ "; and a part of a temporary is changed or bound only through a name: bind the temporary first, in a statement of its own", .{shown});
        const name = for ([_][]const u8{ "t", "tmp", "tmp1", "tmp2", "tmp3", "tmp4" }) |n| {
            if (!CompatCheck.hasCodeWord(src, n)) break n;
        } else "tmp5";
        fix.named = .{ .view = obj, .name = name };
        var out: std.ArrayList(u8) = .empty;
        try fix.write(&out, ws.start, ws.end);
        var made: std.ArrayList(u8) = .empty;
        const bs = self.ctx.span(own.place);
        try fix.write(&made, bs.start, bs.end);
        return self.errAt(obj, head ++ "; to change or bind a part of a temporary, bind it to a name first: `{s} = {s}`, then `{s}`", .{ shown, name, made.items, out.items });
    }
    var out: std.ArrayList(u8) = .empty;
    try fix.write(&out, ws.start, ws.end);
    try self.errAt(obj, head ++ ": `{s}`", .{ shown, out.items });
}

/// Whether member `e` of `obj` names a data field of `obj`'s type: a
/// call of it calls the function the field holds, and its object is a
/// path's base, not a self.
pub fn namesField(self: *Checker, obj: Sexp, e: Sexp) bool {
    if (!e.isKind(.member)) return true;
    const ty = self.ctx.typeOf(obj) orelse return false;
    if (self.isPoison(ty)) return false;
    return sema.lookupDataFieldConst(self.ctx, sema.unwrapAccess(self.ctx, ty), self.text(ir.Member.name(e))) != null;
}

/// The view the object of a path, `e`, is: `?x` or `!x`, also moved,
/// `<(!p)` (Core §4: a moved view is still that view), by what `e`
/// hands over (`sema.handsOver`), recorded the first time it is asked
/// (`view_of`). Null for anything else, a value that branches among
/// them.
pub fn viewOf(self: *Checker, e: Sexp) ?Sexp {
    if (e != .list) return null;
    const id = CompatCheck.nodeId(e);
    if (self.view_of.get(id)) |known| return known;
    const view = viewUnder(self, e);
    self.view_of.put(self.ctx.allocator, id, view) catch {};
    return view;
}

/// The place `view` views, under every sigil and every `<` of a view
/// on the way: `p` in `!(<(!p))`.
pub fn viewedThrough(self: *Checker, view: Sexp) Sexp {
    var e = CompatCheck.viewedPlace(view);
    while (e.isKind(.move)) {
        const inner = viewOf(self, e) orelse break;
        e = CompatCheck.viewedPlace(inner);
    }
    return e;
}

pub fn viewUnder(self: *const Checker, e: Sexp) ?Sexp {
    return switch (hands(self, e).kind) {
        .view => e,
        .made => if (e.isKind(.move)) viewUnder(self, ir.Move.operand(e)) else null,
        else => null,
    };
}

/// `e`'s source with each view that is a path's base taken off,
/// for a diagnostic that names the place (`!p.o as v`).
pub fn plainText(self: *Checker, e: Sexp) Error![]const u8 {
    var fix: Checker.ViewBaseFix = .{ .c = self, .root = e, .bare = true };
    try fix.collect(e);
    if (fix.edits.items.len == 0) return CallCheck.sourceText(self, e);
    var out: std.ArrayList(u8) = .empty;
    const sp = self.ctx.span(e);
    try fix.write(&out, fix.start(e, sp.start), sp.end);
    return out.items;
}

/// The part of statement `s` that is not another statement's: all of
/// a simple statement, and the header of a loop, an `if`, or a
/// `match`, up to its body.
pub fn ownSpan(self: *Checker, s: Sexp) parser.Span {
    var sp = self.ctx.span(s);
    const stmt = if (s.isKind(.labeled)) ir.Labeled.stmt(s) else s;
    const body: Sexp = switch (stmt.kind() orelse return sp) {
        .@"while" => ir.While.body(stmt),
        .@"for" => ir.For.body(stmt),
        .@"if" => ir.If.then(stmt),
        .match => if (ir.Match.arms(stmt).len > 0) ir.Match.arms(stmt)[0] else .nil,
        else => .nil,
    };
    if (body != .nil) sp.end = @min(sp.end, self.startOf(body));
    return sp;
}

/// Record that `e`, a view of type `ty`, is read through (`Facts.reads`),
/// the one place type checking records it: a read as a value is first
/// decided by `writeViewRead`.
pub fn readOf(self: *Checker, e: Sexp, ty: TypeId, how: Checker.ViewRead) Error!void {
    switch (how) {
        .slot, .value, .read_view_of_write, .read_view, .read_self, .path => if (try writeViewRead(self, e, ty, how)) return,
        .narrow, .reach => {},
    }
    try self.ctx.record(.reads, e, {});
}

/// The write view written at `e`, of type `ty`: `!x`, or `<!x`, which
/// moves the view `!x` makes. Its `!` says the view is held to write.
/// Null for anything else, a held write view included (`w`, `h.w`, a
/// `!T` parameter), which is read as a bare name is (Core sentence 1).
pub fn writtenWriteView(self: *Checker, e: Sexp, ty: TypeId) ?Sexp {
    if (self.ctx.types.get(ty) != .write_view) return null;
    return viewUnder(self, e);
}

/// Whether `e`, of type `ty`, read as a value `how` says, is a write
/// view written there (`writtenWriteView`): its `!` would be ignored,
/// so it is rejected (Core §4), and reported here. The one decider
/// for every read of a view as a value (`readOf`), `print`'s values,
/// and `?!x`; inference binds such a view as the slot then reads it
/// (`argType`).
pub fn writeViewRead(self: *Checker, e: Sexp, ty: TypeId, how: Checker.ViewRead) Error!bool {
    const view = writtenWriteView(self, e, ty) orelse {
        // A value that branches or loops is read at each leaf it may
        // be (`sema.yieldedLeaves`), a written view among them too.
        if (!sema.yieldsPart(e) and !FlowCheck.isValueLoop(self, e)) return false;
        var leaves: std.ArrayList(Sexp) = .empty;
        defer leaves.deinit(self.ctx.allocator);
        try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, e, &leaves);
        var any = false;
        for (leaves.items) |leaf| {
            if (CompatCheck.sameExpr(leaf, e)) continue;
            const leaf_ty = self.ctx.typeOf(leaf) orelse continue;
            if (try writeViewRead(self, leaf, leaf_ty, how)) any = true;
        }
        return any;
    };
    try self.ctx.recordType(e, self.t().invalid_id);
    // A `!` its operand's own check reported (one before a write
    // method's temporary self) is reported once.
    const sp = self.ctx.span(e);
    for (self.ctx.diagnostics.items) |d| if (d.severity == .@"error" and d.module == 0 and d.pos >= sp.start and d.pos < sp.end) return true;
    try ignoredWriteView(self, e, view, how);
    return true;
}

/// Whether a value of type `ty` goes where only a read view does: a
/// `?T`, a `[]T`, or a `?String` (also as an optional), which holds no
/// write view.
pub fn readViewSlot(self: *Checker, ty: TypeId) bool {
    const lifted = liftTarget(self, ty);
    if (sema.holdsWriteView(self.ctx, lifted)) return false;
    return switch (self.ctx.types.get(lifted)) {
        .read_view, .slice, .string_view => true,
        else => false,
    };
}

/// The diagnostic for `e`, a write view written where it is read as a
/// value (`writeViewRead`), with the forms that say what is meant: a
/// slot whose type holds the write view, or a copy written as one.
pub fn ignoredWriteView(self: *Checker, e: Sexp, made: Sexp, how: Checker.ViewRead) Error!void {
    const a = self.ctx.arena.allocator();
    const place_node = unviewed(made);
    const place = CallCheck.sourceText(self, place_node);
    const head = "`{s}` here is read, not held: {s}. ";
    const shown = try plainText(self, e);
    const value_ty = switch (how) {
        .slot, .value => |slot_ty| slot_ty,
        else => sema.unwrapViews(self.ctx, self.ctx.typeOf(place_node) orelse self.t().invalid_id),
    };
    const ty = try self.tyName(value_ty);
    switch (how) {
        .slot => {},
        .read_view_of_write => return self.errAt(e, head ++ "Write `?{s}`", .{ shown, "`?` passes it on as a read view", place }),
        .read_view => |view| {
            const slot = self.expect.slot;
            const in_slot = CompatCheck.sameExpr(e, slot.value) and slot.call != .nil and argOf(slot.call, e);
            const owner = if (!in_slot)
                try a.print("a `{s}`", .{try self.tyName(view)})
            else if (slot.field)
                try a.print("`{s}`", .{slot.owner})
            else
                try a.print("`{s}`", .{try StdFormCheck.calleeName(self, ir.Call.callee(slot.call))});
            const viewed = try a.print("?{s}", .{place});
            const fix = if (in_slot) try spliced(self, slot.call, &.{e}, &.{viewed}) else viewed;
            return self.errAt(e, "`{s}` here is read, not held: {s} only reads `{s}`; write `{s}`", .{ shown, owner, place, fix });
        },
        .path => |path| {
            // The slice viewed to read: `(?arr[..])[0]`.
            const ps = self.ctx.span(path);
            const ls = self.ctx.span(made);
            const fix = if (ls.start >= ps.start and ls.end <= ps.end) try std.mem.concat(a, u8, &.{ diag.textBetween(self.ctx.source, ps.start, ls.start), "?", place, diag.textBetween(self.ctx.source, ls.end, ps.end) }) else try a.print("?{s}", .{place});
            return self.errAt(e, head ++ "Write `{s}`", .{ shown, try a.print("`{s}` only reads the place it reaches", .{CallCheck.sourceText(self, path)}), fix });
        },
        .read_self => |method| {
            const call = self.expect.current_call orelse Sexp.nil;
            const fix = if (call != .nil) try unparenthesized(self, call, e, place) else try a.print("{s}(...)", .{try sema.memberText(a, place, method)});
            return self.errAt(e, "`{s}` here is read, not held: `{s}` only reads `{s}`; write `{s}`", .{ shown, method, place, fix });
        },
        else => return self.errAt(e, head ++ "Write `{s}`", .{ shown, try a.print("only its `{s}` is read here", .{ty}), place }),
    }
    const slot = self.expect.slot;
    const in_slot = CompatCheck.sameExpr(e, slot.value) and slot.call != .nil and argOf(slot.call, e);
    if (in_slot and slot.field) self.expect.ignored_in = slot.call;
    // What takes the value, and the value written without the `!`s
    // the slots of the call ignore.
    const what = if (!in_slot)
        try a.print("{s} `{s}` goes here", .{ CompatCheck.article(ty), ty })
    else
        try a.print("`{s}` {s} {s} `{s}`", .{
            if (slot.field) slot.owner else try StdFormCheck.calleeName(self, ir.Call.callee(slot.call)),
            if (slot.field) "stores" else "takes",
            CompatCheck.article(ty),
            ty,
        });
    const copy = if (in_slot) try withoutViews(self, slot.call, slot.views, e) else place;
    const copied = if (!in_slot) "to copy the value" else if (slot.field) "to store a copy" else "to pass a copy";
    // A write view of a value made here would not outlive its
    // statement, and a field never holds one (`sema.misplaced`): the
    // copy is what can be meant.
    if (hands(self, place_node).kind != .place or (in_slot and slot.field)) return self.errAt(e, head ++ "Write `{s}` {s}", .{ shown, what, copy, copied });
    const must = if (in_slot)
        try a.print("to make a write view of `{s}`, the parameter must be a `{s}`", .{ place, try self.tyName(try writeViewOf(self, if (slot.declared != sema.type_invalid) slot.declared else value_ty)) })
    else
        try a.print("to keep a write view of `{s}`, the type here must be `{s}`", .{ place, try self.tyName(try writeViewOf(self, value_ty)) });
    return self.errAt(e, head ++ "Write `{s}` {s}; {s}", .{ shown, what, copy, copied, must });
}

/// The source of `whole` with `part`, and the parentheses written
/// around it (`(!p)` in `(!p).x`), written as `with`.
pub fn unparenthesized(self: *Checker, whole: Sexp, part: Sexp, with: []const u8) Error![]const u8 {
    var ws = self.ctx.span(whole);
    if (whole.isKind(.call) and ir.Call.callee(whole).isKind(.member)) ws.start = @min(ws.start, self.ctx.span(ir.Member.object(ir.Call.callee(whole))).start);
    var ps = self.ctx.span(part);
    if (ps.start < ws.start or ps.end > ws.end) return with;
    // The parentheses stay where what is left needs them.
    const left = unviewed(part);
    const bare = left == .src or left.isKind(.member) or left.isKind(.index) or left.isKind(.call);
    if (bare and ps.start > ws.start and ps.end < ws.end and diag.textBetween(self.ctx.source, ps.start - 1, ps.start).len == 1 and self.ctx.source[ps.start - 1] == '(' and diag.textBetween(self.ctx.source, ps.end, ps.end + 1).len == 1 and self.ctx.source[ps.end] == ')') {
        ps.start -= 1;
        ps.end += 1;
    }
    return std.mem.concat(self.ctx.arena.allocator(), u8, &.{ diag.textBetween(self.ctx.source, ws.start, ps.start), with, diag.textBetween(self.ctx.source, ps.end, ws.end) });
}

/// A method's self with the sigils written before it taken off
/// (`?c`, `!c`, `<c`: `c`).
pub fn selfPlace(e: Sexp) Sexp {
    var node = e;
    while (node.isKind(.read) or node.isKind(.write) or node.isKind(.move)) node = ir.get(node, .operand);
    return node;
}

/// The place a write view views, every `!` and `<` written before it
/// taken off (`!!n`, `<!n`: `n`).
pub fn unviewed(e: Sexp) Sexp {
    var node = e;
    while (node.isKind(.write) or node.isKind(.move)) node = ir.get(node, .operand);
    return node;
}

/// Whether `value` is one of `call`'s arguments, by position or by name.
pub fn argOf(call: Sexp, value: Sexp) bool {
    if (!call.isKind(.call)) return false;
    for (ir.Call.args(call)) |arg| {
        const v = if (arg.isKind(.kwarg)) ir.Kwarg.value(arg) else arg;
        if (CompatCheck.sameExpr(v, value)) return true;
    }
    return false;
}

/// `call` as written with each of `views`, arguments whose slots
/// ignore their `!`, written as the place it views; `e` is one.
pub fn withoutViews(self: *Checker, call: Sexp, views: []const Sexp, e: Sexp) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    var parts: std.ArrayList(Sexp) = .empty;
    var withs: std.ArrayList([]const u8) = .empty;
    var has_e = false;
    for (views) |l| {
        if (CompatCheck.sameExpr(l, e)) has_e = true;
        try parts.append(a, l);
        try withs.append(a, CallCheck.sourceText(self, unviewed(l)));
    }
    if (!has_e) {
        try parts.append(a, e);
        try withs.append(a, CallCheck.sourceText(self, unviewed(e)));
    }
    return spliced(self, call, parts.items, withs.items);
}

/// The arguments of a call or construction written `!x` (or `<!x`)
/// whose slot type holds no write view: each would be read, its `!`
/// ignored, which a diagnostic's suggested copy writes without.
/// `types[i]` is the slot of `values[i]`.
pub fn plainSlotViews(self: *Checker, values: []const Sexp, types: []const TypeId) Error![]const Sexp {
    var out: std.ArrayList(Sexp) = .empty;
    for (values, types) |v, ty| {
        const written = v.isKind(.write) or (v.isKind(.move) and ir.Move.operand(v).isKind(.write));
        if (!written) continue;
        if (sema.holdsWriteView(self.ctx, ty)) continue;
        try out.append(self.ctx.arena.allocator(), v);
    }
    return out.items;
}

/// The type that holds a write view where `ty` holds a value: `!T`,
/// and `(!T)?` for a `T?`.
pub fn writeViewOf(self: *Checker, ty: TypeId) Error!TypeId {
    return switch (self.ctx.types.get(ty)) {
        .optional => |inner| self.ctx.intern(.{ .optional = try writeViewOf(self, inner) }),
        .fallible => |inner| self.ctx.intern(.{ .fallible = .{ .ok = try writeViewOf(self, inner.ok) } }),
        else => self.ctx.intern(.{ .write_view = ty }),
    };
}

/// The source of `whole` with each of `parts`, which it contains and
/// which do not overlap, written as the matching `withs`.
pub fn spliced(self: *Checker, whole: Sexp, parts: []const Sexp, withs: []const []const u8) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    var w = self.ctx.span(whole);
    // A self's sigil is written before the call's own span, and a
    // chain's before its first stage's.
    var first = whole;
    while (first.isKind(.call) and ir.Call.callee(first).isKind(.member)) {
        first = ir.Member.object(ir.Call.callee(first));
        w.start = @min(w.start, self.ctx.span(first).start);
    }
    const order = try a.alloc(usize, parts.len);
    for (order, 0..) |*o, i| o.* = i;
    try stable.sort(usize, a, order, Checker.SpanOrder{ .ctx = self.ctx, .parts = parts }, Checker.SpanOrder.less);
    var out: std.ArrayList(u8) = .empty;
    var at = w.start;
    for (order) |i| {
        const p = self.ctx.span(parts[i]);
        if (p.start < at or p.end > w.end) continue;
        try out.appendSlice(a, diag.textBetween(self.ctx.source, at, p.start));
        try out.appendSlice(a, withs[i]);
        at = p.end;
        // `@name` written as `(!@)`: the member takes its `.` back.
        const with = withs[i];
        if (with.len > 0 and with[with.len - 1] == ')' and at < self.ctx.source.len and rig.isIdentStart(self.ctx.source[at])) try out.append(a, '.');
    }
    try out.appendSlice(a, diag.textBetween(self.ctx.source, at, w.end));
    return out.items;
}

/// An operator in literal arithmetic `e` that only integers have
/// (bitwise, shift, wrapping), whose literals cannot take a float
/// type.
pub fn integerOnlyOp(e: Sexp) ?Sexp {
    const h = e.kind() orelse return null;
    return switch (h) {
        .neg => integerOnlyOp(ir.Neg.operand(e)),
        .@"if" => integerOnlyOp(ir.If.then(e)) orelse integerOnlyOp(ir.If.@"else"(e)),
        .@"+", .@"-", .@"*", .@"/", .@"%" => integerOnlyOp(ir.get(e, .left)) orelse integerOnlyOp(ir.get(e, .right)),
        .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>" => e,
        else => null,
    };
}

/// Integer-literal arithmetic that takes no type from its context is
/// an `Int`.
pub fn defaultIntLiteral(self: *Checker, e: Sexp) Error!void {
    try recordLiteralType(self, e, self.t().int_id);
    try BuiltinCheck.checkLiteralFits(self, e, self.t().int_id);
}

/// Integer-literal arithmetic given integer type `target` is
/// computed in it: each operation in `e` records the type, so that a
/// wrapping one wraps there and a shift is folded in its width
/// (`sema.cteval.foldInt`), and the emitter types it so. A constant shift
/// amount must be below that width.
pub fn recordLiteralType(self: *Checker, e: Sexp, target: TypeId) Error!void {
    const h = e.kind() orelse {
        // A float literal is written with its type.
        if (e == .src and sema.isFloatLiteralText(self.text(e))) switch (self.ctx.types.get(target)) {
            .float, .type_var => try self.ctx.recordType(e, target),
            else => {},
        };
        return;
    };
    switch (h) {
        .neg => try recordLiteralType(self, ir.Neg.operand(e), target),
        .@"if" => {
            try recordLiteralType(self, ir.If.then(e), target);
            try recordLiteralType(self, ir.If.@"else"(e), target);
        },
        .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"&", .@"|", .@"^" => {
            try recordLiteralType(self, ir.get(e, .left), target);
            try recordLiteralType(self, ir.get(e, .right), target);
        },
        .@"<<", .@"<<%", .@">>" => {
            try recordLiteralType(self, ir.get(e, .left), target);
            switch (self.ctx.types.get(target)) {
                .int => |info| {
                    const amount = ir.get(e, .right);
                    const bits = info.width();
                    if (ExprCheck.constInt(self, amount)) |v| if (v >= bits) {
                        try self.errAt(amount, arith.shift_range_text, .{ v, try self.tyName(target), bits - 1 });
                    };
                },
                // Each instance's width is its own (`requireHoldsParts`).
                .type_var => {},
                else => return,
            }
        },
        else => return,
    }
    try self.ctx.recordType(e, target);
}

/// A division of whole-number literals, `7 / 2`, divides integers:
/// a literal's context reaches through `+`, `-`, and `*`, but not
/// through `/` or `%`. Where the literals' value is a float, reached
/// that way, it is rejected, since it would silently be `3.0`.
pub fn checkWholeDivision(self: *Checker, e: Sexp) Error!void {
    const div = CompatCheck.wholeDivision(self.ctx.source, e) orelse return;
    const left = ir.get(div, .left);
    const right = ir.get(div, .right);
    const op = @tagName(div.kind().?);
    const a = self.ctx.arena.allocator();
    const fix = if (left == .src)
        try a.print("{s}.0 {s} {s}", .{ self.text(left), op, CallCheck.sourceText(self, right) })
    else
        try a.print("Float({s}) {s} {s}", .{ CallCheck.sourceText(self, left), op, CallCheck.sourceText(self, right) });
    // A remainder of whole numbers is the same whole number as a
    // float's: only its type differs.
    if (div.isKind(.@"%")) return self.errAt(div, "`{s}` is a whole-number remainder; write `{s}` for a Float", .{ CallCheck.sourceText(self, div), fix });
    const whole: []const u8 = if (ExprCheck.constInt(self, div)) |v| try a.print(" ({d})", .{v}) else "";
    const folded = sema.cteval.foldFloat(f64, self.ctx, div, false);
    if (folded == .value) {
        const f = folded.value;
        const shown = if (f == @trunc(f) and @abs(f) < 1e15) try a.print("{d}.0", .{f}) else try a.print("{d}", .{f});
        return self.errAt(div, "`{s}` divides whole numbers{s}; for {s} write `{s}`", .{ CallCheck.sourceText(self, div), whole, shown, fix });
    }
    try self.errAt(div, "`{s}` divides whole numbers{s}; for a float write `{s}`", .{ CallCheck.sourceText(self, div), whole, fix });
}

/// The number literals of an expression given float type `target`
/// are values of it, and so is each operation on them, which the
/// program computes in that type: a float literal must be in range,
/// an integer literal exact, and a constant operation must not
/// overflow. What was already found in `Float` arithmetic, where
/// literals default to it, is not reported again for `F32`.
pub fn checkFloatConstant(self: *Checker, e: Sexp, target: TypeId) Error!void {
    const bits = switch (self.ctx.types.get(target)) {
        .float => |f| f.bits,
        else => return,
    };
    switch (e) {
        .src => {
            const s = self.text(e);
            if (sema.isFloatLiteralText(s)) {
                // In range when it rounds to a finite F32, below the
                // half-way point to 2^128 (a tie goes to 2^128, infinity):
                // `3.4028235e38`, F32.max as printed, is above F32.max as a
                // Float. Emit writes the same value (`writeFloatValue`).
                const v = sema.cteval.floatLiteralAs(f64, s);
                if (bits == 32 and std.math.isFinite(v) and std.math.isInf(sema.cteval.floatLiteralAs(f32, s))) {
                    try self.errAt(e, "float literal `{s}` does not fit in `{s}`", .{ s, try self.tyName(target) });
                }
            } else if (sema.isIntLiteralText(s)) {
                const v = std.fmt.parseInt(Wide, s, 0) catch return;
                if (!CompatCheck.holdsInt(self.ctx, target, v) and (bits != 32 or CompatCheck.holdsInt(self.ctx, self.t().float_id, v))) {
                    try self.errAt(e, "integer value `{d}` does not fit exactly in `{s}`", .{ v, try self.tyName(target) });
                }
            }
        },
        .list => switch (e.kind() orelse return) {
            .neg => try checkFloatConstant(self, ir.Neg.operand(e), target),
            .@"if" => {
                try checkFloatConstant(self, ir.If.then(e), target);
                try checkFloatConstant(self, ir.If.@"else"(e), target);
            },
            .@"+", .@"-", .@"*", .@"/", .@"%" => {
                try checkFloatConstant(self, ir.get(e, .left), target);
                try checkFloatConstant(self, ir.get(e, .right), target);
                const overflows = if (bits == 32)
                    sema.cteval.floatOverflows(f32, self.ctx, e) and !sema.cteval.floatOverflows(f64, self.ctx, e)
                else
                    sema.cteval.floatOverflows(f64, self.ctx, e);
                if (overflows) try self.errAt(e, "this constant expression overflows `{s}`", .{try self.tyName(target)});
            },
            else => {},
        },
        else => {},
    }
}
