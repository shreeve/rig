//! Typecheck's `match`: subjects, arms, patterns and what they bind, and
//! coverage.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const diag = @import("../diag.zig");
const fixits = @import("../fixits.zig");
const sema = @import("../sema.zig");
const lowering = @import("../lower.zig");
const Wide = sema.Wide;
const resolve = @import("../resolve.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;
const TypeId = sema.TypeId;
const Field = sema.Field;
const Error = std.mem.Allocator.Error;
const srcPos = sema.srcPos;
const tc = @import("../typecheck.zig");
const Checker = tc.Checker;
const CompatCheck = @import("compat.zig");
const GenericCheck = @import("generics.zig");
const BuiltinCheck = @import("builtins.zig");
const CallCheck = @import("calls.zig");
const ExprCheck = @import("expr.zig");
const FlowCheck = @import("flow.zig");
const StmtCheck = @import("stmt.zig");
const ViewCheck = @import("views.zig");
const Projection = @import("projection.zig");

/// `ty`, or, where it is a set parameter `E` or a view of one,
/// `error` in its place: what may be done with a value of `E` is
/// what may be done with an error of any set.
pub fn setParamAsError(self: *Checker, ty: TypeId) Error!TypeId {
    return switch (self.ctx.types.get(ty)) {
        .read_view => |inner| if (sema.isSetParam(self.ctx, inner)) self.ctx.intern(.{ .read_view = self.t().any_error_id }) else ty,
        .write_view => |inner| if (sema.isSetParam(self.ctx, inner)) self.ctx.intern(.{ .write_view = self.t().any_error_id }) else ty,
        else => if (sema.isSetParam(self.ctx, ty)) self.t().any_error_id else ty,
    };
}

pub fn checkMatch(self: *Checker, node: Sexp, position: Checker.Position, expected: ?TypeId) Error!TypeId {
    if (position == .value and expected == null) return Projection.checkJoin(self, node, checkMatchIn, .{ self, node, position, expected, false });
    return checkMatchIn(self, node, position, expected, false);
}

/// `match` `node`, the `Bool` a `matches` is, or, with `opens`, the
/// one-arm `match` a `matches` in a condition is (`rig.asMatchOf`),
/// whose first arm's scope stays open for the rest of the condition
/// and the body. Every form checks its patterns here.
pub fn checkMatchIn(self: *Checker, node: Sexp, position: Checker.Position, expected: ?TypeId, opens: bool) Error!TypeId {
    const subject = ir.Match.subject(node);
    const saved_held = self.expect.held_base;
    defer self.expect.held_base = saved_held;
    const saved_in_place = self.expect.in_place;
    defer self.expect.in_place = saved_in_place;
    const found = try FlowCheck.checkMatchSubject(self, node);
    const mode = found.mode;
    var scrutinee = found.scrutinee;
    const subject_hands = found.hands;
    const scrut_pos = found.pos;
    var matchable = found.matchable;
    // A `matches`: its pattern, which the subject is tested against.
    const tested: Sexp = if (rig.isMatchesTest(node)) ir.Arm.pattern(ir.Match.arms(node)[0]) else .nil;
    if (tested != .nil and !self.isPoison(scrutinee) and try matchesRejects(self, subject, tested, scrutinee)) {
        scrutinee = self.t().invalid_id;
        matchable = true;
    }
    if (sema.matchesSlices(node) and !self.isPoison(scrutinee)) {
        if (try sliceSubjectRejected(self, subject, scrutinee, mode)) {
            scrutinee = self.t().invalid_id;
            matchable = true;
        }
    }
    if (!matchable) {
        // An optional, as `task.poll` gives: its `none` is no pattern of
        // the type it holds, so the value is taken out first, and the
        // arms are not checked against the optional.
        if (!self.isPoison(scrutinee) and self.ctx.types.get(sema.unwrapViews(self.ctx, scrutinee)) == .optional) {
            try self.err(scrut_pos, "cannot `match` on a value of type `{s}`, which may be `none`: take the value out first, `if {s} as v`, and match `v`", .{ try self.tyName(scrutinee), CallCheck.sourceText(self, subject) });
            scrutinee = self.t().invalid_id;
            matchable = true;
        } else try self.err(scrut_pos, "cannot `match` on a value of type `{s}`; match works on enums, errors, integers, Bool, Symbol, and text", .{try self.tyName(scrutinee)});
    }

    // The place a binding that cannot be written views, for the
    // diagnostic that says how to write it.
    const viewed: ?tc.CopySource = if (mode != .read) null else if (subject.isKind(.read) and ViewCheck.hands(self, ir.Read.operand(subject)).hasStorage())
        .{ .place = ir.Read.operand(subject), .kind = .match_read, .pattern = tested }
    else if (subject_hands.hasStorage()) .{ .place = subject, .kind = .match_copy, .pattern = tested } else null;
    const saved_arm_local = self.expect.arm_local;
    defer self.expect.arm_local = saved_arm_local;
    self.expect.arm_local = mode == .read and !self.isPoison(scrutinee) and !lowering.matchesInPlace(self.ctx, node);
    const saved_matching = self.expect.matching;
    defer self.expect.matching = saved_matching;
    self.expect.matching = node;
    var cov: Checker.MatchCoverage = .{ .variant_total = try BuiltinCheck.variantTotal(self, sema.unwrapViews(self.ctx, scrutinee)), .open_sets = try sema.openSetCount(self.ctx, sema.unwrapViews(self.ctx, scrutinee), self.ctx.arena.allocator()), .subject = scrutinee };
    var arm_values: std.ArrayList(Checker.Typed) = .empty;
    defer arm_values.deinit(self.ctx.allocator);
    defer cov.deinit(self.ctx.allocator);
    var result: ?TypeId = expected;
    const errors = matchesErrors(self, scrutinee);
    // A test whose pattern is rejected is not said to always hold too.
    const reported = self.ctx.diagnostics.items.len;

    for (ir.Match.arms(node)) |arm| {
        const prev = self.enter(arm);
        defer self.scope = prev;
        const pattern = ir.Arm.pattern(arm);
        const guard = ir.Arm.guard(arm);
        if (cov.has_default or coversAll(self, &cov, scrutinee)) {
            // The other values of a `matches`: none, so the test
            // always holds.
            if (rig.isHiddenLeaf(pattern)) {
                if (!cov.rejected and self.ctx.diagnostics.items.len == reported) try alwaysHolds(self, tested, scrutinee);
            } else try self.errAt(pattern, "this arm never runs: the arms before it cover every value", .{});
        }
        const alts: []const Sexp = if (pattern.isKind(.alt_pattern)) ir.AltPattern.alts(pattern) else (&pattern)[0..1];
        if (tested != .nil and !rig.isHiddenLeaf(pattern)) try testCatchAll(self, subject, alts, &cov);
        if (alts.len > 1) try checkAlternatives(self, alts, tested != .nil);
        if (alts.len > 1 and !self.isPoison(scrutinee) and errors) try plainAlternatives(self, alts);
        if (alts.len > 1) try sliceAlternatives(self, alts);
        // A guarded arm may not run for the values its pattern
        // matches, so it covers none of them; later arms may repeat
        // its pattern.
        var guarded: Checker.MatchCoverage = .{ .before = &cov, .variant_total = cov.variant_total, .open_sets = cov.open_sets, .subject = scrutinee };
        defer guarded.deinit(self.ctx.allocator);
        const partial = guard != .nil;
        const into = if (partial) &guarded else &cov;
        into.arm_alts.clearRetainingCapacity();
        into.arm_lens = into.lens.items.len;
        into.in_alts = alts.len > 1;
        for (alts) |alt| try checkPattern(self, alt, scrutinee, into, mode);
        if (alts.len > 1) try checkAlternativeTypes(self, alts);
        if (partial) {
            var it = guarded.variants.keyIterator();
            while (it.next()) |k| try cov.guarded.put(self.ctx.allocator, k.*, {});
            var parts = guarded.parts.keyIterator();
            while (parts.next()) |k| try cov.guarded.put(self.ctx.allocator, k.*, {});
            for (guarded.tested.items) |alt| try cov.guarded.put(self.ctx.allocator, alt.name, {});
        }
        if (viewed) |v| {
            if (pattern.isKind(.variant_pattern) or pattern.isKind(.alt_pattern)) {
                for (self.ctx.armPayloadBindings(pattern)) |b| if (self.ctx.symbolOf(b)) |sym| {
                    var each = v;
                    each.field_view = if (self.ctx.payloadFieldOf(b)) |ty| sema.isReadOrWriteView(self.ctx, ty) else false;
                    try self.copied_from.put(self.ctx.allocator, sym, each);
                };
            } else if (lowering.isCatchAll(self.ctx, pattern)) if (self.ctx.symbolOf(pattern)) |sym| {
                var whole = v;
                whole.whole = true;
                try self.copied_from.put(self.ctx.allocator, sym, whole);
            };
        }
        if (mode == .consume) {
            const binds: []const Sexp = if (pattern.isKind(.variant_pattern) or pattern.isKind(.alt_pattern)) self.ctx.armPayloadBindings(pattern) else (&pattern)[0..1];
            for (binds) |b| if (self.ctx.symbolOf(b)) |sym| try self.owned_bindings.put(self.ctx.allocator, sym, {});
        }
        // Every read match's binding, for the hint that names the
        // match that writes (`readMatchHint`).
        if (mode == .read and viewed == null) {
            const shown_subject = if (subject.isKind(.read)) ir.Read.operand(subject) else subject;
            if (pattern.isKind(.variant_pattern) or pattern.isKind(.alt_pattern)) {
                for (self.ctx.armPayloadBindings(pattern)) |b| if (self.ctx.symbolOf(b)) |sym| try self.read_subjects.put(self.ctx.allocator, sym, .{ .place = shown_subject, .kind = .match_read });
            } else if (pattern == .src) if (self.ctx.symbolOf(pattern)) |sym| try self.read_subjects.put(self.ctx.allocator, sym, .{ .place = shown_subject, .kind = .match_read, .whole = true });
        }
        if (guard != .nil) {
            const saved_plain = self.expect.plain_cond;
            self.expect.plain_cond = try BuiltinCheck.plainCondOf(self, guard, &.{ir.Arm.body(arm)});
            try ViewCheck.checkExpr(self, guard, self.t().bool_id);
            self.expect.plain_cond = saved_plain;
            if (CompatCheck.findMove(guard)) |m| try self.errAt(m, "a guard cannot move a value: when it fails, a later arm matches the same value", .{});
            if (guardWrite(self, guard, subject, pattern)) |w| try self.errAt(w, "a guard cannot change the value being matched: when it fails, a later arm matches the same value", .{});
        }
        const body = ir.Arm.body(arm);
        switch (position) {
            .statement => try StmtCheck.checkStmt(self, body),
            .value => if (expected) |x| try ViewCheck.checkExpr(self, body, x) else {
                const ty = try synthExpr(self, body);
                result = if (result) |r| (try BuiltinCheck.unify(self, r, ty, self.startOf(body))) orelse r else ty;
                try arm_values.append(self.ctx.allocator, .{ .node = body, .ty = ty });
            },
        }
    }
    // The pattern's names go on with the rest of the condition and
    // the body.
    if (opens) _ = self.enter(ir.Match.arms(node)[0]);

    // A binding views the subject through the body, and a temporary
    // the subject reads ends with the subject.
    if (tempBase(self, subject)) |temp| if (armsBind(self, node)) {
        try self.errAt(temp, "the pattern's bindings would outlive the temporary `{s}`, which the `match` subject drops; bind it to a name first", .{CallCheck.sourceText(self, temp)});
    };
    if (result) |r| for (arm_values.items) |av| try FlowCheck.adaptLiteral(self, av.node, av.ty, r);
    const exhaustive = coversAll(self, &cov, scrutinee) or try genericLenCovered(self, &cov, scrutinee);
    if (exhaustive) try self.ctx.record(.exhaustive, node, {});
    if (matchable and !cov.has_default and !cov.rejected and !exhaustive and !self.isPoison(scrutinee)) try notExhaustive(self, &cov, scrutinee, scrut_pos, if (tested == .nil) node else .nil, position == .statement);
    if (position == .statement) return self.t().void_id;
    return result orelse self.t().invalid_id;
}

/// Whether a match on a value of type `scrutinee` matches errors.
pub fn matchesErrors(self: *Checker, scrutinee: TypeId) bool {
    if (self.isPoison(scrutinee)) return false;
    const matched = sema.unwrapViews(self.ctx, scrutinee);
    return matched == self.t().any_error_id or sema.isErrorSet(self.ctx, matched) or sema.isErrorUnion(self.ctx, matched);
}

/// The test `x matches P` whose pattern `pattern` matches every value
/// of `scrutinee` always holds, and is rejected: a `Bool` known when
/// compiling is `true`, and a pattern that binds is a `match`'s.
pub fn alwaysHolds(self: *Checker, pattern: Sexp, scrutinee: TypeId) Error!void {
    const reached = sema.unwrapViews(self.ctx, scrutinee);
    const binds = if (sema.matchesBinds(self.ctx, pattern)) "; bind its fields with `match`" else "";
    if (pattern.isKind(.variant_pattern) or pattern.isKind(.enum_lit)) if (sema.enumVariantCount(self.ctx, reached) == 1) {
        const name = self.text(ir.get(pattern, .name));
        return self.errAt(pattern, "`.{s}` is the only variant of `{s}`, so this test always holds{s}", .{ name, try self.tyName(reached), binds });
    };
    try self.errAt(pattern, "`{s}` matches every `{s}`, so this test always holds{s}", .{ try ViewCheck.plainText(self, pattern), try self.tyName(reached), binds });
}

/// `_` or a name after `matches`, alone or among alternatives, matches
/// every value: rejected, and its name given no type.
pub fn testCatchAll(self: *Checker, subject: Sexp, alts: []const Sexp, cov: *Checker.MatchCoverage) Error!void {
    for (alts) |alt| if (lowering.isCatchAll(self.ctx, alt)) {
        const name = self.text(alt);
        const compare = if (std.mem.eql(u8, name, "_")) "" else try std.fmt.allocPrint(self.ctx.arena.allocator(), "; to compare with `{s}`, write `{s} == {s}`", .{ name, try ViewCheck.plainText(self, CompatCheck.stripSigil(subject)), name });
        try self.errAt(alt, "`{s}` matches every value, so `matches` would always hold; a pattern after `matches` names a variant or a value{s}", .{ name, compare });
        try poisonBinding(self, alt);
        cov.rejected = true;
    };
}

/// Whether the test of `subject`, of type `scrutinee`, for `pattern`
/// after `matches` is rejected (reported): an optional, whose value is
/// taken out first; or, for a pattern that binds a payload, a value
/// that is not an enum or an error.
pub fn matchesRejects(self: *Checker, subject: Sexp, pattern: Sexp, scrutinee: TypeId) Error!bool {
    const reached = sema.unwrapViews(self.ctx, scrutinee);
    const shown = try ViewCheck.plainText(self, CompatCheck.stripSigil(subject));
    if (self.ctx.types.get(reached) == .optional) {
        const inner = try self.tyName(self.ctx.types.get(reached).optional);
        const v: []const u8 = if (inner.len > 0 and std.ascii.isAlphabetic(inner[0])) &.{std.ascii.toLower(inner[0])} else "v";
        const pat = try ViewCheck.plainText(self, pattern);
        try self.errAt(subject, "`{s}` is a `{s}`: take the value out first (`if {s} as {s} and {s} matches {s}`)", .{ shown, try self.tyName(reached), shown, v, v, pat });
        return true;
    }
    if (sema.matchesBinds(self.ctx, pattern) and !isSliceTest(pattern) and sema.enumVariantCount(self.ctx, reached) == null) {
        const ty = try self.tyName(reached);
        try self.errAt(subject, "`matches` with a variant pattern tests which variant an enum value is, and `{s}` is {s} `{s}`", .{ shown, CompatCheck.article(ty), ty });
        return true;
    }
    return false;
}

/// Whether every value cube `c` holds is in one of `parts`. Two cubes
/// that meet but do not nest differ on a field `c` leaves open, and
/// each half of `c` there is covered or not on its own, so the answer
/// is exact; the halves split only on a field some part tests.
/// `c` is scratch, restored on return.
pub fn cubeCovered(parts: []const Checker.Cube, c: []sema.PayloadTest) bool {
    return uncoveredCube(parts, c) == null;
}

/// A cube of values inside `c` that none of `parts` holds, in `c`
/// (left changed to it), or null when `parts` cover `c`.
pub fn uncoveredCube(parts: []const Checker.Cube, c: []sema.PayloadTest) ?[]sema.PayloadTest {
    var split: ?usize = null;
    for (parts) |p| {
        if (cubeHolds(p, c)) return null;
        if (split == null and cubesMeet(p, c)) {
            for (p, c, 0..) |pt, ct, i| if (ct == .any and pt != .any) {
                split = i;
                break;
            };
        }
    }
    const i = split orelse return c;
    for ([2]sema.PayloadTest{ .some, .none }) |half| {
        c[i] = half;
        if (uncoveredCube(parts, c)) |miss| return miss;
    }
    c[i] = .any;
    return null;
}

/// Whether cube `outer` holds every value of cube `inner`.
pub fn cubeHolds(outer: Checker.Cube, inner: Checker.Cube) bool {
    for (outer, inner) |o, i| if (o != .any and o != i) return false;
    return true;
}

/// Whether cubes `a` and `b` hold a value in common.
pub fn cubesMeet(a: Checker.Cube, b: Checker.Cube) bool {
    for (a, b) |x, y| if (x != .any and y != .any and x != y) return false;
    return true;
}

/// The pattern of the values of cube `c` of variant `name` of enum
/// `subject`, as the arms would write it: `.got(a: _?, c: none)`.
pub fn cubeText(self: *Checker, subject: TypeId, name: []const u8, c: Checker.Cube) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    const fields = variantFields(self, subject, name);
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, ".{s}", .{name});
    var n: usize = 0;
    for (c, 0..) |test_of, i| {
        if (test_of == .any) continue;
        try out.appendSlice(a, if (n == 0) "(" else ", ");
        n += 1;
        if (fields.len > 1) try out.print(a, "{s}: ", .{fields[i].name});
        try out.appendSlice(a, if (test_of == .some) "_?" else "none");
    }
    if (n > 0) try out.append(a, ')');
    return out.items;
}

