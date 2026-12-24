//! Typecheck's built-ins and named members: error names and sets,
//! constant and qualified patterns, enum literals and variants with
//! fields, list construction, and `$`-calls.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const diag = @import("../diag.zig");
const sema = @import("../sema.zig");
const fixits = @import("../fixits.zig");
const Wide = sema.Wide;
const Sexp = parser.Sexp;
const ir = parser.ir;
const SymbolId = sema.SymbolId;
const TypeId = sema.TypeId;
const Requirement = sema.Requirement;
const Error = std.mem.Allocator.Error;
const srcPos = sema.srcPos;
const tc = @import("../typecheck.zig");
const Checker = tc.Checker;
const CompatCheck = @import("compat.zig");
const CallCheck = @import("calls.zig");
const ExprCheck = @import("expr.zig");
const PatternCheck = @import("patterns.zig");
const StdFormCheck = @import("stdforms.zig");
const StmtCheck = @import("stmt.zig");
const ViewCheck = @import("views.zig");

/// A constant integer expression must fit the numeric type it gets:
/// in range for an integer type, exactly for a float type.
pub fn checkLiteralFits(self: *Checker, e: Sexp, target: TypeId) Error!void {
    const tt = self.ctx.types.get(target);
    if (tt != .int and tt != .float and tt != .slot) return;
    // A literal is a slot only where its count is known: in a generic
    // body, `Slot[n].of(i)` makes one, tested.
    if (tt == .slot and sema.slotCount(self.ctx, tt.slot) == null) {
        return self.errAt(e, "a literal is a `{s}` only where `n` is known; make one with `{s}.of(i)`", .{ try self.tyName(target), try self.tyName(target) });
    }
    switch (sema.cteval.constInt(self.ctx, e)) {
        .value => |v| if (!CompatCheck.holdsInt(self.ctx, target, v)) switch (tt) {
            .slot => |n| try self.errAt(e, "integer value `{d}` does not fit in `{s}` (0..{d}): a slot names one of {d} slots", .{ v, try self.tyName(target), sema.slotCount(self.ctx, n).? - 1, sema.slotCount(self.ctx, n).? }),
            .int => |info| try self.errAt(e, "integer value `{d}` does not fit in `{s}` ({d}..{d})", .{ v, try self.tyName(target), sema.intRange(info).min, sema.intRange(info).max }),
            else => try self.errAt(e, "integer value `{d}` does not fit exactly in `{s}`", .{ v, try self.tyName(target) }),
        },
        .overflow => if (e == .src) {
            try self.errAt(e, "integer literal `{s}` is too large", .{self.text(e)});
        } else try self.errAt(e, "this constant expression overflows; its value does not fit in `{s}`", .{try self.tyName(target)}),
        // Not constant as a whole (a branch is chosen when the program
        // runs): its constant parts are values of the type too.
        .not_constant => if (e.kind()) |h| switch (h) {
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"&", .@"|", .@"^" => {
                try checkLiteralFits(self, ir.get(e, .left), target);
                try checkLiteralFits(self, ir.get(e, .right), target);
            },
            .@"<<", .@"<<%", .@">>" => try checkLiteralFits(self, ir.get(e, .left), target),
            .neg => {
                if (tt == .int and !tt.int.signed) return self.errAt(ir.Neg.operand(e), "cannot negate a value of unsigned type `{s}`", .{try self.tyName(target)});
                try checkLiteralFits(self, ir.Neg.operand(e), target);
            },
            .@"if" => {
                try checkLiteralFits(self, ir.If.then(e), target);
                try checkLiteralFits(self, ir.If.@"else"(e), target);
            },
            else => {},
        },
    }
}

/// `.name` where a `T!` is expected names no variant of `T` but a
/// member of an error set: say how to fail with it.
pub fn bareErrorName(self: *Checker, name_node: Sexp, target: TypeId, sets: []const TypeId) Error!void {
    const name = self.text(name_node);
    const a = self.ctx.arena.allocator();
    const what = if (target == self.t().void_id)
        "a `sub` returns no value"
    else if (sema.enumVariantCount(self.ctx, target) != null)
        try a.print("`.{s}` is not a variant of `{s}`", .{ name, try self.tyName(target) })
    else
        try a.print("`.{s}` is not a value of `{s}`", .{ name, try self.tyName(target) });
    try self.errAt(name_node, "{s}; to fail, name the error set: {s}", .{ what, try errorChoices(self, sets, name, true) });
}

pub fn setSpelling(self: *Checker, set: TypeId) Error!Checker.SetSpelling {
    const a = self.ctx.arena.allocator();
    const decl = sema.nominalDecl(self.ctx, set) orelse return .{ .text = try self.tyName(set) };
    const sname = decl.symbol().name;
    const module = decl.module_id orelse return .{ .text = sname };
    for (self.ctx.imports) |imp| if (imp.module_id == module) return .{ .text = try a.print("{s}.{s}", .{ imp.local_name, sname }) };
    return .{ .text = try a.print("{s}.{s}", .{ decl.ctx.name, sname }), .import = decl.ctx.name };
}

/// `A.x`, `B.x`, or `C.x`: each of `sets` (with its member `name`,
/// when `members`), saying which modules must be imported to write it.
pub fn errorChoices(self: *Checker, sets: []const TypeId, name: []const u8, members: bool) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    const conj = if (members) "or" else "and";
    for (sets, 0..) |set, i| {
        if (i + 1 < sets.len) {
            if (i > 0) try out.appendSlice(a, ", ");
        } else if (i > 0) try out.print(a, "{s} {s} ", .{ if (sets.len > 2) "," else "", conj });
        const sp = try setSpelling(self, set);
        if (members) {
            // A member with fields is built naming them, those with no
            // default (`reportBareMember`), as the written form says.
            try out.print(a, "`{s}.{s}", .{ sp.text, name });
            if (try sema.lookupVariant(self.ctx, set, name)) |v| if (v.payload.len > 0) {
                try out.appendSlice(a, "(");
                var n: usize = 0;
                for (v.payload) |f| {
                    if (f.is_method or f.is_variant or f.default != null) continue;
                    try out.print(a, "{s}{s}: ...", .{ if (n > 0) ", " else "", f.name });
                    n += 1;
                }
                try out.appendSlice(a, ")");
            };
            try out.appendSlice(a, "`");
        } else try out.print(a, "`{s}`", .{sp.text});
        if (members) if (sp.import) |m| try out.print(a, " (import `{s}` to name it)", .{m});
    }
    return out.items;
}

