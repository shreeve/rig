//! The four kinds of value (Core §1), read from sema's types: what a
//! bare use of a value does, whether it may carry a loan, and whether
//! dropping it runs a user `drop` body. A unique type (`obj T
//! unique`, or one holding it) moves like an owner (Core §1, built); a
//! type holding a `Cell` copies, unless the planned rule that makes it
//! unique too is on (`Kinds.planned`).

const std = @import("std");
const lib = @import("rig_lib");
const sema = lib.sema;

const TypeId = sema.TypeId;
const SemContext = sema.SemContext;

pub const Kind = enum {
    /// Copies: owns nothing and views nothing (Core §1, "plain").
    plain,
    /// Moves; one owner; dropped once (Core §1, "owning"). A handle,
    /// `*T` or `~T`, is one too (Core §1: "moves; `+h` adds a count"):
    /// what it holds is the box's, read through it, and dropping the
    /// last count drops it.
    owning,
    /// A read view: copies, and every copy carries its loans (Core §1).
    read_view,
    /// A write view: moves (Core §1).
    write_view,

    /// A bare use copies (Core s1).
    pub fn copies(k: Kind) bool {
        return k == .plain or k == .read_view;
    }
};

pub const Info = struct {
    kind: Kind,
    /// Values may carry a loan (Core §4: a view, or a value holding one).
    holds_views: bool,
    /// Values may hold a `?T`, `!T`, or slice.
    holds_pointers: bool,
    /// Values may hold a write view, which a call may store in them as
    /// it was given (Core §5: a container of write views).
    holds_writes: bool = false,
    /// Dropping it runs a user `drop` body somewhere inside.
    drop_reads: bool,
    /// Why the oracle does not model values of this type yet.
    unsupported: ?[]const u8,
    /// In a generic body: it moves only because it holds a type
    /// parameter, whose instances may copy (SPEC "Generic bodies").
    generic_copy: bool = false,
    /// It holds a task or a set of tasks, which may always carry a loan:
    /// no shared home holds one (docs/design/concurrency.md, rule 3).
    holds_task: bool = false,
};

pub const Kinds = struct {
    /// Whether what `held` found is, or has in it, a type parameter whose
    /// bounds do not name `Copy`: a copy of it is no instance's question,
    /// but rejected. Null where what it holds could not be read.
    fn holdsUncopied(self: *Kinds, held: Held) ?bool {
        for (held.out.items) |v| {
            const bounds = self.boundsOfVar(v);
            if (bounds.count() > 0 and !bounds.contains(.Copy)) return true;
        }
        return if (held.unread == null) false else null;
    }

    a: std.mem.Allocator,
    ctx: *const SemContext,
    /// Apply the Core's planned rules: a type holding a `Cell` is unique
    /// (Core §1, planned).
    planned: bool,
    memo: std.AutoHashMapUnmanaged(TypeId, Info) = .empty,
    /// Kinds in a generic body: a type parameter is owning and holds no
    /// view (SPEC "Generic bodies"), which is what the compiler checks
    /// the body for; each instance is checked against what the body
    /// does with it.
    generic: bool = false,
    /// In a generic body, what the types its declaration names ask of its
    /// type parameters (`Lowerer.askedBounds`).
    asked: std.AutoHashMapUnmanaged(sema.SymbolId, sema.Apis) = .empty,
    /// A generic body checked as at an instance whose types may hold
    /// views (`Lowerer.strict`).
    strict: bool = false,
    /// An API's default body checked as at a type whose associated
    /// type may hold a view (`Lowerer.defaultCall`).
    strict_default: bool = false,
    /// In a generic body checked as at an instance whose associated type
    /// `item` (`S.Item`) may view memory its base owns: a value of a type
    /// that reaches it, `S.Item?` and `List[S.Item]` among them, may
    /// carry a loan (SPEC "Generic bodies"). Without it a value of an
    /// associated type carries none, as a type parameter's does.
    item: ?sema.SymbolId = null,
    /// In a generic body, the type parameters and associated types a
    /// `$plain(T)` test has narrowed where the code being lowered runs
    /// (SPEC "Generic bodies"): only the instances where each is plain
    /// data run it, so there a `T` copies and holds no loan. `memo`
    /// holds the kinds under this set (`narrow`).
    narrowed: std.ArrayList(sema.SymbolId) = .empty,

    pub fn init(a: std.mem.Allocator, ctx: *const SemContext, planned: bool) Kinds {
        return .{ .a = a, .ctx = ctx, .planned = planned };
    }

    /// Narrow `sym` too (`narrowed`), until `widen` gives back the set
    /// before; returns the mark `widen` takes.
    pub fn narrow(self: *Kinds, syms: []const sema.SymbolId) std.mem.Allocator.Error!usize {
        const mark = self.narrowed.items.len;
        for (syms) |s| if (std.mem.findScalar(sema.SymbolId, self.narrowed.items, s) == null) try self.narrowed.append(self.a, s);
        if (self.narrowed.items.len != mark) self.memo.clearRetainingCapacity();
        return mark;
    }

    pub fn widen(self: *Kinds, mark: usize) void {
        if (self.narrowed.items.len == mark) return;
        self.narrowed.shrinkRetainingCapacity(mark);
        self.memo.clearRetainingCapacity();
    }

    /// Whether `ty` holds type parameters and a value of it is plain data
    /// where the code runs, `$plain` having narrowed what it holds
    /// (`narrowed`): every parameter it reaches, or every one its value
    /// holds. What it holds its fields say (`Held`): an `Of[M]` whose one
    /// field is an `M.Item` is plain where that was asked of `M.Item`, and
    /// not where it was asked of `M` alone.
    pub fn allNarrowed(self: *Kinds, ty: TypeId) std.mem.Allocator.Error!bool {
        const ti = self.ctx.typeInfo(ty);
        if (self.narrowed.items.len == 0 or !ti.has_type_var) return false;
        var reached: std.ArrayList(sema.SymbolId) = .empty;
        defer reached.deinit(self.a);
        try sema.reachedTypeVars(self.ctx, ty, &reached, self.a);
        if (reached.items.len == 0) return false;
        const all = for (reached.items) |p| {
            if (!self.isNarrowed(self.ctx.ref(p))) break false;
        } else true;
        var held: Held = .{ .a = self.a };
        try held.walk(self.ctx, ty, null);
        if (held.unread != null) return all;
        for (held.out.items) |v| if (!self.isNarrowed(v.symbol(self.ctx) orelse return false)) return false;
        if (all) return true;
        // It reaches a parameter not asked about, which it doesn't hold:
        // plain only where it holds one asked about, and nothing else that
        // is not plain data.
        if (ti.glue or ti.unique or ti.any_error or ti.cell or ti.poison or ti.callable) return false;
        return held.out.items.len > 0 and !ti.views.marked and !ti.views.string_view and !ti.views.write;
    }

    fn isNarrowed(self: *const Kinds, sym: sema.SymbolRef) bool {
        return self.ctx.owns(sym) and std.mem.findScalar(sema.SymbolId, self.narrowed.items, sym.sym) != null;
    }

    pub fn of(self: *Kinds, ty: TypeId) std.mem.Allocator.Error!Info {
        if (self.memo.get(ty)) |info| return info;
        var info = try self.ofType(ty);
        // A narrowed type's values are plain data's where the code runs.
        if (self.item) |it| if (sema.reachesTypeVar(self.ctx, ty, it) and !try self.allNarrowed(ty)) {
            info.holds_views = true;
            info.holds_pointers = true;
        };
        try self.memo.put(self.a, ty, info);
        return info;
    }

    /// Whether `ty` reaches a type parameter, not narrowed, whose bounds
    /// let an instance be or hold a view: one without `Owned` that is no
    /// associated type.
    fn reachesViewVar(self: *Kinds, ty: TypeId) std.mem.Allocator.Error!bool {
        if (!self.ctx.typeInfo(ty).has_type_var) return false;
        var reached: std.ArrayList(sema.SymbolId) = .empty;
        defer reached.deinit(self.a);
        try sema.reachedTypeVars(self.ctx, ty, &reached, self.a);
        for (reached.items) |p| {
            if (std.mem.findScalar(sema.SymbolId, self.narrowed.items, p) != null) continue;
            const sym = sema.symbolAt(self.ctx, self.ctx.ref(p));
            // An associated type's value views its base only at an
            // instance whose associated type may (`item`); in an API's
            // default checked as at such a type (`strict_default`),
            // anything, as a type parameter's may.
            if ((sym.assoc_of != null and !self.strict_default) or sema.boundOwned(self.ctx, sym.*)) continue;
            return true;
        }
        return false;
    }

    fn ofType(self: *Kinds, ty: TypeId) std.mem.Allocator.Error!Info {
        const ctx = self.ctx;
        if (callableInfo(ctx, ty)) |info| return info;
        if (objectInfo(ctx, ty)) |info| return info;
        // A bounded type parameter in a generic body is what its bounds
        // say (docs/design/apis.md, Stage 2): `Copy` copies, and with
        // `Owned` views nothing; without `Copy` it is an owner that the
        // body may not copy.
        // A type parameter `$plain` has narrowed is plain data where the
        // code runs (SPEC "Generic bodies").
        if (self.generic) switch (ctx.types.get(ty)) {
            .type_var => |sym| if (self.ctx.owns(sym) and std.mem.findScalar(sema.SymbolId, self.narrowed.items, sym.sym) != null) return .{
                .kind = .plain,
                .holds_views = false,
                .holds_pointers = false,
                .drop_reads = false,
                .unsupported = null,
            },
            else => {},
        };
        const narrowed = try self.allNarrowed(ty);
        if (self.generic and !narrowed) switch (ctx.types.get(ty)) {
            .type_var => |sym| {
                const bounds = self.boundsOf(sym);
                if (bounds.count() > 0) {
                    const copy = bounds.contains(.Copy);
                    // An associated type's value views its base only at
                    // an instance whose associated type may (`item`).
                    // Checked as an instance whose types may hold views
                    // (`strict`), one may hold a view of anything, as a
                    // type parameter's does (`M.Item = ?String`).
                    const owned = bounds.contains(.Owned) or (!self.strict and sema.symbolAt(ctx, sym).assoc_of != null);
                    return .{
                        .kind = if (!copy) .owning else if (owned) .plain else .read_view,
                        .holds_views = !owned,
                        .holds_pointers = !owned,
                        .drop_reads = false,
                        .unsupported = null,
                    };
                }
            },
            else => {},
        };
        const ti = ctx.typeInfo(ty);
        var scan: Scan = .{ .a = self.a };
        defer scan.seen.deinit(self.a);
        defer scan.owning.deinit(self.a);
        try scan.walk(ctx, ty, 0, self.generic);
        // An optional of a bounded type parameter moves or copies as the
        // parameter's bounds say (an `E?` of an `E: Copy` copies): it
        // holds an `E` or nothing, so a bare use of it is a use of an `E`
        // (SPEC "Generic bodies").
        const by_bounds: ?Kind = if (self.generic and !narrowed) switch (ctx.types.get(ty)) {
            .optional => |inner| if (self.boundedVar(inner)) (try self.of(inner)).kind else null,
            else => null,
        } else null;
        // Read from the declared fields too: a value the compiler takes
        // for plain data, but which holds a `T` or an `M.Item`, moves.
        var held: Held = .{ .a = self.a };
        if (self.generic and !narrowed and ti.has_type_var) try held.walk(ctx, ty, null);
        const holds_var = ti.holds_type_var or held.out.items.len > 0;
        const kind: Kind = if (by_bounds) |k| k else switch (ctx.types.get(ty)) {
            .write_view => .write_view,
            .read_view, .slice, .string_view => .read_view,
            // A unique value moves and is dropped once, like an owner
            // (Core §1): a declared one, and under the planned rule one
            // holding a Cell. So does an `error`, and a value holding
            // one (Core §2, "A failure moves its error").
            else => if (ti.glue or ti.unique or ti.any_error or (self.planned and ti.cell) or (self.generic and !narrowed and (holds_var or ctx.types.get(ty) == .type_var)))
                .owning
            else if (ti.views.write)
                .write_view
            else if (ti.views.marked or ti.views.string_view)
                .read_view
            else
                .plain,
        };
        // In a generic body a value reaching a type parameter that may
        // be a view holds what that parameter's instance views: a `T`
        // read through any view of it carries that view's loans (Core
        // s7; docs/history/records/2026-12/g25-generic-view-param.md).
        const typed_views = self.generic and !narrowed and kind != .plain and try self.reachesViewVar(ty);
        const uncopied: ?bool = if (kind != .owning or ti.glue or ti.unique or ti.any_error or (self.planned and ti.cell)) true else self.holdsUncopied(held);
        const info: Info = .{
            .kind = kind,
            .holds_views = ti.views.marked or ti.views.string_view or typed_views,
            .holds_pointers = ti.views.marked or typed_views,
            .holds_writes = ti.views.write,
            .drop_reads = scan.drop_body and kind == .owning,
            .unsupported = if (ti.poison) "a type with an error" else if (uncopied == null) "a generic type whose fields the oracle does not read" else scan.unsupported,
            .generic_copy = uncopied == false,
            .holds_task = scan.task,
        };
        return info;
    }

    /// Whether `ty` is a type parameter with bounds, or an optional of
    /// one, which its bounds classify (SPEC "Generic bodies").
    fn boundedVar(self: *Kinds, ty: TypeId) bool {
        return switch (self.ctx.types.get(ty)) {
            .type_var => |sym| self.boundsOf(sym).count() > 0,
            .optional => |inner| self.boundedVar(inner),
            else => false,
        };
    }

    /// The built-in bounds of type parameter `ref`, in the body: those it
    /// states and those the types its declaration names ask (`asked`).
    pub fn boundsOf(self: *const Kinds, ref: sema.SymbolRef) sema.Apis {
        const stated = statedBounds(self.ctx, ref);
        if (!self.ctx.owns(ref)) return stated;
        return stated.unionWith(self.asked.get(ref.sym) orelse .empty);
    }

    /// The bounds of what `Held` found: a type parameter's (`boundsOf`), or
    /// those stated of an associated type.
    pub fn boundsOfVar(self: *const Kinds, v: Held.Var) sema.Apis {
        return if (v.path.len == 0) self.boundsOf(v.root) else v.bounds(self.ctx);
    }
};