/// The payload fields of variant `name` of enum `subject`.
pub fn variantFields(self: *Checker, subject: TypeId, name: []const u8) []const Field {
    const decl = sema.nominalDecl(self.ctx, sema.unwrapViews(self.ctx, subject)) orelse return &.{};
    for (decl.symbol().fields orelse &.{}) |f| {
        if (f.is_variant and std.mem.eql(u8, f.name, name)) return f.payload orelse &.{};
    }
    return &.{};
}

/// The first write view in guard `g` of what the match reaches: the
/// subject's binding, or a binding of the arm's `pattern`.
pub fn guardWrite(self: *Checker, g: Sexp, subject: Sexp, pattern: Sexp) ?Sexp {
    if (g != .list) return null;
    const written: ?Sexp = if (g.isKind(.write)) ir.Write.operand(g) else if (g.isKind(.cap_write)) ir.CapWrite.name(g) else null;
    if (written) |w| if (CompatCheck.placeRoot(w)) |leaf| if (self.ctx.symbolOf(leaf)) |sym| {
        if (CompatCheck.placeRoot(subject)) |s| if (self.ctx.symbolOf(s) == sym) return g;
        if (patternBinds(self, pattern, sym)) return g;
        if (self.ctx.symbols.items[sym].kind == .capture) {
            const origin = self.ctx.symbols.items[sym].origin;
            if (CompatCheck.placeRoot(subject)) |s| if (self.ctx.symbolOf(s) == origin) return g;
        }
    };
    for (g.items()) |c| if (guardWrite(self, c, subject, pattern)) |w| return w;
    return null;
}

/// The value made here that `subject`, a part of it, is a path from
/// (`mk()` in `mk().e[0]`), which a header holds for its construct;
/// `.nil` for any other subject.
pub fn madeBase(self: *Checker, subject: Sexp) Sexp {
    if (ViewCheck.hands(self, subject).kind != .part_of_made) return .nil;
    const base = sema.pathRoot(subject);
    return if (ViewCheck.hands(self, base).kind == .made) base else .nil;
}

/// The value made here that `e`, a field or element path, is a place in
/// (`mk()` in `mk().v[0]`); null where the path passes through a view on
/// its way, or gives one, so what it reaches is where that view says.
pub fn madeOwner(self: *Checker, e: Sexp) ?Sexp {
    if (ViewCheck.hands(self, e).kind != .part_of_made or viewsElsewhere(self, e)) return null;
    var p = e;
    while (p.isKind(.member) or p.isKind(.index)) {
        p = ir.get(p, .object);
        if (viewsElsewhere(self, p)) return null;
    }
    return if (ViewCheck.hands(self, p).kind == .made) p else null;
}

/// Whether `e` is a view by its type: a `?T`, a `!T`, or a slice.
fn viewsElsewhere(self: *Checker, e: Sexp) bool {
    const ty = self.ctx.typeOf(e) orelse return true;
    return switch (self.ctx.types.get(ty)) {
        .read_view, .write_view, .slice, .string_view => true,
        else => false,
    };
}

/// For binding `sym` that a read match binds to read (its access,
/// `Symbol.access`), the hint naming the match that writes through
/// it; empty for any other binding.
pub fn readMatchHint(self: *Checker, sym: ?SymbolId) Error![]const u8 {
    const id = sym orelse return "";
    const s = self.ctx.symbols.items[id];
    if (s.access != .read) return "";
    if (self.read_subjects.get(id)) |from| if (from.kind == .as) {
        const shown = try ViewCheck.plainText(self, from.place);
        // No `!` writes a field another module keeps read-only.
        if (StmtCheck.placeOf(self, from.place).read_only) |f| return self.ctx.arena.allocator().print("; `{s}` is a read view of the value inside `{s}`, and field `{s}` of `{s}` is read-only {s}, so nothing here writes through it", .{ s.name, shown, f.field, f.owner, try GenericCheck.readOnlyWhere(self.ctx, f, false) });
        // A parameter taken by value is written once it is taken to
        // write (`o: !T`).
        const subject = StmtCheck.placeOf(self, from.place);
        if (subject.root == .param) {
            const param = self.ctx.symbols.items[subject.sym.?].name;
            const take = if (std.mem.eql(u8, param, "@")) try self.ctx.arena.allocator().dupe(u8, "take `!@`") else try self.ctx.arena.allocator().print("take the parameter to write (`{s}: !…`)", .{param});
            return self.ctx.arena.allocator().print("; `{s}` is a read view of the value inside `{s}`: to write through it, {s}, then bind it with `if !{s} as {s}`", .{ s.name, shown, take, shown, s.name });
        }
        return self.ctx.arena.allocator().print("; `{s}` is a read view of the value inside `{s}`: to write through it, bind it with `if !{s} as {s}`", .{ s.name, shown, shown, s.name });
    };
    const from = self.copied_from.get(id) orelse self.read_subjects.get(id) orelse return "";
    if (from.kind != .match_copy and from.kind != .match_read) return "";
    const what = if (from.whole) "" else "a field of ";
    const shown = try ViewCheck.plainText(self, from.place);
    if (StmtCheck.placeOf(self, from.place).read_only) |f| return self.ctx.arena.allocator().print("; `{s}` is a read view of {s}`{s}`, and field `{s}` of `{s}` is read-only {s}, so nothing here writes through it", .{ s.name, what, shown, f.field, f.owner, try GenericCheck.readOnlyWhere(self.ctx, f, false) });
    // A subject reached through a read view or a shared handle is never
    // written through, however it is matched.
    if (readOnlyStep(self, from.place)) |why| return self.ctx.arena.allocator().print("; `{s}` is a read view of {s}`{s}`, which is reached through {s}, so nothing writes through it", .{ s.name, what, shown, why });
    return self.ctx.arena.allocator().print("; `{s}` is a read view of {s}`{s}`: to write through it, {s}", .{ s.name, what, shown, try writeMatchAdvice(self, from.place) });
}

/// What makes `subject` read-only: it, or a value on its path (the
/// base, an object of a field or element, a leaf of a branch), is a
/// read view or a shared handle, by its type; null for none.
pub fn readOnlyStep(self: *Checker, subject: Sexp) ?[]const u8 {
    var e = subject;
    while (true) {
        if (self.ctx.typeOf(e)) |ty| switch (self.ctx.types.get(ty)) {
            .read_view => return "a read view",
            .shared => return "a shared handle",
            else => {},
        };
        if (e.isKind(.member) or e.isKind(.index)) {
            e = ir.get(e, .object);
        } else if (sema.isBranchingForm(e)) {
            var leaves: std.ArrayList(Sexp) = .empty;
            defer leaves.deinit(self.ctx.allocator);
            sema.valueLeaves(self.ctx.allocator, e, &leaves) catch return null;
            for (leaves.items) |leaf| if (self.ctx.typeOf(leaf)) |ty| switch (self.ctx.types.get(ty)) {
                .read_view => return "a read view",
                .shared => return "a shared handle",
                else => {},
            };
            return null;
        } else return null;
    }
}

pub fn headerSubject(e: Sexp) Checker.HeaderSubject {
    if (e.isKind(.read)) return .{ .node = ir.get(e, .operand), .sigil = .read };
    if (e.isKind(.write)) return .{ .node = ir.get(e, .operand), .sigil = .write };
    return .{ .node = e, .sigil = null };
}

/// A header reads its subject where it stands (Core sentence 1), so a
/// branching value, or a path from one, is viewed there, by its sigil
/// or, bare, to read, and `viewsBranch` decides whether it may be: a
/// branch is a value, never a place. A bare subject the header copies
/// (plain data), or reads through a copy of a read view
/// (`readsInPlace`), is read as a value, not viewed. False when the
/// view is rejected (reported).
pub fn headerViewsBranch(self: *Checker, subject: Checker.HeaderSubject) Error!bool {
    const kind = subject.sigil orelse kind: {
        const ty = self.ctx.typeOf(subject.node) orelse return true;
        if (sema.copies(self.ctx, ty) == .yes or !ViewCheck.readsInPlace(self, subject.node)) return true;
        break :kind Checker.ViewKind.read;
    };
    return ViewCheck.viewsBranch(self, subject.node, .nil, kind);
}

/// How to write through the bindings of a read match of `subject`:
/// `match !subject`, or, for a part of a value made in the header,
/// that value bound to a name first.
pub fn writeMatchAdvice(self: *Checker, subject: Sexp) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    // A part of a branch: the branch is named first, and its part
    // matched to write (`t = (!a if c else !b)`, then `match !t.e`).
    if (subject.isKind(.member) or subject.isKind(.index)) {
        const base = sema.pathRoot(subject);
        if (sema.isBranchingForm(base)) {
            const whole = try ViewCheck.plainText(self, subject);
            const branch_text = try ViewCheck.plainText(self, base);
            // The steps after the branch, as written: `.e`, `[0].e`.
            const end = self.ctx.span(base).end;
            const start = self.ctx.span(subject).start;
            const stop = self.ctx.span(subject).end;
            const rest = if (end >= start and end <= stop) std.mem.trimStart(u8, diag.textBetween(self.ctx.source, end, stop), ")") else whole;
            return a.print("bind the branch to a name first, `t = ({s})`, then match its part with `match !t{s}`", .{ branch_text, rest });
        }
    }
    switch (ViewCheck.hands(self, subject).kind) {
        // A part of a value made in the header: the value is named
        // first.
        .part_of_made => return a.print("bind `{s}` to a name first, then match its part with `match !`", .{try ViewCheck.plainText(self, sema.pathRoot(subject))}),
        .place, .view => if (StmtCheck.placeOf(self, subject).named()) return a.print("match with `match !{s}`", .{try ViewCheck.plainText(self, subject)}),
        // Each branch gets a write view: `match (!a if c else !b)`; the
        // value inside an optional gets one with `if !o as x`.
        .branches => if (subject.isKind(.@"if")) {
            return "put the `!` on each branch: `match (!a if c else !b)`";
        } else if (subject.isKind(.propagate_none)) {
            return a.print("make a write view of the value inside first, `if !{s} as x`, then match it with `match !x`", .{try ViewCheck.plainText(self, ir.PropagateNone.value(subject))});
        },
        .made, .jump, .none => {},
    }
    // A call that returns a read view writes nothing; one that
    // returns a write view is matched as it is.
    if (subject.isKind(.call)) return "match a write view instead: a place with `match !`, or a call that returns one";
    return a.print("bind `{s}` to a name first, then match it with `match !`", .{try ViewCheck.plainText(self, subject)});
}