/// `.name` where any error is expected: the member of the one error
/// set it may mean (`sema.errorSetsWith`). Its type is that set's, or
/// poison when no set or several have it.
pub fn resolveErrorName(self: *Checker, name_node: Sexp) Error!TypeId {
    const name = self.text(name_node);
    const sets = try sema.errorSetsWith(self.ctx, name);
    if (sets.len == 1) return sets[0];
    if (sets.len == 0) {
        // A member std renamed exactly (`.exists`, now `.already_exists`)
        // is read as its new name, in the one set that has it.
        if (try renamedErrorMember(self, name)) |found| {
            try self.ctx.errAtFixed(name_node, found.row, "no error set has a member `{s}`{s}", .{ name, found.row.says });
            return found.set;
        }
        try self.errAt(name_node, "no error set has a member `{s}`", .{name});
    } else {
        try self.errAt(name_node, "error sets {s} {s} have a member `{s}`; name the set: {s}", .{ try errorChoices(self, sets, name, false), if (sets.len == 2) "both" else "all", name, try errorChoices(self, sets, name, true) });
    }
    return self.t().invalid_id;
}

/// The set a member std renamed exactly is now in, under its new name,
/// with the row that renames it: `.exists`, where any error goes, is
/// `file.Error.already_exists` once a program reaches std.file. Null
/// when no set the program reaches has the member's new name.
pub fn renamedErrorMember(self: *Checker, name: []const u8) Error!?struct { row: *const fixits.Row, set: TypeId } {
    for (&fixits.rows) |*r| {
        if (r.site != .member or r.kind != .exact or r.shape != .rename or r.owner.len == 0 or !std.mem.eql(u8, r.old, name)) continue;
        for (try sema.errorSetsWith(self.ctx, r.new)) |set| {
            const decl = sema.nominalDecl(self.ctx, set) orelse continue;
            if (decl.ctx.is_std and std.mem.eql(u8, decl.ctx.name, r.module) and std.mem.eql(u8, decl.symbol().name, r.owner)) return .{ .row = r, .set = set };
        }
    }
    return null;
}

/// How many values a `match` on `ty` must cover, when they are named:
/// an enum's variants, a set's members, or every member of every set
/// a union joins.
pub fn variantTotal(self: *Checker, ty: TypeId) Error!?usize {
    if (!sema.isErrorUnion(self.ctx, ty)) return sema.enumVariantCount(self.ctx, ty);
    var leaves: std.ArrayList(sema.SetKey) = .empty;
    try sema.errorSetLeaves(self.ctx, ty, &leaves, self.ctx.arena.allocator());
    var n: usize = 0;
    for (leaves.items) |leaf| for (sema.setMembers(leaf)) |f| {
        if (f.is_variant) n += 1;
    };
    return n;
}

/// The set of union `union_ty` whose member `.name` is: the one set it
/// joins that has the member, or `invalid` once none or several do.
pub fn unionMemberSet(self: *Checker, union_ty: TypeId, name: Sexp) Error!TypeId {
    var leaves: std.ArrayList(sema.SetKey) = .empty;
    try sema.errorSetLeaves(self.ctx, union_ty, &leaves, self.ctx.arena.allocator());
    const wanted = self.text(name);
    var found: ?sema.SetKey = null;
    for (leaves.items) |leaf| for (sema.setMembers(leaf)) |f| {
        if (!f.is_variant or !std.mem.eql(u8, f.name, wanted)) continue;
        if (found) |first| {
            const a_ty = try first.typeIn(self.ctx);
            const b_ty = try leaf.typeIn(self.ctx);
            try self.errAt(name, "`.{s}` is a member of both `{s}` and `{s}`, which `{s}` joins: name its set, `{s}.{s}`", .{ wanted, try self.tyName(a_ty), try self.tyName(b_ty), try self.tyName(union_ty), try self.tyName(a_ty), wanted });
            return self.t().invalid_id;
        }
        found = leaf;
    };
    const leaf = found orelse {
        try self.errAt(name, "no set `{s}` joins has a member `.{s}`", .{ try self.tyName(union_ty), wanted });
        return self.t().invalid_id;
    };
    return leaf.typeIn(self.ctx);
}

/// `g: E =>`: an error of set `E`, a set or a union, bound as `g`,
/// where the subject may be of several sets: `error`, or a union that
/// holds `E`. It covers every member of `E`.
pub fn checkSetPattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage) Error!void {
    const name = ir.SetPattern.name(pattern);
    const sym = self.ctx.symbolOf(name);
    var r = self.resolver();
    const set = try r.resolveType(ir.SetPattern.set(pattern));
    const subject = sema.unwrapViews(self.ctx, scrutinee);
    const bound = blk: {
        if (self.isPoison(set) or self.isPoison(subject)) break :blk self.t().invalid_id;
        if (!sema.isErrorSet(self.ctx, set)) {
            try self.errAt(ir.SetPattern.set(pattern), "`{s}` is not an error set: `{s}: E =>` names a set declared with `error`", .{ try self.tyName(set), self.text(name) });
            break :blk self.t().invalid_id;
        }
        if (subject != self.t().any_error_id and !sema.isErrorUnion(self.ctx, subject)) {
            try self.errAt(pattern, "`{s}: {s} =>` narrows an error that may be of several sets, and the subject is `{s}`", .{ self.text(name), try self.tyName(set), try self.tyName(scrutinee) });
            break :blk self.t().invalid_id;
        }
        if (!sema.errorSubset(self.ctx, set, subject)) {
            try self.errAt(ir.SetPattern.set(pattern), "`{s}` is not in `{s}`, the union the subject may be", .{ try self.tyName(set), try self.tyName(subject) });
            break :blk self.t().invalid_id;
        }
        break :blk set;
    };
    if (sym) |id| (try self.ctx.symbolMut(id)).ty = bound;
    try self.ctx.recordType(name, bound);
    try self.ctx.recordType(pattern, bound);
    if (self.isPoison(bound)) {
        cov.rejected = true;
        return;
    }
    var leaves: std.ArrayList(sema.SetKey) = .empty;
    try sema.errorSetLeaves(self.ctx, set, &leaves, self.ctx.arena.allocator());
    // The members no arm before covers: the arm's own, which its prong
    // lists, so no member is listed twice.
    var fresh: std.ArrayList(sema.SetMember) = .empty;
    for (leaves.items) |leaf| {
        const leaf_ty = try leaf.typeIn(self.ctx);
        for (sema.setMembers(leaf)) |f| {
            if (!f.is_variant) continue;
            const key = try errorArmKey(self, subject, leaf_ty, f.name);
            if (cov.variantAt(key) != null) continue;
            try cov.variants.put(self.ctx.allocator, key, self.startOf(pattern));
            try fresh.append(self.ctx.arena.allocator(), .{ .set = leaf_ty, .name = f.name });
        }
    }
    // An open set is covered whole by its set pattern alone.
    cov.open_whole += try sema.openSetCount(self.ctx, set, self.ctx.arena.allocator());
    if (fresh.items.len == 0) try self.errAt(pattern, "this arm never runs: the arms before it cover every member of `{s}`", .{try self.tyName(set)});
    try self.ctx.record(.set_pattern_members, pattern, fresh.items);
}