/// The built-in bounds type parameter `ref` states: those written, and
/// those the APIs written build on (`api Small: Copy`).
pub fn statedBounds(ctx: *const SemContext, ref: sema.SymbolRef) sema.Apis {
    const sym = sema.symbolAt(ctx, ref);
    const home = sema.homeOf(ctx, ref);
    var out = sym.apis;
    for (sym.user_apis) |u| apiNames(home, u, &out, 0);
    return sema.implied(out);
}

const SeenParams = std.AutoHashMapUnmanaged(struct { sema.SymbolRef, usize }, void);

/// The built-in bounds the types `tys` ask of type parameter `param`
/// (SPEC "Implied bounds"): those of each parameter of a generic type it
/// fills, stated or asked in turn by that type's own fields. A `Signal`
/// asks nothing, and an API of a program's own is never implied.
pub fn askedBy(a: std.mem.Allocator, ctx: *const SemContext, tys: []const TypeId, param: sema.SymbolRef) std.mem.Allocator.Error!sema.Apis {
    var seen: SeenParams = .empty;
    defer seen.deinit(a);
    var out: sema.Apis = .empty;
    for (tys) |ty| try askedIn(a, ctx, ty, param, &out, &seen);
    return sema.implied(out);
}

/// The built-in bounds the fields of generic type `of` ask of its
/// parameter `i`.
pub fn askedByFields(a: std.mem.Allocator, ctx: *const SemContext, of: sema.SymbolRef, i: usize) std.mem.Allocator.Error!sema.Apis {
    var seen: SeenParams = .empty;
    defer seen.deinit(a);
    var out: sema.Apis = .empty;
    try askedOfParam(a, ctx, of, i, &out, &seen);
    return sema.implied(out);
}

fn askedOfParam(a: std.mem.Allocator, ctx: *const SemContext, of: sema.SymbolRef, i: usize, out: *sema.Apis, seen: *SeenParams) std.mem.Allocator.Error!void {
    if (of == ctx.builtins.signal or (try seen.getOrPut(a, .{ of, i })).found_existing) return;
    const home = sema.homeOf(ctx, of);
    const sym = home.symbols.items[of.sym];
    const params = sym.type_params orelse return;
    if (i >= params.len) return;
    out.setUnion(home.symbols.items[params[i]].apis);
    for (sym.fields orelse &.{}) |*f| {
        for (sema.dataFields(f)) |d| try askedIn(a, home, d.ty, home.ref(params[i]), out, seen);
    }
}

fn askedIn(a: std.mem.Allocator, ctx: *const SemContext, ty: TypeId, param: sema.SymbolRef, out: *sema.Apis, seen: *SeenParams) std.mem.Allocator.Error!void {
    if (!ctx.typeInfo(ty).has_type_var) return;
    switch (ctx.types.get(ty)) {
        .parameterized_nominal => |pn| for (pn.args, 0..) |arg, i| switch (ctx.types.get(arg)) {
            .type_var => |p| if (p == param) try askedOfParam(a, ctx, pn.sym, i, out, seen),
            else => {},
        },
        else => {},
    }
    var parts = sema.typeChildren(ctx, ty);
    while (parts.next()) |part| try askedIn(a, ctx, part, param, out, seen);
}