/// Report `e` when it is a read match's binding of a payload that is
/// not plain data, which views the payload where it is, taken by
/// `verb` (`move`, `drop`), where nothing may take it: through a
/// capture or a shared handle, or dropped under a bare `match e`, whose
/// bindings are for use, the owner's place under another name. Under
/// `match ?e` it is a read view, which `<e` moves as any read view
/// moves (Core §2 sentence 2); a bare match's binding moved is judged
/// where it goes (the for-use rule, `payloadOwnerHint`, or the
/// ownership checker). True when reported.
pub fn payloadViewTaken(self: *Checker, e: Sexp, verb: []const u8) Error!bool {
    const p = (try payloadRead(self, e)) orelse return false;
    const name = self.text(e);
    if (p.place.root == .capture) {
        try self.errAt(e, "cannot {s} captured resource `{s}`: `{s}` views a payload of it, and a closure never gives up what it captured", .{ verb, CallCheck.sourceText(self, p.place.base), name });
    } else if (p.shared) {
        try self.errAt(e, "cannot {s} out of `{s}`: `{s}` is a shared handle, which only reads its value", .{ verb, name, CallCheck.sourceText(self, p.place.base) });
    } else if (!p.for_use or std.mem.eql(u8, verb, "move")) {
        return false;
    } else if (p.takes) {
        try self.errAt(e, "cannot {s} `{s}` out of `{s}`: `match {s}` reads `{s}`; write `match <{s}` if nothing uses `{s}` after (no view, closure, task or `defer` of it)", .{ verb, name, p.shown, p.shown, p.shown, p.shown, p.root });
    } else try self.errAt(e, "cannot {s} out of `{s}`: it is a view of `{s}`", .{ verb, name, p.viewOf(self) });
    return true;
}

/// Report `e`, `s` or `<s` of a read match's payload binding (a read
/// view), where an owner is expected. The fix a hint names compiles:
/// `+s` where the value clones; `match <e` where `e` is a place the
/// function owns (a local, a field of one, a by-value parameter) with no
/// `drop` body on the way, the field is no view (which `match <e` gives
/// again), and only if nothing uses `e` after (a view, closure, task or
/// `defer` of it would). With neither, the binding is a view of what it
/// matched. True when reported.
pub fn payloadOwnerHint(self: *Checker, e: Sexp) Error!bool {
    const operand = if (e.isKind(.move)) ir.Move.operand(e) else e;
    const p = (try payloadRead(self, operand)) orelse return false;
    const name = self.text(operand);
    const a = self.ctx.arena.allocator();
    const takes = p.takes and !p.field_view;
    // Where `e` is the function's own: the copy first, which compiles
    // wherever the binding's type clones; `match <e` only where nothing
    // reads `e` after (a loop's next turn does).
    const fix = if (!p.owned)
        ""
    else if (p.copies and takes)
        try a.print("write `+{s}` to copy it, or `match <{s}` if nothing uses `{s}` after (no view, closure, task or `defer` of it)", .{ name, p.shown, p.root })
    else if (p.copies)
        try a.print("write `+{s}` to copy it", .{name})
    else if (takes)
        try a.print("write `match <{s}` if nothing uses `{s}` after (no view, closure, task or `defer` of it)", .{ p.shown, p.root })
    else
        "";
    if (fix.len == 0) {
        try self.errAt(operand, "cannot move out of `{s}`: it is a view of `{s}`", .{ name, p.viewOf(self) });
    } else if (p.for_use) {
        try self.errAt(operand, "cannot move `{s}` out of `{s}`: `match {s}` reads `{s}`; {s}", .{ name, p.shown, p.shown, p.shown, fix });
    } else try self.errAt(operand, "`{s}` is a view of `{s}`; {s}", .{ name, p.shown, fix });
    return true;
}

/// Whether `e` names a bare match's payload binding (for use, the
/// owner's place under another name), which `<e` does not move.
pub fn forUsePayload(self: *Checker, e: Sexp) Error!bool {
    const p = (try payloadRead(self, e)) orelse return false;
    return p.for_use;
}

/// `takes`: `match <e` takes the payload, `e` being a place the
/// function owns reached through fields of no type with a `drop` body;
/// `root` names what must not be used after. `field_view`: the payload's
/// field is itself a view, which `match <e` gives as that view, never an
/// owner. `copies`: `+t` clones the binding's value.
const PayloadRead = struct {
    place: Checker.Place,
    shown: []const u8,
    root: []const u8,
    owned: bool,
    takes: bool,
    field_view: bool,
    copies: bool,
    shared: bool,
    for_use: bool,

    /// What the binding is shown as a view of: the place matched, where
    /// the function owns it, else where the view starts.
    fn viewOf(p: PayloadRead, self: *Checker) []const u8 {
        return if (p.owned) p.shown else CallCheck.sourceText(self, p.place.base);
    }
};

/// `e`, when it names a read match's binding of a payload that is not
/// plain data (a read view of the payload where it is): the place
/// matched, and how it is reached. `owned`: a place the function owns,
/// which `match <` may take (a local, a field of one, a by-value
/// parameter; no element, view, or temporary).
fn payloadRead(self: *Checker, e: Sexp) Error!?PayloadRead {
    if (e != .src) return null;
    const sym = self.ctx.symbolOf(e) orelse return null;
    const from = self.copied_from.get(sym) orelse return null;
    if (from.kind != .match_copy and from.kind != .match_read) return null;
    // A read view, or the text view a `String` field binds.
    const bound = self.ctx.symbols.items[sym].ty;
    if (self.ctx.types.get(bound) != .read_view and bound != self.ctx.types.string_view_id) return null;
    const shown = try ViewCheck.plainText(self, from.place);
    const place = StmtCheck.placeOf(self, from.place);
    const viewed = place.indirect or if (self.ctx.typeOf(from.place)) |ty| sema.isReadOrWriteView(self.ctx, ty) else false;
    const shared = if (self.ctx.typeOf(place.base)) |ty| self.ctx.types.get(sema.unwrapViews(self.ctx, ty)) == .shared else false;
    const owned = !viewed and place.fields_only and !place.sliced and (place.root == .local or place.root == .param);
    const takes = owned and !dropBodyOnPath(self, from.place);
    const copies = switch (sema.cloneable(self.ctx, bound)) {
        .copy, .bump, .text, .deep => sema.objectView(self.ctx, bound) == null and sema.objectHeld(self.ctx, sema.unwrapViews(self.ctx, bound)) == null,
        .depends, .no => false,
    };
    return .{ .place = place, .shown = shown, .root = CallCheck.sourceText(self, place.base), .owned = owned, .takes = takes, .field_view = from.field_view, .copies = copies, .shared = shared, .for_use = from.kind == .match_copy };
}

/// Whether place `e`, or an object on its path of fields, is of a type
/// with a `drop` body, which expects every field: `match <e` cannot take
/// one out.
fn dropBodyOnPath(self: *Checker, e: Sexp) bool {
    var at = e;
    while (true) {
        if (self.ctx.typeOf(at)) |ty| if (sema.nominalDecl(self.ctx, sema.unwrapViews(self.ctx, ty))) |decl| {
            for (decl.symbol().fields orelse &.{}) |fld| if (fld.is_drop_method) return true;
        };
        if (!at.isKind(.member)) return false;
        at = ir.Member.object(at);
    }
}

/// The held base turns out to hold nothing (its part is plain data):
/// it is read in the header as a temporary, as any made value is.
pub fn releaseHeld(self: *Checker) Error!void {
    const base = self.expect.held_base;
    self.expect.held_base = .nil;
    try self.ctx.forgetUse(base);
    try ViewCheck.readLeaf(self, base);
}

/// Whether the header over `subject` may hold its base for the
/// construct: the base makes no statement temporary, which would
/// end with the header while the held value, and what it views,
/// lives on. Reported when not.
pub fn holdsHeld(self: *Checker, subject: Sexp) Error!bool {
    const base = self.expect.held_base;
    if (!makesTemps(self, base, base)) return true;
    try self.errAt(subject, "this header holds `{s}` for its construct, but a temporary made inside it ends with the header; bind `{s}` to a name first", .{ CallCheck.sourceText(self, base), CallCheck.sourceText(self, base) });
    return false;
}

/// Whether `node`, inside the held base `base`, is or holds a
/// statement temporary (`dropsTemp`).
pub fn makesTemps(self: *Checker, node: Sexp, base: Sexp) bool {
    if (node != .list) return false;
    if (!CompatCheck.sameNode(node, base) and self.ctx.dropsTemp(node)) return true;
    for (node.items()) |item| if (makesTemps(self, item, base)) return true;
    return false;
}

/// The temporary place `e` reads into, where `e` is a field or
/// element path, or a view, of one (`mk().e`, `?mk()`). A path from a
/// read view held as a pointer (`first(rs).xs[0..]` of a `?R` result)
/// reads into what the view views, not into its temporary, which holds
/// only the address: what the header binds views no temporary.
pub fn tempBase(self: *Checker, e: Sexp) ?Sexp {
    if (!ViewCheck.hands(self, e).hasStorage()) return null;
    const base = StmtCheck.placeOf(self, e).base;
    if (base != .list or !self.ctx.dropsTemp(base)) return null;
    if (!CompatCheck.sameNode(base, e) and readViewByAddress(self, base)) return null;
    return base;
}

/// Whether `base` is a read view (`?T`) held as the address of what it
/// views (`sema.viewHeldAsPointer`), not as a copy of it.
fn readViewByAddress(self: *Checker, base: Sexp) bool {
    const ty = self.ctx.typeOf(base) orelse return false;
    return self.ctx.types.get(ty) == .read_view and sema.viewHeldAsPointer(self.ctx, ty);
}

/// Whether an arm of `match` binds a name that views the matched
/// value: one that is not plain data copied out of it.
pub fn armsBind(self: *Checker, match: Sexp) bool {
    for (ir.Match.arms(match)) |arm| {
        const pattern = ir.Arm.pattern(arm);
        const alts: []const Sexp = if (pattern.isKind(.alt_pattern)) ir.AltPattern.alts(pattern) else (&pattern)[0..1];
        for (alts) |alt| {
            if (lowering.isCatchAll(self.ctx, alt) and viewsMatched(self, alt)) return true;
            if (alt.isKind(.variant_pattern)) for (self.ctx.payloadBindings(alt) orelse &.{}) |b| if (b == .src and viewsMatched(self, b)) return true;
        }
    }
    return false;
}

pub fn viewsMatched(self: *Checker, binding: Sexp) bool {
    const sym = self.ctx.symbolOf(binding) orelse return false;
    const ty = self.ctx.symbols.items[sym].ty;
    return !sema.holdsNoLoanButText(self.ctx, ty) or sema.mayHoldView(self.ctx, ty);
}

/// Whether `pattern` binds symbol `sym`.
pub fn patternBinds(self: *Checker, pattern: Sexp, sym: SymbolId) bool {
    if (pattern == .src) return self.ctx.symbolOf(pattern) == sym;
    if (!pattern.isKind(.variant_pattern) and !pattern.isKind(.alt_pattern)) return false;
    for (self.ctx.armPayloadBindings(pattern)) |b| if (b == .src and self.ctx.symbolOf(b) == sym) return true;
    return false;
}

/// `a, b => ...`: each alternative is a literal, range, or variant;
/// none matches everything, and they bind names only when every one
/// binds the same names (`checkAlternativeTypes` checks their types).
pub fn checkAlternatives(self: *Checker, alts: []const Sexp, in_test: bool) Error!void {
    // After `matches`, a catch-all is reported as the test it makes
    // (`testCatchAll`).
    for (alts) |alt| {
        if (!in_test and lowering.isCatchAll(self.ctx, alt)) {
            try self.errAt(alt, "`{s}` matches every value, so the other alternatives never matter; give it an arm of its own", .{self.text(alt)});
            try poisonBinding(self, alt);
        }
    }
    // Each alternative's names, against the first's.
    const first = alts[0];
    for (alts[1..]) |alt| {
        if (try nameMissing(self, first, alt)) |name| return rejectAltNames(self, alts, first, alt, name);
        if (try nameMissing(self, alt, first)) |name| return rejectAltNames(self, alts, alt, first, name);
    }
}

/// Alternatives of an error, or of anything but an enum, bind no
/// names: each error's fields are read through its own set.
pub fn plainAlternatives(self: *Checker, alts: []const Sexp) Error!void {
    for (alts) |alt| for (altNames(alt)) |bound| {
        const b = sema.bindingName(bound);
        if (b != .src or std.mem.eql(u8, self.text(b), "_") or sema.patternConst(self.ctx, b) != null) continue;
        try self.errAt(b, "alternatives of an error bind no names: write `_`, or give each alternative an arm of its own", .{});
        try poisonBinding(self, b);
        return;
    };
}

/// A name alternative `has` binds that `lacks` does not.
pub fn nameMissing(self: *Checker, has: Sexp, lacks: Sexp) Error!?Sexp {
    for (altNames(has)) |bound| {
        const b = sema.bindingName(bound);
        if (b != .src or std.mem.eql(u8, self.text(b), "_") or sema.patternConst(self.ctx, b) != null) continue;
        const name = self.text(b);
        const found = for (altNames(lacks)) |o| {
            const n = sema.bindingName(o);
            if (n == .src and std.mem.eql(u8, self.text(n), name)) break true;
        } else false;
        if (!found) return b;
    }
    return null;
}

pub fn rejectAltNames(self: *Checker, alts: []const Sexp, has: Sexp, lacks: Sexp, name: Sexp) Error!void {
    try self.errAt(lacks, "`{s}` is bound by `{s}` but not by `{s}`: every alternative must bind the same names", .{ self.text(name), try ViewCheck.plainText(self, has), try ViewCheck.plainText(self, lacks) });
    for (alts) |alt| for (altNames(alt)) |b| try poisonBinding(self, sema.bindingName(b));
}

/// The names a variant alternative binds, `_` aside, as written.
pub fn altNames(alt: Sexp) []const Sexp {
    if (!alt.isKind(.variant_pattern)) return &.{};
    return ir.VariantPattern.bindings(alt);
}