/// What a pattern for member `name` of error set `set` covers: the
/// member alone where the subject is of that set, the set and the
/// member where it may be any error.
pub fn errorArmKey(self: *Checker, subject: TypeId, set: TypeId, name: []const u8) Error![]const u8 {
    if (subject != self.t().any_error_id and !sema.isErrorUnion(self.ctx, subject)) return name;
    return self.ctx.arena.allocator().print("{s}.{s}", .{ try self.tyName(set), name });
}

/// `E.name` or `m.E.name` as a pattern: a member of error set `E`,
/// where the subject is of that set or is any error.
pub fn checkQualifiedPattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage) Error!void {
    const saved = self.expect.member_pattern;
    self.expect.member_pattern = pattern;
    const ty = try PatternCheck.synthExpr(self, pattern);
    self.expect.member_pattern = saved;
    const subject = sema.unwrapViews(self.ctx, scrutinee);
    const obj = ir.Member.object(pattern);
    const shown = try ViewCheck.plainText(self, pattern);
    const name = self.text(ir.Member.name(pattern));
    if (self.isPoison(ty) or self.isPoison(subject)) {
        cov.rejected = true;
        return;
    }
    if (!self.ctx.isErrorMember(pattern)) if (sema.patternConst(self.ctx, pattern)) |c| return checkConstPattern(self, pattern, ty, scrutinee, cov, c);
    if (!self.ctx.isErrorMember(pattern)) {
        const module = if (obj == .src) if (self.ctx.symbolOf(obj)) |id| self.ctx.symbols.items[id].kind == .module else false else false;
        const value = module or self.ctx.typeOf(obj) != null;
        // `Color.red` meant `.red`, which the arm covers; what any
        // other rejected pattern meant is unknown.
        if (!value and ty == subject and (try sema.lookupVariant(self.ctx, ty, name)) != null) {
            try PatternCheck.recordCovered(self, name, null, self.startOf(pattern), cov);
            return self.errAt(pattern, "a pattern names a variant without its enum: `.{s}`; only an error's pattern names its set", .{name});
        }
        cov.rejected = true;
        if (module) return self.errAt(pattern, "`{s}` is a constant, which a pattern cannot name; compare with it in a guard: `x if x == {s} =>`", .{ shown, shown });
        if (value) return self.errAt(pattern, "`{s}` is a value, which a pattern cannot name; compare with it in a guard: `x if x == {s} =>`", .{ shown, shown });
        return self.errAt(pattern, "`{s}` is not a pattern; a qualified pattern names a member of an error set: `E.name`", .{shown});
    }
    if (sema.isErrorUnion(self.ctx, subject)) {
        if (!sema.errorSubset(self.ctx, ty, subject)) {
            cov.rejected = true;
            return self.errAt(pattern, "`{s}` is not in `{s}`, the union the subject may be", .{ shown, try self.tyName(subject) });
        }
    } else if (subject != self.t().any_error_id and subject != ty) {
        cov.rejected = true;
        return self.errAt(pattern, "type mismatch: expected `{s}`, got `{s}`", .{ try self.tyName(subject), try self.tyName(ty) });
    }
    try PatternCheck.recordCovered(self, try errorArmKey(self, subject, ty, name), null, self.startOf(pattern), cov);
}

/// A module constant's name as a pattern (`ESC`, `lib.ESC`), of type
/// `ty`: an integer, a Bool, or a variant named alone, whose value Rig
/// knows, of the subject's type. It compares with that value and
/// covers it as the literal would. A constant of an error set is
/// compared in a guard.
pub fn checkConstPattern(self: *Checker, pattern: Sexp, ty: TypeId, scrutinee: TypeId, cov: *Checker.MatchCoverage, c: sema.PatternConst) Error!void {
    const subject = sema.unwrapViews(self.ctx, scrutinee);
    if (self.isPoison(ty) or self.isPoison(subject)) {
        cov.rejected = true;
        return;
    }
    const shown = try ViewCheck.plainText(self, pattern);
    const pos = self.startOf(pattern);
    const value = try constPatternValue(self, pattern, ty, subject, shown, c) orelse {
        cov.rejected = true;
        return;
    };
    switch (value) {
        .int => |v| try PatternCheck.coverInts(self, cov, v, v, pos),
        .boolean => |b| {
            const i: usize = @intFromBool(b);
            if (cov.hasBool(i)) try self.errAt(pattern, "this pattern overlaps an earlier arm", .{});
            cov.bools[i] = true;
        },
        .variant => |name| try PatternCheck.recordCovered(self, name, null, pos, cov),
    }
}

/// The value of constant pattern `pattern`, or null once its
/// rejection is reported.
pub fn constPatternValue(self: *Checker, pattern: Sexp, ty: TypeId, subject: TypeId, shown: []const u8, c: sema.PatternConst) Error!?sema.ConstScalar {
    if (sema.isErrorSet(self.ctx, ty)) {
        try self.errAt(pattern, "`{s}` is a constant, which a pattern cannot name; compare with it in a guard: `x if x == {s} =>`", .{ shown, shown });
        return null;
    }
    const scalar = ty == self.t().bool_id or self.ctx.types.get(ty) == .int or sema.enumVariantCount(self.ctx, ty) != null;
    if (!scalar) {
        try self.errAt(pattern, "`{s}` is a constant of type `{s}`; a pattern may name a constant that is an integer, a `Bool`, or an enum value", .{ shown, try self.tyName(ty) });
        return null;
    }
    // An integer literal subject is an `Int` (`defaultIntLiteral`).
    const want = if (subject == self.t().int_literal_id) self.t().int_id else subject;
    if (ty != want) {
        try self.errAt(pattern, "type mismatch: expected `{s}`, got `{s}`", .{ try self.tyName(want), try self.tyName(ty) });
        return null;
    }
    if (try self.perTarget(pattern, "a constant a pattern names")) return null;
    if (sema.constScalar(c)) |v| return v;
    try self.errAt(pattern, "the value of `{s}` is not known when Rig checks the program, so a pattern cannot name it; compare with it in a guard: `x if x == {s} =>`", .{ shown, shown });
    return null;
}

/// `member(value)`, built of `sym`'s member with `fields`: a member of
/// an `open` error set built by position is rejected, reported here
/// with its exact fix, the field named, and checked on as that: an open
/// set's member may gain fields, each with a default, so it is built by
/// name, as it is bound (`pattern.open_by_name`).
pub fn openByPosition(self: *Checker, sym: sema.Symbol, shown: []const u8, fields: []const sema.Field, args: []const Sexp) Error!void {
    if (!sym.flags.open_set or !sym.flags.error_set or args.len != 1 or args[0].isKind(.kwarg)) return;
    const f = CallCheck.soleField(fields) orelse return;
    const row = comptime fixits.byId("error.open_by_name");
    const at = self.startOf(args[0]);
    const edit: diag.Edit = .{ .start = at, .end = at, .text = try self.ctx.arena.allocator().print("{s}: ", .{f.name}) };
    const n = self.ctx.diagnostics.items.len;
    try self.ctx.errAtEdits(args[0], row, &.{edit}, "`{s}` is a member of an open error set, which may gain fields: build it naming its field, `{s}({s}: ...)`", .{ shown, shown, f.name });
    if (self.ctx.diagnostics.items.len > n) if (self.ctx.diagnostics.items[n].fix) |fix| {
        @constCast(fix).resolved = true;
    };
}

