//! Whether both sides of every call agree on what is handed on beside the
//! arguments the program writes: a check of its own, before anything is
//! emitted (docs/internals/INTERNALS.md, "What a call hands on").
//!
//! A generic takes more than its brackets say: after each type a table for
//! every API that the type parameter's bounds reach, and an answer for each
//! `$plain` it asks. `sema.handedFor` lists them, and the parameters emit
//! writes and the arguments every call passes are read from that one list.
//! A mistake in the list would be made on both sides alike, and Zig, which
//! sees two types where two tables are swapped, could take it. So this pass
//! reads the declarations again and asks of every item by its identity,
//! never by its place: the module and the declaration of an API, the
//! declaration of an associated type, the type a table is of.
//!
//! In two halves, since a call through an API does not know which method it
//! reaches: what a call, a type, a table, or a default is given against
//! what its declaration takes (`given`), and the method of an API against
//! each method that a conformance puts in its place (`meets`).
//!
//! The rule it holds each to, whatever the parameter is of (a function, a
//! type, a method, an addition, an API's `Self`): a type parameter takes one
//! table of each API of a program's own that its bounds name, or that one of
//! those builds on, and one answer for itself and for each associated type
//! of it that a `$plain` asks of; a compile-time value and an error set take
//! nothing. A method has the types that its API's method has, once the
//! API's `Self` is the type, a compile-time parameter is the method's own in
//! its place, and an associated type, at any depth, is what its base gives
//! it. Where the declarations it needs are not at hand it says so (`doubt`),
//! and nothing is built either: Zig's own check, still to come, sees neither
//! `Sends`, `keeps`, `from`, and `once`, nor two types that are one in Zig.
//!
//! It shares no code with the list: `sema.handedFor`, `reachedApis`,
//! `apiClosure`, `argWitnesses`, `sameBounds`, and `methodLack` are what it
//! checks. Of these it calls only `handedFor` and `reachedApis`, for the
//! order that emit writes, and judges what they give.

const std = @import("std");
const sema = @import("sema.zig");

const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;
const SymbolRef = sema.SymbolRef;
const TypeId = sema.TypeId;
const ApiRef = sema.ApiRef;
const Error = std.mem.Allocator.Error;

/// What `wrong` finds, as the text of an internal error. Where it is not
/// `sure`, the pass could not tell (`Pass.doubt`), which is a fault of the
/// compiler and none of the program's. Either stops the build.
pub const Found = struct { text: []const u8, sure: bool };

/// What is wrong in module `ctx`, checked and accepted; null where every
/// item reaches the entry it is for.
pub fn wrong(allocator: std.mem.Allocator, ctx: *SemContext) Error!?Found {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var p: Pass = .{ .ctx = ctx, .a = arena.allocator() };
    p.module() catch |err| switch (err) {
        error.Wrong => return .{ .text = try allocator.dupe(u8, p.text), .sure = true },
        error.OutOfMemory => return error.OutOfMemory,
    };
    return if (p.doubted.len == 0) null else .{ .text = try allocator.dupe(u8, p.doubted), .sure = false };
}