/// Alternatives that bind a name bind it with one type: the field
/// each binds is of the same type in every one.
pub fn checkAlternativeTypes(self: *Checker, alts: []const Sexp) Error!void {
    // Alternatives of one variant, which test its optional fields
    // apart, bind each name to one field: emit reads a binding by the
    // variant the value holds.
    for (alts, 0..) |alt, i| for (alts[i + 1 ..]) |other| {
        if (!alt.isKind(.variant_pattern) or !other.isKind(.variant_pattern)) continue;
        if (!std.mem.eql(u8, self.text(rig.variantPatternName(alt)), self.text(rig.variantPatternName(other)))) continue;
        const fields = self.ctx.payloadBindings(alt) orelse continue;
        const others = self.ctx.payloadBindings(other) orelse continue;
        for (fields, 0..) |b, at| {
            if (b != .src or std.mem.eql(u8, self.text(b), "_")) continue;
            for (others, 0..) |o, at_other| {
                if (at_other == at or o != .src or !std.mem.eql(u8, self.text(o), self.text(b))) continue;
                const set = self.ctx.typeOf(alt) orelse continue;
                const v = (try sema.lookupVariant(self.ctx, set, self.text(rig.variantPatternName(alt)))) orelse continue;
                try self.errAt(o, "`{s}` is field `{s}` in `{s}` and field `{s}` in `{s}`: alternatives of one variant bind each name to one field", .{ self.text(b), v.payload[at].name, try ViewCheck.plainText(self, alt), v.payload[at_other].name, try ViewCheck.plainText(self, other) });
                try poisonBinding(self, b);
                return;
            }
        }
    };
    const first = for (alts) |alt| {
        if (alt.isKind(.variant_pattern) and self.ctx.payloadBindings(alt) != null) break alt;
    } else return;
    for (self.ctx.payloadBindings(first).?) |b| {
        if (b != .src or std.mem.eql(u8, self.text(b), "_")) continue;
        const ty = self.ctx.payloadFieldOf(b) orelse continue;
        for (alts) |alt| {
            if (alt.list.id == first.list.id or !alt.isKind(.variant_pattern)) continue;
            for (self.ctx.payloadBindings(alt) orelse continue) |o| {
                if (o != .src or !std.mem.eql(u8, self.text(o), self.text(b))) continue;
                const other = self.ctx.payloadFieldOf(o) orelse continue;
                if (other == ty) continue;
                try self.errAt(o, "`{s}` is {s} `{s}` in `{s}` and {s} `{s}` in `{s}`: alternatives bind each name with one type", .{ self.text(b), CompatCheck.article(try self.tyName(ty)), try self.tyName(ty), try ViewCheck.plainText(self, first), CompatCheck.article(try self.tyName(other)), try self.tyName(other), try ViewCheck.plainText(self, alt) });
                try poisonBinding(self, b);
                return;
            }
        }
    }
}

/// Give a rejected pattern binding no type, so its uses report
/// nothing more. A module constant a pattern names (`.circle(K)`) binds
/// nothing, and keeps its type.
pub fn poisonBinding(self: *Checker, b: Sexp) Error!void {
    const sym = self.ctx.symbolOf(b) orelse return;
    if (sema.isModuleConst(self.ctx, sym)) return;
    (try self.ctx.symbolMut(sym)).ty = self.t().invalid_id;
}

/// Whether the arms so far match every value of the scrutinee type.
pub fn coversAll(self: *Checker, cov: *Checker.MatchCoverage, scrutinee: TypeId) bool {
    const ty = sema.unwrapViews(self.ctx, scrutinee);
    if (cov.variant_total) |total| return cov.variants.count() >= total and cov.open_whole >= cov.open_sets;
    if (cov.lens.items.len > 0) if (sliceLens(self, ty)) |all| return cov.uncoveredLen(all[0], all[1]) == null;
    switch (self.ctx.types.get(ty)) {
        .bool => return cov.bools[0] and cov.bools[1],
        .int, .int_literal => {
            const bounds = sema.intRange(if (self.ctx.types.get(ty) == .int) self.ctx.types.get(ty).int else .{});
            var next = bounds.min;
            const max = bounds.max;
            for (cov.ints.items) |iv| {
                if (iv[0] > next) return false;
                if (iv[1] >= next) next = iv[1] + 1;
                if (next > max) return true;
            }
            return false;
        },
        else => return false,
    }
}

/// A `match` whose arms miss some values: the error names what they
/// miss, the first few variants or the least integer.
/// `match_node`: the `match` (not a `matches`), whose last arm an open
/// set's error points at; with `statement`, its value goes nowhere, and
/// the `_` arm it needs is exactly `_ => pass`.
pub fn notExhaustive(self: *Checker, cov: *const Checker.MatchCoverage, scrutinee: TypeId, pos: u32, match_node: Sexp, statement: bool) Error!void {
    const ty = sema.unwrapViews(self.ctx, scrutinee);
    const fix = "add an arm for it, or `_ =>` for the rest";
    if (CompatCheck.isText(self.ctx, ty)) return self.err(pos, "`match` on text is not exhaustive without `_ =>`: no set of strings covers every text", .{});
    if (cov.lens.items.len > 0) if (sliceLens(self, ty)) |all| if (cov.uncoveredLen(all[0], all[1])) |n| {
        return self.err(pos, "`match` on `{s}` is not exhaustive: it misses length {d}; add an arm for it, or `_ =>` for the rest", .{ try self.tyName(scrutinee), n });
    };
    if (sema.nominalDecl(self.ctx, ty)) |decl| if (decl.symbol().fields) |fields| {
        var missing: std.ArrayList(u8) = .empty;
        const a = self.ctx.arena.allocator();
        var count: usize = 0;
        for (fields) |f| {
            if (!f.is_variant or cov.variants.contains(f.name)) continue;
            count += 1;
            if (count > 4) continue;
            if (count > 1) try missing.appendSlice(a, ", ");
            // Part of a variant: values its arms miss.
            if (cov.parts.get(f.name)) |parts| {
                const whole = try a.alloc(sema.PayloadTest, parts.items[0].len);
                @memset(whole, .any);
                try missing.print(a, "`{s}`", .{try cubeText(self, ty, f.name, uncoveredCube(parts.items, whole).?)});
                continue;
            }
            const why: []const u8 = if (cov.testedVariant(f.name)) " (its arm tests a field's value)" else if (cov.guarded.contains(f.name)) " (its arm has a guard)" else "";
            try missing.print(a, "`.{s}`{s}", .{ f.name, why });
        }
        if (count > 4) try missing.print(a, ", and {d} more", .{count - 4});
        if (count > 0) return self.err(pos, "`match` is not exhaustive: it misses {s}; {s}", .{ missing.items, if (count > 1) "add an arm for each, or `_ =>` for the rest" else fix });
    };
    if (cov.open_whole < cov.open_sets) if (try sema.openSetOf(self.ctx, ty, self.ctx.arena.allocator())) |open| {
        const set = try self.tyName(try open.typeIn(self.ctx));
        const a = self.ctx.arena.allocator();
        const why = if (sema.isErrorUnion(self.ctx, ty)) try a.print("it joins `{s}`, an open error set, which may gain members", .{set}) else try a.print("`{s}` is an open error set, which may gain members", .{set});
        // A match whose value goes nowhere keeps its meaning with a
        // `_` arm that does nothing, which none of today's members
        // reach: the fix adds it. Elsewhere the writer chooses its value.
        const arms: []const Sexp = if (match_node != .nil) ir.Match.arms(match_node) else &.{};
        if (statement and arms.len > 0) {
            const row = comptime fixits.byId("match.open.pass");
            const last = arms[arms.len - 1];
            const start = self.startOf(last);
            const line_start = if (std.mem.lastIndexOfScalar(u8, self.ctx.source[0..start], '\n')) |nl| nl + 1 else 0;
            const indent = self.ctx.source[line_start..start];
            const edit: diag.Edit = .{ .start = self.ctx.span(last).end, .end = self.ctx.span(last).end, .text = try a.print("\n{s}_ => pass", .{indent}) };
            return self.ctx.errAtEdits(last, row, &.{edit}, "`match` on `{s}` is not exhaustive: {s}; add `_ => pass`", .{ try self.tyName(ty), why });
        }
        const row = comptime fixits.byId("match.open");
        return self.ctx.errFix(if (arms.len > 0) self.startOf(arms[arms.len - 1]) else pos, row, "`match` on `{s}` is not exhaustive: {s}{s}", .{ try self.tyName(ty), why, row.says });
    };
    switch (self.ctx.types.get(ty)) {
        .bool => return self.err(pos, "`match` is not exhaustive: it misses {s}; {s}", .{ if (cov.bools[0]) "`true`" else if (cov.bools[1]) "`false`" else "`true` and `false`", fix }),
        .int, .int_literal => {
            // The least value missed that is not negative, else the
            // greatest negative one.
            const bounds = sema.intRange(if (self.ctx.types.get(ty) == .int) self.ctx.types.get(ty).int else .{});
            var next: Wide = @max(bounds.min, 0);
            for (cov.ints.items) |iv| {
                if (iv[0] > next) break;
                if (iv[1] >= next) next = iv[1] + 1;
            }
            if (next > bounds.max) {
                next = -1;
                var i = cov.ints.items.len;
                while (i > 0) : (i -= 1) {
                    const iv = cov.ints.items[i - 1];
                    if (iv[1] < next) break;
                    if (iv[0] <= next) next = iv[0] - 1;
                }
            }
            return self.err(pos, "`match` on `{s}` is not exhaustive: it misses `{d}`; {s}", .{ try self.tyName(scrutinee), next, fix });
        },
        .symbol => return self.err(pos, "`match` on a `Symbol` is not exhaustive without `_ =>`: a symbol's values are every symbol the program writes", .{}),
        else => return self.err(pos, "`match` on `{s}` is not exhaustive; add `_ =>` for the values its arms miss", .{try self.tyName(ty)}),
    }
}

/// Record an integer interval a pattern matches; it may not overlap
/// an earlier one. It joins an interval it touches, so a run of
/// values is one interval and `coversAll` reads past it at once.
pub fn coverInts(self: *Checker, cov: *Checker.MatchCoverage, lo: Wide, hi: Wide, pos: u32) Error!void {
    if (cov.overlapsInts(lo, hi)) return self.err(pos, "this pattern overlaps an earlier arm", .{});
    const ints = &cov.ints;
    const at = Checker.MatchCoverage.intsAfter(ints.items, lo);
    const joins_next = at < ints.items.len and ints.items[at][0] == hi + 1;
    if (at > 0 and ints.items[at - 1][1] + 1 == lo) {
        const prev = &ints.items[at - 1];
        prev[1] = if (joins_next) ints.items[at][1] else hi;
        if (joins_next) _ = ints.orderedRemove(at);
    } else if (joins_next) {
        ints.items[at][0] = lo;
    } else try ints.insert(self.ctx.allocator, at, .{ lo, hi });
}

pub fn checkPattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage, mode: tc.MatchMode) Error!void {
    switch (pattern) {
        .src => {
            const name = self.text(pattern);
            if (sema.isStringLiteralText(name)) {
                if (CompatCheck.isU8(self.ctx, sema.unwrapViews(self.ctx, scrutinee))) return checkBytePattern(self, pattern, scrutinee, cov);
                return checkTextPattern(self, pattern, scrutinee, cov);
            }
            if (CompatCheck.isLiteralText(name)) {
                try ViewCheck.checkExpr(self, pattern, valueSubject(self, scrutinee));
                if (std.mem.eql(u8, name, "true") or std.mem.eql(u8, name, "false")) {
                    const i: usize = if (name[0] == 't') 1 else 0;
                    if (cov.hasBool(i)) try self.errAt(pattern, "this pattern overlaps an earlier arm", .{});
                    cov.bools[i] = true;
                } else if (ExprCheck.constInt(self, pattern)) |v| try coverInts(self, cov, v, v, pattern.src.pos);
                return;
            }
            if (sema.patternConst(self.ctx, pattern)) |c| return BuiltinCheck.checkConstPattern(self, pattern, try synthExpr(self, pattern), scrutinee, cov, c);
            cov.has_default = true;
            if (resolve.leafBinds(self.ctx.source, pattern)) {
                if (self.ctx.symbolOf(pattern)) |sym| {
                    // A binding that is no plain data of a copy of the
                    // subject, or captured as a copy, is usable in its
                    // arm only.
                    const ty = try bindMatchView(self, pattern, mode, scrutinee, .whole);
                    const copied = self.expect.arm_local or (mode == .read and !lowering.catchAllCaptured(self.ctx, pattern, self.expect.matching));
                    if (copied and mode == .read and sema.copies(self.ctx, sema.unwrapViews(self.ctx, scrutinee)) != .yes) (try self.ctx.symbolMut(sym)).flags.arm_view = true;
                    try self.ctx.recordType(pattern, ty);
                }
            }
        },
        .list => {
            const h = pattern.kind() orelse return;
            switch (h) {
                .enum_lit => {
                    const name = ir.EnumLit.name(pattern);
                    // Against any error, `.name` is the member of the
                    // one error set that has it.
                    if (sema.isErrorUnion(self.ctx, sema.unwrapViews(self.ctx, scrutinee))) {
                        const union_ty = sema.unwrapViews(self.ctx, scrutinee);
                        const set = try BuiltinCheck.unionMemberSet(self, union_ty, name);
                        try self.ctx.recordType(pattern, set);
                        if (self.isPoison(set)) {
                            cov.rejected = true;
                            return;
                        }
                        return recordCovered(self, try BuiltinCheck.errorArmKey(self, union_ty, set, self.text(name)), null, self.startOf(pattern), cov);
                    }
                    if (sema.unwrapViews(self.ctx, scrutinee) == self.t().any_error_id) {
                        const set = try BuiltinCheck.resolveErrorName(self, name);
                        try self.ctx.recordType(pattern, set);
                        if (!self.isPoison(set)) try recordCovered(self, try BuiltinCheck.errorArmKey(self, self.t().any_error_id, set, try memberWord(self, set, self.text(name))), null, self.startOf(pattern), cov);
                        return;
                    }
                    const variant = if (self.isPoison(scrutinee)) null else try sema.lookupVariant(self.ctx, scrutinee, self.text(name));
                    if (!self.isPoison(scrutinee) and variant == null) {
                        try reportMissingVariant(self, scrutinee, self.text(name), srcPos(name, 0));
                    }
                    try self.ctx.recordType(pattern, scrutinee);
                    try recordCovered(self, if (self.isPoison(scrutinee)) self.text(name) else try memberWord(self, scrutinee, self.text(name)), null, self.startOf(pattern), cov);
                    if (variant) |v| try recordUnnamed(self, pattern, null, null, v.payload);
                },
                // `:name`: one value of the program's symbols, which
                // no set of arms covers.
                .symbol => {
                    try ViewCheck.checkExpr(self, pattern, scrutinee);
                    const key = try std.fmt.allocPrint(self.ctx.arena.allocator(), ":{s}", .{self.text(ir.Symbol.name(pattern))});
                    if (cov.variantAt(key)) |first| {
                        try self.err(self.startOf(pattern), "duplicate arm for symbol `{s}`", .{key});
                        try self.note(first, "first arm here", .{});
                    } else try cov.variants.put(self.ctx.allocator, key, self.startOf(pattern));
                },
                .member => try BuiltinCheck.checkQualifiedPattern(self, pattern, scrutinee, cov),
                .variant_pattern => try checkVariantPattern(self, pattern, scrutinee, cov, mode),
                .range_pattern => try checkRangePattern(self, pattern, scrutinee, cov),
                .slice_pattern => try checkSlicePattern(self, pattern, scrutinee, cov, mode),
                .set_pattern => try BuiltinCheck.checkSetPattern(self, pattern, scrutinee, cov),
                else => {
                    try ViewCheck.checkExpr(self, pattern, valueSubject(self, scrutinee));
                    if (ExprCheck.constInt(self, pattern)) |v| try coverInts(self, cov, v, v, self.startOf(pattern));
                },
            }
        },
        else => {},
    }
}