/// A bare member of an error set whose member has `fields`, at `pos`:
/// rejected, with a suggestion that names the fields it needs (those
/// with no default), `file.Error.not_found(path: ...)`.
pub fn reportBareMember(self: *Checker, shown: []const u8, fields: []const sema.Field, pos: u32) Error!void {
    const a = self.ctx.arena.allocator();
    var need: std.ArrayList(u8) = .empty;
    for (fields) |f| {
        if (f.is_method or f.is_variant or f.default != null) continue;
        try need.print(a, "{s}{s}: ...", .{ if (need.items.len > 0) ", " else "", f.name });
    }
    const row = comptime fixits.byId("error.fields");
    try self.ctx.errFix(pos, row, "`{s}` carries fields: build it naming them, `{s}({s})`{s}", .{ shown, shown, need.items, row.says });
}

pub fn checkEnumLit(self: *Checker, name_node: Sexp, expected: TypeId) Error!void {
    const name = self.text(name_node);
    const pos = srcPos(name_node, 0);
    if (self.isPoison(expected)) return;
    if (try sema.lookupVariant(self.ctx, expected, name)) |v| {
        if (v.payload.len > 0) {
            if (sema.nominalDecl(self.ctx, expected)) |d| if (d.symbol().flags.error_set) return reportBareMember(self, try self.ctx.arena.allocator().print(".{s}", .{name}), v.payload, pos);
            try self.err(pos, "variant `{s}` carries a payload; construct it with `.{s}(...)`", .{ name, name });
        }
        return;
    }
    try PatternCheck.reportMissingVariant(self, expected, name, pos);
}

/// `.variant(payload...)` against an expected enum.
/// `(call (enum_lit name) args...)`.
pub fn checkPayloadVariant(self: *Checker, call: Sexp, expected: TypeId) Error!void {
    const name_node = ir.EnumLit.name(ir.Call.callee(call));
    const name = self.text(name_node);
    const pos = name_node.src.pos;
    const args = ir.Call.args(call);
    const resolved = (try sema.lookupVariant(self.ctx, expected, name)) orelse {
        try PatternCheck.reportMissingVariant(self, expected, name, pos);
        try CallCheck.synthArgs(self, args);
        return;
    };
    if (sema.nominalDecl(self.ctx, expected)) |d| if (d.symbol().flags.open_set) try openByPosition(self, d.symbol(), try self.ctx.arena.allocator().print(".{s}", .{name}), resolved.payload, args);
    const owner = resolved.owner_name;
    if (resolved.payload.len == 0) {
        if (args.len > 0) try self.err(pos, "variant `{s}` of enum `{s}` takes no payload", .{ name, owner });
        try CallCheck.synthArgs(self, args);
        return;
    }
    const decl_pos = if (resolved.nominal_sym == sema.symbol_invalid and resolved.module == null) sema.builtin_decl_pos else resolved.field.decl_pos;
    const module_id = resolved.module orelse 0;
    try CallCheck.checkFieldArgs(self, args, resolved.payload, .{ .owner = name, .decl_pos = decl_pos, .module_id = module_id, .pos = pos, .kind = .variant, .call = call });
}

/// `List()` / `List(capacity: n)` / `List(a)`, making `list_ty`.
pub fn checkListConstruction(self: *Checker, call: Sexp, list_ty: TypeId) Error!void {
    var seen: ?u32 = null;
    const args = ir.Call.args(call);
    if (args.len == 1 and !args[0].isKind(.kwarg)) {
        _ = try listFromElems(self, args[0], sema.listElem(self.ctx, list_ty));
        return;
    }
    for (args) |a| {
        if (!a.isKind(.kwarg)) {
            try self.errAt(a, "`List` constructor takes one positional argument, an array or slice to copy, `List([1, 2, 3])`; or none, `List()`, or `List(capacity: N)`", .{});
            _ = try PatternCheck.synthExpr(self, a);
            continue;
        }
        const name = self.text(ir.Kwarg.name(a));
        const pos = ir.Kwarg.name(a).src.pos;
        if (!std.mem.eql(u8, name, "capacity")) {
            try self.err(pos, "`List` constructor accepts only `capacity` as a kwarg; got `{s}`", .{name});
            _ = try PatternCheck.synthExpr(self, ir.Kwarg.value(a));
            continue;
        }
        if (seen) |first| {
            try self.err(pos, "duplicate `capacity` kwarg in `List` constructor", .{});
            try self.note(first, "first `capacity` here", .{});
        }
        seen = pos;
        try ViewCheck.checkExpr(self, ir.Kwarg.value(a), self.t().int_id);
    }
}

/// `List(a)`: a new List holding a copy of each element of `a`, an
/// array or a slice, as `String(s)` copies text; the call shows the
/// allocation. Its element type is `a`'s, or `want` where the List's
/// type is given. The elements copy and carry no loan, so the List
/// owns all it holds.
pub fn listFromElems(self: *Checker, arg: Sexp, want: ?TypeId) Error!TypeId {
    // An array literal takes the element type the List is given; a
    // temporary array is viewed as the slice it is copied from.
    const ty = if (want != null and arg.isKind(.array)) blk: {
        const saved = self.expect.viewed_temp;
        defer self.expect.viewed_temp = saved;
        self.expect.viewed_temp = arg;
        try ViewCheck.checkExpr(self, arg, try self.ctx.intern(.{ .slice = .{ .elem = want.? } }));
        break :blk self.ctx.typeOf(arg) orelse return self.t().invalid_id;
    } else try PatternCheck.synthExpr(self, arg);
    if (self.isPoison(ty)) return self.t().invalid_id;
    const elem: TypeId = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, ty))) {
        .array => |a| a.elem,
        .slice => |sl| sl.elem,
        else => {
            try self.errAt(arg, "`List(...)` copies the elements of an array or a slice, `List([1, 2, 3])`; got `{s}`", .{try self.tyName(ty)});
            return self.t().invalid_id;
        },
    };
    if (want) |w| if (elem != w and !self.isPoison(elem)) {
        try self.errAt(arg, "type mismatch: expected `[]{s}`, got `{s}`", .{ try self.tyName(w), try self.tyName(ty) });
        return self.t().invalid_id;
    };
    // A view of an array is read as the array it views (`List(?a)`):
    // a write view written here is reported, as it only reads.
    switch (self.ctx.types.get(ty)) {
        .read_view, .write_view => if (self.ctx.types.get(sema.unwrapViews(self.ctx, ty)) == .array) try ViewCheck.readOf(self, arg, ty, .{ .value = sema.unwrapViews(self.ctx, ty) }),
        else => {},
    }
    if (!sema.holdsNoLoanButText(self.ctx, elem) or sema.mayHoldView(self.ctx, elem)) {
        // The form that works: an empty List, then a push of each
        // element, made in the call where the literal makes them.
        const name = try self.tyName(elem);
        const why = if (sema.mayHoldView(self.ctx, elem)) "holds a view" else ViewCheck.movesBecause(self, elem);
        if (arg.isKind(.array) and sema.isObject(self.ctx, elem)) {
            try self.errAt(arg, "`List(...)` copies plain data, and `{s}` {s}: make the List with `List[{s}]()`, then push each element, `!xs.push({s}(...))`", .{ name, why, name, name });
        } else if (sema.readViewField(self.ctx, elem) or self.ctx.types.get(elem) == .write_view) {
            // A List of views takes each as it is; `+x` would own.
            try self.errAt(arg, "`List(...)` copies plain data, and `{s}` {s}: make the List with `List[{s}]()`, then push each element, `!xs.push(x)`", .{ name, why, name });
        } else {
            try self.errAt(arg, "`List(...)` copies plain data, and `{s}` {s}: make the List with `List[{s}]()`, then push a copy of each element, `!xs.push(+x)`", .{ name, why, name });
        }
        return self.t().invalid_id;
    }
    return want orelse try self.ctx.intern(.{ .parameterized_nominal = .{ .sym = self.ctx.builtins.list, .args = try self.ctx.dupeIds(&.{elem}) } });
}