/// A closure, a function value, or a view of one (Core §7). A stack
/// closure is never copied or moved, and its environment carries the
/// loans of what it captured; a view of one (`?fun`) is a read view.
/// An owned closure is a handle whose captures carry no loan (Core s9).
fn callableInfo(ctx: *const SemContext, ty: TypeId) ?Info {
    const t = ctx.types.get(ty);
    const env: Info = .{ .kind = .owning, .holds_views = true, .holds_pointers = true, .drop_reads = false, .unsupported = null };
    return switch (t) {
        .function => env,
        .callable => .{ .kind = .read_view, .holds_views = true, .holds_pointers = true, .drop_reads = false, .unsupported = null },
        .read_view, .write_view => |inner| if (ctx.types.get(inner) == .function or ctx.types.get(inner) == .callable) .{
            .kind = if (t == .read_view) .read_view else .write_view,
            .holds_views = true,
            .holds_pointers = true,
            .drop_reads = false,
            .unsupported = null,
        } else null,
        .shared, .weak => |inner| if (ctx.types.get(inner) == .function) .{ .kind = .owning, .holds_views = false, .holds_pointers = false, .drop_reads = false, .unsupported = null } else null,
        else => null,
    };
}

/// An API object (Core §4, "An API object hides its value's type, never
/// its loans"), from its type: `?{A}` a read view and `!{A}` a write
/// view, each carrying every loan of the value it hides, which may hold
/// anything; `^{A}` an owner, whose drop may run the hidden type's `drop`
/// body and read those loans, and which holds none with `Owned` in its
/// braces. `*{A}` is a handle (Core §1: it moves, and `+s` adds a count)
/// carrying those loans until its last count's drop, which may run the
/// `drop` body; `*{A + Syncs}` holds a frozen value, which holds no
/// view (Core §4). `~{A}` carries its `*{A}`'s loans (Core §4: "Both
/// forms carry the loans of what they hold") and drops no value.
fn objectInfo(ctx: *const SemContext, ty: TypeId) ?Info {
    const h = sema.objectHeld(ctx, ty) orelse return null;
    const names = objectNames(ctx, h.object);
    return switch (h.form) {
        .read => .{ .kind = .read_view, .holds_views = true, .holds_pointers = true, .drop_reads = false, .unsupported = null },
        .write => .{ .kind = .write_view, .holds_views = true, .holds_pointers = true, .drop_reads = false, .unsupported = null },
        .box, .shared => blk: {
            const owned = names.contains(.Owned) or (h.form == .shared and names.contains(.Syncs));
            break :blk .{ .kind = .owning, .holds_views = !owned, .holds_pointers = !owned, .drop_reads = !owned, .unsupported = null };
        },
        .weak => blk: {
            const owned = names.contains(.Owned);
            break :blk .{ .kind = .owning, .holds_views = !owned, .holds_pointers = !owned, .drop_reads = false, .unsupported = null };
        },
    };
}

/// The built-in APIs an API object names (Core §4): its braces, and those
/// its API and every API that builds on declare, read from the
/// declarations (`api Job: Sends + Owned`). `Copy` and the others an
/// object never meets do not matter here.
pub fn objectNames(ctx: *const SemContext, o: sema.ApiObject) sema.Apis {
    var out = o.builtins;
    apiNames(ctx, o.api, &out, 0);
    return out;
}

fn apiNames(ctx: *const SemContext, ref: sema.ApiRef, out: *sema.Apis, depth: u32) void {
    if (depth > 64) return;
    const home = sema.apiContext(ctx, ref) orelse return;
    const sym = sema.apiSymbol(ctx, ref) orelse return;
    out.setUnion(sym.apis);
    for (sym.user_apis) |s| apiNames(home, s, out, depth + 1);
}

/// Whether an API object held as `form` goes to another task (`sends`)
/// and is read by several at once (`syncs`), by its form's row (SPEC
/// §18, Core §4): a read view does both when its value syncs, a write
/// view goes when its value sends and is never read by two, a box does
/// each when its value does, a counted handle both when its value syncs
/// (it holds a frozen value then, counted atomically), and a weak handle
/// neither. Its value's facts are the bounds it names (`objectNames`),
/// checked where its type was erased.
pub fn objectCrosses(ctx: *const SemContext, o: sema.ApiObject, form: sema.ObjectForm, shares: bool) bool {
    const names = objectNames(ctx, o);
    return switch (form) {
        .read => names.contains(.Syncs),
        .write => !shares and names.contains(.Sends),
        .box => names.contains(if (shares) .Syncs else .Sends),
        .shared => names.contains(.Syncs),
        .weak => false,
    };
}

/// The first API object a value of `ty` holds that does not go to a task
/// as it is passed, to be read there (`shares`) or given or given as a
/// write view, by `objectCrosses`: through views, optionals, arrays, slices,
/// built-in containers, boxes, a channel's elements, what a handle
/// counted one task at a time reaches (read by the tasks that share it),
/// and the fields of declared types. It abstains on everything else that
/// decides crossing (null): the compiler's own walk decides those.
pub fn objectBlocker(ctx: *const SemContext, ty: TypeId, shares: bool) std.mem.Allocator.Error!?TypeId {
    var seen: std.AutoHashMapUnmanaged(struct { usize, sema.SymbolId, bool }, void) = .empty;
    defer seen.deinit(ctx.allocator);
    return objectBlockerIn(ctx, ty, shares, &seen, 0);
}

fn objectBlockerIn(ctx: *const SemContext, ty: TypeId, shares: bool, seen: anytype, depth: u32) std.mem.Allocator.Error!?TypeId {
    if (depth > 64 or !ctx.typeInfo(ty).object) return null;
    if (sema.objectHeld(ctx, ty)) |h| return if (objectCrosses(ctx, h.object, h.form, shares)) null else ty;
    switch (ctx.types.get(ty)) {
        .read_view => |inner| return objectBlockerIn(ctx, inner, true, seen, depth + 1),
        .write_view => |inner| return objectBlockerIn(ctx, inner, shares, seen, depth + 1),
        .optional, .range => |inner| return objectBlockerIn(ctx, inner, shares, seen, depth + 1),
        .fallible => |f| return objectBlockerIn(ctx, f.ok, shares, seen, depth + 1),
        .array => |a| return objectBlockerIn(ctx, a.elem, shares, seen, depth + 1),
        .slice => |sl| return objectBlockerIn(ctx, sl.elem, shares, seen, depth + 1),
        .results => |parts| {
            for (parts) |part| if (try objectBlockerIn(ctx, part, shares, seen, depth + 1)) |b| return b;
            return null;
        },
        // A channel's elements move to whichever task takes them; a frozen
        // value, a Cell, and an actor hold no object another task reaches
        // through the handle; any other `*T` or `~T` is read by the tasks
        // that share it.
        .shared, .weak => |inner| {
            if (sema.chanValue(ctx, inner)) |t| return objectBlockerIn(ctx, t, false, seen, depth + 1);
            if (sema.frozenValue(ctx, inner) != null or sema.actorValue(ctx, inner) != null or sema.isCell(ctx, inner)) return null;
            return objectBlockerIn(ctx, inner, true, seen, depth + 1);
        },
        .parameterized_nominal => |pn| {
            if (pn.sym == ctx.builtins.cell or pn.sym == ctx.builtins.signal or pn.sym == ctx.builtins.actor or pn.sym == ctx.builtins.chan or pn.sym == ctx.builtins.tasks) return null;
            for (pn.args) |a| if (try objectBlockerIn(ctx, a, shares, seen, depth + 1)) |b| return b;
            if (sema.isBuiltinGeneric(ctx, pn.sym) or pn.sym == ctx.builtins.task) return null;
            return objectFieldsBlock(sema.homeOf(ctx, pn.sym), ty, pn.sym.sym, shares, seen, depth);
        },
        .nominal => |r| if (ctx.owns(r)) return objectFieldsBlock(ctx, ty, r.sym, shares, seen, depth) else {
            const decl = sema.nominalDecl(ctx, ty) orelse return null;
            return if (try objectFieldsBlock(decl.ctx, ty, decl.sym, shares, seen, depth) != null) ty else null;
        },
        else => return null,
    }
}

fn objectFieldsBlock(ctx: *const SemContext, ty: TypeId, sym: sema.SymbolId, shares: bool, seen: anytype, depth: u32) std.mem.Allocator.Error!?TypeId {
    _ = ty;
    const got = try seen.getOrPut(ctx.allocator, .{ @intFromPtr(ctx), sym, shares });
    if (got.found_existing) return null;
    for (ctx.symbols.items[sym].fields orelse &.{}) |*f| {
        for (sema.dataFields(f)) |d| if (try objectBlockerIn(ctx, d.ty, shares, seen, depth + 1)) |b| return b;
    }
    return null;
}