/// The type a literal or range pattern is checked against: a read view
/// of a value that copies (`?Int`, `?Bool`) reads as the value it views
/// (SPEC "Views": an operator reads a view of a number as the value), as
/// a string pattern reads a `?String` (`checkTextPattern`) and a constant
/// pattern any view (`BuiltinCheck.checkConstPattern`). Matching only
/// compares the value; nothing is kept.
pub fn valueSubject(self: *Checker, scrutinee: TypeId) TypeId {
    return switch (self.ctx.types.get(scrutinee)) {
        .read_view => |inner| if (sema.copies(self.ctx, inner) == .yes) inner else scrutinee,
        else => scrutinee,
    };
}

/// The length a slice pattern with a rest covers up to: no end.
pub const max_slice_len: Wide = std.math.maxInt(u64);

/// Whether `pattern` is a slice pattern, or alternatives of one.
pub fn isSliceTest(pattern: Sexp) bool {
    if (pattern.isKind(.slice_pattern)) return true;
    if (pattern.isKind(.alt_pattern)) for (ir.AltPattern.alts(pattern)) |alt| if (alt.isKind(.slice_pattern)) return true;
    return false;
}

/// The lengths a value of type `ty` (views unwrapped) may have, for
/// slice patterns: an array's one length, or every length; null for a
/// type no slice pattern matches. An array whose length a compile-time
/// parameter gives may have any.
pub fn sliceLens(self: *Checker, ty: TypeId) ?[2]Wide {
    if (sema.slicePatternElem(self.ctx, ty) == null) return null;
    return switch (self.ctx.types.get(ty)) {
        .array => |a| if (sema.arrayLen(self.ctx, a)) |n| .{ n, n } else .{ 0, max_slice_len },
        else => .{ 0, max_slice_len },
    };
}

/// A `match` with a slice pattern reads a slice, an array, or a List
/// where it stands: any other subject, and one the match would take,
/// is rejected (reported). Returns whether it was.
pub fn sliceSubjectRejected(self: *Checker, subject: Sexp, scrutinee: TypeId, mode: tc.MatchMode) Error!bool {
    const shown = try ViewCheck.plainText(self, CompatCheck.stripSigil(subject));
    if (sema.slicePatternElem(self.ctx, scrutinee) == null) {
        const ty = try self.tyName(scrutinee);
        const text = if (CompatCheck.isText(self.ctx, sema.unwrapViews(self.ctx, scrutinee))) "; text is matched by strings" else "";
        try self.errAt(subject, "a slice pattern matches a slice, an array, or a List, and `{s}` is {s} `{s}`{s}", .{ shown, CompatCheck.article(ty), ty, text });
        return true;
    }
    if (mode == .consume) {
        if (subject.isKind(.move)) {
            try self.errAt(subject, "`match <{s}` would take the elements out of `{s}`, which a slice pattern does not: take what you need with `!{s}.pop()`, or match `?{s}` to read them", .{ shown, shown, shown, shown });
        } else try self.errAt(subject, "a slice pattern reads its subject where it stands, and `{s}` makes a value the match would take: bind it to a name first, and match that", .{shown});
        return true;
    }
    return false;
}

/// Alternatives of slice patterns bind no names: each would read its
/// elements at indexes of its own.
pub fn sliceAlternatives(self: *Checker, alts: []const Sexp) Error!void {
    if (!isSliceTest(alts[0]) and for (alts) |alt| {
        if (alt.isKind(.slice_pattern)) break false;
    } else true) return;
    for (alts) |alt| if (alt.isKind(.slice_pattern)) for (ir.SlicePattern.elems(alt)) |e| {
        const b = rig.sliceBinding(e);
        if (b != .src or std.mem.eql(u8, self.text(b), "_")) continue;
        try self.errAt(b, "alternatives of slice patterns bind no names: write `_`, or give each alternative an arm of its own", .{});
        for (alts) |a| if (a.isKind(.slice_pattern)) for (ir.SlicePattern.elems(a)) |x| try poisonBinding(self, rig.sliceBinding(x));
        return;
    };
}

/// `[first, ..rest]`: a slice, an array, or a List of the elements it
/// names, or at least that many with a rest. Each name binds an element
/// as a `match` binds a payload field (`bindMatchView`): a copy of plain
/// data or a read view, a write view under `match !xs`; the rest binds a
/// `[]T`, or a `![]T` under `match !xs`. Under `match !xs` the pattern
/// binds one name: a write view of an element covers its whole subject
/// (docs/CORE.md, sentence 5). Its lengths, after earlier arms', are its
/// coverage.
pub fn checkSlicePattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage, mode: tc.MatchMode) Error!void {
    const elems = ir.SlicePattern.elems(pattern);
    const elem_ty = if (self.isPoison(scrutinee)) null else sema.slicePatternElem(self.ctx, scrutinee);
    const elem = elem_ty orelse {
        // A subject of another type is reported at the subject; a
        // literal or variant subject is checked against it there.
        cov.rejected = true;
        for (elems) |e| try poisonBinding(self, rig.sliceBinding(e));
        return;
    };
    try self.ctx.recordType(pattern, sema.unwrapViews(self.ctx, scrutinee));
    // A match that writes: `match !xs`, or a subject that makes a write
    // view (`match !xs if c else !ys`), whose bindings write as `!xs`'s.
    const writes = try matchReach(self, mode) == .written;
    var bound: ?Sexp = null;
    var rejected = false;
    for (elems) |e| {
        const b = rig.sliceBinding(e);
        if (b != .src or std.mem.eql(u8, self.text(b), "_") or self.ctx.symbolOf(b) == null) continue;
        if (writes) {
            if (bound) |first| {
                if (!rejected) try oneWriteBinding(self, first, b, mode);
                rejected = true;
            }
            bound = b;
        }
        // The rest is a `[]T`, or in a match that writes a `![]T`.
        const rest_ty = if (e.isKind(.rest_pattern)) try self.ctx.intern(.{ .slice = .{ .elem = elem } }) else null;
        const reached = if (rest_ty) |r| (if (writes) try self.ctx.intern(.{ .write_view = r }) else r) else elem;
        const ty = try bindMatchView(self, b, mode, reached, if (rest_ty != null) .rest else .part);
        try self.ctx.recordType(b, ty);
        // A binding that views a copy of the subject is usable in its
        // arm only.
        const views = sema.isReadOrWriteView(self.ctx, ty) or self.ctx.types.get(ty) == .slice;
        if (self.expect.arm_local and mode == .read and views) if (self.ctx.symbolOf(b)) |sym| {
            (try self.ctx.symbolMut(sym)).flags.arm_view = true;
        };
    }
    if (rejected) for (elems) |e| try poisonBinding(self, rig.sliceBinding(e));
    // The lengths it matches: as many as its elements, or at least as
    // many with a rest.
    const named: Wide = @intCast(elems.len - @intFromBool(rig.sliceRest(pattern) != null));
    var lo = named;
    var hi: Wide = if (rig.sliceRest(pattern) != null) max_slice_len else named;
    // A generic `[n]T`'s length is any, as a slice's: an arm that one
    // instance never reaches is no error, as `_` is none
    // (`genericLenCovered`).
    const all = sliceLens(self, sema.unwrapViews(self.ctx, scrutinee)).?;
    // After arms that cover every value, `checkMatchIn` says so.
    const defaulted = cov.has_default or (cov.before != null and cov.before.?.has_default);
    if (defaulted or cov.uncoveredLen(all[0], all[1]) == null) return;
    const never = if (cov.in_alts) "this alternative never matches" else "this arm never runs";
    if (all[1] < lo or all[0] > hi) {
        return self.errAt(pattern, "{s}: `{s}` has {d} elements", .{ never, try self.tyName(sema.unwrapViews(self.ctx, scrutinee)), all[0] });
    }
    lo = @max(lo, all[0]);
    hi = @min(hi, all[1]);
    // Alternatives match different lengths, as they match different
    // values.
    for (cov.lens.items[cov.arm_lens..]) |iv| if (iv[0] <= hi and iv[1] >= lo) {
        return self.errAt(pattern, "this alternative matches lengths an earlier one does: alternatives match different values", .{});
    };
    if (cov.uncoveredLen(lo, hi) == null) return self.errAt(pattern, "{s}: the arms before it cover every length it matches", .{never});
    try cov.lens.append(self.ctx.allocator, .{ lo, hi });
}

/// `first` and `b` are two bindings of a slice pattern of a match that
/// writes: one write view covers its subject whole (docs/CORE.md,
/// sentence 5), so the pattern binds one.
fn oneWriteBinding(self: *Checker, first: Sexp, b: Sexp, mode: tc.MatchMode) Error!void {
    const subject = CompatCheck.stripSigil(ir.Match.subject(self.expect.matching));
    const fix = "which one write view covers whole; bind one, and match again for the other";
    if (mode == .write) {
        const s = try ViewCheck.plainText(self, subject);
        return self.errAt(b, "under `match !{s}` a slice pattern binds one name: `{s}` and `{s}` would both write `{s}`, " ++ fix, .{ s, self.text(first), self.text(b), s });
    }
    try self.errAt(b, "the subject is a write view, so a slice pattern binds one name: `{s}` and `{s}` would both write what it views, " ++ fix, .{ self.text(first), self.text(b) });
}

/// Whether the arms of a match on an array of a generic length `[n]T`
/// cover it at each instance, checked where each is made: the lengths
/// they match, a `Requirement.matched_len` on `n`. False for any other
/// subject, and when the arms cover every length.
fn genericLenCovered(self: *Checker, cov: *const Checker.MatchCoverage, scrutinee: TypeId) Error!bool {
    if (cov.lens.items.len == 0 or cov.has_default or cov.rejected) return false;
    const ty = sema.unwrapViews(self.ctx, scrutinee);
    const arr = switch (self.ctx.types.get(ty)) {
        .array => |a| a,
        else => return false,
    };
    const n = switch (self.ctx.types.get(arr.len)) {
        .ct_param => |p| p,
        else => return false,
    };
    if (!self.ctx.owns(n)) return false;
    const lens = try self.ctx.arena.allocator().dupe([2]Wide, cov.lens.items);
    try ExprCheck.require(self, self.ctx.localSym(n), .{ .matched_len = lens }, self.startOf(ir.Match.subject(self.expect.matching)), "a slice pattern");
    return true;
}

/// A string as a pattern matches text with the same bytes: the
/// subject is a `String`, a `?String`, or a `Static`. No set of
/// strings covers every text, so the match needs `_`; a string an
/// earlier arm matches, however it is written, is reported.
/// A string pattern against a `U8` is its byte (`byteString`).
pub fn checkBytePattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage) Error!void {
    const ty = sema.unwrapViews(self.ctx, scrutinee);
    try ViewCheck.checkExpr(self, pattern, ty);
    if (self.isPoison(self.ctx.typeOf(pattern) orelse self.t().invalid_id)) {
        cov.rejected = true;
        return;
    }
    const bytes = CompatCheck.textLiteralBytes(self.ctx.arena.allocator(), self.text(pattern)) orelse return;
    try coverInts(self, cov, bytes[0], bytes[0], pattern.src.pos);
}

pub fn checkTextPattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage) Error!void {
    try self.ctx.recordType(pattern, self.t().static_id);
    const mark = self.ctx.diagnostics.items.len;
    try ExprCheck.checkEscapes(self, pattern);
    const subject = sema.unwrapViews(self.ctx, scrutinee);
    if (self.isPoison(subject)) return;
    if (!CompatCheck.isText(self.ctx, subject)) {
        try self.errAt(pattern, "`{s}` is a string, which matches text: a `String`, a `?String`, or a `Static`; the subject is `{s}`", .{ self.text(pattern), try self.tyName(scrutinee) });
        cov.rejected = true;
        return;
    }
    if (self.ctx.diagnostics.items.len > mark) return;
    const bytes = CompatCheck.textLiteralBytes(self.ctx.arena.allocator(), self.text(pattern)) orelse return;
    const key = try std.fmt.allocPrint(self.ctx.arena.allocator(), "\"{s}", .{bytes});
    if (cov.variantAt(key)) |first| {
        try self.errAt(pattern, "duplicate arm for `{s}`: an earlier arm matches the same text", .{self.text(pattern)});
        try self.note(first, "first arm here", .{});
    } else try cov.variants.put(self.ctx.allocator, key, self.startOf(pattern));
}

/// `lo..hi` matches `lo` up to, not including, `hi`, like every range.
/// Both bounds are constant integers; `hi` may be one past the
/// scrutinee type's largest value, so a range can reach it.
pub fn checkRangePattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage) Error!void {
    const lo_node = ir.RangePattern.lo(pattern);
    const pos = self.startOf(lo_node);
    try ViewCheck.checkExpr(self, lo_node, valueSubject(self, scrutinee));
    const hi_node = ir.RangePattern.hi(pattern);
    // A half-open range's end may be one past the largest value; an
    // inclusive one's is a value.
    const inclusive = rig.isInclusive(pattern);
    const hi_literal = !inclusive and CompatCheck.isIntLiteralNode(self.ctx.source, hi_node);
    const st = self.ctx.types.get(sema.unwrapViews(self.ctx, scrutinee));
    if (hi_literal and (st == .int or st == .int_literal)) {
        // Record the bound's type without the fit check a value gets.
        const bound_ty = if (st == .int) sema.unwrapViews(self.ctx, scrutinee) else self.t().int_id;
        try self.ctx.recordType(hi_node, bound_ty);
        if (hi_node.isKind(.neg)) try self.ctx.recordType(ir.Neg.operand(hi_node), bound_ty);
    } else try ViewCheck.checkExpr(self, hi_node, valueSubject(self, scrutinee));
    if (self.isPoison(scrutinee)) return;
    // A bound already reported (a string of more than one byte).
    for ([2]Sexp{ lo_node, hi_node }) |b| if (self.isPoison(self.ctx.typeOf(b) orelse self.t().int_id)) return;
    const lo = ExprCheck.constInt(self, lo_node);
    const hi = ExprCheck.constInt(self, hi_node);
    if (lo == null or hi == null) {
        if (try self.perTarget(pattern, "the bounds of a range pattern")) return;
        try self.err(pos, "the bounds of a range pattern must be constant integers", .{});
        return;
    }
    if (inclusive) {
        if (lo.? > hi.?) {
            try self.err(pos, "empty range `{d}..={d}`: a range pattern `lo..=hi` matches from its start through its end", .{ lo.?, hi.? });
            return;
        }
        return coverInts(self, cov, lo.?, hi.?, pos);
    }
    if (st == .int) {
        const b = sema.intRange(st.int);
        if (hi.? > b.max + 1 or hi.? <= b.min) {
            try self.errAt(hi_node, "the end of range `{d}..{d}` does not fit `{s}`; it may be at most {d}, one past the largest value", .{ lo.?, hi.?, try self.tyName(scrutinee), b.max + 1 });
            return;
        }
    }
    if (lo.? >= hi.?) {
        try self.err(pos, "empty range `{d}..{d}`: a range pattern matches from its start up to, not including, its end", .{ lo.?, hi.? });
        return;
    }
    try coverInts(self, cov, lo.?, hi.? - 1, pos);
}