const Pass = struct {
    ctx: *SemContext,
    a: std.mem.Allocator,
    text: []const u8 = "",
    /// The first thing it could not tell.
    doubted: []const u8 = "",
    /// The tables verified, each once.
    seen: std.AutoHashMapUnmanaged(sema.WitnessKey, void) = .empty,

    const Fault = Error || error{Wrong};

    fn fault(p: *Pass, comptime fmt: []const u8, args: anytype) Fault {
        p.text = try std.fmt.allocPrint(p.a, fmt, args);
        return error.Wrong;
    }

    fn doubt(p: *Pass, comptime fmt: []const u8, args: anytype) Error!void {
        if (p.doubted.len == 0) p.doubted = try std.fmt.allocPrint(p.a, "the compiler cannot tell " ++ fmt, args);
    }

    fn module(p: *Pass) Fault!void {
        const ctx = p.ctx;
        var calls = ctx.facts.generic_calls.valueIterator();
        while (calls.next()) |c| {
            if (c.params.len != c.type_args.len) {
                try p.doubt("what a call with {d} type arguments for {d} parameters hands on", .{ c.type_args.len, c.params.len });
                continue;
            }
            try p.given("a call", c.params, c.type_args, c.witnesses, c.plain);
        }
        var owned = ctx.facts.owner_witnesses.valueIterator();
        while (owned.next()) |w| try p.givenOwner(w.*);
        var types = ctx.type_witnesses.iterator();
        while (types.next()) |t| {
            const pn = ctx.types.get(t.key_ptr.*).parameterized_nominal;
            try p.given(try p.shown(t.key_ptr.*), try p.paramsOf(pn.sym), pn.args, t.value_ptr.*, ctx.type_plain_bits.get(t.key_ptr.*) orelse &.{});
        }
        var bits = ctx.type_plain_bits.iterator();
        while (bits.next()) |t| {
            if (ctx.type_witnesses.contains(t.key_ptr.*)) continue;
            const pn = ctx.types.get(t.key_ptr.*).parameterized_nominal;
            try p.given(try p.shown(t.key_ptr.*), try p.paramsOf(pn.sym), pn.args, &.{}, t.value_ptr.*);
        }
        var reached = ctx.facts.dispatch.iterator();
        while (reached.next()) |d| switch (d.value_ptr.*) {
            .static => |s| try p.tableOf("a call's method", s.witness, null, s.api),
            .dynamic => |y| try p.entry(y),
            .direct => {},
        };
        var erased = ctx.facts.erasures.valueIterator();
        while (erased.next()) |e| try p.tableOf("an API object", e.witness, e.from, e.api);
        for (ctx.conformances.items, 0..) |conf, i| try p.conformance(conf, @intCast(i));
    }

    fn shown(p: *Pass, ty: TypeId) Error![]const u8 {
        return std.fmt.allocPrint(p.a, "`{s}`", .{try sema.formatType(p.ctx, ty)});
    }

    // -- what is given against what is taken --------------------------------

    /// Whether what follows each of `args` is what parameter `params[i]`
    /// takes there.
    fn given(p: *Pass, what: []const u8, params: []const SymbolRef, args: []const TypeId, tables: []const sema.ArgWitness, answers: []const sema.PlainArg) Fault!void {
        var t: usize = 0;
        var n: usize = 0;
        for (params, 0..) |r, i| {
            if (r.sym == sema.symbol_invalid) continue;
            const home = (try p.homeOf(r)) orelse continue;
            for (try p.takes(home, r.sym)) |h| switch (h) {
                .table => |api| {
                    if (t >= tables.len or tables[t].arg != i) return p.fault("{s} passes no table of `{s}` for `{s}`", .{ what, p.apiShown(api), home.symbols.items[r.sym].name });
                    try p.tableOf(what, tables[t].witness, args[i], api);
                    t += 1;
                },
                .plain => |of| {
                    const taken = home.symbols.items[of].assoc_of;
                    if (n >= answers.len or answers[n].arg != i or !sameQuestion(answers[n].of, taken)) return p.fault("{s} passes the answer to another `$plain` than that of `{s}`", .{ what, home.symbols.items[of].name });
                    n += 1;
                },
            };
        }
        if (t != tables.len) return p.fault("{s} passes {d} tables where {d} are taken", .{ what, tables.len, t });
        if (n != answers.len) return p.fault("{s} passes {d} answers to `$plain` where {d} are taken", .{ what, answers.len, n });
    }

    /// `given` of the tables a method under bounds on its type's parameters
    /// takes.
    fn givenOwner(p: *Pass, w: sema.OwnerWitnesses) Fault!void {
        var t: usize = 0;
        for (w.bounds) |b| {
            var want = try p.reads(p.ctx, b.user_apis);
            const list = try sema.reachedApis(p.ctx, p.a, b.user_apis);
            if (list.len != want.count()) return p.fault("a method under a bound takes {d} tables, and it reaches {d} APIs", .{ list.len, want.count() });
            for (list) |api| {
                const at = want.getPtr(api) orelse return p.fault("a method under a bound takes a table of `{s}`, which no bound of it reaches", .{p.apiShown(api)});
                if (at.*) return p.fault("a method under a bound takes two tables of `{s}`", .{p.apiShown(api)});
                at.* = true;
                if (t >= w.witnesses.len) return p.fault("a call of a method under a bound passes no table of `{s}`", .{p.apiShown(api)});
                try p.tableOf("a call of a method under a bound", w.witnesses[t], w.args[b.param], api);
                t += 1;
            }
        }
        if (t != w.witnesses.len) return p.fault("a call of a method under a bound passes {d} tables where {d} are taken", .{ w.witnesses.len, t });
    }

    /// What type parameter `sym` of `home` takes, in the order emit writes
    /// it, once it is each thing its declaration asks for and no other.
    fn takes(p: *Pass, home: *const SemContext, sym: SymbolId) Fault![]const sema.Handed {
        const s = home.symbols.items[sym];
        const list = try sema.handedFor(home, p.a, sym);
        var want = try p.reads(home, s.user_apis);
        var tables: usize = 0;
        var answers: usize = 0;
        for (list) |h| switch (h) {
            .table => |api| {
                const at = want.getPtr(api) orelse return p.fault("`{s}` takes a table of `{s}`, which no bound of it reaches", .{ s.name, p.apiShown(api) });
                if (at.*) return p.fault("`{s}` takes two tables of `{s}`", .{ s.name, p.apiShown(api) });
                at.* = true;
                tables += 1;
            },
            .plain => |of| {
                const asked = of == sym or std.mem.findScalar(SymbolId, s.assoc, of) != null;
                if (!asked or !home.plain_bits.contains(of)) return p.fault("`{s}` takes an answer to `$plain` that it does not ask", .{s.name});
                answers += 1;
            },
        };
        if (tables != want.count()) return p.fault("`{s}` takes {d} tables, and its bounds reach {d} APIs", .{ s.name, tables, want.count() });
        var asks: usize = @intFromBool(home.plain_bits.contains(sym));
        for (s.assoc) |of| asks += @intFromBool(home.plain_bits.contains(of));
        if (answers != asks) return p.fault("`{s}` takes {d} answers to `$plain`, and asks {d}", .{ s.name, answers, asks });
        return list;
    }

    fn tableOf(p: *Pass, what: []const u8, w: sema.Witness, ty: ?TypeId, api: ApiRef) Fault!void {
        if (!try p.isTableOf(w, ty orelse switch (w) {
            .param => null,
            .conformance => |c| c.ty,
        }, api)) return p.fault("{s} passes another table where that of `{s}` is taken", .{ what, p.apiShown(api) });
    }

    /// Whether `w` is a table by which `ty` (null: whatever type it is of)
    /// gives `api`.
    fn isTableOf(p: *Pass, w: sema.Witness, ty: ?TypeId, api: ApiRef) Fault!bool {
        const ctx = p.ctx;
        switch (w) {
            // Its own parameter's: of that type parameter, by the API the
            // parameter is named for.
            .param => |own| {
                if (own.api.module_id != api.module_id or own.api.sym != api.sym) return false;
                const t = ty orelse return true;
                return switch (ctx.types.get(t)) {
                    .type_var => |v| v == refIn(ctx, own.sym),
                    else => false,
                };
            },
            .conformance => |c| {
                if (ty) |t| if (t != c.ty) return false;
                const home = (try p.moduleOf(c.module_id)) orelse return true;
                if (c.index >= home.conformances.items.len) return false;
                const conf = home.conformances.items[c.index];
                if (!(try p.reads(home, &.{conf.api})).contains(api)) return false;
                if (!p.sameDecl(home, conf.ty, c.ty)) return false;
                const key: sema.WitnessKey = .{ .module_id = c.module_id, .index = c.index, .ty = c.ty };
                if ((try p.seen.getOrPut(p.a, key)).found_existing) return true;
                // Its own arguments, and what each hands on.
                const args = switch (ctx.types.get(c.ty)) {
                    .parameterized_nominal => |pn| pn.args,
                    .slot => |n| try p.a.dupe(TypeId, &.{n}),
                    else => return c.args.len == 0,
                };
                const params = if (conf.kind == .add) try p.refs(home, conf.params) else switch (home.types.get(conf.ty)) {
                    .parameterized_nominal => |pn| try p.paramsOf(pn.sym),
                    else => &.{},
                };
                if (params.len == 0) return c.args.len == 0;
                try p.given("a table", params, args, c.args, ctx.witness_bits.get(key) orelse &.{});
                return true;
            },
        }
    }

    /// Whether the entry of an API object's table that a call reaches is the
    /// method that the call's API declares: two APIs of the table may each
    /// declare one of its name.
    fn entry(p: *Pass, y: sema.Dispatch.Dynamic) Fault!void {
        const name = try std.fmt.allocPrint(p.a, "a call of `{s}.{s}` through an API object", .{ p.apiShown(y.api), y.method });
        const home = (try p.moduleOf(y.table.module_id)) orelse return;
        if (!(try p.reads(home, &.{y.table})).contains(y.api)) return p.fault("{s} names an API that its object does not give", .{name});
        const entries = home.object_tables.get(y.table.sym) orelse return p.fault("{s} finds no table", .{name});
        var named: usize = 0;
        var at: ?sema.TableEntry = null;
        for (entries) |e| {
            named += @intFromBool(std.mem.eql(u8, e.name, y.method));
            if (e.slot == y.slot) at = e;
        }
        const e = at orelse return p.fault("{s} finds no entry", .{name});
        const member = if (named > 1) try sema.apiMember(p.ctx, p.a, y.api, y.method) else y.method;
        if (!std.mem.eql(u8, e.name, y.method) or !std.mem.eql(u8, e.member, member) or e.self_mode != y.self_mode) return p.fault("{s} reaches the entry `{s}`", .{ name, e.member });
    }

    // -- the API's method against the method in its place -------------------

    /// The type's table of `conf`: it has each method that an API of it
    /// declares, once, and each is the type's own, or the default of the one
    /// API that declares it where the type gives none.
    fn conformance(p: *Pass, conf: sema.Conformance, index: u32) Fault!void {
        const ctx = p.ctx;
        const gives = if (conf.kind == .add) conf.methods else if (sema.nominalDecl(ctx, conf.ty)) |d| d.symbol().fields orelse &.{} else return;
        for ((try p.reads(ctx, &.{conf.api})).keys()) |api| {
            const home = (try p.moduleOf(api.module_id)) orelse continue;
            for (home.symbols.items[api.sym].fields orelse &.{}) |want| {
                if (!want.is_method) continue;
                var held: ?sema.WitnessMember = null;
                for (conf.members) |m| if (std.mem.eql(u8, m.name, want.name)) {
                    if (held != null) return p.fault("a table names `{s}` twice", .{want.name});
                    held = m;
                };
                const m = held orelse return p.fault("a table of `{s}` has no `{s}`", .{ p.apiShown(api), want.name });
                const right = switch (m.from) {
                    .own => conf.kind == .header,
                    .added => conf.kind == .add,
                    .default => |d| d.eql(api) and want.is_default and methodOf(gives, want.name) == null,
                };
                if (!right) return p.fault("a table holds another `{s}` than the one of `{s}`", .{ want.name, p.apiShown(api) });
            }
        }
        for (conf.members, 0..) |m, k| {
            const fields = switch (m.from) {
                .own, .added => gives,
                .default => |api| {
                    const home = (try p.moduleOf(api.module_id)) orelse continue;
                    const self = (home.symbols.items[api.sym].type_params orelse continue)[0];
                    const key: sema.DefaultsKey = .{ .index = index, .api = api };
                    try p.given("a default", &.{refIn(home, self)}, &.{conf.ty}, ctx.default_tables.get(key) orelse &.{}, ctx.default_bits.get(key) orelse &.{});
                    continue;
                },
            };
            const have = methodOf(fields, m.name) orelse return p.fault("a table names `{s}`, and no such method is there", .{m.name});
            var declared = false;
            for ((try p.reads(ctx, &.{conf.api})).keys()) |api| {
                const home = (try p.moduleOf(api.module_id)) orelse continue;
                const want = methodOf(home.symbols.items[api.sym].fields orelse continue, m.name) orelse continue;
                declared = true;
                const answered = ctx.unanswered.get(.{ .index = index, .member = @intCast(k) }) == null;
                try p.meets(conf, api, want, have, answered);
            }
            if (!declared) return p.fault("a table names `{s}`, which no API of it declares", .{m.name});
        }
    }

    /// Whether `have` takes and gives what `want`, the method of `api`, says
    /// a call passes and may count on, each compile-time parameter by its
    /// place in the brackets. `answered` is false where the build stops at a
    /// call for its `$plain` answers (`sema.Unanswered`).
    fn meets(p: *Pass, conf: sema.Conformance, api: ApiRef, want: sema.Field, have: sema.Field, answered: bool) Fault!void {
        const ctx = p.ctx;
        const w = switch (ctx.types.get(want.ty)) {
            .function => |f| f,
            else => return,
        };
        const h = switch (ctx.types.get(have.ty)) {
            .function => |f| f,
            else => return p.fault("`{s}` is no method", .{have.name}),
        };
        const at: Meeting = .{ .conf = conf, .api = api, .want = w.ct_syms, .have = h.ct_syms };
        const name = try std.fmt.allocPrint(p.a, "`{s}` in the place of `{s}.{s}`", .{ have.name, p.apiShown(api), want.name });
        if (want.self_mode != have.self_mode) return p.fault("{s} takes self another way", .{name});
        if (w.ct_params.len != h.ct_params.len) return p.fault("{s} takes another number of compile-time parameters", .{name});
        for (w.ct_params, h.ct_params) |x, y| {
            const xr = varOf(ctx, x) orelse {
                if (varOf(ctx, y) != null or !try p.same(at, x, y)) return p.fault("{s} takes another compile-time value", .{name});
                continue;
            };
            const yr = varOf(ctx, y) orelse return p.fault("{s} takes a value for a type", .{name});
            const xh = (try p.homeOf(xr)) orelse continue;
            const yh = (try p.homeOf(yr)) orelse continue;
            const xs = xh.symbols.items[xr.sym];
            const ys = yh.symbols.items[yr.sym];
            if (xs.flags.set_param != ys.flags.set_param) return p.fault("{s} takes an error set for a type", .{name});
            if (try p.unlike(xh, xr.sym, yh, yr.sym)) |b| return p.fault("{s} takes `{s}` with other bounds", .{ name, b });
            const from = try p.takes(xh, xr.sym);
            const to = try p.takes(yh, yr.sym);
            var i: usize = 0;
            var j: usize = 0;
            while (true) {
                if (!answered) {
                    while (i < from.len and from[i] == .plain) i += 1;
                    while (j < to.len and to[j] == .plain) j += 1;
                }
                if (i >= from.len or j >= to.len) break;
                const fits = switch (from[i]) {
                    .table => |a| to[j] == .table and to[j].table.module_id == a.module_id and to[j].table.sym == a.sym,
                    .plain => |a| to[j] == .plain and sameQuestion(xh.symbols.items[a].assoc_of, yh.symbols.items[to[j].plain].assoc_of),
                };
                if (!fits) return p.fault("{s} takes for `{s}` in another order what a call through the API hands on", .{ name, ys.name });
                i += 1;
                j += 1;
            }
            if (i < from.len or j < to.len) return p.fault("{s} takes for `{s}` more or less than a call through the API hands on", .{ name, ys.name });
        }
        if (w.params.len != h.params.len) return p.fault("{s} takes another number of parameters", .{name});
        for (w.params[@min(1, w.params.len)..], h.params[@min(1, h.params.len)..], 1..) |x, y, i| {
            if (!try p.same(at, x, y)) return p.fault("{s} takes parameter {d} as another type", .{ name, i });
        }
        if (!try p.same(at, w.returns, h.returns)) return p.fault("{s} gives another type", .{name});
        // What the caller counts on, and nobody passes.
        if (want.origins.once != have.origins.once) return p.fault("{s} calls another parameter once", .{name});
        const keeps = have.origins.stores & have.origins.viewed;
        if (keeps & ~(want.origins.stores & want.origins.viewed) != 0) return p.fault("{s} keeps what the API does not say", .{name});
        const n: u6 = @intCast(@min(h.params.len, 63));
        const views = have.origins.result & ~want.origins.result & ((@as(u64, 1) << n) - 1);
        if (views != 0 and !(try sema.viewTargets(ctx, p.a, h.returns)).isEmpty()) return p.fault("{s} gives a view of what the API does not say", .{name});
    }

    /// Type parameter `y` of `yh`, or an associated type of it, that is not
    /// bounded as `x` of `xh`, which stands in its place, is; null when each
    /// is. Nothing is handed on for a built-in bound (`Sends`), so no table
    /// and no Zig would show a method that asks more than its API says.
    fn unlike(p: *Pass, xh: *const SemContext, x: SymbolId, yh: *const SemContext, y: SymbolId) Error!?[]const u8 {
        const xs = xh.symbols.items[x];
        const ys = yh.symbols.items[y];
        const xo = try p.reads(xh, xs.user_apis);
        const yo = try p.reads(yh, ys.user_apis);
        if (!(try p.builtIn(xh, xs, xo)).eql(try p.builtIn(yh, ys, yo))) return ys.name;
        if (xo.count() != yo.count()) return ys.name;
        for (xo.keys()) |api| if (!yo.contains(api)) return ys.name;
        for (xs.assoc) |a| {
            if (likeIn(yh, ys, xh.symbols.items[a])) |b| {
                if (try p.unlike(xh, a, yh, b)) |u| return u;
            } else if (try p.bounded(xh, a)) return ys.name;
        }
        for (ys.assoc) |b| if (likeIn(xh, xs, yh.symbols.items[b]) == null and try p.bounded(yh, b)) return yh.symbols.items[b].name;
        return null;
    }

    /// Whether associated type `sym`, or one of its own, has a bound.
    fn bounded(p: *Pass, home: *const SemContext, sym: SymbolId) Error!bool {
        const s = home.symbols.items[sym];
        if (s.user_apis.len > 0 or (try p.builtIn(home, s, .empty)).count() > 0) return true;
        for (s.assoc) |a| if (try p.bounded(home, a)) return true;
        return false;
    }

    /// The built-in APIs that type parameter `s` of `home` is bounded by:
    /// those it names, those its signature needs, those that the APIs it
    /// reaches (`own`) name, and those that each gives.
    fn builtIn(p: *Pass, home: *const SemContext, s: sema.Symbol, own: Reads) Error!sema.Apis {
        var out = s.apis.unionWith(s.implied);
        for (own.keys()) |api| {
            const at = if (home.module_id == api.module_id) home else (try p.moduleOf(api.module_id)) orelse continue;
            out.setUnion(at.symbols.items[api.sym].apis);
        }
        for ([_][2]sema.Api{ .{ .Hash, .Eq }, .{ .Ord, .Eq }, .{ .Integer, .Num }, .{ .Signed, .Num }, .{ .Copy, .Clone } }) |gives| {
            if (out.contains(gives[0])) out.insert(gives[1]);
        }
        return out;
    }

    const Meeting = struct {
        conf: sema.Conformance,
        api: ApiRef,
        /// The compile-time parameters of each, by place: a type's, and a
        /// value's, which a type names too (`[n]Int`).
        want: []const SymbolRef,
        have: []const SymbolRef,
    };

    /// Whether type `x`, which the API's method writes, is `y`, which the
    /// method in its place writes, once each name in `x` is what it stands
    /// for there (`standsFor`).
    fn same(p: *Pass, at: Meeting, x: TypeId, y: TypeId) Error!bool {
        const types = p.ctx.types;
        const tx = types.get(x);
        switch (tx) {
            .type_var, .ct_param => |r| return switch (try p.standsFor(at, r)) {
                .type => |t| t == y,
                .nothing => false,
                .untold => true,
            },
            else => {},
        }
        if (x == y) return true;
        const ty = types.get(y);
        // A view of a view is that view, and one of a `String` its text: where
        // `Item` is `?A`, `?Item` is `?A` too, and where it is `String`,
        // `?String`.
        if (tx == .read_view) {
            if (ty == .string_view) return try p.same(at, tx.read_view, types.string_id) or try p.same(at, tx.read_view, y);
            if (ty == .read_view and try p.same(at, tx.read_view, y)) return true;
        }
        if (std.meta.activeTag(tx) != std.meta.activeTag(ty)) return false;
        return switch (tx) {
            inline .optional, .read_view, .write_view, .shared, .weak, .slot, .range, .callable => |i, tag| p.same(at, i, @field(ty, @tagName(tag))),
            .fallible => |f| try p.same(at, f.ok, ty.fallible.ok) and try p.same(at, f.set, ty.fallible.set),
            .slice => |s| p.same(at, s.elem, ty.slice.elem),
            .array => |s| try p.same(at, s.elem, ty.array.elem) and try p.same(at, s.len, ty.array.len),
            .simd => |s| try p.same(at, s.elem, ty.simd.elem) and try p.same(at, s.len, ty.simd.len),
            .results => |s| p.sameAll(at, s, ty.results),
            .function => |f| f.is_sub == ty.function.is_sub and try p.sameAll(at, f.params, ty.function.params) and try p.same(at, f.returns, ty.function.returns) and try p.sameAll(at, f.ct_params, ty.function.ct_params),
            .parameterized_nominal => |n| n.sym == ty.parameterized_nominal.sym and n.inline_len == ty.parameterized_nominal.inline_len and try p.sameAll(at, n.args, ty.parameterized_nominal.args),
            // These hold no type: each is one type by its number.
            .invalid, .unknown, .stand_in, .void, .bool, .string_view, .string, .static, .symbol, .int, .float, .int_literal, .float_literal, .none_literal, .noreturn, .any_error, .nominal, .ct_value, .api_object => false,
            .type_var, .ct_param => unreachable,
        };
    }

    fn sameAll(p: *Pass, at: Meeting, xs: []const TypeId, ys: []const TypeId) Error!bool {
        if (xs.len != ys.len) return false;
        for (xs, ys) |x, y| if (!try p.same(at, x, y)) return false;
        return true;
    }

    /// What a name in the API's method is in the method in its place: a
    /// type; `nothing` that method can write, since nothing of it names
    /// that; or `untold` (`doubt`).
    const Meaning = union(enum) { type: TypeId, nothing, untold };

    /// The type that `r`, a compile-time parameter of the API's method, the
    /// API's `Self`, or an associated type of either, at any depth, stands
    /// for in the method in its place: that method's own parameter there,
    /// the type, or what the base's type gives.
    fn standsFor(p: *Pass, at: Meeting, r: SymbolRef) Error!Meaning {
        const ctx = p.ctx;
        for (at.want, 0..) |w, i| if (w == r) {
            if (i >= at.have.len) return .nothing;
            return p.paramType(at.have[i]);
        };
        const home = (try p.homeOf(r)) orelse return .untold;
        const of = home.symbols.items[r.sym].assoc_of orelse {
            const params = home.symbols.items[at.api.sym].type_params orelse return .nothing;
            if (home.module_id == at.api.module_id and params.len > 0 and params[0] == r.sym) return .{ .type = at.conf.ty };
            try p.doubt("what `{s}` of `{s}` stands for", .{ home.symbols.items[r.sym].name, p.apiShown(at.api) });
            return .untold;
        };
        const base = switch (try p.standsFor(at, refIn(home, of.base))) {
            .type => |t| t,
            else => |m| return m,
        };
        // A type parameter's: the associated type of it that is of the same
        // declaration, where the method names one.
        if (varOf(ctx, base)) |v| {
            const in = (try p.homeOf(v)) orelse return .untold;
            const a = likeIn(in, in.symbols.items[v.sym], home.symbols.items[r.sym]) orelse return .nothing;
            return p.paramType(refIn(in, a));
        }
        if (base == at.conf.ty and of.api == .user) for (at.conf.assoc) |b| {
            if (b.api.module_id == of.api.user.api.module_id and b.api.sym == of.api.user.api.sym and std.mem.eql(u8, b.name, of.name)) return .{ .type = b.ty };
        };
        if (try sema.assocType(ctx, base, of.api, of.name)) |t| return .{ .type = t };
        try p.doubt("what `{s}` is of the type that meets `{s}`", .{ home.symbols.items[r.sym].name, p.apiShown(at.api) });
        return .untold;
    }

    /// The type that names compile-time parameter `r`.
    fn paramType(p: *Pass, r: SymbolRef) Meaning {
        const types = p.ctx.types;
        return .{ .type = types.find(.{ .type_var = r }) orelse types.find(.{ .ct_param = r }) orelse return .nothing };
    }

    // -- the declarations ---------------------------------------------------

    const Reads = std.AutoArrayHashMapUnmanaged(ApiRef, bool);

    /// The APIs that `named`, as module `home` writes them, name or build
    /// on, by reading each declaration's header: to false, for the caller to
    /// tick off.
    fn reads(p: *Pass, home: *const SemContext, named: []const ApiRef) Error!Reads {
        var out: Reads = .empty;
        try p.read(home, named, &out);
        return out;
    }

    fn read(p: *Pass, from: *const SemContext, named: []const ApiRef, out: *Reads) Error!void {
        for (named) |r| {
            if ((try out.getOrPut(p.a, r)).found_existing) continue;
            out.getPtr(r).?.* = false;
            const home = if (from.module_id == r.module_id) from else from.foreign_semas.get(r.module_id) orelse (try p.moduleOf(r.module_id)) orelse continue;
            try p.read(home, home.symbols.items[r.sym].user_apis, out);
        }
    }

    fn moduleOf(p: *Pass, id: u32) Error!?*const SemContext {
        if (id == p.ctx.module_id) return p.ctx;
        if (!sema.handedFault(.untold)) if (p.ctx.foreign_semas.get(id)) |m| return m;
        try p.doubt("what module {d} declares", .{id});
        return null;
    }

    /// The module that declares `r`; a built-in's table is in every module.
    fn homeOf(p: *Pass, r: SymbolRef) Error!?*const SemContext {
        return if (r.module_id == sema.builtin_module) p.ctx else p.moduleOf(r.module_id);
    }

    fn refIn(home: *const SemContext, sym: SymbolId) SymbolRef {
        return home.ref(sym);
    }

    fn refs(p: *Pass, home: *const SemContext, syms: []const SymbolId) Error![]const SymbolRef {
        const out = try p.a.alloc(SymbolRef, syms.len);
        for (syms, out) |s, *r| r.* = if (s == sema.symbol_invalid) .{} else refIn(home, s);
        return out;
    }

    fn paramsOf(p: *Pass, generic: SymbolRef) Error![]const SymbolRef {
        const home = (try p.homeOf(generic)) orelse return &.{};
        return p.refs(home, home.symbols.items[generic.sym].type_params orelse return &.{});
    }

    /// Whether `ty` is `written`, as module `home` names it in a
    /// conformance, or an instance of it.
    fn sameDecl(p: *Pass, home: *const SemContext, written: TypeId, ty: TypeId) bool {
        const y = p.ctx.types.get(ty);
        return switch (home.types.get(written)) {
            .parameterized_nominal => |n| y == .parameterized_nominal and n.sym == y.parameterized_nominal.sym,
            .slot => y == .slot,
            else => written == ty,
        };
    }

    fn apiShown(p: *Pass, api: ApiRef) []const u8 {
        const home = if (api.module_id == p.ctx.module_id) p.ctx else p.ctx.foreign_semas.get(api.module_id) orelse return "?";
        return home.symbols.items[api.sym].name;
    }
};