/// Best-effort common type of two branches; reports on mismatch.
pub fn unify(self: *Checker, a: TypeId, b: TypeId, pos: u32) Error!?TypeId {
    if (a == b) return a;
    if (self.isPoison(a) or a == self.t().noreturn_id) return b;
    if (self.isPoison(b) or b == self.t().noreturn_id) return a;
    if (a == self.t().none_id and self.ctx.types.get(b) == .optional) return b;
    if (b == self.t().none_id and self.ctx.types.get(a) == .optional) return a;
    // Integer and float literals meet as a float literal.
    if ((a == self.t().int_literal_id and b == self.t().float_literal_id) or (b == self.t().int_literal_id and a == self.t().float_literal_id)) return self.t().float_literal_id;
    if (CompatCheck.compatible(self.ctx, a, b)) return b;
    if (CompatCheck.compatible(self.ctx, b, a)) return a;
    // A viewed Copy value meets a value as the value.
    const va = CompatCheck.readValue(self.ctx, a);
    const vb = CompatCheck.readValue(self.ctx, b);
    if (va != a or vb != b) return unify(self, va, vb, pos);
    // Where no check can view the leaves (a quiet one learns a type
    // and keeps nothing), or a join's first check learns that it must
    // (`Projection.checkJoin`), a view and an owner of its value meet as
    // the view.
    if (self.ctx.quiet != 0 or self.join_meets.open) if (try viewMeet(self, a, b)) |m| {
        if (self.ctx.quiet != 0) self.view_meets +%= 1 else self.join_meets.seen = true;
        return m;
    };
    // A literal takes a `String` type where its place has it, which a
    // branch beside a `String` does not give.
    const owned = (a == self.t().string_id and b == self.t().static_id) or (b == self.t().string_id and a == self.t().static_id);
    const hint = if (owned) "; give the place its type, `x: String = ...`, which makes a literal there a `String`, or copy the `Static`, `String(...)`" else try handleHint(self, a, b, pos);
    try self.err(pos, "incompatible types `{s}` and `{s}`{s}", .{ try self.tyName(a), try self.tyName(b), hint });
    return null;
}

/// M4: where a leaf of a join at `pos` views a handle of what another
/// views (`?P` and `?*P`), the fix: with a path after the join, view the
/// field on each branch (`; `?h` views the handle, not the `P` it holds:
/// view the field on each branch, `?(a.name if c else h.name)``); with
/// none, bind a view of the value first (`v: ?P = ?h`). "" for any
/// other two.
fn handleHint(self: *Checker, a: TypeId, b: TypeId, pos: u32) Error![]const u8 {
    const va = viewedOf(self, a);
    const vb = viewedOf(self, b);
    if (va == a or vb == b) return "";
    // What the handle holds.
    const held = if (handleOf(self, va, vb)) vb else if (handleOf(self, vb, va)) va else return "";
    const root = (self.stmt_root orelse return "").*;
    var chain: std.ArrayList(Sexp) = .empty;
    defer chain.deinit(self.ctx.allocator);
    if (!try joinAt(self, root, pos, &chain)) return "";
    // The join, then the fields and elements read of it.
    const j = chain.items.len - 2;
    const join = chain.items[j];
    var top = j;
    while (top > 0) {
        const up = chain.items[top - 1];
        if (!(up.isKind(.member) or up.isKind(.index)) or !std.meta.eql(ir.get(up, .object), chain.items[top])) break;
        top -= 1;
    }
    const src = self.ctx.source;
    const al = self.ctx.arena.allocator();
    if (top == j) {
        // No path follows: a view of the value the handle holds, bound
        // first, joins as the other leaves do.
        const handle = try handleLeaf(self, join);
        if (handle.len == 0) return "";
        const held_name = try self.tyName(held);
        return std.fmt.allocPrint(al, "; `?{s}` views the handle, not the `{s}` it holds: bind a view of the `{s}` first, `v: ?{s} = ?{s}`, and give `v` in place of `{s}`", .{ handle, held_name, held_name, held_name, handle, handle });
    }
    const jsp = self.ctx.span(join);
    var path = std.mem.trimStart(u8, src[jsp.end..self.ctx.span(chain.items[top]).end], " ");
    if (std.mem.startsWith(u8, path, ")")) path = path[1..];
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, src, join, &leaves);
    var out: std.ArrayList(u8) = .empty;
    var at = jsp.start;
    for (leaves.items) |leaf| {
        const end = self.ctx.span(leaf).end;
        if (end < at or end > jsp.end) return "";
        try out.appendSlice(al, src[at..end]);
        try out.appendSlice(al, path);
        at = end;
    }
    try out.appendSlice(al, src[at..jsp.end]);
    const handle = try handleLeaf(self, join);
    if (handle.len == 0) return std.fmt.allocPrint(al, "; a view of a handle views the handle, not the `{s}` it holds: view the field on each branch, `?({s})`", .{ try self.tyName(held), out.items });
    return std.fmt.allocPrint(al, "; `?{s}` views the handle, not the `{s}` it holds: view the field on each branch, `?({s})`", .{ handle, try self.tyName(held), out.items });
}