/// A walk over what a type holds, through the fields of nominal types
/// in whichever module declares them.
const Scan = struct {
    a: std.mem.Allocator,
    seen: std.AutoHashMapUnmanaged(struct { usize, TypeId, bool, bool, bool }, void) = .empty,
    unsupported: ?[]const u8 = null,
    drop_body: bool = false,
    /// A task or a set of tasks it holds, not through a view or handle.
    task: bool = false,
    /// A task or a set of tasks it reaches, through a handle too.
    reached_task: bool = false,
    /// Walking what a weak handle holds, which it never drops.
    under_weak: bool = false,
    /// Walking what a read view or a handle reaches, which is only read.
    read_only: bool = false,
    /// Walking what a view reaches, which dropping the view never drops
    /// (Core s6): only a drop body its holder's own drop runs uses views.
    under_view: bool = false,
    /// The questions `ownsVar` is in the middle of.
    owning: std.ArrayList(struct { of: sema.SymbolRef, v: sema.SymbolRef }) = .empty,

    fn walk(self: *Scan, ctx: *const SemContext, ty: TypeId, depth: u32, in_generic: bool) std.mem.Allocator.Error!void {
        const gop = try self.seen.getOrPut(self.a, .{ @intFromPtr(ctx), ty, self.under_weak, self.read_only, self.under_view });
        if (gop.found_existing) return;
        switch (ctx.types.get(ty)) {
            .invalid, .unknown => self.mark("a type with an error"),
            // An API object's hidden value may have a `drop` body, which
            // dropping the last handle on it runs too; one a view or a
            // weak handle reaches is not dropped.
            .api_object => if (!self.under_weak and !self.under_view) {
                self.drop_body = true;
            },
            // A handle carries its contents' loans (Core s9), and
            // dropping a counted one may drop them.
            // An owned closure carries no loan (Core s9).
            .shared => |inner| if (ctx.types.get(inner) != .function) {
                const saved = self.read_only;
                self.read_only = true;
                defer self.read_only = saved;
                try self.walk(ctx, inner, depth + 1, in_generic);
            },
            // A weak handle never drops what it holds.
            .weak => |inner| if (ctx.types.get(inner) != .function) {
                const saved = self.under_weak;
                const saved_ro = self.read_only;
                self.under_weak = true;
                self.read_only = true;
                defer self.under_weak = saved;
                defer self.read_only = saved_ro;
                try self.walk(ctx, inner, depth + 1, in_generic);
            },
            // A function value held in a type is a named function's
            // address and holds nothing (Core §7, "A function value is
            // an address"): no value holds a stack closure, which is only
            // viewed as a `?fun`.
            .function => {},
            .callable => self.mark("a function or closure value"),
            .type_var, .ct_param => if (!in_generic) self.mark("a generic parameter"),
            .ct_value => {},
            // A write view held in a container, an optional, or a field
            // is a place that moves with its holder: a store re-points it
            // and a write goes through it (Core §5, §6). One a read view
            // or a handle reaches could only be read, which the oracle
            // does not model.
            .write_view => |inner| {
                const saved = self.under_view;
                self.under_view = true;
                defer self.under_view = saved;
                if (self.read_only) self.mark("a write view seen through a read view or a handle");
                try self.walk(ctx, inner, depth + 1, in_generic);
            },
            .read_view => |inner| {
                const saved = self.read_only;
                const saved_view = self.under_view;
                self.read_only = true;
                self.under_view = true;
                defer self.read_only = saved;
                defer self.under_view = saved_view;
                try self.walk(ctx, inner, depth + 1, in_generic);
            },
            .optional, .range => |inner| try self.walk(ctx, inner, depth + 1, in_generic),
            .fallible => |inner| try self.walk(ctx, inner.ok, depth + 1, in_generic),
            // Several results are held together, as an object's fields.
            .results => |parts| for (parts) |part| try self.walk(ctx, part, depth + 1, in_generic),
            .stand_in => |s| if (s == .unresolved) return self.mark("an associated type that was not found"),
            .slice => |s| {
                const saved = self.under_view;
                self.under_view = true;
                defer self.under_view = saved;
                try self.walk(ctx, s.elem, depth + 1, in_generic);
            },
            .array => |arr| try self.walk(ctx, arr.elem, depth + 1, in_generic),
            .nominal => |in| if (ctx.owns(in)) try self.fields(ctx, in.sym, depth, in_generic) else {
                const foreign = ctx.foreign_semas.get(in.module_id) orelse return self.mark("an unknown module's type");
                try self.fields(foreign, in.sym, depth, in_generic);
            },
            .parameterized_nominal => |pn| {
                // A Cell or Signal changes through any path, and holds
                // only values that carry no loan (Core s9): what it holds
                // carries none, and a store into it is checked (C8). One
                // of a `?T`, `!T`, or slice is the compiler's to reject.
                // One of a task holds what may carry a loan: the store
                // that puts the task there is C8.
                if (pn.sym == ctx.builtins.cell or pn.sym == ctx.builtins.signal) {
                    for (pn.args) |arg| {
                        const outer = self.reached_task;
                        self.reached_task = false;
                        try self.walk(ctx, arg, depth + 1, in_generic);
                        const held = self.reached_task;
                        self.reached_task = outer or held;
                        if (!held and ctx.typeInfo(arg).views.marked) return self.mark("a `Cell` or `Signal` of a view");
                    }
                    return;
                }
                // A task's drop waits for its call, which uses what the
                // task was given views of (Core s6), as a `drop` body would.
                if ((pn.sym == ctx.builtins.task or pn.sym == ctx.builtins.tasks) and !self.under_weak) {
                    self.drop_body = true;
                    self.reached_task = true;
                    if (!self.read_only) self.task = true;
                }
                // Nothing reads what a task will give through a view of the
                // task, which stores no result (Core §5).
                const saved_ro = self.read_only;
                if (pn.sym == ctx.builtins.task) self.read_only = false;
                defer self.read_only = saved_ro;
                // `Views[K]` whose fields hold only `?K`s drops no `K`.
                const params = sema.paramRefs(ctx, pn.sym);
                for (pn.args, 0..) |arg, i| {
                    const saved = self.under_view;
                    if (i < params.len and !try self.ownsVar(ctx, pn.sym, params[i])) self.under_view = true;
                    defer self.under_view = saved;
                    try self.walk(ctx, arg, depth + 1, in_generic);
                }
                // A field of an associated type (`it: J.Item`) holds what
                // that type is at the instance.
                if (sema.symbolAt(ctx, pn.sym).contents.assoc) for (params, 0..) |p, i| {
                    if (i < pn.args.len) try self.assocOf(ctx, pn.sym, p, pn.args[i], depth, in_generic);
                };
                if (pn.sym != ctx.builtins.list and pn.sym != ctx.builtins.box) try self.fields(sema.homeOf(ctx, pn.sym), pn.sym.sym, depth, true);
            },
            else => {},
        }
    }

    /// Whether a value of generic type `of` may hold a value of its type
    /// parameter, or associated type, `v` other than through a view or a
    /// weak handle, so that dropping the one drops the other. Read from
    /// the declared fields, apart from the compiler's own answer
    /// (`Contents.dropped`); what this can't tell counts as held.
    fn ownsVar(self: *Scan, ctx: *const SemContext, of: sema.SymbolRef, v: sema.SymbolRef) std.mem.Allocator.Error!bool {
        if (of.module_id == sema.builtin_module) return true;
        // A type inside itself adds nothing its first visit doesn't find.
        for (self.owning.items) |x| if (x.of == of and x.v == v) return false;
        try self.owning.append(self.a, .{ .of = of, .v = v });
        defer _ = self.owning.pop();
        const home = sema.homeOf(ctx, of);
        const sym = home.symbols.items[of.sym];
        if (sema.isAlias(sym)) return true;
        for (sym.fields orelse return true) |*f| {
            for (sema.dataFields(f)) |d| if (try self.holdsVar(home, d.ty, v)) return true;
        }
        return false;
    }

    /// Whether a value of type `ty`, written in `ctx`, may hold a `v` so.
    fn holdsVar(self: *Scan, ctx: *const SemContext, ty: TypeId, v: sema.SymbolRef) std.mem.Allocator.Error!bool {
        if (!ctx.typeInfo(ty).has_type_var) return false;
        switch (ctx.types.get(ty)) {
            .type_var => |sym| return sym == v,
            .read_view, .write_view, .slice, .weak => return false,
            .shared, .optional, .range => |inner| return self.holdsVar(ctx, inner, v),
            .fallible => |inner| return self.holdsVar(ctx, inner.ok, v),
            .array => |arr| return self.holdsVar(ctx, arr.elem, v),
            .results => |parts| {
                for (parts) |part| if (try self.holdsVar(ctx, part, v)) return true;
                return false;
            },
            .parameterized_nominal => |pn| {
                // `H[M]` may hold an `M.Item` that no argument names.
                if (sema.symbolAt(ctx, pn.sym).contents.assoc and sema.symbolAt(ctx, v).assoc_of != null) return true;
                const params = sema.paramRefs(ctx, pn.sym);
                for (pn.args, 0..) |arg, i| {
                    if (!try self.holdsVar(ctx, arg, v)) continue;
                    if (i >= params.len or try self.ownsVar(ctx, pn.sym, params[i])) return true;
                }
                return false;
            },
            else => return true,
        }
    }

    /// The associated types of `of`'s type parameter `p`, and of those,
    /// where `p` is `base`.
    fn assocOf(self: *Scan, ctx: *const SemContext, of: sema.SymbolRef, p: sema.SymbolRef, base: TypeId, depth: u32, in_generic: bool) std.mem.Allocator.Error!void {
        const home = sema.homeOf(ctx, p);
        for (home.symbols.items[p.sym].assoc) |x| {
            const ty = ctx.program_types.assoc_at.get(.{ .assoc = home.ref(x), .base = base }) orelse return self.mark("an associated type that was not found");
            const saved = self.under_view;
            if (!try self.ownsVar(ctx, of, home.ref(x))) self.under_view = true;
            defer self.under_view = saved;
            try self.walk(ctx, ty, depth + 1, in_generic);
            self.under_view = saved;
            try self.assocOf(ctx, of, home.ref(x), ty, depth, in_generic);
        }
    }

    fn fields(self: *Scan, ctx: *const SemContext, sym_id: sema.SymbolId, depth: u32, in_generic: bool) !void {
        const sym = ctx.symbols.items[sym_id];
        if (sema.isAlias(sym)) {
            if (sym.from.module_id != 0) if (ctx.foreign_semas.get(sym.from.module_id)) |foreign| {
                return self.fields(foreign, sym.from.sym, depth, in_generic);
            };
            return self.mark("an imported generic type");
        }
        for (sym.fields orelse &.{}) |*f| {
            if (f.is_drop_method and !self.under_weak and !self.under_view) self.drop_body = true;
            for (sema.dataFields(f)) |d| try self.walk(ctx, d.ty, depth + 1, in_generic);
        }
    }

    fn mark(self: *Scan, why: []const u8) void {
        if (self.unsupported == null) self.unsupported = why;
    }
};