fn varOf(ctx: *const SemContext, ty: TypeId) ?SymbolRef {
    return switch (ctx.types.get(ty)) {
        .type_var => |r| r,
        else => null,
    };
}

fn methodOf(fields: []const sema.Field, name: []const u8) ?sema.Field {
    for (fields) |f| if (f.is_method and std.mem.eql(u8, f.name, name)) return f;
    return null;
}

/// The associated type of `base`, a parameter of `home`, that is of the same
/// declaration as `of`, of another.
fn likeIn(home: *const SemContext, base: sema.Symbol, of: sema.Symbol) ?SymbolId {
    for (base.assoc) |a| if (sameQuestion(home.symbols.items[a].assoc_of, of.assoc_of)) return a;
    return null;
}

/// Whether two `$plain`s of a parameter ask of one declaration: of the
/// parameter (null), or of the associated type that one API declares.
fn sameQuestion(x: ?sema.AssocOf, y: ?sema.AssocOf) bool {
    const a = x orelse return y == null;
    const b = y orelse return false;
    if (!std.mem.eql(u8, a.name, b.name)) return false;
    return switch (a.api) {
        .iter => b.api == .iter,
        .user => |u| b.api == .user and b.api.user.api.module_id == u.api.module_id and b.api.user.api.sym == u.api.sym,
    };
}