/// Record that an alternative at `pos` matches the values `cube`
/// tests of key `name` (null: every value of it). It may match no
/// value an earlier alternative of its arm does, and some value no
/// earlier arm covers.
pub fn recordCovered(self: *Checker, name: []const u8, cube: ?Checker.Cube, pos: u32, cov: *Checker.MatchCoverage) Error!void {
    const a = self.ctx.arena.allocator();
    if (try altOverlaps(self, .{ .name = name, .cube = cube, .pos = pos }, cov)) return;
    try cov.arm_alts.append(self.ctx.allocator, .{ .name = name, .cube = cube, .pos = pos });
    var parts: std.ArrayList(Checker.Cube) = .empty;
    try cov.partsOf(name, a, &parts);
    if (cov.variantAt(name)) |first| {
        if (cube == null and parts.items.len == 0) {
            try self.err(pos, "duplicate arm for variant `{s}`", .{name});
            return self.note(first, "first arm here", .{});
        }
        return self.err(pos, "this arm never runs: the arms before it cover every value of `{s}`", .{try cubeOrName(self, cov.subject, name, cube)});
    }
    if (parts.items.len > 0) {
        const whole = try a.alloc(sema.PayloadTest, parts.items[0].len);
        if (cube) |c| @memcpy(whole, c) else @memset(whole, .any);
        if (cubeCovered(parts.items, whole)) return self.err(pos, "this arm never runs: the arms before it cover every value of `{s}`", .{try cubeOrName(self, cov.subject, name, cube)});
    }
    const c = cube orelse return cov.variants.put(self.ctx.allocator, name, pos);
    const got = try cov.parts.getOrPut(self.ctx.allocator, name);
    if (!got.found_existing) got.value_ptr.* = .empty;
    try got.value_ptr.append(self.ctx.allocator, c);
    // The parts may now cover the whole variant.
    try parts.append(a, c);
    const whole = try a.alloc(sema.PayloadTest, c.len);
    @memset(whole, .any);
    if (cubeCovered(parts.items, whole)) try cov.variants.put(self.ctx.allocator, name, pos);
}

/// Whether alternative `this` of the arm being checked matches a value
/// an earlier alternative of its arm does (reported). Two that test a
/// field's value apart match different values; where the values are not
/// integers, only the same value written the same way is known to meet.
fn altOverlaps(self: *Checker, this: Checker.ArmAlt, cov: *Checker.MatchCoverage) Error!bool {
    const a = self.ctx.arena.allocator();
    for (cov.arm_alts.items) |alt| {
        if (!std.mem.eql(u8, alt.name, this.name)) continue;
        if (alt.cube != null and this.cube != null and !cubesMeet(alt.cube.?, this.cube.?)) continue;
        if (!valuesMeet(self, alt.values, this.values)) continue;
        if (alt.values.len > 0 or this.values.len > 0) {
            try self.err(this.pos, "this alternative matches values an earlier one does: `{s}` and `{s}` match some of the same values; alternatives match different values", .{ try altText(self, alt, cov), try altText(self, this, cov) });
        } else if (alt.cube == null and this.cube == null) {
            try self.err(this.pos, "duplicate arm for variant `{s}`", .{this.name});
            try self.note(alt.pos, "first arm here", .{});
        } else try self.err(this.pos, "this alternative matches values an earlier one does: `{s}` and `{s}` both match `{s}`; alternatives match different values", .{ try cubeOrName(self, cov.subject, this.name, alt.cube), try cubeOrName(self, cov.subject, this.name, this.cube), try cubeText(self, cov.subject, this.name, try meetOf(a, alt.cube, this.cube, fieldCount(self, this.cube, alt.cube))) });
        return true;
    }
    return false;
}

/// Alternative `alt` as the messages about it write it.
fn altText(self: *Checker, alt: Checker.ArmAlt, cov: *const Checker.MatchCoverage) Error![]const u8 {
    if (alt.node != .nil) return ViewCheck.plainText(self, alt.node);
    return cubeOrName(self, cov.subject, alt.name, alt.cube);
}

/// Whether some value holds both payload value tests `a` and `b`
/// (`SemContext.payloadValues`; empty for none): on every field both
/// test, the values may be equal.
fn valuesMeet(self: *Checker, a: []const Sexp, b: []const Sexp) bool {
    if (a.len == 0 or b.len == 0) return true;
    for (a, b) |x, y| {
        if (x == .nil or y == .nil) continue;
        if (!valueMeets(self, x, y)) return false;
    }
    return true;
}

/// Whether field values `x` and `y` of payload patterns may be equal:
/// integers and ranges by the values they hold, anything else by what
/// it is written as (a string by its bytes, a constant as its value).
fn valueMeets(self: *Checker, x: Sexp, y: Sexp) bool {
    if (valueSpan(self, x)) |sx| if (valueSpan(self, y)) |sy| return sx[0] <= sy[1] and sy[0] <= sx[1];
    const a = self.ctx.arena.allocator();
    const tx = valueText(self, x) catch return true;
    const ty = valueText(self, y) catch return true;
    if (sema.isStringLiteralText(tx) and sema.isStringLiteralText(ty)) {
        const bx = CompatCheck.textLiteralBytes(a, tx) orelse return true;
        const by = CompatCheck.textLiteralBytes(a, ty) orelse return true;
        return std.mem.eql(u8, bx, by);
    }
    return std.mem.eql(u8, tx, ty);
}

/// Payload value `v` as `valueMeets` compares it: a constant's name
/// (`sema.patternConst`) as the literal of its value, `true` or `.red`,
/// anything else as written.
fn valueText(self: *Checker, v: Sexp) Error![]const u8 {
    if (sema.patternConst(self.ctx, v)) |c| if (sema.constScalar(c)) |value| switch (value) {
        .boolean => |b| return if (b) "true" else "false",
        .variant => |name| return std.fmt.allocPrint(self.ctx.arena.allocator(), ".{s}", .{name}),
        .int => {},
    };
    return ViewCheck.plainText(self, v);
}

/// Whether every value tested alternative `inner` matches, `outer`, of
/// the same variant, matches too: `outer` tests no field `inner` leaves
/// open, holds each value `inner` tests there, and its optional fields'
/// tests hold `inner`'s.
fn testedHolds(self: *Checker, outer: Checker.ArmAlt, inner: Checker.ArmAlt) bool {
    if (outer.cube) |oc| {
        const ic = inner.cube orelse return false;
        if (!cubeHolds(oc, ic)) return false;
    }
    if (outer.values.len != inner.values.len) return false;
    for (outer.values, inner.values) |o, i| {
        if (o == .nil) continue;
        if (i == .nil or !valueWithin(self, i, o)) return false;
    }
    return true;
}

/// Whether payload value `inner` holds only values `outer` holds:
/// integers and ranges by the values they hold, anything else by what
/// it is written as (a string by its bytes).
fn valueWithin(self: *Checker, inner: Sexp, outer: Sexp) bool {
    if (valueSpan(self, inner)) |si| if (valueSpan(self, outer)) |so| return so[0] <= si[0] and si[1] <= so[1];
    if (inner.isKind(.range_pattern) or outer.isKind(.range_pattern)) return false;
    return valueMeets(self, inner, outer);
}

/// The integers payload value `v` holds, inclusive: one, or a range's.
fn valueSpan(self: *Checker, v: Sexp) ?[2]Wide {
    if (v.isKind(.range_pattern)) {
        const lo = ExprCheck.constInt(self, ir.RangePattern.lo(v)) orelse return null;
        const hi = ExprCheck.constInt(self, ir.RangePattern.hi(v)) orelse return null;
        return .{ lo, if (rig.isInclusive(v)) hi else hi - 1 };
    }
    const n = ExprCheck.constInt(self, v) orelse return null;
    return .{ n, n };
}

/// Record alternative `pattern` at `pos` of key `name`, which tests a
/// field's value (`.bad(at: 2)`) as well as the optional fields `cube`
/// tests: it may match no value an earlier alternative of its arm does,
/// nor follow arms that cover every value of its variant it matches,
/// and, as a guarded arm, it covers none of them.
fn recordTested(self: *Checker, name: []const u8, cube: ?Checker.Cube, pattern: Sexp, pos: u32, cov: *Checker.MatchCoverage) Error!void {
    const a = self.ctx.arena.allocator();
    const this: Checker.ArmAlt = .{ .name = name, .cube = cube, .pos = pos, .values = self.ctx.payloadValues(pattern) orelse &.{}, .node = pattern };
    if (try altOverlaps(self, this, cov)) return;
    try cov.arm_alts.append(self.ctx.allocator, this);
    var parts: std.ArrayList(Checker.Cube) = .empty;
    try cov.partsOf(name, a, &parts);
    var covered = cov.variantAt(name) != null;
    if (!covered and parts.items.len > 0) {
        const whole = try a.alloc(sema.PayloadTest, parts.items[0].len);
        if (cube) |c| @memcpy(whole, c) else @memset(whole, .any);
        covered = cubeCovered(parts.items, whole);
    }
    if (covered) return self.err(pos, "this arm never runs: the arms before it cover every value of `{s}`", .{try ViewCheck.plainText(self, pattern)});
    // An earlier arm that tests fields too may match every value this
    // one does.
    var at: ?*const Checker.MatchCoverage = cov;
    while (at) |c| : (at = c.before) for (c.tested.items) |earlier| {
        if (!std.mem.eql(u8, earlier.name, name) or !testedHolds(self, earlier, this)) continue;
        return self.err(pos, "this arm never runs: `{s}` before it matches every value of `{s}`", .{ try ViewCheck.plainText(self, earlier.node), try ViewCheck.plainText(self, pattern) });
    };
    try cov.tested.append(self.ctx.allocator, this);
}

/// The pattern of cube `c` of variant `name`, or `.name` for the whole
/// variant.
pub fn cubeOrName(self: *Checker, subject: TypeId, name: []const u8, c: ?Checker.Cube) Error![]const u8 {
    if (c) |cube| return cubeText(self, subject, name, cube);
    return std.fmt.allocPrint(self.ctx.arena.allocator(), ".{s}", .{name});
}

/// The fields of the variant of cubes `a` and `b`, one of which is known.
pub fn fieldCount(_: *Checker, a: ?Checker.Cube, b: ?Checker.Cube) usize {
    return if (a) |c| c.len else if (b) |c| c.len else 0;
}

/// The values cubes `a` and `b` (null: every value) both hold.
pub fn meetOf(arena: std.mem.Allocator, a: ?Checker.Cube, b: ?Checker.Cube, len: usize) Error!Checker.Cube {
    const out = try arena.alloc(sema.PayloadTest, len);
    @memset(out, .any);
    for ([2]?Checker.Cube{ a, b }) |c| if (c) |cube| for (out, cube) |*o, test_of| {
        if (test_of != .any) o.* = test_of;
    };
    return out;
}

pub fn checkVariantPattern(self: *Checker, pattern: Sexp, scrutinee: TypeId, cov: *Checker.MatchCoverage, mode: tc.MatchMode) Error!void {
    const name = rig.variantPatternName(pattern);
    const vname = self.text(name);
    const vpos = name.src.pos;
    const bindings = ir.VariantPattern.bindings(pattern);
    // The set the member is of: the one its pattern names, or the
    // subject's; where the subject may be of several sets, the one
    // that has it. Recorded as the pattern's type.
    const subject = sema.unwrapViews(self.ctx, scrutinee);
    const several = subject == self.t().any_error_id or sema.isErrorUnion(self.ctx, subject);
    const set = (try variantPatternSet(self, pattern, subject, several)) orelse {
        cov.rejected = true;
        for (bindings) |b| try poisonBinding(self, sema.bindingName(b));
        return;
    };
    try self.ctx.recordType(pattern, set);
    const word = try memberWord(self, set, vname);
    const key = if (several) try BuiltinCheck.errorArmKey(self, subject, set, word) else word;
    const resolved = (try sema.lookupVariant(self.ctx, set, vname)) orelse {
        try recordCovered(self, key, null, vpos, cov);
        try reportMissingVariant(self, scrutinee, vname, vpos);
        for (bindings) |b| try poisonBinding(self, sema.bindingName(b));
        return;
    };
    if (bindsNothing(self, pattern)) {
        try recordCovered(self, key, null, vpos, cov);
        return self.errAt(pattern, "`{s}` binds nothing: write `{s}`", .{ CallCheck.sourceText(self, pattern), patternHead(self, pattern) });
    }
    if (resolved.payload.len == 0) {
        try recordCovered(self, key, null, vpos, cov);
        if (bindings.len > 0) try self.err(vpos, "variant `{s}` has no payload to destructure", .{vname});
        for (bindings) |b| try poisonBinding(self, sema.bindingName(b));
        return;
    }
    const written = (try fieldBindings(self, pattern, resolved.payload, try sema.openSetOf(self.ctx, set, self.ctx.arena.allocator()) != null)) orelse {
        try recordCovered(self, key, null, vpos, cov);
        for (bindings) |b| try poisonBinding(self, sema.bindingName(b));
        return;
    };
    // `r?` binds an optional field's value and `none` tests it holds
    // none: each is recorded as its test, and the binding as the
    // name it binds, or `.nil`.
    var values_ok = true;
    const binds = try payloadValuesOf(self, pattern, try payloadTestsOf(self, pattern, written, resolved.payload), resolved.payload, &values_ok);
    try self.ctx.record(.payload_binds, pattern, binds);
    const tests = self.ctx.payloadTests(pattern);
    // An error's member carries its fields in the error's bytes, read
    // whole: a pattern binds an optional field and does not test it.
    if (tests != null and matchesErrors(self, scrutinee)) {
        for (written) |w| if (w.isKind(.some_pattern) or w.isKind(.none_pattern)) {
            const shown = if (w.isKind(.some_pattern)) self.text(ir.SomePattern.name(w)) else "v";
            const bind = if (std.mem.eql(u8, shown, "_")) "v" else shown;
            try self.errAt(w, "`{s}` tests an optional field of an error, which a pattern cannot: bind it as `{s}`, then test `{s} == none`", .{ try ViewCheck.plainText(self, w), bind, bind });
            break;
        };
        cov.rejected = true;
        for (bindings) |b| try poisonBinding(self, sema.bindingName(b));
        return;
    }
    if (!values_ok) {
        cov.rejected = true;
    } else if (self.ctx.payloadValues(pattern) != null) {
        try recordTested(self, key, tests, pattern, vpos, cov);
    } else try recordCovered(self, key, tests, vpos, cov);
    try recordUnnamed(self, pattern, binds, tests, resolved.payload);
    for (binds, resolved.payload, 0..) |b, f, i| {
        // A field the pattern leaves out is read as a `_` field is.
        if (b == .nil) {
            // Read where the match reads in place when no instance
            // copies it.
            continue;
        }
        // `r?` binds the value inside the optional field.
        const field_ty = if (tests != null and tests.?[i] == .some and self.ctx.types.get(f.ty) == .optional) self.ctx.types.get(f.ty).optional else f.ty;
        // The binding's type follows its access (`bindMatchView`).
        const view = !sema.isReadOrWriteView(self.ctx, field_ty) and self.ctx.types.get(field_ty) != .slice and !self.isPoison(field_ty);
        const ty = try bindMatchView(self, b, mode, field_ty, .part);
        try self.ctx.recordType(b, ty);
        if (!self.isPoison(field_ty)) try self.ctx.record(.payload_fields, b, field_ty);
        if (self.ctx.symbolOf(b)) |sym| {
            // A binding that is no plain data of a copy of the
            // subject is usable in its arm only.
            if (self.expect.arm_local and mode == .read and view and sema.copies(self.ctx, field_ty) != .yes) (try self.ctx.symbolMut(sym)).flags.arm_view = true;
        }
    }
}

