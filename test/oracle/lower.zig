//! Lowering a function body to the core (core.zig).
//!
//! The lowering decides, once per expression, what it hands over (Core
//! §3): a place read where it stands, a place copied, moved, taken, or
//! viewed, or a made value held in a hidden var. Every temporary is a var
//! of its statement, dropped at the statement's end, last made first;
//! a header (an `if` or `while` condition, a `for` source) is its own
//! statement. Evaluation order is written out: a call's callee and
//! receiver, then its arguments left to right; an assignment's value,
//! then the target's indexes, then the store (Core §6).
//!
//! What the oracle does not model yet makes the lowering abstain
//! (`error.Abstain`, with `abstain_reason`), so the dataflow never
//! guesses. A rule the lowering itself decides (C2, C3, C7) ends it with
//! `error.Found`, recorded in `Func.early`.

const std = @import("std");
const lib = @import("rig_lib");
const core = @import("core.zig");
const kinds = @import("kinds.zig");
const flow = @import("flow.zig");
const Unit = @import("main.zig").Unit;

const sema = lib.sema;
const parser = lib.parser;
const rig = lib.rig;
const ir = parser.ir;
const Sexp = parser.Sexp;
const TypeId = sema.TypeId;
const SymbolId = sema.SymbolId;
const VarId = core.VarId;
const BlockId = core.BlockId;
const Step = core.Step;

/// The text of a leaf, as `Sexp.getText` gives it, and the whole text of
/// a leaf of a token over 65534 bytes (`rig.leafEnd`).
pub fn leafText(s: Sexp, source: []const u8) []const u8 {
    return switch (s) {
        .src => |x| rig.leafText(source, x),
        else => s.getText(source),
    };
}

/// Whether a binding's leaf binds no name: none, or `_`.
fn unnamed(leaf: Sexp, source: []const u8) bool {
    return leaf == .nil or std.mem.eql(u8, leafText(leaf, source), "_");
}

/// Why the last lowering abstained.
pub var abstain_reason: []const u8 = "";

pub const Error = error{ Abstain, Found, OutOfMemory };

fn abstain(why: []const u8) Error {
    abstain_reason = why;
    return error.Abstain;
}

/// What the context does with a value (Core §3).
const How = enum {
    /// Reads it: a `print` or `String` argument, an operand, a condition,
    /// an object whose field or element is read. Never moves a name.
    read,
    /// Takes it: a binding, an owned parameter, a stored field or
    /// element, a `break` value.
    take,
    /// Takes it as the function's result: a bare local moves (Core s1).
    ret,
    /// A view parameter's argument: a view made, or a view copied.
    view,
};

/// A place: a var and the fields and elements on the way.
const Place = struct {
    root: VarId,
    path: []const Step,
    /// The place's own type.
    ty: TypeId,
    /// Whether the path passes through a view: then the place is not
    /// the root's own storage but what the view sees.
    via: Via = .own,
    /// A slice, `x[a..b]`: a view of part of the place, not a value
    /// stored there (Core §4).
    slice: bool = false,
    /// For a slice, the type of what is sliced.
    slice_of: TypeId = 0,
    /// The path passes through a `[]T` or `?String` stored in a place or
    /// seen through a view: what it reaches carries that view's loans,
    /// not a loan on its holder (Core s7).
    carry: bool = false,
    /// The path passed through a write view before it reached a view
    /// stored there (a slice, or a read view): reaching the stored view
    /// still reads the write view's place, up to that view where `cut`
    /// marks it.
    under_write: bool = false,
    /// Where the path first passes through a view the root's own storage
    /// holds (`k.r` of `k.r[0]`): the prefix of the path up to that view,
    /// which is read out of there to reach the rest.
    held_at: ?usize = null,
    /// The path passes through a counted handle: what it reaches is the
    /// box's, which a loan on the handle keeps alive (Core s8: handles
    /// only read).
    handle: bool = false,
    /// Where the path first passes through a handle: the prefix of the
    /// path that is the handle's own slot, and that slot's type and view.
    handle_at: ?struct { len: usize, ty: TypeId, via: Via } = null,
    /// Where the path stops being a place of the root's own (Core s5): at
    /// a step through a handle, whose contents other handles reach, or
    /// into an optional's value, which exists only while present. Loans
    /// and accesses are on the path up to there (`loanPath`).
    cut: ?usize = null,
    /// What holds the first field on the path that could not move out
    /// alone (Core §5: a field of an object moves like a name, unless a
    /// type on the way has a `drop` body), and that holder's type.
    holder: Holder = .object,
    holder_ty: TypeId = 0,
    /// The last step is a field of a read view (`r.hv` of an `r: ?R`), or
    /// a slice of one the field declares a read view (`r.hv[1..]`): a
    /// copy of the field holds what the field holds, which the place's
    /// holder holds, and no view of the holder (Core s7).
    field_of_view: bool = false,

    const Via = enum { own, read, write };
    const Holder = enum { object, box, drop_body, other };

    /// The path a loan on the place, or an access of it, is on.
    fn loanPath(p: Place) []const Step {
        return if (p.cut) |n| p.path[0..n] else p.path;
    }
};

/// A scope (a block's bindings) or a statement's temporaries; leaving
/// either drops its vars, last first, and runs its scope's `defer`s.
const Region = struct {
    vars: std.ArrayList(VarId) = .empty,
    /// Only the names a value's branch or handler binds (`E if o as v
    /// else w`, `e catch |err| E`) leave with it: it is no statement, so
    /// the temporaries it makes are its statement's (Core §3).
    names_only: bool = false,
    defers: std.ArrayList(Deferred) = .empty,
};

/// A `defer` or `errdefer` its scope has reached: its body runs at
/// every exit of the scope, after the vars declared after it are
/// dropped and before the ones declared before it (Core §7; SPEC
/// "defer and errdefer").
const Deferred = struct {
    body: Sexp,
    /// An `errdefer`: it runs only on the exits where the function fails.
    err: bool,
    /// How many of the region's vars were declared before it.
    at: usize,
};

/// Whether an exit fails the function, which runs its `errdefer`s.
const Fails = enum { no, yes, maybe };

const Loop = struct {
    label: ?[]const u8,
    brk: BlockId,
    /// Null for a `match` or a labeled block, which only `break $label`
    /// leaves.
    cont: ?BlockId,
    /// The region depth a `break` unwinds to.
    depth: usize,
    /// The region depth a `continue` unwinds to, when it differs.
    cont_depth: ?usize = null,
    value: ?VarId,
    /// How a `break` value goes into `value`: taken, as a result is, or,
    /// for a loop a `?` is before (`?loop`), viewed (`viewJoin`).
    view: bool = false,
};

/// Lower one function to the core. Rules once planned and now built hold
/// in every run: a type holding a `Cell` is unique (Core §1), a bare
/// place a `for` walks or an `if … as` or `while … as` binds is read
/// where it stands, as `?p`, and a bare `break x` of an owner declared in
/// the loop moves it (Core s1).
pub fn lowerUnit(a: std.mem.Allocator, m: *const lib.modules.Module, unit: Unit) !core.Func {
    var l: Lowerer = .{
        .a = a,
        .ctx = m.sema,
        .parser = m.parser,
        .src = m.source,
        .kinds = kinds.Kinds.init(a, m.sema, true),
        .planned = true,
        .module = m,
        .may_defer = true,
        .of_instance = std.mem.startsWith(u8, unit.name, instance_prefix),
        .tags_out = unit.tags_out,
    };
    l.run(unit) catch |err| switch (err) {
        error.Found => {},
        else => |e| return e,
    };
    if (l.deferred) |why| if (!l.view_found) return abstain(l.f.unsure orelse why);
    try l.finish();
    return l.f;
}

/// A generic function's declaration, in its module.
const Callee = struct {
    module: *const lib.modules.Module,
    decl: Sexp,
    /// For a method of a generic type: the type's declaration.
    owner: Sexp = .nil,
};

/// The program's modules, for the generic bodies a call runs (set per
/// program by main.zig), and what is known of each body.
pub var program_modules: []const lib.modules.Module = &.{};
pub var copies_memo: std.AutoHashMapUnmanaged(struct { u32, u32 }, Copies) = .empty;
pub const Copies = enum { pending, none, some };
/// The program's instances are written out and checked as functions of
/// their own (instances.zig), so a call of one that is in no generic body
/// is checked by its signature alone.
pub var instances_written = false;
/// Why a function checked without its tag tests (`Unit.tags_out`) is no
/// accept.
pub const gone_tag = "match on the tag of a gone view";
/// What the name of an instance's written form starts with.
pub const instance_prefix = "inst__";
/// How the names begin of the objects that stand in such a form for a type
/// that is a read view.
pub const held_prefix = "View_" ++ instance_prefix;

/// Read the bodies of `mods` from here on, and keep in `a` what is known of
/// them: a function's own work is given back after it (`main.decide`).
pub fn setProgram(a: std.mem.Allocator, mods: []const lib.modules.Module) void {
    memo_a = a;
    program_modules = mods;
    copies_memo = .empty;
    item_memo = .empty;
    view_memo = .empty;
}
var memo_a: std.mem.Allocator = undefined;
/// `itemFinding`'s answers, by the body and the associated type.
pub var item_memo: std.AutoHashMapUnmanaged(struct { u32, u32, sema.SymbolId }, ItemCheck) = .empty;
pub const ItemCheck = union(enum) { pending, clean, unknown, found: core.Finding };
/// `x`, as a memo holds it.
fn remembered(x: ItemCheck) !ItemCheck {
    var kept = x;
    if (kept == .found) kept.found.reason = try memo_a.dupe(u8, kept.found.reason);
    return kept;
}
/// `viewFinding`'s answers, by the body.
pub var view_memo: std.AutoHashMapUnmanaged(struct { u32, u32 }, ItemCheck) = .empty;

/// The parameters a function's `from` clause names (`-> T from a, b`),
/// a bit each, read from the declaration in its module's IR: the
/// function or method whose name is at `pos`. A path of self (`from
/// @text`) names self. Null when it writes none.
fn declaredFrom(ctx: *const sema.SemContext, pos: u32) ?u64 {
    const m = for (program_modules) |*m| {
        if (m.sema == ctx) break m;
    } else return null;
    if (m.ir == .nil) return null;
    const d = findFun(m.ir, pos) orelse return null;
    if (!d.isKind(.fun) and !d.isKind(.extern_fun)) return null;
    const names = ir.get(d, .origins);
    if (names == .nil) return null;
    var mask: u64 = 0;
    for (names.items()) |n| {
        var root = n;
        while (root.isKind(.member)) root = ir.Member.object(root);
        const text = leafText(root, m.source);
        mask |= namedParams(ir.get(d, .params), text, m.source);
    }
    return mask;
}

/// The parameters among `params` that name `text` in a `from` or `keeps`
/// clause, a bit each: the parameter of that name, or, for a group's name,
/// each of its fields' parameters (Core s5, "A spread gives an object's
/// fields one by one"). It over-approximates on purpose: a group's name
/// stands for all its fields, not only those that could hold the view
/// (one that cannot carries no loan), and a field's bare name, which the
/// compiler refuses before ownership, is matched rather than refused.
fn namedParams(params: Sexp, text: []const u8, source: []const u8) u64 {
    var mask: u64 = 0;
    for (params.items(), 0..) |p, i| {
        if (i >= 64) break;
        const pn = sema.paramNameNode(p) orelse continue;
        const named = if (sema.groupFieldOf(p)) |of| leafText(ir.FieldOf.group(of), source) else leafText(pn, source);
        if (std.mem.eql(u8, named, text) or std.mem.eql(u8, leafText(pn, source), text)) mask |= @as(u64, 1) << @intCast(i);
    }
    return mask;
}

/// A path of self a method's `from` names (Core s7: `from @text`,
/// `from @a.b`): its fields, and whether the last is declared as a read
/// view (`?T`, `[]T`, `?String`, or an optional of one). The result
/// carries the loans self holds and, for a path that is no read view, a
/// loan on that path, never one on all of self.
pub const FromPath = struct { fields: []const []const u8, through_view: bool };

/// The paths of self the `from` clause of the method whose name is at
/// `pos` names, read from its declaration and its field types.
fn declaredPaths(a: std.mem.Allocator, ctx: *const sema.SemContext, pos: u32) Error![]const FromPath {
    const m = for (program_modules) |*m| {
        if (m.sema == ctx) break m;
    } else return &.{};
    if (m.ir == .nil) return &.{};
    const d = findFun(m.ir, pos) orelse return &.{};
    if (!d.isKind(.fun)) return &.{};
    const names = ir.get(d, .origins);
    if (names == .nil) return &.{};
    // Self's type, from the `@` parameter's symbol.
    const self_ty = for (ir.get(d, .params).items()) |p| {
        const pn = sema.paramNameNode(p) orelse continue;
        if (!std.mem.eql(u8, leafText(pn, m.source), "@")) continue;
        const id = ctx.symbolOf(pn) orelse return abstain("a path of self whose self has no type");
        break ctx.symbols.items[id].ty;
    } else return &.{};
    var out: std.ArrayList(FromPath) = .empty;
    for (names.items()) |n| {
        if (!n.isKind(.member)) continue;
        var fields: std.ArrayList([]const u8) = .empty;
        var at = n;
        while (at.isKind(.member)) : (at = ir.Member.object(at)) try fields.insert(a, 0, leafText(ir.Member.name(at), m.source));
        var t = sema.unwrapViews(ctx, self_ty);
        for (fields.items) |name| {
            while (sema.boxedType(ctx, t)) |inner| t = inner;
            const f = sema.lookupDataFieldConst(ctx, t, name) orelse return abstain("a path of self through no field");
            t = f.ty;
        }
        try out.append(a, .{ .fields = fields.items, .through_view = readViewField(ctx, t) });
    }
    return out.items;
}

/// Whether a field of type `t` is declared as a read view: `?T`, `[]T`,
/// `?String`, or an optional of one (Core s7).
fn readViewField(ctx: *const sema.SemContext, t: TypeId) bool {
    return switch (ctx.types.get(t)) {
        .read_view, .slice, .string_view => true,
        .optional => |inner| readViewField(ctx, inner),
        else => false,
    };
}

/// The view parameters a function's `keeps` clause names (`keeps s,
/// self`), a bit each, read from the declaration in its module's IR: the
/// function or method whose name is at `pos`. Zero when it writes none,
/// and null when it is not found.
fn declaredKeeps(ctx: *const sema.SemContext, pos: u32) ?u64 {
    const m = for (program_modules) |*m| {
        if (m.sema == ctx) break m;
    } else return null;
    if (m.ir == .nil) return null;
    const d = findFun(m.ir, pos) orelse return null;
    const names = ir.get(d, .keeps);
    if (names == .nil) return 0;
    var mask: u64 = 0;
    for (names.items()) |n| mask |= namedParams(ir.get(d, .params), leafText(n, m.source), m.source);
    return mask;
}

/// Whether a parameter of type `ty` is a view (Core s7): a `?T`, `!T`,
/// `[]T`, or `?String`, or an optional of one. A call keeps one only
/// where its callee's `keeps` names it.
fn viewParamType(ctx: *const sema.SemContext, ty: TypeId) bool {
    const t = switch (ctx.types.get(ty)) {
        .optional => |inner| inner,
        else => ty,
    };
    return switch (ctx.types.get(t)) {
        .read_view, .write_view, .slice, .string_view => true,
        else => false,
    };
}

/// The `fun`, `sub`, `extern fun`, or `extern sub` whose name is at
/// `pos`, among `node`'s declarations and members.
fn findFun(node: Sexp, pos: u32) ?Sexp {
    const kind = node.kind() orelse return null;
    switch (kind) {
        .fun, .sub, .extern_fun, .extern_sub => {
            const n = ir.get(node, .name);
            return if (n == .src and n.src.pos == pos) node else null;
        },
        // An API's methods and an addition's (`add Int: Shape`) are found
        // there: a call through the API reads its declaration's clauses.
        .module, .zig_extern, .@"pub", .@"struct", .@"enum", .generic_struct, .generic_enum, .api, .api_add => for (node.items()) |c| {
            if (findFun(c, pos)) |f| return f;
        },
        else => {},
    }
    return null;
}

fn moduleById(id: u32) ?*const lib.modules.Module {
    for (program_modules) |*m| if (m.id == id) return m;
    return null;
}

/// Whether symbol `sym_id` of `ctx` is one of the built-in types written
/// in Rig (`std/prelude.rig`: `Map`, `Set`, their entries, and
/// their iterators), which the oracle checks as it checks a List: by
/// what their methods' signatures say (`from`, `keeps`, and the types
/// that say what a call may store), never by their bodies.
pub fn rigBuiltin(ctx: *const sema.SemContext, r: sema.SymbolRef) bool {
    const in = sema.homeOf(ctx, r);
    const m = for (program_modules) |*m| {
        if (m.sema == in) break m;
    } else null;
    const home = m orelse return false;
    return std.mem.eql(u8, home.name, "std." ++ lib.rig.builtin_module_name);
}

/// The function type a value of `ty`, a type of `ctx`, calls: a
/// function's, a callable view's, or an owned closure's.
fn fnTypeIn(ctx: *const sema.SemContext, ty: TypeId) ?sema.FunctionType {
    var t = ty;
    while (true) switch (ctx.types.get(t)) {
        .function => |f| return f,
        .callable, .read_view, .shared => |inner| t = inner,
        else => return null,
    };
}

/// The context of the module that declares `sym`, whose IR holds its
/// clauses (`from`, `keeps`): a symbol another module's declaration
/// stands for (a `use`d function, or a generic type such as `Map`) is
/// declared there, at its `decl_pos`.
fn homeOf(ctx: *const sema.SemContext, sym: sema.Symbol) *const sema.SemContext {
    if (!sema.isAlias(sym)) return ctx;
    const m = moduleById(sym.from.module_id) orelse return ctx;
    return m.sema;
}

/// The `fun` or `sub` of a module named `name` (declared at `pos`,
/// when known), with a body.
fn findDecl(m: *const lib.modules.Module, name: []const u8, pos: ?u32) ?Callee {
    if (m.ir == .nil) return null;
    for (ir.Module.decls(m.ir)) |d0| {
        const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
        if (!d.isKind(.fun) and !d.isKind(.sub)) continue;
        const n = ir.get(d, .name);
        if (n != .src or !std.mem.eql(u8, leafText(n, m.source), name)) continue;
        if (pos) |p| if (n.src.pos != p) continue;
        if (ir.get(d, .body) == .nil) return null;
        return .{ .module = m, .decl = d };
    }
    return null;
}

/// The API default method declared at `pos` in module `m`, with its
/// API as its owner.
fn apiDefaultAt(m: *const lib.modules.Module, pos: u32) ?Callee {
    if (m.ir == .nil) return null;
    for (ir.Module.decls(m.ir)) |d0| {
        const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
        if (!d.isKind(.api)) continue;
        for (ir.rest(d, .members)) |c0| {
            const c = if (c0.isKind(.@"pub")) ir.Pub.decl(c0) else c0;
            if (!c.isKind(.fun) and !c.isKind(.sub)) continue;
            const n = ir.get(c, .name);
            if (n != .src or n.src.pos != pos or ir.get(c, .body) == .nil) continue;
            return .{ .module = m, .decl = c, .owner = d };
        }
    }
    return null;
}

/// Whether a generic body, and every generic body it calls at its own
/// type parameters, never copies a value of a type parameter: the body
/// lowers and checks clean in generic mode (SPEC "Generic bodies"). A
/// body on the way (recursion) is assumed not to copy.
fn copiesNoT(a: std.mem.Allocator, c: Callee) Error!bool {
    const key = .{ @as(u32, @intCast(c.module.id)), c.module.parser.span(c.decl).start };
    if (copies_memo.get(key)) |known| return known != .some;
    try copies_memo.put(memo_a, key, .pending);
    const saved_reason = abstain_reason;
    defer abstain_reason = saved_reason;
    var l: Lowerer = .{
        .a = a,
        .ctx = c.module.sema,
        .parser = c.module.parser,
        .src = c.module.source,
        .kinds = kinds.Kinds.init(a, c.module.sema, true),
        .planned = true,
        .module = c.module,
    };
    var ok = true;
    l.run(.{ .name = "", .decl = c.decl, .owner = c.owner, .generic_owner = c.owner != .nil }) catch |err| switch (err) {
        error.Found, error.Abstain => ok = false,
        else => |x| return x,
    };
    if (ok and l.f.early != null) ok = false;
    if (ok) try l.finish();
    if (ok and try flow.check(a, &l.f) != null) ok = false;
    if (ok and (l.copies_t or l.f.unsure != null)) ok = false;
    if (ok) for (l.t_calls.items) |dep| {
        if (!try copiesNoT(a, dep)) {
            ok = false;
            break;
        }
    };
    try copies_memo.put(memo_a, key, if (ok) .none else .some);
    return ok;
}

/// What a generic body does at an instance whose associated type `assoc`
/// (`S.Item`, a symbol of the body's module) may view memory its base
/// owns: lowered and checked again with a value of a type that reaches
/// `assoc` carrying its loans (`Kinds.item`), as such a value views its
/// base (SPEC "Generic bodies"). `found` when that check finds a broken
/// rule: the body holds such a value past a change of its base.
/// `unknown` when the body abstains, or passes its parameters to other
/// generic bodies, whose items it does not follow.
fn itemFinding(a: std.mem.Allocator, c: Callee, assoc: sema.SymbolId) Error!ItemCheck {
    const key = .{ @as(u32, @intCast(c.module.id)), c.module.parser.span(c.decl).start, assoc };
    if (item_memo.get(key)) |known| return if (known == .pending) .clean else known;
    try item_memo.put(memo_a, key, .pending);
    const saved_reason = abstain_reason;
    defer abstain_reason = saved_reason;
    var l: Lowerer = .{
        .a = a,
        .ctx = c.module.sema,
        .parser = c.module.parser,
        .src = c.module.source,
        .kinds = kinds.Kinds.init(a, c.module.sema, true),
        .planned = true,
        .module = c.module,
    };
    l.kinds.item = assoc;
    var result: ItemCheck = .clean;
    l.run(.{ .name = "", .decl = c.decl, .owner = c.owner, .generic_owner = c.owner != .nil }) catch |err| switch (err) {
        error.Found => result = .{ .found = l.f.early.? },
        error.Abstain => result = .unknown,
        else => |x| return x,
    };
    if (result == .clean) if (l.f.early) |e| {
        result = .{ .found = e };
    };
    if (result == .clean) {
        try l.finish();
        if (try flow.check(a, &l.f)) |f| result = .{ .found = f } else if (l.f.unsure != null) result = .unknown;
    }
    if (result == .clean and l.t_calls.items.len > 0) result = .unknown;
    try item_memo.put(memo_a, key, try remembered(result));
    return result;
}

/// What a generic body does at an instance whose type arguments may
/// hold views (a `?String`): lowered and checked again as such an
/// instance (`Lowerer.strict`), where a value of a type parameter's type
/// carries the loans of what it was made or stored from, as a `?String`
/// does. `found` when that check finds a broken rule and the body's own
/// check finds none: the body is right for an instance whose types own
/// what they hold, and at this one may keep a view of memory that
/// changes or ends (SPEC "Generic bodies"). This checks, rather than
/// assumes, what the compiler's instance rules refuse (`requireCallable`:
/// "the generic body holds as a `T` what a `?fun(?String) -> K` gives",
/// "passes ... a view beside a write view of a `K` it holds"). `unknown`
/// when either check abstains.
fn viewFinding(a: std.mem.Allocator, c: Callee) Error!ItemCheck {
    const key = .{ @as(u32, @intCast(c.module.id)), c.module.parser.span(c.decl).start };
    if (view_memo.get(key)) |known| return if (known == .pending) .unknown else known;
    try view_memo.put(memo_a, key, .pending);
    const plain = try bodyFinding(a, c, false);
    const result: ItemCheck = if (plain != .clean) .unknown else try bodyFinding(a, c, true);
    try view_memo.put(memo_a, key, try remembered(result));
    return result;
}

/// The check of generic body `c` alone, as `viewFinding` runs it.
fn bodyFinding(a: std.mem.Allocator, c: Callee, strict: bool) Error!ItemCheck {
    const saved_reason = abstain_reason;
    defer abstain_reason = saved_reason;
    var l: Lowerer = .{
        .a = a,
        .ctx = c.module.sema,
        .parser = c.module.parser,
        .src = c.module.source,
        .kinds = kinds.Kinds.init(a, c.module.sema, true),
        .planned = true,
        .module = c.module,
        .strict = strict,
    };
    l.kinds.strict = strict;
    l.kinds.strict_default = strict and c.owner.isKind(.api);
    var result: ItemCheck = .clean;
    l.run(.{ .name = "", .decl = c.decl, .owner = c.owner, .generic_owner = c.owner != .nil }) catch |err| switch (err) {
        error.Found => result = .{ .found = l.f.early.? },
        error.Abstain => result = .unknown,
        else => |x| return x,
    };
    if (result == .clean) if (l.f.early) |e| {
        result = .{ .found = e };
    };
    if (result == .clean) {
        try l.finish();
        if (try flow.check(a, &l.f)) |f| result = .{ .found = f } else if (l.f.unsure != null) result = .unknown;
    }
    return result;
}

/// Whether generic body `c` stores a value of one of `writes`, associated
/// types that are write views at an instance (Core §5, "Write views are
/// not stored": a `List[M.Item]`), or gives a task that gives one away
/// inside a closure (T2). `unknown` when the body abstains, or passes its
/// parameters to other generic bodies.
fn writeFinding(a: std.mem.Allocator, c: Callee, writes: []const kinds.Held.Var) Error!ItemCheck {
    const saved_reason = abstain_reason;
    defer abstain_reason = saved_reason;
    var l: Lowerer = .{
        .a = a,
        .ctx = c.module.sema,
        .parser = c.module.parser,
        .src = c.module.source,
        .kinds = kinds.Kinds.init(a, c.module.sema, true),
        .planned = true,
        .module = c.module,
        .write_items = writes,
    };
    l.run(.{ .name = "", .decl = c.decl, .owner = c.owner, .generic_owner = c.owner != .nil }) catch |err| switch (err) {
        error.Found => {},
        error.Abstain => return .unknown,
        else => |x| return x,
    };
    // `writes` is asked about by these two rules alone. Another's finding
    // is the body's at every instance, which its own check reports.
    if (l.f.early) |f| if (f.rule == .W1 or f.rule == .T2) return .{ .found = f };
    return if (l.t_calls.items.len > 0 or l.f.unsure != null) .unknown else .clean;
}

const Lowerer = struct {
    a: std.mem.Allocator,
    /// Whether a value of each type asked about stores a write view.
    stores_write: std.AutoHashMapUnmanaged(TypeId, bool) = .empty,
    /// The types those answers of "no" went through.
    stores_none: kinds.Held.Seen = .empty,
    /// In a generic body checked as at an instance: the associated types
    /// that are write views there (`writeFinding`).
    write_items: []const kinds.Held.Var = &.{},
    ctx: *const sema.SemContext,
    parser: *const parser.Parser,
    src: []const u8,
    kinds: kinds.Kinds,
    planned: bool,
    f: core.Func = .{},
    cur: ?BlockId = null,
    vars: std.AutoHashMapUnmanaged(SymbolId, VarId) = .empty,
    regions: std.ArrayList(Region) = .empty,
    /// The region of the scope the statement being lowered stands in,
    /// below its own: where an API object's copy lives (`eval`).
    stmt_scope: usize = 0,
    /// The value being erased to an API object of a copy (`eval`).
    erasing: Sexp = .nil,
    loops: std.ArrayList(Loop) = .empty,
    /// The label of the statement being lowered, from `(labeled ...)`.
    label: ?[]const u8 = null,
    /// The loop being lowered is a value read in place (`?loop`): its
    /// `break` values are viewed into it, as an `if`'s branches are.
    loop_view: bool = false,
    write_params: std.ArrayList(VarId) = .empty,
    /// Roots whose places are being found while an index runs.
    finding: std.ArrayList(VarId) = .empty,
    /// The region of each binding.
    region_of: std.AutoHashMapUnmanaged(VarId, usize) = .empty,
    /// A branching value read where it stands, each leaf read in place:
    /// its var, and the region of the statement that reads it.
    read_leaves: std.AutoHashMapUnmanaged(VarId, usize) = .empty,
    /// While lowering a value block's last value, through the branches
    /// of `if`s in tail position and what `e!` and `e?` give of one: the
    /// block's region. A bare binding of that block or a deeper one
    /// leaves with the value. What a branch only reads or calls on the
    /// way (a condition, a subject, an argument) is no last value.
    tail_floor: ?usize = null,
    /// While a header finds the place its subject names in a value it
    /// made: that value's node, and the var holding it.
    made_root: ?struct { start: u32, end: u32, v: VarId } = null,
    /// While a deferred body is lowered: the loops it may leave start here.
    loop_floor: usize = 0,
    in_defer: bool = false,
    /// While a deferred body is lowered: the first var it declares.
    defer_vars: VarId = 0,
    /// In deferred code: `Op.later`.
    defer_later: []const VarId = &.{},
    /// The names an `errdefer <u` gives up where an error leaves the
    /// function (Core §7).
    given_up: std.AutoHashMapUnmanaged(VarId, void) = .empty,
    /// The scope being left is a match arm's whose guard failed.
    put_back: bool = false,
    /// What a closure called once took: its body owns it (T3).
    taken: std.ArrayList(VarId) = .empty,
    /// The names a header, a pattern, or a function binds for the body
    /// that comes next (`bodyNames`).
    fresh: std.ArrayList(VarId) = .empty,
    /// For the statement being lowered: the names of the body it stands in,
    /// and the statements before it there (`straightAfter`).
    body_names: []const VarId = &.{},
    before: []const Sexp = &.{},
    /// The payloads a pattern binds of a place the function owns.
    owned_payloads: std.AutoHashMapUnmanaged(VarId, void) = .empty,
    /// The elements a `for` binds, each with the var that views what the
    /// loop walks, or null where the loop holds that itself.
    loop_elems: std.AutoHashMapUnmanaged(VarId, ?VarId) = .empty,
    /// The elements a bare `for` binds over an owned place, which are for
    /// use: keeping one is a copy, not a view forwarded (Core s4).
    for_use: std.AutoHashMapUnmanaged(VarId, void) = .empty,
    /// The elements of plain data a read loop binds over a read view (a
    /// source typed as one, or written `?xs`) of an array, a slice, or a
    /// List the loop did not make: `?x` views the slot, as `?xs[i]` does
    /// (SPEC "Names a header binds").
    slot_elems: std.AutoHashMapUnmanaged(VarId, void) = .empty,
    /// The locals a stack closure literal is bound to.
    closure_bindings: std.AutoHashMapUnmanaged(VarId, void) = .empty,
    /// In a generic body: it copies a value whose type holds a type
    /// parameter somewhere, which an instance at an owner cannot allow.
    copies_t: bool = false,
    /// Checking a generic body as an instance whose type parameters may
    /// hold views (`viewFinding`): no store or made value is left to the
    /// compiler's instance check (`typeVarOnly`, `typeVarHolds`), so a
    /// `T` carries the loans of what it was made or stored from.
    strict: bool = false,
    /// A function's own check (`lowerUnit`) goes on past a generic
    /// instance at a view, which it abstains on at the end (`deferred`)
    /// unless the body's check as that instance found a broken rule
    /// (`view_found`, `viewInstance`).
    may_defer: bool = false,
    /// `Unit.tags_out`.
    tags_out: bool = false,
    deferred: ?[]const u8 = null,
    view_found: bool = false,
    /// In a generic body: the generic functions it calls at its own type
    /// parameters, whose bodies its instances also run.
    t_calls: std.ArrayList(Callee) = .empty,
    /// The body is an instance's written form (`instance_prefix`).
    of_instance: bool = false,
    /// The condition `header` is reading, whose top `and` chain narrows
    /// at a `$plain(T)` operand (`inChain`).
    cond_root: Sexp = .nil,
    /// The module the body is in.
    module: ?*const lib.modules.Module = null,
    /// The result type the function or closure declares.
    ret_ty: ?TypeId = null,
    /// While lowering a value the function returns: the result declared
    /// in its place, `ret_ty` or, of several, its part.
    ret_part: ?TypeId = null,
    /// The type parameters the function declares that nothing says copy
    /// (`askedBounds`).
    uncopied: []const sema.SymbolId = &.{},
    /// While a destructure binds a target: the var holding its result,
    /// which the target's `(result_part)` names.
    part: ?VarId = null,

    // ---- the function ---------------------------------------------------

    fn run(self: *Lowerer, unit: Unit) Error!void {
        const decl = unit.decl;
        const kind = decl.kind().?;
        // A generic body is checked once, for every instance (SPEC
        // "Generic bodies").
        self.kinds.generic = unit.generic_owner or ((kind == .fun or kind == .sub) and ir.get(decl, .tparams) != .nil);
        if (self.kinds.generic) try self.askedBounds(unit);
        const entry = try self.newBlock();
        self.cur = entry;
        try self.regions.append(self.a, .{});
        if (kind != .@"test") {
            for (ir.get(decl, .params).items()) |p| try self.param(p);
        }
        if (kind == .fun) if (ir.get(decl, .name) == .src) {
            self.f.from = declaredFrom(self.ctx, ir.get(decl, .name).src.pos);
            // The body is held to the clause as declared.
            if (self.f.from) |*from| for (unit.from_too) |n| {
                from.* |= namedParams(ir.get(decl, .params), n, self.src);
            };
            self.ret_ty = self.declaredReturn(ir.get(decl, .name));
        };
        if ((kind == .fun or kind == .sub) and ir.get(decl, .name) == .src) {
            // What a call of it keeps of its view parameters (Core s7).
            self.f.keeps_named = declaredKeeps(self.ctx, ir.get(decl, .name).src.pos) orelse 0;
            for (self.f.params.items, 0..) |p, i| {
                if (i < 64 and viewParamType(self.ctx, self.f.vars.items[p].ty)) self.f.viewed |= @as(u64, 1) << @intCast(i);
            }
        }
        // One declared `-> Never` gives no value, and never returns.
        self.f.never = kind == .fun and self.ctx.declaredNever(ir.get(decl, .name).src.pos);
        try self.lowerBody(ir.get(decl, .body), kind == .fun and !self.f.never);
    }

    /// A body's statements, its last one its value when it `returns`.
    fn lowerBody(self: *Lowerer, b: Sexp, returns: bool) Error!void {
        const stmts = ir.Block.stmts(b);
        try self.regions.append(self.a, .{});
        const names = try self.bodyNames();
        for (stmts, 0..) |s, i| {
            self.standsIn(names, stmts[0..i]);
            if (returns and i + 1 == stmts.len and self.isValue(s)) {
                try self.reachable();
                try self.retValue(s);
            } else try self.stmt(s);
        }
        if (self.cur != null) try self.ret(&.{}, self.posOf(b), .no);
    }

    /// A closure's body, checked as a function of its own (Core §7):
    /// what it captured holds a value on entry and an external loan for
    /// the closure's life, which its environment owns and never drops
    /// here, unless the closure is called exactly once and owns it; its
    /// parameters are a function's, whose views last one call.
    fn runClosure(self: *Lowerer, e: Sexp) Error!void {
        const ft = switch (self.ctx.types.get(try self.typeOf(e))) {
            .function => |f| f,
            else => return abstain("a closure of an unusual type"),
        };
        self.cur = try self.newBlock();
        try self.regions.append(self.a, .{});
        for (sema.captureList(ir.Lambda.captures(e))) |cap| {
            const leaf = sema.captureNameNode(cap) orelse return abstain("an unusual capture");
            const sym_id = self.ctx.symbolOf(leaf) orelse return abstain("a capture without a symbol");
            const sym = self.ctx.symbols.items[sym_id];
            const v = try self.newVar(sym.name, sym.ty, false, leaf.src.pos);
            self.f.vars.items[v].param = true;
            // A closure called exactly once takes what it owns of its
            // captures, as a function takes a parameter given by value.
            self.f.vars.items[v].capture = !self.ctx.isOnceCapture(sym_id);
            try self.vars.put(self.a, sym_id, v);
            try self.f.params.append(self.a, v);
            if (self.f.vars.items[v].kind == .write_view) try self.write_params.append(self.a, v);
            if (self.f.vars.items[v].owes()) try self.taken.append(self.a, v);
            try self.fresh.append(self.a, v);
        }
        for (ir.Lambda.params(e).items()) |p| {
            try self.param(p);
            const v = self.f.params.items[self.f.params.items.len - 1];
            self.f.vars.items[v].call_only = true;
        }
        self.ret_ty = ft.returns;
        try self.lowerBody(ir.Lambda.body(e), self.ctx.types.get(ft.returns) != .void);
    }

    /// The result type of the function or method named at `name`.
    fn declaredReturn(self: *Lowerer, name: Sexp) ?TypeId {
        return if (self.declaredType(name)) |f| f.returns else null;
    }

    /// The type of the function or method `name` declares.
    fn declaredType(self: *Lowerer, name: Sexp) ?sema.FunctionType {
        const pos = name.src.pos;
        const fn_ty = if (self.ctx.symbolOf(name)) |id| self.ctx.symbols.items[id].ty else method: {
            for (self.ctx.symbols.items) |sym| {
                for (sym.fields orelse &.{}) |f| if (f.is_method and f.decl_pos == pos) break :method f.ty;
            }
            return null;
        };
        return switch (self.ctx.types.get(fn_ty)) {
            .function => |f| f,
            else => null,
        };
    }

    /// The type a function's result takes from a value `e` of type `ty`:
    /// a view of a value that copies, returned where that value is the
    /// result, is copied out (Core §4), as a typed binding copies it.
    fn resultType(self: *Lowerer, ty: TypeId) Error!TypeId {
        return self.resultTypeAs(ty, self.ret_ty);
    }

    /// The type of the var a `return e` leaves by (`viewedAs`).
    fn viewedResultType(self: *Lowerer, e: Sexp) Error!TypeId {
        return self.viewedAs(e, try self.resultType(try self.typeOf(e)), self.ret_ty);
    }

    /// The type `e`, of type `ty`, leaves by where a result declared
    /// `declared` goes: `declared` where `e` goes as a view there
    /// (`bareView`), so the var carries the view's loans past the
    /// regions the return leaves (Core s3, s7), as `k = v` then `return
    /// k` does; a `T` var would carry none.
    fn viewedAs(self: *Lowerer, e: Sexp, ty: TypeId, declared: ?TypeId) Error!TypeId {
        const rt = declared orelse return ty;
        return if (try self.bareView(e, rt) != null) rt else ty;
    }

    /// The read view a bare place `e` goes as where a value of type
    /// `declared` goes, a read view of `e`'s type, alone or in an
    /// optional or a fallible: a result, or a field of an object or a
    /// payload a call makes (`fieldView`). A bare place where a view
    /// goes is viewed there (Core s4), and a binding that sees a payload
    /// where it stands (`match lv.o` / `.some(v)`, an alias that holds
    /// views) goes as the view it is (s1), as `k = v` keeps it. Null for
    /// a value that holds views itself, which is copied, and for a bare
    /// `for`'s element over an owned value, which is for use.
    fn bareView(self: *Lowerer, e: Sexp, declared: TypeId) Error!?TypeId {
        if (!self.isPlaceSyntax(e)) return null;
        const x = self.rootVar(e) orelse return null;
        if (self.for_use.contains(x)) return null;
        const ty = try self.typeOf(e);
        if ((try self.kinds.of(ty)).holds_views) return null;
        return self.viewUnder(declared, ty);
    }

    /// The read view of a `ty` that `declared` is, alone or in an optional
    /// or a fallible; else null.
    fn viewUnder(self: *Lowerer, declared: TypeId, ty: TypeId) ?TypeId {
        var w = declared;
        while (true) switch (self.ctx.types.get(w)) {
            .optional => |inner| w = inner,
            .fallible => |f| w = f.ok,
            else => break,
        };
        return switch (self.ctx.types.get(w)) {
            .read_view => |inner| if (inner == ty) w else null,
            else => null,
        };
    }

    /// Whether `ty` is a view, alone or in an optional or a fallible.
    fn isViewUnder(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .optional => |inner| self.isViewUnder(inner),
            .fallible => |f| self.isViewUnder(f.ok),
            .read_view, .write_view => true,
            else => false,
        };
    }

    /// The bare place `e` viewed where `bareView` says it goes as `w`.
    fn viewBare(self: *Lowerer, e: Sexp, w: TypeId) Error!VarId {
        const p = try self.place(e) orelse return abstain("an unusual place viewed bare");
        return self.viewPlace(p, .read, e, w);
    }

    /// `resultType` for a result declared `declared`: one of several.
    fn resultTypeAs(self: *Lowerer, ty: TypeId, declared: ?TypeId) Error!TypeId {
        const result = declared orelse return ty;
        const inner = switch (self.ctx.types.get(ty)) {
            .read_view, .write_view => |inner| inner,
            else => return ty,
        };
        if (self.ctx.types.get(inner) == .slice) return ty;
        var value = result;
        while (true) switch (self.ctx.types.get(value)) {
            .optional => |i| value = i,
            .fallible => |i| value = i.ok,
            else => break,
        };
        if (self.isRef(value) or self.ctx.types.get(value) == .slice) return ty;
        if (!(try self.kinds.of(inner)).kind.copies()) return ty;
        return result;
    }

    fn param(self: *Lowerer, p: Sexp) Error!void {
        if (p == .src) return self.paramNamed(p);
        const name = switch (p.kind() orelse return abstain("an unusual parameter")) {
            .@":", .default => ir.get(p, .name),
            .read, .write, .move => ir.get(p, .operand),
            else => return abstain("an unusual parameter"),
        };
        return self.paramNamed(name);
    }

    fn paramNamed(self: *Lowerer, name: Sexp) Error!void {
        const sym_id = self.ctx.symbolOf(name) orelse return abstain("a parameter without a symbol");
        const sym = self.ctx.symbols.items[sym_id];
        const v = try self.newVar(sym.name, sym.ty, false, name.src.pos);
        try self.writtenType(sym.ty, name.src.pos);
        self.f.vars.items[v].param = true;
        // A function value passed by value is a function or a closure
        // that carries no loan: a stack closure is only viewed (`?fun`).
        if (self.ctx.types.get(sym.ty) == .function) self.f.vars.items[v].holds_views = false;
        try self.vars.put(self.a, sym_id, v);
        try self.f.params.append(self.a, v);
        try self.fresh.append(self.a, v);
        // The caller owns what a view parameter sees; an owned parameter
        // is dropped where the function ends (Core s3).
        if (self.f.vars.items[v].kind == .owning) try self.regions.items[0].vars.append(self.a, v);
        if (self.f.vars.items[v].kind == .write_view) try self.write_params.append(self.a, v);
    }

    /// The last statement of a `fun` is its value unless it is a
    /// statement form or a jump. A loop, labeled or not, is a value when
    /// a `break` leaves it with one (SPEC "Loops as values"): the type
    /// the checker gave it, which a loop that gives none has not.
    fn isValue(self: *const Lowerer, s: Sexp) bool {
        const k = s.kind() orelse return true;
        if (self.ctx.neverReturns(s)) return false;
        return switch (k) {
            .@"while" => self.loopValueType(s) != null,
            .labeled => self.loopValueType(ir.Labeled.stmt(s)) != null,
            .set, .destructure, .drop, .pass, .rarely, .@"for", .@"return", .@"break", .@"continue", .panic, .@"defer", .@"errdefer", .gives_up => false,
            .@"if" => ir.If.@"else"(s) != .nil,
            .raw_block => blk: {
                const stmts = ir.Block.stmts(ir.RawBlock.body(s));
                break :blk stmts.len > 0 and self.isValue(stmts[stmts.len - 1]);
            },
            else => true,
        };
    }

    /// The type of the value loop `s` gives, or null for a loop that
    /// gives none (or no loop).
    fn loopValueType(self: *const Lowerer, s: Sexp) ?TypeId {
        if (!s.isKind(.@"while") and !s.isKind(.@"for")) return null;
        const ty = self.ctx.typeOf(s) orelse return null;
        return if (ty == self.ctx.types.void_id) null else ty;
    }

    // ---- blocks and vars ------------------------------------------------

    fn newBlock(self: *Lowerer) Error!BlockId {
        try self.f.blocks.append(self.a, .{});
        return @intCast(self.f.blocks.items.len - 1);
    }

    /// The block ops go to; after a jump, a fresh one nothing reaches.
    fn block(self: *Lowerer) Error!*core.Block {
        if (self.cur == null) self.cur = try self.newBlock();
        return &self.f.blocks.items[self.cur.?];
    }

    fn emit(self: *Lowerer, op: core.Op) Error!void {
        const b = try self.block();
        var put = op;
        put.later = self.defer_later;
        put.slices = op.slices or self.givenAsSlice(op);
        try b.ops.append(self.a, put);
    }

    /// Whether `op` puts a view of a List or an array where the type of
    /// what takes it is not one: it goes there as a slice of the elements
    /// (`v: []Int = p`, `v.r = p`, `[p, p]` of a `p: ?List[Int]`).
    fn givenAsSlice(self: *Lowerer, op: core.Op) bool {
        switch (op.what) {
            .copy, .move, .assign, .make => {},
            else => return false,
        }
        const to = self.f.vars.items[op.def orelse op.weak orelse return false].ty;
        for ([_][]const VarId{ op.reads, op.moves }) |g| for (g) |v| {
            const from = self.f.vars.items[v].ty;
            if (from != to and self.isRef(from) and self.isElements(from)) return true;
        };
        return false;
    }

    /// Whether `ty` is a List or an array, or a view of one, whose
    /// elements a slice views.
    fn isElements(self: *Lowerer, ty: TypeId) bool {
        return self.isList(ty) or self.ctx.types.get(sema.unwrapViews(self.ctx, ty)) == .array;
    }

    fn goto(self: *Lowerer, target: BlockId) Error!void {
        const b = try self.block();
        try b.succs.append(self.a, target);
        self.cur = null;
    }

    fn branch(self: *Lowerer, t: BlockId, e: BlockId) Error!void {
        const b = try self.block();
        try b.succs.append(self.a, t);
        try b.succs.append(self.a, e);
        self.cur = null;
    }

    fn newVar(self: *Lowerer, name: []const u8, ty: TypeId, hidden: bool, pos: u32) Error!VarId {
        try self.storesNoWrite(ty, pos);
        const info = try self.kinds.of(ty);
        if (info.unsupported) |why| return abstain(why);
        try self.f.vars.append(self.a, .{
            .name = name,
            .ty = ty,
            .kind = info.kind,
            .holds_views = info.holds_views,
            .holds_pointers = info.holds_pointers,
            .holds_writes = info.holds_writes,
            .marked = (info.kind == .write_view or info.holds_writes) and self.viewsMarked(ty),
            .drop_reads = info.drop_reads,
            .hidden = hidden,
            .task = sema.isTask(self.ctx, ty),
            .gives_write = sema.isTask(self.ctx, ty) and try self.givesWrite(ty),
            .holds_task = info.holds_task,
            .can_fail = self.canFail(ty),
            .pos = pos,
        });
        return @intCast(self.f.vars.items.len - 1);
    }

    /// Whether `ty` is a task, or a set of tasks, that can fail (T3).
    fn canFail(self: *const Lowerer, ty: TypeId) bool {
        const of = switch (self.ctx.types.get(ty)) {
            .parameterized_nominal => |pn| pn,
            else => return false,
        };
        if (!sema.isTask(self.ctx, ty) and !sema.isTaskSet(self.ctx, ty)) return false;
        return of.args.len == 1 and self.ctx.types.get(of.args[0]) == .fallible;
    }

    /// `v`, an optional's or a fallible's value found to be there on this
    /// path: a task that can fail in it is held by nothing but the
    /// statement now, until something takes it (T3).
    fn present(self: *Lowerer, v: ?VarId, pos: u32) Error!void {
        const x = v orelse return;
        const vv = self.f.vars.items[x];
        if (!vv.hidden or vv.kind != .owning or vv.alias) return;
        var ty = vv.ty;
        while (true) switch (self.ctx.types.get(ty)) {
            .optional => |inner| ty = inner,
            .fallible => |f| ty = f.ok,
            else => break,
        };
        if (ty != vv.ty and self.canFail(ty)) try self.emit(.{ .pos = pos, .what = .use, .asks = try self.one(x) });
    }

    /// A call's results on the path where it failed, or gave `none`.
    fn absent(self: *Lowerer, parts: []const VarId, pos: u32) Error!void {
        for (parts) |p| if (self.f.vars.items[p].owes()) return self.emit(.{ .pos = pos, .what = .use, .absent = parts });
    }

    /// The names bound for the body whose statements are lowered next.
    fn bodyNames(self: *Lowerer) Error![]const VarId {
        defer self.fresh = .empty;
        return self.fresh.items;
    }

    /// The next statement stands in a body of `names`, after `before`.
    fn standsIn(self: *Lowerer, names: []const VarId, before: []const Sexp) void {
        self.body_names = names;
        self.before = before;
    }

    /// The name an `errdefer <u` gives up; null for any other `errdefer`,
    /// one with a block or parentheses included (Core §7, "one form").
    fn givesUp(self: *Lowerer, s: Sexp) ?Sexp {
        if (!s.isKind(.gives_up)) return null;
        const name = ir.get(s, .name);
        if (name != .src) return null;
        // The word, then `<`, then the name: read back from the name.
        var line = std.mem.trimEnd(u8, self.src[0..name.src.pos], " ");
        if (!std.mem.endsWith(u8, line, "<")) return null;
        line = std.mem.trimEnd(u8, line[0 .. line.len - 1], " ");
        return if (std.mem.endsWith(u8, line, "errdefer")) name else null;
    }

    /// Deferred code that drops a name it did not declare is refused where
    /// it is written, run by some exit or not.
    fn dropsNoOuter(self: *Lowerer, body: Sexp) Error!void {
        for (if (body.isKind(.block)) ir.Block.stmts(body) else &.{body}) |s| {
            if (!s.isKind(.drop) or ir.Drop.target(s) != .src) continue;
            const x = self.varOf(ir.Drop.target(s)) orelse continue;
            return self.found(.B2, self.posOf(s), "deferred code does not move or drop `{s}`, which it did not declare", .{self.f.vars.items[x].name});
        }
    }

    /// Whether the statement being lowered stands straight after `x` is
    /// declared: right after the statement that declares it, or first in the
    /// body that `x` is a name of, with only other `errdefer <u` between
    /// (Core §7).
    fn straightAfter(self: *Lowerer, sym: SymbolId, x: VarId) bool {
        var n = self.before.len;
        while (n > 0 and self.givesUp(self.before[n - 1]) != null) n -= 1;
        // `rarely`, a block's first line, never changes what a program means.
        if (n == 1 and self.before[0].isKind(.rarely)) n = 0;
        if (n == 0) return std.mem.findScalar(VarId, self.body_names, x) != null;
        const s = self.before[n - 1];
        if (s.isKind(.set)) return self.declaresIt(s, sym);
        if (!s.isKind(.destructure)) return false;
        for (ir.Destructure.targets(s).items()) |t| if (t.isKind(.set) and self.declaresIt(t, sym)) return true;
        return false;
    }

    /// Whether `s`, an assignment, declares `sym`.
    fn declaresIt(self: *Lowerer, s: Sexp, sym: SymbolId) bool {
        const target = ir.Set.target(s);
        return target == .src and self.ctx.symbolOf(target) == sym and self.ctx.symbols.items[sym].decl_pos == target.src.pos;
    }

    /// `errdefer <u` (Core §7): `u` is given up where an error leaves the
    /// function. It drops nothing itself: what `u` holds there is dropped in
    /// its turn, as without the line. It names, once, what the body owns and
    /// may drop with `<u`: no plain data, view, or element a loop walks.
    /// What a type parameter stands for may be plain data in an instance.
    fn giveUp(self: *Lowerer, s: Sexp) Error!void {
        const pos = self.posOf(s);
        if (self.givesUp(s) == null) return abstain("an `errdefer <u` not written so");
        const sym = self.ctx.givenUp(s) orelse {
            // The front end names nothing for a line it refused as the second.
            var n = self.before.len;
            while (n > 0) : (n -= 1) {
                const other = self.givesUp(self.before[n - 1]) orelse break;
                const name = leafText(self.givesUp(s).?, self.src);
                if (std.mem.eql(u8, leafText(other, self.src), name)) return self.found(.B2, pos, "`errdefer <{s}` is written once", .{name});
            }
            return abstain("an `errdefer <u` of no name known there");
        };
        const x = self.vars.get(sym) orelse return abstain("an `errdefer <u` of something not a local");
        const xv = self.f.vars.items[x];
        if (!self.straightAfter(sym, x)) return self.found(.B2, pos, "deferred code does not drop `{s}`, which it did not declare: `errdefer <{s}` stands straight after `{s}` is declared", .{ xv.name, xv.name, xv.name });
        if (self.viewOfCaller(x)) return self.found(.C5, pos, "a parameter's view is the caller's; it is not dropped here", .{});
        try self.keptByClosure(x, pos);
        if (self.given_up.contains(x)) return self.found(.B2, pos, "`errdefer <{s}` is written once", .{xv.name});
        if (self.loop_elems.contains(x)) return self.found(.C7, pos, "`{s}` is an element of what the loop walks, which keeps it", .{xv.name});
        if (!self.of_instance and self.ctx.types.get(xv.ty) != .type_var) switch (xv.kind) {
            .plain, .read_view, .write_view => return self.found(.B2, pos, "`errdefer <{s}` gives up nothing: the body owns nothing in `{s}`", .{ xv.name, xv.name }),
            else => {},
        };
        if (xv.alias) return self.found(.C7, pos, "a payload seen through a view is not dropped; take the subject with `<`", .{});
        try self.given_up.put(self.a, x, {});
    }

    /// Whether `x` is a parameter's view, which its caller owns (SPEC §7
    /// "Drop").
    fn viewOfCaller(self: *Lowerer, x: VarId) bool {
        const xv = self.f.vars.items[x];
        return xv.param and self.ctx.types.get(xv.ty) != .string_view and !self.standsForText(xv.ty) and xv.kind != .owning and xv.kind != .plain;
    }

    /// Whether `ty` is a task that gives a write view, or a view of one.
    fn givesWrite(self: *Lowerer, ty: TypeId) Error!bool {
        const t = sema.unwrapViews(self.ctx, ty);
        if (!sema.isTask(self.ctx, t)) return false;
        var held: kinds.Held = .{ .a = self.a, .writes = self.write_items };
        const writes = try held.storesWrite(self.ctx, t, null, false);
        if (!writes) if (held.unread) |why| return abstain(why);
        return writes;
    }

    /// Core §5: a type that is written stores no write view, nor is it a
    /// task's that gives one.
    /// The compiler refuses such a type as a type error, written out or by an
    /// instance's types, and a module with one is not judged, so no program
    /// reaches this: it stands for a compiler that would let one through.
    fn writtenType(self: *Lowerer, ty: TypeId, pos: u32) Error!void {
        if (try self.givesWrite(ty)) return self.found(.W1, pos, "the type of a task that gives a write view, `{s}`, is never written (Core §5)", .{try sema.formatTypeIn(self.ctx, self.a, ty)});
    }

    /// Core §5: no type parameter stands for a write view, nor for a task
    /// that gives one, or for anything that would store either.
    fn standsForNoWrite(self: *Lowerer, type_args: []const TypeId, pos: u32) Error!void {
        for (type_args) |t| {
            if (t == sema.type_invalid or self.ctx.types.get(t) == .ct_value) continue;
            var held: kinds.Held = .{ .a = self.a, .writes = self.write_items };
            if (try held.storesWrite(self.ctx, t, null, true)) return self.found(.W1, pos, "a type parameter stands for `{s}`, which is or stores a write view (Core §5)", .{try sema.formatTypeIn(self.ctx, self.a, t)});
            if (held.unread) |why| return abstain(why);
        }
    }

    /// Core §5, "Write views are not stored". A task does not store the
    /// write view it gives; it may give nothing that stores one.
    fn storesNoWrite(self: *Lowerer, given: TypeId, pos: u32) Error!void {
        const ty = if (try self.givesWrite(given)) sema.taskResult(self.ctx, sema.unwrapViews(self.ctx, given)).? else given;
        const got = try self.stores_write.getOrPut(self.a, ty);
        if (!got.found_existing) {
            got.value_ptr.* = false;
            var held: kinds.Held = .{ .a = self.a, .writes = self.write_items, .seen = self.stores_none };
            got.value_ptr.* = try held.storesWrite(self.ctx, ty, null, false);
            if (!got.value_ptr.*) if (held.unread) |why| {
                _ = self.stores_write.remove(ty);
                self.stores_none = .empty;
                return abstain(why);
            };
            self.stores_none = if (got.value_ptr.*) .empty else held.seen;
        }
        if (got.value_ptr.*) return self.found(.W1, pos, "a value of type `{s}` stores a write view (Core §5)", .{try sema.formatTypeIn(self.ctx, self.a, ty)});
    }

    /// A statement temporary, dropped where its statement ends.
    fn temp(self: *Lowerer, ty: TypeId, pos: u32) Error!VarId {
        const v = try self.newVar("temporary", ty, true, pos);
        try self.regions.items[self.tempRegion()].vars.append(self.a, v);
        return v;
    }

    /// The region a temporary made here is dropped with: its statement's,
    /// around those of the names a value's branch binds.
    fn tempRegion(self: *const Lowerer) usize {
        var r = self.regions.items.len - 1;
        while (self.regions.items[r].names_only) r -= 1;
        return r;
    }

    /// A temporary holding a view the lowering makes (an implicit read
    /// view), whatever the node's type says.
    fn viewTemp(self: *Lowerer, ty: TypeId, kind: kinds.Kind, pos: u32) Error!VarId {
        const v = try self.temp(ty, pos);
        self.f.vars.items[v].kind = kind;
        self.f.vars.items[v].holds_views = true;
        self.f.vars.items[v].holds_pointers = true;
        self.f.vars.items[v].drop_reads = false;
        return v;
    }

    fn typeOf(self: *Lowerer, e: Sexp) Error!TypeId {
        return self.ctx.typeOf(e) orelse abstain(if (e.kind()) |k| switch (k) {
            inline else => |t| "an expression without a type: " ++ @tagName(t),
        } else "an expression without a type: a name");
    }

    /// `f(x)&`: each API object its self and arguments hold goes to the
    /// task as its form's row lets it (rule T1, `kinds.objectBlocker`): a
    /// part given as a read view, `?x`, or a name or path written bare (a
    /// view copied, or an owner viewed implicitly) is read there; one
    /// moved, cloned, given as a write view, or made in the call is given.
    fn taskObjects(self: *Lowerer, e: Sexp) Error!void {
        const callee = ir.Call.callee(e);
        var parts: std.ArrayList(Sexp) = .empty;
        if (callee.isKind(.member)) try parts.append(self.a, ir.Member.object(callee));
        for (ir.Call.args(e)) |arg| try parts.append(self.a, if (arg.isKind(.kwarg)) ir.get(arg, .value) else arg);
        for (parts.items) |part| {
            // A value erased where it is passed goes as the object it
            // becomes, by that object's braces (Core §4).
            const ty = if (self.ctx.erasureOf(part)) |er| er.view else self.ctx.typeOf(part) orelse continue;
            const bare = part == .src or part.isKind(.member);
            const shares = part.isKind(.read) or (bare and self.ctx.types.get(ty) != .write_view);
            _ = (try kinds.objectBlocker(self.ctx, ty, shares)) orelse continue;
            const span = self.parser.span(part);
            return self.found(.T1, self.posOf(part), "`{s}` goes to a task, and an API object it holds names no bound its form crosses by", .{self.src[span.start..@min(span.end, self.src.len)]});
        }
    }

    fn posOf(self: *Lowerer, e: Sexp) u32 {
        return switch (e) {
            .src => |s| s.pos,
            .list => self.parser.span(e).start,
            else => 0,
        };
    }

    fn found(self: *Lowerer, rule: core.Rule, pos: u32, comptime fmt: []const u8, args: anytype) Error {
        if (self.f.early == null) self.f.early = .{ .rule = rule, .pos = pos, .reason = try self.a.print(fmt, args) };
        return error.Found;
    }

    fn pushRegion(self: *Lowerer) Error!void {
        try self.regions.append(self.a, .{});
    }

    /// The innermost `n` regions hold the names of a value's branch
    /// (`Region.names_only`), which are bound.
    fn namesOnly(self: *Lowerer, n: usize) void {
        for (self.regions.items[self.regions.items.len - n ..]) |*r| r.names_only = true;
    }

    /// Leave a region at `pos`: drop its vars, last first, the ones with
    /// nothing to drop after all others (`keepsValue`), running each
    /// `defer` it reached where it was written among them, and each
    /// `errdefer` too on an exit that fails (Core §7: they run where
    /// their scope ends; the code there is inlined at every exit, so the
    /// checks apply to it as written).
    fn killRegion(self: *Lowerer, r: Region, pos: u32, fails: bool) Error!void {
        var di = r.defers.items.len;
        var i = r.vars.items.len;
        while (true) {
            while (di > 0 and r.defers.items[di - 1].at >= i) {
                di -= 1;
                const d = r.defers.items[di];
                if (d.err and !fails) continue;
                const outer = self.defer_later;
                defer self.defer_later = outer;
                var later: std.ArrayList(VarId) = .empty;
                try later.appendSlice(self.a, outer);
                for (r.vars.items[d.at..]) |v| if (self.keepsValue(v)) try later.append(self.a, v);
                self.defer_later = later.items;
                try self.runDeferred(d.body);
            }
            if (i == 0) break;
            i -= 1;
            const v = r.vars.items[i];
            if (!self.keepsValue(v)) try self.emit(.{ .pos = pos, .what = .kill, .kill = v, .scope_end = true, .given_up = self.put_back or (fails and self.given_up.contains(v)) });
        }
        i = r.vars.items.len;
        while (i > 0) {
            i -= 1;
            if (self.keepsValue(r.vars.items[i])) try self.emit(.{ .pos = pos, .what = .kill, .kill = r.vars.items[i], .scope_end = true });
        }
    }

    /// A name with nothing to drop keeps its value until every drop in
    /// its block has run (Core §2, "Drop points").
    fn keepsValue(self: *const Lowerer, v: VarId) bool {
        const x = self.f.vars.items[v];
        return !x.hidden and x.kind.copies();
    }

    /// A deferred body at one exit: its own statements, which may not
    /// leave it (a jump or a propagation out of deferred code is the
    /// compiler's to reject; the oracle leaves such a function alone).
    fn runDeferred(self: *Lowerer, body: Sexp) Error!void {
        if (self.cur == null) return;
        const saved_floor = self.tail_floor;
        const saved_label = self.label;
        const saved_made = self.made_root;
        const saved_loops = self.loop_floor;
        const saved_in = self.in_defer;
        const saved_vars = self.defer_vars;
        const saved_fresh = self.fresh;
        const saved_names = self.body_names;
        const saved_before = self.before;
        self.fresh = .empty;
        defer {
            self.fresh = saved_fresh;
            self.standsIn(saved_names, saved_before);
            self.defer_vars = saved_vars;
            self.tail_floor = saved_floor;
            self.label = saved_label;
            self.made_root = saved_made;
            self.loop_floor = saved_loops;
            self.in_defer = saved_in;
        }
        self.tail_floor = null;
        self.label = null;
        self.made_root = null;
        self.loop_floor = self.loops.items.len;
        self.in_defer = true;
        self.defer_vars = @intCast(self.f.vars.items.len);
        try self.pushRegion();
        if (body.isKind(.block)) {
            for (ir.Block.stmts(body), 0..) |s, i| {
                self.standsIn(&.{}, ir.Block.stmts(body)[0..i]);
                try self.stmt(s);
            }
        } else {
            self.standsIn(&.{}, &.{});
            try self.stmt(body);
        }
        try self.popRegion(self.posOf(body));
    }

    fn popRegion(self: *Lowerer, pos: u32) Error!void {
        const r = self.regions.pop().?;
        if (self.cur != null) try self.killRegion(r, pos, false);
    }

    /// Leave every region above `depth`, innermost first (a jump, or a
    /// return that fails or not).
    fn unwind(self: *Lowerer, depth: usize, pos: u32, fails: bool) Error!void {
        var i = self.regions.items.len;
        while (i > depth) {
            i -= 1;
            try self.killRegion(self.regions.items[i], pos, fails);
        }
    }

    /// Whether a region on the stack has reached an `errdefer`.
    fn hasErrdefer(self: *Lowerer) bool {
        for (self.regions.items) |r| for (r.defers.items) |d| if (d.err) return true;
        return false;
    }

    fn varOf(self: *Lowerer, leaf: Sexp) ?VarId {
        const sym = self.ctx.symbolOf(leaf) orelse return null;
        return self.vars.get(sym);
    }

    /// Declare the binding a leaf names in a region: a statement's
    /// binding goes to the scope under the statement's own temporaries
    /// (`under` 1); a pattern's or loop's to the region on top.
    fn bind(self: *Lowerer, leaf: Sexp, under: usize) Error!VarId {
        const sym_id = self.ctx.symbolOf(leaf) orelse return abstain("a binding without a symbol");
        const sym = self.ctx.symbols.items[sym_id];
        const v = try self.newVar(sym.name, sym.ty, false, leaf.src.pos);
        try self.vars.put(self.a, sym_id, v);
        const r = self.regions.items.len - 1 - under;
        try self.regions.items[r].vars.append(self.a, v);
        try self.region_of.put(self.a, v, r);
        if (under == 0) try self.fresh.append(self.a, v);
        return v;
    }

    // ---- statements -----------------------------------------------------

    fn stmt(self: *Lowerer, s: Sexp) Error!void {
        try self.reachable();
        const saved_scope = self.stmt_scope;
        // A statement is no block's last value, even inside one (an arm's
        // earlier statements): a bare binding in it leaves with nothing
        // (Core s1: only "the last value of the function or block that
        // declares `x`" moves it).
        const saved_floor = self.tail_floor;
        defer {
            self.stmt_scope = saved_scope;
            self.tail_floor = saved_floor;
        }
        self.tail_floor = null;
        self.stmt_scope = self.regions.items.len -| 1;
        try self.pushRegion();
        try self.stmtIn(s);
        try self.popRegion(self.posOf(s));
    }

    /// A statement right after a jump is a syntax error the compiler
    /// reports; the oracle leaves such a function alone.
    fn reachable(self: *Lowerer) Error!void {
        if (self.cur == null) return abstain("a statement after a jump");
    }

    fn stmtIn(self: *Lowerer, s: Sexp) Error!void {
        const k = s.kind() orelse {
            _ = try self.eval(s, .read, null);
            return;
        };
        if (k != .labeled and k != .@"while" and k != .@"for" and k != .match) self.label = null;
        switch (k) {
            .set => try self.set(s),
            .destructure => try self.destructure(s),
            .drop => try self.dropStmt(s),
            .pass, .rarely => {},
            .@"if" => try self.ifInto(s, .read, null),
            .match => try self.matchInto(s, .read, null),
            // The loop of a `for` over a chain, with what it holds while
            // it runs.
            .block => try self.blockStmts(s),
            .@"while" => try self.whileStmt(s, null),
            .@"for" => try self.forStmt(s, null),
            .@"return" => {
                const v = ir.Return.value(s);
                if (v == .nil) try self.ret(&.{}, self.posOf(s), .no) else if (v.isKind(.results)) try self.retResults(v) else try self.retValue(v);
            },
            .@"break", .@"continue" => try self.jump(s),
            .panic => try self.panicStmt(s),
            .labeled => {
                const inner = ir.Labeled.stmt(s);
                if (inner.isKind(.block)) return self.labeledBlock(leafText(ir.Labeled.label(s), self.src), inner);
                if (inner.isKind(.raw_block)) return self.labeledBlock(leafText(ir.Labeled.label(s), self.src), ir.RawBlock.body(inner));
                if (!inner.isKind(.@"while") and !inner.isKind(.@"for") and !inner.isKind(.match)) return abstain("an unusual labeled statement");
                self.label = leafText(ir.Labeled.label(s), self.src);
                try self.stmtIn(inner);
            },
            // Registered on the scope under the statement's temporaries;
            // its body runs at the scope's exits (`killRegion`).
            .gives_up => try self.giveUp(s),
            .@"defer", .@"errdefer" => {
                if (k == .@"errdefer") try self.dropsNoOuter(ir.get(s, .body));
                const scope = &self.regions.items[self.regions.items.len - 2];
                try scope.defers.append(self.a, .{ .body = ir.get(s, .body), .err = k == .@"errdefer", .at = scope.vars.items.len });
            },
            // What a `raw` block may do besides is call a builtin of Zig's
            // or an `extern` function; everything else in it is checked
            // as in any block (SPEC §15).
            .raw_block => try self.blockStmts(ir.RawBlock.body(s)),
            // Several results a statement discards, each dropped with it.
            else => if (self.givesResults(s)) {
                _ = try self.resultsValue(s, self.regions.items.len - 1);
            } else {
                _ = try self.eval(s, .read, null);
            },
        }
    }

    /// `x = e`, `x op= e`, `new x = e`, `p.f = e`, `_ = e` (Core §6).
    fn set(self: *Lowerer, s: Sexp) Error!void {
        const op = rig.bindingKindOf(ir.Set.op(s));
        const target = ir.Set.target(s);
        const rhs = ir.Set.value(s);
        const pos = self.posOf(s);
        if (target == .src and std.mem.eql(u8, leafText(target, self.src), "_")) {
            // `_ = e` binds the value to nothing: it is taken, then
            // dropped with the statement; several results each.
            if (self.givesResults(rhs)) {
                _ = try self.resultsValue(rhs, self.regions.items.len - 1);
                return;
            }
            // One written `_ = <t` is given up there, by its `<` (T3).
            const v = try self.eval(rhs, .take, try self.discardedValue(rhs));
            if (rhs.isKind(.move)) if (v) |x| if (self.f.vars.items[x].owes()) try self.absent(try self.one(x), pos);
            return;
        }
        if (assignedThrough(target)) return self.assignThrough(target, rhs, op.operator() != null, pos);
        if (op.operator() != null) return self.compound(target, rhs, pos);
        if (target == .src) {
            const sym_id = self.ctx.symbolOf(target) orelse return abstain("a binding without a symbol");
            const sym = self.ctx.symbols.items[sym_id];
            const declares = op == .shadow or op == .fixed or sym.decl_pos == target.src.pos;
            if (!declares and !self.vars.contains(sym_id)) {
                if (sym.scope == sema.module_scope) try self.reassignable(sym, pos);
                return abstain("an assignment to a name the lowering did not bind");
            }
            if (declares) {
                if (ir.Set.type(s) != .nil) try self.writtenType(sym.ty, pos);
                // The value first, then the binding (Core §6).
                // A stack closure is bound to a local, which is fixed
                // (Core §7, SPEC "Stack closures").
                const lambda = rhs.isKind(.lambda);
                const viewed = if (ir.Set.type(s) == .nil) try self.viewedJoin(rhs) else null;
                const v = if (lambda) try self.closure(rhs, false) else if (viewed) |ty| blk: {
                    const t = try self.viewTemp(ty, .read_view, pos);
                    try self.valueInto(rhs, .take, t);
                    break :blk t;
                } else try self.storedValue(rhs, sym.ty);
                const x = try self.bind(target, 1);
                // It holds the view, whatever type the compiler gave the name.
                if (viewed) |ty| {
                    const xv = &self.f.vars.items[x];
                    const tv = self.f.vars.items[v.?];
                    xv.ty = ty;
                    xv.kind = tv.kind;
                    xv.holds_views = tv.holds_views;
                    xv.holds_pointers = tv.holds_pointers;
                    xv.drop_reads = tv.drop_reads;
                }
                if (lambda) {
                    try self.closure_bindings.put(self.a, x, {});
                    // The binding holds the environment, and drops it.
                    self.f.vars.items[x].drop_reads = self.f.vars.items[v.?].drop_reads;
                }
                try self.emit(.{ .pos = pos, .what = .move, .moves = try self.list(v), .def = x, .binds_task = madeTask(rhs) });
                return;
            }
            const x = self.vars.get(sym_id).?;
            const xv = self.f.vars.items[x];
            const ref = self.isWriteRef(xv.ty);
            // Assigning a view to a name that holds one re-points it
            // (Core §6 "View places"): a binding is reassigned, which a
            // parameter or a fixed binding never is.
            const repoint = ref and try self.pointsAnew(rhs);
            if (!ref or repoint) try self.reassignable(sym, pos);
            if (self.closure_bindings.contains(x)) return self.found(.B1, pos, "a closure binding `{s}` is fixed", .{sym.name});
            if (repoint) {
                // The new view first; the name then holds its loans, and
                // none of the old view's (Core §6). The old view owns
                // nothing, and a view passed on of what it saw carries that
                // loan itself, so nothing here conflicts with it.
                const v = try self.eval(rhs, .take, xv.ty);
                try self.emit(.{ .pos = pos, .what = .assign, .moves = try self.list(v), .def = x });
                return;
            }
            if (ref) {
                // A write view's value is written through (SPEC §7): a
                // `?T` or `!T` of a `T` that copies is read there, as
                // into a field (`readWanted`), so `w = ?a` writes an Int.
                const want = try self.innerOf(xv.ty);
                const v = try self.readWanted(try self.eval(rhs, .take, want), want, pos);
                try self.emit(.{ .pos = pos, .what = .assign, .reads = try self.list(v), .uses = try self.one(x), .weak = x, .through = try self.one(x), .access = .{ .root = x, .deref = true, .kind = .write }, .writes_over = self.canFail(want) });
                return;
            }
            const v = try self.storedValue(rhs, xv.ty);
            // Reassigning a name drops its old value after the new one
            // is made (Core §6): a `drop` body reads the views the old
            // value holds there (Core s6).
            if (xv.drop_reads) try self.emit(.{ .pos = pos, .what = .kill, .kill = x });
            // Reassigning a name drops its old value: no loan of it may
            // be live (Core s5, s6).
            try self.emit(.{ .pos = pos, .what = .assign, .moves = try self.list(v), .def = x, .access = .{ .root = x, .kind = .whole }, .binds_task = madeTask(rhs) });
            return;
        }
        // A field or element: the value first, then the indexes, then
        // the store (Core §6). A place holding a write view is re-pointed
        // by a view and written through by a value (Core §6 "View
        // places", for fields and elements alike).
        const target_ty = try self.typeOf(target);
        const write_in = self.isWriteRef(target_ty) and !try self.pointsAnew(rhs);
        const want = if (write_in) try self.innerOf(target_ty) else target_ty;
        const v = if (try self.bareView(rhs, want)) |w| try self.viewBare(rhs, w) else try self.readWanted(try self.eval(rhs, .take, want), want, pos);
        const p = try self.place(target) orelse return abstain("an assignment to something not a place");
        if (p.via == .read) return abstain("a write through a read view");
        if (p.handle) return abstain("a write through a handle");
        // A store through a write view lands in what the view sees (s6).
        const deref = p.via == .write or write_in;
        const through: []const VarId = if (deref) try self.one(p.root) else &.{};
        try self.emit(.{ .pos = pos, .what = .assign, .moves = try self.list(v), .uses = try self.one(p.root), .weak = p.root, .through = through, .access = .{ .root = p.root, .path = p.loanPath(), .deref = deref, .kind = .write } });
    }

    /// The type of the view a name bound to `e` holds where `e` is an
    /// `if`, a `match`, or a loop each leaf of which has a `?` (Core §8:
    /// `k = ?a if c else ?b`, and `k = ?match n` is a `?` on each arm's
    /// value): `k` views the leaf taken, a number's or a Bool's too. Told
    /// from the leaves, never from the type the compiler gave `k` or `e`,
    /// so one it reads through to a copy is a difference. A `?` before a
    /// method call is the self's, so its leaf is what the call gives. Null
    /// for any other value, and where every leaf is a `Static`.
    fn viewedJoin(self: *Lowerer, e: Sexp) Error!?TypeId {
        var leaves: std.ArrayList(Sexp) = .empty;
        defer leaves.deinit(self.a);
        if (!try self.joinLeaves(e, &leaves)) return null;
        var ty: ?TypeId = null;
        for (leaves.items) |leaf| {
            if (leaf == .nil or self.givesNothing(leaf)) continue;
            if (!leaf.isKind(.read)) return null;
            const x = ir.Read.operand(leaf);
            if (x.isKind(.call) and ir.Call.callee(x).isKind(.member)) return null;
            // A `Static`'s view limits no place: the others' type is the join's.
            const t = self.ctx.typeOf(leaf) orelse return null;
            if (ty == null and sema.unwrapViews(self.ctx, t) != self.ctx.types.static_id) ty = t;
        }
        return ty;
    }

    /// The leaves of `e`, an `if` with an `else`, a `match`, a loop with
    /// `break` values, or a `raw` block, or of one that is such a leaf;
    /// false for any other.
    fn joinLeaves(self: *Lowerer, e: Sexp, out: *std.ArrayList(Sexp)) Error!bool {
        var parts: std.ArrayList(Sexp) = .empty;
        defer parts.deinit(self.a);
        if (e.isKind(.@"if") and ir.If.@"else"(e) != .nil) {
            try parts.append(self.a, blockTail(ir.If.then(e)));
            try parts.append(self.a, blockTail(ir.If.@"else"(e)));
        } else if (e.isKind(.match)) {
            for (ir.Match.arms(e)) |arm| try parts.append(self.a, blockTail(ir.Arm.body(arm)));
        } else if (e.isKind(.raw_block)) {
            try parts.append(self.a, blockTail(ir.RawBlock.body(e)));
        } else if (self.valueLoop(e)) {
            try self.breakValues(e, &parts);
        } else return false;
        for (parts.items) |p| if (!try self.joinLeaves(p, out)) try out.append(self.a, p);
        return true;
    }

    /// Whether leaf `e` ends its path (`return`, `break`, a call that never
    /// returns) or is `none`: no value a name bound to the join holds.
    fn givesNothing(self: *Lowerer, e: Sexp) bool {
        if (e == .src) return std.mem.eql(u8, leafText(e, self.src), "none");
        return switch (e.kind() orelse return false) {
            .@"return", .@"break", .@"continue" => true,
            .call => self.ctx.neverReturns(e),
            else => false,
        };
    }

    /// The value `_ = e` wants of `e`: as `x = e` does (Core s1), a
    /// write view not written `!x`, `<w`, or a call's reads the value it
    /// sees where that copies, and the copy is discarded; of one that
    /// does not, or of elements (`![]T`), it wants the view, which a
    /// write view never copies. Anything else is taken as it is.
    fn discardedValue(self: *Lowerer, e: Sexp) Error!?TypeId {
        if (e.isKind(.write) or e.isKind(.move) or e.isKind(.call)) return null;
        const ty = self.ctx.typeOf(e) orelse return null;
        if (!self.isWriteRef(ty)) return null;
        const inner = try self.innerOf(ty);
        const elems = self.ctx.types.get(inner) == .slice;
        return if (!elems and (try self.kinds.of(inner)).kind.copies()) inner else ty;
    }

    /// A value `v` stored where a `want` goes: a `?T` or `!T` made
    /// there, of a `want` that copies, is read there (SPEC §7
    /// "Second-class views"), and the view that reached it ends with the
    /// read (`v[1] = slot(!v, 0)` stores an `Int`).
    /// The value `rhs` stored in a name of type `want`: a bare place
    /// where a read view of it goes is viewed there (`bareView`), as
    /// `k: ?T = s` views `s` (Core s4).
    fn storedValue(self: *Lowerer, rhs: Sexp, want: TypeId) Error!?VarId {
        if (try self.bareView(rhs, want)) |w| return try self.viewBare(rhs, w);
        return self.eval(rhs, .take, want);
    }

    fn readWanted(self: *Lowerer, v: ?VarId, want: TypeId, pos: u32) Error!?VarId {
        const x = v orelse return null;
        const ty = self.f.vars.items[x].ty;
        if (ty == want or try self.wantedValue(ty, want) != want) return x;
        return try self.readPlainThrough(x, pos);
    }

    /// `f(x) op= value`, where the call gives a write view, or `f(x)? op=
    /// value` and `f(x)! op= value` of an optional or fallible one (Core
    /// §6): `__v = value; w = f(x); w op= __v`. The value first, then the
    /// call, whose view a hidden binding `w` holds to the statement's end,
    /// then a store through `w`, as through a `!T` local.
    fn assignThrough(self: *Lowerer, target: Sexp, rhs: Sexp, compound_op: bool, pos: u32) Error!void {
        const view_ty = try self.typeOf(target);
        if (!self.isWriteRef(view_ty)) return abstain("an assignment through a call that gives no write view");
        var v: ?VarId = null;
        if (compound_op) {
            v = try self.eval(rhs, .read, null);
            if (v) |rv| v = try self.readThrough(rv, pos);
        } else {
            const want = try self.innerOf(view_ty);
            v = try self.readWanted(try self.eval(rhs, .take, want), want, pos);
        }
        const view = try self.eval(target, .take, view_ty) orelse return abstain("a call's write view the lowering did not make");
        const w = try self.temp(view_ty, pos);
        try self.store(w, view, pos);
        if (compound_op) {
            try self.emit(.{ .pos = pos, .what = .assign, .reads = try self.list(v), .uses = try self.one(w), .access = .{ .root = w, .deref = true, .kind = .write } });
            return;
        }
        try self.emit(.{ .pos = pos, .what = .assign, .reads = try self.list(v), .uses = try self.one(w), .weak = w, .through = try self.one(w), .access = .{ .root = w, .deref = true, .kind = .write }, .writes_over = self.canFail(try self.innerOf(view_ty)) });
    }

    /// Whether assignment target `e` is assigned through: a call, or a
    /// call's `?` or `!` (Core §6). Its type decides whether it gives a
    /// write view.
    fn assignedThrough(e: Sexp) bool {
        if (e.isKind(.call)) return true;
        if (e.isKind(.propagate) or e.isKind(.propagate_none)) return ir.get(e, .value).isKind(.call);
        return false;
    }

    /// `q, r = f(x)`: `__res = f(x); q = <__res.0; r = <__res.1`, where
    /// `__res` is a statement temporary holding every result, one var a
    /// result (Core §3). Each target takes its own result, left to
    /// right, by the rule `x = e` has (`set`); a result not yet taken
    /// keeps its loans, and a `_` result stays, dropped with the
    /// statement. On a failure or absence nothing is bound.
    fn destructure(self: *Lowerer, s: Sexp) Error!void {
        const value = ir.Destructure.value(s);
        if (value.isKind(.results)) return abstain("a parallel assignment");
        const targets = ir.Destructure.targets(s).items();
        const parts = try self.resultsValue(value, self.regions.items.len - 1);
        if (parts.len != targets.len) return abstain("several results bound to as many names as they are not");
        for (targets, parts) |tg, p| {
            if (!tg.isKind(.set)) continue;
            self.part = p;
            defer self.part = null;
            try self.set(tg);
        }
    }

    /// The several results a destructure's value gives, each in a var of
    /// region `region`: a call, alone or under `!` or `?`, or with a
    /// `??` or `catch` fallback that jumps.
    fn resultsValue(self: *Lowerer, value: Sexp, region: usize) Error![]const VarId {
        const pos = self.posOf(value);
        const k = value.kind() orelse return abstain("several results from a value that is no call");
        switch (k) {
            .call => return self.callParts(value, region),
            .propagate, .propagate_none => {
                // `e!` and `e?` leave the function on failure or absence,
                // dropping every temporary and binding so far (Core s10);
                // `e!` returns the error its statement holds.
                const slot = if (k == .propagate) try self.errorSlot(ir.get(value, .value), pos) else null;
                const parts = try self.resultsValue(ir.get(value, .value), region);
                const exit = try self.newBlock();
                const on = try self.newBlock();
                try self.branch(on, exit);
                self.cur = exit;
                try self.absent(parts, pos);
                if (slot) |sl| try self.propagateError(sl, pos) else try self.ret(&.{}, pos, .no);
                self.cur = on;
                return parts;
            },
            .@"??", .@"catch" => {
                const left = if (k == .@"??") ir.get(value, .left) else ir.Catch.value(value);
                const handler = if (k == .@"??") ir.get(value, .right) else ir.Catch.handler(value);
                if (!self.ctx.leaves(handler)) return abstain("a fallback of several results that does not jump");
                const slot = if (k == .@"catch") try self.errorSlot(left, pos) else null;
                const parts = try self.resultsValue(left, region);
                const ok = try self.newBlock();
                const other = try self.newBlock();
                try self.branch(ok, other);
                self.cur = other;
                try self.absent(parts, pos);
                // The error a `catch` binds lives in its handler.
                const binds = if (slot) |sl| try self.catchError(sl, ir.Catch.name(value), pos) else false;
                if (handler.isKind(.@"return") or handler.isKind(.panic) or self.ctx.neverReturns(handler)) try self.stmtIn(handler) else try self.jump(handler);
                if (binds) try self.popRegion(pos);
                self.cur = ok;
                return parts;
            },
            else => return abstain("several results from a value that is no call"),
        }
    }

    /// A call that gives several results, each into a new hidden var of
    /// region `region`. The results are made after the call's argument
    /// temporaries, so in one region they are dropped first, the last
    /// made first (Core §3).
    fn callParts(self: *Lowerer, e: Sexp, region: usize) Error![]const VarId {
        const pos = self.posOf(e);
        const tys = sema.resultsOf(self.ctx, try self.typeOf(e)) orelse return abstain("one result bound to several names");
        const parts = try self.a.alloc(VarId, tys.len);
        for (tys, parts) |t, *p| p.* = try self.newVar("a result", t, true, pos);
        _ = try self.call(e, .take, parts);
        try self.regions.items[region].vars.appendSlice(self.a, parts);
        return parts;
    }

    /// Whether `e` gives several results a statement discards: `_ = e`,
    /// or `e` as a statement.
    fn givesResults(self: *Lowerer, e: Sexp) bool {
        const k = e.kind() orelse return false;
        switch (k) {
            .call, .propagate, .propagate_none, .@"??", .@"catch" => {},
            else => return false,
        }
        const ty = self.ctx.typeOf(e) orelse return false;
        return sema.resultsOf(self.ctx, ty) != null;
    }

    /// `if f() as a, b` or `while f() as a, b`: a header, whose
    /// temporaries end with it, calling `f`, whose results hidden vars of
    /// the statement hold through the body (Core §3).
    fn resultsHeader(self: *Lowerer, cond: Sexp) Error![]const VarId {
        const value = ir.AsResults.value(cond);
        if (!value.isKind(.call)) return abstain("several results from a value that is no call");
        try self.pushRegion();
        const parts = try self.callParts(value, self.regions.items.len - 2);
        try self.popRegion(self.posOf(value));
        return parts;
    }

    /// The names an `as` binds to several results: each a new binding
    /// of the body that takes its result; a `_` result stays, dropped
    /// with the statement.
    fn bindParts(self: *Lowerer, names: []const Sexp, parts: []const VarId) Error!void {
        if (names.len != parts.len) return abstain("several results bound to as many names as they are not");
        for (names, parts) |n, p| {
            if (!n.isKind(.set)) continue;
            const leaf = ir.Set.target(n);
            if (leaf != .src) return abstain("an unusual result name");
            const x = try self.bind(leaf, 0);
            try self.store(x, p, leaf.src.pos);
        }
    }

    /// Whether assigning `rhs` to a place holding a write view re-points
    /// it: `rhs` is a new write view (made by `!`, `<w`, a call's), not a
    /// place, whose bare name is read as the value it sees (SPEC §7).
    fn pointsAnew(self: *Lowerer, rhs: Sexp) Error!bool {
        return self.isWriteRef(try self.typeOf(rhs)) and !self.isPlaceSyntax(rhs);
    }

    /// Whether `e`'s type is a view: a `?T`, a `!T`, a slice, or a `?String`.
    fn isViewTyped(self: *Lowerer, e: Sexp) bool {
        const ty = self.ctx.typeOf(e) orelse return false;
        return switch (self.ctx.types.get(ty)) {
            .read_view, .write_view, .slice, .string_view => true,
            else => false,
        };
    }

    /// Whether a loop element of type `et`, bound as `xv`, is a copy of
    /// plain data in a slot: no view itself, and a value that copies, so
    /// `?x` views the slot (SPEC "Names a header binds", "plain data").
    fn slotElem(self: *Lowerer, et: TypeId, xv: core.Var) Error!bool {
        if (xv.alias or xv.ty != et) return false;
        switch (self.ctx.types.get(et)) {
            .read_view, .write_view, .string_view, .slice => return false,
            else => {},
        }
        return (try self.kinds.of(et)).kind.copies();
    }

    /// Whether a loop element is a generic body's copy of a `T` element
    /// it only reads (SPEC "Generic bodies").
    fn genericLoopCopy(self: *Lowerer, v: VarId) bool {
        if (!self.kinds.generic) return false;
        const info = self.kinds.of(self.f.vars.items[v].ty) catch return false;
        return info.generic_copy;
    }

    /// A generic body copies a value of `ty`, which holds a `T`: a type
    /// parameter the function declares must say it copies (SPEC "Generic
    /// bodies": "a copy of a `T`" is one of what "its bounds must name").
    /// One its type declares is that type's to state, and each instance
    /// answers for it (`copies_t`). An associated type is never left to an
    /// instance (`unboundedItem`).
    fn copiesT(self: *Lowerer, ty: TypeId, pos: u32, what: []const u8) Error!void {
        self.copies_t = true;
        var held: kinds.Held = .{ .a = self.a };
        try held.walk(self.ctx, ty, null);
        if (held.unread) |why| return abstain(why);
        for (held.out.items) |v| {
            if (v.path.len > 0 or std.mem.findScalar(sema.SymbolId, self.uncopied, v.root.sym) == null) continue;
            if (self.f.uncopied == null) self.f.uncopied = .{ .rule = .C2, .pos = pos, .reason = try self.a.print("a bare `{s}` copies a `{s}` no bound says copies (SPEC \"Generic bodies\")", .{ what, self.ctx.symbols.items[v.root.sym].name }) };
        }
        try self.unboundedItem(held, .Copy, pos, what);
    }

    /// A generic body copies or clones a value holding what `held` found:
    /// it does with an `M.Item` "what those bounds name" (SPEC "Generic
    /// bodies", `[S: Source, S.Item: Ord]`), whichever of `M`'s APIs
    /// declares it, however many of them declare an `Item`, and whether
    /// the function, its type, or a method's own bound names that API.
    fn unboundedItem(self: *Lowerer, held: kinds.Held, api: sema.Api, pos: u32, what: []const u8) Error!void {
        for (held.out.items) |v| {
            if (v.path.len == 0 or v.bounds(self.ctx).contains(api)) continue;
            if (self.f.uncopied == null) self.f.uncopied = .{ .rule = .C2, .pos = pos, .reason = try self.a.print("`{s}` needs an `{s}` that is `{s}`, and no bound says so (SPEC \"Generic bodies\")", .{ what, v.path[v.path.len - 1].name, @tagName(api) }) };
        }
    }

    /// Before a generic body is lowered: what the types its declaration
    /// names ask of its type parameters (`Kinds.asked`), and which of
    /// those it declares may not be copied (`uncopied`). A function's
    /// signature asks of its own parameters, and a type's fields of the
    /// type's, which a method under bounds has its own for (`fun Bag[T:
    /// Copy].out`); a method's signature asks nothing of its type's (SPEC
    /// "Implied bounds").
    fn askedBounds(self: *Lowerer, unit: Unit) Error!void {
        const kind = unit.decl.kind().?;
        const name = if (kind == .fun or kind == .sub) ir.get(unit.decl, .name) else .nil;
        var own: std.ArrayList(sema.SymbolId) = .empty;
        if (name == .src and ir.get(unit.decl, .tparams) != .nil) if (self.declaredType(name)) |f| {
            for (f.ct_params) |p| switch (self.ctx.types.get(p)) {
                .type_var => |ref| if (self.ctx.owns(ref)) {
                    try self.kinds.asked.put(self.a, ref.sym, try self.askedBySignature(self.ctx, f, ref));
                    try own.append(self.a, ref.sym);
                },
                else => {},
            };
        };
        if (unit.owner.isKind(.generic_struct) or unit.owner.isKind(.generic_enum)) if (self.ctx.symbolOf(ir.get(unit.owner, .name))) |of| {
            const bound = if (name == .src) if (self.ctx.owner_methods.get(name.src.pos)) |m| m.params else null else null;
            for (self.ctx.symbols.items[of].type_params orelse &.{}, 0..) |p, i| {
                const sym = if (bound) |params| params[i] else p;
                if (self.ctx.symbols.items[sym].kind == .param) continue;
                try self.kinds.asked.put(self.a, sym, try kinds.askedByFields(self.a, self.ctx, self.ctx.ref(of), i));
                if (bound != null) try own.append(self.a, sym);
            }
        };
        var out: std.ArrayList(sema.SymbolId) = .empty;
        for (own.items) |sym| if (!self.kinds.boundsOf(self.ctx.ref(sym)).contains(.Copy)) try out.append(self.a, sym);
        self.uncopied = out.items;
    }

    /// The built-in bounds the signature of a function of type `f`, a
    /// type of `ctx`, asks of its type parameter `tp`.
    fn askedBySignature(self: *Lowerer, ctx: *const sema.SemContext, f: sema.FunctionType, tp: sema.SymbolRef) Error!sema.Apis {
        return (try kinds.askedBy(self.a, ctx, f.params, tp)).unionWith(try kinds.askedBy(self.a, ctx, &.{f.returns}, tp));
    }

    /// Whether the result declared where the value being returned goes
    /// (`ret_part`) is a read view of a `ty`, alone or in an optional or
    /// a fallible: a name that sees a `ty` through a view leaves by it as
    /// that view, and copies nothing. Another result's view says nothing
    /// of this one (`return x, y` of a `(T, ?T)` copies `x`).
    fn resultViews(self: *Lowerer, ty: TypeId) bool {
        return self.viewUnder(self.ret_part orelse return false, ty) != null;
    }

    /// Whether every type parameter `ty` holds is bounded `Copy`.
    fn boundedCopy(self: *Lowerer, ty: TypeId) Error!bool {
        var held: kinds.Held = .{ .a = self.a };
        try held.walk(self.ctx, ty, null);
        for (held.out.items) |v| if (!self.kinds.boundsOfVar(v).contains(.Copy)) return false;
        return held.unread == null;
    }

    /// Whether, in a generic body, the made value `source` is, or is a field
    /// or element of, copies because every type parameter it holds is bounded
    /// `Copy`. A slice is a view, not a part, so a slice of one is not.
    fn copiesByBounds(self: *Lowerer, source: Sexp) Error!bool {
        if (!self.kinds.generic) return false;
        var e = source;
        while (true) {
            if (isSlice(e)) return false;
            const ty = try self.typeOf(e);
            if (!(try self.kinds.of(ty)).generic_copy) return false;
            if (!try self.boundedCopy(ty)) return false;
            if (!e.isKind(.member) and !e.isKind(.index)) return true;
            e = ir.get(e, .object);
        }
    }

    /// Whether a value of `ty` is a `?T` or `!T` itself, which `+`
    /// clones what it sees through.
    fn isRef(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .read_view, .write_view => true,
            else => false,
        };
    }

    /// Whether a value of `ty` is a write view, `!T`, itself (not a
    /// value holding one): assigning a value to its place writes
    /// through it, and a view of it passes on a view of what it sees.
    fn isWriteRef(self: *Lowerer, ty: TypeId) bool {
        return self.ctx.types.get(ty) == .write_view;
    }

    /// Whether a value wanted as `ty` is a write view, alone or inside
    /// an optional or a fallible: a write view handed there stays one.
    fn wantsWriteView(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .write_view => true,
            .optional => |inner| self.wantsWriteView(inner),
            .fallible => |f| self.wantsWriteView(f.ok),
            else => false,
        };
    }

    fn compound(self: *Lowerer, target: Sexp, rhs: Sexp, pos: u32) Error!void {
        var v = try self.eval(rhs, .read, null);
        if (v) |rv| v = try self.readThrough(rv, pos);
        const p = try self.place(target) orelse return abstain("a compound assignment to something not a place");
        if (p.handle) return abstain("a write through a handle");
        if (target == .src and !self.isWriteRef(p.ty)) {
            try self.reassignable(self.ctx.symbols.items[self.ctx.symbolOf(target).?], pos);
        }
        // Through a write view, or into what a place's write view sees.
        const deref = p.via == .write or (!p.slice and self.isWriteRef(p.ty));
        try self.emit(.{ .pos = pos, .what = .assign, .reads = try self.list(v), .uses = try self.one(p.root), .access = .{ .root = p.root, .path = p.loanPath(), .deref = deref, .kind = .write } });
    }

    /// Core §6: a local binding may be reassigned; parameters and fixed
    /// bindings may not.
    fn reassignable(self: *Lowerer, sym: sema.Symbol, pos: u32) Error!void {
        if (sym.kind == .param) return self.found(.B1, pos, "a parameter `{s}` is not reassigned", .{sym.name});
        if (sym.kind == .capture) return self.found(.B3, pos, "a closure does not reassign `{s}`, which it captured", .{sym.name});
        if (sym.flags.fixed) return self.found(.B1, pos, "a fixed binding `{s}` is not reassigned", .{sym.name});
    }

    /// Bind a fresh var to a lowered value.
    fn store(self: *Lowerer, x: VarId, v: ?VarId, pos: u32) Error!void {
        try self.emit(.{ .pos = pos, .what = .move, .moves = try self.list(v), .def = x });
    }

    /// Whether `ty` is the object an instance's written form has in place of
    /// a `?String` (`instances.write`): what holds of the one holds of it.
    fn standsForText(self: *Lowerer, ty: TypeId) bool {
        if (!self.of_instance or self.ctx.types.get(ty) != .nominal) return false;
        const sym = (sema.nominalDecl(self.ctx, ty) orelse return false).symbol();
        const fields = sym.fields orelse return false;
        return std.mem.startsWith(u8, sym.name, held_prefix) and self.ctx.types.get(fields[0].ty) == .string_view;
    }

    /// A statement `<x` drops `x` now (Core s2); `<e` of anything but a
    /// name drops what it takes, as `_ = <e` does.
    fn dropStmt(self: *Lowerer, s: Sexp) Error!void {
        const name = ir.Drop.target(s);
        if (name != .src) {
            // Given up where it stands, by its `<` (T3).
            if (try self.eval(name, .take, null)) |v| if (self.f.vars.items[v].owes()) try self.absent(try self.one(v), self.posOf(s));
            return;
        }
        const x = self.varOf(name) orelse return abstain("a drop of something not a local");
        const xv = self.f.vars.items[x];
        // What a parameter views, the caller owns (SPEC §7 "Drop").
        if (self.viewOfCaller(x)) {
            return self.found(.C5, self.posOf(s), "a parameter's view is the caller's; it is not dropped here", .{});
        }
        try self.keptByDefer(x, self.posOf(s));
        try self.keptByClosure(x, self.posOf(s));
        // Dropping a generic loop element ends a copy (SPEC "Generic
        // bodies").
        if (self.loop_elems.contains(x) and (try self.kinds.of(xv.ty)).generic_copy) {
            try self.copiesT(xv.ty, self.posOf(s), xv.name);
            try self.emit(.{ .pos = self.posOf(s), .what = .use, .uses = try self.one(x) });
            return;
        }
        // A payload seen through a view is the subject's (§5).
        if (xv.alias) return self.found(.C7, self.posOf(s), "a payload seen through a view is not dropped; take the subject with `<`", .{});
        try self.emit(.{ .pos = self.posOf(s), .what = .kill, .uses = try self.one(x), .kill = x, .given_up = true, .access = .{ .root = x, .kind = .whole } });
    }

    /// An `if`, as a statement (`j` null) or a value stored in `j`.
    fn ifInto(self: *Lowerer, e: Sexp, how: How, j: ?VarId) Error!void {
        const cond = ir.If.cond(e);
        const floor = self.tail_floor;
        self.tail_floor = null;
        defer self.tail_floor = floor;
        const outer = self.fresh;
        self.fresh = .empty;
        defer self.fresh = outer;
        var held: ?Held = null;
        var held_parts: ?[]const VarId = null;
        if (cond.isKind(.as)) {
            held = try self.asHeader(ir.As.value(cond), .take);
        } else if (cond.isKind(.as_results)) {
            held_parts = try self.resultsHeader(cond);
        } else if (rig.bindsInCondition(cond)) {
            self.tail_floor = floor;
            return self.ifChain(e, how, j);
        } else try self.header(cond);
        self.tail_floor = floor;
        const t = try self.newBlock();
        const x = try self.newBlock();
        const els = ir.If.@"else"(e);
        if (els == .nil and j != null) return abstain("an `if` value without `else`");
        // A call that gave none on the other path has no results there.
        const el = if (els == .nil and held_parts == null) x else try self.newBlock();
        try self.branch(t, el);
        self.cur = t;
        // A branch is no statement of its own (Core §3): a value branch's
        // temporaries are its statement's, and only the bindings an `as`
        // makes leave with it.
        const region = held != null or held_parts != null or j == null;
        if (region) try self.pushRegion();
        if (held) |h| try self.bindHeld(ir.As.name(cond), h, self.optionalInner(h.ty));
        if (held_parts) |hp| try self.bindParts(ir.AsResults.names(cond).items(), hp);
        if (region and j != null) self.namesOnly(1);
        const mark = try self.kinds.narrow(if (self.narrows(e, j == null)) try self.plainTests(cond) else &.{});
        if (try self.neverPlain(cond)) self.cur = try self.newBlock() else if (j) |jv| try self.armValue(ir.If.then(e), how, jv) else try self.blockStmts(ir.If.then(e));
        self.kinds.widen(mark);
        if (region) try self.popRegion(self.posOf(e));
        try self.goto(x);
        self.fresh = .empty;
        if (el != x) {
            self.cur = el;
            if (held_parts) |hp| try self.absent(hp, self.posOf(e));
            if (els != .nil) {
                if (j) |jv| try self.valueInto(els, how, jv) else if (els.isKind(.@"if")) try self.stmt(els) else try self.blockStmts(els);
            }
            try self.goto(x);
        }
        self.cur = x;
    }

    /// An `if` whose condition joins parts with `and`, or tests a variant
    /// (`s as .circle(r)`): the parts in order (`condChain`), the `then`
    /// in the scopes of their bindings, and the `else` from any part
    /// that fails.
    fn ifChain(self: *Lowerer, e: Sexp, how: How, j: ?VarId) Error!void {
        const x = try self.newBlock();
        const els = ir.If.@"else"(e);
        if (els == .nil and j != null) return abstain("an `if` value without `else`");
        const el = if (els == .nil) x else try self.newBlock();
        const mark = self.kinds.narrowed.items.len;
        const floor = self.tail_floor;
        self.tail_floor = null;
        defer self.tail_floor = floor;
        const pushed = try self.condChain(ir.If.cond(e), el, self.narrows(e, j == null));
        self.tail_floor = floor;
        if (j != null) self.namesOnly(pushed);
        if (try self.neverPlain(ir.If.cond(e))) self.cur = try self.newBlock() else if (j) |jv| try self.armValue(ir.If.then(e), how, jv) else try self.blockStmts(ir.If.then(e));
        self.kinds.widen(mark);
        for (0..pushed) |_| try self.popRegion(self.posOf(e));
        try self.goto(x);
        self.fresh = .empty;
        if (els != .nil) {
            self.cur = el;
            if (j) |jv| try self.valueInto(els, how, jv) else if (els.isKind(.@"if")) try self.stmt(els) else try self.blockStmts(els);
            try self.goto(x);
        }
        self.cur = x;
    }

    /// The parts of a binding condition (`rig.eachGuardPart`), in order
    /// from the block being written, each from the true edge of the one
    /// before: a `Bool` part a header; `e as x` and `f() as a, b` as an
    /// `if` with one binds them; and `s as .circle(r)` the `match` it is
    /// (`rig.asMatchOf`), its subject held as a `match`'s and its pattern
    /// bound as an arm's. Each binding part opens a region over the rest
    /// and the body, which the caller pops; a part that fails leaves the
    /// regions opened so far and goes to `fail`. Returns how many it
    /// opened.
    fn condChain(self: *Lowerer, cond: Sexp, fail: BlockId, narrowing: bool) Error!usize {
        const Parts = struct {
            list: std.ArrayList(Sexp) = .empty,
            a: std.mem.Allocator,
            pub fn part(v: *@This(), p: Sexp) Error!void {
                try v.list.append(v.a, p);
            }
        };
        var parts: Parts = .{ .a = self.a };
        try rig.eachGuardPart(cond, &parts);
        var pushed: usize = 0;
        for (parts.list.items) |p| {
            var held: ?Held = null;
            var held_parts: ?[]const VarId = null;
            var matched: ?Held = null;
            // A binding part's region holds what its header holds, and
            // its bindings: a part that fails drops what it held, and the
            // bindings end with the region.
            if (rig.isAsPart(p)) {
                try self.pushRegion();
                pushed += 1;
            }
            if (p.isKind(.as)) {
                held = try self.asHeader(ir.As.value(p), .take);
            } else if (p.isKind(.as_results)) {
                held_parts = try self.resultsHeader(p);
            } else if (p.isKind(.as_match)) {
                const h = try self.asHeader(ir.Match.subject(rig.asMatchOf(p)), .read);
                // The test reads the subject.
                try self.emit(.{ .pos = self.posOf(p), .what = .use, .uses = try self.one(h.v) });
                matched = h;
            } else try self.header(p);
            // The parts after a `$plain(T)`, and the body, run only where
            // it held; the caller widens the kinds again.
            if (narrowing and !rig.isAsPart(p)) _ = try self.kinds.narrow(try self.plainTests(p));
            if (!rig.isAsPart(p) and try self.neverPlain(p)) {
                var k: usize = 0;
                while (k < pushed) : (k += 1) try self.killRegion(self.regions.items[self.regions.items.len - 1 - k], self.posOf(p), false);
                try self.goto(fail);
                self.cur = try self.newBlock();
                return pushed;
            }
            const ok = try self.newBlock();
            const no = try self.newBlock();
            try self.branch(ok, no);
            // A failing part leaves the regions of the parts so far.
            self.cur = no;
            if (held_parts) |hp| try self.absent(hp, self.posOf(p));
            var k: usize = 0;
            while (k < pushed) : (k += 1) try self.killRegion(self.regions.items[self.regions.items.len - 1 - k], self.posOf(p), false);
            try self.goto(fail);
            self.cur = ok;
            if (held) |h| try self.bindHeld(ir.As.name(p), h, self.optionalInner(h.ty));
            if (held_parts) |hp| try self.bindParts(ir.AsResults.names(p).items(), hp);
            if (matched) |h| try self.bindPattern(ir.Arm.pattern(rig.asMatchArm(p)), h);
        }
        return pushed;
    }

    /// A branch's value, where the branch's own bindings (a pattern's,
    /// an `as`'s) leave with it as a block's do.
    fn armValue(self: *Lowerer, e: Sexp, how: How, j: VarId) Error!void {
        const saved = self.tail_floor;
        self.tail_floor = self.tail_floor orelse self.regions.items.len - 1;
        defer self.tail_floor = saved;
        try self.valueInto(e, how, j);
    }

    /// What a header holds through the statement it heads.
    const Held = struct {
        v: VarId,
        pos: u32,
        /// The subject's type, whose elements or payloads the header binds.
        ty: TypeId,
        /// For a read view of a place (`match ?h`): the place's root, whose
        /// loans a `?String` payload carries instead of the loan on it.
        carry_from: ?VarId = null,
        /// For a view of a value the header made (`match ?mk()`): the
        /// header's temporary, which the tests of the statement may read
        /// but no binding may view (Core §3).
        viewed_temp: bool = false,
        /// For a view of a place the function owns: its payloads are that
        /// place's.
        of_owner: bool = false,
        /// For a bare place read where it stands (`match e`, `if o as x`):
        /// each binding is for use, the place under another name, which
        /// no `<` moves and no `drop` ends (SPEC "Names a header binds").
        for_use: bool = false,
    };

    /// The value of `if e as x`, `while e as x`, or a `match` subject: a
    /// header, whose temporaries end with it, and whose value a hidden
    /// var of the statement holds (Core §3). A bare place is taken as a
    /// binding takes it (`as`, `how` take) or read where it stands
    /// (`match`, `how` read); see `subject` for the rest.
    fn asHeader(self: *Lowerer, written: Sexp, how: How) Error!Held {
        // A `?` written on a read view already is one changes nothing
        // there (Core sentence 4): `?first(rs).xs.find(f)` is the view
        // `first(rs).xs.find(f)` gives.
        const value = try self.readOfView(written);
        const pos = self.posOf(value);
        const ty = try self.typeOf(value);
        // Under the planned rule a bare place an `as` binds is read where
        // it stands, as `?p` (Core s1, planned; INTERNALS "Header
        // subjects"); an optional of plain data still copies.
        const is_place = self.isPlaceSyntax(value);
        // An element or field of a view (`(?v[i..2])[1]`) is a place the
        // header views through it; the oracle does not model that path.
        if (!is_place and (value.isKind(.member) or value.isKind(.index))) {
            const rk = chainRoot(value).kind();
            if (rk == .read or rk == .write) return abstain("a header subject reached through a view");
        }
        const bare: How = if (how == .take and self.planned and is_place) .read else how;
        try self.pushRegion();
        // A bare `match` subject that is a place of a plain array is read
        // where it stands (Core s1): a rest a slice pattern binds views
        // the array, not a copy of it, as under `match ?a`.
        const in_place_array = how == .read and is_place and !value.isKind(.read) and
            self.ctx.types.get(sema.unwrapViews(self.ctx, ty)) == .array and (try self.kinds.of(ty)).kind == .plain;
        var v = if (in_place_array) blk: {
            const p = try self.place(value) orelse return abstain("an unusual match subject");
            break :blk try self.viewPlace(p, .read, value, ty);
        } else try self.subject(value, bare, "the `as` value");
        // A read view of plain data that is no place's, written `?mk()`,
        // is read as its value in the header, which carries no loan
        // (Core §4).
        const named = if (value.isKind(.read)) ir.Read.operand(value) else value;
        // A bare `match` subject, or a view of a view a call returns
        // (`viewsHeldView`), reads a `T` in that view where it is, as it
        // reads a place's: each binding sees its
        // payload through the view (Core s1), and a generic body's copy
        // of one is the instance's question where the binding is used.
        const in_place = how == .read and self.kinds.generic and (!value.isKind(.read) or self.viewsHeldView(value) or self.partOfHeldView(value));
        // A call's read-view result is a view of what the call was given
        // (Core s7): a name a `match` binds from it is that view, which
        // keeps its loans (s4, s6), not a copy of what it sees. An `as`
        // binding of plain data is a copy (Core §1), read here.
        const call_view = how == .read and value.isKind(.call) and !in_place;
        if (!value.isKind(.write) and !self.isPlaceSyntax(named) and !call_view) v = if (in_place) try self.readPlainThrough(v, pos) else try self.readThrough(v, pos);
        const h = try self.hold(v, "the `as` value", pos);
        try self.popRegion(pos);
        var carry_from: ?VarId = null;
        var of_owner = false;
        // A bare place read where it stands is `?p`.
        const viewed_place: ?Sexp = if (value.isKind(.read)) ir.Read.operand(value) else if (is_place and bare == .read) value else null;
        if (viewed_place) |lp| if (self.rootVar(lp)) |r| {
            const rv = self.f.vars.items[r];
            // A slice is a view itself, written `?` or not: a binding of
            // it carries the loan it makes on what is sliced.
            // A view of a String's own bytes (`match ?p.name`) is no
            // stored `?String`: a name that binds the whole subject views
            // the String, and carries the loan on it.
            const own_bytes = (try self.typeOf(lp)) == self.ctx.types.string_id;
            // A name that holds a `?String` (or an optional one) is no
            // holder of it: what it holds are the `?String`'s loans, each
            // one a binding of it carries, a loan on what a view it was
            // read through pointed at among them (Core s7).
            const is_text_view = lp == .src and self.holdsTextView(try self.typeOf(lp));
            if (rv.kind != .write_view and !rv.alias and !isSlice(lp) and !own_bytes and !is_text_view) carry_from = r;
            of_owner = rv.kind == .owning and !rv.alias;
        };
        const viewed_temp = (value.isKind(.read) or value.isKind(.write)) and self.madeSubject(ir.get(value, .operand)) and !self.viewsHeldView(value) and !self.partOfHeldView(value);
        const for_use = is_place and bare == .read and !value.isKind(.read) and !value.isKind(.write);
        return .{ .v = h, .pos = pos, .ty = ty, .carry_from = carry_from, .viewed_temp = viewed_temp, .of_owner = of_owner, .for_use = for_use };
    }

    /// Whether a value of `ty` is a `?String`, or an optional of one.
    fn holdsTextView(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .string_view => true,
            .optional => |inner| self.ctx.types.get(inner) == .string_view,
            else => false,
        };
    }

    /// The subject of a `match` with a guard, when it is a place of plain
    /// data (`w[0]`): the arms read the place, not a copy, so the view
    /// they read it through lives until one is chosen, and no guard
    /// changes it by any name (Core §3).
    fn guardedPlain(self: *Lowerer, match: Sexp) Error!?Held {
        const guarded = for (ir.Match.arms(match)) |arm| {
            if (ir.Arm.guard(arm) != .nil) break true;
        } else false;
        const value = ir.Match.subject(match);
        if (!guarded or !self.isPlaceSyntax(value)) return null;
        const ty = try self.typeOf(value);
        if ((try self.kinds.of(ty)).kind != .plain) return null;
        const pos = self.posOf(value);
        try self.pushRegion();
        const p = try self.place(value) orelse return abstain("an unusual guarded subject");
        const h = try self.hold(try self.viewPlace(p, .read, value, ty), "the matched value", pos);
        try self.popRegion(pos);
        return .{ .v = h, .pos = pos, .ty = ty };
    }

    /// What a header's subject hands over (Core §3), lowered inside the
    /// header's region; `bare` says what a bare place does.
    /// - A place is read, viewed, moved, or taken as written.
    /// - A value made in the header (a call's result, a constructor, a
    ///   literal) is taken. So is the made value the subject is a part
    ///   of (`mk().e`, `[a, b][0]`): a hidden var of the statement holds
    ///   it through the body, and the part is read where it stands, or
    ///   copied in the header when it is plain data (`heldView`).
    /// - A view of a made value (`?mk()`) views the header's temporary:
    ///   the statement's tests may read it, but no binding may view it
    ///   (`Held.viewed_temp`).
    /// - A branching value (`if`, `??`, `catch`, `o?`, `match`, a block)
    ///   is taken leaf by leaf, as a binding takes it: a bare leaf whose
    ///   type moves is rejected (C2, Core s1), `<x` moves, a made leaf is
    ///   taken, a leaf of plain data or a read view copies.
    fn subject(self: *Lowerer, value: Sexp, bare: How, name: []const u8) Error!VarId {
        const pos = self.posOf(value);
        const viewed = value.isKind(.read) or value.isKind(.write);
        const named = if (viewed) ir.get(value, .operand) else value;
        const root = chainRoot(named);
        if (self.madeSubject(named) and !self.viewsHeldView(value)) {
            if (viewed and isBranching(named)) {
                if (value.isKind(.write)) return abstain("a write view of a branching value");
                return try self.viewJoin(try self.typeOf(value), named, pos);
            }
            if (viewed and value.isKind(.write)) return abstain("a write view of a made value");
            const part = named.kind().? == .member or named.kind().? == .index;
            if (part and !viewed) return self.heldView(named, name, bare);
            if (viewed) {
                const hp = try self.heldPart(named, name);
                return try self.viewPlace(hp.place, .read, value, try self.typeOf(value));
            }
            if (isBranching(root)) {
                const t = try self.temp(try self.typeOf(root), pos);
                try self.valueInto(root, .take, t);
                return t;
            }
        }
        return try self.eval(value, bare, null) orelse blk: {
            // A literal or constant subject holds no loan.
            const c = try self.temp(try self.typeOf(value), pos);
            try self.emit(.{ .pos = pos, .what = .make, .def = c });
            break :blk c;
        };
    }

    /// Take the value a header made, which `named` is or is a part of,
    /// into a hidden var of the statement; the place `named` is in it.
    fn heldPart(self: *Lowerer, named: Sexp, name: []const u8) Error!struct { held: VarId, place: Place } {
        const root = chainRoot(named);
        const made = try self.eval(root, .take, null) orelse return abstain("a part of a constant");
        const held = try self.hold(made, name, self.posOf(named));
        const span = self.parser.span(root);
        const saved = self.made_root;
        self.made_root = .{ .start = span.start, .end = span.end, .v = held };
        defer self.made_root = saved;
        const p = try self.place(named) orelse return abstain("an unusual header subject");
        return .{ .held = held, .place = p };
    }

    /// A part of a value a header makes (INTERNALS "Header subjects"):
    /// one of plain data is read in the header, its made value a
    /// temporary there; any other is read where it stands, `?_h.f`, in
    /// the made value the header takes into a hidden var of the whole
    /// construct (Core §3: the made value is taken; Core s1: the part is
    /// read in place).
    fn heldView(self: *Lowerer, named: Sexp, name: []const u8, bare: How) Error!VarId {
        const ty = try self.typeOf(named);
        if ((try self.kinds.of(ty)).kind == .plain) {
            return try self.eval(named, bare, null) orelse blk: {
                const c = try self.temp(ty, self.posOf(named));
                try self.emit(.{ .pos = self.posOf(named), .what = .make, .def = c });
                break :blk c;
            };
        }
        const hp = try self.heldPart(named, name);
        return try self.viewPlace(hp.place, .read, named, hp.place.ty);
    }

    /// Whether a header subject names a value the header makes, or a
    /// part of one: neither a place, nor a constant, nor a sigil.
    /// Whether `value` is a read view of a read view a call returns,
    /// `?get(e)`: that passes the view on, the view itself (Core §4, a
    /// held view gives `?T`), not a temporary the header made.
    fn viewsHeldView(self: *Lowerer, value: Sexp) bool {
        if (!value.isKind(.read)) return false;
        const operand = ir.Read.operand(value);
        if (!operand.isKind(.call)) return false;
        const ty = self.ctx.typeOf(operand) orelse return false;
        return self.ctx.types.get(ty) == .read_view;
    }

    /// Whether `value` is a read view of a part of a view a call returns,
    /// `?pass(xs)[0]`: the part is in what the view sees (Core §3, "A
    /// loop reads a view a call returns where it points"), not in a
    /// temporary the header made, so the names it binds may be kept
    /// while what the call viewed lives.
    fn partOfHeldView(self: *Lowerer, value: Sexp) bool {
        if (!value.isKind(.read)) return false;
        const operand = ir.Read.operand(value);
        if (!operand.isKind(.member) and !operand.isKind(.index)) return false;
        const root = chainRoot(operand);
        if (root.isKind(.@"if")) return self.branchOfReadViews(root);
        if (!root.isKind(.call)) return false;
        const ty = self.ctx.typeOf(root) orelse return false;
        // A slice of a `?String` a call returns (`?pass1(?t)[1..]`) is a
        // `?String` of the bytes that view sees, which the call's
        // arguments viewed, as a part of a read view is (Core §3).
        if (self.ctx.types.get(ty) == .string_view and isSlice(operand) and ir.get(operand, .object).isKind(.call)) return true;
        // Otherwise only a read view (Core §3's `?pass(xs)[0]`): a part
        // of a slice or a `?String` a call returns is a copy the header
        // holds, as the compiler has it.
        return self.ctx.types.get(ty) == .read_view;
    }

    /// Whether `e`, `a if c else b`, is a read view on every branch
    /// (`?a if c else ?b`, or names that hold read views): a part of it
    /// is in what those views see, a read view of each branch (Core §3,
    /// joins), not in a temporary the header made.
    fn branchOfReadViews(self: *Lowerer, e: Sexp) bool {
        const els = ir.If.@"else"(e);
        if (els == .nil) return false;
        for ([2]Sexp{ blockTail(ir.If.then(e)), blockTail(els) }) |leaf| {
            if (leaf.isKind(.@"if")) {
                if (!self.branchOfReadViews(leaf)) return false;
                continue;
            }
            const ty = self.ctx.typeOf(leaf) orelse return false;
            if (self.ctx.types.get(ty) != .read_view) return false;
        }
        return true;
    }

    fn madeSubject(self: *Lowerer, named: Sexp) bool {
        const rk = chainRoot(named).kind() orelse return false;
        if (rk == .read or rk == .write or rk == .move) return false;
        return !self.isPlaceSyntax(named) and !self.constRooted(named);
    }

    /// Whether made subject `e` is a field or element the made value holds
    /// itself (`mk().v`, `[a, b][0]`): no view is on its way, and it is
    /// none, so what it names ends with the header (Core §3).
    fn placeInMade(self: *Lowerer, e: Sexp) bool {
        if (!e.isKind(.member) and !e.isKind(.index)) return false;
        var x = e;
        while (true) {
            const ty = self.ctx.typeOf(x) orelse return false;
            switch (self.ctx.types.get(ty)) {
                .read_view, .write_view, .slice, .string_view => return false,
                else => {},
            }
            if (!x.isKind(.member) and !x.isKind(.index)) return true;
            x = ir.get(x, .object);
        }
    }

    /// The object a chain of fields and elements starts from: `mk()` in
    /// `mk().e[0]`.
    fn chainRoot(e: Sexp) Sexp {
        var x = e;
        while (x.kind()) |k| {
            if (k != .member and k != .index) break;
            x = ir.get(x, .object);
        }
        return x;
    }

    /// Move a header's value into a hidden var of the statement around
    /// the header, which outlives the header's temporaries.
    fn hold(self: *Lowerer, v: VarId, name: []const u8, pos: u32) Error!VarId {
        const vv = self.f.vars.items[v];
        const h = try self.newVar(name, vv.ty, true, pos);
        const hv = &self.f.vars.items[h];
        hv.kind = vv.kind;
        hv.holds_views = vv.holds_views;
        hv.holds_pointers = vv.holds_pointers;
        hv.holds_writes = vv.holds_writes;
        hv.drop_reads = vv.drop_reads;
        hv.walks = vv.walks;
        try self.regions.items[self.regions.items.len - 2].vars.append(self.a, h);
        try self.store(h, v, pos);
        return h;
    }

    /// Bind an element or payload of a held value, whose stored type is
    /// `stored` when known. Through a held view, the binding sees the
    /// payload where it is and carries the view's loans. A held value is
    /// the body's own: a binding of the stored type is a copy of it, or
    /// owned, carrying what it holds; a binding that views a stored
    /// value (`?T` of a stored `T`) is a view of the holder, whose loan
    /// ends with the statement (Core §3: a view of what a header made
    /// does not outlive it).
    fn bindHeld(self: *Lowerer, leaf: Sexp, h: Held, stored: ?TypeId) Error!void {
        if (unnamed(leaf, self.src)) {
            try self.emit(.{ .pos = h.pos, .what = .use, .uses = try self.one(h.v) });
            return;
        }
        const x = try self.bind(leaf, 0);
        const hv = self.f.vars.items[h.v];
        const xv = &self.f.vars.items[x];
        // A view of a value a header made ends with the header: a binding
        // that would carry it outlives its statement (Core §3).
        if (h.viewed_temp and (xv.holds_views or (xv.kind != .plain and (hv.kind == .read_view or hv.kind == .write_view)))) {
            return self.found(.C5, leaf.src.pos, "a loan of a temporary the header made outlives its statement", .{});
        }
        // A binding of a String's bytes, a `?String`, views the String it is
        // stored in: a view of the holder, as a `?T` of a stored `T` is.
        const slot = stored orelse self.ctx.payloadFieldOf(leaf);
        const views_string = slot != null and sema.viewsStringBytes(self.ctx, slot.?, xv.ty);
        // `match !w` of a `w: G[?T]` binds the field, a place in `w`, not a
        // copy of the view there (Core s2), which the binding here is.
        if (!self.kinds.generic and hv.kind == .write_view and slot != null and self.ctx.types.get(slot.?) == .read_view and
            self.ctx.types.get(sema.unwrapViews(self.ctx, h.ty)) == .parameterized_nominal)
            self.unsure("a write match of a generic type's field that is a view");
        // Its bytes are in the String's storage: a pointer into it, as a
        // `?T` of a stored `T` is.
        if (views_string) xv.holds_pointers = true;
        // A `?String` payload of a read view carries the `?String`'s loans, not
        // the loan on what holds it (Core s7).
        if (h.carry_from) |r| if (self.ctx.types.get(xv.ty) == .string_view and !views_string) {
            try self.emit(.{ .pos = h.pos, .what = .copy, .reads = try self.one(r), .uses = try self.one(h.v), .def = x, .carry = true });
            return;
        };
        const held_view = hv.kind == .read_view or hv.kind == .write_view;
        if (!held_view) switch (self.ctx.types.get(xv.ty)) {
            .read_view, .write_view, .string_view, .slice => if (views_string or (self.ctx.types.get(xv.ty) != .string_view and (stored == null or stored.? != xv.ty))) {
                const mode: core.Mode = if (self.ctx.types.get(xv.ty) == .write_view) .write else .read;
                const loan = try self.newLoan(self.rootPlace(h.v), mode, false, h.pos);
                // A slice (a rest) or a `?String` views the held value's
                // elements or bytes, as `viewPlace` makes it.
                self.f.loans.items[loan].pointer = switch (self.ctx.types.get(xv.ty)) {
                    .slice, .string_view => false,
                    else => true,
                };
                try self.emit(.{ .pos = h.pos, .what = .view, .reads = try self.one(h.v), .def = x, .loan = loan, .access = .{ .root = h.v, .kind = if (mode == .read) .read else .write } });
                return;
            },
            else => {},
        };
        // The held value stays whole for the arms after a failed guard.
        if (held_view and xv.kind != .plain) {
            // An owner's payload seen through the view: an alias.
            xv.alias = xv.kind == .owning;
            if (xv.alias and h.of_owner) try self.owned_payloads.put(self.a, x, {});
            xv.kind = hv.kind;
            xv.holds_views = true;
            xv.holds_pointers = true;
            xv.drop_reads = false;
        }
        // A binding for use of a place the body owns, which views its
        // payload, is that payload under another name: moving it out or
        // dropping it is C7, as for an owner's payload seen through a
        // view.
        if (h.for_use and h.of_owner and xv.kind == .read_view and !xv.alias) {
            // A payload that copies (plain data, a view) is copied out.
            const payload = slot orelse xv.ty;
            if (!(try self.kinds.of(payload)).kind.copies()) xv.alias = true;
        }
        try self.emit(.{ .pos = h.pos, .what = .copy, .reads = try self.one(h.v), .def = x });
    }

    /// The type an `as` binds: what the optional subject holds.
    fn optionalInner(self: *Lowerer, ty: TypeId) ?TypeId {
        return switch (self.ctx.types.get(sema.unwrapViews(self.ctx, ty))) {
            .optional => |t| t,
            else => null,
        };
    }

    /// The type of each element a `for` over a value of `ty` binds.
    fn elementOf(self: *Lowerer, ty: TypeId) ?TypeId {
        return switch (self.ctx.types.get(ty)) {
            .array => |arr| arr.elem,
            .slice => |sl| sl.elem,
            .parameterized_nominal => |pn| if (pn.sym == self.ctx.builtins.list and pn.args.len == 1) pn.args[0] else null,
            else => null,
        };
    }

    /// The type of the `i`th payload a variant pattern binds, for an
    /// enum of this module that is not generic, matched or viewed (`?E`).
    fn payloadOf(self: *Lowerer, of: TypeId, pattern: Sexp, i: usize) ?TypeId {
        const ty = sema.unwrapViews(self.ctx, of);
        if (self.ctx.types.get(ty) != .nominal) return null;
        const decl = sema.nominalDecl(self.ctx, ty) orelse return null;
        if (decl.ctx != self.ctx) return null;
        const name = ir.VariantPattern.name(pattern);
        if (name != .src) return null;
        const want = leafText(name, self.src);
        for (decl.symbol().fields orelse &.{}) |*f| {
            if (!f.is_variant or !std.mem.eql(u8, f.name, want)) continue;
            const payload = sema.dataFields(f);
            return if (i < payload.len) payload[i].ty else null;
        }
        return null;
    }

    /// Whether match `e` tests only the tag, or plain fields, of a value at
    /// a view its header makes over a temporary. INTERNALS ("Header
    /// subjects") allows that test once the temporary is dropped; Core s5,
    /// which the oracle keeps to, does not say so (C5).
    fn testsGoneView(self: *Lowerer, e: Sexp) Error!bool {
        const subject_ = ir.Match.subject(e);
        if (!subject_.isKind(.call) or !callsWithin(subject_)) return false;
        const ty = try self.typeOf(subject_);
        switch (self.ctx.types.get(ty)) {
            .nominal, .parameterized_nominal => {},
            else => return false,
        }
        if (!(try self.kinds.of(ty)).holds_views) return false;
        for (ir.Match.arms(e)) |arm| if (!self.patternOwn(ir.Arm.pattern(arm), ty)) return false;
        return true;
    }

    /// Whether a part of call `e`, which may be a temporary its statement
    /// drops, is a call itself.
    fn callsWithin(e: Sexp) bool {
        for (if (e == .list) e.items() else &.{}) |part| if (part.isKind(.call) or callsWithin(part)) return true;
        return false;
    }

    fn patternOwn(self: *Lowerer, pattern: Sexp, ty: TypeId) bool {
        if (pattern == .src) return std.mem.eql(u8, leafText(pattern, self.src), "_");
        switch (pattern.kind() orelse return false) {
            .enum_lit => return true,
            .alt_pattern => {
                for (ir.AltPattern.alts(pattern)) |alt| if (!self.patternOwn(alt, ty)) return false;
                return true;
            },
            .variant_pattern => {
                for (self.ctx.payloadBindings(pattern) orelse &.{}) |b| if (b == .src and self.bindsName(b)) return false;
                for (self.ctx.payloadValues(pattern) orelse &.{}, 0..) |v, i| {
                    if (v == .nil or (v == .src and std.mem.eql(u8, leafText(v, self.src), "none"))) continue;
                    const field = self.payloadOf(ty, pattern, i) orelse return false;
                    if (!self.heldAsValue(field)) return false;
                }
                return true;
            },
            else => return false,
        }
    }

    /// Whether comparing a field of `ty` reads the field alone: a number,
    /// `Bool`, or an enum without payloads, or a read view of one, which
    /// holds its value.
    fn heldAsValue(self: *Lowerer, ty: TypeId) bool {
        var t = ty;
        while (true) switch (self.ctx.types.get(t)) {
            .optional, .read_view => |inner| t = inner,
            .int, .float, .bool => return true,
            .nominal => {
                const d = sema.nominalDecl(self.ctx, t) orelse return false;
                for (d.symbol().fields orelse return false) |*f| {
                    if (f.is_method) continue;
                    if (!f.is_variant or sema.dataFields(f).len > 0) return false;
                }
                return true;
            },
            else => return false,
        };
    }

    /// A `match`, as a statement (`j` null) or a value stored in `j`.
    /// The subject is a header held in a hidden var; each arm tests it,
    /// binds its payloads (owned when the subject is, views of it
    /// otherwise), and runs its guard, whose failure goes on to the next
    /// arm (Core §3).
    fn matchInto(self: *Lowerer, e: Sexp, how: How, j: ?VarId) Error!void {
        const label = self.label;
        self.label = null;
        const outer = self.fresh;
        self.fresh = .empty;
        defer self.fresh = outer;
        const pos = self.posOf(e);
        const floor = self.tail_floor;
        self.tail_floor = null;
        defer self.tail_floor = floor;
        try self.pushRegion();
        const gone = self.tags_out and try self.testsGoneView(e);
        if (gone) self.unsure(gone_tag);
        const h = try self.guardedPlain(e) orelse try self.asHeader(ir.Match.subject(e), .read);
        const x = try self.newBlock();
        try self.loops.append(self.a, .{ .label = label, .brk = x, .cont = null, .depth = self.regions.items.len, .value = j });
        const arms = ir.Match.arms(e);
        for (arms, 0..) |arm, i| {
            const last = i + 1 == arms.len;
            const pattern = ir.Arm.pattern(arm);
            const guard = ir.Arm.guard(arm);
            // The test reads the subject.
            if (!gone) try self.emit(.{ .pos = self.posOf(arm), .what = .use, .uses = try self.one(h.v) });
            const body = try self.newBlock();
            const next = try self.newBlock();
            const sure = guard == .nil and self.irrefutable(pattern);
            const falls = !last or !self.ctx.isExhaustive(e);
            if (sure or !falls) try self.goto(body) else try self.branch(body, next);
            self.cur = body;
            try self.pushRegion();
            self.fresh = .empty;
            if (!gone) try self.bindPattern(pattern, h);
            const mark = try self.kinds.narrow(if (guard != .nil) try self.plainTests(guard) else &.{});
            defer self.kinds.widen(mark);
            if (guard != .nil) {
                try self.header(guard);
                const held_blk = try self.newBlock();
                const fail = try self.newBlock();
                try self.branch(held_blk, if (falls) fail else held_blk);
                // A failed guard leaves the arm's bindings, and what they
                // took of the subject in it.
                self.cur = fail;
                self.put_back = true;
                try self.killRegion(self.regions.items[self.regions.items.len - 1], self.posOf(guard), false);
                self.put_back = false;
                if (self.f.vars.items[h.v].owes()) try self.emit(.{ .pos = self.posOf(guard), .what = .use, .asks = try self.one(h.v) });
                try self.goto(next);
                self.cur = held_blk;
            }
            self.tail_floor = floor;
            if (guard != .nil and try self.neverPlain(guard)) self.cur = try self.newBlock() else if (j) |jv| try self.armValue(ir.Arm.body(arm), how, jv) else try self.blockStmts(ir.Arm.body(arm));
            self.tail_floor = null;
            try self.popRegion(self.posOf(arm));
            try self.goto(x);
            self.cur = next;
            if (last) {
                if (falls) try self.goto(x) else self.cur = null;
            }
        }
        _ = self.loops.pop();
        self.cur = x;
        try self.popRegion(pos);
    }

    /// The var a place expression starts from.
    fn rootVar(self: *Lowerer, e: Sexp) ?VarId {
        if (e == .src) return self.varOf(e);
        const k = e.kind() orelse return null;
        if (k != .member and k != .index) return null;
        return self.rootVar(ir.get(e, .object));
    }

    /// Whether `e` is written as a place: a local, or a field or element
    /// of one.
    fn isPlaceSyntax(self: *Lowerer, e: Sexp) bool {
        if (e == .src) return self.varOf(e) != null;
        const k = e.kind() orelse return false;
        if (k != .member and k != .index) return false;
        return self.isPlaceSyntax(ir.get(e, .object));
    }

    fn isSlice(e: Sexp) bool {
        return e.isKind(.index) and ir.Index.index(e).isKind(.@"..");
    }

    fn irrefutable(self: *Lowerer, pattern: Sexp) bool {
        if (pattern != .src) return false;
        if (std.mem.eql(u8, leafText(pattern, self.src), "_")) return true;
        return self.bindsName(pattern);
    }

    /// Whether a pattern leaf binds a name (rather than naming a constant).
    fn bindsName(self: *Lowerer, leaf: Sexp) bool {
        const sym_id = self.ctx.symbolOf(leaf) orelse return false;
        const sym = self.ctx.symbols.items[sym_id];
        return sym.kind == .local and sym.decl_pos == leaf.src.pos;
    }

    fn bindPattern(self: *Lowerer, pattern: Sexp, h: Held) Error!void {
        switch (pattern) {
            .src => if (self.bindsName(pattern)) try self.bindHeld(pattern, h, h.ty),
            .list => switch (pattern.kind() orelse return abstain("an unusual pattern")) {
                // `r?` binds the value inside the optional field, which is
                // stored there as a `T` is.
                .variant_pattern => for (self.ctx.payloadBindings(pattern) orelse &.{}, 0..) |b, i| {
                    const field = self.payloadOf(h.ty, pattern, i);
                    const some = if (self.ctx.payloadTests(pattern)) |t| t[i] == .some else false;
                    try self.bindHeld(b, h, if (some and field != null) self.optionalInner(field.?) else field);
                },
                // Alternatives bind the same names with the same types, one
                // symbol each, at the first alternative that binds: they
                // are bound as it binds them.
                .alt_pattern => for (ir.AltPattern.alts(pattern)) |alt| {
                    if (alt == .src and self.bindsName(alt)) return abstain("an alternative that binds the whole value");
                    if (alt.isKind(.slice_pattern)) {
                        for (ir.SlicePattern.elems(alt)) |el| {
                            const b = rig.sliceBinding(el);
                            if (b == .src and self.bindsName(b)) return self.bindPattern(alt, h);
                        }
                        continue;
                    }
                    if (!alt.isKind(.variant_pattern)) continue;
                    const binds = self.ctx.payloadBindings(alt) orelse continue;
                    const binding = for (binds) |b| {
                        if (b == .src and self.bindsName(b)) break true;
                    } else false;
                    if (binding) return self.bindPattern(alt, h);
                },
                // `g: E =>` narrows the subject, an `error` or a union of
                // sets, to the set `E`: matched as an enum of its sets
                // (Core §2), the arm binds the whole subject as a variant
                // pattern binds a payload, a view of it under `match e`,
                // the value itself under `match <e`.
                .set_pattern => try self.bindHeld(ir.SetPattern.name(pattern), h, null),
                // `[a, ..r]`: `a` is an element, bound as a payload stored
                // there is, and `r` a slice of the rest, a view.
                .slice_pattern => for (ir.SlicePattern.elems(pattern)) |el| {
                    const rest = el.isKind(.rest_pattern);
                    const leaf = rig.sliceBinding(el);
                    try self.bindHeld(leaf, h, if (rest) null else self.elementOf(sema.unwrapViews(self.ctx, h.ty)));
                    // The rest slices the subject's elements: the loans of
                    // the views the header reads it through are on what
                    // the slice views, and an element reached through it
                    // carries them (Core s3, s5), as a slice a call
                    // returned does. The rest gets a loan of its own on
                    // each of those places, no pointer at its holder
                    // (`ownLoans`); the header's loans stay pointers, so a
                    // copy of a view an element's field holds (`v0.hv`,
                    // `storedCopy`) still carries what that holds, not the
                    // subject. A rest that binds no name (`[v0, ..]`) is
                    // no slice.
                    if (rest and !unnamed(leaf, self.src)) if (self.varOf(leaf)) |r| {
                        try self.emit(.{ .pos = h.pos, .what = .copy, .slices = true, .reads = try self.one(h.v), .weak = r });
                        try self.ownLoans(r, h.v, h.pos);
                    };
                },
                .enum_lit, .symbol, .member, .range_pattern, .neg => {},
                else => return abstain("an unusual pattern"),
            },
            else => {},
        }
    }

    /// A condition: its own statement, whose temporaries end with it.
    /// Whether `if` `e` narrows what it guards at a `$plain(T)` test of
    /// its condition (SPEC "Generic bodies"): an `if` or `elif` written
    /// as one, or a statement's guard; a ternary does not.
    fn narrows(self: *Lowerer, e: Sexp, statement: bool) bool {
        if (statement and ir.If.@"else"(e) == .nil) return true;
        const at = self.parser.span(e).start;
        if (at + 2 > self.src.len or !std.mem.startsWith(u8, self.src[at..], "if")) return false;
        return at + 2 == self.src.len or !(std.ascii.isAlphanumeric(self.src[at + 2]) or self.src[at + 2] == '_');
    }

    /// The type parameters and associated types the `$plain(T)` operands
    /// of `cond`'s `and` chain test.
    fn plainTests(self: *Lowerer, cond: Sexp) Error![]const SymbolId {
        const Ops = struct {
            l: *Lowerer,
            out: std.ArrayList(SymbolId) = .empty,
            pub fn part(v: *@This(), p: Sexp) Error!void {
                try rig.eachGuardOperand(p, v, @This().operand);
            }
            fn operand(v: *@This(), o: Sexp) Error!void {
                if (v.l.plainTestOf(o)) |sym| try v.out.append(v.l.a, sym);
            }
        };
        var ops: Ops = .{ .l = self };
        try rig.eachGuardPart(cond, &ops);
        return ops.out.items;
    }

    /// Whether `cond`'s `and` chain asks `$plain(X)` of a type that owns
    /// what it holds, written out: what it guards is never compiled.
    fn neverPlain(self: *Lowerer, cond: Sexp) Error!bool {
        const Ops = struct {
            l: *Lowerer,
            never: bool = false,
            pub fn part(v: *@This(), p: Sexp) Error!void {
                try rig.eachGuardOperand(p, v, @This().operand);
            }
            fn operand(v: *@This(), o: Sexp) Error!void {
                const l = v.l;
                if (!l.isPlainBuiltin(o) or ir.Builtin.args(o).len != 1) return;
                const x = ir.Builtin.args(o)[0];
                const of = if (x.isKind(.builtin) and ir.Builtin.args(x).len == 1) ir.Builtin.args(x)[0] else x;
                const ty = l.ctx.typeOf(of) orelse return;
                if (!l.ctx.typeInfo(ty).has_type_var and (try l.kinds.of(ty)).kind == .owning) v.never = true;
            }
        };
        var ops: Ops = .{ .l = self };
        try rig.eachGuardPart(cond, &ops);
        return ops.never;
    }

    /// `$plain(T)` of a type parameter or an associated type: `T`'s
    /// symbol; null for any other expression.
    fn plainTestOf(self: *Lowerer, e: Sexp) ?SymbolId {
        if (!self.isPlainBuiltin(e)) return null;
        const args = ir.Builtin.args(e);
        if (args.len != 1) return null;
        // `$plain($type(x))` asks about the type of `x`.
        const of = if (args[0].isKind(.builtin) and ir.Builtin.args(args[0]).len == 1) ir.Builtin.args(args[0])[0] else args[0];
        const ty = self.ctx.typeOf(of) orelse return null;
        return switch (self.ctx.types.get(ty)) {
            .type_var => |sym| self.ctx.localSym(sym),
            else => null,
        };
    }

    fn isPlainBuiltin(self: *Lowerer, e: Sexp) bool {
        if (!e.isKind(.builtin)) return false;
        const name = ir.Builtin.name(e);
        return name == .src and std.mem.eql(u8, leafText(name, self.src), "plain");
    }

    /// Whether `e` is an `and` on the top chain of the condition being
    /// read (`cond_root`).
    fn inChain(self: *Lowerer, e: Sexp) bool {
        return self.inChainFrom(self.cond_root, e);
    }

    fn inChainFrom(self: *Lowerer, n: Sexp, e: Sexp) bool {
        if (!n.isKind(.@"and")) return false;
        if (std.meta.eql(self.parser.span(n), self.parser.span(e))) return true;
        return self.inChainFrom(ir.get(n, .left), e) or self.inChainFrom(ir.get(n, .right), e);
    }

    fn header(self: *Lowerer, cond: Sexp) Error!void {
        try self.pushRegion();
        const saved_root = self.cond_root;
        defer self.cond_root = saved_root;
        self.cond_root = cond;
        const c = try self.readOpt(cond);
        try self.emit(.{ .pos = self.posOf(cond), .what = .use, .uses = try self.list(c) });
        try self.popRegion(self.posOf(cond));
    }

    /// A block a label on a line of its own names (`$done:`): its
    /// statements, which `break $done` leaves to the point after it.
    fn labeledBlock(self: *Lowerer, label: []const u8, b: Sexp) Error!void {
        const x = try self.newBlock();
        try self.loops.append(self.a, .{ .label = label, .brk = x, .cont = null, .depth = self.regions.items.len, .value = null });
        self.fresh = .empty;
        try self.blockStmts(b);
        _ = self.loops.pop();
        try self.goto(x);
        self.cur = x;
    }

    fn blockStmts(self: *Lowerer, b: Sexp) Error!void {
        const names = try self.bodyNames();
        if (!b.isKind(.block)) {
            self.standsIn(names, &.{});
            return self.stmt(b);
        }
        try self.pushRegion();
        for (ir.Block.stmts(b), 0..) |s, i| {
            self.standsIn(names, ir.Block.stmts(b)[0..i]);
            try self.stmt(s);
        }
        try self.popRegion(self.posOf(b));
    }

    fn whileStmt(self: *Lowerer, s: Sexp, loop_value: ?VarId) Error!void {
        const label = self.label;
        self.label = null;
        const outer = self.fresh;
        self.fresh = .empty;
        defer self.fresh = outer;
        const cond = ir.While.cond(s);
        if (rig.bindsInCondition(cond)) return self.whileChain(s, label, loop_value);
        const h = try self.newBlock();
        try self.goto(h);
        self.cur = h;
        const forever = cond == .src and std.mem.eql(u8, leafText(cond, self.src), "true");
        const b = try self.newBlock();
        const x = try self.newBlock();
        const st = try self.newBlock();
        // A jump in the condition (`?? break`) leaves the loop too.
        try self.loops.append(self.a, .{ .label = label, .brk = x, .cont = st, .depth = self.regions.items.len, .value = loop_value, .view = self.takeLoopView() });
        try self.header(cond);
        if (forever) try self.goto(b) else try self.branch(b, x);
        const step = ir.While.step(s);
        // One iteration's region holds the body's and the step's
        // temporaries; `continue` goes to the step inside it.
        self.cur = b;
        try self.pushRegion();
        self.loops.items[self.loops.items.len - 1].cont_depth = self.regions.items.len;
        const mark = try self.kinds.narrow(try self.plainTests(cond));
        if (try self.neverPlain(cond)) self.cur = try self.newBlock() else try self.blockStmts(ir.While.body(s));
        try self.goto(st);
        self.cur = st;
        if (step != .nil) try self.stmt(step);
        self.kinds.widen(mark);
        try self.popRegion(self.posOf(s));
        try self.goto(h);
        _ = self.loops.pop();
        self.cur = x;
    }

    /// A `while` whose condition binds (`e as x`, `f() as a, b`,
    /// `e as .item(x)`, alone or joined by `and`): each pass runs the
    /// parts (`condChain`), then the body, and the step, in the scopes of
    /// the bindings when it reads one of them and after they end
    /// otherwise; a part that fails ends the loop.
    fn whileChain(self: *Lowerer, s: Sexp, label: ?[]const u8, loop_value: ?VarId) Error!void {
        const h = try self.newBlock();
        try self.goto(h);
        self.cur = h;
        const x = try self.newBlock();
        const st = try self.newBlock();
        try self.loops.append(self.a, .{ .label = label, .brk = x, .cont = st, .depth = self.regions.items.len, .value = loop_value, .view = self.takeLoopView() });
        const base = self.regions.items.len;
        const mark = self.kinds.narrowed.items.len;
        const pushed = try self.condChain(ir.While.cond(s), x, true);
        // A step that reads a binding of the condition runs in its scope,
        // after the body; any other runs once the bindings have ended,
        // where `continue` goes too (SPEC "Joined bindings").
        const step = ir.While.step(s);
        const inside = step != .nil and try self.stepReadsBinding(ir.While.cond(s), step);
        self.loops.items[self.loops.items.len - 1].cont_depth = if (inside) self.regions.items.len else base;
        try self.blockStmts(ir.While.body(s));
        if (!inside) for (0..pushed) |_| try self.popRegion(self.posOf(s));
        try self.goto(st);
        self.cur = st;
        if (step != .nil) try self.stmt(step);
        self.kinds.widen(mark);
        if (inside) for (0..pushed) |_| try self.popRegion(self.posOf(s));
        try self.goto(h);
        _ = self.loops.pop();
        self.cur = x;
    }

    /// Whether `step` reads a name a part of `cond` binds: an `as`
    /// name, a result `as` binds, or a field a pattern binds.
    fn stepReadsBinding(self: *Lowerer, cond: Sexp, step: Sexp) Error!bool {
        const Reads = struct {
            l: *Lowerer,
            step: Sexp,
            found: bool = false,
            fn reads(r: *@This(), leaf: Sexp) void {
                const sym = r.l.ctx.symbolOf(leaf) orelse return;
                if (sema.findUse(r.l.ctx, r.step, sym) != null) r.found = true;
            }
            pub fn part(r: *@This(), p: Sexp) Error!void {
                if (p.isKind(.as)) r.reads(ir.As.name(p));
                if (p.isKind(.as_results)) for (ir.AsResults.names(p).items()) |n| {
                    if (n.isKind(.set)) r.reads(ir.Set.target(n));
                };
                if (p.isKind(.as_match)) for (r.l.ctx.payloadBindings(ir.Arm.pattern(rig.asMatchArm(p))) orelse &.{}) |b| {
                    if (b != .nil) r.reads(b);
                };
            }
        };
        var r: Reads = .{ .l = self, .step = step };
        try rig.eachGuardPart(cond, &r);
        return r.found;
    }

    fn forStmt(self: *Lowerer, s: Sexp, loop_value: ?VarId) Error!void {
        const label = self.label;
        self.label = null;
        const outer = self.fresh;
        self.fresh = .empty;
        defer self.fresh = outer;
        const mode = ir.For.mode(s).tag;
        const source = ir.For.source(s);
        const pos = self.posOf(s);
        const src_ty = sema.unwrapViews(self.ctx, try self.typeOf(source));
        // The loop's own scope holds what the header binds: the source.
        try self.pushRegion();
        var src_var: VarId = undefined;
        // A bare `for` over an owned place: its names are for use (Core s4).
        var for_use = false;
        {
            try self.pushRegion();
            const v: ?VarId = switch (mode) {
                .read, .write => blk: {
                    // A view of a value the header makes is a view of the
                    // header's temporary, which ends with the header, before
                    // the loop walks it: a place in one is rejected, also
                    // where the value copies. A whole value of plain data is
                    // read as its value, which carries no loan (Core §3, §4).
                    if (self.madeSubject(source)) {
                        if (mode == .write) return abstain("a write view of a made value");
                        if (self.placeInMade(source)) return self.found(.C5, pos, "a view of a part of a value the header makes, which ends with it", .{});
                        if (isBranching(source)) {
                            const whole = try self.typeOf(source);
                            if (self.madeEverywhere(source) and (try self.kinds.of(whole)).kind.copies()) break :blk try self.eval(source, .take, null);
                            break :blk try self.viewJoin(whole, source, pos);
                        }
                        const p = try self.place(source) orelse blk2: {
                            const t = try self.eval(source, .take, null) orelse return abstain("a view of a constant");
                            break :blk2 Place{ .root = t, .path = &.{}, .ty = self.f.vars.items[t].ty };
                        };
                        const view = try self.viewPlace(p, .read, source, try self.typeOf(source));
                        const inner = try self.typeOf(source);
                        if ((try self.kinds.of(inner)).kind.copies()) {
                            const c = try self.temp(inner, pos);
                            try self.emit(.{ .pos = pos, .what = .copy, .reads = try self.one(view), .def = c });
                            break :blk c;
                        }
                        break :blk view;
                    }
                    const p = try self.place(source) orelse return abstain("a `for` over a view of an unusual value");
                    break :blk try self.viewWalked(p, if (mode == .read) .read else .write, source, try self.typeOf(source));
                },
                .move => if (source == .src) blk: {
                    const x = self.varOf(source) orelse return abstain("a `for` moving something not a local");
                    break :blk try self.moveWhole(x, pos);
                } else try self.moveOut(source, pos, .take),
                .iter => if (source.isKind(.@"..")) try self.eval(source, .read, null) else if (self.madeSubject(source)) blk: {
                    // A value the header makes is taken, and so is the made
                    // value the source is a part of; a branching value is
                    // taken leaf by leaf (Core §3). A part that copies is
                    // taken alone, as `k = mk().v` takes it, with the loans
                    // of the views it holds and none of the whole's.
                    if (try self.copiesByBounds(source)) break :blk try self.eval(source, .take, null);
                    // An array of plain data in a value that owns something
                    // is walked there, and the value held, as a List in one is.
                    if (self.ctx.types.get(src_ty) == .array and (source.isKind(.member) or source.isKind(.index)) and (try self.kinds.of(src_ty)).kind == .plain and (try self.kinds.of(try self.typeOf(chainRoot(source)))).kind == .owning) {
                        const hp = try self.heldPart(source, "the `for` source");
                        break :blk try self.viewPlace(hp.place, .read, source, hp.place.ty);
                    }
                    if (source.isKind(.member) or source.isKind(.index)) break :blk try self.heldView(source, "the `for` source", .read);
                    break :blk try self.eval(source, .take, null);
                } else if (try self.place(source)) |p| blk: {
                    if (try bareLoopView(self, p, source)) |view| break :blk view;
                    if ((try self.kinds.of(p.ty)).kind.copies()) break :blk try self.placeValue(p, .read, null, source);
                    // A bare place is read where it stands (Core s1, planned).
                    if (!self.planned) return abstain("a `for` over a bare place (Core s1, planned)");
                    for_use = (try self.kinds.of(p.ty)).kind == .owning;
                    break :blk try self.viewWalked(p, .read, source, p.ty);
                } else try self.eval(source, .take, null),
                else => return abstain("an unusual `for`"),
            };
            const src = v orelse blk: {
                // A literal or constant source holds no loan.
                const c = try self.temp(try self.typeOf(source), pos);
                try self.emit(.{ .pos = pos, .what = .make, .def = c });
                break :blk c;
            };
            src_var = try self.hold(src, "the `for` source", pos);
            try self.popRegion(pos);
        }
        const h = try self.newBlock();
        try self.goto(h);
        self.cur = h;
        try self.emit(.{ .pos = pos, .what = .use, .uses = try self.one(src_var) });
        const b = try self.newBlock();
        const x = try self.newBlock();
        try self.branch(b, x);
        try self.loops.append(self.a, .{ .label = label, .brk = x, .cont = h, .depth = self.regions.items.len, .value = loop_value, .view = self.takeLoopView() });
        self.cur = b;
        try self.pushRegion();
        // Each element: a copy, or owned when the source is, or else a
        // view of the source, carrying its loans.
        const var_leaf = ir.For.@"var"(s);
        if (var_leaf != .nil and !std.mem.eql(u8, leafText(var_leaf, self.src), "_")) {
            try self.bindHeld(var_leaf, .{ .v = src_var, .pos = pos, .ty = src_ty }, self.elementOf(src_ty));
            // An element of a source the loop moves is its own, and so is
            // one of a whole value its header makes, which it takes.
            const walks = self.f.vars.items[src_var].kind;
            const elem: VarId = @intCast(self.f.vars.items.len - 1);
            const owned = mode == .iter and self.madeSubject(source) and !source.isKind(.@"..") and !source.isKind(.member) and !source.isKind(.index) and walks != .read_view and walks != .write_view;
            if (mode != .move and !owned) try self.loop_elems.put(self.a, elem, if (walks == .read_view or walks == .write_view) src_var else null);
            // A copy of plain data read over what a read view walks: `?x`
            // views the slot where the loop reads it (`slotElem`).
            if (mode != .move and mode != .write and walks == .read_view and readsWhereItStands(self, mode, source)) if (self.elementOf(src_ty)) |et| {
                if (try self.slotElem(et, self.f.vars.items[elem])) try self.slot_elems.put(self.a, elem, {});
            };
            if (for_use) try self.for_use.put(self.a, @intCast(self.f.vars.items.len - 1), {});
        }
        const idx_leaf = ir.For.index(s);
        if (idx_leaf != .nil and !std.mem.eql(u8, leafText(idx_leaf, self.src), "_")) {
            const iv = try self.bind(idx_leaf, 0);
            try self.emit(.{ .pos = pos, .what = .make, .def = iv });
        }
        const names = try self.bodyNames();
        for (ir.Block.stmts(ir.For.body(s)), 0..) |st, i| {
            self.standsIn(names, ir.Block.stmts(ir.For.body(s))[0..i]);
            try self.stmt(st);
        }
        try self.popRegion(pos);
        try self.goto(h);
        _ = self.loops.pop();
        self.cur = x;
        try self.popRegion(pos);
    }

    fn findLoop(self: *Lowerer, label: Sexp) Error!Loop {
        var i = self.loops.items.len;
        const want = if (label == .nil) null else leafText(label, self.src);
        while (i > self.loop_floor) {
            i -= 1;
            const lp = self.loops.items[i];
            // `break` inside a `match` leaves the loop (Core §8).
            if (want == null) {
                if (lp.cont != null) return lp;
                continue;
            }
            if (lp.label) |have| if (std.mem.eql(u8, have, want.?)) return lp;
        }
        return abstain("a jump to an unknown loop");
    }

    /// Whether the loop being entered is a value read in place, once.
    fn takeLoopView(self: *Lowerer) bool {
        defer self.loop_view = false;
        return self.loop_view;
    }

    fn jump(self: *Lowerer, s: Sexp) Error!void {
        const pos = self.posOf(s);
        if (s.isKind(.@"continue")) {
            const lp = try self.findLoop(ir.Continue.label(s));
            try self.unwind(lp.cont_depth orelse lp.depth, pos, false);
            try self.goto(lp.cont orelse return abstain("`continue` out of a `match`"));
            return;
        }
        const lp = try self.findLoop(ir.Break.label(s));
        const v = ir.Break.value(s);
        if (v != .nil) {
            const lv = lp.value orelse return abstain("a `break` value of a loop that is not a value");
            // A `break` value is consumed like a result (SPEC §6); where
            // the loop's value is read, a write view is read through.
            // A bare name declared in the loop leaves for good, and
            // moves (Core s1); one from outside the loop takes `<x`.
            const local: ?VarId = if (v != .src) null else if (self.varOf(v)) |x| blk: {
                const in_loop = if (self.region_of.get(x)) |r| r >= lp.depth else false;
                const moves = !(try self.kinds.of(self.f.vars.items[x].ty)).kind.copies();
                break :blk if (in_loop and moves and !self.f.vars.items[x].alias) x else null;
            } else null;
            // A write view leaving is live, with its loan, until the
            // scope's defers end (Core §7), as a returned one is: it is
            // held as the view, and read through past them.
            const vty = try self.typeOf(v);
            const held: ?VarId = if (self.ctx.types.get(vty) == .write_view and self.f.vars.items[lv].kind != .write_view) try self.newVar("the break value", vty, true, self.posOf(v)) else null;
            const into = held orelse lv;
            if (lp.view) {
                // `?loop`: each `break` value is a leaf of the view, read
                // where it is (Core §3), as a branch of `?(a if c else b)`.
                try self.valueInto(v, .view, into);
            } else if (local) |x| try self.store(into, try self.moveWhole(x, self.posOf(v)), self.posOf(v)) else try self.storeTaken(v, into);
            if (held) |h| {
                try self.unwind(lp.depth, pos, false);
                try self.store(lv, h, pos);
                try self.goto(lp.brk);
                return;
            }
        }
        try self.unwind(lp.depth, pos, false);
        try self.goto(lp.brk);
    }

    /// `return e` or a `fun`'s last value: the value, then every region
    /// left, then the return (Core s3, s7).
    fn retValue(self: *Lowerer, e: Sexp) Error!void {
        const r = try self.newVar("the result", try self.viewedResultType(e), true, self.posOf(e));
        const part = self.ret_part;
        self.ret_part = self.ret_ty;
        defer self.ret_part = part;
        try self.pushRegion();
        if (if (self.ret_ty) |rt| try self.bareView(e, rt) else null) |w| try self.store(r, try self.viewBare(e, w), self.posOf(e)) else try self.valueInto(e, .ret, r);
        try self.popRegion(self.posOf(e));
        if (self.cur == null) return;
        // The function fails when it returns an error value (SPEC
        // "Failing"): always where every branch gives one, on some paths
        // for a branching value with an error leaf.
        const ty = self.f.vars.items[r].ty;
        const fails: Fails = if (try self.surelyFails(e)) .yes else if (self.ctx.types.get(ty) == .fallible) .maybe else .no;
        try self.ret(try self.one(r), self.posOf(e), fails);
    }

    /// Whether the function surely fails by giving `e`: `e` is an error
    /// value, or branches, and each branch that gives a value gives one
    /// (Core s3: "a `return` that may also succeed is not such a place").
    fn surelyFails(self: *Lowerer, e: Sexp) Error!bool {
        // A `fun` whose result cannot fail gives an error as its value; a
        // `sub`'s result is `void`, whether it can fail or not.
        if (self.ret_ty) |rt| switch (self.ctx.types.get(rt)) {
            .fallible, .void => {},
            else => return false,
        };
        var leaves: std.ArrayList(Sexp) = .empty;
        if (!try self.joinLeaves(e, &leaves)) try leaves.append(self.a, e);
        var gives = false;
        for (leaves.items) |leaf| {
            // A branch that gives nothing leaves by a way of its own.
            if (leaf.isKind(.@"return") or leaf.isKind(.panic) or self.ctx.neverReturns(leaf)) continue;
            if (!sema.isErrorValue(self.ctx, try self.typeOf(leaf))) return false;
            gives = true;
        }
        return gives;
    }

    /// `return a, b`: each part leaves the function as `return x` does,
    /// left to right, each taken by the result declared in its position
    /// (Core s3, s7), then every region left, then the return.
    fn retResults(self: *Lowerer, e: Sexp) Error!void {
        const pos = self.posOf(e);
        const declared = (if (self.ret_ty) |rt| sema.resultsOf(self.ctx, rt) else null) orelse return abstain("several results where one is declared");
        const values = ir.Results.values(e);
        if (values.len != declared.len) return abstain("a `return` of as many results as are not declared");
        const rs = try self.a.alloc(VarId, values.len);
        const part = self.ret_part;
        defer self.ret_part = part;
        try self.pushRegion();
        for (values, declared, rs) |v, d, *r| {
            self.ret_part = d;
            r.* = try self.newVar("a result", try self.viewedAs(v, try self.resultTypeAs(try self.typeOf(v), d), d), true, self.posOf(v));
            if (try self.bareView(v, d)) |w| try self.store(r.*, try self.viewBare(v, w), self.posOf(v)) else try self.valueInto(v, .ret, r.*);
        }
        try self.popRegion(pos);
        if (self.cur == null) return;
        try self.ret(rs, pos, .no);
    }

    /// `panic(a, b)`: its values are read, and the program ends there,
    /// running no drop or `defer`: the path ends with no exit.
    fn panicStmt(self: *Lowerer, s: Sexp) Error!void {
        if (self.in_defer) return abstain("a `panic` in deferred code");
        var reads: std.ArrayList(VarId) = .empty;
        for (try self.flatArgs(ir.Panic.args(s))) |a| if (try self.eval(a, .read, null)) |v| try reads.append(self.a, v);
        try self.emit(.{ .pos = self.posOf(s), .what = .use, .reads = reads.items });
        try self.endPath(self.posOf(s));
    }

    /// The path ends at `pos`, at a `panic` or a call that never returns,
    /// with no exit: nothing is dropped, and a var whose drop reads what
    /// it views, as a running task's does, keeps it to here (Core s3).
    fn endPath(self: *Lowerer, pos: u32) Error!void {
        var held: std.ArrayList(VarId) = .empty;
        for (self.regions.items) |r| for (r.vars.items) |v| if (self.f.vars.items[v].drop_reads) try held.append(self.a, v);
        if (held.items.len > 0) try self.emit(.{ .pos = pos, .what = .use, .keep = held.items });
        self.cur = null;
    }

    /// The arguments of a call that formats them (`print`, `String(...)`,
    /// `add`, `panic`), each template's slots in its place: a template's
    /// slots are the call's arguments (SPEC "Templates").
    fn flatArgs(self: *Lowerer, args: []const Sexp) Error![]const Sexp {
        var out: std.ArrayList(Sexp) = .empty;
        for (args) |a| {
            if (!a.isKind(.template)) {
                try out.append(self.a, a);
                continue;
            }
            for (0..rig.Template.slotCount(a)) |i| try out.append(self.a, rig.Template.value(a, i));
        }
        return out.items;
    }

    /// Leave the function: every scope's drops and `defer`s, then the
    /// return. Where it may fail, the `errdefer`s run on a path of their
    /// own (SPEC "defer and errdefer").
    fn ret(self: *Lowerer, r: []const VarId, pos: u32, fails: Fails) Error!void {
        if (self.in_defer) return abstain("a return from deferred code");
        if (fails == .maybe and self.hasErrdefer()) {
            const ok = try self.newBlock();
            const err = try self.newBlock();
            try self.branch(ok, err);
            self.cur = ok;
            try self.retPath(r, pos, false);
            self.cur = err;
            try self.retPath(r, pos, true);
            return;
        }
        try self.retPath(r, pos, fails == .yes);
    }

    fn retPath(self: *Lowerer, r: []const VarId, pos: u32, fails: bool) Error!void {
        try self.unwind(0, pos, fails);
        // An error that leaves a closure called once gives up what its body
        // names of what it took.
        if (fails) for (self.taken.items) |v| if (self.given_up.contains(v)) try self.absent(try self.one(v), pos);
        // A write parameter's caller sees what it holds (Core s7).
        try self.emit(.{ .pos = pos, .what = .ret, .reads = r, .keep = self.write_params.items });
        self.cur = null;
    }

    // ---- values ---------------------------------------------------------

    fn list(self: *Lowerer, v: ?VarId) Error![]const VarId {
        const x = v orelse return &.{};
        return self.one(x);
    }

    fn one(self: *Lowerer, v: VarId) Error![]const VarId {
        const s = try self.a.alloc(VarId, 1);
        s[0] = v;
        return s;
    }

    /// `ty`, or `want` where `ty` is a view of a `want`: the value a
    /// context that wants it reads through the view.
    fn wantedValue(self: *Lowerer, ty: TypeId, want: ?TypeId) Error!TypeId {
        const w = want orelse return ty;
        return switch (self.ctx.types.get(ty)) {
            .write_view, .read_view => |inner| if (inner == w) w else ty,
            else => ty,
        };
    }

    /// Whether a slice of a value of type `ty`, itself or through a
    /// write view, slices a `?String` or a read view: what that views
    /// cannot change while its own loans live, which the slice carries.
    fn slicesStringView(self: *Lowerer, ty: TypeId) bool {
        const t = switch (self.ctx.types.get(ty)) {
            .write_view => |inner| inner,
            else => ty,
        };
        return switch (self.ctx.types.get(t)) {
            .string_view, .read_view => true,
            else => false,
        };
    }

    /// Whether a slice of a value of type `ty` slices a `Static`: plain
    /// data that views only bytes that live for the whole program, so the
    /// slice is a copy that carries no loan.
    fn slicesStatic(self: *Lowerer, ty: TypeId) bool {
        return sema.unwrapViews(self.ctx, ty) == self.ctx.types.static_id;
    }

    fn innerOf(self: *Lowerer, ty: TypeId) Error!TypeId {
        return switch (self.ctx.types.get(ty)) {
            .write_view, .read_view => |t| t,
            else => abstain("an unexpected view type"),
        };
    }

    /// Lower `e` and store its value in `j` (a branch of a branching
    /// value, a block's last value, a result).
    fn valueInto(self: *Lowerer, e: Sexp, how: How, j: VarId) Error!void {
        const k = e.kind() orelse return self.storeValue(e, how, j);
        switch (k) {
            .@"if" => try self.ifInto(e, how, j),
            .match => try self.matchInto(e, how, j),
            .@"??", .@"catch" => try self.fallback(e, how, j),
            // A `raw` block gives its last statement's value as any block
            // does (SPEC §15: "A `raw` block can yield a value").
            .raw_block => try self.valueInto(ir.RawBlock.body(e), how, j),
            .block => {
                const stmts = ir.Block.stmts(e);
                if (stmts.len == 0) return abstain("an empty block value");
                const names = try self.bodyNames();
                try self.pushRegion();
                for (stmts[0 .. stmts.len - 1], 0..) |s, i| {
                    self.standsIn(names, stmts[0..i]);
                    try self.stmt(s);
                }
                const last = stmts[stmts.len - 1];
                self.standsIn(names, stmts[0 .. stmts.len - 1]);
                if (self.isValue(last)) {
                    try self.reachable();
                    const saved = self.tail_floor;
                    self.tail_floor = self.tail_floor orelse self.regions.items.len - 1;
                    try self.pushRegion();
                    try self.valueInto(last, how, j);
                    try self.popRegion(self.posOf(last));
                    self.tail_floor = saved;
                } else try self.stmt(last);
                try self.popRegion(self.posOf(e));
            },
            .@"return", .panic => try self.stmtIn(e),
            .@"break", .@"continue" => try self.jump(e),
            // A loop a `?` is before (`?loop`), or one that is a leaf of a
            // join a `?` is before: its `break` values are its leaves.
            .@"while", .labeled => if (how == .view and self.valueLoop(e)) {
                const loop = if (k == .labeled) ir.Labeled.stmt(e) else e;
                if (k == .labeled) self.label = leafText(ir.Labeled.label(e), self.src);
                self.loop_view = true;
                if (loop.isKind(.@"while")) try self.whileStmt(loop, j) else try self.forStmt(loop, j);
            } else try self.storeValue(e, how, j),
            else => if (self.ctx.neverReturns(e)) try self.stmtIn(e) else try self.storeValue(e, how, j),
        }
    }

    /// A loop, labeled or not, that a `break` leaves with a value: the
    /// one loop a sigil goes before (`?loop`, `<loop`).
    fn valueLoop(self: *const Lowerer, e: Sexp) bool {
        const label: ?[]const u8 = if (e.isKind(.labeled)) leafText(ir.Labeled.label(e), self.src) else null;
        const loop = if (e.isKind(.labeled)) ir.Labeled.stmt(e) else e;
        if (!loop.isKind(.@"while") and !loop.isKind(.@"for")) return false;
        var breaks: std.ArrayList(Sexp) = .empty;
        defer breaks.deinit(self.a);
        self.loopBreaks(ir.get(loop, .body), label, true, &breaks) catch return false;
        return breaks.items.len > 0;
    }

    /// The `break` values of `e`, a loop with some (`valueLoop`).
    fn breakValues(self: *const Lowerer, e: Sexp, out: *std.ArrayList(Sexp)) Error!void {
        const label: ?[]const u8 = if (e.isKind(.labeled)) leafText(ir.Labeled.label(e), self.src) else null;
        const loop = if (e.isKind(.labeled)) ir.Labeled.stmt(e) else e;
        var breaks: std.ArrayList(Sexp) = .empty;
        defer breaks.deinit(self.a);
        try self.loopBreaks(ir.get(loop, .body), label, true, &breaks);
        for (breaks.items) |b| try out.append(self.a, ir.Break.value(b));
    }

    /// The `break`s with a value in `e` that leave the loop whose body
    /// `e` is (labeled `label`), in source order: an unlabeled one not
    /// inside an inner loop (`top`), and one naming `label` from any
    /// depth (`$out: loop`'s, an inner loop's included), unless an inner
    /// loop is labeled `label` too. A closure's or `defer`'s body is its own.
    fn loopBreaks(self: *const Lowerer, e: Sexp, label: ?[]const u8, top: bool, out: *std.ArrayList(Sexp)) error{OutOfMemory}!void {
        const k = e.kind() orelse return;
        switch (k) {
            .@"break" => {
                if (ir.Break.value(e) == .nil) return;
                const l = ir.Break.label(e);
                const ours = if (l == .nil) top else label != null and std.mem.eql(u8, leafText(l, self.src), label.?);
                if (ours) try out.append(self.a, e);
                return;
            },
            .lambda, .@"defer", .@"errdefer", .gives_up => return,
            // A loop inside labeled `label` too: every jump inside names it.
            .labeled => if (label != null and std.mem.eql(u8, leafText(ir.Labeled.label(e), self.src), label.?)) return,
            // An inner `for`'s source is outside it.
            .@"for" => {
                try self.loopBreaks(ir.For.source(e), label, top, out);
                return self.loopBreaks(ir.For.body(e), label, false, out);
            },
            else => {},
        }
        // Inside an inner loop, an unlabeled jump is that loop's.
        const inner = top and k != .@"while";
        for (e.items()[1..]) |c| try self.loopBreaks(c, label, inner, out);
    }

    /// `a ?? b` and `e catch h`: the left value when it is there, else
    /// the fallback or handler, which may jump (Core §3: each branch in
    /// the parent's context).
    fn fallback(self: *Lowerer, e: Sexp, how: How, j: VarId) Error!void {
        const pos = self.posOf(e);
        const outer = self.fresh;
        self.fresh = .empty;
        defer self.fresh = outer;
        const left = if (e.isKind(.@"??")) ir.get(e, .left) else ir.Catch.value(e);
        const slot = if (e.isKind(.@"catch")) try self.errorSlot(left, pos) else null;
        // The left value is unwrapped, not the value itself: a bare name
        // there never moves (SPEC §7: `(<o)?`, not `<o?`).
        const v = try self.evalPassed(left, if (how == .ret) .take else how, self.f.vars.items[j].ty);
        const ok = try self.newBlock();
        const other = try self.newBlock();
        const x = try self.newBlock();
        try self.branch(ok, other);
        self.cur = ok;
        try self.present(v, pos);
        if (if (self.read_leaves.get(j) == null) try self.viewsMadeLeft(e, left, v) else null) |ty| {
            // The value a made left gives, viewed (`?mk() ?? r` is): a
            // temporary of its statement, held where its error is
            // (`errorSlot`), which the result views (Core §3), so a view
            // of it kept past the statement outlives it.
            const h = try self.newVar("temporary", ty, true, pos);
            try self.regions.items[self.tempRegion()].vars.append(self.a, h);
            try self.store(h, v, pos);
            try self.store(j, try self.viewPlace(.{ .root = h, .path = &.{}, .ty = ty }, .read, left, ty), pos);
        } else try self.storeLeaf(j, v, left);
        try self.goto(x);
        self.cur = other;
        // The fallback is no statement of its own (Core §3), as an `if`
        // branch is not (`ifInto`): its temporaries are its statement's,
        // and only the error a `catch` binds leaves with it.
        const binds = if (slot) |sl| try self.catchError(sl, ir.Catch.name(e), pos) else false;
        const handler = if (e.isKind(.@"??")) ir.get(e, .right) else ir.Catch.handler(e);
        try self.valueInto(handler, if (how == .ret) .take else how, j);
        if (binds) try self.popRegion(pos);
        try self.goto(x);
        self.cur = x;
    }

    /// The value `left`, a result made in the statement (held in `v`),
    /// gives, where `e`, a `catch` of it, gives a read view of that value
    /// (`mk() catch r`, `r: ?R`), not the value, outside any read of the
    /// join in place (`storeLeaf`); null for any other.
    fn viewsMadeLeft(self: *Lowerer, e: Sexp, left: Sexp, v: ?VarId) Error!?TypeId {
        if (!e.isKind(.@"catch") or v == null) return null;
        const viewed = switch (self.ctx.types.get(try self.typeOf(e))) {
            .read_view => |t| t,
            else => return null,
        };
        return switch (self.ctx.types.get(try self.typeOf(left))) {
            .fallible => |f| if (f.ok == viewed) viewed else null,
            else => null,
        };
    }

    /// The hidden `E?` of a fallible call's statement, `E` the call's set
    /// (Core §2, "A failure moves its error"): a var of the statement's
    /// temporaries, made before the call's own, so it is dropped after
    /// them, and empty until the call fails. The call is given a write
    /// view of it, the view its `!` or `catch` marks, but an error holds
    /// no loan, so the call keeps nothing there and its result views none
    /// of it: the view ends with the call and adds no loan. A wait on a
    /// task or a set (`>t!`, `>ts catch`) is a call of its `wait`.
    fn errorSlot(self: *Lowerer, value: Sexp, pos: u32) Error!VarId {
        const err_set = switch (self.ctx.types.get(try self.typeOf(value))) {
            .fallible => |f| f.set,
            else => return abstain("a `catch` or `!` of a value that cannot fail"),
        };
        const v = try self.newVar("the error", err_set, true, pos);
        try self.regions.items[self.tempRegion()].vars.append(self.a, v);
        return v;
    }

    /// The failure edge of a call given a view of `slot`: the callee's failing
    /// `return` stored its error there.
    fn failed(self: *Lowerer, slot: VarId, pos: u32) Error!void {
        try self.emit(.{ .pos = pos, .what = .make, .def = slot });
    }

    /// `e!` on failure: the caller takes the error out of `slot` with
    /// `<` and returns it, the same error, before the scopes it leaves
    /// end (Core §2).
    fn propagateError(self: *Lowerer, slot: VarId, pos: u32) Error!void {
        try self.failed(slot, pos);
        const out = try self.newVar("the failure", self.f.vars.items[slot].ty, true, pos);
        try self.emit(.{ .pos = pos, .what = .move, .moves = try self.one(slot), .def = out, .access = .{ .root = slot, .kind = .whole } });
        try self.ret(try self.one(out), pos, .yes);
    }

    /// A `catch`'s failure edge: `catch |err|` takes the error out of
    /// `slot` with `<` into the handler's own binding, in a region of its
    /// own that ends with the handler (true: the caller pops it); a
    /// `catch` that binds no name, or `_`, takes it nowhere, a statement
    /// `<`, so it drops before the handler runs (Core §2).
    fn catchError(self: *Lowerer, slot: VarId, name: Sexp, pos: u32) Error!bool {
        try self.failed(slot, pos);
        if (name == .nil or std.mem.eql(u8, leafText(name, self.src), "_")) {
            try self.emit(.{ .pos = pos, .what = .kill, .kill = slot, .access = .{ .root = slot, .kind = .whole } });
            return false;
        }
        try self.pushRegion();
        const err = try self.bind(name, 0);
        self.namesOnly(1);
        try self.emit(.{ .pos = pos, .what = .move, .moves = try self.one(slot), .def = err, .access = .{ .root = slot, .kind = .whole } });
        return true;
    }

    fn storeTaken(self: *Lowerer, e: Sexp, j: VarId) Error!void {
        if (e.kind() != null and isBranching(e)) return self.valueInto(e, .take, j);
        const v = try self.eval(e, .take, null);
        try self.store(j, v, self.posOf(e));
    }

    fn storeValue(self: *Lowerer, e: Sexp, how: How, j: VarId) Error!void {
        const floor = self.tail_floor;
        // `(v if c else w)?` gives its branches' last values as it would
        // without the `?` (`eval`): where `v` leaves for good, Core s1
        // moves it, in a value block as in what the function returns.
        if (!e.isKind(.propagate) and !e.isKind(.propagate_none)) self.tail_floor = null;
        defer self.tail_floor = floor;
        if (how == .take and floor != null and e == .src) if (self.varOf(e)) |x| {
            // A block's own binding, as its last value, leaves with it
            // (Core s1: it leaves for good).
            if ((self.region_of.get(x) orelse 0) >= floor.?) {
                try self.store(j, try self.moveWhole(x, self.posOf(e)), self.posOf(e));
                return;
            }
        };
        const v = try self.eval(e, how, self.f.vars.items[j].ty);
        try self.storeLeaf(j, v, e);
    }

    /// Store a branch's value `v`, of leaf `e`, in `j`. Where `j` is a
    /// branching value read in place, a leaf that makes a value is read
    /// where it is too (Core §3): it is a temporary of the statement that
    /// reads the branching value, and `j` holds a loan on it.
    fn storeLeaf(self: *Lowerer, j: VarId, v: ?VarId, e: Sexp) Error!void {
        const pos = self.posOf(e);
        const r = self.read_leaves.get(j) orelse return self.store(j, v, pos);
        const made = v orelse return self.store(j, v, pos);
        const mv = self.f.vars.items[made];
        // A leaf's value that is no view was made there (a call's result,
        // `n + 1`), whatever its type: a temporary of the statement. A
        // made fallible left (`?(geti() catch 0)`) gives what it holds
        // when it does not fail.
        if (mv.kind == .read_view or mv.kind == .write_view) return self.store(j, v, pos);
        // A negated number literal (`-1`) is a constant, as `1` is (Core
        // s7): it lives for the whole program.
        if (e.isKind(.neg)) {
            const n = ir.get(e, .operand);
            if (n == .src and self.ctx.symbolOf(n) == null) return self.store(j, v, pos);
        }
        const ty = switch (self.ctx.types.get(mv.ty)) {
            .fallible => |f| f.ok,
            else => mv.ty,
        };
        const h = try self.newVar("temporary", ty, true, pos);
        try self.regions.items[r].vars.append(self.a, h);
        try self.store(h, made, pos);
        try self.store(j, try self.viewPlace(.{ .root = h, .path = &.{}, .ty = ty }, .read, e, ty), pos);
    }

    /// `e`, a read view of `operand`, a branching value (`?(a if c else
    /// b)`, `?(o ?? d)`, `?(f() catch d)`, `?o?`): a view of each leaf
    /// (Core §3), held by one read view. A leaf that is a place is viewed
    /// there, so the view carries a loan on it (on the whole optional
    /// `o ?? d` unwraps); a made leaf is a temporary of the statement,
    /// which the view holds a loan on (`storeLeaf`), so a view kept past
    /// the statement outlives it (Core s7); a literal leaf lives for the
    /// whole program and carries none.
    fn viewJoin(self: *Lowerer, ty: TypeId, operand: Sexp, pos: u32) Error!VarId {
        const t = try self.viewTemp(ty, .read_view, pos);
        try self.read_leaves.put(self.a, t, self.tempRegion());
        try self.valueInto(operand, .view, t);
        return t;
    }

    /// A call of a builtin of Zig's (`$intCast(n)`, in `raw`): it reads
    /// its operands where they stand and keeps none of them. A result
    /// that may hold a view or own something says nothing of where it
    /// came from (`$bitCast` to a `?T`): only that is left unchecked.
    fn zigBuiltin(self: *Lowerer, e: Sexp) Error!?VarId {
        const pos = self.posOf(e);
        var reads: std.ArrayList(VarId) = .empty;
        for (ir.Builtin.args(e)) |arg| {
            if (self.namesType(arg)) continue;
            if (try self.eval(arg, .read, null)) |v| try reads.append(self.a, v);
        }
        try self.emit(.{ .pos = pos, .what = .use, .uses = reads.items });
        const ty = self.ctx.typeOf(e) orelse return null;
        if (ty == self.ctx.types.void_id) return null;
        if ((try self.kinds.of(ty)).kind != .plain) return abstain("a builtin's result that is no plain data");
        return null;
    }

    /// Whether an operand of a builtin names a type (`$size(Int)`), one that
    /// may be none or fail among them: the `?` of `$size(Int?)` unwraps
    /// nothing, and nothing leaves there.
    fn namesType(self: *Lowerer, arg: Sexp) bool {
        var x = arg;
        while (x.isKind(.propagate) or x.isKind(.propagate_none)) x = ir.get(x, .value);
        if (self.ctx.instanceOf(x)) |i| return i == .type;
        return self.ctx.typeOf(x) == null;
    }

    /// `e`, what `e!`, `e?`, `e ?? d`, or `e catch h` unwraps: a
    /// branching value's own leaves are last values (`tail_floor`); any
    /// other operand (`f(v)?`, a bare `v?`) is unwrapped where it is
    /// (SPEC §7), and hands on no name.
    fn evalPassed(self: *Lowerer, e: Sexp, how: How, want: ?TypeId) Error!?VarId {
        const floor = self.tail_floor;
        defer self.tail_floor = floor;
        if (!isBranching(e)) self.tail_floor = null;
        return self.eval(e, how, want);
    }

    /// Lower an expression in a context; the var holding its value, or
    /// null for a value that holds no loan and needs no drop (a literal,
    /// a constant, nothing).
    fn eval(self: *Lowerer, e: Sexp, how: How, want: ?TypeId) Error!?VarId {
        const pos = self.posOf(e);
        // An API object of a read view of plain data, or of a type
        // parameter's value, views a copy, a local of the erasing block
        // (Core §4): a new value made of what the view sees, carrying no
        // loan on it, which the object views.
        if (self.ctx.erasureOf(e)) |er| if (er.copy and !sameErased(e, self.erasing)) {
            const saved = self.erasing;
            self.erasing = e;
            defer self.erasing = saved;
            const v = try self.eval(e, .read, null) orelse return abstain("an API object of a constant's copy");
            const c = try self.newVar("the copy an API object views", er.from, true, pos);
            try self.regions.items[@min(self.stmt_scope, self.regions.items.len - 1)].vars.append(self.a, c);
            try self.emit(.{ .pos = pos, .what = .make, .reads = try self.one(v), .def = c, .unpoint = true });
            return try self.viewPlace(.{ .root = c, .path = &.{}, .ty = er.from }, .read, e, er.view);
        };
        const k = e.kind() orelse return self.leafValue(e, how, want);
        // A compile-time call is a constant: the checker computed it.
        if (k == .ct_call) return null;
        switch (k) {
            .member, .index => {
                if (k == .member and try self.constant(e)) return null;
                if (self.constRooted(e)) {
                    try self.constIndexes(e);
                    return null;
                }
                const p = try self.place(e) orelse return abstain("an unusual access");
                return try self.placeValue(p, how, want, e);
            },
            .call => {
                const v = try self.call(e, how, &.{});
                if (!self.ctx.neverReturns(e)) return v;
                try self.endPath(self.posOf(e));
                return null;
            },
            // A destructure's target takes its result, which leaves the
            // statement's hidden var of results (`destructure`).
            .result_part => {
                const p = self.part orelse return abstain("a result part out of place");
                self.part = null;
                return p;
            },
            .read, .write => {
                const operand = ir.get(e, .operand);
                if (k == .write) return try self.viewPlace(try self.writePlace(operand), .write, e, try self.typeOf(e));
                // A written `?-1` views a number literal, which lives for
                // the whole program (Core s7), as `?1` does; a bare `-1`
                // given as a view argument is still made in its statement.
                if (operand.isKind(.neg)) {
                    const n = ir.get(operand, .operand);
                    if (n == .src and self.ctx.symbolOf(n) == null) return null;
                }
                const p = try self.place(operand) orelse blk: {
                    if (isBranching(operand) or self.valueLoop(operand)) return try self.viewJoin(try self.typeOf(e), operand, pos);
                    const t = try self.eval(operand, .take, null) orelse return null;
                    break :blk Place{ .root = t, .path = &.{}, .ty = self.f.vars.items[t].ty };
                };
                return try self.viewPlace(p, .read, e, try self.typeOf(e));
            },
            .move => return self.move(e, how),
            .clone => {
                const operand = ir.Clone.operand(e);
                const t = try self.temp(try self.typeOf(e), pos);
                self.f.vars.items[t].made_t = true;
                if (self.kinds.generic) {
                    var held: kinds.Held = .{ .a = self.a };
                    try held.walk(self.ctx, self.f.vars.items[t].ty, null);
                    try self.unboundedItem(held, .Clone, pos, self.textOf(e));
                }
                const p = try self.place(operand) orelse {
                    // `+mk()`: a new owner of what the temporary holds.
                    const m = try self.eval(operand, .read, null) orelse return abstain("a clone of a constant");
                    try self.emit(.{ .pos = pos, .what = .make, .reads = try self.one(m), .def = t, .unpoint = self.isRef(self.f.vars.items[m].ty), .made = try madeOfTypeVars(self, self.f.vars.items[t]) });
                    return t;
                };
                // `+x` reads `x` and makes a new owner of its value, part by
                // part (Core s2): it carries the loans of the views the value
                // holds; through a view, `+r` of a `?T` is a new `T`, which
                // carries no loan on what `r` sees, and `+s` of a `?String` view
                // makes a String that holds none.
                const through = p.via != .own or self.isRef(p.ty) or sema.unwrapViews(self.ctx, p.ty) == self.ctx.types.string_view_id;
                try self.emit(.{ .pos = pos, .what = .make, .reads = try self.one(p.root), .def = t, .unpoint = through, .access = .{ .root = p.root, .path = p.loanPath(), .deref = p.via == .write or p.under_write, .kind = .read }, .made = try madeOfTypeVars(self, self.f.vars.items[t]) });
                return t;
            },
            .@"if", .block, .raw_block, .match, .@"??", .@"catch" => {
                // A branching value read where it stands is copied there;
                // a Cell of an owner in the copy shares what a later read
                // view of its place may change (Core s9), which the oracle
                // does not model.
                if (how == .read) {
                    const ti = self.ctx.typeInfo(try self.typeOf(e));
                    if (ti.cell) return abstain("a branching value holding a Cell, read");
                }
                // Read where it stands, a branching value of a type that
                // does not copy is each leaf read in place: a view, held
                // until what reads it is done (Core §3, §6: `print(a if c
                // else b, grow(!a))` reads `a` as `?a` would).
                // Where the context wants the value a view of its type
                // reaches (a binding of an `Int` from `w if c else v`, with
                // `w, v: !Int`), each branch is read as that value (Core §4).
                const ty = try self.wantedValue(try self.typeOf(e), want);
                const in_place = (how == .read or how == .view) and !(try self.kinds.of(ty)).kind.copies();
                // A branch whose every leaf is a write view (its type is
                // `!T`) is a write view of the leaf it took (Core §4).
                const view_kind: kinds.Kind = if (self.ctx.types.get(ty) == .write_view) .write_view else .read_view;
                const t = if (in_place) try self.viewTemp(ty, view_kind, pos) else try self.temp(ty, pos);
                if (in_place) try self.read_leaves.put(self.a, t, self.tempRegion());
                try self.valueInto(e, how, t);
                return t;
            },
            .propagate, .propagate_none => {
                // `e!` and `e?` leave the function on failure or absence,
                // dropping every temporary and binding so far (Core s10, §3).
                const inner = ir.get(e, .value);
                const slot = if (k == .propagate) try self.errorSlot(inner, pos) else null;
                // `(v if c else w)?` returns the leaves `return (v if c
                // else w)` does, which leave for good (Core s1); a bare
                // `v?` is read where it is.
                const returns = k == .propagate_none and isBranching(inner);
                const v = try self.evalPassed(inner, if (how == .ret and !returns) .take else how, want);
                const exit = try self.newBlock();
                const on = try self.newBlock();
                try self.branch(on, exit);
                self.cur = exit;
                // `e!` fails the function with the error its statement
                // holds; `e?` returns `none`.
                if (slot) |sl| try self.propagateError(sl, pos) else try self.ret(&.{}, pos, .no);
                self.cur = on;
                try self.present(v, pos);
                return v;
            },
            .array => {
                var parts: std.ArrayList(VarId) = .empty;
                // Each element is taken as the array's element type wants:
                // a bare write view would be copied (Core s1).
                const elem: ?TypeId = switch (self.ctx.types.get(try self.typeOf(e))) {
                    .array => |arr| arr.elem,
                    else => null,
                };
                for (ir.rest(e, .elems)) |el| if (try self.eval(el, .take, elem)) |v| try parts.append(self.a, v);
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .moves = parts.items, .def = t });
                return t;
            },
            // A template's value is a String made of its slots, each read
            // as a `String(...)` argument is; it holds their text, no view.
            .template => {
                var reads: std.ArrayList(VarId) = .empty;
                for (0..rig.Template.slotCount(e)) |i| if (try self.readOpt(rig.Template.value(e, i))) |v| try reads.append(self.a, v);
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .uses = reads.items, .def = t });
                return t;
            },
            .array_fill => {
                // `[n of x]` copies `x` (Core §5).
                const n = try self.eval(ir.ArrayFill.size(e), .read, null);
                const v = try self.eval(ir.ArrayFill.value(e), .read, null);
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .reads = try self.pair(n, v), .def = t });
                return t;
            },
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>", .@".." => {
                // An operand is read as its value (SPEC §7).
                const l = try self.readOpt(ir.get(e, .left));
                const r = try self.readOpt(ir.get(e, .right));
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .uses = try self.pair(l, r), .def = t });
                return t;
            },
            .neg, .not => {
                const v = try self.readOpt(ir.get(e, .operand));
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .uses = try self.list(v), .def = t });
                return t;
            },
            .@"and", .@"or" => {
                // The right side runs only on some paths.
                const l = try self.eval(ir.get(e, .left), .read, null);
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .uses = try self.list(l), .def = t });
                const r_blk = try self.newBlock();
                const x = try self.newBlock();
                try self.branch(r_blk, x);
                self.cur = r_blk;
                // In a condition's `and` chain, the operands after a
                // `$plain(T)` run only where it held (SPEC "Generic
                // bodies").
                const mark = if (k == .@"and" and self.inChain(e)) try self.kinds.narrow(try self.plainTests(ir.get(e, .left))) else self.kinds.narrowed.items.len;
                defer self.kinds.widen(mark);
                const r = try self.eval(ir.get(e, .right), .read, null);
                try self.emit(.{ .pos = pos, .what = .make, .uses = try self.list(r), .def = t });
                try self.goto(x);
                self.cur = x;
                return t;
            },
            .enum_lit, .symbol => return null,
            .@"return", .@"break", .@"continue", .panic => {
                try self.valueInto(e, how, undefined);
                return null;
            },
            .pass, .rarely => return null,
            // A stack closure is called where it is written, bound to a
            // local, or viewed by a call; it never leaves its function
            // (Core §7: it may be viewed, not stored).
            .lambda => switch (how) {
                .ret => return self.found(.B4, pos, "a stack closure does not leave the function that writes it; make it owned (`*|...|`)", .{}),
                .take => return abstain("a stack closure stored"),
                .read, .view => return try self.closure(e, false),
            },
            .share => {
                // `*` of a weak handle upgrades it (Core s8): `*w` reads
                // a place, and the new count carries the handle's loans,
                // as `~h`'s does (s9); `*<w` and `*` of a handle made there
                // take it, as `*<x` takes `x`.
                const operand = ir.get(e, .operand);
                if (operand.isKind(.lambda) or operand.isKind(.move)) return self.handOver(e, pos);
                const ty = self.ctx.typeOf(operand) orelse return abstain("an untyped operand of `*`");
                if (self.ctx.types.get(sema.unwrapViews(self.ctx, ty)) != .weak) return self.handOver(e, pos);
                const p = try self.place(if (operand.isKind(.read)) ir.get(operand, .operand) else operand) orelse {
                    if (operand.isKind(.call) or operand.isKind(.weak)) return self.handOver(e, pos);
                    return abstain("an upgrade of a weak handle that is no place");
                };
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .reads = try self.one(p.root), .def = t, .access = readAccess(p) });
                return t;
            },
            .box => return self.handOver(e, pos),
            .weak => {
                // `~h` reads the handle and holds its box weakly, with the
                // contents' loans, as every handle does (Core s8, s9).
                const p = try self.place(ir.get(e, .operand)) orelse return abstain("a weak handle of a made value");
                const t = try self.temp(try self.typeOf(e), pos);
                try self.emit(.{ .pos = pos, .what = .make, .reads = try self.one(p.root), .def = t, .access = readAccess(p) });
                return t;
            },
            // `$plain(T)`: a `Bool` each instance knows when it compiles,
            // which views nothing.
            .builtin => return if (self.plainTestOf(e) != null or self.isPlainBuiltin(e)) null else try self.zigBuiltin(e),
            .inst => return abstain("compile-time arguments"),
            .kwarg => return abstain("a keyword argument out of place"),
            .@"while", .@"for" => {
                // A loop that `break` leaves with a value (SPEC §6). A
                // write view it leaves with stays one, with its loan,
                // while what takes the loop's value lives (Core s1, s7).
                const t = try self.temp(try self.typeOf(e), pos);
                if (k == .@"while") try self.whileStmt(e, t) else try self.forStmt(e, t);
                return t;
            },
            // `$found: loop` as a value: the loop, with its label, which
            // a `break $found v` from an inner loop names.
            .labeled => {
                const inner = ir.Labeled.stmt(e);
                if (!inner.isKind(.@"while") and !inner.isKind(.@"for")) return abstain("a labeled value that is no loop");
                const t = try self.temp(try self.typeOf(inner), pos);
                self.label = leafText(ir.Labeled.label(e), self.src);
                if (inner.isKind(.@"while")) try self.whileStmt(inner, t) else try self.forStmt(inner, t);
                return t;
            },
            else => return abstain(switch (k) {
                inline else => |tag| "an unusual expression: " ++ @tagName(tag),
            }),
        }
    }

    /// A value read where it stands: a `?T` or `!T` made there is read
    /// through, ending the loan taken to reach it.
    fn readOpt(self: *Lowerer, e: Sexp) Error!?VarId {
        if (e == .nil) return null;
        const v = try self.eval(e, .read, null) orelse return null;
        return try self.readThrough(v, self.posOf(e));
    }

    fn valueOpt(self: *Lowerer, e: Sexp, how: How) Error!?VarId {
        if (e == .nil) return null;
        return try self.eval(e, how, null);
    }

    fn pair(self: *Lowerer, x: ?VarId, y: ?VarId) Error![]const VarId {
        var out: std.ArrayList(VarId) = .empty;
        if (x) |v| try out.append(self.a, v);
        if (y) |v| try out.append(self.a, v);
        return out.items;
    }

    fn isBranching(e: Sexp) bool {
        const k = e.kind() orelse return false;
        return switch (k) {
            .@"if", .@"??", .@"catch", .propagate, .propagate_none, .match, .block, .raw_block => true,
            else => false,
        };
    }

    /// A member that names no place: a module's constant, an enum
    /// variant, an error.
    fn constant(self: *Lowerer, e: Sexp) Error!bool {
        const obj = ir.Member.object(e);
        if (self.ctx.isErrorMember(e)) return true;
        if (obj != .src) return false;
        // `Int.min`: a member of a built-in type.
        const sym_id = self.ctx.symbolOf(obj) orelse return self.ctx.typeOf(obj) == null;
        const sym = self.ctx.symbols.items[sym_id];
        return switch (sym.kind) {
            .module, .nominal_type, .type_alias, .generic_type => true,
            else => false,
        };
    }

    /// Run the indexes of `e`, a part of a constant: they are any code.
    fn constIndexes(self: *Lowerer, e: Sexp) Error!void {
        if (!e.isKind(.member) and !e.isKind(.index)) return;
        try self.constIndexes(ir.get(e, .object));
        if (!e.isKind(.index)) return;
        const idx = ir.Index.index(e);
        if (idx.isKind(.@"..")) {
            _ = try self.valueOpt(ir.get(idx, .left), .read);
            _ = try self.valueOpt(ir.get(idx, .right), .read);
        } else _ = try self.eval(idx, .read, null);
    }

    fn constRooted(self: *Lowerer, e: Sexp) bool {
        switch (e) {
            .src => {
                // A text literal is a constant of its own.
                const sym_id = self.ctx.symbolOf(e) orelse return switch (leafText(e, self.src)[0]) {
                    '"', '\'' => true,
                    else => false,
                };
                const sym = self.ctx.symbols.items[sym_id];
                if (self.vars.contains(sym_id)) return false;
                return sym.kind == .local and sym.scope == sema.module_scope or ctParam(sym);
            },
            .list => {
                const k = e.kind() orelse return false;
                if (k == .member) return self.constant(e) catch false or self.constRooted(ir.Member.object(e));
                if (k == .index) return self.constRooted(ir.Index.object(e));
                return false;
            },
            else => return false,
        }
    }

    fn leafValue(self: *Lowerer, e: Sexp, how: How, want: ?TypeId) Error!?VarId {
        if (e != .src) return null;
        const sym_id = self.ctx.symbolOf(e) orelse return null; // a literal
        const sym = self.ctx.symbols.items[sym_id];
        switch (sym.kind) {
            // A function lives for the whole program and carries no loan.
            .function => return null,
            .local, .param, .capture => {},
            else => return abstain("an unusual name"),
        }
        // A module's constant lives for the whole program (Core s7).
        const v = self.vars.get(sym_id) orelse {
            if (sym.scope == sema.module_scope) return null;
            // A compile-time parameter (`set: ?String` in brackets) is what
            // each instance writes there, a constant.
            if (ctParam(sym)) return null;
            return abstain("a name the lowering did not bind");
        };
        const p = self.rootPlace(v);
        return try self.placeValue(p, how, want, e);
    }

    /// A place expression: a local, or a field or element of a place or
    /// of a made value. Null when `e` is not one.
    fn place(self: *Lowerer, e: Sexp) Error!?Place {
        switch (e) {
            .src => {
                const sym_id = self.ctx.symbolOf(e) orelse return null;
                const v = self.vars.get(sym_id) orelse return null;
                return self.rootPlace(v);
            },
            .list => if (self.made_root) |mr| {
                const span = self.parser.span(e);
                if (span.start == mr.start and span.end == mr.end) return self.rootPlace(mr.v);
            },
            else => return null,
        }
        const k = e.kind() orelse return null;
        if (k != .member and k != .index) return null;
        if (k == .member and try self.constant(e)) return null;
        if (k == .index and self.ctx.instanceOf(e) != null) return abstain("compile-time arguments");
        const obj = ir.get(e, .object);
        // Part of a module's constant lives for the whole program.
        if (self.constRooted(obj)) return null;
        const base = try self.place(obj) orelse blk: {
            if (obj.isKind(.move)) return abstain("a sigil on an accessed object");
            // A sigil (`(!h).f`, `(?mk()).f`) makes a view: its part is
            // reached through it (Core §4), as through a `!T` or `?T`.
            if (obj.isKind(.read) or obj.isKind(.write)) {
                const t = try self.eval(obj, .read, null) orelse return abstain("a view of a constant");
                const tv = self.f.vars.items[t];
                break :blk Place{ .root = t, .path = &.{}, .ty = tv.ty, .via = if (obj.isKind(.write)) .write else .read };
            }
            // The object of a field or element read is only read (Core §3).
            const t = try self.eval(obj, .read, null) orelse return abstain("an access to a constant");
            // A branching value read where it stands is each leaf read
            // where it is (Core §3): its part is what that view sees, and
            // carries the loans on the leaves, a made leaf's on the
            // statement's temporary (`storeLeaf`).
            const tv = self.f.vars.items[t];
            const via: Place.Via = if (tv.kind == .read_view) .read else .own;
            break :blk Place{ .root = t, .path = &.{}, .ty = tv.ty, .via = via };
        };
        var step: Step = undefined;
        var slice = false;
        if (k == .index) {
            // The indexes run before the place is used.
            try self.finding.append(self.a, base.root);
            const idx = ir.Index.index(e);
            if (idx.isKind(.@"..")) {
                slice = true;
                _ = try self.valueOpt(ir.get(idx, .left), .read);
                _ = try self.valueOpt(ir.get(idx, .right), .read);
            } else _ = try self.eval(idx, .read, null);
            _ = self.finding.pop();
            step = .elem;
        } else step = .{ .field = leafText(ir.Member.name(e), self.src) };
        const path = try self.a.alloc(Step, base.path.len + 1);
        @memcpy(path[0..base.path.len], base.path);
        path[base.path.len] = step;
        // A step out of a view leaves the root's own storage.
        var via = base.via;
        var carry = base.carry;
        var under_write = base.under_write;
        var handle = base.handle;
        var handle_at = base.handle_at;
        var cut = base.cut;
        var holder = base.holder;
        var holder_ty = base.holder_ty;
        if (holder == .object and k == .member) {
            holder = self.holderOf(base.ty);
            holder_ty = base.ty;
        }
        if (cut == null) switch (self.ctx.types.get(sema.unwrapViews(self.ctx, base.ty))) {
            .shared, .weak, .optional => cut = base.path.len,
            else => {},
        };
        // A view of a handle holds the handle: the slot a marked call views.
        if (handle_at == null and self.ctx.types.get(sema.unwrapViews(self.ctx, base.ty)) == .shared) handle_at = .{ .len = base.path.len, .ty = base.ty, .via = base.via };
        switch (self.ctx.types.get(base.ty)) {
            // What a handle holds is read through it, and stays while the
            // handle does: a loan on the handle (Core s8, §4's `*T` row).
            .shared => handle = true,
            .weak => return abstain("an access through a weak handle"),
            // A view reached through a slice carries that view's loans,
            // through a write view too (Core s7). A `?String` reached through
            // a view is that view's, loans and all: the bytes of a String
            // are that String's, and a `?String` a call returned views what its
            // arguments view.
            .string_view => {
                if (via == .own) via = .read;
            },
            // A slice of a name holding a slice views the same elements:
            // it is that slice, carrying all its loans, the made value's a
            // header holds too (`?r[..]` of a rest).
            .slice => if (slice and base.path.len == 0) {
                if (via == .write) under_write = true;
                via = .read;
            } else if (via != .read or !carry) {
                if (via == .write) under_write = true;
                via = .read;
                carry = true;
            },
            // A view reached through a read view a value holds carries
            // that view's loans, not a loan on its holder (Core s7), even
            // where the holder is reached through a write view: reading
            // the stored view still reads the write view's place, the
            // path up to the stored view (`cut`).
            .read_view => if (via != .read) {
                if (via == .write) {
                    under_write = true;
                    if (cut == null) cut = base.path.len;
                }
                via = .read;
            },
            .write_view => if (via == .own) {
                via = .write;
            },
            else => {},
        }
        const held_at = if (base.via == .own and via == .read) base.path.len else base.held_at;
        // A slice of a field declared as a read view, reached through one
        // (`v0.hv[1..]`), views what the field's view views (Core sentence
        // 4): it is a copy of that view too, not a view of the holder.
        const field_of_view = (k == .member and self.ctx.types.get(base.ty) == .read_view) or
            (slice and (base.field_of_view or try copiedThroughView(self, base, obj)) and self.declaresReadView(base.ty));
        return .{ .root = base.root, .path = path, .ty = try self.typeOf(e), .via = via, .slice = slice, .slice_of = if (slice) base.ty else 0, .carry = carry, .under_write = under_write, .held_at = held_at, .handle = handle, .handle_at = handle_at, .cut = cut, .holder = holder, .holder_ty = holder_ty, .field_of_view = field_of_view };
    }

    /// Whether a field moves out of a value of type `ty` alone (Core §5):
    /// a box frees what it holds as one, a type with a `drop` body
    /// expects every field, and only an object's fields are names.
    fn holderOf(self: *Lowerer, ty: TypeId) Place.Holder {
        if (sema.boxedType(self.ctx, ty) != null) return .box;
        switch (self.ctx.types.get(ty)) {
            .nominal => {},
            .parameterized_nominal => |pn| if (sema.isBuiltinGeneric(self.ctx, pn.sym)) return .other,
            else => return .other,
        }
        const decl = sema.nominalDecl(self.ctx, ty) orelse return .other;
        var ctx = decl.ctx;
        var sym = decl.symbol();
        // An imported generic type's fields are its home module's.
        if (sema.isAlias(sym)) {
            if (sym.from.module_id == 0) return .other;
            const foreign = ctx.foreign_semas.get(sym.from.module_id) orelse return .other;
            ctx = foreign;
            sym = foreign.symbols.items[sym.from.sym];
        }
        if (sym.kind != .nominal_type and sym.kind != .generic_type) return .other;
        for (sym.fields orelse &.{}) |f| {
            if (f.is_drop_method) return .drop_body;
            if (f.is_variant) return .other;
        }
        return .object;
    }

    /// A var as a place; an alias is the payload it sees.
    fn rootPlace(self: *Lowerer, v: VarId) Place {
        const vv = self.f.vars.items[v];
        const via: Place.Via = if (!vv.alias) .own else if (vv.kind == .write_view) .write else .read;
        return .{ .root = v, .path = &.{}, .ty = vv.ty, .via = via };
    }

    /// A bare place where a value is wanted (Core s1, §3).
    fn placeValue(self: *Lowerer, p: Place, how: How, want: ?TypeId, e: Sexp) Error!?VarId {
        const pos = self.posOf(e);
        const info = try self.kinds.of(p.ty);
        if (info.unsupported) |why| return abstain(why);
        // A bare slice of a place views it (Core §4), and so does one
        // through a write view, which may change or replace what the
        // slice views; a slice of a `?String` or of a read view copies the
        // view and its loans.
        if (p.slice and !self.slicesStatic(p.slice_of) and (p.via == .own or (p.via == .write and !self.slicesStringView(p.slice_of)))) return try self.viewPlace(p, .read, e, p.ty);
        // A value holding a write view moves as an owner does (Core §1);
        // the compiler passes one on where it is handed over bare, which
        // the oracle does not model.
        const holds_write = info.kind == .write_view and !self.isWriteRef(p.ty);
        if (holds_write and (how == .view or (how == .take and !(p.path.len == 0 and p.via == .own and self.f.vars.items[p.root].hidden)))) {
            return abstain("a bare value holding a write view handed on");
        }
        const kind: kinds.Kind = if (holds_write) .owning else info.kind;
        switch (kind) {
            // A field declared as a read view, reached through one, is a
            // copy of the view it holds (`storedCopy`).
            .plain, .read_view => return try self.copyAs(p, p.ty, pos, (storedCopy(p) and self.declaresReadView(p.ty)) or try copiedThroughView(self, p, e)),
            .write_view => {
                // A write view read as its value copies what it reaches,
                // a name, field, or element alike (Core s1, SPEC §7); a
                // write slice read as a slice views the same
                // elements, a view passed on. A write view itself never copies.
                const wants_view = if (want) |w| self.wantsWriteView(w) else false;
                const t_ty = try self.innerOf(p.ty);
                const ti = try self.kinds.of(t_ty);
                const through: Place = .{ .root = p.root, .path = p.path, .ty = t_ty, .via = .write, .cut = p.cut };
                const elems = self.ctx.types.get(t_ty) == .slice;
                switch (how) {
                    .read => {
                        if (ti.kind.copies() and !elems) return try self.copy(through, t_ty, pos);
                        return try self.viewPlace(through, .read, e, t_ty);
                    },
                    // Passed bare where a read view goes, it gives one of
                    // what it sees (Core §4: a write view may be read).
                    .view => return try self.viewPlace(through, .read, e, t_ty),
                    .take, .ret => {
                        // A `!{A}` handed on bare is never copied, its
                        // value having no size of its own: it gives its
                        // read view (Core §4: a write view may be read), as
                        // a write slice gives a view of its elements.
                        if (how == .take and !wants_view and self.ctx.types.get(t_ty) == .api_object) return try self.viewPlace(through, .read, e, p.ty);
                        if (!wants_view and ti.kind.copies()) {
                            if (elems) return try self.viewPlace(through, .read, e, t_ty);
                            return try self.copy(through, t_ty, pos);
                        }
                        if (how == .ret and p.path.len == 0 and p.via == .own) return try self.moveWhole(p.root, pos);
                        return self.found(.C2, pos, "a bare write view would be copied; write `<` to move it", .{});
                    },
                }
            },
            .owning => {
                // Whether a function value copies depends on what it holds
                // (a function, or a closure that never moves).
                if (self.ctx.types.get(p.ty) == .function) return abstain("a bare function value");
                if (how == .take or how == .ret) if (self.fnTypeOf(p.ty) != null) return abstain("a function value handed on");
                switch (how) {
                    .read, .view => return try self.viewPlace(p, .read, e, p.ty),
                    .ret => if (p.path.len == 0 and p.via == .own and !self.f.vars.items[p.root].hidden) return try self.moveWhole(p.root, pos),
                    .take => {},
                }
                // A generic body may copy a `T`, which each instance must
                // allow (SPEC "Generic bodies"); not a payload of a place
                // the function owns, as its result, which would move out
                // of that place.
                const payload = how == .ret and self.owned_payloads.contains(p.root);
                // A name that sees a value through a read view, kept where
                // a read view of it goes (`k = x` of a `?T` `k`, over
                // `for x in ?xs`), forwards that view bare (Core §2,
                // sentence 4): no copy is made. One a bare `for` binds over
                // an owned value is for use, and keeping it is a copy.
                // So does one a `return` leaves by where a `?T` goes
                // (`bareView`).
                // The view may be inside an optional or a fallible result,
                // `(?T)?` or `(?T)!`, as `resultTypeAs` reads it.
                if ((how == .take or how == .ret) and p.via == .read and !self.for_use.contains(p.root)) if (want) |w0| {
                    var w = w0;
                    while (true) switch (self.ctx.types.get(w)) {
                        .optional => |i| w = i,
                        .fallible => |i| w = i.ok,
                        else => break,
                    };
                    switch (self.ctx.types.get(w)) {
                        .read_view => |inner| if (inner == p.ty) return try self.viewPlace(p, .read, e, w),
                        else => {},
                    }
                };
                if (info.generic_copy and !payload) {
                    if (how == .ret and p.via != .own and self.resultViews(p.ty)) self.copies_t = true else try self.copiesT(p.ty, pos, self.textOf(e));
                    return try self.copy(p, p.ty, pos);
                }
                return self.found(.C2, pos, "a bare `{s}` owns a resource and would be copied; write `<` or `+`", .{self.textOf(e)});
            },
        }
    }

    fn textOf(self: *Lowerer, e: Sexp) []const u8 {
        const span = self.parser.span(e);
        return lib.diag.textOf(self.src, span);
    }

    fn copy(self: *Lowerer, p: Place, ty: TypeId, pos: u32) Error!VarId {
        return self.copyAs(p, ty, pos, false);
    }

    /// `copy`, told whether it copies what a field reached through a
    /// read view holds (`storedCopy`).
    fn copyAs(self: *Lowerer, p: Place, ty: TypeId, pos: u32, stored: bool) Error!VarId {
        const t = try self.temp(ty, pos);
        try self.emit(.{ .pos = pos, .what = .copy, .reads = try self.one(p.root), .def = t, .access = readAccess(p), .carry = p.carry, .unpoint = stored });
        return t;
    }

    /// Whether a copy of place `p` copies what a field reached through a
    /// read view holds (`Place.field_of_view`): it carries the loans the
    /// place's holder holds, each pointer loan on a holder standing for
    /// what that holder holds (`core.Op.unpoint`), not the view of the
    /// holder (Core s7). A slice of such a field is a copy of it too
    /// (`r.hv[1..]`). Through a stored slice (`carry`) or a write view,
    /// the copy carries what it did.
    fn storedCopy(p: Place) bool {
        return p.field_of_view and p.via == .read and !p.carry and !p.under_write and !p.handle;
    }

    /// `e` without a `?` written on a value that is a read view already
    /// (`declaresReadView`), made in the header (Core sentence 4: it
    /// changes nothing there).
    fn readOfView(self: *Lowerer, e: Sexp) Error!Sexp {
        if (!e.isKind(.read)) return e;
        const operand = ir.Read.operand(e);
        if (!self.madeSubject(operand)) return e;
        return if (self.declaresReadView(try self.typeOf(operand))) operand else e;
    }

    /// Whether `ty` is a read view a field may declare: a `?T`, a `[]T`,
    /// a `?String`, or an optional of one.
    fn declaresReadView(self: *Lowerer, ty: TypeId) bool {
        const t = switch (self.ctx.types.get(ty)) {
            .optional => |inner| inner,
            else => ty,
        };
        return switch (self.ctx.types.get(t)) {
            .read_view, .string_view, .slice => true,
            else => false,
        };
    }

    /// What reading a place accesses: nothing behind a read view; the
    /// write view's place, when the path passed through one.
    fn readAccess(p: Place) ?core.Access {
        if (p.under_write) return .{ .root = p.root, .path = if (p.cut) |n| p.path[0..n] else &.{}, .deref = true, .kind = .read };
        // What a stored view sees is no place of the root, but the view is:
        // it is read there, whole.
        if (p.via == .read) return if (p.held_at) |n| .{ .root = p.root, .path = p.path[0..@min(n, p.cut orelse n)], .kind = .read } else null;
        return .{ .root = p.root, .path = p.loanPath(), .deref = p.via == .write, .kind = .read };
    }

    fn moveWhole(self: *Lowerer, root: VarId, pos: u32) Error!VarId {
        try self.keptByDefer(root, pos);
        try self.keptByClosure(root, pos);
        // A loop element of a generic type taken from a collection the
        // loop reads is a copy, which each instance must allow (SPEC
        // "Generic bodies").
        if (self.loop_elems.contains(root) and (try self.kinds.of(self.f.vars.items[root].ty)).generic_copy) {
            try self.copiesT(self.f.vars.items[root].ty, pos, self.f.vars.items[root].name);
            return try self.copy(self.rootPlace(root), self.f.vars.items[root].ty, pos);
        }
        if (self.f.vars.items[root].alias) return self.found(.C7, pos, "a payload seen through a view does not move out; take the subject with `<`", .{});
        if (self.isFinding(root)) return abstain("an index that moves its place's root");
        const t = try self.temp(self.f.vars.items[root].ty, pos);
        try self.emit(.{ .pos = pos, .what = .move, .moves = try self.one(root), .def = t, .access = .{ .root = root, .kind = .whole } });
        return t;
    }

    /// Deferred code may read and write what is live where it runs
    /// (Core §7), so it moves or drops only what it declares itself: it
    /// runs at every exit of its scope (SPEC "defer and errdefer").
    fn keptByDefer(self: *Lowerer, v: VarId, pos: u32) Error!void {
        if (self.in_defer and v < self.defer_vars) return self.found(.B2, pos, "deferred code does not move or drop `{s}`, which it did not declare", .{self.f.vars.items[v].name});
    }

    /// A closure's environment holds what it captured for the closure's
    /// life: the body uses it, and never moves or drops it (Core §7).
    fn keptByClosure(self: *Lowerer, v: VarId, pos: u32) Error!void {
        const vv = self.f.vars.items[v];
        if (vv.capture) return self.found(.B3, pos, "a closure does not move or drop `{s}`, which it captured", .{vv.name});
    }

    /// Whether `v` is a closure or a view of one whose result holds no
    /// view: a call it is handed to, or a call of it, can keep none of
    /// what it captured (no value holds a stack closure or a `?fun`, and
    /// an owned closure carries no loan).
    fn callsOnly(self: *Lowerer, v: VarId, call_ty: TypeId) Error!bool {
        const ft = self.fnTypeOf(self.f.vars.items[v].ty) orelse return false;
        if (self.holdsCallable(call_ty)) return false;
        if (self.ctx.types.get(ft.returns) == .void) return true;
        return !(try self.kinds.of(ft.returns)).holds_views;
    }

    /// Whether a value of `ty` may be a closure or a view of one.
    fn holdsCallable(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .function, .callable => true,
            .optional, .read_view, .write_view, .shared, .weak => |inner| self.holdsCallable(inner),
            .fallible => |inner| self.holdsCallable(inner.ok),
            else => false,
        };
    }

    /// The function type a callee value of type `ty` calls.
    fn fnTypeOf(self: *Lowerer, ty: TypeId) ?sema.FunctionType {
        return fnTypeIn(self.ctx, ty);
    }

    /// A closure literal (Core §7): each capture in order, as its sigil
    /// says (`?x` and `!x` view, `<x` moves, `+x` copies or adds a count,
    /// `~x` holds weakly), into the closure's environment, which carries
    /// their loans; an owned closure's (`owned`) may carry none (Core
    /// s9, C8). Its body is checked as a function of its own, and what
    /// it finds is the enclosing function's.
    fn closure(self: *Lowerer, e: Sexp, owned: bool) Error!VarId {
        const pos = self.posOf(e);
        var parts: std.ArrayList(VarId) = .empty;
        // Whether a capture's drop runs a `drop` body (a task's wait among
        // them), which reads what it views: the environment's drop does.
        var drops = false;
        for (sema.captureList(ir.Lambda.captures(e))) |cap| {
            const leaf = sema.captureNameNode(cap) orelse return abstain("an unusual capture");
            const sym_id = self.ctx.symbolOf(leaf) orelse return abstain("a capture without a symbol");
            const sym = self.ctx.symbols.items[sym_id];
            // A field path is what its sigil makes of it in an
            // expression (Core §7): `|?p.a|` views `p.a` alone.
            const value = sema.captureValue(cap);
            if (value != .nil) {
                const v = try self.eval(value, .take, null) orelse return abstain("a capture of a constant");
                if (self.f.vars.items[v].drop_reads) drops = true;
                try parts.append(self.a, v);
                continue;
            }
            const outer = self.vars.get(sym.origin) orelse return abstain("a capture of a name the lowering did not bind");
            const p = self.rootPlace(outer);
            const v = switch (sema.captureModeOf(cap).?) {
                .cap_read => try self.viewPlace(p, .read, leaf, sym.ty),
                .cap_write => try self.viewPlace(p, .write, leaf, sym.ty),
                .cap_move => blk: {
                    const t = try self.moveWhole(outer, leaf.src.pos);
                    // Called once, it waits for the task it takes. Another
                    // drops it, which a task that gives a write view is
                    // not given away for (Core §5).
                    const tv = &self.f.vars.items[t];
                    if (tv.task and (self.ctx.isOnceCapture(sym_id) or !tv.gives_write)) tv.waits = true;
                    break :blk t;
                },
                .cap_clone, .cap_weak => blk: {
                    // `|+x|` makes what `+x` makes (Core §7): through a
                    // view, a value that carries no loan on what the view
                    // sees, but what that holds.
                    const through = self.isRef(self.f.vars.items[outer].ty) and !self.isRef(sym.ty);
                    const t = try self.temp(sym.ty, leaf.src.pos);
                    try self.emit(.{ .pos = leaf.src.pos, .what = .make, .reads = try self.one(outer), .def = t, .access = readAccess(p), .unpoint = through });
                    break :blk t;
                },
            };
            if (self.f.vars.items[v].drop_reads) drops = true;
            try parts.append(self.a, v);
        }
        // No owned closure holds a task, which may always carry a loan
        // (docs/design/concurrency.md, rule 3).
        if (owned) for (parts.items) |pv| if (self.f.vars.items[pv].holds_task) {
            return self.found(.C8, pos, "an owned closure holds no task, which may carry a loan", .{});
        };
        var inner: Lowerer = .{
            .a = self.a,
            .ctx = self.ctx,
            .parser = self.parser,
            .src = self.src,
            .kinds = kinds.Kinds.init(self.a, self.ctx, self.planned),
            .planned = self.planned,
        };
        inner.kinds.generic = self.kinds.generic;
        inner.kinds.strict = self.kinds.strict;
        inner.kinds.strict_default = self.kinds.strict_default;
        inner.strict = self.strict;
        inner.uncopied = self.uncopied;
        inner.kinds.asked = self.kinds.asked;
        inner.tags_out = self.tags_out;
        // A closure made where `$plain` narrowed runs only there.
        try inner.kinds.narrowed.appendSlice(self.a, self.kinds.narrowed.items);
        inner.module = self.module;
        inner.write_items = self.write_items;
        inner.runClosure(e) catch |err| switch (err) {
            error.Found => {},
            else => |x| return x,
        };
        if (inner.copies_t) self.copies_t = true;
        if (self.f.uncopied == null) self.f.uncopied = inner.f.uncopied;
        if (inner.f.unsure) |why| self.unsure(why);
        try self.t_calls.appendSlice(self.a, inner.t_calls.items);
        if (inner.f.early == null) try inner.finish();
        const finding = inner.f.early orelse try flow.check(self.a, &inner.f);
        if (finding) |f| {
            if (self.f.early == null) self.f.early = f;
            return error.Found;
        }
        // An owned closure's environment is dropped by its last count,
        // wherever that goes.
        if (drops and owned) return abstain("an owned closure holding a value with a `drop` body");
        var lets_out: std.ArrayList(VarId) = .empty;
        for (parts.items, 0..) |pv, i| {
            if (std.mem.findScalar(VarId, inner.f.lets_out.items, inner.f.params.items[i]) != null) try lets_out.append(self.a, pv);
        }
        const t = try self.temp(try self.typeOf(e), pos);
        // A stack closure's environment is dropped where the closure is
        // (Core §7: its life ends at its last use, and its drop then runs
        // its captures' drops), so it keeps their loans until then.
        self.f.vars.items[t].drop_reads = drops;
        try self.emit(.{ .pos = pos, .what = .make, .moves = parts.items, .def = t, .no_loans = owned, .lets_out = lets_out.items });
        // Its calls may store what it captured through what it captured
        // to write, as a call's write arguments may (SPEC §11 "Captures";
        // what one call received it never stores there, as checked in
        // its body): those places hold the captures' loans from here on.
        try self.emit(.{ .pos = pos, .what = .call, .slices = true, .reads = try self.one(t), .through = try self.one(t), .caller_only = try closureCallerOnly(self, parts.items) });
        return t;
    }

    /// The place a view of a value that changes by a marked call
    /// (`putsReadLoan`), reached through a handle, is a loan on: the
    /// handle's own slot, not what the handle reaches (Core s9: the view
    /// is of the handle, the call changes what handles share). Null where
    /// `p` crosses no handle.
    fn handleSlot(p: Place) ?Place {
        const at = p.handle_at orelse return null;
        // A handle a read view holds is viewed as the view's own: the view
        // writes the view's binding, never the place it views.
        const via: Place.Via = if (at.via == .read and at.len == 0) .own else at.via;
        return .{ .root = p.root, .path = p.path[0..at.len], .ty = at.ty, .via = via, .carry = p.carry, .under_write = p.under_write };
    }

    /// Whether `e`, a handle's place as written, is seen through a read
    /// view: it is one (a `?T`, or a `[]T`, a read view of its elements),
    /// or a field or element of one, however deep.
    fn seenThroughView(self: *Lowerer, e: Sexp) Error!bool {
        var x = e;
        while (true) {
            if (self.ctx.typeOf(x)) |t| if ((try self.kinds.of(t)).kind == .read_view) return true;
            if (!x.isKind(.member) and !x.isKind(.index)) return false;
            x = ir.get(x, .object);
        }
    }

    /// C10 (Core s4: `?` promises that nothing changes): a marked call
    /// that changes what a handle reaches, its channel by an arm of
    /// `task.select`, a Cell or Signal, or an actor's value by a `!@`
    /// method, made through a handle seen through a read view.
    fn changeThroughView(self: *Lowerer, callee: Sexp, handle: Sexp) Error {
        return self.found(.C10, self.posOf(handle), "`{s}` changes what `{s}` reaches, and `{s}` is seen through a read view, which changes nothing: a change through a handle needs a handle the task holds", .{ leafText(ir.Member.name(callee), self.src), self.textOf(handle), self.textOf(handle) });
    }

    /// `putsReadLoan` for `!x` handed to a call: the parameter's declared
    /// type says what is viewed, since a call's argument is typed as the
    /// write view of `x` itself. A `!*T` views the handle, and a `!T` of a
    /// type parameter is no value that changes by a marked call; a `!T`
    /// of any other type, an API object's `!{A}` among them, views the
    /// value `x` reaches, judged by its type at the view.
    fn argPutsReadLoan(self: *Lowerer, place_ty: TypeId, arg_ty: TypeId, sig: ?Sig, param_at: ?usize) bool {
        const sg = sig orelse return self.putsReadLoan(place_ty, arg_ty);
        const i = param_at orelse return self.putsReadLoan(place_ty, arg_ty);
        return switch (sg.ctx.types.get(sema.unwrapViews(sg.ctx, sg.f.params[i]))) {
            .shared, .weak, .type_var => false,
            else => self.putsReadLoan(place_ty, null),
        };
    }

    /// Whether `ty` is a write view, or an optional or fallible one, that
    /// `!` makes with only a read loan (`putsReadLoan`).
    fn viewsMarked(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .optional => |inner| self.viewsMarked(inner),
            .fallible => |f| self.viewsMarked(f.ok),
            .write_view => |inner| self.putsReadLoan(inner, inner),
            else => false,
        };
    }

    /// Whether `!` of a place of type `place_ty` puts only a read loan on
    /// it (Core §4, the handle rows, and the paragraph after the table;
    /// SPEC "Write views of a cell"): what it views is a write
    /// view of a value that changes by a marked call (Core s9), a `Cell`,
    /// a `Signal`, a channel, an actor, or a value that holds a Cell,
    /// reached through the place's views and its handle. Such a value is
    /// never replaced whole and every view it gives out lasts while it
    /// lives, so many write views of it may live at once while the place
    /// stays put. It is judged by the type where it is viewed: an API
    /// object `{A}` or a type parameter is no such value. `viewed`, the
    /// type of the view made, says when `!h` views the handle itself,
    /// a `!*T` the callee may point elsewhere: a write loan. Null, as for
    /// a method's self, is the value the place reaches, never its handle.
    fn putsReadLoan(self: *Lowerer, place_ty: TypeId, viewed: ?TypeId) bool {
        if (viewed) |l| if (self.isHandle(l)) return false;
        var t = place_ty;
        while (true) switch (self.ctx.types.get(t)) {
            .read_view, .write_view => |inner| t = inner,
            else => break,
        };
        switch (self.ctx.types.get(t)) {
            .shared => |inner| t = inner,
            else => {},
        }
        // What a box holds is the box's value (`^{A}` holds an `{A}`).
        while (sema.boxedType(self.ctx, t)) |inner| t = inner;
        switch (self.ctx.types.get(t)) {
            .type_var, .api_object => return false,
            else => {},
        }
        return sema.changesByMark(self.ctx, t) or sema.chanValue(self.ctx, t) != null or sema.actorValue(self.ctx, t) != null;
    }

    /// Whether a method `mname` that takes its self, called on a value
    /// of `recv_ty`, would take an owner out through a view (§5): a
    /// view of it, or a box that holds a read view of it, which
    /// reaches its value through that view. A box's own method takes
    /// the box. A value that copies is copied out instead (Core s1).
    fn takesThroughView(self: *Lowerer, recv_ty: TypeId, mname: []const u8) Error!bool {
        var ty = recv_ty;
        var through = false;
        while (true) {
            switch (self.ctx.types.get(ty)) {
                .read_view, .write_view => |inner| {
                    through = true;
                    ty = inner;
                    continue;
                },
                .type_var => return false,
                else => {},
            }
            const inner = sema.boxedType(self.ctx, ty) orelse break;
            if (sema.nominalDecl(self.ctx, ty)) |d| if (try self.methodOf(d, mname) != null) break;
            ty = inner;
        }
        if (!through) return false;
        const k = try self.kinds.of(ty);
        return !k.kind.copies() and !k.generic_copy;
    }

    fn isHandle(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(sema.unwrapViews(self.ctx, ty))) {
            .shared, .weak => true,
            else => false,
        };
    }

    fn isFinding(self: *Lowerer, root: VarId) bool {
        return std.mem.findScalar(VarId, self.finding.items, root) != null;
    }

    /// What `!e` makes a write view of (Core s4: any value, named or
    /// temporary): the place `e` is, or else the value `e` makes, a
    /// temporary of the statement (Core §3), which holds it until the
    /// statement ends. A literal lives for the whole program, as a
    /// constant does (Core s7), and a branching value may be a name's.
    fn writePlace(self: *Lowerer, e: Sexp) Error!Place {
        if (try self.place(e)) |p| return p;
        // `!loop`: the compiler takes `!` only on each `break` value.
        if (self.valueLoop(e)) return abstain("a write view of a loop's value");
        // A branching value every value of which is made there is one
        // temporary (Core §3), taken branch by branch.
        if (isBranching(e)) {
            if (!self.madeEverywhere(e)) return abstain("a write view of a branching value that may be a name's");
            const t = try self.temp(try self.typeOf(e), self.posOf(e));
            try self.valueInto(e, .take, t);
            return .{ .root = t, .path = &.{}, .ty = self.f.vars.items[t].ty };
        }
        const t = try self.eval(e, .take, null) orelse return abstain("a write view of a literal");
        if (!self.f.vars.items[t].hidden) return abstain("a write view of an unusual value");
        return .{ .root = t, .path = &.{}, .ty = self.f.vars.items[t].ty };
    }

    /// Whether every value branching `e` may be is made there, or jumps:
    /// none is a name, a field or element, or a view (Core §3).
    fn madeEverywhere(self: *Lowerer, e: Sexp) bool {
        const k = e.kind() orelse return self.ctx.symbolOf(e) == null;
        return switch (k) {
            .member, .index, .read, .write => false,
            .@"if" => blk: {
                const els = ir.If.@"else"(e);
                break :blk els != .nil and self.madeEverywhere(ir.If.then(e)) and self.madeEverywhere(els);
            },
            .match => for (ir.Match.arms(e)) |arm| {
                if (!self.madeEverywhere(ir.Arm.body(arm))) break false;
            } else true,
            .@"??" => self.madeEverywhere(ir.get(e, .left)) and self.madeEverywhere(ir.get(e, .right)),
            .@"catch" => self.madeEverywhere(ir.Catch.value(e)) and self.madeEverywhere(ir.Catch.handler(e)),
            .propagate, .propagate_none => self.madeEverywhere(ir.get(e, .value)),
            .raw_block => self.madeEverywhere(ir.RawBlock.body(e)),
            .block => blk: {
                const stmts = ir.Block.stmts(e);
                break :blk stmts.len > 0 and self.isValue(stmts[stmts.len - 1]) and self.madeEverywhere(stmts[stmts.len - 1]);
            },
            else => true,
        };
    }

    /// Whether `e`, a method's self, makes its value: a call, a copy, or a
    /// count, or what gives the value of one (a join whose every leaf
    /// makes it, `e!`, `e ?? d`).
    fn madeSelf(self: *Lowerer, e: Sexp) bool {
        return switch (e.kind() orelse return false) {
            .call, .clone, .share => true,
            .@"if", .match, .@"??", .@"catch", .propagate, .propagate_none => self.madeEverywhere(e),
            else => false,
        };
    }

    /// A read view of the value made in hidden var `v`, for the method
    /// called on it (Core §3). One that only holds a view, a struct with a
    /// `?T` field, is a value of the statement as any other, which a view
    /// the method returns may point at; one that is a view goes on as it
    /// is (`viewPlace`).
    fn viewMade(self: *Lowerer, v: VarId, e: Sexp) Error!VarId {
        const ty = self.f.vars.items[v].ty;
        const at: Place = .{ .root = v, .path = &.{}, .ty = ty };
        if (self.ctx.types.get(ty) != .nominal and self.ctx.types.get(ty) != .parameterized_nominal) return self.viewPlace(at, .read, e, ty);
        if ((try self.kinds.of(ty)).kind != .read_view) return self.viewPlace(at, .read, e, ty);
        // The view's own type decides what loans it keeps (`core.Func.keeps`).
        const view = self.ctx.types.find(.{ .read_view = ty }) orelse return abstain("a method's made self whose view type the program never names");
        const pos = self.posOf(e);
        const loan = try self.viewLoan(at, .read, false, pos);
        self.f.loans.items[loan].pointer = true;
        const t = try self.viewTemp(view, .read_view, pos);
        try self.emit(.{ .pos = pos, .what = .view, .reads = try self.one(v), .def = t, .loan = loan, .access = .{ .root = v, .kind = .read } });
        return t;
    }

    /// `?p` or `!p` (Core s4, §4): a new loan on the place, carrying what
    /// the root views; through a read view, a copy of that view.
    fn viewPlace(self: *Lowerer, at: Place, mode: core.Mode, e: Sexp, ty: TypeId) Error!VarId {
        return self.viewPlaceAs(at, mode, e, ty, mode == .write and self.putsReadLoan(at.ty, ty), false);
    }

    /// The view of place `p` a `for` walks it by, typed as the place. An
    /// array whose elements hold views copies as a view does, but the loop
    /// sees its elements where they stand, as it sees those of a List or
    /// of an array of plain data (SPEC "Names a header binds"): the view
    /// has a loan on the place, or carries the one it is reached by.
    fn viewWalked(self: *Lowerer, p: Place, mode: core.Mode, e: Sexp, ty: TypeId) Error!VarId {
        const walks = !p.slice and self.ctx.types.get(p.ty) == .array and (try self.kinds.of(p.ty)).kind == .read_view;
        const t = try self.viewPlaceAs(p, mode, e, ty, mode == .write and self.putsReadLoan(p.ty, ty), walks);
        if (walks) self.f.vars.items[t].walks = true;
        return t;
    }

    /// `viewPlace`, told whether a write view puts only a read loan
    /// (`putsReadLoan`): a write view of a value that changes by a marked
    /// call puts a read loan on its place, through a handle on the
    /// handle's slot (Core §4). `walks`: a place that copies as a view does
    /// is seen where it stands (`viewWalked`).
    fn viewPlaceAs(self: *Lowerer, at: Place, mode: core.Mode, e: Sexp, ty: TypeId, shared: bool, walks: bool) Error!VarId {
        const p = if (shared) handleSlot(at) orelse at else at;
        const pos = self.posOf(e);
        const kind: kinds.Kind = if (mode == .read) .read_view else .write_view;
        if (mode != .read and self.isFinding(p.root)) return abstain("an index that makes a write view of its place's root");
        if (mode != .read and p.handle) return abstain("a write view through a handle");
        const pk = (try self.kinds.of(p.ty)).kind;
        // A view of a view the place holds hands over a copy of it; a view
        // of the place itself (`?p.s` as a `?String`, a slice) makes a loan.
        // A read view of text or of a slice is that view (Core s4: a `?String`
        // or a `[]T` is handed on by its value), so `?v` of a name that holds
        // one points at no name.
        const by_value = mode == .read and switch (self.ctx.types.get(p.ty)) {
            .slice, .string_view => true,
            else => false,
        };
        const pointer = !by_value and switch (self.ctx.types.get(ty)) {
            .read_view, .write_view => ty != p.ty,
            else => false,
        };
        // A generic loop's element of a `?List[T]` is read where the List
        // holds it (SPEC "Names a header binds"): `?x` views the slot, and
        // carries what the loop's view of the List does, with what a `T`
        // that is a view carries. One of a value the loop holds is viewed
        // in `x`, whose loan ends with the iteration.
        // So is a copy of plain data a read loop binds over what a view
        // walks (`slot_elems`), at any type, and a part of one (`?x.v`, `?x[1..]`).
        const loop_copy = mode == .read and self.loop_elems.contains(p.root) and
            ((p.path.len == 0 and self.genericLoopCopy(p.root)) or self.slot_elems.contains(p.root));
        if (loop_copy) {
            if (self.loop_elems.get(p.root).?) |walked| {
                const t = try self.viewTemp(ty, kind, pos);
                const from = try self.a.dupe(VarId, &.{ walked, p.root });
                try self.emit(.{ .pos = pos, .what = .copy, .reads = from, .def = t, .access = .{ .root = p.root, .kind = .read } });
                return t;
            }
            const loan = try self.viewLoan(p, .read, false, pos);
            const t = try self.viewTemp(ty, kind, pos);
            try self.emit(.{ .pos = pos, .what = .view, .reads = try self.one(p.root), .def = t, .loan = loan, .access = .{ .root = p.root, .kind = .read } });
            return t;
        }
        // A field declared as a read view, reached through a write view
        // (`?@ids` in a `!@` method, `?c.ids` of a `c: !Checker`), holds
        // a view as an owned place's does: `?` copies it, carrying its
        // loans, not a loan on the holder (Core s7).
        const held_view = p.via == .write and mode == .read and p.path.len > 0 and self.ctx.types.get(p.ty) == .read_view and !p.slice and !pointer;
        if (p.via == .read or (p.via == .own and pk == .read_view and !p.slice and !pointer and !walks) or held_view) {
            if (mode != .read) return abstain("a write view through a read view");
            const t = try self.viewTemp(ty, kind, pos);
            // `?r.hv` of a field declared as a read view is the copy
            // `r.hv` is (Core sentence 4).
            const stored = self.declaresReadView(p.ty) and storedCopy(p);
            // A slice through a read view of a List or an array
            // (`?vw[0..]`) views that place's elements, not the place
            // (Core §4, s7): it gets a loan of its own on them, which the
            // step into an element keeps (`ownLoans`, as for a slice a
            // call returns). `vw`'s own loan stays a pointer. A slice
            // reaches this branch only through a read view.
            const slices = p.slice and self.isElements(p.slice_of);
            try self.emit(.{ .pos = pos, .what = .copy, .slices = slices, .reads = try self.one(p.root), .def = t, .access = readAccess(p), .carry = p.carry, .unpoint = stored });
            if (slices) try self.ownLoans(t, p.root, pos);
            return t;
        }
        const deref = p.via == .write or (!p.slice and self.isWriteRef(p.ty));
        const loan_mode: core.Mode = if (shared) .read else mode;
        const loan = try self.viewLoan(p, loan_mode, deref, pos);
        // A slice or a `?String` views the place's bytes, and copies of it
        // carry the loan, in an optional too (`v: ([]Int)? = ?xs`); a `?T`
        // or `!T` points at the place.
        const given = switch (self.ctx.types.get(ty)) {
            .optional => |inner| inner,
            else => ty,
        };
        self.f.loans.items[loan].pointer = switch (self.ctx.types.get(given)) {
            .slice, .string_view => false,
            else => !p.slice,
        };
        const t = try self.viewTemp(ty, kind, pos);
        // A slice of a List or an array through a write view
        // (`?hw[1..]`) views what `hw` views the elements of: it gets a
        // loan of its own on that, as through a read view (`ownLoans`).
        const slices = p.slice and p.via == .write and mode == .read and self.isElements(p.slice_of);
        try self.emit(.{ .pos = pos, .what = .view, .slices = slices, .reads = try self.one(p.root), .def = t, .loan = loan, .access = .{
            .root = p.root,
            .path = p.loanPath(),
            .deref = deref,
            .kind = switch (loan_mode) {
                .read => .read,
                .write => .write,
                .reserved => .reserve,
            },
        } });
        if (slices) try self.ownLoans(t, p.root, pos);
        return t;
    }

    /// A loan on place `p`, which a view carries where the type of what
    /// is viewed could hold what the view views (`viewed`; `core.Loan.ty`).
    fn viewLoan(self: *Lowerer, p: Place, mode: core.Mode, deref: bool, pos: u32) Error!core.LoanId {
        const loan = try self.newLoan(p, mode, deref, pos);
        // What the loan is on: for a slice, what is sliced; through a
        // write view, the view, which may write what it reaches.
        self.f.loans.items[loan].ty = if (p.slice) p.slice_of else p.ty;
        return loan;
    }

    fn newLoan(self: *Lowerer, p: Place, mode: core.Mode, deref: bool, pos: u32) Error!core.LoanId {
        try self.f.loans.append(self.a, .{
            .root = p.root,
            .path = p.loanPath(),
            .mode = mode,
            .deref = deref,
            .pos = pos,
            .stores_views = try self.storesViews(p),
        });
        return @intCast(self.f.loans.items.len - 1);
    }

    /// `<` always leaves its source done (Core s2, §5): `<x` moves a
    /// whole binding, `<p.f` takes an optional field, leaving `none`, and
    /// moves any other field of an object a local owns (`moveField`). A
    /// part that copies would stay as it was. A module's constant
    /// lives for the whole program; a part of a value made here is done
    /// with its statement.
    fn move(self: *Lowerer, e: Sexp, how: How) Error!?VarId {
        return self.moveOut(ir.Move.operand(e), self.posOf(e), how);
    }

    /// `move` of `operand`, also the source of a `for x in <e`.
    fn moveOut(self: *Lowerer, operand: Sexp, pos: u32, how: How) Error!?VarId {
        if (self.moduleValue(operand)) return self.found(.C3, pos, "a module's constant lives for the whole program; `<` can neither end nor empty it", .{});
        if (self.declaredFunction(operand)) return self.found(.C3, pos, "a function lives for the whole program; `<` cannot end it", .{});
        // A branching value gives up only its leaves made there; `<` would
        // leave any other leaf as it was (Core §3: `<a if c else <b`).
        if (isBranchingValue(operand) or operand.isKind(.match) or self.valueLoop(operand)) {
            if (try self.keptLeaf(operand)) |leaf| return self.found(.C3, self.posOf(leaf), "`<` of a branching value leaves this leaf as it was; move it inside the branch", .{});
        }
        if (operand == .src) {
            const v = self.varOf(operand) orelse return abstain("a move of something not a local");
            return try self.moveWhole(v, pos);
        }
        const p = try self.place(operand) orelse return try self.eval(operand, how, null);
        const info = try self.kinds.of(p.ty);
        // Of a binding whose fields cannot be assigned, a take could not
        // write its `none`, so an optional field moves like a name.
        if (self.ctx.types.get(p.ty) == .optional and !info.kind.copies() and p.via == .own and !p.handle and self.unassignable(operand)) return try self.moveField(p, pos);
        if (self.ctx.types.get(p.ty) == .optional) {
            if (p.via == .read) return self.found(.C7, pos, "nothing is taken out through a read view", .{});
            // A part of a value made in the statement: nothing would see
            // it emptied.
            if (p.via == .own and self.f.vars.items[p.root].hidden) return self.found(.C3, pos, "a part of a value made here is dropped with it; nothing would see it emptied", .{});
            if (p.handle) return abstain("a take through a handle");
            const t = try self.temp(p.ty, pos);
            try self.emit(.{ .pos = pos, .what = .take, .reads = try self.one(p.root), .def = t, .access = .{ .root = p.root, .path = p.loanPath(), .deref = p.via == .write, .kind = .write }, .untake = true });
            return t;
        }
        // In an instance written out, the declared `T` may own what it holds,
        // and `<` of one that copies here copies.
        if (info.kind.copies() and self.of_instance) return self.eval(operand, .take, null);
        if (info.kind.copies()) return self.found(.C3, pos, "a part that copies is neither ended nor emptied; `<` would leave it as it was", .{});
        return try self.moveField(p, pos);
    }

    /// Whether the fields of the binding path `e` starts from cannot be
    /// assigned (Core §5, §6): a parameter, a capture, or a fixed binding
    /// that no pattern binds.
    fn unassignable(self: *Lowerer, e: Sexp) bool {
        var r = e;
        while (r.isKind(.member)) r = ir.Member.object(r);
        if (r != .src or !e.isKind(.member)) return false;
        const sym = self.ctx.symbols.items[self.ctx.symbolOf(r) orelse return false];
        return switch (sym.kind) {
            .param, .capture => true,
            .local => sym.flags.fixed and !sym.flags.pattern_bound and !sym.flags.as_bound,
            else => false,
        };
    }

    /// `<p.f` of a part that is neither taken nor copies (Core §5): a
    /// field of an object a local or parameter owns moves like a name,
    /// leaving a hole (`core.Hole`) until it is assigned again. Owning
    /// rules out views, handles, boxes, elements, and an optional's
    /// value; a type on the way with a `drop` body expects every field;
    /// a part of a value made here is dropped with it; and deferred code
    /// and closures move no field, as they move no name.
    fn moveField(self: *Lowerer, p: Place, pos: u32) Error!?VarId {
        if (p.via != .own) return self.found(.C7, pos, "nothing moves out through a view; exchange the field with `swap`", .{});
        if (self.f.vars.items[p.root].hidden) return self.found(.C3, pos, "a part of a value made here is dropped with it; nothing would see it emptied", .{});
        for (p.path) |step| if (step == .elem) return self.found(.C3, pos, "a field of an element does not move out; its container still drops it", .{});
        if (p.handle or p.handle_at != null) return self.found(.C3, pos, "a field reached through a handle does not move out; other handles may still use it", .{});
        if (p.cut != null) return self.found(.C3, pos, "a field of an optional's value does not move out; take the optional with `<`", .{});
        switch (p.holder) {
            .object => {},
            .box => return self.found(.C3, pos, "a box frees what it holds as one; a field does not move out of it", .{}),
            .drop_body => return self.found(.C3, pos, "`{s}` has a `drop` body, which expects every field", .{try sema.formatTypeIn(self.ctx, self.a, p.holder_ty)}),
            .other => return self.found(.C3, pos, "only a field of an object moves out", .{}),
        }
        try self.keptByDefer(p.root, pos);
        try self.keptByClosure(p.root, pos);
        if (self.isFinding(p.root)) return abstain("an index that moves its place's root");
        if (self.loop_elems.contains(p.root)) return abstain("a field of a loop element");
        const hole = try self.holeOf(p.root, p.path);
        const t = try self.temp(p.ty, pos);
        try self.emit(.{ .pos = pos, .what = .take, .reads = try self.one(p.root), .def = t, .access = .{ .root = p.root, .path = p.path, .kind = .write }, .untake = true, .hole = hole });
        return t;
    }

    /// The hole of field `path` of `root`, one for each.
    fn holeOf(self: *Lowerer, root: VarId, path: []const Step) Error!u32 {
        for (self.f.holes.items, 0..) |h, i| {
            if (h.root != root or h.path.len != path.len) continue;
            const same = for (h.path, path) |x, y| {
                if (!std.mem.eql(u8, x.field, y.field)) break false;
            } else true;
            if (same) return @intCast(i);
        }
        try self.f.holes.append(self.a, .{ .root = root, .path = path });
        return @intCast(self.f.holes.items.len - 1);
    }

    /// A function named as a value: `one`, `geo.mk`, `Point.origin`.
    fn declaredFunction(self: *Lowerer, e: Sexp) bool {
        const ty = self.ctx.typeOf(e) orelse return false;
        if (self.ctx.types.get(ty) != .function) return false;
        if (e == .src) {
            const sym_id = self.ctx.symbolOf(e) orelse return false;
            return self.ctx.symbols.items[sym_id].kind == .function;
        }
        if (!e.isKind(.member)) return false;
        const obj = ir.Member.object(e);
        if (obj != .src) return false;
        const sym_id = self.ctx.symbolOf(obj) orelse return false;
        return switch (self.ctx.symbols.items[sym_id].kind) {
            .module, .nominal_type, .type_alias, .generic_type => true,
            else => false,
        };
    }

    /// A value that is one of its operands: `a if c else b`, `a ?? b`,
    /// `e catch h`, `e!`, `e?`. (A `match` or a block makes its value.)
    fn isBranchingValue(e: Sexp) bool {
        const k = e.kind() orelse return false;
        return switch (k) {
            .@"if" => ir.If.@"else"(e) != .nil,
            .@"??", .@"catch", .propagate, .propagate_none => true,
            else => false,
        };
    }

    /// The first leaf of branching value `e` that is not a value made
    /// there: a name, a field or element, or a constant.
    fn keptLeaf(self: *Lowerer, e: Sexp) Error!?Sexp {
        // A `match`'s arms and a loop's `break` values (`<match`, `<loop`).
        var more: std.ArrayList(Sexp) = .empty;
        defer more.deinit(self.a);
        if (e.isKind(.match)) {
            for (ir.Match.arms(e)) |arm| try more.append(self.a, blockTail(ir.Arm.body(arm)));
        } else if (self.valueLoop(e)) {
            try self.breakValues(e, &more);
        }
        if (more.items.len > 0) return self.keptLeafOf(more.items);
        const leaves: [2]Sexp = switch (e.kind().?) {
            .@"if" => .{ blockTail(ir.If.then(e)), blockTail(ir.If.@"else"(e)) },
            .@"??" => .{ ir.get(e, .left), ir.get(e, .right) },
            .@"catch" => .{ ir.Catch.value(e), blockTail(ir.Catch.handler(e)) },
            .propagate => .{ ir.Propagate.value(e), .nil },
            .propagate_none => .{ ir.PropagateNone.value(e), .nil },
            else => unreachable,
        };
        return self.keptLeafOf(&leaves);
    }

    /// The first of `leaves` (or of their leaves) `<` would leave as it was.
    fn keptLeafOf(self: *Lowerer, leaves: []const Sexp) Error!?Sexp {
        for (leaves) |leaf| {
            if (leaf == .nil) continue;
            if (isBranchingValue(leaf) or leaf.isKind(.match) or self.valueLoop(leaf)) {
                if (try self.keptLeaf(leaf)) |l| return l;
                continue;
            }
            if (self.leftAsItWas(leaf)) return leaf;
        }
        return null;
    }

    /// Whether `<` would leave leaf `e` as it was: a name of a binding, a
    /// function or constant, or a field or element of anything but a
    /// type (`Color.red` is a value).
    fn leftAsItWas(self: *Lowerer, e: Sexp) bool {
        if (e == .src) {
            const sym_id = self.ctx.symbolOf(e) orelse return false;
            const sym = self.ctx.symbols.items[sym_id];
            return switch (sym.kind) {
                .local, .param, .capture => true,
                .function => true,
                else => false,
            };
        }
        const k = e.kind() orelse return false;
        if (k != .member and k != .index) return false;
        if (k == .member and self.ctx.isErrorMember(e)) return false;
        if (self.declaredFunction(e) or self.moduleValue(e)) return true;
        // A type's member (`Color.red`, `Int.min`) is a value.
        if (k == .member) {
            const obj = ir.Member.object(e);
            if (obj == .src) {
                if (self.ctx.symbolOf(obj)) |id| switch (self.ctx.symbols.items[id].kind) {
                    .nominal_type, .type_alias, .generic_type => return false,
                    else => {},
                } else if (self.ctx.typeOf(obj) == null) return false;
            }
        }
        return true;
    }

    fn blockTail(b: Sexp) Sexp {
        if (!b.isKind(.block)) return b;
        const stmts = ir.Block.stmts(b);
        if (stmts.len == 0) return .nil;
        return blockTail(stmts[stmts.len - 1]);
    }

    /// A module's constant, of this module or another (`K`, `geo.K`), or
    /// a part of one (`geo.KP[0]`); not a type's member or a function.
    fn moduleValue(self: *Lowerer, e: Sexp) bool {
        switch (e) {
            .src => {
                const sym_id = self.ctx.symbolOf(e) orelse return false;
                const sym = self.ctx.symbols.items[sym_id];
                if (self.vars.contains(sym_id)) return false;
                return sym.kind == .local and sym.scope == sema.module_scope or ctParam(sym);
            },
            .list => {
                const k = e.kind() orelse return false;
                if (k == .index) return self.moduleValue(ir.Index.object(e));
                if (k != .member) return false;
                const obj = ir.Member.object(e);
                if (obj == .src) if (self.ctx.symbolOf(obj)) |id| if (self.ctx.symbols.items[id].kind == .module) {
                    const ty = self.ctx.typeOf(e) orelse return false;
                    return self.ctx.types.get(ty) != .function;
                };
                return self.moduleValue(obj);
            },
            else => return false,
        }
    }

    // ---- calls ----------------------------------------------------------

    const Shape = enum { view, take };

    fn shapeOf(ctx: *const sema.SemContext, ty: TypeId) Shape {
        return switch (ctx.types.get(ty)) {
            .read_view, .write_view, .slice, .string_view, .callable => .view,
            .optional => |o| switch (ctx.types.get(o)) {
                .read_view, .write_view, .slice, .string_view => .view,
                else => .take,
            },
            else => .take,
        };
    }

    /// `*<x`, `*S(...)`, `^<x`, `^S(...)`, or an owned closure `*|...|`.
    fn handOver(self: *Lowerer, e: Sexp, pos: u32) Error!?VarId {
        // `*<x` moves `x` into a counted handle and `*S(...)` makes
        // a new value there; `^<x` and `^S(...)` do so in a box of
        // one owner: the holder takes it, with its loans (Core s8,
        // s9). An owned closure's environment is the counted
        // handle (Core §7).
        const operand = ir.get(e, .operand);
        const v = if (operand.isKind(.lambda)) try self.closure(operand, true) else try self.eval(operand, .take, null);
        const t = try self.temp(try self.typeOf(e), pos);
        try self.emit(.{ .pos = pos, .what = .make, .moves = try self.list(v), .def = t });
        return t;
    }

    /// A call; one that gives several results defines each in its var of
    /// `parts`, and the call's own value is none.
    fn call(self: *Lowerer, e: Sexp, how: How, parts: []const VarId) Error!?VarId {
        _ = how;
        const pos = self.posOf(e);
        if (ir.Call.task(e) != .nil) try self.taskObjects(e);
        const callee = self.ctx.calleeOf(e);
        const args = ir.Call.args(e);
        var reads: std.ArrayList(VarId) = .empty;
        // The function value a call calls, read as a value (`callsOnly`).
        var called: ?VarId = null;
        var moves: std.ArrayList(VarId) = .empty;
        var gains: std.ArrayList(VarId) = .empty;
        var typed_gains = true;
        var uses: std.ArrayList(VarId) = .empty;
        var access: ?core.Access = null;
        var activation: ?core.LoanId = null;
        // The var whose elements the call hands back, for a List's `get`,
        // `pop`, and `remove`.
        var elem_from: ?VarId = null;
        // A write receiver reached through a write view.
        var recv_view: ?VarId = null;
        var recv_root: ?VarId = null;
        // The holders of the places a `swap` views, and the value a swap
        // with a value stores.
        var exchanged: std.ArrayList(VarId) = .empty;
        var stored_value: std.ArrayList(VarId) = .empty;
        // The root of the place a swap with a value takes its result out of.
        var taken: ?VarId = null;
        // The places `swap` exchanges, which the call reaches through
        // its views of them (`core.Op.paths`).
        var swapped: std.ArrayList(core.PathOf) = .empty;

        // A generic function or type at type arguments of plain data is
        // checked by its signature here; at others, whether the body
        // suits the instance is the instance's question (SPEC "Generic
        // bodies"), which the oracle does not answer.
        if (self.ctx.genericCallOf(e)) |gc| try self.genericCall(e, gc.type_args);
        try self.defaultCall(e);
        try self.plainInstance(try self.typeOf(e));

        // A Cell or Signal made, or one a method stores into (Core s9).
        var cell_store = false;

        // What each argument goes to.
        var shapes: []const Shape = &.{};
        // Per parameter: the call stores the argument (a built-in
        // generic's `T`), even where it is a view.
        var stored: []const bool = &.{};
        // Per parameter: the instance's type of one a generic receiver's
        // type parameter declares (`Map[Int, ?T]`'s `put` value, a `?T`;
        // `paramViews`).
        var param_views: []const ?TypeId = &.{};
        // The type a method or a function of a type is called on.
        var recv_type: ?TypeId = null;
        var all_read = false;
        // `print`, `warn`, and `String`, whose arguments are views (Core
        // §6): a view handed over stays in use until the call returns.
        var view_args = false;
        // `copy`'s element type: what it stores is a copy of each element
        // its argument's slice views.
        var elem_copy: ?TypeId = null;
        // `swap`, which views its places for the call.
        var exchange = false;
        var is_ctor = false;
        var reach: kinds.Reach = .{ .a = self.a };
        // The callee's signature, as declared, whose parameter types say
        // which arguments the result and the stores carry (Core s7); null
        // for a built-in, which carries every argument's.
        var sig: ?Sig = null;
        // The receiver's vars in `reads` and `moves`, and whether its
        // write view's loan is the call's own.
        var recv_vars: std.ArrayList(VarId) = .empty;
        // Whether the call is a task's wait, or a set's (`>t`, `>ts`).
        var task_wait = false;
        // For a `from` that names paths of self (`FromPath`): what the
        // receiver is, whose loans the result carries, and its place,
        // whose paths the result's loans are on (a receiver that is no
        // place: its view, `recv_viewed`).
        var recv_held: ?VarId = null;
        var recv_place: ?Place = null;
        var recv_viewed: ?VarId = null;
        var recv_deref = false;
        // A method called through an actor's handle (SPEC "Actors").
        var actor_call = false;
        // An arm of `task.select` (`selectArm`), and how its mark takes
        // its self.
        var arm_call: ?sema.SelfMode = null;

        if (callee == .src) {
            const name = leafText(callee, self.src);
            const sym_id = self.ctx.symbolOf(callee);
            const sym: ?sema.Symbol = if (sym_id) |id| self.ctx.symbols.items[id] else null;
            const builtin = sym == null or sym.?.decl_pos == sema.builtin_decl_pos;
            if (builtin and (std.mem.eql(u8, name, "print") or std.mem.eql(u8, name, "warn"))) {
                all_read = true;
                view_args = true;
            } else if (builtin and std.mem.eql(u8, name, "swap")) {
                // `swap(!a, !b)` exchanges two places; `swap(!p, v)` puts a
                // value in one and gives back what was there.
                exchange = true;
                const swap_args = ir.Call.args(e);
                if (swap_args.len == 2 and self.ctx.swapCallOf(e) == .places) all_read = true else shapes = &.{ .view, .take };
            } else if (self.ctx.stringCallOf(e) == .new) {
                // `String(...)` formats its arguments as `print` does.
                all_read = true;
                view_args = true;
            } else if (sym == null) {
                // A conversion, `Int(x)`, reads its argument.
                all_read = true;
            } else if (sym) |s| switch (s.kind) {
                // One written in Zig has no body to check: its signature
                // is its contract, clauses and all.
                .function, .@"extern" => {
                    const ft = self.ctx.types.get(s.ty);
                    if (ft != .function) return abstain("an unusual callee");
                    shapes = try self.shapesOf(self.ctx, ft.function.params);
                    // A `use`d function's clauses are in its own module.
                    const home = homeOf(self.ctx, s);
                    const at = if (home != self.ctx) home.symbols.items[s.from.sym].decl_pos else s.decl_pos;
                    sig = .{ .ctx = self.ctx, .f = ft.function, .from = declaredFrom(home, at), .keeps = declaredKeeps(home, at) orelse 0 };
                },
                .nominal_type, .generic_type, .type_alias => {
                    is_ctor = true;
                    // An actor's value is a shared home too (SPEC "Actors").
                    cell_store = self.ctx.ref(sym_id.?) == self.ctx.builtins.cell or self.ctx.ref(sym_id.?) == self.ctx.builtins.signal or self.ctx.ref(sym_id.?) == self.ctx.builtins.actor;
                },
                // A closure, a function value, or a view of one: the
                // callee value first; the result carries its loans, the
                // loans of what the closure captured (Core s7).
                .local, .param, .capture => {
                    const v = self.vars.get(sym_id.?) orelse return abstain("a call of a name the lowering did not bind");
                    if (self.f.vars.items[v].kind == .write_view) return abstain("a call through a write view of a closure");
                    const vf = self.fnTypeOf(s.ty) orelse return abstain("an unusual callee");
                    shapes = try self.shapesOf(self.ctx, vf.params);
                    sig = .{ .ctx = self.ctx, .f = vf };
                    // The value called is read first, and stays read until
                    // the call runs (Core §6): a later argument may not
                    // change it. A stack closure's binding never changes
                    // (Core §7: it is only viewed to read).
                    const cv = if (self.ctx.types.get(self.f.vars.items[v].ty) == .function)
                        v
                    else
                        (try self.placeValue(self.rootPlace(v), .read, null, callee)).?;
                    if (try self.callsOnly(v, try self.typeOf(e))) try uses.append(self.a, cv) else {
                        try reads.append(self.a, cv);
                        called = cv;
                    }
                },
                else => return abstain("an unusual callee"),
            };
        } else if (callee.isKind(.lambda)) {
            // A closure called where it is written: a temporary.
            const v = try self.closure(callee, false);
            const vf = self.fnTypeOf(try self.typeOf(callee)) orelse return abstain("an unusual callee");
            shapes = try self.shapesOf(self.ctx, vf.params);
            sig = .{ .ctx = self.ctx, .f = vf };
            if (try self.callsOnly(v, try self.typeOf(e))) try uses.append(self.a, v) else {
                try reads.append(self.a, v);
                called = v;
            }
        } else if (callee.isKind(.member)) {
            const obj = ir.Member.object(callee);
            const obj_sym: ?sema.Symbol = if (obj == .src) if (self.ctx.symbolOf(obj)) |id| self.ctx.symbols.items[id] else null else null;
            // `Simd[T, n].splat(x)` is a function of a vector type.
            // So is `U64.wrap(x)` of an integer's, named by no symbol.
            const splat = if (self.ctx.elemCallOf(callee)) |ec| ec.op == .splat or (ec.op.isTypeFn() and self.ctx.typeOf(obj) == null) else false;
            // `Bag[String].first(?b)`: a function of a generic type's
            // instance.
            const inst: ?TypeId = if (self.ctx.instanceOf(obj)) |x| switch (x) {
                .type => |t| t,
                .function => null,
            } else null;
            const static = splat or inst != null or if (obj_sym) |os| switch (os.kind) {
                .module, .nominal_type, .type_alias, .generic_type, .api => true,
                else => false,
            } else obj.isKind(.member) and self.ctx.typeOf(obj) == null;
            if (static) {
                // A variant's constructor, or a function of the type.
                recv_type = inst;
                const ft: ?sema.Type = if (self.ctx.typeOf(callee)) |t| self.ctx.types.get(t) else null;
                if (ft != null and ft.? == .function) {
                    // A built-in's method called through its type, self
                    // its first argument (`Cell[T].set(!c, v)`), stores
                    // where `!c.set(v)` does. One declared in Rig, an
                    // API's among them, stores what its body does.
                    const own = self.apiMethodOf(e) != null or if (self.ctx.callTargetOf(e)) |t| t == .function else false;
                    const ps = ft.?.function.params;
                    if (!own and ps.len > 0 and self.sharedHome(ps[0])) {
                        cell_store = true;
                        const st = try self.a.alloc(bool, ps.len);
                        for (st, 0..) |*x, i| x.* = i > 0;
                        stored = st;
                    }
                    shapes = try self.shapesOf(self.ctx, ft.?.function.params);
                    // A generic function's callee has its instance's
                    // signature; only a plain one says what it was declared.
                    if (ft.?.function.ct_params.len == 0) sig = .{ .ctx = self.ctx, .f = ft.?.function, .from = self.staticFrom(callee), .keeps = self.staticKeeps(callee) };
                    if (inst) |t| if (try self.instanceFn(e, callee, t)) |fp| {
                        if (fp.builtin) {
                            const st = try self.a.alloc(bool, ps.len);
                            for (st, 0..) |*x, i| x.* = i < fp.full.params.len and fp.ctx.types.get(fp.full.params[i]) == .type_var;
                            if (!cell_store) stored = st;
                        } else sig = .{ .ctx = fp.ctx, .f = fp.full, .from = declaredFrom(fp.home orelse fp.ctx, fp.decl_pos), .keeps = declaredKeeps(fp.home orelse fp.ctx, fp.decl_pos) orelse 0 };
                    };
                    // `Shape.area(c)`: the API's declaration says what it
                    // keeps and views, read from the call's dispatch.
                    if (self.apiMethodOf(e)) |am| {
                        const said = am.ctx.types.get(am.field.ty);
                        sig = .{ .ctx = self.ctx, .f = ft.?.function, .from = declaredFrom(am.ctx, am.field.decl_pos), .keeps = declaredKeeps(am.ctx, am.field.decl_pos) orelse 0, .declared = if (said == .function) .{ .ctx = am.ctx, .params = said.function.params } else null };
                    }
                } else is_ctor = true;
            } else {
                // A method: the receiver first, then the arguments.
                const recv_mode, const fn_params = try self.method(e, callee);
                const recv_obj = if (obj.isKind(.read) or obj.isKind(.write) or obj.isKind(.move)) ir.get(obj, .operand) else obj;
                const recv_ty = try self.typeOf(recv_obj);
                recv_type = recv_ty;
                // What a channel is sent, it holds until a task takes it:
                // a channel is a shared home (SPEC "Channels").
                cell_store = self.sharedHome(recv_ty) and if (fn_params) |fp| fp.builtin or fp.arm else true;
                // A method called through an actor's handle is a message
                // (SPEC "Actors"): its `!` puts a read loan on the actor, as
                // any value that changes by a marked call (`putsReadLoan`),
                // and as a task it keeps none of the handle.
                actor_call = sema.actorOfHandle(self.ctx, recv_ty) != null;
                if (fn_params) |fp| {
                    try self.entryViews(callee, recv_ty, fp);
                    shapes = try self.shapesOf(fp.ctx, if (fp.ctx == self.ctx) try self.instParams(recv_ty, fp.params) else fp.params);
                    param_views = try self.paramViews(recv_ty, fp);
                    // A call on a type parameter's value is a call of a
                    // function value: what its type could hold, it may
                    // keep (Core s7).
                    if (fp.type_param) {
                        sig = .{ .ctx = fp.ctx, .f = fp.full, .receiver = true };
                    } else if (self.tableSig(recv_ty, fp, leafText(ir.Member.name(callee), self.src))) |ts| {
                        sig = ts;
                    } else if (!fp.builtin) sig = .{ .ctx = fp.ctx, .f = fp.full, .receiver = true, .from = declaredFrom(fp.home orelse fp.ctx, fp.decl_pos), .keeps = declaredKeeps(fp.home orelse fp.ctx, fp.decl_pos) orelse 0, .paths = try declaredPaths(self.a, fp.home orelse fp.ctx, fp.decl_pos) };
                    // A built-in generic's `T` parameter stores what it is
                    // given (`push`, `insert`, a Cell's `set`), and a send
                    // arm's value goes into its channel as `send`'s does
                    // (SPEC "Channels"): the arm's first argument.
                    const st = try self.a.alloc(bool, fp.params.len);
                    const send_arm = fp.arm and std.mem.eql(u8, leafText(ir.Member.name(callee), self.src), "on_send");
                    for (fp.params, st, 0..) |pt, *x, i| x.* = (fp.builtin and fp.ctx.types.get(pt) == .type_var) or (send_arm and i == 0);
                    stored = st;
                } else if (self.ctx.elemCallOf(callee)) |ec| switch (ec.op) {
                    // `fill` stores a copy of its value in every element,
                    // and `copy_from` copies of the values its slice's elements
                    // hold (Core §5): a copy of a view carries its loan.
                    .fill => {
                        shapes = try self.shapesOf(self.ctx, &.{ec.elem});
                        stored = &.{true};
                    },
                    .copy_from => {
                        elem_copy = ec.elem;
                        shapes = &.{.view};
                        stored = &.{true};
                    },
                    .swap, .read, .write, .push_bytes, .bit_not, .leading_zeros, .trailing_zeros, .count_ones, .swap_bytes, .abs, .floor, .ceil, .trunc, .pow, .from_bits, .wrap, .from_int, .from_text, .nan, .inf, .fraction, .exponent, .splat, .bits, .first, .lanes, .any, .all, .array, .with, .select, .lookup, .lag, .hash, .order, .total_order, .sum, .prefetch => all_read = true,
                } else all_read = true;
                // `get`, `pop`, `shift`, `remove_at`, and `swap_remove_at` hand back an
                // element of a List: a value it held, which carries the
                // loans the List's elements carry, and no loan on the List
                // (Core s7: a view reached through another carries that
                // view's loans).
                const elem_method = self.isList(recv_ty) and for ([_][]const u8{ "get", "pop", "shift", "remove_at", "swap_remove_at" }) |m| {
                    if (std.mem.eql(u8, m, leafText(ir.Member.name(callee), self.src))) break true;
                } else false;
                const arm = if (fn_params) |fp| fp.arm else false;
                if (arm) arm_call = recv_mode;
                // `!x.m()` whose self is a write view of a value that
                // changes by a marked call (a Cell's `set`, a channel's
                // `send` or a select's `on_recv`, an actor's `!@` method, a
                // `!@` method of a value holding a Cell) puts a read loan
                // on `x`, from before the arguments for as long as the view
                // lives (Core §4, `putsReadLoan`): the call is lowered as a
                // read receiver's, whose loan its result and its task carry.
                const shared = recv_mode == .write and obj.isKind(.write) and self.putsReadLoan(recv_ty, null);
                // An arm's sigil is the arm's own, read by sema as such.
                const robj = if (shared or arm) recv_obj else obj;
                switch (if (shared) .read else recv_mode) {
                    .none => return abstain("a function of a type called on a value"),
                    .write => {
                        // A write receiver with no `!` is a write view
                        // the receiver's value is (`wrap(!h).keep(x)`, a
                        // branch of write views): passed on through it.
                        const p0 = if (obj.isKind(.write)) try self.writePlace(ir.Write.operand(obj)) else blk: {
                            const t = try self.eval(obj, .read, null) orelse return abstain("a write receiver without `!`");
                            if (self.f.vars.items[t].kind != .write_view) return abstain("a write receiver without `!`");
                            break :blk Place{ .root = t, .path = &.{}, .ty = self.f.vars.items[t].ty };
                        };
                        if (p0.handle or self.isHandle(p0.ty)) return abstain("a write receiver through a handle");
                        const p = p0;
                        // A write receiver is viewed when the call runs; its
                        // arguments may still read it (SPEC §7).
                        if (p.via == .read) return abstain("a write receiver through a read view");
                        const deref = p.via == .write or (!p.slice and self.isWriteRef(p.ty));
                        const reserved = try self.viewLoan(p, .reserved, deref, pos);
                        const r = try self.viewTemp(try self.typeOf(obj), .write_view, pos);
                        try self.emit(.{ .pos = pos, .what = .view, .reads = try self.one(p.root), .def = r, .loan = reserved, .access = .{ .root = p.root, .path = p.loanPath(), .deref = deref, .kind = .reserve } });
                        try uses.append(self.a, r);
                        try reads.append(self.a, p.root);
                        try recv_vars.append(self.a, p.root);
                        recv_held = p.root;
                        recv_place = p;
                        recv_deref = deref;
                        if (try self.storesViews(p)) try gains.append(self.a, p.root);
                        typed_gains = typed_gains and try typeVarStores(self, p);
                        recv_root = p.root;
                        // Through a write view, the call may store into
                        // what that view sees (`!w[0].push(?t)`).
                        if (deref) recv_view = r;
                        if (elem_method) elem_from = p.root;
                        activation = try self.viewLoan(p, .write, deref, pos);
                        access = .{ .root = p.root, .path = p.loanPath(), .deref = deref, .kind = .write, .except = reserved };
                    },
                    .read => {
                        // A method views its receiver for the whole call
                        // (SPEC §7), plain data included.
                        var r: ?VarId = null;
                        if (try self.place(robj)) |p| {
                            // A marked call changes what it views to
                            // write, which a read view never does (Core
                            // s4): a receive or send arm, a Cell's or
                            // Signal's change, an actor's `!@` method.
                            if (shared and try self.seenThroughView(robj)) return self.changeThroughView(callee, robj);
                            r = try self.viewPlace(p, .read, robj, p.ty);
                            if (elem_method) elem_from = p.root;
                            recv_held = p.root;
                            // Through a read view, a view copies the view.
                            if (p.via != .read and (try self.kinds.of(p.ty)).kind != .read_view) {
                                recv_place = p;
                                recv_deref = p.via == .write or (!p.slice and self.isWriteRef(p.ty));
                            }
                        } else {
                            r = try self.eval(robj, .read, null);
                            recv_held = r;
                            // `(?p).m()`: the view is of place `p`, whose
                            // fields alone a path of self names.
                            if (robj.isKind(.read) and fieldsOnly(recv_obj)) if (try self.place(recv_obj)) |p| {
                                recv_held = p.root;
                                if (p.via != .read and (try self.kinds.of(p.ty)).kind != .read_view) {
                                    recv_place = p;
                                    recv_deref = p.via == .write or (!p.slice and self.isWriteRef(p.ty));
                                }
                            };
                            // A value made there is a temporary of the
                            // statement, which the method sees where it is
                            // (Core §3): what it returns may view it.
                            if (r) |rv| if (self.f.vars.items[rv].hidden and !elem_method and self.madeSelf(recv_obj)) {
                                r = try self.viewMade(rv, recv_obj);
                            };
                            if (elem_method) elem_from = r;
                        }
                        if (r) |rv| {
                            try reads.append(self.a, rv);
                            try recv_vars.append(self.a, rv);
                            if (recv_place == null) recv_viewed = rv;
                        }
                    },
                    .value => {
                        if (self.isHandle(try self.typeOf(obj))) return abstain("a by-value receiver through a handle");
                        if (try self.takesThroughView(recv_ty, leafText(ir.Member.name(callee), self.src))) return self.found(.C7, pos, "a method that consumes its self moves nothing out through a view", .{});
                        const r = try self.eval(obj, .take, null);
                        if (r) |rv| {
                            try moves.append(self.a, rv);
                            try recv_vars.append(self.a, rv);
                            // A wait or cancel takes the task it ends (T2).
                            const mn = leafText(ir.Member.name(callee), self.src);
                            if (self.f.vars.items[rv].hidden and sema.isTask(self.ctx, recv_ty) and (std.mem.eql(u8, mn, "wait") or std.mem.eql(u8, mn, "cancel"))) self.f.vars.items[rv].waits = true;
                            task_wait = sema.holdsCallLoans(self.ctx, sema.unwrapViews(self.ctx, recv_ty)) and std.mem.eql(u8, mn, "wait");
                        }
                    },
                }
            }
        } else if (callee.isKind(.enum_lit)) {
            is_ctor = true;
        } else return abstain("an unusual callee");

        // Which vars what the call stores carry (Core s7).
        var kept: std.ArrayList(VarId) = .empty;
        var store_loan = true;
        if (sig) |sg| if (sg.receiver and sg.f.params.len > 0) {
            const to_store = try reach.stores(sg.ctx, sg.f.params, 0) and sg.kept(0);
            if (to_store) try kept.appendSlice(self.a, recv_vars.items);
            store_loan = to_store;
        };
        // Where each argument's vars start in `reads` and `moves`.
        var spans: std.ArrayList(ArgSpan) = .empty;
        // The arguments, left to right; a template's slots are those of
        // a call that formats them.
        const slots = self.ctx.callSlotsOf(e);
        for (if (all_read) try self.flatArgs(args) else args, 0..) |arg, i| {
            const val = if (arg.isKind(.kwarg)) ir.Kwarg.value(arg) else arg;
            var shape: Shape = .take;
            var keeps = false;
            // The parameter whose declared type says whether a result may
            // carry this argument's loans, and whether a store may.
            var param_at: ?usize = null;
            var to_store = true;
            var param_view: ?TypeId = null;
            if (!all_read and !is_ctor) {
                const pi = if (slots) |sl| slotIndex(sl, i) orelse return abstain("an argument without a parameter") else i;
                if (pi >= shapes.len) return abstain("an argument without a parameter");
                shape = shapes[pi];
                keeps = pi < stored.len and stored[pi];
                if (pi < param_views.len) param_view = param_views[pi];
                if (sig) |sg| {
                    const fi = pi + @intFromBool(sg.receiver);
                    if (fi < sg.f.params.len) {
                        param_at = fi;
                        to_store = try reach.stores(sg.ctx, sg.f.params, fi) and sg.kept(fi);
                    }
                }
            }
            try spans.append(self.a, .{ .reads = reads.items.len, .moves = moves.items.len, .param = param_at, .to_store = to_store });
            if (exchange and val.isKind(.write)) {
                // `swap` views its places for the call.
                const p = try self.place(ir.Write.operand(val)) orelse return abstain("an unusual `swap`");
                const deref = p.via == .write or (!p.slice and self.isWriteRef(p.ty));
                const loan = try self.viewLoan(p, .write, deref, pos);
                const t = try self.viewTemp(try self.typeOf(val), .write_view, pos);
                try self.emit(.{ .pos = self.posOf(val), .what = .view, .reads = try self.one(p.root), .def = t, .loan = loan, .access = .{ .root = p.root, .path = p.loanPath(), .deref = deref, .kind = .write } });
                try uses.append(self.a, t);
                try reads.append(self.a, p.root);
                if (p.via == .own) try swapped.append(self.a, .{ .v = p.root, .path = p.loanPath() });
                if (try self.storesViews(p)) try exchanged.append(self.a, p.root);
                if (shapes.len == 2 and i == 0) taken = p.root;
                continue;
            }
            if (val.isKind(.write)) {
                const p = try self.writePlace(ir.Write.operand(val));
                const vt = try self.typeOf(val);
                try reads.append(self.a, try self.viewPlaceAs(p, .write, val, vt, self.argPutsReadLoan(p.ty, vt, sig, param_at), false));
                // The call may store a view in what it was given a write
                // view of (s6).
                if (try self.storesViews(p)) try gains.append(self.a, p.root);
                typed_gains = typed_gains and try typeVarStores(self, p);
                continue;
            }
            const arg_how: How = if (all_read) .read else if (shape == .view) .view else .take;
            // Where a write view goes, a bare one would be copied (SPEC §7).
            const wants_view = is_ctor and arg.isKind(.kwarg) and self.fieldIsWriteView(e, leafText(ir.Kwarg.name(arg), self.src));
            const named: ?Place = if (arg_how == .view) try self.plainPlace(val) else null;
            // A bare place given to a field, or to a generic receiver's
            // parameter, declared a read view of its type is viewed there
            // (Core s4), and a binding seen in place goes as the view it is
            // (s1): `Holder(x: v)`, `Holder(v)`, `!m.put(1, v)` of a
            // `Map[Int, ?T]`.
            const bare_view: ?TypeId = if (named != null or wants_view) null else if (is_ctor) (if (cell_store) null else try self.fieldView(e, callee, arg, i, val)) else if (param_view) |pv| try self.bareView(val, pv) else null;
            var v = if (named) |p|
                // A bare place where a view goes is viewed there, plain
                // data too, as `?x` is (Core s4).
                try self.viewPlace(p, .read, val, p.ty)
            else if (bare_view) |w|
                try self.viewBare(val, w)
            else blk: {
                const uncopied = self.f.uncopied;
                const got = try self.eval(val, arg_how, if (wants_view) self.ctx.typeOf(val) else null) orelse continue;
                // A `T`, which may hold views, is no `bareView`, yet goes
                // as a view of its place all the same: no `T` is copied.
                const goes = if (is_ctor) (if (cell_store) null else try self.fieldType(e, callee, arg, i, val)) else param_view;
                if (goes) |g| if (self.isPlaceSyntax(val) and self.viewUnder(g, try self.typeOf(val)) != null) {
                    self.f.uncopied = uncopied;
                };
                break :blk got;
            };
            const before = v;
            // A view given to a parameter that is one at this instance
            // (`!m.put(1, ?x)` of a `Map[Int, ?Int]`) goes as the view, with
            // its loans (Core s7), and is no read of what it sees.
            // So does a write view given to one that an associated type
            // declares (`x: M.Item`), where that is a write view here.
            const takes_view = (if (param_view) |pv| self.isViewUnder(pv) else false) or (if (param_at) |fi| try self.itemIsWriteView(e, recv_type, sig.?.ctx, sig.?.f.params[fi]) else false);
            if (bare_view == null and !takes_view and ((arg_how == .take and (!is_ctor or cell_store)) or all_read)) v = try self.readThrough(v, self.posOf(val));
            // Core §6: "Whatever else an earlier argument or operand hands
            // over (a view, which `print` and `String` arguments are; ...)
            // stays in use, to read, until the call returns, so a later one
            // can't change it." A view argument is formatted where it
            // stands, so the view the copy was read through is used at the
            // call: its loans last through the later arguments. Plain data
            // read as a value (`r[1]`, `a`, `w.x`) is no view, and keeps
            // nothing viewed.
            if (view_args) if (try self.handedView(val, before, v)) |hv| try uses.append(self.a, hv);
            if (elem_copy) |et| {
                // The elements read through the slice carry their own
                // loans, not the slice's loan on what holds them (Core s7).
                const t = try self.temp(et, self.posOf(val));
                try self.emit(.{ .pos = self.posOf(val), .what = .copy, .reads = try self.one(v), .def = t, .carry = true });
                try uses.append(self.a, v);
                try moves.append(self.a, t);
                continue;
            }
            // A value made where a view is expected is a temporary of the
            // statement, viewed by the call (Core s1, §3): the result's view
            // of it ends with the statement.
            const made_plain = self.f.vars.items[v].kind == .plain and !self.isPlaceSyntax(val) and val.kind() != null;
            // A closure literal viewed by a call views its captures for that
            // call (Core §7), and is stored nowhere: a result that cannot
            // hold a closure carries the loans of what it captured, never
            // a loan of the closure itself.
            const viewed_closure = val.isKind(.lambda) and !self.holdsCallable(try self.typeOf(e));
            if (arg_how == .view and !viewed_closure and self.f.vars.items[v].hidden and (self.f.vars.items[v].kind == .owning or made_plain)) {
                const vv = self.f.vars.items[v];
                v = try self.viewPlace(.{ .root = v, .path = &.{}, .ty = vv.ty }, .read, val, vv.ty);
            }
            // A callable whose result holds no view hands the call none
            // of its captures' views: the call only calls it (Core s7).
            // An arm keeps what it sends until the select returns.
            if (arm_call == null and try self.callsOnly(v, try self.typeOf(e))) {
                try uses.append(self.a, v);
                continue;
            }
            if (exchange and arg_how == .take) try stored_value.append(self.a, v);
            if (arg_how == .take or keeps) try moves.append(self.a, v) else try reads.append(self.a, v);
        }

        for (spans.items, 0..) |sp, si| {
            if (!sp.to_store) continue;
            const r_end = if (si + 1 < spans.items.len) spans.items[si + 1].reads else reads.items.len;
            const m_end = if (si + 1 < spans.items.len) spans.items[si + 1].moves else moves.items.len;
            try kept.appendSlice(self.a, reads.items[sp.reads..r_end]);
            try kept.appendSlice(self.a, moves.items[sp.moves..m_end]);
        }
        // A var a store carries for one reason carries it; the value
        // called is none of the arguments'.
        var no_store: std.ArrayList(VarId) = .empty;
        if (sig != null) for ([_][]const VarId{ reads.items, moves.items }) |g| for (g) |v| {
            if (!isArgVar(v, recv_vars.items, spans.items, reads.items, moves.items)) continue;
            if (std.mem.findScalar(VarId, kept.items, v) == null and std.mem.findScalar(VarId, no_store.items, v) == null) try no_store.append(self.a, v);
        };
        if (sig == null and typed_gains and gains.items.len > 0) try untypedArgs(self, &no_store, recv_vars.items, spans.items, reads.items, moves.items);
        // A function value stores what it captured only through what it
        // captured to write (SPEC §11 "Captures"), which making it stored
        // (`closure`), never in what its call is given: its call stores
        // none of its own loans.
        if (called) |cv| if (std.mem.findScalar(VarId, no_store.items, cv) == null) try no_store.append(self.a, cv);
        if (self.ctx.taskJoinOf(e) != null) try self.joinsTasks(moves.items, pos);
        const rt = try self.typeOf(e);
        const rinfo = self.ctx.types.get(rt);
        // An arm is a value the select reads, which holds what the arm was
        // given and given views of until the select returns (SPEC
        // "Channels").
        const result: ?VarId = if (parts.len > 0) null else if (arm_call != null) try self.viewTemp(rt, .write_view, pos) else switch (rinfo) {
            .void, .noreturn => null,
            else => try self.temp(rt, pos),
        };
        if (task_wait) if (result) |rv| {
            self.f.vars.items[rv].waited = true;
        };
        if (elem_from == null and taken == null) if (result) |rv| {
            self.f.vars.items[rv].made_t = true;
        };
        // What the result carries, or each of several results (Core s7,
        // per result). A task keeps every loan its call was given, until
        // it is waited for, which its drop does.
        // A task of an actor's method keeps none of the handle, which may
        // be used again while it runs: the call gives the actor a count of
        // its own, not a view (Core §4; SPEC "Actors").
        const whole: Carry = if (ir.Call.task(e) != .nil) .{ .no_result = if (actor_call) recv_vars.items else &.{}, .result_loan = true } else try self.resultCarry(&reach, sig, if (sig) |sg| sg.f.returns else rt, recv_vars.items, spans.items, reads.items, moves.items);
        const narrowed = whole.by_paths and recv_held != null;
        const part_carry = try self.a.alloc(core.Part, parts.len);
        if (narrowed and parts.len > 0) return abstain("several results through a path of self");
        if (parts.len > 0) {
            if (elem_from != null or taken != null) return abstain("several results of a built-in");
            const declared: ?[]const TypeId = if (sig) |sg| sema.resultsOf(sg.ctx, sg.f.returns) else null;
            if (declared) |d| if (d.len != parts.len) return abstain("a call whose results differ from its signature's");
            for (parts, part_carry, 0..) |pv, *pc, pi| {
                const c = if (declared) |d| try self.resultCarry(&reach, sig, d[pi], recv_vars.items, spans.items, reads.items, moves.items) else whole;
                pc.* = .{ .v = pv, .no_result = c.no_result, .result_loan = c.result_loan };
            }
        }
        // `swap(!p, v)` is `t = <p; p = v` (Core §5): its result is
        // taken out of the place before the store, and carries what the
        // place's value held, no view of the place.
        // What is taken out of a place whose type holds views only
        // through type parameters (`swap(!lvl.ks, List())` of a
        // `List[K]`) is as made (`madeOfTypeVars`): the caller's `T`s put
        // it there, or a function value at an instance the compiler
        // refuses (`generic.heldStore`).
        if (taken) |root| if (result) |r| {
            try self.emit(.{ .pos = pos, .what = .make, .reads = try self.one(root), .def = r, .untake = true, .paths = swapped.items, .made = try typeVarOnly(self, self.f.vars.items[r].ty) });
        };
        if (stored_value.items.len > 0) for (exchanged.items) |root| {
            try self.emit(.{ .pos = pos, .what = .assign, .reads = stored_value.items, .weak = root });
        };
        // What self holds as the call starts, which a result through a
        // path of self carries (`pathsResult`): what the call stores in
        // self comes from its arguments, which the result carries only
        // where `from` names them (Core s7).
        var held_at_call: ?VarId = null;
        if (narrowed) if (result != null) {
            const snap = try self.viewTemp(self.f.vars.items[recv_held.?].ty, .read_view, pos);
            try self.emit(.{ .pos = pos, .what = .copy, .reads = try self.one(recv_held.?), .def = snap });
            held_at_call = snap;
        };
        const made_result = if (elem_from == null and taken == null) if (result) |rv| try madeOfTypeVars(self, self.f.vars.items[rv]) else false else false;
        // A write view handed on lets the call store into what it sees.
        var through: std.ArrayList(VarId) = .empty;
        if (recv_view) |r| try through.append(self.a, r);
        for ([_][]const VarId{ reads.items, moves.items }) |g| for (g) |v| {
            if (self.f.vars.items[v].kind == .write_view) try through.append(self.a, v);
        };
        try self.emit(.{
            .pos = pos,
            .what = .call,
            .slices = true,
            .reads = reads.items,
            .moves = moves.items,
            .uses = uses.items,
            .def = if (elem_from == null and taken == null) result else null,
            .parts = part_carry,
            .loan = activation,
            .access = access,
            .gains = gains.items,
            .caller_only = typed_gains and try callerOnly(self, gains.items, through.items),
            .made = made_result,
            .through = through.items,
            .no_loans = cell_store,
            .no_result = if (narrowed) try self.withAll(whole.no_result, recv_vars.items) else whole.no_result,
            .result_loan = whole.result_loan and !narrowed,
            .no_store = no_store.items,
            .store_loan = store_loan or sig == null,
            .recv_view = recv_view,
            .recv_root = recv_root,
            .paths = swapped.items,
            .task_writes = ir.Call.task(e) != .nil,
        });
        if (elem_from) |from| if (result) |r| {
            // A task taken out through a write view of the List is what the
            // List held: it carries the List's own loans (Core §5,
            // `untake`), and only reads by them, as none that writes gets
            // into a List (T2). The write loan on the List stays with it
            // too (`heldLoans`), so while the task may run, `l.len` and
            // `<l` are refused there: more than the Core asks, and before
            // the loan on what the task reads is come to.
            try self.emit(.{ .pos = pos, .what = .copy, .reads = try self.one(from), .def = r, .untake = self.f.vars.items[r].holds_task });
        };
        // A slice the call returns views the elements of what its
        // arguments view, so a view reached through it carries their
        // loans (Core s7): the result gets a loan of its own on those
        // elements, not a pointer at their holder that the step into an
        // element leaves out (`ownLoans`).
        // So does a walker a Map or a Set gives (`items`, `keys`,
        // `values`, what a `for` over a table walks) when what the table
        // holds holds no views: each item views the table's own storage.
        // Any other result reached through a named write view (`first(?hw)`)
        // counts as a view of it, and keeps its write loan live (Core s7;
        // `heldLoans`); one made for the call (`f(!xs)`) is no such view,
        // and neither is a made value of type-parameter type
        // (`madeOfTypeVars`), which carries what the views' places hold.
        if (!made_result) {
            if (result != null and (self.slicesOf(rt) or try self.walksOwnTable(e, rt))) {
                for ([_][]const VarId{ reads.items, moves.items }) |g| for (g) |v| {
                    if (std.mem.findScalar(VarId, whole.no_result, v) == null) try self.ownLoans(result.?, v, pos);
                };
            } else if (result) |r| if (self.f.vars.items[r].holds_views) for ([_][]const VarId{ reads.items, moves.items }) |g| for (g) |v| {
                if (std.mem.findScalar(VarId, whole.no_result, v) == null) try self.heldLoans(r, v, ir.Call.task(e) != .nil, pos);
            };
        }
        // A `from` that names paths of self (Core s7): the result carries
        // the loans self holds, and a loan on each path that is no read
        // view, not one on all of self.
        if (narrowed) if (result) |r| try self.pathsResult(sig.?.paths, r, held_at_call.?, recv_place, recv_viewed, recv_deref, pos);
        // `swap` exchanges what its places hold (Core s6): each place's
        // holder then holds the views the other held, not the call's own
        // views of them. A swap with a value stores it in its place, above.
        for (exchanged.items) |root| {
            const others = try self.a.alloc(VarId, exchanged.items.len);
            var n: usize = 0;
            for (exchanged.items) |o| if (o != root) {
                others[n] = o;
                n += 1;
            };
            if (n > 0) try self.emit(.{ .pos = pos, .what = .assign, .reads = others[0..n], .weak = root, .paths = swapped.items });
        }
        return result;
    }

    /// The place `e` names, where its value is plain data; null for any
    /// other expression. A slice of a `Static` is a `Static` of its own.
    fn plainPlace(self: *Lowerer, e: Sexp) Error!?Place {
        if (!self.isPlaceSyntax(e) or isSlice(e)) return null;
        if ((try self.kinds.of(try self.typeOf(e))).kind != .plain) return null;
        return self.place(e);
    }

    /// The var holding the view a `print` or `String` argument hands
    /// over (Core §6), when the argument is a view whose value the
    /// lowering copied out: the view temporary it was copied through
    /// (`before`), or a write-view binding named bare, which a read of
    /// its value copies through (`placeValue`). Null when the argument
    /// is no view, or the call reads the view itself.
    fn handedView(self: *Lowerer, val: Sexp, before: VarId, after: VarId) Error!?VarId {
        if (before != after) return before;
        const ty = self.ctx.typeOf(val) orelse return null;
        if (self.ctx.types.get(ty) != .write_view or val != .src) return null;
        const wv = self.varOf(val) orelse return null;
        if (wv == after or self.f.vars.items[wv].kind != .write_view) return null;
        return wv;
    }

    /// Where an argument's vars start in a call's `reads` and `moves`,
    /// and the parameter it is for, whose declared type says what of it
    /// a result may carry (null: carried always), and whether a store
    /// may carry it.
    const ArgSpan = struct { reads: usize, moves: usize, param: ?usize, to_store: bool };

    /// Whether `v` is a var of a call's receiver or of an argument, not
    /// of the value called.
    fn isArgVar(v: VarId, recv_vars: []const VarId, spans: []const ArgSpan, reads: []const VarId, moves: []const VarId) bool {
        if (std.mem.findScalar(VarId, recv_vars, v) != null) return true;
        if (spans.len == 0) return false;
        if (std.mem.findScalar(VarId, reads[spans[0].reads..], v) != null) return true;
        return std.mem.findScalar(VarId, moves[spans[0].moves..], v) != null;
    }

    /// Whether `e` is a name or its fields, a place found without
    /// running anything.
    fn fieldsOnly(e: Sexp) bool {
        var at = e;
        while (at.isKind(.member)) at = ir.Member.object(at);
        return at == .src;
    }

    const Carry = struct { no_result: []const VarId, result_loan: bool, by_paths: bool = false };

    /// Whether a value of `ty` is a slice, or an optional of one.
    fn slicesOf(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .slice => true,
            .optional => |inner| self.ctx.types.get(inner) == .slice,
            else => false,
        };
    }

    /// Whether call `e`, with result type `rt`, is a method of a Map or a
    /// Set that gives a value walking it (an `Items`, not a view, an
    /// optional, or plain data), of a table whose keys and values hold no
    /// views: what the walker's items view is then the table's own
    /// storage, never a view stored there.
    fn walksOwnTable(self: *Lowerer, e: Sexp, rt: TypeId) Error!bool {
        const callee = self.ctx.calleeOf(e);
        if (!callee.isKind(.member)) return false;
        if (self.ctx.types.get(rt) != .parameterized_nominal) return false;
        if (!(try self.kinds.of(rt)).holds_views) return false;
        const recv_ty = sema.unwrapViews(self.ctx, self.ctx.typeOf(ir.Member.object(callee)) orelse return false);
        const pn = switch (self.ctx.types.get(recv_ty)) {
            .parameterized_nominal => |pn| pn,
            else => return false,
        };
        for (pn.args) |a| if ((try self.kinds.of(a)).holds_views) return false;
        // `Map`, `Set`, `HashMap`, `HashSet`: std.prelude's objects over
        // one of the built-in tables (`sema.isHashTable`).
        const decl = sema.nominalDecl(self.ctx, recv_ty) orelse return false;
        var ctx = decl.ctx;
        var sym = decl.symbol();
        if (sema.isAlias(sym)) {
            if (sym.from.module_id == 0) return false;
            const foreign = ctx.foreign_semas.get(sym.from.module_id) orelse return false;
            ctx = foreign;
            sym = foreign.symbols.items[sym.from.sym];
        }
        for (sym.fields orelse &.{}) |f| {
            if (f.is_method or f.is_variant) continue;
            switch (ctx.types.get(f.ty)) {
                .parameterized_nominal => |fp| if (sema.isHashTable(ctx, fp.sym)) return true,
                else => {},
            }
        }
        return false;
    }

    /// The loans of the views `v` was made from, each once: through
    /// copies of it, through a view made through a view (`?hw` of
    /// `hw = !xs`), and through the arguments a call's result carries
    /// (`pass_xs(vw)`). A caller's own (`external`) are left out. Those
    /// a named write view holds (`hw`'s) go in `held` too. The walk has
    /// no depth limit: each var is walked once (twice if it is first
    /// reached outside a named write view, then inside one), so a chain
    /// of any length reaches what it starts from.
    fn viewLoans(self: *Lowerer, v: VarId, out: *std.ArrayList(core.LoanId), held: *std.ArrayList(core.LoanId)) Error!void {
        var seen: std.ArrayList(u64) = .empty;
        try self.viewLoansFrom(v, false, out, held, &seen);
    }

    fn viewLoansFrom(self: *Lowerer, v: VarId, in_held: bool, out: *std.ArrayList(core.LoanId), held: *std.ArrayList(core.LoanId), seen: *std.ArrayList(u64)) Error!void {
        const vr = self.f.vars.items[v];
        // A value that holds no view (an Int copied out, `v0`) carries no
        // loan of what it was copied from.
        if (!vr.holds_views) return;
        const h = in_held or (!vr.hidden and vr.kind == .write_view);
        const key = @as(u64, v) * 2;
        if (std.mem.findScalar(u64, seen.items, key + 1) != null) return;
        if (!h and std.mem.findScalar(u64, seen.items, key) != null) return;
        try seen.append(self.a, key + @intFromBool(h));
        for (self.f.blocks.items) |b| for (b.ops.items) |op| {
            if (op.def != v) continue;
            switch (op.what) {
                .view => if (op.loan) |l| {
                    const loan = self.f.loans.items[l];
                    if (!loan.external) {
                        if (std.mem.findScalar(core.LoanId, out.items, l) == null) try out.append(self.a, l);
                        if (h and std.mem.findScalar(core.LoanId, held.items, l) == null) try held.append(self.a, l);
                    }
                    // Through a view of a closure (`h = ?g`), a call
                    // reaches what the closure captured (`.make` below).
                    if (op.reads.len == 1 and (loan.deref or fnTypeIn(self.ctx, self.f.vars.items[op.reads[0]].ty) != null)) try self.viewLoansFrom(op.reads[0], h, out, held, seen);
                },
                .copy => if (op.reads.len == 1 and !op.carry) try self.viewLoansFrom(op.reads[0], h, out, held, seen),
                .move => if (op.moves.len == 1) try self.viewLoansFrom(op.moves[0], h, out, held, seen),
                .call => for ([_][]const VarId{ op.reads, op.moves }) |g| for (g) |a| {
                    if (std.mem.findScalar(VarId, op.no_result, a) == null) try self.viewLoansFrom(a, h, out, held, seen);
                },
                // A closure made with its captures (`|?hw| ...`): what a
                // call of it returns views what they view (Core §7, s7).
                .make => if (fnTypeIn(self.ctx, vr.ty) != null) for ([_][]const VarId{ op.reads, op.moves }) |g| for (g) |a| {
                    try self.viewLoansFrom(a, h, out, held, seen);
                },
                else => {},
            }
        };
    }

    /// `r` views the elements of what the views `from` was made from
    /// view (a slice, a rest, a table's walker): it gets a loan of its
    /// own on each place a pointer loan of theirs is on, no pointer at
    /// its holder, so what it reaches keeps it. The views' own loans
    /// stay pointers, for every other use of them (Core s7: a stored
    /// view copied out through the same view is that view). Read off the
    /// ops lowered so far, it knows which of them a named write view
    /// holds; what else `from` may hold as the program runs (given on a
    /// later pass of a loop, in an `if`, or by a call), the flow adds, to
    /// every value a slice may be in (`core.Op.slices`).
    fn ownLoans(self: *Lowerer, r: VarId, from: VarId, pos: u32) Error!void {
        var loans: std.ArrayList(core.LoanId) = .empty;
        var held: std.ArrayList(core.LoanId) = .empty;
        try self.viewLoans(from, &loans, &held);
        for (loans.items) |l| if (self.f.loans.items[l].pointer) {
            var own = self.f.loans.items[l];
            own.pointer = false;
            own.pos = pos;
            // A write loan a named write view holds stays a write loan:
            // what is reached through `hw` counts as a view of `hw`, and
            // keeps it, and so its write loan, live (Core s7); reads
            // through `hw` meet no loan on what it views. A write view
            // made for a call (`f(!rows[0])`) gives a result that holds
            // no write view a read loan (Core s7).
            const rv = self.f.vars.items[r];
            const kept = std.mem.findScalar(core.LoanId, held.items, l) != null;
            if (own.mode != .read and !kept and !(rv.kind == .write_view or rv.holds_writes)) own.mode = .read;
            try self.f.loans.append(self.a, own);
            const id: core.LoanId = @intCast(self.f.loans.items.len - 1);
            try self.emit(.{ .pos = pos, .what = .view, .reads = try self.one(r), .def = r, .loan = id });
        };
    }

    /// `r`, a call's result, counts as a view of each named write view
    /// it is reached through from `from` (Core s7): it gets a write loan
    /// of its own on what that view's write loans are on, which the call's
    /// read result leaves out, so the view stays live while `r` does. The
    /// loan points as the view's does. A task `r` holds keeps the loan, and
    /// does not write by it (`core.Loan.stored`), unless the call `makes`
    /// it: it comes out of a place, and none that writes gets into one (T2).
    fn heldLoans(self: *Lowerer, r: VarId, from: VarId, makes: bool, pos: u32) Error!void {
        var loans: std.ArrayList(core.LoanId) = .empty;
        var held: std.ArrayList(core.LoanId) = .empty;
        try self.viewLoans(from, &loans, &held);
        for (held.items) |l| if (self.f.loans.items[l].mode != .read) {
            var own = self.f.loans.items[l];
            own.pos = pos;
            if (!makes and self.f.vars.items[r].holds_task) own.stored = true;
            try self.f.loans.append(self.a, own);
            const id: core.LoanId = @intCast(self.f.loans.items.len - 1);
            try self.emit(.{ .pos = pos, .what = .view, .reads = try self.one(r), .def = r, .loan = id });
        };
    }

    /// `a` and each of `b` not in it.
    fn withAll(self: *Lowerer, a: []const VarId, b: []const VarId) Error![]const VarId {
        var out: std.ArrayList(VarId) = .empty;
        try out.appendSlice(self.a, a);
        for (b) |v| if (std.mem.findScalar(VarId, out.items, v) == null) try out.append(self.a, v);
        return out.items;
    }

    /// What result `r` of a call whose callee's `from` names paths of
    /// self carries of its receiver (Core s7): the loans self holds, what
    /// `held` carries, and for each path that is no read view, a loan on
    /// that path of the receiver's place `at`; a receiver that is no
    /// place, `viewed`, is viewed whole for such a path.
    fn pathsResult(self: *Lowerer, paths: []const FromPath, r: VarId, held: VarId, at: ?Place, viewed: ?VarId, deref: bool, pos: u32) Error!void {
        try self.emit(.{ .pos = pos, .what = .copy, .slices = true, .reads = try self.one(held), .weak = r });
        const rv = self.f.vars.items[r];
        const mode: core.Mode = if (rv.kind == .write_view or rv.holds_writes) .write else .read;
        for (paths) |fp| {
            if (fp.through_view) continue;
            const p = at orelse {
                if (viewed) |l| try self.emit(.{ .pos = pos, .what = .copy, .slices = true, .reads = try self.one(l), .weak = r });
                continue;
            };
            const path = try self.a.alloc(Step, p.path.len + fp.fields.len);
            @memcpy(path[0..p.path.len], p.path);
            var t = p.ty;
            for (fp.fields, path[p.path.len..]) |name, *step| {
                step.* = .{ .field = name };
                var holder = sema.unwrapViews(self.ctx, t);
                while (sema.boxedType(self.ctx, holder)) |inner| holder = inner;
                const f = sema.lookupDataFieldConst(self.ctx, holder, name) orelse return abstain("a path of self through no field");
                t = f.ty;
            }
            var pp = p;
            pp.path = path;
            pp.ty = t;
            const loan = try self.viewLoan(pp, mode, deref, pos);
            try self.emit(.{ .pos = pos, .what = .view, .slices = true, .loan = loan, .weak = r });
        }
    }

    /// Which of a call's vars a result of type `view`, as the callee
    /// declares it, carries (Core s7): the receiver's and each
    /// argument's whose parameter's type leads to what `view` views, or
    /// those a `from` names. `no_result` lists the others; a var carried
    /// for one reason is carried. A built-in's result carries every one.
    fn resultCarry(self: *Lowerer, reach: *kinds.Reach, sig: ?Sig, view: TypeId, recv_vars: []const VarId, spans: []const ArgSpan, reads: []const VarId, moves: []const VarId) Error!Carry {
        const sg = sig orelse return .{ .no_result = &.{}, .result_loan = true };
        // Checked as an instance whose type parameters may be views
        // (`strict`), a result of a type parameter's type may be any
        // argument's view, as a `?String` result of a `?fun(?String) ->
        // ?String` is.
        const any = self.strict and sg.from == null and self.ctx.typeInfo(view).has_type_var;
        var carried: std.ArrayList(VarId) = .empty;
        var uncarried: std.ArrayList(VarId) = .empty;
        var result_loan = true;
        var by_paths = false;
        if (sg.receiver and sg.f.params.len > 0) {
            const to = if (sg.from) |m| m & 1 != 0 else any or try reach.leads(sg.ctx, sg.f.params[0], view);
            try (if (to) &carried else &uncarried).appendSlice(self.a, recv_vars);
            result_loan = to;
            by_paths = to and sg.paths.len > 0;
        }
        for (spans, 0..) |sp, si| {
            const to = if (sp.param) |fi| (if (sg.from) |m| fi < 64 and m & (@as(u64, 1) << @intCast(fi)) != 0 else any or try reach.leads(sg.ctx, sg.f.params[fi], view)) else true;
            const r_end = if (si + 1 < spans.len) spans[si + 1].reads else reads.len;
            const m_end = if (si + 1 < spans.len) spans[si + 1].moves else moves.len;
            const into = if (to) &carried else &uncarried;
            try into.appendSlice(self.a, reads[sp.reads..r_end]);
            try into.appendSlice(self.a, moves[sp.moves..m_end]);
        }
        var no_result: std.ArrayList(VarId) = .empty;
        for ([_][]const VarId{ reads, moves }) |g| for (g) |v| {
            if (std.mem.findScalar(VarId, uncarried.items, v) == null) continue;
            if (std.mem.findScalar(VarId, carried.items, v) == null and std.mem.findScalar(VarId, no_result.items, v) == null) try no_result.append(self.a, v);
        };
        return .{ .no_result = no_result.items, .result_loan = result_loan, .by_paths = by_paths };
    }

    /// `task.all` waits for what it takes, `given`: a task that gives a
    /// write view may be among them (Core §5), but one, as at most one of
    /// a call's several results is a write view (Core §7).
    fn joinsTasks(self: *Lowerer, given: []const VarId, pos: u32) Error!void {
        var writes = false;
        for (given) |v| {
            const vv = &self.f.vars.items[v];
            if (!vv.gives_write) continue;
            if (writes) return self.found(.W1, pos, "two of a call's results are write views", .{});
            writes = true;
            vv.waits = true;
        }
    }

    /// Whether `ty` is a List, or a view of one.
    fn isList(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(sema.unwrapViews(self.ctx, ty))) {
            .parameterized_nominal => |pn| pn.sym == self.ctx.builtins.list,
            else => false,
        };
    }

    /// A built-in generic's method parameters at the receiver's type
    /// arguments: `push(x: T)` of a `List[?Int]` takes a `?Int`, which it
    /// stores (Core §5).
    fn instParams(self: *Lowerer, recv_ty: TypeId, params: []const TypeId) Error![]const TypeId {
        const pn = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
            .parameterized_nominal => |pn| pn,
            else => return params,
        };
        if (!sema.isBuiltinGeneric(self.ctx, pn.sym)) return params;
        const tps = self.ctx.symbols.items[self.ctx.localSym(pn.sym)].type_params orelse return params;
        const out = try self.a.dupe(TypeId, params);
        for (out) |*p| switch (self.ctx.types.get(p.*)) {
            .type_var => |sym| for (tps, 0..) |tp, i| {
                if (self.ctx.ref(tp) == sym and i < pn.args.len) p.* = pn.args[i];
            },
            else => {},
        };
        return out;
    }

    /// Per parameter of method `fp` called on a value of `recv_ty`: where
    /// a type parameter of the receiver's generic declares it (`put`'s
    /// `value: V`), the instance's type there, which `bareView` reads
    /// (a `Map[Int, ?T]`'s `?T`); else null.
    fn paramViews(self: *Lowerer, recv_ty: TypeId, fp: MethodParams) Error![]const ?TypeId {
        const pn = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
            .parameterized_nominal => |pn| pn,
            else => return &.{},
        };
        const decl = sema.nominalDecl(self.ctx, recv_ty) orelse return &.{};
        if (decl.ctx != fp.ctx) return &.{};
        const tps = decl.symbol().type_params orelse return &.{};
        const out = try self.a.alloc(?TypeId, fp.params.len);
        for (fp.params, out) |pt, *o| {
            o.* = null;
            switch (fp.ctx.types.get(pt)) {
                .type_var => |r| for (tps, 0..) |tp, k| {
                    if (tp == r.sym and k < pn.args.len) o.* = pn.args[k];
                },
                else => {},
            }
        }
        return out;
    }

    /// Whether a call given a write view of `p` may store a view there:
    /// what the view reaches can hold one.
    fn storesViews(self: *Lowerer, p: Place) Error!bool {
        var ty = p.ty;
        if (self.ctx.types.get(ty) == .write_view) ty = try self.innerOf(ty);
        // A slice's place is its elements; a slice of a String, its bytes.
        switch (self.ctx.types.get(ty)) {
            .slice => |sl| ty = sl.elem,
            .string_view => if (p.slice) return false,
            else => {},
        }
        return (try self.kinds.of(ty)).holds_views;
    }

    /// A `?T` or `!T` made where a value is wanted is read there: the
    /// value is copied out and the loan taken to reach it ends (SPEC §7
    /// "Second-class views").
    /// `readThrough` of plain data only: a view of a value whose copy
    /// depends on the instance stays a view.
    fn readPlainThrough(self: *Lowerer, v: VarId, pos: u32) Error!VarId {
        const vv = self.f.vars.items[v];
        if (!vv.hidden) return v;
        const inner_ty = switch (self.ctx.types.get(vv.ty)) {
            .read_view, .write_view => |t| t,
            else => return v,
        };
        if (!(try self.kinds.of(inner_ty)).kind.copies()) return v;
        return self.readThrough(v, pos);
    }

    fn readThrough(self: *Lowerer, v: VarId, pos: u32) Error!VarId {
        const vv = self.f.vars.items[v];
        if (!vv.hidden) return v;
        const inner_ty = switch (self.ctx.types.get(vv.ty)) {
            .read_view, .write_view => |t| t,
            else => return v,
        };
        // A generic body reads a `T` by value where its instances do
        // (SPEC "Generic bodies": the copy is the instance's question).
        const inner = try self.kinds.of(inner_ty);
        if (!inner.kind.copies() and !inner.generic_copy) return v;
        if (!inner.kind.copies()) self.copies_t = true;
        const t = try self.temp(inner_ty, pos);
        try self.emit(.{ .pos = pos, .what = .copy, .reads = try self.one(v), .def = t });
        return t;
    }

    /// The read view `val`, the `at`th argument of a call `ctor` that
    /// makes an object or a payload, goes as (`bareView`): its field,
    /// named (`Holder(x: v)`) or by position (`Holder(v)`), a variant's
    /// payload its own, is declared a read view of `val`'s type, alone
    /// or in an optional, or a type parameter the instance gives one
    /// (`Box[?T]`'s `x: U`).
    fn fieldView(self: *Lowerer, ctor: Sexp, callee: Sexp, arg: Sexp, at: usize, val: Sexp) Error!?TypeId {
        return self.bareView(val, try self.fieldType(ctor, callee, arg, at, val) orelse return null);
    }

    /// The type of the field `fieldView` finds, where it is a view of
    /// `val`'s type or a type parameter's: at this instance.
    fn fieldType(self: *Lowerer, ctor: Sexp, callee: Sexp, arg: Sexp, at: usize, val: Sexp) Error!?TypeId {
        if (!self.isPlaceSyntax(val)) return null;
        const ty = self.ctx.typeOf(ctor) orelse return null;
        const decl = sema.nominalDecl(self.ctx, ty) orelse return null;
        const variant: ?[]const u8 = if (callee.isKind(.member)) leafText(ir.Member.name(callee), self.src) else if (callee.isKind(.enum_lit)) leafText(ir.get(callee, .name), self.src) else null;
        const name: ?[]const u8 = if (arg.isKind(.kwarg)) leafText(ir.Kwarg.name(arg), self.src) else null;
        var declared: ?TypeId = null;
        var n: usize = 0;
        for (decl.symbol().fields orelse &.{}) |*f| {
            if (f.is_variant) if (variant) |vn| if (!std.mem.eql(u8, f.name, vn)) continue;
            for (sema.dataFields(f)) |d| {
                if (if (name) |nm| std.mem.eql(u8, d.name, nm) else n == at) {
                    declared = d.ty;
                    break;
                }
                n += 1;
            }
            if (declared != null) break;
        }
        const dt = declared orelse return null;
        const inner = switch (decl.ctx.types.get(dt)) {
            .optional => |t| t,
            else => dt,
        };
        switch (decl.ctx.types.get(inner)) {
            // The `?T` of `val`'s own type, which the module names
            // wherever it reads one.
            .read_view => {
                const vt = try self.typeOf(val);
                return self.ctx.types.find(.{ .read_view = vt }) orelse {
                    if ((try self.kinds.of(vt)).holds_views) return null;
                    return abstain("a field's view of a type the module never names");
                };
            },
            .type_var => |r| {
                const pn = switch (self.ctx.types.get(ty)) {
                    .parameterized_nominal => |pn| pn,
                    else => return null,
                };
                const params = decl.symbol().type_params orelse return null;
                for (params, 0..) |tp, k| {
                    if (tp == r.sym and k < pn.args.len) return pn.args[k];
                }
                return null;
            },
            else => return null,
        }
    }

    fn fieldIsWriteView(self: *Lowerer, ctor: Sexp, name: []const u8) bool {
        const ty = self.ctx.typeOf(ctor) orelse return false;
        const decl = sema.nominalDecl(self.ctx, ty) orelse return false;
        for (decl.symbol().fields orelse &.{}) |*f| {
            for (sema.dataFields(f)) |d| {
                if (std.mem.eql(u8, d.name, name) and decl.ctx.types.get(d.ty) == .write_view) return true;
            }
        }
        return false;
    }

    fn slotIndex(slots: []const sema.ArgSlot, arg: usize) ?usize {
        for (slots, 0..) |s, pi| switch (s) {
            .arg => |ai| if (ai == arg) return pi,
            .default => {},
            .parts => |p| for (p.args) |ai| if (ai == arg) return pi,
        };
        return null;
    }

    /// Fill `f.keep` once the body is lowered (`core.Func.keeps`): a
    /// var whose type holds no write view or type parameter keeps a
    /// loan only on a place whose type may own what the var's views
    /// point into (Core s7).
    fn finish(self: *Lowerer) Error!void {
        const nv = self.f.vars.items.len;
        // The loan on its place's elements that each pointer loan stands
        // for where a slice may view them (`core.Op.slices`).
        const slices = for (self.f.blocks.items) |b| {
            if (for (b.ops.items) |op| {
                if (op.slices) break true;
            } else false) break true;
        } else false;
        const before = self.f.loans.items.len;
        const elems = try self.a.alloc(?core.LoanId, if (slices) 2 * before else 0);
        @memset(elems, null);
        if (slices) for (0..before) |li| {
            var own = self.f.loans.items[li];
            if (!own.pointer or own.external) continue;
            own.pointer = false;
            try self.f.loans.append(self.a, own);
            elems[li] = @intCast(self.f.loans.items.len - 1);
        };
        const nl = self.f.loans.items.len;
        if (nl == 0) return;
        const keep = try self.a.alloc(bool, nv * nl);
        @memset(keep, true);
        var reach: kinds.Reach = .{ .a = self.a };
        var memo: std.AutoHashMapUnmanaged(struct { TypeId, TypeId }, bool) = .empty;
        var pointee_memo: @TypeOf(memo) = .empty;
        for (self.f.vars.items, 0..) |v, vi| {
            if (!v.holds_views or v.holds_writes or v.alias) continue;
            // A binding that sees an owner's payload is a view whatever its
            // type: it carries what it sees.
            const kind = try self.kinds.of(v.ty);
            if (!kind.holds_views or kind.holds_writes) continue;
            const info = self.ctx.typeInfo(v.ty);
            // A value of a type parameter bounded `Copy` is plain data
            // or a read view at each instance: it owns nothing, and no
            // place here holds what it views, since a generic body makes
            // a `T` only of a `T` (Core s7): a copy of one out of a List
            // carries what the element carries, never a loan on the List.
            // Checked as an instance whose types may hold views
            // (`strict`), a `T` a call made may view what the call was
            // given (`mk(t)` of a `t: String`): it keeps a loan on a place
            // of a type with no type parameter, and so does a `T` copied
            // out of what such a call made (`mk(?t).k` of a `Pr[T]`, whose
            // view field keeps the loan on `t`). A place whose type holds
            // one (`h1: R[W[T]]`, a closure over `T`s) owns no memory a
            // view `T` views at an instance of its own, so the loan stands
            // for what that place holds, as for a copy, which carries
            // only what the copied `T` carried. An array of such `T`s,
            // held and not viewed, is as many of them.
            if (try self.copiesOfTypeVar(v) or self.ctx.types.get(v.ty) == .type_var and (kind.kind == .read_view or (v.made_t and v.kind == .owning))) {
                const made = self.strict;
                for (self.f.loans.items, 0..) |l, li| {
                    if (l.external or l.deref or l.ty == sema.type_invalid) continue;
                    if (made and !self.ctx.typeInfo(l.ty).has_type_var) continue;
                    keep[vi * nl + li] = false;
                }
                continue;
            }
            // So does a value whose type holds a type parameter, checked
            // as such an instance: a `T` in it views what it was made
            // from, never a place of a type that holds a type parameter
            // (`h1: R[W[T]]`, `g` over `T`s), whose loan stands for
            // what that place holds (`closureCallerOnly` is off there).
            if (self.strict and (info.holds_type_var or info.has_type_var) and !info.poison) {
                for (self.f.loans.items, 0..) |l, li| {
                    if (l.external or l.deref or l.ty == sema.type_invalid) continue;
                    if (self.ctx.typeInfo(l.ty).has_type_var) keep[vi * nl + li] = false;
                }
                continue;
            }
            if (info.holds_type_var or info.has_type_var or info.poison) continue;
            // A read view typed as what it views (a `for` source, a
            // header's subject) points at that value, not only into what
            // the value's views see: it keeps the loan on the value's
            // place (Core s5), as a `?T` of a `T` does. So does a write
            // view typed as what it views (the source of `for q in !l`),
            // which any write view of this type is: a `!T` holds writes.
            const pointee = v.kind == .write_view or (v.kind == .read_view and (v.walks or kind.kind != .read_view));
            for (self.f.loans.items, 0..) |l, li| {
                // A loan through a write view is on memory the view may
                // write: the var carries it as any view of it does, so
                // that what is stored through a view of the write view
                // reaches its place. What a task's wait gives is a call's
                // result, never stored through, which views what was
                // passed to the task only where its type could hold that,
                // as any call's result does (Core s7).
                if (l.external or (l.deref and !(v.waited and v.kind != .write_view)) or l.ty == sema.type_invalid) continue;
                const gop = try (if (pointee) &pointee_memo else &memo).getOrPut(self.a, .{ l.ty, v.ty });
                if (!gop.found_existing) gop.value_ptr.* = if (pointee) try reach.ownsPointee(self.ctx, l.ty, v.ty) else try reach.owns(self.ctx, l.ty, v.ty);
                keep[vi * nl + li] = gop.value_ptr.*;
            }
        }
        self.f.keep = keep;
        self.f.keep_loans = nl;
        if (!slices) return;
        const slice_keep = try self.a.alloc(bool, nv * nl);
        @memset(slice_keep, false);
        var slice_memo: @TypeOf(memo) = .empty;
        for (self.f.vars.items, 0..) |v, vi| {
            if (!v.holds_views) continue;
            for (elems[0..before], self.f.loans.items[0..before], 0..) |e, l, li| {
                if (e == null) continue;
                if (l.ty == sema.type_invalid) continue;
                const gop = try slice_memo.getOrPut(self.a, .{ l.ty, v.ty });
                if (!gop.found_existing) gop.value_ptr.* = try reach.ownsSliced(self.ctx, l.ty, v.ty);
                slice_keep[vi * nl + li] = gop.value_ptr.*;
            }
        }
        self.f.elems = elems[0..nl];
        self.f.slice_keep = slice_keep;
    }

    /// Whether `v` holds an array of `T`s, `T` bounded `Copy`, itself: not
    /// a view of one, which points at the array.
    fn copiesOfTypeVar(self: *Lowerer, v: core.Var) Error!bool {
        if (v.kind != .owning) return false;
        var ty = v.ty;
        while (true) switch (self.ctx.types.get(ty)) {
            .array => |arr| ty = arr.elem,
            .type_var => return ty != v.ty and (try self.kinds.of(ty)).kind == .read_view,
            else => return false,
        };
    }

    fn shapesOf(self: *Lowerer, ctx: *const sema.SemContext, params: []const TypeId) Error![]const Shape {
        const out = try self.a.alloc(Shape, params.len);
        for (params, out) |p, *s| s.* = shapeOf(ctx, p);
        return out;
    }

    /// A value of a user generic type at type arguments of plain data;
    /// any other type passes.
    fn plainInstance(self: *Lowerer, ty: TypeId) Error!void {
        if (self.instanceWritten()) return;
        switch (self.ctx.types.get(ty)) {
            .read_view, .write_view, .shared, .weak, .optional => |inner| return self.plainInstance(inner),
            .fallible => |inner| return self.plainInstance(inner.ok),
            .results => |rs| for (rs) |r| try self.plainInstance(r),
            .parameterized_nominal => |pn| {
                if (sema.isBuiltinGeneric(self.ctx, pn.sym) or rigBuiltin(self.ctx, pn.sym)) {
                    for (pn.args) |a| try self.plainInstance(a);
                    return;
                }
                var owners = false;
                for (pn.args) |a| {
                    if (try self.ownerArg(a)) owners = true else try self.plainInstanceArg(a);
                }
                if (owners and !try self.typeCopiesNoT(pn.sym)) return abstain("a generic type at an owner whose methods copy a `T`");
            },
            else => {},
        }
    }

    /// A type argument that owns and holds no view: a generic body's
    /// instance at it is correct when the body never copies a `T`.
    fn ownerArg(self: *Lowerer, t: TypeId) Error!bool {
        if (t == sema.type_invalid or self.ctx.types.get(t) == .ct_value) return false;
        if (self.kinds.generic and self.ctx.typeInfo(t).has_type_var) return false;
        const info = try self.kinds.of(t);
        return info.kind == .owning and !info.holds_views and info.unsupported == null and !self.holdsCallable(t);
    }

    /// Whether no method or `drop` body of a user generic type copies a
    /// value of a type parameter (`copiesNoT`).
    fn typeCopiesNoT(self: *Lowerer, r: sema.SymbolRef) Error!bool {
        const sym = sema.symbolAt(self.ctx, r).*;
        const m = if (self.ctx.owns(r)) self.module orelse return false else moduleById(r.module_id) orelse return false;
        if (m.ir == .nil) return false;
        for (ir.Module.decls(m.ir)) |d0| {
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            if (!d.isKind(.generic_struct) and !d.isKind(.generic_enum)) continue;
            const n = ir.get(d, .name);
            if (n != .src or n.src.pos != sym.decl_pos) continue;
            for (ir.rest(d, .members)) |mem0| {
                const mem = if (mem0.isKind(.@"pub")) ir.Pub.decl(mem0) else mem0;
                if (!mem.isKind(.fun) and !mem.isKind(.sub) and !mem.isKind(.drop_decl)) continue;
                if (ir.get(mem, .body) == .nil) continue;
                if (!try copiesNoT(self.a, .{ .module = m, .decl = mem, .owner = d })) return false;
            }
            return true;
        }
        return false;
    }

    /// A type argument of plain data. An instance at a `?String` is checked
    /// against whether the body stores a `T` where no loan may go (Core
    /// s9), which the oracle does not answer either.
    fn plainInstanceArg(self: *Lowerer, t: TypeId) Error!void {
        if (t == sema.type_invalid) return;
        // A generic body's own parameters: each instance of it is checked
        // where it is made.
        if (self.kinds.generic and self.ctx.typeInfo(t).has_type_var) return;
        if (self.ctx.types.get(t) == .ct_value) return;
        const info = try self.kinds.of(t);
        if (info.kind == .plain) return;
        if (info.holds_views and info.unsupported == null) return self.deferAbstain("a generic instance at an owner or a view");
        return abstain("a generic instance at an owner or a view");
    }

    /// Whether a type argument of call `e` that is no type parameter
    /// gives one of the callee's associated types a type that may hold a
    /// view (`itemOf`).
    fn itemMayView(self: *Lowerer, e: Sexp, type_args: []const TypeId) Error!bool {
        const gc = self.ctx.genericCallOf(e) orelse return false;
        for (gc.params, 0..) |p, i| {
            if (i >= type_args.len) break;
            const t = type_args[i];
            if (t == sema.type_invalid or self.ctx.typeInfo(t).has_type_var) continue;
            const home = sema.homeOf(self.ctx, p);
            for (home.symbols.items[p.sym].assoc) |a| {
                const of = home.symbols.items[a].assoc_of orelse continue;
                const item = (try self.itemOf(t, of)) orelse continue;
                if ((try self.kinds.of(item.ty)).holds_views) return true;
            }
        }
        return false;
    }

    /// A call that reaches an API's default at a type whose associated
    /// type may hold a view (`d.dflt()` of a `Dv: Dm` with `Item =
    /// ?String`, `sema.BodyReach`): a view instance for what the
    /// default's body holds of that type, checked as one (`viewFinding`),
    /// as a generic call's is.
    fn defaultCall(self: *Lowerer, e: Sexp) Error!void {
        if (self.instanceWritten()) return;
        const span = self.parser.span(e);
        for (self.ctx.body_reaches.items) |r| {
            if (r.site < span.start or r.site >= span.end or r.args.len != 1 or r.erase != null) continue;
            const fm = moduleById(r.fun.module) orelse continue;
            const c = apiDefaultAt(fm, r.fun.pos) orelse continue;
            const api_sym = fm.sema.symbolOf(ir.Api.name(c.owner)) orelse continue;
            const self_sym = (fm.sema.symbols.items[api_sym].type_params orelse continue)[0];
            if (fm.sema != self.ctx) continue;
            const views = for (self.ctx.symbols.items[self_sym].assoc) |a| {
                const of = self.ctx.symbols.items[a].assoc_of orelse continue;
                const item = (try self.itemOf(r.args[0], of)) orelse continue;
                if ((try self.kinds.of(item.ty)).holds_views) break true;
            } else false;
            if (!views) continue;
            switch (try viewFinding(self.a, c)) {
                .clean, .pending => {},
                .found => |x| {
                    if (self.f.early == null) self.view_found = true;
                    return self.found(x.rule, self.posOf(e), "at `{s}`, whose associated type may hold a view, the API's default breaks a rule ({s})", .{ try sema.formatTypeIn(self.ctx, self.a, r.recv), x.reason });
                },
                .unknown => try self.deferAbstain("an API default at a type whose associated type may hold a view"),
            }
        }
    }

    /// Give no accept, for `why`, and go on: a fault in the rest of the
    /// function still rejects it (`core.Func.unsure`). A form the core
    /// can't say is noted so wherever it can be read as a near one.
    fn unsure(self: *Lowerer, why: []const u8) void {
        if (self.f.unsure == null) self.f.unsure = why;
    }

    /// Abstain for `why`, or, in a function's own check, at its end
    /// (`may_defer`).
    fn deferAbstain(self: *Lowerer, why: []const u8) Error!void {
        if (!self.may_defer) return abstain(why);
        if (self.deferred == null) self.deferred = why;
    }

    /// A call of a generic function, checked by its signature at its
    /// type arguments (SPEC "Generic bodies"): each of plain data; or an
    /// owner that holds no view, where the body, and every generic body
    /// it calls at its own type parameters, never copies a value of a
    /// type parameter (so `!v.sort_with(less)` of a `List[String]`). In
    /// a generic body, a call at its own type parameters is that body's
    /// to answer for its instances (`t_calls`).
    fn genericCall(self: *Lowerer, e: Sexp, type_args: []const TypeId) Error!void {
        try self.standsForNoWrite(type_args, self.posOf(e));
        try self.boundFacts(e, type_args);
        try self.writeItems(e, type_args);
        if (self.instanceWritten()) return;
        // An owner whose associated type may hold a view (`M = Mv` with
        // `Item = ?String`) is a view instance for what the body holds of
        // that type: checked as one (`viewFinding`), and where that check
        // cannot answer, not answered here.
        if (try self.itemMayView(e, type_args)) if (self.calleeDecl(e)) |c| switch (try viewFinding(self.a, c)) {
            .clean, .pending => {},
            .found => |x| {
                if (self.f.early == null) self.view_found = true;
                return self.found(x.rule, self.posOf(e), "at this instance, whose type may hold a view, the body breaks a rule ({s})", .{x.reason});
            },
            .unknown => try self.deferAbstain("a generic instance whose associated type may hold a view"),
        };
        var owners = false;
        var own_params = false;
        for (type_args) |t| {
            if (t == sema.type_invalid or self.ctx.types.get(t) == .ct_value) continue;
            if (self.kinds.generic and self.ctx.typeInfo(t).has_type_var) {
                own_params = true;
                continue;
            }
            const info = try self.kinds.of(t);
            if (info.kind == .plain) continue;
            // A task, or a set of them, is an owner whose loans its type
            // does not show; the signature's types, read at a type
            // parameter as able to hold anything, carry them (Core s7).
            const task = sema.holdsCallLoans(self.ctx, t);
            if (info.kind != .owning or (info.holds_views and !task) or info.unsupported != null or self.holdsCallable(t)) {
                if (info.holds_views and info.unsupported == null) if (self.calleeDecl(e)) |c| try self.viewInstance(e, c);
                return self.deferAbstain("a generic instance at a view");
            }
            owners = true;
        }
        if (!owners and !own_params) return;
        const callee = self.calleeDecl(e) orelse {
            if (self.externCallee(e)) return;
            return abstain("a generic instance at an owner of an unusual callee");
        };
        // A call in code `$plain` narrowed, at narrowed parameters, runs
        // only in instances where they are plain data.
        if (own_params and !try self.argsNarrowed(type_args)) try self.t_calls.append(self.a, callee);
        if (owners and !try copiesNoT(self.a, callee)) return abstain("a generic instance at an owner whose body copies a `T`");
        if (owners) try self.itemInstance(e, callee, type_args);
    }

    /// Whether the instances this body makes are checked where they are
    /// written out (`instances_written`).
    fn instanceWritten(self: *const Lowerer) bool {
        return instances_written and !self.kinds.generic;
    }

    /// Whether every type argument that holds a type parameter holds only
    /// narrowed ones (`Kinds.allNarrowed`).
    fn argsNarrowed(self: *Lowerer, type_args: []const TypeId) Error!bool {
        for (type_args) |t| {
            if (t == sema.type_invalid or !self.ctx.typeInfo(t).has_type_var) continue;
            if (!try self.kinds.allNarrowed(t)) return false;
        }
        return true;
    }

    /// A call of a generic body at an owner whose associated type may
    /// view memory the owner holds (`S.Item = ?String` of `S = Buf`,
    /// which owns a String): a value of it views its base, so the body
    /// may not hold one past a change of the base (SPEC "Generic
    /// bodies"), which `itemFinding` checks. Reported at the call.
    fn itemInstance(self: *Lowerer, e: Sexp, callee: Callee, type_args: []const TypeId) Error!void {
        const cctx = callee.module.sema;
        const name = ir.get(callee.decl, .name);
        const fsym = cctx.symbolOf(name) orelse return;
        const f = switch (cctx.types.get(cctx.symbols.items[fsym].ty)) {
            .function => |f| f,
            else => return,
        };
        for (type_args, 0..) |base, i| {
            if (i >= f.ct_syms.len or f.ct_syms[i].sym == sema.symbol_invalid) continue;
            for (sema.symbolAt(cctx, f.ct_syms[i]).assoc) |assoc| {
                const finding = switch (try itemFinding(self.a, callee, assoc)) {
                    .clean, .pending => continue,
                    .unknown => return abstain("an instance of a body that passes its iterator on, or one the oracle does not lower"),
                    .found => |x| x,
                };
                const of = cctx.symbols.items[assoc].assoc_of.?;
                const item = (try self.itemOf(base, of)) orelse return abstain("an associated type the oracle does not read");
                if (!item.views_base) continue;
                return self.found(finding.rule, self.posOf(e), "the body holds an `{s}` past a change of its base, and at this instance it may view memory the base owns ({s})", .{ cctx.symbols.items[assoc].name, finding.reason });
            }
        }
    }

    /// Method `mname` of a user generic type at `recv_ty`, a type
    /// argument of which may hold a view (`viewInstance`); null for any
    /// other.
    fn viewMethod(self: *Lowerer, recv_ty: TypeId, mname: []const u8) Error!?Callee {
        const pn = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
            .parameterized_nominal => |pn| pn,
            else => return null,
        };
        if (sema.isBuiltinGeneric(self.ctx, pn.sym) or rigBuiltin(self.ctx, pn.sym)) return null;
        const views = for (pn.args) |t| {
            if (t == sema.type_invalid or self.ctx.types.get(t) == .ct_value) continue;
            const info = try self.kinds.of(t);
            if (info.holds_views and info.unsupported == null) break true;
        } else false;
        if (!views) return null;
        const sym = sema.symbolAt(self.ctx, pn.sym).*;
        const m = if (self.ctx.owns(pn.sym)) self.module orelse return null else moduleById(pn.sym.module_id) orelse return null;
        if (m.ir == .nil) return null;
        for (ir.Module.decls(m.ir)) |d0| {
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            if (!d.isKind(.generic_struct) and !d.isKind(.generic_enum)) continue;
            const n = ir.get(d, .name);
            if (n != .src or n.src.pos != sym.decl_pos) continue;
            for (ir.rest(d, .members)) |mem0| {
                const mem = if (mem0.isKind(.@"pub")) ir.Pub.decl(mem0) else mem0;
                if (!mem.isKind(.fun) and !mem.isKind(.sub)) continue;
                if (ir.get(mem, .body) == .nil) continue;
                const mn = ir.get(mem, .name);
                if (mn != .src or !std.mem.eql(u8, leafText(mn, m.source), mname)) continue;
                return .{ .module = m, .decl = mem, .owner = d };
            }
            return null;
        }
        return null;
    }

    /// A call of generic body `callee` at type arguments that may hold
    /// views: a broken rule the body's check as such an instance finds
    /// (`viewFinding`) is reported at the call.
    fn viewInstance(self: *Lowerer, e: Sexp, callee: Callee) Error!void {
        switch (try viewFinding(self.a, callee)) {
            .found => |x| {
                if (self.f.early == null) self.view_found = true;
                return self.found(x.rule, self.posOf(e), "at this instance, whose type may hold a view, the body breaks a rule ({s})", .{x.reason});
            },
            else => {},
        }
    }

    /// What an instance whose base is `base` (in this module's types)
    /// gives the associated type `of`, and whether a value of it may view
    /// memory the base owns (Core s7, `Reach.owns`). An iterator's item
    /// is what its `next` gives; a `next` whose `from` names only paths
    /// of self declared as read views gives items that view what it only
    /// views. An API's, what the conformance in this module gives. Null
    /// where neither is read.
    fn itemOf(self: *Lowerer, base: TypeId, of: sema.AssocOf) Error!?struct { ty: TypeId, views_base: bool } {
        var reach: kinds.Reach = .{ .a = self.a };
        switch (of.api) {
            .iter => {
                const decl = sema.nominalDecl(self.ctx, base) orelse return null;
                if (decl.ctx != self.ctx) return null;
                const next = for (decl.symbol().fields orelse &.{}) |fd| {
                    if (fd.is_method and std.mem.eql(u8, fd.name, "next")) break fd;
                } else return null;
                const ft = self.ctx.types.get(next.ty);
                if (ft != .function) return null;
                const item = switch (self.ctx.types.get(ft.function.returns)) {
                    .optional => |o| o,
                    else => return null,
                };
                const paths = try declaredPaths(self.a, self.ctx, next.decl_pos);
                const through = paths.len > 0 and for (paths) |fp| {
                    if (!fp.through_view) break false;
                } else true;
                return .{ .ty = item, .views_base = !through and try reach.owns(self.ctx, base, item) };
            },
            .user => |u| {
                for (self.ctx.conformances.items) |c| {
                    if (c.ty != base or !(c.api.eql(u.api) or c.api.eql(u.via))) continue;
                    for (c.assoc) |b| if (b.api.eql(u.api) and std.mem.eql(u8, b.name, of.name)) {
                        return .{ .ty = b.ty, .views_base = try reach.owns(self.ctx, base, b.ty) };
                    };
                }
                return null;
            },
        }
    }

    /// What associated type `x` of module `home` is where its base is
    /// `base`: as an instance recorded it, or by the conformance; null
    /// where neither says.
    fn itemAt(self: *Lowerer, home: *const sema.SemContext, x: sema.SymbolId, base: TypeId) Error!?TypeId {
        if (self.ctx.program_types.assoc_at.get(.{ .assoc = home.ref(x), .base = base })) |t| return t;
        const item = try self.itemOf(base, home.symbols.items[x].assoc_of orelse return null);
        return if (item) |i| i.ty else null;
    }

    /// The marker facts a call's bounds name, computed here from each
    /// concrete type argument (docs/design/apis.md, Stage 2): `Copy`
    /// copies, and `Owned` carries no loan.
    fn boundFacts(self: *Lowerer, e: Sexp, type_args: []const TypeId) Error!void {
        const callee = self.ctx.calleeOf(e);
        const sym_id = (if (callee.isKind(.member)) self.ctx.symbolOf(ir.Member.name(callee)) else self.ctx.symbolOf(callee)) orelse return;
        const f = switch (self.ctx.types.get(self.ctx.symbols.items[sym_id].ty)) {
            .function => |f| f,
            else => return,
        };
        for (type_args, 0..) |t, i| {
            if (i >= f.ct_syms.len or f.ct_syms[i].sym == sema.symbol_invalid) continue;
            if (t == sema.type_invalid or self.ctx.typeInfo(t).has_type_var) continue;
            try self.itemFacts(e, f.ct_syms[i], t);
            const bounds = kinds.statedBounds(self.ctx, f.ct_syms[i]).unionWith(try self.askedBySignature(self.ctx, f, f.ct_syms[i]));
            try self.boundFact(e, bounds, t);
        }
    }

    /// The same for a call of method `mname` of `recv`, an instance of the
    /// type `decl`: the bounds the method has for the type's parameters
    /// (`fun Bag[T: Copy].out`).
    fn ownerBoundFacts(self: *Lowerer, e: Sexp, decl: sema.NominalDecl, mname: []const u8, recv: TypeId) Error!void {
        const own = for (decl.symbol().fields orelse &.{}) |f| {
            if (f.is_method and std.mem.eql(u8, f.name, mname)) break f.own.params;
        } else return;
        if (own.len == 0) return;
        const args = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv))) {
            .parameterized_nominal => |pn| pn.args,
            else => return abstain("a method under bounds, of an unusual type"),
        };
        for (own, 0..) |p, i| {
            if (i >= args.len or args[i] == sema.type_invalid or self.ctx.typeInfo(args[i]).has_type_var) continue;
            try self.boundFact(e, kinds.statedBounds(decl.ctx, decl.ctx.ref(p)), args[i]);
            try self.itemFacts(e, decl.ctx.ref(p), args[i]);
        }
    }

    /// Type argument `t` of call `e` is what `bounds` name.
    fn boundFact(self: *Lowerer, e: Sexp, bounds: sema.Apis, t: TypeId) Error!void {
        if (bounds.count() == 0) return;
        const info = try self.kinds.of(t);
        if (info.unsupported != null) return abstain("a bound at an unusual type");
        // A function copies.
        if (self.ctx.types.get(t) == .function) return;
        if (bounds.contains(.Copy) and !info.kind.copies()) return self.found(.C2, self.posOf(e), "a type argument that does not copy, for a parameter bounded `Copy`", .{});
        if (bounds.contains(.Owned) and info.holds_views) return self.found(.C8, self.posOf(e), "a type argument that may carry a loan, for a parameter bounded `Owned`", .{});
    }

    /// A call at a type whose associated type is a write view (`M = X`
    /// with `Item = !String`): its body stores no value of that type.
    fn writeItems(self: *Lowerer, e: Sexp, type_args: []const TypeId) Error!void {
        const gc = self.ctx.genericCallOf(e) orelse return;
        var writes: std.ArrayList(kinds.Held.Var) = .empty;
        for (gc.params, 0..) |p, i| {
            if (i < type_args.len and type_args[i] != sema.type_invalid) try self.addWriteItems(.{ .root = p }, p, type_args[i], &writes);
        }
        if (writes.items.len == 0) return;
        const c = self.calleeDecl(e) orelse return self.deferAbstain("a generic instance whose associated type is a write view");
        switch (try writeFinding(self.a, c, writes.items)) {
            .clean, .pending => {},
            .found => |x| return self.found(x.rule, self.posOf(e), "at this instance, whose associated type is a write view, the body breaks a rule ({s})", .{x.reason}),
            .unknown => try self.deferAbstain("a generic instance whose associated type is a write view"),
        }
    }

    /// Add to `out` each associated type `at`, the symbol `v` names, leads
    /// to that is a write view where `at` is `base`.
    fn addWriteItems(self: *Lowerer, v: kinds.Held.Var, at: sema.SymbolRef, base: TypeId, out: *std.ArrayList(kinds.Held.Var)) Error!void {
        const home = sema.homeOf(self.ctx, at);
        for (home.symbols.items[at.sym].assoc) |x| {
            const t = try self.itemAt(home, x, base) orelse continue;
            const of = home.symbols.items[x].assoc_of orelse continue;
            const item: kinds.Held.Var = .{ .root = v.root, .path = try std.mem.concat(self.a, kinds.Held.Step, &.{ v.path, &.{.{ .api = of.api, .name = of.name }} }) };
            if (self.wantsWriteView(t)) try out.append(self.a, item);
            try self.addWriteItems(item, home.ref(x), t, out);
        }
    }

    /// Whether a parameter of what `e` calls, declared `pt` in `ctx`, is an
    /// associated type (`x: M.Item`, `x: M.Item?`) that is a write view at
    /// this call: of a type parameter the call gives, or of one of `recv`,
    /// the type it is called on.
    fn itemIsWriteView(self: *Lowerer, e: Sexp, recv: ?TypeId, ctx: *const sema.SemContext, pt: TypeId) Error!bool {
        const at = switch (ctx.types.get(pt)) {
            .type_var => |v| v,
            .optional => |inner| return self.itemIsWriteView(e, recv, ctx, inner),
            .fallible => |f| return self.itemIsWriteView(e, recv, ctx, f.ok),
            else => return false,
        };
        if (sema.symbolAt(self.ctx, at).assoc_of == null) return false;
        if (self.ctx.genericCallOf(e)) |gc| for (gc.params, 0..) |p, i| {
            if (i < gc.type_args.len and gc.type_args[i] != sema.type_invalid and try self.writeItemAt(p, gc.type_args[i], at)) return true;
        };
        const on = sema.unwrapViews(self.ctx, recv orelse return false);
        switch (self.ctx.types.get(on)) {
            .parameterized_nominal => |pn| for (sema.paramRefs(self.ctx, pn.sym), 0..) |p, i| {
                if (i < pn.args.len and try self.writeItemAt(p, pn.args[i], at)) return true;
            },
            else => {},
        }
        return false;
    }

    /// Whether `at` is an associated type `from` leads to, a write view
    /// where `from` is `base`.
    fn writeItemAt(self: *Lowerer, from: sema.SymbolRef, base: TypeId, at: sema.SymbolRef) Error!bool {
        const home = sema.homeOf(self.ctx, from);
        for (home.symbols.items[from.sym].assoc) |x| {
            const t = try self.itemAt(home, x, base) orelse continue;
            if (home.ref(x) == at) return self.wantsWriteView(t);
            if (try self.writeItemAt(home.ref(x), t, at)) return true;
        }
        return false;
    }

    /// The marker facts a call's bounds name of the associated types of
    /// parameter `p`, `base` here (`M.Item: Clone`), and of those of each.
    fn itemFacts(self: *Lowerer, e: Sexp, p: sema.SymbolRef, base: TypeId) Error!void {
        const home = sema.homeOf(self.ctx, p);
        for (home.symbols.items[p.sym].assoc) |x| {
            const t = try self.itemAt(home, x, base) orelse continue;
            const bounds = sema.implied(home.symbols.items[x].apis);
            const info = try self.kinds.of(t);
            const name = home.symbols.items[x].name;
            if (self.ctx.types.get(t) != .function) {
                if (bounds.contains(.Copy) and !info.kind.copies()) return self.found(.C2, self.posOf(e), "an associated type `{s}` that does not copy, bounded `Copy`", .{name});
                if (bounds.contains(.Clone) and (info.kind == .write_view or info.holds_writes)) return self.found(.C2, self.posOf(e), "an associated type `{s}` that is a write view, which has one holder (Core s2), bounded `Clone`", .{name});
                if (bounds.contains(.Owned) and info.holds_views) return self.found(.C8, self.posOf(e), "an associated type `{s}` that may carry a loan, bounded `Owned`", .{name});
            }
            try self.itemFacts(e, home.ref(x), t);
        }
    }

    /// Whether a call's callee is a function written in Zig (`extern
    /// zig`), which has no body here: its signature is its contract.
    fn externCallee(self: *Lowerer, e: Sexp) bool {
        const callee = self.ctx.calleeOf(e);
        const m, const pos = if (callee == .src) blk: {
            const sym = self.ctx.symbols.items[self.ctx.symbolOf(callee) orelse return false];
            if (!sema.isAlias(sym)) break :blk .{ self.module orelse return false, sym.decl_pos };
            const fm = moduleById(sym.from.module_id) orelse return false;
            break :blk .{ fm, fm.sema.symbols.items[sym.from.sym].decl_pos };
        } else blk: {
            if (!callee.isKind(.member) or ir.Member.object(callee) != .src) return false;
            const mid = self.ctx.module_refs.get(self.ctx.symbolOf(ir.Member.object(callee)) orelse return false) orelse return false;
            const fm = moduleById(mid) orelse return false;
            const id = fm.sema.lookupInScopeOnly(sema.module_scope, leafText(ir.Member.name(callee), self.src)) orelse return false;
            break :blk .{ fm, fm.sema.symbols.items[id].decl_pos };
        };
        const d = findFun(m.ir, pos) orelse return false;
        return d.isKind(.extern_fun) or d.isKind(.extern_sub);
    }

    /// The body of the method a call's callee names: of a value, or of a
    /// type by its name (`Bag.first(?b)`, a prelude method's hidden owner);
    /// null for the compiler's own, and for one an API's name reaches.
    fn methodDecl(self: *Lowerer, e: Sexp, callee: Sexp) ?Callee {
        if (self.ctx.dispatchOf(e)) |d| if (d.viaApi()) return null;
        const obj = ir.Member.object(callee);
        const name = leafText(ir.Member.name(callee), self.src);
        const ctx, const fields = if (obj.isKind(.member) and self.ctx.typeOf(obj) == null) blk: {
            if (ir.Member.object(obj) != .src) return null;
            const mid = self.ctx.module_refs.get(self.ctx.symbolOf(ir.Member.object(obj)) orelse return null) orelse return null;
            const fm = moduleById(mid) orelse return null;
            const id = fm.sema.lookupInScopeOnly(sema.module_scope, leafText(ir.Member.name(obj), self.src)) orelse return null;
            break :blk .{ @as(*const sema.SemContext, fm.sema), fm.sema.symbols.items[id].fields orelse return null };
        } else blk: {
            if (self.ctx.typeOf(obj) == null and self.ctx.instanceOf(obj) == null) {
                const id = self.ctx.symbolOf(obj) orelse return null;
                break :blk .{ self.ctx, self.ctx.symbols.items[id].fields orelse return null };
            }
            const ty = if (self.ctx.instanceOf(obj)) |x| switch (x) {
                .type => |t| t,
                .function => return null,
            } else sema.unwrapViews(self.ctx, self.ctx.typeOf(obj).?);
            const d = sema.nominalDecl(self.ctx, ty) orelse return null;
            break :blk .{ homeOf(d.ctx, d.symbol()), d.symbol().fields orelse return null };
        };
        const pos = for (fields) |f| {
            if (f.is_method and !f.is_drop_method and std.mem.eql(u8, f.name, name)) break f.decl_pos;
        } else return null;
        const m = for (program_modules) |*m| {
            if (m.sema == ctx) break m;
        } else return null;
        if (m.ir == .nil or pos == sema.builtin_decl_pos) return null;
        for (ir.Module.decls(m.ir)) |d0| {
            const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
            switch (d.kind() orelse continue) {
                .@"struct", .@"enum", .generic_struct, .generic_enum => {},
                else => continue,
            }
            for (ir.rest(d, .members)) |c0| {
                const c = if (c0.isKind(.@"pub")) ir.Pub.decl(c0) else c0;
                if (!c.isKind(.fun) and !c.isKind(.sub)) continue;
                const n = ir.get(c, .name);
                if (n != .src or n.src.pos != pos or ir.get(c, .body) == .nil) continue;
                return .{ .module = m, .decl = c, .owner = if (d.isKind(.generic_struct) or d.isKind(.generic_enum)) d else .nil };
            }
        }
        return null;
    }

    /// The declaration a call's callee names: a function of this module,
    /// or of a module it uses.
    fn calleeDecl(self: *Lowerer, e: Sexp) ?Callee {
        const m = self.module orelse return null;
        const callee = self.ctx.calleeOf(e);
        if (callee == .src) {
            const sym_id = self.ctx.symbolOf(callee) orelse return null;
            const sym = self.ctx.symbols.items[sym_id];
            if (sym.kind != .function) return null;
            if (sema.isAlias(sym)) {
                const fm = moduleById(sym.from.module_id) orelse return null;
                const fsym = fm.sema.symbols.items[sym.from.sym];
                return findDecl(fm, fsym.name, fsym.decl_pos);
            }
            return findDecl(m, sym.name, sym.decl_pos);
        }
        if (!callee.isKind(.member)) return null;
        const obj = ir.Member.object(callee);
        const obj_sym = if (obj == .src) self.ctx.symbolOf(obj) else null;
        const mid = self.ctx.module_refs.get(obj_sym orelse return self.methodDecl(e, callee)) orelse return self.methodDecl(e, callee);
        const fm = moduleById(mid) orelse return null;
        return findDecl(fm, leafText(ir.Member.name(callee), self.src), null);
    }

    /// The `from` clause of `module.f` named by callee `callee`.
    fn staticFrom(self: *Lowerer, callee: Sexp) ?u64 {
        const obj = ir.Member.object(callee);
        if (obj.isKind(.member)) return self.preludeFrom(obj, leafText(ir.Member.name(callee), self.src));
        if (obj != .src) return null;
        const obj_sym = self.ctx.symbolOf(obj) orelse return null;
        const mid = self.ctx.module_refs.get(obj_sym) orelse return null;
        const fm = moduleById(mid) orelse return null;
        const name = leafText(ir.Member.name(callee), self.src);
        const id = fm.sema.lookupInScopeOnly(sema.module_scope, name) orelse return null;
        return declaredFrom(fm.sema, fm.sema.symbols.items[id].decl_pos);
    }

    /// The `from` clause of a prelude method of a built-in type, which a
    /// call `s.split_once(sep)` names, once rewritten, as a function of
    /// the prelude's hidden object, `prelude.__rig_String.split_once(s,
    /// sep)` (`owner`): self is its first parameter.
    fn preludeFrom(self: *Lowerer, owner: Sexp, name: []const u8) ?u64 {
        const mod = ir.Member.object(owner);
        const hidden = ir.Member.name(owner);
        if (mod != .src or hidden != .src) return null;
        if (lib.rig.BuiltinOwner.ofHidden(leafText(hidden, self.src)) == null) return null;
        const mod_sym = self.ctx.symbolOf(mod) orelse return null;
        const mid = self.ctx.module_refs.get(mod_sym) orelse return null;
        const fm = moduleById(mid) orelse return null;
        const id = fm.sema.lookupInScopeOnly(sema.module_scope, leafText(hidden, self.src)) orelse return null;
        for (fm.sema.symbols.items[id].fields orelse &.{}) |f| {
            if (f.is_method and std.mem.eql(u8, f.name, name)) return declaredFrom(fm.sema, f.decl_pos);
        }
        return null;
    }

    /// The `keeps` clause of the function a static call `m.f(...)` or
    /// `T.f(...)` calls (`declaredKeeps`), null when not found.
    fn staticKeeps(self: *Lowerer, callee: Sexp) ?u64 {
        const obj = ir.Member.object(callee);
        if (obj != .src) return null;
        const obj_sym = self.ctx.symbolOf(obj) orelse return null;
        const name = leafText(ir.Member.name(callee), self.src);
        if (self.ctx.module_refs.get(obj_sym)) |mid| {
            const fm = moduleById(mid) orelse return null;
            const id = fm.sema.lookupInScopeOnly(sema.module_scope, name) orelse return null;
            return declaredKeeps(fm.sema, fm.sema.symbols.items[id].decl_pos);
        }
        const sym = self.ctx.symbols.items[obj_sym];
        for (sym.fields orelse &.{}) |f| {
            if (f.is_method and std.mem.eql(u8, f.name, name)) return declaredKeeps(self.ctx, f.decl_pos);
        }
        return null;
    }

    /// Whether a value of `ty` is a Cell or Signal, or a view or handle
    /// of one.
    fn isCell(self: *Lowerer, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .read_view, .write_view, .shared => |inner| self.isCell(inner),
            .parameterized_nominal => |pn| pn.sym == self.ctx.builtins.cell or pn.sym == self.ctx.builtins.signal,
            else => false,
        };
    }

    /// Whether what a built-in's method stores in a value of `ty` stays
    /// where every handle reaches it: a Cell's, a Signal's, a channel's.
    fn sharedHome(self: *Lowerer, ty: TypeId) bool {
        return self.isCell(ty) or sema.chanOfHandle(self.ctx, ty) != null;
    }

    const MethodParams = struct {
        ctx: *const sema.SemContext,
        params: []const TypeId,
        /// The method's signature, its receiver first.
        full: sema.FunctionType = undefined,
        /// A built-in generic's method, which keeps what it is handed.
        builtin: bool = true,
        /// Where its name is declared, in `home`'s module.
        decl_pos: u32 = 0,
        /// The context of the module that declares it (`homeOf`), when
        /// not `ctx`'s.
        home: ?*const sema.SemContext = null,
        /// A method called on a value of a type parameter, which each
        /// instance gives: its signature is the call's, with no `from` or
        /// `keeps` (SPEC "Generic bodies").
        type_param: bool = false,
        /// An arm of `task.select` (`selectArm`), whose sigil sema reads
        /// as the arm's own: its self is viewed as its mode says.
        arm: bool = false,
    };

    /// A Map's or HashMap's `update` and `retain` call their function
    /// value with a view of each key the Map owns beside a write view of
    /// the key's value, and its `ensure_with` keeps as the value what its
    /// function value gives when passed a view of the key (SPEC "Generic
    /// bodies"). At an instance whose value type may keep that view, the
    /// Map would hold a view of itself (Core §5): rejected at the call.
    fn entryViews(self: *Lowerer, callee: Sexp, recv_ty: TypeId, fp: MethodParams) Error!void {
        const pn = switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
            .parameterized_nominal => |pn| pn,
            else => return,
        };
        if (!rigBuiltin(self.ctx, pn.sym)) return;
        const sym = sema.symbolAt(self.ctx, pn.sym).*;
        if (!std.mem.eql(u8, sym.name, "Map") and !std.mem.eql(u8, sym.name, "HashMap")) return;
        const name = leafText(ir.Member.name(callee), self.src);
        const views = std.mem.eql(u8, name, "update") or std.mem.eql(u8, name, "retain");
        if (!views and !std.mem.eql(u8, name, "ensure_with")) return;
        // At a generic body's own parameters, each instance answers.
        for (pn.args) |arg| if (self.ctx.typeInfo(arg).has_type_var) return;
        // The type's parameters as the signature's context names them.
        if (fp.ctx != self.ctx and fp.ctx != sema.homeOf(self.ctx, pn.sym)) return;
        const tps = sema.paramRefs(self.ctx, pn.sym);
        if (sym.type_params == null) return;
        for (fp.full.params) |pt| {
            const f = fnTypeIn(fp.ctx, pt) orelse continue;
            var reach: kinds.Reach = .{ .a = self.a };
            const keeps = if (views) f.params.len > 1 and try reach.storesAt(fp.ctx, f.params, 0, tps, self.ctx, pn.args) else switch (fp.ctx.types.get(f.returns)) {
                .type_var => |v| for (tps, 0..) |tp, i| {
                    if (tp == v and i < pn.args.len) break (try self.kinds.of(pn.args[i])).holds_views;
                } else false,
                else => false,
            };
            if (keeps) return self.found(.C9, self.posOf(callee), "`{s}` gives a function value a view of a key it owns, which a value of `{s}` may keep (SPEC \"Generic bodies\")", .{ name, try sema.formatTypeIn(self.ctx, self.a, recv_ty) });
        }
    }

    /// A callee's declared signature (`receiver`: a method's, called on
    /// a value, whose receiver is its first parameter).
    const Sig = struct {
        ctx: *const sema.SemContext,
        f: sema.FunctionType,
        receiver: bool = false,
        /// What its `from` clause names (Core s7), when it writes one: a
        /// bit per parameter, a method's receiver first.
        from: ?u64 = null,
        /// What its `keeps` clause names (Core s7), a bit per parameter
        /// as `from`; null for a function called as a value, which keeps
        /// what its type could hold.
        keeps: ?u64 = null,
        /// The paths of self its `from` names (`declaredPaths`).
        paths: []const FromPath = &.{},

        /// Its parameters as an API declares them, for a call through the
        /// API, whose `f` has the instance's types: an `x: Item` is no
        /// view parameter where `Item` is a `?String`.
        declared: ?struct { ctx: *const sema.SemContext, params: []const TypeId } = null,

        /// Whether a call may keep parameter `i` where its type fits: a
        /// view one only where `keeps` names it.
        fn kept(self: Sig, i: usize) bool {
            const k = self.keeps orelse return true;
            const is_view = if (self.declared) |d| i < d.params.len and viewParamType(d.ctx, d.params[i]) else viewParamType(self.ctx, self.f.params[i]);
            if (!is_view) return true;
            return i < 64 and k & (@as(u64, 1) << @intCast(i)) != 0;
        }
    };

    /// How a method takes its receiver, and its other parameters' types.
    fn method(self: *Lowerer, call_node: Sexp, callee: Sexp) Error!struct { sema.SelfMode, ?MethodParams } {
        const obj = ir.Member.object(callee);
        const mname = leafText(ir.Member.name(callee), self.src);
        // A call through an API (a bound, or the API a type provides): the
        // API's declaration, which the call's dispatch names, never the
        // instance's method, which may keep and view less.
        if (self.apiMethodOf(call_node)) |am| {
            const ft = am.ctx.types.get(am.field.ty);
            if (ft != .function or ft.function.params.len == 0) return abstain("an API's method, untyped");
            return .{ am.field.self_mode, .{ .ctx = am.ctx, .params = ft.function.params[1..], .full = ft.function, .builtin = false, .decl_pos = am.field.decl_pos } };
        }
        if (self.ctx.elemCallOf(callee)) |ec| {
            // `copy_from`, `fill`, `swap`, `write`, and `push[T, e]` change the elements
            // of their self; every other such method reads it as a value,
            // `sum` and `prefetch` reading its elements.
            return .{ switch (ec.op) {
                .copy_from, .fill, .swap, .write, .push_bytes => .write,
                .read, .bit_not, .leading_zeros, .trailing_zeros, .count_ones, .swap_bytes, .abs, .floor, .ceil, .trunc, .pow, .from_bits, .wrap, .from_int, .from_text, .nan, .inf, .fraction, .exponent, .splat, .bits, .first, .lanes, .any, .all, .array, .with, .select, .lookup, .lag, .hash, .order, .total_order, .sum, .prefetch => .read,
            }, null };
        }
        // `x.is_empty()` of a text, a List, an array, or a slice is
        // `x.len == 0`: it reads its receiver, and gives a `Bool`.
        if (self.ctx.builtinCallOf(callee)) |b| if (b == .is_empty) return .{ .read, null };
        if (self.ctx.stringCallOf(callee)) |tc| {
            _ = tc;
            return .{ .write, null };
        }
        const inner_obj = if (obj.isKind(.read) or obj.isKind(.write) or obj.isKind(.move)) ir.get(obj, .operand) else obj;
        var recv_ty = try self.typeOf(inner_obj);
        // A method on a value of a type parameter: the sigil says how it
        // takes self, and the call's own type its parameters.
        if (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty)) == .type_var) {
            const ft = self.ctx.types.get(self.ctx.typeOf(callee) orelse return abstain("a method of a type parameter, untyped"));
            if (ft != .function or ft.function.params.len == 0) return abstain("a method of a type parameter, untyped");
            const mode: sema.SelfMode = if (obj.isKind(.write)) .write else if (obj.isKind(.move)) .value else .read;
            return .{ mode, .{ .ctx = self.ctx, .params = ft.function.params[1..], .full = ft.function, .builtin = false, .type_param = true } };
        }
        self.plainInstance(recv_ty) catch |err| {
            if (err == error.Abstain) if (try self.viewMethod(recv_ty, mname)) |c| try self.viewInstance(call_node, c);
            return err;
        };
        if (self.deferred != null) if (try self.viewMethod(recv_ty, mname)) |c| try self.viewInstance(call_node, c);
        if (try self.selectArm(call_node, recv_ty, mname)) |arm| return arm;
        // `>ts` takes a set of tasks, as `>t` takes a task, and gives what
        // its tasks gave (SPEC "Sets of tasks"): a built-in's result,
        // carrying what the set held that its type could hold.
        if (sema.isTaskSet(self.ctx, sema.unwrapViews(self.ctx, recv_ty)) and std.mem.eql(u8, mname, "wait")) {
            const full: sema.FunctionType = .{ .params = try self.a.dupe(TypeId, &.{recv_ty}), .returns = try self.typeOf(call_node), .is_sub = false };
            return .{ .value, .{ .ctx = self.ctx, .params = &.{}, .full = full } };
        }
        // A method of what a handle holds reads it through the handle
        // (Core s8).
        switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
            .shared => |inner| {
                recv_ty = inner;
                // A method of an actor's value, called through its handle,
                // is a message (SPEC "Actors"): the method `T` declares.
                if (sema.actorValue(self.ctx, inner)) |held| {
                    const d = sema.nominalDecl(self.ctx, held) orelse return abstain("an actor of an unusual type");
                    const m = try self.methodOf(d, mname) orelse return abstain("an actor's method not found");
                    if (m[0] == .value) return abstain("a method that consumes its self, through an actor's handle");
                    return m;
                }
            },
            // A weak handle has no methods: `*w` upgrades it (Core s8).
            .weak => return abstain("a method of a weak handle"),
            else => {},
        }
        const decl = sema.nominalDecl(self.ctx, recv_ty) orelse {
            // A built-in method of an array, slice, or `?String`: it writes
            // its receiver only where `!` says so.
            return switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
                .array, .slice, .string_view => .{ if (obj.isKind(.write)) .write else .read, null },
                else => abstain("a method of an unusual type"),
            };
        };
        try self.ownerBoundFacts(call_node, decl, mname, recv_ty);
        if (try self.methodOf(decl, mname)) |found_method| return found_method;
        // A method of what a box holds, reached through the box.
        if (sema.boxedNominal(self.ctx, recv_ty)) |boxed| {
            if (sema.nominalDecl(self.ctx, boxed)) |inner_decl| {
                try self.ownerBoundFacts(call_node, inner_decl, mname, boxed);
                if (try self.methodOf(inner_decl, mname)) |found_method| return found_method;
            }
        }
        // A `Cell[List[T]]` answers its List's members, each marked as the
        // List's own are (SPEC "Cell").
        switch (self.ctx.types.get(sema.unwrapViews(self.ctx, recv_ty))) {
            .parameterized_nominal => |pn| if (pn.sym == self.ctx.builtins.cell and pn.args.len == 1) {
                if (sema.nominalDecl(self.ctx, pn.args[0])) |held| if (self.ctx.ref(held.sym) == self.ctx.builtins.list) {
                    if (try self.methodOf(held, mname)) |found_method| return found_method;
                };
            },
            else => {},
        }
        return abstain("a method reached through a handle");
    }

    /// The function of generic type instance `ty` the call `e` names
    /// through it (`Bag[String].first(?b)`): the type is checked as a
    /// method's receiver is, and its declaration says what the function
    /// takes, keeps and views. Null for one without a declaration.
    fn instanceFn(self: *Lowerer, e: Sexp, callee: Sexp, ty: TypeId) Error!?MethodParams {
        const name = leafText(ir.Member.name(callee), self.src);
        self.plainInstance(ty) catch |err| {
            if (err == error.Abstain) if (try self.viewMethod(ty, name)) |c| try self.viewInstance(e, c);
            return err;
        };
        if (self.deferred != null) if (try self.viewMethod(ty, name)) |c| try self.viewInstance(e, c);
        const decl = sema.nominalDecl(self.ctx, ty) orelse return null;
        for (decl.symbol().fields orelse &.{}) |f| {
            if (!f.is_method or f.is_drop_method or !std.mem.eql(u8, f.name, name)) continue;
            const ft = decl.ctx.types.get(f.ty);
            if (ft != .function) return abstain("an unusual method");
            const fp: MethodParams = .{ .ctx = decl.ctx, .params = ft.function.params, .full = ft.function, .builtin = decl.symbol().decl_pos == sema.builtin_decl_pos, .decl_pos = f.decl_pos, .home = homeOf(decl.ctx, decl.symbol()) };
            if (f.self_mode != .none) try self.entryViews(callee, ty, fp);
            return fp;
        }
        return null;
    }

    /// What a method of a table behind a Map, Set, HashMap or HashSet
    /// keeps of its arguments and views, which its Zig says and no Rig
    /// declaration does; null for every other method. Read in
    /// src/ordered.zig and src/unordered.zig, each function by its name:
    /// the key a lookup is asked with is hashed and compared, and neither
    /// kept nor returned, whether it is found or not.
    ///
    /// - `find` gives an index; `get` and `edit` view the entry's value in
    ///   the table.
    /// - `take` gives back the value the table held (a set's: the key it
    ///   held, not the one asked with).
    /// - The unordered `ensure` views the entry's value, which is `v` when
    ///   the key is new; it only writes the count to `len`.
    fn tableSig(self: *const Lowerer, recv_ty: TypeId, fp: MethodParams, name: []const u8) ?Sig {
        const decl = sema.nominalDecl(self.ctx, recv_ty) orelse return null;
        if (!fp.builtin) return null;
        const table = for ([_][]const u8{ "OrderedMap", "OrderedSet", "UnorderedMap", "UnorderedSet" }) |n| {
            if (std.mem.eql(u8, n, decl.symbol().name)) break true;
        } else false;
        if (!table) return null;
        for ([_][]const u8{ "find", "get", "edit", "take" }) |n| {
            if (std.mem.eql(u8, n, name)) return .{ .ctx = fp.ctx, .f = fp.full, .receiver = true, .from = 0b1, .keeps = 0 };
        }
        // Self, the key and the value; not `len`.
        if (std.mem.eql(u8, name, "ensure")) return .{ .ctx = fp.ctx, .f = fp.full, .receiver = true, .from = 0b111, .keeps = 0 };
        return null;
    }

    /// An arm of `task.select` (SPEC "Channels"), which the select makes
    /// before it waits: `!ch.on_recv()`, `!ch.on_send(<v)`, which takes
    /// `v`, and `?t.on_end()`. The select commits one arm alone, which
    /// changes its channel there, so until then each arm only holds the
    /// handle or task it names: it puts a read loan on that place. The
    /// arm carries what it was given and given views of, so each stays
    /// viewed and taken until the select, which reads its arms, returns.
    /// A receive or send arm's mode is `.write`: the change it commits
    /// needs a handle the task holds, so one seen through a read view is
    /// C10 where the call lowers its self. Null for any other method.
    fn selectArm(self: *Lowerer, call_node: Sexp, recv_ty: TypeId, mname: []const u8) Error!?struct { sema.SelfMode, ?MethodParams } {
        const held = sema.unwrapViews(self.ctx, recv_ty);
        const mode: sema.SelfMode = if (std.mem.eql(u8, mname, "on_end") and sema.isTask(self.ctx, held))
            .read
        else if ((std.mem.eql(u8, mname, "on_recv") or std.mem.eql(u8, mname, "on_send")) and sema.chanOfHandle(self.ctx, recv_ty) != null)
            .write
        else
            return null;
        const args = ir.Call.args(call_node);
        const params = try self.a.alloc(TypeId, args.len);
        for (args, params) |arg, *p| p.* = try self.typeOf(if (arg.isKind(.kwarg)) ir.Kwarg.value(arg) else arg);
        const full: sema.FunctionType = .{ .params = try std.mem.concat(self.a, TypeId, &.{ &.{recv_ty}, params }), .returns = try self.typeOf(call_node), .is_sub = false };
        return .{ mode, .{ .ctx = self.ctx, .params = params, .full = full, .arm = true } };
    }

    /// The API method a call through an API reaches (the call's
    /// `sema.Dispatch`), with the context of the module that declares it;
    /// null for any other call.
    fn apiMethodOf(self: *Lowerer, call_node: Sexp) ?struct { ctx: *const sema.SemContext, field: sema.Field } {
        const d = self.ctx.dispatchOf(call_node) orelse return null;
        const am = d.apiMethod() orelse return null;
        const home = sema.apiContext(self.ctx, am.api) orelse return null;
        const api = sema.apiSymbol(self.ctx, am.api) orelse return null;
        for (api.fields orelse &.{}) |f| if (f.is_method and std.mem.eql(u8, f.name, am.method)) return .{ .ctx = home, .field = f };
        return null;
    }

    fn methodOf(self: *Lowerer, decl: sema.NominalDecl, mname: []const u8) Error!?struct { sema.SelfMode, ?MethodParams } {
        _ = self;
        for (decl.symbol().fields orelse &.{}) |f| {
            if (!f.is_method or f.is_drop_method or !std.mem.eql(u8, f.name, mname)) continue;
            const ft = decl.ctx.types.get(f.ty);
            if (ft != .function) return abstain("an unusual method");
            const params = ft.function.params;
            return switch (f.self_mode) {
                .none => abstain("a function of a type called on a value"),
                .read, .write, .value => .{ f.self_mode, .{ .ctx = decl.ctx, .params = if (params.len > 0) params[1..] else params, .full = ft.function, .builtin = decl.symbol().decl_pos == sema.builtin_decl_pos, .decl_pos = f.decl_pos, .home = homeOf(decl.ctx, decl.symbol()) } },
            };
        }
        return null;
    }
};

/// Whether `sym` is a compile-time value parameter of a declaration.
fn ctParam(sym: sema.Symbol) bool {
    return sym.kind == .param and sym.flags.comptime_known;
}

/// Whether `e` is a task's call, `f(x)&`, whose task a binding of it
/// keeps where it is made (T2).
fn madeTask(e: Sexp) bool {
    return e.isKind(.call) and ir.Call.task(e) != .nil;
}

/// Whether `a` and `b` are one node: a leaf at one place, or one list.
fn sameErased(a: Sexp, b: Sexp) bool {
    return switch (a) {
        .src => |x| b == .src and b.src.pos == x.pos,
        .list => |l| b == .list and b.list.ptr == l.ptr,
        else => false,
    };
}

/// Whether a value read at place `p`, member path `e`, is a copy of views
/// a holder reached through a read view holds (Core s7): each step a field
/// of an object that copies, back to an object that is a read view
/// (`k: H = r.h` of an `h: H` holding a `?String`, `r.h.hv`, and a slice
/// of it), read through it alone (`Lowerer.storedCopy`'s conditions). Its pointer loans
/// on the holder stand for what the holder holds (`core.Op.unpoint`), as
/// for a field declared as a read view.
fn copiedThroughView(self: *Lowerer, p: Place, e: Sexp) Error!bool {
    if (p.via != .read or p.carry or p.under_write or p.handle) return false;
    var m = e;
    while (m.isKind(.member)) {
        const obj = ir.get(m, .object);
        const ot = try self.typeOf(obj);
        if (self.ctx.types.get(ot) == .read_view) return true;
        if (!(try self.kinds.of(ot)).kind.copies()) return false;
        m = obj;
    }
    return false;
}

/// Whether `v` is a value the body made, a `+x` or a call's result,
/// whose type holds views only through type parameters: a `T`, or a
/// `List[N]` or a `Visit[R]` a call gives. It is a new owner of what it
/// was made of, or for a `T` that is a view the same view, so it carries
/// what the `T`s it was made of carry, never a loan on the place it was
/// made from: a generic body makes a `T` only of a `T` (Core s7). Not a
/// copy: a binding that sees a payload where it stands (`return v` of a
/// `match lv.o` binding), and a copy of it, still point into that
/// payload (g25, docs/history/records/2026-12/g25-generic-view-param.md).
/// A callee given a view of a place here, or a
/// view through a write view parameter, which the body may write while
/// the value lives, makes one that views that place only at an instance
/// whose type holds a view: the compiler requires each instance's to
/// hold none there ("cannot use `T = ?String`: the generic body holds as
/// a `T` what a `?fun(!P) -> ?String` gives when passed a view"), and
/// this checker abstains on such an instance (`plainInstance`). Not an
/// associated type's (`I.Item`), which may view its base at any instance
/// (`itemInstance`). So as it
/// is made each loan on a place here stands for what that place holds
/// (`core.Op.made`); what is stored in it later carries its own loans.
fn madeOfTypeVars(self: *Lowerer, v: core.Var) Error!bool {
    return v.made_t and try typeVarOnly(self, v.ty);
}

/// Whether, in a generic body, a value of `ty` holds views only through
/// type parameters, none an associated type (`madeOfTypeVars`).
fn typeVarOnly(self: *Lowerer, ty: TypeId) Error!bool {
    if (!self.kinds.generic or self.strict) return false;
    const ti = self.ctx.typeInfo(ty);
    if (self.ctx.types.get(ty) != .type_var and (!ti.has_type_var or ti.views.marked or ti.views.string_view or ti.views.write)) return false;
    var reached: std.ArrayList(sema.SymbolId) = .empty;
    try sema.reachedTypeVars(self.ctx, ty, &reached, self.a);
    for (reached.items) |p| if (sema.symbolAt(self.ctx, self.ctx.ref(p)).assoc_of != null) return false;
    return true;
}

/// Whether a call's store into place `p` is one a generic body leaves to
/// the instance check (`core.Op.caller_only`): in a generic body, a place
/// whose type holds views only through type parameters (`List[V]`, `V`),
/// none of its own. What such a place holds is `T`s, and a `T` views only
/// what the caller's `T`s viewed (a body makes a `T` only of a `T`), so
/// the store carries the caller's loans. A callee that could put a view
/// of a place here in it (`f: ?sub(?String, !V)` given `?s`) does so only
/// at an instance whose `V` holds such a view, which the compiler rejects
/// ("cannot use `V = List[?String]`: the generic body passes ...") and
/// this checker abstains on (`plainInstance`); it does not model that
/// instance check (g25, docs/history/records/2026-12/g25-generic-view-param.md).
fn typeVarStores(self: *Lowerer, p: Place) Error!bool {
    return typeVarHolds(self, p.ty);
}

/// Whether a call that stores into `gains` and through the write views
/// `through` stores only where `typeVarStores` says: it stores somewhere,
/// and each write view it stores through sees such a place.
fn callerOnly(self: *Lowerer, gains: []const VarId, through: []const VarId) Error!bool {
    if (gains.len == 0 and through.len == 0) return false;
    for (through) |t| if (!try typeVarHolds(self, self.f.vars.items[t].ty)) return false;
    return true;
}

/// Whether, in a generic body, a value of `ty0` (seen through a write
/// view, or a slice's element) holds views only through type parameters.
fn typeVarHolds(self: *Lowerer, ty0: TypeId) Error!bool {
    if (!self.kinds.generic or self.strict) return false;
    var ty = ty0;
    if (self.ctx.types.get(ty) == .write_view) ty = try self.innerOf(ty);
    if (self.ctx.types.get(ty) == .slice) ty = self.ctx.types.get(ty).slice.elem;
    const ti = self.ctx.typeInfo(ty);
    return ti.has_type_var and !ti.views.marked and !ti.views.string_view and !ti.views.write;
}

/// Whether a closure made in a generic body from captures `parts` stores
/// only where `typeVarStores` says when called: each capture to write
/// sees such a place, and one with none stores nowhere. Its calls may
/// store a capture's loans only through what it captured to write (SPEC
/// §11 "Captures"); a read capture of a write view's payload (`|?x|` of
/// a `match !g` binding) carries that view's write loan, which is no
/// capture to write.
fn closureCallerOnly(self: *Lowerer, parts: []const VarId) Error!bool {
    if (!self.kinds.generic or self.strict) return false;
    for (parts) |v| {
        const pv = self.f.vars.items[v];
        if (pv.kind == .write_view and !try typeVarHolds(self, pv.ty)) return false;
    }
    return true;
}

/// Into `no_store`, a built-in's arguments whose type holds no type
/// parameter, for a call that stores only where views come through type
/// parameters (`typeVarStores`): such a place holds only `T`s, and a
/// built-in stores there only what its signature gives as a `T`, so an
/// argument of a view type of its own (`extend_from_bytes(s)` with
/// `s: ?String`) is copied, not kept. A declared function, an API's
/// method or a function value says what it keeps (`no_store`'s own
/// list), and keeps that (`put[T: Sets](x: !T, t: ?String)`).
fn untypedArgs(self: *Lowerer, no_store: *std.ArrayList(VarId), recv: []const VarId, spans: []const Lowerer.ArgSpan, reads: []const VarId, moves: []const VarId) Error!void {
    for ([_][]const VarId{ reads, moves }) |g| for (g) |v| {
        if (!Lowerer.isArgVar(v, recv, spans, reads, moves)) continue;
        if (self.ctx.typeInfo(self.f.vars.items[v].ty).has_type_var) continue;
        if (std.mem.findScalar(VarId, no_store.items, v) == null) try no_store.append(self.a, v);
    };
}

/// The read view a bare `for` over a place of plain data that is no view
/// (`for x in a` of a local `[3]Int`, or of `h.arr`) reads it through:
/// the place is read where it stands, as `for x in ?a` reads it, the same
/// program (Core s4; SPEC "Names a header binds"), and stays read-only
/// while the loop walks it. Null for any other place.
fn bareLoopView(self: *Lowerer, p: Place, source: Sexp) Error!?VarId {
    if (!self.planned or self.isViewTyped(source)) return null;
    if (!(try self.kinds.of(p.ty)).kind.copies()) return null;
    return try self.viewWalked(p, .read, source, p.ty);
}

/// Whether a `for` reads what it walks where it stands, so a copy of
/// plain data it binds is a slot that `?x` views (`slotElem`): over a
/// read view, `?xs` or a view by type, and over a place read bare, which
/// is the same program as `?xs` (SPEC "Names a header binds"). Not over a
/// value the header makes, which ends with the header.
fn readsWhereItStands(self: *Lowerer, mode: anytype, source: Sexp) bool {
    if (mode == .read or self.isViewTyped(source)) return true;
    return mode == .iter and !source.isKind(.@"..") and !self.madeSubject(source);
}