// -----------------------------------------------------------------------------
// Tests: each fault made in the facts of a module that has none is found.
// -----------------------------------------------------------------------------

const parser = @import("parser.zig");

const test_source =
    \\api Mk
    \\  type Item
    \\
    \\  fun make(?@) -> Item from @
    \\
    \\api Mj
    \\  type Item
    \\
    \\  fun give(?@) -> Item from @
    \\
    \\api Go
    \\  fun go[M: Mk + Mj](?@, m: ?M) -> Int
    \\    ask[M](m)
    \\
    \\  fun twice(?@) -> Int
    \\    2
    \\
    \\fun one[N: Mk](n: ?N) -> Bool
    \\  _ = n.make()
    \\  $plain(N.Item)
    \\
    \\fun two[N: Mj](n: ?N) -> Bool
    \\  _ = n.give()
    \\  $plain(N.Item)
    \\
    \\fun ask[M: Mj + Mk](m: ?M) -> Int
    \\  if one[M](m) and two[M](m)
    \\    return 1
    \\  0
    \\
    \\obj Q[M: Mk + Mj]
    \\  m: M
    \\
    \\obj T: Mk + Mj
    \\  n: Int
    \\
    \\  fun make(?@) -> Int
    \\    @n
    \\
    \\  fun give(?@) -> String
    \\    String("a")
    \\
    \\api Ln
    \\  fun of[n: Int, m: Int](?@, a: ?[n]Int, b: Simd[I32, m], c: Slot[n]) -> Int
    \\
    \\obj L: Ln
    \\  n: Int
    \\
    \\  fun of[n: Int, m: Int](?@, a: ?[n]Int, b: Simd[I32, m], c: Slot[n]) -> Int
    \\    a.len + Int(b[0]) + Int(c)
    \\
    \\obj P: Go
    \\  n: Int
    \\
    \\  fun go[M: Mj + Mk](?@, m: ?M) -> Int
    \\    ask[M](m)
    \\
    \\obj D: Go
    \\  n: Int
    \\
    \\fun by[X: Go](x: ?X, t: ?T) -> Int
    \\  x.go(t) + x.twice()
    \\
    \\api Ha
    \\  fun far(?@) -> Int
    \\
    \\api Hb
    \\  fun far(?@) -> Int
    \\
    \\api Hc: Ha + Hb
    \\  fun near(?@) -> Int
    \\
    \\obj O: Hc
    \\  n: Int
    \\
    \\  fun far(?@) -> Int
    \\    @n
    \\
    \\  fun near(?@) -> Int
    \\    @n
    \\
    \\fun over(o: ?{Hc}) -> Int
    \\  Hb.far(o) + o.near()
    \\
    \\sub main()
    \\  print(over(?O(n: 1)))
    \\  q: Q[T] = Q(m: T(n: 1))
    \\  print(by(?P(n: 1), ?q.m), by(?D(n: 1), ?q.m))
    \\