/// The type parameters and associated types a value of a type holds by
/// value, read from the declared fields and what each instance gives
/// their parameters, apart from the compiler's own answer
/// (`heldTypeVars`), which a hole in the compiler would mislead: a
/// `Q[M]` whose field is an `M.Item` holds the `Item` that API gives
/// `M`, whatever other API of `M`'s declares an `Item` too.
pub const Held = struct {
    a: std.mem.Allocator,
    out: std.ArrayList(Var) = .empty,
    /// Why what a value holds could not be read.
    unread: ?[]const u8 = null,
    /// The instances being walked, innermost last.
    open: std.ArrayList(Written) = .empty,
    /// The associated types taken as write views (`storesWrite`).
    writes: []const Var = &.{},
    /// The types `storesWrite` has been in that no instance gives a
    /// parameter of: as many as the program has, so no limit is on them.
    seen: Seen = .empty,
    /// Whether it met a type that grows as it nests.
    endless: bool = false,

    pub const Seen = std.AutoHashMapUnmanaged(struct { ctx: *const SemContext, ty: TypeId }, void);

    /// `root`, a type parameter of the body, or the associated type
    /// `path` leads to from it: `M.Item` is `Mk`'s `Item` of `M`.
    pub const Var = struct {
        root: sema.SymbolRef,
        path: []const Step = &.{},

        pub fn eql(x: Var, y: Var) bool {
            if (x.root != y.root or x.path.len != y.path.len) return false;
            for (x.path, y.path) |p, q| if (!p.api.sameApi(q.api) or !std.mem.eql(u8, p.name, q.name)) return false;
            return true;
        }

        /// The bounds the body states of it: none where it names no such
        /// associated type.
        pub fn bounds(v: Var, ctx: *const SemContext) sema.Apis {
            const at = v.symbol(ctx) orelse return .empty;
            return sema.implied(sema.symbolAt(ctx, at).apis);
        }

        /// The type parameter or associated type it is; null where the
        /// body names no such associated type.
        fn symbol(v: Var, ctx: *const SemContext) ?sema.SymbolRef {
            const home = sema.homeOf(ctx, v.root);
            var at = v.root.sym;
            for (v.path) |step| {
                at = for (home.symbols.items[at].assoc) |x| {
                    const of = home.symbols.items[x].assoc_of orelse continue;
                    if (of.api.sameApi(step.api) and std.mem.eql(u8, of.name, step.name)) break x;
                } else return null;
            }
            return home.ref(at);
        }
    };
    pub const Step = struct { api: sema.AssocApi, name: []const u8 };

    /// What a generic type's parameters stand for: `args`, written in
    /// `ctx`, whose own parameters `outer` gives; null in the body.
    const Env = struct { params: []const sema.SymbolRef, args: []const TypeId, ctx: *const SemContext, outer: ?*const Env };
    const Given = union(enum) { variable: Var, ty: Written };
    /// A type written in `ctx`, whose type parameters `env` gives.
    const Written = struct { ctx: *const SemContext, ty: TypeId, env: ?*const Env };

    pub fn walk(self: *Held, ctx: *const SemContext, ty: TypeId, env: ?*const Env) std.mem.Allocator.Error!void {
        if (self.unread != null) return;
        switch (ctx.types.get(ty)) {
            .type_var => |v| switch (try self.given(ctx, v, env) orelse return) {
                .variable => |x| {
                    for (self.out.items) |y| if (x.eql(y)) return;
                    try self.out.append(self.a, x);
                },
                .ty => |t| try self.walk(t.ctx, t.ty, t.env),
            },
            .optional, .range => |inner| try self.walk(ctx, inner, env),
            .fallible => |inner| try self.walk(ctx, inner.ok, env),
            .array => |arr| try self.walk(ctx, arr.elem, env),
            .results => |parts| for (parts) |part| try self.walk(ctx, part, env),
            .parameterized_nominal => |pn| {
                const sym = sema.symbolAt(ctx, pn.sym);
                if (pn.sym.module_id == sema.builtin_module) {
                    for (pn.args) |arg| try self.walk(ctx, arg, env);
                    return;
                }
                if (sema.isAlias(sym.*)) return self.mark("an imported generic type");
                // A type inside itself adds nothing its first visit
                // doesn't find: the same type once its parameters are
                // given, not one written the same (`P[P[M]]`, whose
                // field is an `R[T]`, holds an `R[P[M]]` and an `R[M]`).
                const here: Written = .{ .ctx = ctx, .ty = ty, .env = env };
                for (self.open.items) |x| if (try self.same(x, here)) return;
                if (self.open.items.len > 32) return self.mark("a type nested too deep");
                try self.open.append(self.a, here);
                defer _ = self.open.pop();
                const inside: Env = .{ .params = sema.paramRefs(ctx, pn.sym), .args = pn.args, .ctx = ctx, .outer = env };
                const home = sema.homeOf(ctx, pn.sym);
                for (sym.fields orelse return self.mark("a generic type of no known fields")) |*f| {
                    for (sema.dataFields(f)) |d| try self.walk(home, d.ty, &inside);
                }
            },
            // A view, a handle, or a function holds no value of the type
            // it leads to.
            else => {},
        }
    }

    /// Whether a value of `ty` stores a write view (Core §5): `inside`
    /// when it is itself a part of a stored value. A type parameter of
    /// the body stores none here, but one of `writes`: each instance
    /// answers for its own.
    pub fn storesWrite(self: *Held, ctx: *const SemContext, ty: TypeId, given_env: ?*const Env, inside: bool) std.mem.Allocator.Error!bool {
        if (self.endless) return false;
        const env = if (ctx.typeInfo(ty).has_type_var) given_env else null;
        switch (ctx.types.get(ty)) {
            .write_view => |inner| return inside or try self.storesWrite(ctx, inner, env, false),
            .read_view => |inner| return self.storesWrite(ctx, inner, env, false),
            .optional => |inner| return self.storesWrite(ctx, inner, env, inside),
            .fallible => |f| return self.storesWrite(ctx, f.ok, env, inside),
            .results => |parts| {
                for (parts) |part| if (try self.storesWrite(ctx, part, env, inside)) return true;
                return false;
            },
            .shared, .weak, .range => |inner| return self.storesWrite(ctx, inner, env, true),
            .slice => |x| return self.storesWrite(ctx, x.elem, env, true),
            .array => |arr| return self.storesWrite(ctx, arr.elem, env, true),
            .type_var => |v| switch (try self.given(ctx, v, env) orelse {
                self.mark("an associated type that was not found");
                return false;
            }) {
                .variable => |x| return inside and for (self.writes) |w| {
                    if (x.eql(w)) break true;
                } else false,
                .ty => |t| return self.storesWrite(t.ctx, t.ty, t.env, inside),
            },
            inline .nominal, .parameterized_nominal => |n, tag| {
                const generic = tag == .parameterized_nominal;
                const r = if (generic) n.sym else n;
                // Each type once: what it stores its first visit finds.
                if (env == null) {
                    if ((try self.seen.getOrPut(self.a, .{ .ctx = ctx, .ty = ty })).found_existing) return false;
                } else {
                    const here: Written = .{ .ctx = ctx, .ty = ty, .env = env };
                    for (self.open.items) |x| if (try self.same(x, here)) return false;
                    // `A[T]` with an `A[List[T]]` in it has no last type.
                    var depth: u32 = 0;
                    var e = env;
                    while (e) |x| : (e = x.outer) depth += 1;
                    if (depth > 32) {
                        self.endless = true;
                        self.mark("a type nested too deep");
                        return false;
                    }
                    try self.open.append(self.a, here);
                }
                if (generic) for (n.args) |arg| if (try self.storesWrite(ctx, arg, env, true)) return true;
                if (r.module_id == sema.builtin_module) return false;
                const inner: ?*const Env = if (generic) blk: {
                    const e = try self.a.create(Env);
                    e.* = .{ .params = sema.paramRefs(ctx, r), .args = n.args, .ctx = ctx, .outer = env };
                    break :blk e;
                } else null;
                const home = sema.homeOf(ctx, r);
                for (sema.symbolAt(ctx, r).fields orelse return false) |*f| {
                    for (sema.dataFields(f)) |d| if (try self.storesWrite(home, d.ty, inner, true)) return true;
                }
                return false;
            },
            // A function's parameters and result are not parts of it.
            else => return false,
        }
    }

    /// Whether `p` and `q` are one type in the body.
    fn same(self: *Held, p: Written, q: Written) std.mem.Allocator.Error!bool {
        const x = try self.resolved(p) orelse return false;
        const y = try self.resolved(q) orelse return false;
        if (x == .variable or y == .variable) return x == .variable and y == .variable and x.variable.eql(y.variable);
        const s = x.ty;
        const t = y.ty;
        if (!s.ctx.typeInfo(s.ty).has_type_var or !t.ctx.typeInfo(t.ty).has_type_var) return s.ty == t.ty;
        const a = s.ctx.types.get(s.ty);
        const b = t.ctx.types.get(t.ty);
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        if (a == .parameterized_nominal and a.parameterized_nominal.sym != b.parameterized_nominal.sym) return false;
        var i = sema.typeChildren(s.ctx, s.ty);
        var j = sema.typeChildren(t.ctx, t.ty);
        while (i.next()) |c| {
            const d = j.next() orelse return false;
            if (!try self.same(.{ .ctx = s.ctx, .ty = c, .env = s.env }, .{ .ctx = t.ctx, .ty = d, .env = t.env })) return false;
        }
        return j.next() == null;
    }

    fn resolved(self: *Held, t: Written) std.mem.Allocator.Error!?Given {
        return switch (t.ctx.types.get(t.ty)) {
            .type_var => |v| try self.given(t.ctx, v, t.env),
            else => .{ .ty = t },
        };
    }

    /// What `v`, written in `ctx`, stands for in the body.
    fn given(self: *Held, ctx: *const SemContext, v: sema.SymbolRef, env: ?*const Env) std.mem.Allocator.Error!?Given {
        if (env) |e| for (e.params, 0..) |p, i| if (p == v and i < e.args.len) return switch (e.ctx.types.get(e.args[i])) {
            .type_var => |w| try self.given(e.ctx, w, e.outer),
            else => .{ .ty = .{ .ctx = e.ctx, .ty = e.args[i], .env = e.outer } },
        };
        const home = sema.homeOf(ctx, v);
        const of = home.symbols.items[v.sym].assoc_of orelse {
            if (env != null) self.mark("a type parameter no instance gives");
            return if (env != null) null else .{ .variable = .{ .root = v } };
        };
        switch (try self.given(ctx, home.ref(of.base), env) orelse return null) {
            .variable => |base| {
                const path = try self.a.alloc(Step, base.path.len + 1);
                @memcpy(path[0..base.path.len], base.path);
                path[base.path.len] = .{ .api = of.api, .name = of.name };
                return .{ .variable = .{ .root = base.root, .path = path } };
            },
            .ty => |t| {
                // A type with no type parameter in it gives an item with
                // none either.
                if (t.ctx.typeInfo(t.ty).has_type_var) {
                    self.mark("what a generic type gives an associated type");
                    return null;
                }
                const item = t.ctx.program_types.assoc_at.get(.{ .assoc = v, .base = t.ty }) orelse return null;
                return .{ .ty = .{ .ctx = t.ctx, .ty = item, .env = null } };
            },
        }
    }

    fn mark(self: *Held, why: []const u8) void {
        if (self.unread == null) self.unread = why;
    }
};