/// The leaf of `join` that is a handle, as written with no `?`; "" for
/// none.
fn handleLeaf(self: *Checker, join: Sexp) Error![]const u8 {
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, join, &leaves);
    var handle: []const u8 = "";
    for (leaves.items) |leaf| {
        const x = if (leaf.isKind(.read)) ir.Read.operand(leaf) else leaf;
        const ty = self.ctx.typeOf(x) orelse continue;
        if (self.ctx.types.get(sema.unwrapViews(self.ctx, ty)) == .shared) handle = CallCheck.sourceText(self, x);
    }
    return handle;
}

/// Whether `h` is a handle of a `v` (`*P` of `P`).
fn handleOf(self: *Checker, h: TypeId, v: TypeId) bool {
    return switch (self.ctx.types.get(h)) {
        .shared => |inner| inner == v,
        else => false,
    };
}

/// The nodes from `node` down to a join (`a if c else b`, `??`,
/// `catch`) and its operand that starts at `pos`, appended to `chain`;
/// false for none.
fn joinAt(self: *Checker, node: Sexp, pos: u32, chain: *std.ArrayList(Sexp)) Error!bool {
    if (node != .list) return false;
    try chain.append(self.ctx.allocator, node);
    const join = node.isKind(.@"??") or node.isKind(.@"catch") or (node.isKind(.@"if") and ir.If.@"else"(node) != .nil);
    for (node.items()) |c| {
        if (join and c != .nil and self.ctx.span(c).start == pos) {
            try chain.append(self.ctx.allocator, c);
            return true;
        }
        if (try joinAt(self, c, pos, chain)) return true;
    }
    _ = chain.pop();
    return false;
}

/// The type two leaves of a join of types `a` and `b` meet at as a read
/// view: `T`, `?T` and `!T` meet at `?T` when `T` does not copy (in a
/// generic body, a `T` not bounded `Copy`), and `String`, `!String`,
/// `?String` and `Static` at `?String`. Null for any other two, and where they meet
/// as a value (`CompatCheck.readValue`).
pub fn viewMeet(self: *Checker, a: TypeId, b: TypeId) Error!?TypeId {
    if (a == b) return null;
    const t = self.t();
    const va = viewedOf(self, a);
    const vb = viewedOf(self, b);
    const a_text = va == t.string_id or a == t.string_view_id or a == t.static_id;
    const b_text = vb == t.string_id or b == t.string_view_id or b == t.static_id;
    if (a_text and b_text) return t.string_view_id;
    if (va != vb or (va == a and vb == b)) return null;
    if (self.isPoison(va) or sema.copies(self.ctx, va) == .yes) return null;
    return try self.ctx.intern(.{ .read_view = va });
}

/// What a read or write view of type `ty` views; `ty` for any other type.
fn viewedOf(self: *Checker, ty: TypeId) TypeId {
    return switch (self.ctx.types.get(ty)) {
        .read_view, .write_view => |inner| inner,
        else => ty,
    };
}

/// `$sizeOf(I64)` as Rig writes it, `$size(I64)`: each of Zig's
/// names for a type query in `call` becomes Rig's.
pub fn rigSpelling(self: *Checker, call: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const a = self.ctx.arena.allocator();
    var i: usize = 0;
    outer: while (i < call.len) {
        if (call[i] == '$') {
            for ([_][2][]const u8{ .{ "sizeOf", "size" }, .{ "alignOf", "align" }, .{ "typeName", "name" }, .{ "TypeOf", "type" } }) |pair| {
                const after = i + 1 + pair[0].len;
                if (std.mem.startsWith(u8, call[i + 1 ..], pair[0]) and (after == call.len or !(std.ascii.isAlphanumeric(call[after]) or call[after] == '_'))) {
                    try out.print(a, "${s}", .{pair[1]});
                    i = after;
                    continue :outer;
                }
            }
        }
        try out.append(a, call[i]);
        i += 1;
    }
    return out.items;
}

/// Zig's name for a type query outside `raw`: the fix-it writes the
/// call `node` with Rig's names.
pub fn zigQueryName(self: *Checker, node: Sexp, written: []const u8, rig_name: []const u8) Error!void {
    // From the name on: `$ sizeOf(I64)` is fixed as `$size(I64)`.
    const args = diag.textBetween(self.ctx.source, self.ctx.span(ir.Builtin.name(node)).end, self.ctx.span(node).end);
    const short = args.len <= 60 and std.mem.findScalar(u8, args, '\n') == null;
    const fix = if (short) try self.ctx.arena.allocator().print("${s}{s}", .{ rig_name, try rigSpelling(self, args) }) else try self.ctx.arena.allocator().print("${s}(...)", .{rig_name});
    try self.errAt(node, "write `{s}`: Rig's builtin is `${s}`; `${s}`, Zig's name for it, works only inside `raw`", .{ fix, rig_name, written });
}

pub fn synthBuiltin(self: *Checker, node: Sexp, expected: ?TypeId) Error!TypeId {
    const name_node = ir.Builtin.name(node);
    const name = self.text(name_node);
    const pos = name_node.src.pos;
    const args = ir.Builtin.args(node);
    const ty: TypeId = blk: {
        const builtin = std.meta.stringToEnum(Checker.Builtin, name) orelse {
            if (std.mem.eql(u8, name, "enumFromInt")) {
                try self.err(pos, "builtin `$enumFromInt` is not supported; an integer becomes a plain enum with `$fromBackingInt`", .{});
            } else if (std.mem.eql(u8, name, "intFromFloat")) {
                try self.err(pos, "builtin `$intFromFloat` is not supported; a float becomes an integer with `$trunc`", .{});
            } else {
                try self.err(pos, "builtin `${s}` is not supported; the builtins are `$size`, `$align`, `$type`, `$name`, `$plain`, `$variants`, `$embed`, and, inside `raw`, `$bitCast`, `$intCast`, `$floatCast`, `$truncate`, `$trunc`, `$floatFromInt`, `$fromBackingInt`", .{name});
            }
            try CallCheck.synthArgs(self, args);
            break :blk self.t().invalid_id;
        };
        if (builtin == .variants) break :blk try variantsOf(self, args, pos);
        if (builtin == .plain) break :blk try plainTest(self, node, args, pos);
        if (builtin == .embed) break :blk try embedOf(self, node, args, pos);
        const query = builtin.query();
        if (self.raw_depth == 0 and !builtin.isSafe()) {
            if (query) |q| {
                try zigQueryName(self, node, name, @tagName(q));
            } else {
                try self.err(pos, "builtin `${s}` is not in the safe whitelist; wrap it in a `raw` block. Safe builtins: `$size`, `$align`, `$type`, `$name`, `$plain`, `$variants`, `$embed`", .{name});
            }
        }
        if (query) |q| switch (q) {
            .type => {
                try self.err(pos, "`${s}` is only allowed as the argument of `$size`, `$align`, `$name`, or `$plain`", .{name});
                try CallCheck.synthArgs(self, args);
                break :blk self.t().invalid_id;
            },
            else => {
                if (!(try builtinTypeArg(self, name, args, pos))) break :blk self.t().invalid_id;
                break :blk if (q == .name) self.t().string_view_id else self.t().int_literal_id;
            },
        };
        if (args.len != 1) {
            try self.err(pos, "`${s}` takes one argument", .{name});
            try CallCheck.synthArgs(self, args);
            break :blk self.t().invalid_id;
        }
        const operand = try ViewCheck.synthValue(self, args[0]);
        const target = expected orelse {
            try self.err(pos, "`${s}` needs a known result type; bind it to an annotated name (`y: T = ${s}(x)`)", .{ name, name });
            break :blk self.t().invalid_id;
        };
        if (!self.isPoison(operand) and !self.isPoison(target)) {
            const to = ViewCheck.liftTarget(self, target);
            if (castProblem(self, builtin, operand, to)) |why| {
                try self.err(pos, "`${s}` cannot turn `{s}` into `{s}`: {s}", .{ name, try self.tyName(operand), try self.tyName(target), why });
                break :blk self.t().invalid_id;
            }
            // Zig converts a constant operand when it compiles, so the
            // value must convert.
            switch (builtin) {
                .intCast, .floatFromInt => try checkLiteralFits(self, args[0], to),
                .trunc => try CallCheck.checkFloatFits(self, args[0], to),
                .fromBackingInt => if (ExprCheck.constInt(self, args[0]) != null) {
                    try self.errAt(args[0], "`$fromBackingInt` of a constant: name the variant instead (`.name`)", .{});
                },
                else => {},
            }
        }
        break :blk target;
    };
    if (expected) |e| if (!self.isPoison(ty) and !CompatCheck.compatible(self.ctx, ty, e) and !try ViewCheck.embeddedBytes(self, node, e)) try ViewCheck.mismatch(self, node, e, ty);
    return ty;
}