/// The fields of its variant that `pattern` gives no name and that may be a
/// task, which the ownership checker asks about where the match takes its
/// value (`Facts.payload_unnamed`).
fn recordUnnamed(self: *Checker, pattern: Sexp, binds: ?[]const Sexp, tests: ?[]const sema.PayloadTest, fields: []const sema.Field) Error!void {
    var tys: []TypeId = &.{};
    for (fields, 0..) |f, i| {
        // `_?` takes the value inside the optional field, as `r?` does.
        const taken = if (tests != null and tests.?[i] == .some and self.ctx.types.get(f.ty) == .optional) self.ctx.types.get(f.ty).optional else f.ty;
        if (self.isPoison(taken) or !sema.mayBeTask(self.ctx, taken)) continue;
        const b: Sexp = if (binds) |bs| bs[i] else .nil;
        if (b == .src and !std.mem.eql(u8, self.text(b), "_")) continue;
        if (tests != null and tests.?[i] == .none) continue;
        if (tys.len == 0) {
            tys = try self.ctx.arena.allocator().alloc(TypeId, fields.len);
            @memset(tys, sema.type_invalid);
        }
        tys[i] = taken;
    }
    if (tys.len > 0) try self.ctx.record(.payload_unnamed, pattern, tys);
}

/// The bindings `written` of variant pattern `pattern`, in the order
/// of `fields`, with each `r?` the name it binds and each `none`
/// `.nil`, recording what each tests (`sema.SemContext.payloadTests`).
/// A test of a field that is not optional is reported.
pub fn payloadTestsOf(self: *Checker, pattern: Sexp, written: []const Sexp, fields: []const Field) Error![]const Sexp {
    var tested = false;
    for (written) |b| {
        if (b.isKind(.some_pattern) or b.isKind(.none_pattern)) tested = true;
    }
    if (!tested) return written;
    const a = self.ctx.arena.allocator();
    const binds = try a.dupe(Sexp, written);
    const tests = try a.alloc(sema.PayloadTest, written.len);
    for (binds, tests, fields) |*b, *test_of, f| {
        test_of.* = .any;
        if (!b.isKind(.some_pattern) and !b.isKind(.none_pattern)) continue;
        const some = b.isKind(.some_pattern);
        const shown = try ViewCheck.plainText(self, b.*);
        const name = if (some) ir.SomePattern.name(b.*) else Sexp.nil;
        if (!self.isPoison(f.ty) and self.ctx.types.get(f.ty) != .optional) {
            try self.errAt(b.*, "`{s}` tests an optional field, and `{s}` is a `{s}`; bind it as `{s}`", .{ shown, f.name, try self.tyName(f.ty), if (some) self.text(name) else "_" });
            if (some) try poisonBinding(self, name);
            b.* = if (some) name else .nil;
            continue;
        }
        test_of.* = if (some) .some else .none;
        b.* = name;
    }
    try self.ctx.record(.payload_tests, pattern, tests);
    return binds;
}

/// The bindings `binds` of variant pattern `pattern`, in the order of
/// `fields`, with each test of a field's value (`.bad(at: 2)`) `.nil`,
/// recording the value each field is tested against
/// (`sema.SemContext.payloadValues`), and that field's type
/// (`payloadFieldOf`). Each value is checked as the
/// same pattern of a `match` on the field would be; `ok` is cleared
/// when one is rejected.
fn payloadValuesOf(self: *Checker, pattern: Sexp, binds: []const Sexp, fields: []const Field, ok: *bool) Error![]const Sexp {
    for (binds) |b| {
        if (payloadValue(self, b) != .nil) break;
    } else return binds;
    const a = self.ctx.arena.allocator();
    const out = try a.dupe(Sexp, binds);
    const values = try a.alloc(Sexp, binds.len);
    @memset(values, .nil);
    for (out, values, fields) |*b, *v, f| {
        v.* = payloadValue(self, b.*);
        if (v.* == .nil) continue;
        b.* = .nil;
        if (!try checkFieldValue(self, v.*, f)) ok.* = false;
    }
    if (ok.*) {
        try self.ctx.record(.payload_values, pattern, values);
        for (values, fields) |v, f| if (v != .nil) {
            try self.ctx.record(.payload_fields, v, f.ty);
            if (sema.readsThroughView(self.ctx, f.ty)) try self.ctx.record(.viewed_values, pattern, {});
        };
    }
    return out;
}

/// The value payload binding `b` tests its field against: a literal, an
/// enum value, a symbol, or a range (`.bad(at: 2)`), or a module
/// constant's name (`.bad(at: K)`, `sema.patternConst`), which the
/// resolver bound to the constant; `.nil` for a binding.
fn payloadValue(self: *Checker, b: Sexp) Sexp {
    if (b.isKind(.value_pattern)) return ir.ValuePattern.value(b);
    return if (b == .src and sema.patternConst(self.ctx, b) != null) b else .nil;
}

/// Whether payload value `value` tests field `f` as a pattern may: a
/// literal, an enum value, a symbol, a range, or a constant of the
/// field's type, which is one a `match` takes; else reported.
fn checkFieldValue(self: *Checker, value: Sexp, f: Field) Error!bool {
    const shown = try ViewCheck.plainText(self, value);
    if (value.isKind(.variant_pattern)) {
        try self.errAt(value, "`{s}` matches the field `{s}` by a variant with fields, and nested variant patterns come later: bind the field, `{s}: v`, and match `v`", .{ shown, f.name, f.name });
        return false;
    }
    if (self.isPoison(f.ty)) return false;
    const ty = sema.unwrapViews(self.ctx, f.ty);
    const ty_name = try self.tyName(f.ty);
    if (self.ctx.types.get(ty) == .optional) {
        try self.errAt(value, "`{s}` tests the field `{s}`, {s} `{s}`, which may be none: bind its value as `{s}: v?`, and compare it in a guard, `if v == {s}`", .{ shown, f.name, CompatCheck.article(ty_name), ty_name, f.name, shown });
        return false;
    }
    const matchable = CompatCheck.isText(self.ctx, ty) or switch (self.ctx.types.get(ty)) {
        .int, .bool, .symbol => true,
        .nominal, .parameterized_nominal => sema.enumVariantCount(self.ctx, ty) != null and !sema.isErrorSet(self.ctx, ty),
        else => false,
    };
    if (!matchable) {
        try self.errAt(value, "`{s}` tests the field `{s}`, {s} `{s}`, which a pattern cannot: a pattern tests an integer, a `Bool`, a `Symbol`, text, or an enum; bind the field and compare it in a guard, `if {s} == {s}`", .{ shown, f.name, CompatCheck.article(ty_name), ty_name, f.name, shown });
        return false;
    }
    var scratch: Checker.MatchCoverage = .{ .variant_total = try BuiltinCheck.variantTotal(self, ty), .subject = f.ty };
    defer scratch.deinit(self.ctx.allocator);
    const mark = self.ctx.diagnostics.items.len;
    try checkPattern(self, value, f.ty, &scratch, .read);
    return self.ctx.diagnostics.items.len == mark and !scratch.rejected;
}

/// How the match being checked reaches what its bindings bind
/// (`sema.MatchReach`): it writes, takes, holds a value made there
/// whole, or reads a value another holds.
pub fn matchReach(self: *Checker, mode: tc.MatchMode) Error!sema.MatchReach {
    return switch (mode) {
        .write => .written,
        .consume => .owned,
        .read => blk: {
            if (self.expect.matching == .nil) break :blk .read;
            const subject = ir.Match.subject(self.expect.matching);
            // A write view the subject makes, a call's or a branch of
            // write views (`match (!a if c else !b)`), is passed on, as
            // `if … as` passes one on (`sema.makesWriteView`).
            if (try sema.makesWriteView(self.ctx, subject)) break :blk .written;
            // A value made here, an enum, an error, an integer, or a
            // Bool, is the match's whole.
            if (ViewCheck.hands(self, subject).kind == .made) if (self.ctx.typeOf(subject)) |ty| switch (self.ctx.types.get(ty)) {
                .nominal, .parameterized_nominal, .any_error, .int, .bool, .symbol, .slot => break :blk .read_own,
                else => {},
            };
            // Anything else is read.
            break :blk .read;
        },
    };
}

/// What a `match` binding is of its subject: all of it, a part, or the
/// elements a slice pattern leaves (`..rest`).
const Bound = enum { whole, part, rest };

/// Give a `match` binding `b`, of a field or of the whole subject of
/// type `reached`, its access (`sema.decideBindingAccess`, recorded on
/// its symbol) and the type that access gives it: a write view of what
/// it reaches, or a read view, `!T` read as `?T` and `![]T` as `[]T`,
/// or, with no access, the copy or owner of `reached`. The one place a
/// match binding's mode is decided (docs/internals/INTERNALS.md, "Binding
/// access").
pub fn bindMatchView(self: *Checker, b: Sexp, mode: tc.MatchMode, reached: TypeId, of: Bound) Error!TypeId {
    const access = if (self.isPoison(reached)) null else sema.decideBindingAccess(self.ctx, .{ .match = .{ .reach = try matchReach(self, mode), .reached = reached } });
    const ty = try viewOfAccess(self, access, reached);
    if (self.ctx.symbolOf(b)) |sym| {
        (try self.ctx.symbolMut(sym)).access = access;
        (try self.ctx.symbolMut(sym)).flags.access_decided = true;
        (try self.ctx.symbolMut(sym)).ty = ty;
        const match = self.expect.matching;
        if (match != .nil and mode != .consume) try self.header_names.put(self.ctx.allocator, sym, .{
            .subject = ir.Match.subject(match),
            .form = if (rig.isMatchesTest(match)) .matches else .match,
            .views = ir.Match.subject(match).isKind(.read) or ViewCheck.viewedSubject(self, ir.Match.subject(match)),
            .last = if (rig.isMatchesTest(match)) ir.Arm.pattern(ir.Match.arms(match)[0]) else .nil,
            .whole = of == .whole,
            // A part that is a read view already is copied.
            .made = of == .rest or (access != null and switch (self.ctx.types.get(reached)) {
                .read_view, .string_view, .slice => false,
                else => true,
            }),
        });
    }
    return ty;
}

/// The access of the binding of `if … as` or `while … as` of a value
/// of type `inner` reached so (`sema.decideBindingAccess`); none for a
/// poisoned value.
pub fn asAccess(self: *Checker, reach: sema.AsReach, inner: TypeId) ?sema.Access {
    if (self.isPoison(inner)) return null;
    return sema.decideBindingAccess(self.ctx, .{ .as = .{ .reach = reach, .inner = inner } });
}

/// The type a binding with access `access` (`sema.decideBindingAccess`)
/// has, of a value of type `reached`: a write view of it; a read view
/// of it, a write view `!T` read as `?T` and `![]T` as `[]T`; or, with
/// no access, the value, copied or owned. The one place any binding's
/// type is built from its access: a match's, an `as`'s, and a loop's.
pub fn viewOfAccess(self: *Checker, access: ?sema.Access, reached: TypeId) Error!TypeId {
    const a = access orelse return reached;
    return switch (a) {
        .write => switch (self.ctx.types.get(reached)) {
            .write_view => reached,
            else => try self.ctx.intern(.{ .write_view = reached }),
        },
        .read => switch (self.ctx.types.get(reached)) {
            .read_view, .slice, .string_view => reached,
            .write_view => |inner| switch (self.ctx.types.get(inner)) {
                .slice => inner,
                else => try self.ctx.intern(.{ .read_view = inner }),
            },
            else => if (sema.copies(self.ctx, reached) == .no) try self.ctx.intern(.{ .read_view = reached }) else reached,
        },
    };
}

/// The set of variant pattern `pattern`'s member, of a subject of type
/// `subject`, which may be of `several` sets: the set it names
/// (`E.name(...)`), which the subject may be; else the one set of
/// those that has the member; else the subject's. Null once rejected.
pub fn variantPatternSet(self: *Checker, pattern: Sexp, subject: TypeId, several: bool) Error!?TypeId {
    const named = ir.VariantPattern.name(pattern);
    const name = rig.variantPatternName(pattern);
    if (self.isPoison(subject)) return null;
    if (named.isKind(.member)) {
        var r = self.resolver();
        const set = try r.resolveType(ir.Member.object(named));
        if (self.isPoison(set)) return null;
        const shown = try ViewCheck.plainText(self, named);
        if (!sema.isErrorSet(self.ctx, set)) {
            try self.errAt(named, "`{s}` is not a pattern; a qualified pattern names a member of an error set: `E.name`", .{shown});
            return null;
        }
        const within = if (subject == self.t().any_error_id) true else if (sema.isErrorUnion(self.ctx, subject)) sema.errorSubset(self.ctx, set, subject) else set == subject;
        if (!within) {
            try self.errAt(named, "`{s}` is not in `{s}`, the error the subject may be", .{ shown, try self.tyName(subject) });
            return null;
        }
        if (sema.isErrorUnion(self.ctx, set)) {
            try CallCheck.unionNames(self, name.src.pos, try self.tyName(set), self.text(name));
            return null;
        }
        if ((try sema.lookupVariant(self.ctx, set, self.text(name))) == null) {
            try reportMissingVariant(self, set, self.text(name), name.src.pos);
            return null;
        }
        return set;
    }
    if (!several) return subject;
    const set = if (subject == self.t().any_error_id) try BuiltinCheck.resolveErrorName(self, name) else try BuiltinCheck.unionMemberSet(self, subject, name);
    return if (self.isPoison(set)) null else set;
}