;

const Broken = enum { none, call_tables, call_missing, call_answers, type_tables, default_tables, default_missing, other_type, self_mode, once, assoc_type, result, length, unnamed, bound, bound_assoc, bound_own, entry, member, member_missing, untold };

/// What `wrong` says of `test_source` with fault `b` made in its facts.
fn found(b: Broken) !?Found {
    const gpa = std.testing.allocator;
    var tree = parser.Parser.init(gpa, test_source);
    defer tree.deinit();
    // As the module graph numbers a program's root: 0 is no module, and
    // provides nothing.
    var checked = try sema.check(gpa, test_source, try tree.parseProgram(), .{ .is_root = true, .module_id = 1 });
    defer checked.deinit();
    const ctx = &checked;
    for (ctx.diagnostics.items) |d| if (d.severity == .@"error") {
        std.debug.print("{s}\n", .{d.message});
        return error.Rejected;
    };
    const a = ctx.arena.allocator();
    var made = b == .none;
    var calls = ctx.facts.generic_calls.valueIterator();
    while (calls.next()) |c| {
        const ws = try a.dupe(sema.ArgWitness, c.witnesses);
        switch (b) {
            .call_tables => if (ws.len == 2 and ws[0].witness == .param) {
                std.mem.swap(sema.Witness, &ws[0].witness, &ws[1].witness);
                made = true;
            },
            .call_missing => if (ws.len == 2) {
                c.witnesses = ws[0..1];
                made = true;
                continue;
            },
            .other_type => if (ws.len == 1 and ws[0].witness == .conformance and !made) {
                const others = ctx.conformances.items;
                for (others) |o| if (o.ty != ws[0].witness.conformance.ty) {
                    ws[0].witness.conformance.ty = o.ty;
                    made = true;
                };
            },
            .untold => {
                c.type_args = &.{};
                made = true;
            },
            .call_answers => if (c.plain.len == 2) {
                const bits = try a.dupe(sema.PlainArg, c.plain);
                std.mem.swap(sema.PlainArg, &bits[0], &bits[1]);
                c.plain = bits;
                made = true;
            },
            else => {},
        }
        c.witnesses = ws;
    }
    if (b == .type_tables) {
        var tables = ctx.type_witnesses.valueIterator();
        while (tables.next()) |t| if (t.len == 2 and t.*[0].witness == .conformance) {
            // `T` names both on its header: a conformance of each.
            const ws = try a.dupe(sema.ArgWitness, t.*);
            std.mem.swap(sema.Witness, &ws[0].witness, &ws[1].witness);
            t.* = ws;
            made = true;
        };
    }
    var defaults = ctx.default_tables.valueIterator();
    while (defaults.next()) |t| switch (b) {
        .default_tables => for (ctx.conformances.items, 0..) |o, i| if (!o.api.eql(t.*[0].api)) {
            const ws = try a.dupe(sema.ArgWitness, t.*);
            ws[0].witness.conformance.index = @intCast(i);
            t.* = ws;
            made = true;
            break;
        },
        .default_missing => {
            t.* = &.{};
            made = true;
        },
        else => {},
    };
    for (ctx.symbols.items) |*s| if (s.kind == .api and std.mem.eql(u8, s.name, "Go")) {
        const fields = try a.dupe(sema.Field, s.fields.?);
        for (fields) |*f| if (std.mem.eql(u8, f.name, "go")) switch (b) {
            .self_mode => f.self_mode = .write,
            .once => f.origins.once = 2,
            .result => {
                const t = ctx.types.get(f.ty).function;
                var g = t;
                g.returns = ctx.types.bool_id;
                f.ty = try ctx.internCopy(.{ .function = g });
            },
            .unnamed => f.name = "gone",
            else => continue,
        };
        s.fields = fields;
        switch (b) {
            .self_mode, .once, .result, .unnamed => made = true,
            else => {},
        }
    };
    if (b == .assoc_type) for (ctx.conformances.items) |*o| if (o.assoc.len == 1) {
        const g = try a.dupe(sema.AssocBinding, o.assoc);
        g[0].ty = ctx.types.bool_id;
        o.assoc = g;
        made = true;
    };
    if (b == .length) for (ctx.symbols.items) |*s| if (std.mem.eql(u8, s.name, "L")) {
        // `n` where `Ln.of` has `m`, and `m` where it has `n`.
        const fields = try a.dupe(sema.Field, s.fields.?);
        for (fields) |*f| if (f.is_method) {
            var g = ctx.types.get(f.ty).function;
            g.ct_syms = try a.dupe(SymbolRef, &.{ g.ct_syms[1], g.ct_syms[0] });
            f.ty = try ctx.internCopy(.{ .function = g });
            made = true;
        };
        s.fields = fields;
    };
    if (b == .bound or b == .bound_assoc or b == .bound_own) for (ctx.symbols.items) |s| {
        // `P`'s own `go` asks for more than `Go.go` says.
        if (!std.mem.eql(u8, s.name, "P")) continue;
        const m = varOf(ctx, ctx.types.get(methodOf(s.fields orelse continue, "go").?.ty).function.ct_params[0]).?.sym;
        const at = &ctx.symbols.items[if (b == .bound_assoc) ctx.symbols.items[m].assoc[0] else m];
        if (b == .bound_own) at.user_apis = at.user_apis[0..1] else at.apis.insert(.Sends);
        made = true;
    };
    if (b == .entry) {
        var reached = ctx.facts.dispatch.iterator();
        while (reached.next()) |at| if (at.value_ptr.* == .dynamic and std.mem.eql(u8, at.value_ptr.dynamic.method, "far")) {
            // The other API's `far`.
            const d = &at.value_ptr.dynamic;
            for (ctx.object_tables.get(d.table.sym).?) |e| if (std.mem.eql(u8, e.name, "far") and e.slot != d.slot) {
                d.slot = e.slot;
                made = true;
                break;
            };
        };
    }
    if (b == .member or b == .member_missing) for (ctx.conformances.items) |*o| for (o.members, 0..) |m, i| if (std.mem.eql(u8, m.name, "go") and m.from == .own) {
        const members = try a.dupe(sema.WitnessMember, o.members);
        // `P` gives `go` itself, and the table takes the API's default.
        members[i].from = .{ .default = o.api };
        o.members = if (b == .member) members else o.members[0..i];
        made = true;
    };
    if (!made) return error.NotMade;
    return wrong(gpa, ctx);
}

test "what a call hands on: a module with no fault, and each fault made in one" {
    for (std.enums.values(Broken)) |b| {
        const said = found(b) catch |err| {
            std.debug.print("{t}: {t}\n", .{ b, err });
            return err;
        };
        defer if (said) |f| std.testing.allocator.free(f.text);
        errdefer std.debug.print("{t}: {s}\n", .{ b, if (said) |f| f.text else "nothing" });
        try std.testing.expectEqual(b == .none, said == null);
        // What the pass cannot tell is no fault of the program's.
        if (said) |f| try std.testing.expectEqual(b != .untold, f.sure);
    }
}