/// `$plain(T)`: whether `T` is plain data (`sema.isPlain`), a `Bool`
/// each instance answers when it compiles (`sema.plain_tests`); one
/// of a type that holds type parameters, from the bits its generic
/// takes. One of a type parameter or an associated type
/// that is an operand of the `and` chain of the condition being
/// checked narrows what runs once it has held (`plain_cond`).
pub fn plainTest(self: *Checker, node: Sexp, args: []const Sexp, pos: u32) Error!TypeId {
    if (!(try builtinTypeArg(self, "plain", args, pos))) return self.t().invalid_id;
    const a = args[0];
    const of = if (a.isKind(.builtin) and ir.Builtin.args(a).len >= 1) ir.Builtin.args(a)[0] else a;
    const ty = self.ctx.typeOf(of) orelse return self.t().bool_id;
    if (self.isPoison(ty)) return self.t().bool_id;
    try self.ctx.add(.plain_tests, .{ .ty = ty, .in = StdFormCheck.bodyRef(self), .guard = try sema.plainGuardAt(self.ctx, pos) });
    const param = switch (self.ctx.types.get(ty)) {
        .type_var => |sym| sym,
        else => return self.t().bool_id,
    };
    const cond = self.expect.plain_cond orelse return self.t().bool_id;
    const operand = for (cond.operands) |o| {
        if (CompatCheck.sameNode(o, node)) break true;
    } else false;
    if (!operand) return self.t().bool_id;
    const after = self.ctx.span(node).end;
    if (after < cond.end) try self.ctx.add(.plain_regions, .{ .start = after, .end = cond.end, .param = self.ctx.localSym(param) });
    for (cond.guarded) |g| if (g.start < g.end) try self.ctx.add(.plain_regions, .{ .start = g.start, .end = g.end, .param = self.ctx.localSym(param) });
    return self.t().bool_id;
}

/// The condition `cond` whose `$plain(T)` operands narrow the code
/// `guarded` holds, as `plain_cond` (`plainTest`).
pub fn plainCondOf(self: *Checker, cond: Sexp, guarded: []const Sexp) Error!Checker.PlainCond {
    const a = self.ctx.arena.allocator();
    const Ops = struct {
        list: std.ArrayList(Sexp) = .empty,
        a: std.mem.Allocator,
        pub fn part(v: *@This(), p: Sexp) Error!void {
            try rig.eachGuardOperand(p, v, @This().operand);
        }
        fn operand(v: *@This(), o: Sexp) Error!void {
            try v.list.append(v.a, o);
        }
    };
    var ops: Ops = .{ .a = a };
    try rig.eachGuardPart(cond, &ops);
    const spans = try a.alloc(diag.Span, guarded.len);
    for (guarded, spans) |g, *sp| sp.* = if (g == .nil) .{ .start = 0, .end = 0 } else self.ctx.span(g);
    return .{ .operands = ops.list.items, .end = self.ctx.span(cond).end, .guarded = spans };
}

/// `$embed("path")`: the bytes of the file `path` names, from the
/// directory of the file that names it, as a `Static`, text, which the
/// module graph checks is UTF-8 but inside `raw` and where bytes go
/// (`SemContext.embed_bytes`). The path is a
/// string literal, so the file is known where the call is written;
/// the module graph finds it once the module is checked
/// (`ModuleGraph.checkEmbeds`).
pub fn embedOf(self: *Checker, node: Sexp, args: []const Sexp, pos: u32) Error!TypeId {
    if (args.len != 1) {
        try self.err(pos, "`$embed` takes one argument, the file's path as a string literal: `$embed(\"data.bin\")`", .{});
        try CallCheck.synthArgs(self, args);
        return self.t().invalid_id;
    }
    const arg = args[0];
    const lit = if (arg == .src) self.text(arg) else "";
    if (lit.len < 2 or (lit[0] != '"' and lit[0] != '\'')) {
        _ = try PatternCheck.synthExpr(self, arg);
        try self.errAt(arg, "`$embed` takes the file's path as a string literal, so the file is known when the program is compiled: `$embed(\"data.bin\")`", .{});
        return self.t().invalid_id;
    }
    _ = try PatternCheck.synthExpr(self, arg);
    const path = CompatCheck.textLiteralBytes(self.ctx.arena.allocator(), lit) orelse return self.t().invalid_id;
    try self.ctx.recordEmbed(node, arg, path);
    // Inside `raw`, the checker's boundary, text may hold any bytes.
    if (self.raw_depth > 0) try self.ctx.recordEmbedBytes(node);
    return self.t().static_id;
}