/// What a view may point into, and which values may lead there (Core
/// sentence 7: "a call passes on only the loans its signature shows";
/// "a view reached through another view carries that view's loans, not
/// a loan on its holder"). The memory a view points into has a type: a
/// `?T` or `!T` a `T`, a `[]T` or `![]T` its `T` elements, a `?String` a
/// String's or a literal's bytes. A closure, a callable view, a type
/// parameter, and a type not known may point anywhere; a function value
/// held in a value, which holds nothing (Core §7), points nowhere.
pub const Reach = struct {
    a: std.mem.Allocator,

    /// A type, spelled the same in every module: a declared type as
    /// where it is declared, any other by its structure.
    fn key(self: *Reach, ctx: *const SemContext, ty: TypeId, subst: ?*const Subst) std.mem.Allocator.Error![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.a);
        spell(&out.writer, ctx, ty, subst, 0) catch return error.OutOfMemory;
        return out.written();
    }

    fn spell(w: *std.Io.Writer, ctx: *const SemContext, ty: TypeId, subst: ?*const Subst, depth: u32) std.Io.Writer.Error!void {
        if (depth > 32) return w.writeAll("...");
        const t = ctx.types.get(ty);
        switch (t) {
            .nominal => |n| if (!ctx.owns(n)) try w.print("N{d}.{d}", .{ n.module_id, n.sym }) else if (n == ctx.builtins.endian) try w.writeAll("Endian") else try w.print("N{d}.{d}", .{ ctx.module_id, n.sym }),
            .parameterized_nominal => |pn| {
                const sym = sema.symbolAt(ctx, pn.sym);
                if (sym.decl_pos == sema.builtin_decl_pos) try w.print("{s}[", .{sym.name}) else try w.print("G{d}.{d}[", .{ pn.sym.module_id, pn.sym.sym });
                for (pn.args) |arg| {
                    try spell(w, ctx, arg, subst, depth + 1);
                    try w.writeAll(",");
                }
                try w.writeAll("]");
            },
            .type_var => |sym| if (subst) |s| if (s.lookup(sym)) |b| return spell(w, b.ctx, b.ty, null, depth + 1),
            .read_view, .write_view, .optional, .shared, .weak => |inner| {
                try w.print("{s}(", .{@tagName(t)});
                try spell(w, ctx, inner, subst, depth + 1);
                try w.writeAll(")");
            },
            .fallible => |f| {
                try w.writeAll("fallible(");
                try spell(w, ctx, f.ok, subst, depth + 1);
                try w.writeAll(")");
            },
            .slice => |s| {
                try w.writeAll("slice(");
                try spell(w, ctx, s.elem, subst, depth + 1);
                try w.writeAll(")");
            },
            .array => |arr| {
                try w.writeAll("array(");
                try spell(w, ctx, arr.elem, subst, depth + 1);
                try w.writeAll(")");
            },
            .results => |rs| {
                try w.writeAll("results(");
                for (rs) |part| {
                    try spell(w, ctx, part, subst, depth + 1);
                    try w.writeAll(",");
                }
                try w.writeAll(")");
            },
            .int => |i| try w.print("int{d}{s}", .{ i.bits, if (i.signed) "s" else "u" }),
            .float => |f| try w.print("float{d}", .{f.bits}),
            else => try w.writeAll(@tagName(t)),
        }
        if (t == .type_var) try w.writeAll("T?");
    }

    /// A generic type's parameters bound to an instance's arguments.
    const Subst = struct {
        params: []const sema.SymbolRef,
        args: []const TypeId,
        ctx: *const SemContext,
        outer: ?*const Subst,

        const Bound = struct { ctx: *const SemContext, ty: TypeId };

        fn lookup(self: *const Subst, sym: sema.SymbolRef) ?Bound {
            for (self.params, 0..) |p, i| if (p == sym and i < self.args.len) return .{ .ctx = self.ctx, .ty = self.args[i] };
            // An associated type is the one its base's type gives.
            const home = sema.homeOf(self.ctx, sym);
            const of = home.symbols.items[sym.sym].assoc_of orelse return null;
            var base = self.lookup(home.ref(of.base)) orelse return null;
            var outer = self.outer;
            while (outer) |o| : (outer = o.outer) switch (base.ctx.types.get(base.ty)) {
                .type_var => |v| base = o.lookup(v) orelse return null,
                else => break,
            };
            return .{ .ctx = base.ctx, .ty = self.ctx.program_types.assoc_at.get(.{ .assoc = home.ref(sym.sym), .base = base.ty }) orelse return null };
        }
    };

    /// What views of a type point into.
    const Targets = struct {
        any: bool = false,
        bytes: bool = false,
        types: std.ArrayList([]const u8) = .empty,
        /// Types a slice views: an element of an array, a slice, or a
        /// built-in container, never a field.
        elems: std.ArrayList([]const u8) = .empty,
    };

    /// One type to walk: in its module, under a generic instance's
    /// bindings, and how it was reached.
    /// `held`: a part of a value, never a binding of its own, so a
    /// function type there is a function value, not a stack closure.
    const Node = struct { ctx: *const SemContext, ty: TypeId, subst: ?*const Subst = null, past_read: bool = false, past_view: bool = false, elem: bool = false, held: bool = false };

    /// The parts a value of `n` holds by value.
    fn parts(self: *Reach, n: Node, out: *std.ArrayList(Node)) std.mem.Allocator.Error!void {
        const start = out.items.len;
        defer for (out.items[start..]) |*part| {
            part.held = true;
        };
        const ctx = n.ctx;
        switch (ctx.types.get(n.ty)) {
            .optional, .shared, .weak => |inner| try out.append(self.a, .{ .ctx = ctx, .ty = inner, .subst = n.subst, .past_read = n.past_read, .past_view = n.past_view }),
            .fallible => |inner| try out.append(self.a, .{ .ctx = ctx, .ty = inner.ok, .subst = n.subst, .past_read = n.past_read, .past_view = n.past_view }),
            .array => |arr| try out.append(self.a, .{ .ctx = ctx, .ty = arr.elem, .subst = n.subst, .past_read = n.past_read, .past_view = n.past_view, .elem = true }),
            // Several results, each held by value as a field is.
            .results => |rs| for (rs) |r| try out.append(self.a, .{ .ctx = ctx, .ty = r, .subst = n.subst, .past_read = n.past_read, .past_view = n.past_view }),
            .type_var => |sym| if (n.subst) |s| if (s.lookup(sym)) |b| try out.append(self.a, .{ .ctx = b.ctx, .ty = b.ty, .subst = s.outer, .past_read = n.past_read, .past_view = n.past_view }),
            .nominal => |in| if (ctx.owns(in)) try self.fieldsOf(ctx, in.sym, n, null, out) else {
                const foreign = ctx.foreign_semas.get(in.module_id) orelse return;
                try self.fieldsOf(foreign, in.sym, n, null, out);
            },
            .parameterized_nominal => |pn| {
                const home = sema.homeOf(ctx, pn.sym);
                const sym = home.symbols.items[pn.sym.sym];
                const s = try self.a.create(Subst);
                s.* = .{ .params = sema.paramRefs(ctx, pn.sym), .args = pn.args, .ctx = ctx, .outer = n.subst };
                // A built-in generic holds its arguments' values (a
                // List's buffer, a Box's value, a Cell's).
                if (sym.decl_pos == sema.builtin_decl_pos) {
                    for (pn.args) |arg| try out.append(self.a, .{ .ctx = ctx, .ty = arg, .subst = n.subst, .past_read = n.past_read, .past_view = n.past_view, .elem = true });
                }
                try self.fieldsOf(home, pn.sym.sym, n, s, out);
            },
            else => {},
        }
    }

    fn fieldsOf(self: *Reach, ctx: *const SemContext, sym_id: sema.SymbolId, n: Node, s: ?*const Subst, out: *std.ArrayList(Node)) std.mem.Allocator.Error!void {
        const sym = ctx.symbols.items[sym_id];
        for (sym.fields orelse &.{}) |*f| {
            for (sema.dataFields(f)) |d| try out.append(self.a, .{ .ctx = ctx, .ty = d.ty, .subst = s, .past_read = n.past_read, .past_view = n.past_view });
        }
        // A union of error sets holds an error of each of its sets, as an
        // enum of them (Core §2, "A failure moves its error").
        for (sym.error_parts orelse &.{}) |part| try out.append(self.a, .{ .ctx = ctx, .ty = part, .subst = s, .past_read = n.past_read, .past_view = n.past_view });
    }

    /// `n`, or what the type parameter it is stands for.
    fn bound(n: Node) Node {
        var m = n;
        while (true) switch (m.ctx.types.get(m.ty)) {
            .type_var => |sym| {
                const s = m.subst orelse return m;
                const b = s.lookup(sym) orelse return m;
                m = .{ .ctx = b.ctx, .ty = b.ty, .subst = s.outer, .past_read = m.past_read, .past_view = m.past_view, .elem = m.elem, .held = m.held };
            },
            else => return m,
        };
    }

    /// Whether `n` may stand for anything: an API object hides a value of
    /// any type that provides its API (Core §4), and a closure's
    /// environment, or a callable view `?fun` of one, holds captures its
    /// type does not show (Core §7). A function type held in a value is a
    /// function value, a named function's address, which holds nothing
    /// (Core §7, "A function value is an address"): no value holds a
    /// stack closure. A task, and a set of them, keeps every loan its
    /// calls were given, whose types its own does not show
    /// (docs/design/concurrency.md, "Where a task may go").
    fn anything(n: Node) bool {
        return switch (n.ctx.types.get(n.ty)) {
            .function => !n.held,
            .callable, .api_object, .invalid, .unknown, .stand_in => true,
            .parameterized_nominal => |pn| pn.sym == n.ctx.builtins.task or pn.sym == n.ctx.builtins.tasks,
            .type_var => |sym| if (n.subst) |s| s.lookup(sym) == null else true,
            else => false,
        };
    }

    fn targetsOf(self: *Reach, ctx: *const SemContext, view: TypeId) std.mem.Allocator.Error!Targets {
        return self.targetsUnder(ctx, view, null);
    }

    /// `targetsOf` a type written under a generic instance's bindings.
    fn targetsUnder(self: *Reach, ctx: *const SemContext, view: TypeId, subst: ?*const Subst) std.mem.Allocator.Error!Targets {
        var t: Targets = .{};
        var work: std.ArrayList(Node) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        try work.append(self.a, .{ .ctx = ctx, .ty = view, .subst = subst });
        while (work.pop()) |popped| {
            const n = bound(popped);
            if (anything(n)) {
                t.any = true;
                continue;
            }
            const k = try self.key(n.ctx, n.ty, n.subst);
            if ((try seen.getOrPut(self.a, k)).found_existing) continue;
            // A var carries the loans of what its views view, and of what
            // the views there view in turn: each target's own views point
            // into more targets.
            const target: ?Node = switch (n.ctx.types.get(n.ty)) {
                .read_view => |inner| .{ .ctx = n.ctx, .ty = inner, .subst = n.subst },
                // A `![]T` points at its elements.
                .write_view => |inner| switch (n.ctx.types.get(inner)) {
                    .slice => |sl| .{ .ctx = n.ctx, .ty = sl.elem, .subst = n.subst, .elem = true },
                    else => .{ .ctx = n.ctx, .ty = inner, .subst = n.subst },
                },
                .slice => |sl| .{ .ctx = n.ctx, .ty = sl.elem, .subst = n.subst, .elem = true },
                .string_view => blk: {
                    t.bytes = true;
                    break :blk null;
                },
                else => blk: {
                    try self.parts(n, &work);
                    break :blk null;
                },
            };
            if (target) |x| {
                // A read view of a `T` bound to `String` is a `?String`,
                // which views the text's bytes.
                const b = bound(x);
                if (n.ctx.types.get(n.ty) == .read_view and !b.elem and b.ctx.types.get(b.ty) == .string) t.bytes = true;
                try self.addTarget(&t, x);
                try work.append(self.a, x);
            }
        }
        return t;
    }

    fn addTarget(self: *Reach, t: *Targets, n: Node) std.mem.Allocator.Error!void {
        if (anything(n)) {
            t.any = true;
            return;
        }
        try (if (n.elem) &t.elems else &t.types).append(self.a, try self.key(n.ctx, n.ty, n.subst));
    }

    /// How a value of `holder` reaches memory `t` names: `owned`
    /// (through what it holds by value or a write view), `viewed` (only
    /// past some view), each when it does.
    const Found = struct { owned: bool = false, viewed: bool = false };

    fn walk(self: *Reach, ctx: *const SemContext, holder: TypeId, t: Targets) std.mem.Allocator.Error!Found {
        return self.walkAt(ctx, holder, t, null);
    }

    /// `walk`, with the type parameters `holder` names bound by `subst`.
    fn walkAt(self: *Reach, ctx: *const SemContext, holder: TypeId, t: Targets, subst: ?*const Subst) std.mem.Allocator.Error!Found {
        var r: Found = .{};
        if (!t.any and !t.bytes and t.types.items.len == 0 and t.elems.items.len == 0) return r;
        var work: std.ArrayList(Node) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        try work.append(self.a, .{ .ctx = ctx, .ty = holder, .subst = subst });
        while (work.pop()) |popped| {
            const n = bound(popped);
            const hit = anything(n) or t.any or blk: {
                const k = try self.key(n.ctx, n.ty, n.subst);
                for (t.types.items) |x| if (std.mem.eql(u8, x, k)) break :blk true;
                if (n.elem) for (t.elems.items) |x| if (std.mem.eql(u8, x, k)) break :blk true;
                break :blk false;
            };
            if (hit) {
                if (!n.past_read) r.owned = true;
                if (n.past_view or anything(n)) r.viewed = true;
            }
            if (anything(n)) continue;
            // An `error` holds an error of any set, whose fields may be
            // of any type that holds no loan (Core §2): it may own what
            // any view points into, but views nothing itself.
            if (n.ctx.types.get(n.ty) == .any_error) {
                if (!n.past_read) r.owned = true;
                if (n.past_view) r.viewed = true;
                continue;
            }
            const k = try std.fmt.allocPrint(self.a, "{s}|{}{}{}", .{ try self.key(n.ctx, n.ty, n.subst), n.past_read, n.past_view, n.elem });
            if ((try seen.getOrPut(self.a, k)).found_existing) continue;
            switch (n.ctx.types.get(n.ty)) {
                .read_view => |inner| try work.append(self.a, .{ .ctx = n.ctx, .ty = inner, .subst = n.subst, .past_read = true, .past_view = true }),
                .slice => |sl| try work.append(self.a, .{ .ctx = n.ctx, .ty = sl.elem, .subst = n.subst, .past_read = true, .past_view = true, .elem = true }),
                .write_view => |inner| switch (n.ctx.types.get(inner)) {
                    .slice => |sl| try work.append(self.a, .{ .ctx = n.ctx, .ty = sl.elem, .subst = n.subst, .past_read = n.past_read, .past_view = true, .elem = true }),
                    else => try work.append(self.a, .{ .ctx = n.ctx, .ty = inner, .subst = n.subst, .past_read = n.past_read, .past_view = true }),
                },
                // Memory that may be anything holds text bytes too.
                .string_view => if (t.bytes or t.any) {
                    r.viewed = true;
                },
                .string => if (t.bytes) {
                    if (!n.past_read) r.owned = true;
                    if (n.past_view) r.viewed = true;
                },
                else => try self.parts(n, &work),
            }
        }
        return r;
    }

    /// Whether a value of type `holder` may itself own, or reach through
    /// a write view, memory a value of type `view` points into: if not,
    /// such a value reached from it points into memory the read views it
    /// holds see, whose loans it holds.
    pub fn owns(self: *Reach, ctx: *const SemContext, holder: TypeId, view: TypeId) std.mem.Allocator.Error!bool {
        return (try self.walk(ctx, holder, try self.targetsOf(ctx, view))).owned;
    }

    /// Whether a slice that a value of type `view` holds may view elements
    /// a value of type `holder` owns, or reaches through a write view. What
    /// a closure or a task holds, its type does not show.
    pub fn ownsSliced(self: *Reach, ctx: *const SemContext, holder: TypeId, view: TypeId) std.mem.Allocator.Error!bool {
        const t = try self.targetsOf(ctx, view);
        return (try self.walk(ctx, holder, .{ .any = t.any, .elems = t.elems })).owned;
    }

    /// `owns`, for a view of a value of type `pointee` (a `?T` of a `T`):
    /// it points at the value itself, as well as into what the value's
    /// own views point into.
    pub fn ownsPointee(self: *Reach, ctx: *const SemContext, holder: TypeId, pointee: TypeId) std.mem.Allocator.Error!bool {
        var t = try self.targetsOf(ctx, pointee);
        try self.addTarget(&t, .{ .ctx = ctx, .ty = pointee });
        if (ctx.types.get(pointee) == .string) t.bytes = true;
        return (try self.walk(ctx, holder, t)).owned;
    }

    /// Whether an argument for a parameter of type `param` may lead to
    /// memory a value of type `view` points into, past a view: the
    /// parameter's own memory is the callee's.
    pub fn leads(self: *Reach, ctx: *const SemContext, param: TypeId, view: TypeId) std.mem.Allocator.Error!bool {
        return (try self.walk(ctx, param, try self.targetsOf(ctx, view))).viewed;
    }

    /// Whether a call with parameters `params` may store an argument for
    /// `params[i]` in what a write parameter leads to: memory past a
    /// write view, which the call may put any value of its slots' types
    /// in.
    pub fn stores(self: *Reach, ctx: *const SemContext, params: []const TypeId, i: usize) std.mem.Allocator.Error!bool {
        return self.storesAt(ctx, params, i, &.{}, ctx, &.{});
    }

    /// `stores`, where the type parameters `tparams` the parameters name
    /// are `args`, types of `args_ctx`: a generic declaration's signature
    /// at one of its instances.
    pub fn storesAt(self: *Reach, ctx: *const SemContext, params: []const TypeId, i: usize, tparams: []const sema.SymbolRef, args_ctx: *const SemContext, args: []const TypeId) std.mem.Allocator.Error!bool {
        const at: Subst = .{ .params = tparams, .args = args, .ctx = args_ctx, .outer = null };
        const subst: ?*const Subst = if (tparams.len > 0) &at else null;
        var t: Targets = .{};
        for (params) |p| try self.writable(ctx, p, &t, subst);
        return (try self.walkAt(ctx, params[i], t, subst)).viewed;
    }

    /// Add to `t` what views held in memory a value of `ty` reaches past
    /// a write view point into.
    fn writable(self: *Reach, ctx: *const SemContext, ty: TypeId, t: *Targets, subst: ?*const Subst) std.mem.Allocator.Error!void {
        var work: std.ArrayList(Node) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        try work.append(self.a, .{ .ctx = ctx, .ty = ty, .subst = subst });
        while (work.pop()) |popped| {
            const n = bound(popped);
            if (anything(n)) {
                if (n.past_view) t.any = true;
                continue;
            }
            const k = try std.fmt.allocPrint(self.a, "{s}|{}", .{ try self.key(n.ctx, n.ty, n.subst), n.past_view });
            if ((try seen.getOrPut(self.a, k)).found_existing) continue;
            const tt = n.ctx.types.get(n.ty);
            // A slot in written memory may get any value of its type.
            if (n.past_view) switch (tt) {
                .read_view, .write_view, .slice, .string_view => {
                    const v = try self.targetsUnder(n.ctx, n.ty, n.subst);
                    if (v.any) t.any = true;
                    if (v.bytes) t.bytes = true;
                    try t.types.appendSlice(self.a, v.types.items);
                    try t.elems.appendSlice(self.a, v.elems.items);
                },
                else => {},
            };
            switch (tt) {
                .write_view => |inner| {
                    const elem = switch (n.ctx.types.get(inner)) {
                        .slice => |sl| sl.elem,
                        else => inner,
                    };
                    try work.append(self.a, .{ .ctx = n.ctx, .ty = elem, .subst = n.subst, .past_view = true });
                },
                .read_view, .slice, .string_view => {},
                // What a handle holds is only read, but a handle stored in
                // a slot brings what its box holds.
                .shared, .weak => |inner| if (n.past_view) {
                    const v = try self.targetsUnder(n.ctx, inner, n.subst);
                    if (v.any) t.any = true;
                    if (v.bytes) t.bytes = true;
                    try t.types.appendSlice(self.a, v.types.items);
                    try t.elems.appendSlice(self.a, v.elems.items);
                },
                else => try self.parts(n, &work),
            }
        }
    }
};