/// The binding of each of `fields`, in field order, that the variant
/// pattern `pattern` writes. A pattern binds a variant's fields by
/// name (`:w`, `w: width`), and a variant with one field also by
/// position (`.circle(r)`); `.nil` stands for a field it leaves out
/// (`sema.SemContext.payloadBindings`), unless it is a member of an
/// `open` set, which may gain fields. Null after reporting a pattern
/// that does neither.
pub fn fieldBindings(self: *Checker, pattern: Sexp, fields: []const Field, open: bool) Error!?[]const Sexp {
    const name = rig.variantPatternName(pattern);
    const vname = self.text(name);
    const bindings = ir.VariantPattern.bindings(pattern);
    var named: usize = 0;
    var ok = true;
    for (bindings) |b| {
        if (!b.isKind(.kwarg)) continue;
        named += 1;
        const key = ir.Kwarg.name(b);
        const value = ir.Kwarg.value(b);
        const leaf = if (value.isKind(.some_pattern)) ir.SomePattern.name(value) else value;
        // `:w` is one leaf in both slots.
        if (leaf != .src or leaf.src.pos == key.src.pos) continue;
        const kname = self.text(key);
        if (value == .src and std.mem.eql(u8, self.text(leaf), "_")) {
            try self.errAt(b, "`{s}: _` binds nothing: leave the field out", .{kname});
            ok = false;
        } else if (std.mem.eql(u8, self.text(leaf), kname)) {
            try self.errAt(b, "`{s}` repeats the name: write `:{s}{s}`", .{ CallCheck.sourceText(self, b), kname, if (value.isKind(.some_pattern)) "?" else "" });
            ok = false;
        }
    }
    if (named == 0 and fields.len == 1) {
        if (bindings.len == 1 and open) {
            // An open set's member may gain fields, which would rebind
            // a field bound by position: it is bound by name.
            const row = comptime fixits.byId("pattern.open_by_name");
            const fixed = try byNameText(self, pattern, fields, true);
            const span = self.ctx.span(pattern);
            const edit: diag.Edit = .{ .start = self.startOf(pattern), .end = span.end, .text = fixed };
            try self.ctx.errAtEdits(pattern, row, &.{edit}, "`{s}` is a member of an open error set, which may gain fields: bind its field by name, `{s}`", .{ vname, fixed });
            return null;
        }
        if (bindings.len == 1) return bindings;
        try self.err(name.src.pos, "`{s}` has one field: bind it as `{s}(x)`, or by name, `{s}(:{s})`", .{ vname, patternHead(self, pattern), patternHead(self, pattern), fields[0].name });
        return null;
    }
    if (named < bindings.len) {
        try self.err(name.src.pos, "`{s}` has {d} field{s}; bind them by name: `{s}`", .{ vname, fields.len, CompatCheck.plural(fields.len), try byNameText(self, pattern, fields, named == 0 and bindings.len == fields.len) });
        return null;
    }
    if (!ok) return null;
    const binds = try self.ctx.arena.allocator().alloc(Sexp, fields.len);
    @memset(binds, .nil);
    for (bindings) |b| {
        const field = ir.Kwarg.name(b);
        const fname = self.text(field);
        const i = (try sema.findMember(self.ctx, fields, fname, .any)) orelse {
            const likely = ExprCheck.memberSuggest(fields, fname, .field);
            try self.err(field.src.pos, "no field `{s}` on variant `{s}`{s}", .{ fname, vname, try likely.hint(self.ctx.arena.allocator()) });
            ok = false;
            continue;
        };
        if (binds[i] != .nil) {
            try self.err(field.src.pos, "field `{s}` is bound twice", .{fname});
            try self.note(self.startOf(binds[i]), "first bound here", .{});
            ok = false;
            continue;
        }
        binds[i] = ir.Kwarg.value(b);
    }
    return if (ok) binds else null;
}

/// The variant a pattern names, as written: `.rect`, or `E.bad`.
pub fn patternHead(self: *Checker, pattern: Sexp) []const u8 {
    const named = ir.VariantPattern.name(pattern);
    if (named.isKind(.member)) return CallCheck.sourceText(self, named);
    const start = self.startOf(pattern);
    return self.ctx.source[start..self.ctx.span(named).end];
}

/// Variant pattern `pattern` written by name over `fields`: the
/// positional bindings it holds field by field (`.rect(w, _)` is
/// `.rect(:w)`, `.rect(h, w)` is `.rect(w: h, h: w)`) when `mapped`,
/// else each field under its own name. A field a binding names keeps
/// it, and the positional bindings beside such fill the others in
/// order (`.rect(1, h: 2)` is `.rect(w: 1, h: 2)`).
pub fn byNameText(self: *Checker, pattern: Sexp, fields: []const Field, mapped: bool) Error![]const u8 {
    const a = self.ctx.arena.allocator();
    const bindings = ir.VariantPattern.bindings(pattern);
    var named = false;
    for (bindings) |b| {
        if (b.isKind(.kwarg)) named = true;
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, patternHead(self, pattern));
    var n: usize = 0;
    var next: usize = 0;
    for (fields, 0..) |f, i| {
        const by_name = for (bindings) |b| {
            if (b.isKind(.kwarg) and std.mem.eql(u8, self.text(ir.Kwarg.name(b)), f.name)) break b;
        } else null;
        const part = if (by_name) |b| CallCheck.sourceText(self, b) else if (mapped) (try positionalPart(self, bindings[i], f) orelse continue) else if (named) blk: {
            while (next < bindings.len and bindings[next].isKind(.kwarg)) next += 1;
            if (next == bindings.len) continue;
            next += 1;
            break :blk try positionalPart(self, bindings[next - 1], f) orelse continue;
        } else try a.print(":{s}", .{f.name});
        try out.appendSlice(a, if (n == 0) "(" else ", ");
        try out.appendSlice(a, part);
        n += 1;
    }
    if (n > 0) try out.append(a, ')');
    return out.items;
}

/// Positional binding `b` written by the name of field `f` it binds;
/// null for `_`, which binds it to nothing.
fn positionalPart(self: *Checker, b: Sexp, f: Field) Error!?[]const u8 {
    const a = self.ctx.arena.allocator();
    if (b.isKind(.none_pattern)) return try a.print("{s}: none", .{f.name});
    if (b.isKind(.value_pattern)) return try a.print("{s}: {s}", .{ f.name, try ViewCheck.plainText(self, ir.ValuePattern.value(b)) });
    const some = b.isKind(.some_pattern);
    const bound = self.text(if (some) ir.SomePattern.name(b) else b);
    const q = if (some) "?" else "";
    if (std.mem.eql(u8, bound, "_")) return if (some) try a.print("{s}: _?", .{f.name}) else null;
    if (std.mem.eql(u8, bound, f.name)) return try a.print(":{s}{s}", .{ f.name, q });
    return try a.print("{s}: {s}{s}", .{ f.name, bound, q });
}

/// Whether variant pattern `pattern` binds and tests nothing: no
/// field, or `_` for each (`.rect(_, _)`, `.rect(w: _)`, `.dot()`).
pub fn bindsNothing(self: *Checker, pattern: Sexp) bool {
    for (ir.VariantPattern.bindings(pattern)) |b| {
        const v = if (b.isKind(.kwarg)) ir.Kwarg.value(b) else b;
        if (v != .src or !std.mem.eql(u8, self.text(v), "_")) return false;
    }
    return true;
}

/// `vname`, a member of `enum_ty` as written, or its new name where std
/// renamed it exactly to one `enum_ty` has: the member a resolved fix
/// reads it as (`reportMissingVariant`).
fn memberWord(self: *Checker, enum_ty: TypeId, vname: []const u8) Error![]const u8 {
    if ((try sema.lookupVariant(self.ctx, enum_ty, vname)) != null) return vname;
    const decl = sema.nominalDecl(self.ctx, sema.unwrapViews(self.ctx, enum_ty)) orelse return vname;
    const r = sema.stdRow(decl.ctx, decl.symbol().name, vname) orelse return vname;
    if (r.kind != .exact or r.shape != .rename or (try sema.lookupVariant(self.ctx, enum_ty, r.new)) == null) return vname;
    return r.new;
}

pub fn reportMissingVariant(self: *Checker, enum_ty: TypeId, vname: []const u8, pos: u32) Error!void {
    if (sema.unwrapViews(self.ctx, enum_ty) == self.t().symbol_id) {
        return self.err(pos, "`.{s}` is an enum variant, and a `Symbol` is expected; a symbol is written `:{s}`", .{ vname, vname });
    }
    const decl = sema.nominalDecl(self.ctx, enum_ty) orelse {
        if (!self.isPoison(enum_ty)) {
            try self.err(pos, "`.{s}` is an enum variant, but the expected type `{s}` is not an enum", .{ vname, try self.tyName(enum_ty) });
        }
        return;
    };
    const sym = decl.symbol();
    if (sym.fields == null) return;
    const row = sema.stdRow(decl.ctx, sym.name, vname);
    // A member std renamed exactly, to one the set has, is read as it.
    if (row) |r| if (r.kind == .exact and r.shape == .rename and (try sema.lookupVariant(self.ctx, enum_ty, r.new)) != null) {
        return self.errFixed(pos, r, "no variant `{s}` on enum `{s}`{s}", .{ vname, try self.tyName(sema.unwrapViews(self.ctx, enum_ty)), r.says });
    };
    try self.errFix(pos, row, "no variant `{s}` on enum `{s}`{s}", .{ vname, try self.tyName(sema.unwrapViews(self.ctx, enum_ty)), if (row) |r| r.says else "" });
    try noteDeclaredAt(self, decl);
}

/// Point at where type `sym` is declared, when that is in this
/// module's source (`local`).
pub fn noteDeclared(self: *Checker, sym: sema.Symbol, local: bool) Error!void {
    if (local and sym.decl_pos < sema.imported_decl_pos) try self.note(sym.decl_pos, "`{s}` declared here", .{sym.name});
}

/// `noteDeclared` of `decl`: another module's generic type is pointed at
/// there, named as this module spells it.
pub fn noteDeclaredAt(self: *Checker, decl: sema.NominalDecl) Error!void {
    const sym = decl.symbol();
    const module = decl.module_id orelse return noteDeclared(self, sym, true);
    if (sym.kind != .generic_type) return;
    const name = try sema.formatTypeValue(self.ctx, self.ctx.arena.allocator(), .{ .nominal = .{ .module_id = module, .sym = decl.sym } });
    try self.ctx.noteIn(module, sym.decl_pos, "`{s}` declared here", .{name});
}

/// `noteDeclared` of named type `nt`, another module's generic type there.
pub fn noteDeclaredNamed(self: *Checker, nt: Checker.NamedType) Error!void {
    const fo = nt.foreign orelse return noteDeclared(self, nt.sym, true);
    if (nt.sym.kind != .generic_type) return;
    try self.ctx.noteIn(fo.module_id, nt.sym.decl_pos, "`{s}` declared here", .{nt.sym.name});
}

pub fn synthExpr(self: *Checker, e: Sexp) Error!TypeId {
    const ty = switch (e) {
        .nil => self.t().void_id,
        .src => try ExprCheck.synthLeaf(self, e),
        .str => self.t().static_id,
        .tag => self.t().invalid_id,
        .list => if (e.kind() == null) self.t().invalid_id else try ExprCheck.synthList(self, e),
    };
    if (try cellMadeAway(self, e, ty)) {
        try self.ctx.recordType(e, self.t().invalid_id);
        return self.t().invalid_id;
    }
    try self.ctx.recordType(e, ExprCheck.canonical(self, ty));
    try ExprCheck.noteTakeable(self, e, ty);
    return ty;
}

/// Whether `e`, of type `ty`, makes a value holding a Cell by value
/// where none may stand (`sema.misplaced`): such a value lives only
/// behind a shared handle, so it is made only as the operand of `*`
/// (`shared_operand`), as a field of a value made there, or as a
/// field's default (`cell_home`). A call makes one; so does a value
/// that branches (`sema.yieldsPart`) with a leaf a name holds, which
/// would copy the Cell's holder out of its place while another handle
/// changes the Cell. Such a branch is read only in place
/// (`in_place`: a self, or the operand of a view), or viewed on each
/// branch. True when reported.
pub fn cellMadeAway(self: *Checker, e: Sexp, ty: TypeId) Error!bool {
    if (!e.isKind(.call) and !sema.yieldsPart(e)) return false;
    if (self.isPoison(ty) or !sema.holdsCellByValue(self.ctx, ty)) return false;
    // Typed only to infer a call's type arguments, it stands nowhere
    // yet: it is decided where it is checked.
    if (CompatCheck.sameNode(e, self.expect.shared_operand) or CompatCheck.sameNode(e, self.expect.cell_home) or self.ctx.quiet > 0) return false;
    if (!e.isKind(.call)) return cellCopiedByBranch(self, e, ty);
    const src = CallCheck.sourceText(self, e);
    try self.errAt(e, "`{s}` makes a `{s}`, which holds a Cell, so it lives only behind a shared handle: write `*{s}`", .{ src, try self.tyName(ty), src });
    return true;
}

/// `cellMadeAway` for a branching value `e`: rejected when a leaf is
/// a place (a value a name holds, or a part of one), by a positive
/// list of what may stand there: a value made there, a view, a jump,
/// or a constant.
pub fn cellCopiedByBranch(self: *Checker, e: Sexp, ty: TypeId) Error!bool {
    if (CompatCheck.sameNode(e, self.expect.in_place)) return false;
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.ctx.allocator);
    try sema.yieldedLeaves(self.ctx.allocator, self.ctx.source, e, &leaves);
    const place = try ViewCheck.heldLeaf(self, leaves.items);
    if (place == .nil) return false;
    const a = self.ctx.arena.allocator();
    const withs = try ViewCheck.viewedLeaves(self, leaves.items, '?');
    const src = CallCheck.sourceText(self, e);
    const multiline = std.mem.findScalar(u8, src, '\n') != null;
    const what = if (multiline) "this value" else try a.print("`{s}`", .{src});
    const fix = if (multiline) "put a `?` before each branch's value" else try a.print("`{s}`", .{try ViewCheck.spliced(self, e, leaves.items, withs)});
    try self.errAt(e, "{s} would copy a `{s}`, which holds a Cell, out of `{s}`, while another handle may change the Cell; put the sigil on each branch: {s}", .{ what, try self.tyName(ty), CallCheck.sourceText(self, place), fix });
    return true;
}