/// `$variants(T)`: every variant of plain enum `T`, in declaration
/// order, a `[N]T`.
pub fn variantsOf(self: *Checker, args: []const Sexp, pos: u32) Error!TypeId {
    if (!(try builtinTypeArg(self, "variants", args, pos))) return self.t().invalid_id;
    const ty = self.ctx.typeOf(args[0]) orelse return self.t().invalid_id;
    if (self.isPoison(ty)) return ty;
    const direct = switch (self.ctx.types.get(ty)) {
        .nominal => true,
        else => false,
    };
    if (!direct) {
        switch (self.ctx.types.get(ty)) {
            .optional, .read_view, .write_view => |inner| if (CallCheck.enumValues(self, inner) != null) {
                const what: []const u8 = switch (self.ctx.types.get(ty)) {
                    .optional => "an optional",
                    .read_view => "a read view",
                    else => "a write view",
                };
                try self.errAt(args[0], "`$variants` takes an enum type; `{s}` is {s} of one: write `$variants({s})`", .{ try self.tyName(ty), what, try self.tyName(inner) });
                return self.t().invalid_id;
            },
            else => {},
        }
        try self.errAt(args[0], "`$variants` takes an enum type; `{s}` is not one", .{try self.tyName(ty)});
        return self.t().invalid_id;
    }
    const plain = CallCheck.enumValues(self, ty) orelse {
        try self.errAt(args[0], "`$variants` takes an enum type; `{s}` is not an enum", .{try self.tyName(ty)});
        return self.t().invalid_id;
    };
    if (CallCheck.isBuiltinEnumTy(self, ty)) {
        try self.errAt(args[0], "`$variants(T)` takes a declared enum; `{s}` is a built-in enum", .{try self.tyName(ty)});
        return self.t().invalid_id;
    }
    if (!plain) {
        try self.errAt(args[0], "`$variants(T)` takes a plain enum; `{s}` has variants with payloads", .{try self.tyName(ty)});
        return self.t().invalid_id;
    }
    const decl = sema.nominalDecl(self.ctx, ty).?;
    var n: Wide = 0;
    for (decl.symbol().fields orelse &.{}) |f| {
        if (f.is_variant) n += 1;
    }
    return self.ctx.intern(.{ .array = .{ .elem = ty, .len = try sema.ctInt(self.ctx, n) } });
}

/// Why Zig would reject the cast builtin `cast` from `from` to `to`,
/// or null when it accepts it.
pub fn castProblem(self: *Checker, cast: Checker.Builtin, from: TypeId, to: TypeId) ?[]const u8 {
    const f = self.ctx.types.get(from);
    const t_ = self.ctx.types.get(to);
    const f_int = f == .int or f == .int_literal;
    const f_float = f == .float or f == .float_literal;
    switch (cast) {
        .intCast => if (!f_int or t_ != .int) return "it converts one integer type to another",
        .truncate => {
            if (!f_int or t_ != .int) return "it converts one integer type to another";
            if (f == .int) {
                if (f.int.signed != t_.int.signed) return "both must be signed, or both unsigned";
                if (CompatCheck.numericBits(t_).? > CompatCheck.numericBits(f).?) return "the result may not be wider";
            }
        },
        .floatCast => if (!f_float or t_ != .float) return "it converts one float type to another",
        .trunc => if (!f_float or t_ != .int) return "it converts a float to an integer",
        .floatFromInt => if (!f_int or t_ != .float) return "it converts an integer to a float",
        .fromBackingInt => if (!f_int or !sema.isPlainEnum(self.ctx, to)) return "it converts an integer to a plain enum",
        .bitCast => {
            const fb = CompatCheck.numericBits(f) orelse return "it reinterprets a number of the same size";
            const tb = CompatCheck.numericBits(t_) orelse return "it reinterprets a number of the same size";
            if (fb != tb) return "both must have the same size";
        },
        .size, .@"align", .name, .type, .sizeOf, .alignOf, .typeName, .TypeOf, .variants, .plain, .embed => {},
    }
    return null;
}

/// `$size(T)` / `$size($type(x))`. A type argument, written as one is
/// in an expression (`typeArg`), is recorded with the type it names.
pub fn builtinTypeArg(self: *Checker, name: []const u8, args: []const Sexp, pos: u32) Error!bool {
    if (args.len != 1) {
        try self.err(pos, "`${s}` takes one type argument", .{name});
        return false;
    }
    const a = args[0];
    if (a.isKind(.builtin) and ir.Builtin.args(a).len >= 1) {
        const inner = self.text(ir.Builtin.name(a));
        if (std.meta.stringToEnum(Checker.Builtin, inner)) |b| if (b.query() == .type) {
            // Under a query spelled Zig's way, its fix-it covers this one.
            const outer_rig = std.meta.stringToEnum(Checker.Builtin, name).?.isSafe();
            if (b != .type and self.raw_depth == 0 and outer_rig) try zigQueryName(self, a, inner, "type");
            const operand = ir.Builtin.args(a)[0];
            const of = try PatternCheck.synthExpr(self, operand);
            if (std.mem.eql(u8, name, "variants")) {
                try self.err(ir.Builtin.name(a).src.pos, "`${s}` is only allowed as the argument of `$size`, `$align`, `$name`, or `$plain`", .{inner});
                return false;
            }
            // Zig's `@TypeOf` never evaluates its operand, so the
            // operand may hold nothing that would run.
            if (StmtCheck.effectIn(operand, true)) |found| {
                try self.errAt(found, "`${s}` does not run its operand, so {s} `{s}` never happens; write the operand without `<`, `!`, or a call", .{ inner, StmtCheck.effectName(found), CallCheck.sourceText(self, found) });
                return false;
            }
            try requireNamed(self, name, of, a);
            return true;
        };
    }
    // Written as in an expression: `List[Int]`, `?Point`, `Int?`.
    const ty = try CallCheck.typeArg(self, a);
    if (self.isPoison(ty)) return false;
    try self.ctx.recordType(a, ty);
    try requireNamed(self, name, ty, a);
    // A vector's size and alignment are the target's, so Rig gives
    // neither, nor those of a type that holds one inline.
    if (!std.mem.eql(u8, name, "name") and !std.mem.eql(u8, name, "plain")) {
        if (sema.holdsVector(self.ctx, ty)) {
            try self.err(pos, "`${s}` takes no type that holds a vector: `{s}` holds a `Simd`, whose size and alignment differ from target to target", .{ name, try self.tyName(ty) });
            return false;
        }
        var params: std.ArrayList(SymbolId) = .empty;
        try sema.heldTypeVars(self.ctx, ty, &params, self.ctx.arena.allocator());
        for (params.items) |param| try ExprCheck.require(self, param, .sized, self.startOf(a), name);
    }
    return true;
}

/// `$name` of a type that holds type parameters names each one's
/// instance as the program runs (`rig.typeName`), from its Zig type:
/// each instance must hold no view it could not tell apart
/// (`Requirement.named`).
pub fn requireNamed(self: *Checker, builtin: []const u8, ty: TypeId, at: Sexp) Error!void {
    // Zig's `$typeName`, inside `raw`, names the Zig type.
    if (!std.mem.eql(u8, builtin, "name")) return;
    var params: std.ArrayList(SymbolId) = .empty;
    try sema.reachedTypeVars(self.ctx, ty, &params, self.ctx.arena.allocator());
    for (params.items) |param| try ExprCheck.require(self, param, .named, self.startOf(at), "$name");
}
