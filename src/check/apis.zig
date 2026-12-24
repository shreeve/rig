//! Typecheck's APIs of a program's own: their declarations and what a
//! type that provides one must have.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const resolve = @import("../resolve.zig");
const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;
const SymbolRef = sema.SymbolRef;
const TypeId = sema.TypeId;
const Field = sema.Field;
const SelfMode = sema.SelfMode;
const Requirement = sema.Requirement;
const Error = std.mem.Allocator.Error;
const tc = @import("../typecheck.zig");
const CompatCheck = @import("compat.zig");
const GenericCheck = @import("generics.zig");

/// This module's APIs, and each conformance it writes: a header that
/// names an API, or an addition. An API builds on others without a
/// cycle and takes their methods as they are; each of its methods says
/// what its result views. A conformance provides every method its API
/// and those it builds on declare, each matching its declaration
/// exactly but for `from` and `keeps`, which may be narrower; meets the
/// built-in APIs they build on; and is the only one of its type and API
/// in the program, written in the type's module or the API's.
pub fn checkApis(ctx: *SemContext) Error!void {
    for (ctx.symbols.items, 0..) |sym, i| {
        if (sym.kind == .api) try checkApiDecl(ctx, @intCast(i));
    }
    for (ctx.conformances.items, 0..) |_, i| try checkConformance(ctx, i);
}

pub fn checkApiDecl(ctx: *SemContext, id: SymbolId) Error!void {
    const a = ctx.arena.allocator();
    const sym = ctx.symbols.items[id];
    const self_ref: sema.ApiRef = .{ .module_id = ctx.module_id, .sym = id };
    for (sym.user_apis) |s| {
        const closure = try sema.apiClosure(ctx, a, s);
        for (closure) |c| if (c.eql(self_ref)) {
            try ctx.err(sym.decl_pos, "`{s}` builds on itself, through `{s}`: an API builds on others without a cycle", .{ sym.name, try sema.apiName(ctx, s) });
            return;
        };
    }
    try recordObjectTable(ctx, id);
    const own = sym.fields orelse &.{};
    // Each associated type is what a provider's methods give where the
    // API's required methods name it (`sema.inferAssoc`), so one names it.
    const params = sym.type_params orelse &.{};
    if (params.len > 1) for (params[1..]) |p| {
        const named = for (own) |m| {
            if (m.is_method and !m.is_default and sema.usesParams(ctx, m.ty, &.{ctx.ref(p)})) break true;
        } else false;
        if (!named) try ctx.err(ctx.symbols.items[p].decl_pos, "`{s}` declares `type {s}`, which none of its required methods names: a provider's `{s}` is what its methods give in their place", .{ sym.name, ctx.symbols.items[p].name, ctx.symbols.items[p].name });
        try checkAssocOnce(ctx, sym, ctx.symbols.items[p]);
    };
    for (own) |m| {
        // An API takes the methods of those it builds on as they are.
        supers: for (sym.user_apis) |s| for (try sema.apiClosure(ctx, a, s)) |c| {
            const csym = sema.apiSymbol(ctx, c) orelse continue;
            for (csym.fields orelse &.{}) |f| if (std.mem.eql(u8, f.name, m.name)) {
                try ctx.err(m.decl_pos, "`{s}` builds on `{s}`, which declares `{s}`: an API takes the methods of those it builds on as they are, and declares none of them again", .{ sym.name, try sema.apiName(ctx, c), m.name });
                break :supers;
            };
        };
        // A call through the API passes every argument: an implementation
        // has no default to fill, and one of the API's would be a second.
        if (m.has_groups) for (ctx.group_params.get(m.decl_pos) orelse &.{}) |g| if (g) |x| {
            try ctx.err(m.decl_pos, "`{s}.{s}` takes the group `{s}`, and an API's method takes none: a call through the API passes each argument", .{ sym.name, m.name, x.group });
            break;
        };
        for (m.param_defaults orelse &.{}, 0..) |d, i| if (d != null) {
            const pname = if (m.param_names) |ns| (if (i < ns.len) ns[i] else "?") else "?";
            try ctx.err(m.decl_pos, "`{s}.{s}` gives `{s}` a default, and an API's method takes none: a call through the API passes each argument", .{ sym.name, m.name, pname });
            break;
        };
        const f = switch (ctx.types.get(m.ty)) {
            .function => |f| f,
            else => continue,
        };
        if (m.origins.declared or sema.containsPoison(ctx, f.returns)) continue;
        var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
        defer scratch.deinit();
        if ((try sema.viewTargets(ctx, scratch.allocator(), f.returns)).isEmpty()) continue;
        const ret = try sema.formatType(ctx, f.returns);
        try ctx.err(m.decl_pos, "`{s}.{s}` gives `{s}`, which may view what it is passed, and an API's method says what with `from`: `-> {s} from @`", .{ sym.name, m.name, ret, ret });
    }
}

/// An API takes the associated types of those it builds on as they are,
/// as it takes their methods: one it declared again would make every
/// `M.Item` of a type bounded by it two (`sema.reportTwoAssoc`).
fn checkAssocOnce(ctx: *SemContext, sym: sema.Symbol, own: sema.Symbol) Error!void {
    const again = "`{s}` builds on `{s}`, which {s}: an API takes the associated types of those it builds on as they are, and declares none of them again";
    const a = ctx.arena.allocator();
    for (sym.user_apis) |s| for (try sema.apiClosure(ctx, a, s)) |c| {
        if (!sema.apiDeclaresAssoc(ctx, c, own.name)) continue;
        try ctx.err(own.decl_pos, again, .{ sym.name, try sema.apiName(ctx, c), try a.print("declares `type {s}`", .{own.name}) });
        return sema.noteAssoc(ctx, c, own.name);
    };
    if (std.mem.eql(u8, own.name, "Item") and sema.boundApis(ctx, sym).contains(.Iter)) try ctx.err(own.decl_pos, again, .{ sym.name, "Iter", "gives `Item`" });
}

/// The entries of the table of API `id` (`sema.TableEntry`): each method
/// a call through an object of it reaches, its type brought into this
/// module, where emit writes the table (docs/design/apis.md, Stage 4).
pub fn recordObjectTable(ctx: *SemContext, id: SymbolId) Error!void {
    const a = ctx.arena.allocator();
    const ref: sema.ApiRef = .{ .module_id = ctx.module_id, .sym = id };
    var entries: std.ArrayList(sema.TableEntry) = .empty;
    var declarers: std.ArrayList(sema.ApiRef) = .empty;
    for (try sema.objectMethods(ctx, a, ref)) |m| {
        const slot = m.slot orelse continue;
        const home = sema.apiContext(ctx, m.api) orelse continue;
        const fn_ty = if (home == @as(*const SemContext, ctx)) m.field.ty else try sema.importType(ctx, home, m.field.ty, m.api.module_id);
        if (ctx.types.get(fn_ty) != .function or sema.containsPoison(ctx, fn_ty)) continue;
        // An associated type an entry names is the object's, built with
        // the braces that name it (open question 7).
        const f = ctx.types.get(fn_ty).function;
        const named_param = for (f.params[@min(1, f.params.len)..]) |p| {
            if (sema.containsTypeVar(ctx, p)) break true;
        } else false;
        if (named_param or sema.containsTypeVar(ctx, f.returns)) continue;
        try declarers.append(a, m.api);
        try entries.append(a, .{ .name = m.field.name, .member = m.field.name, .slot = slot, .self_mode = m.field.self_mode, .fn_ty = fn_ty, .result_out = try sema.resultOut(ctx, f.returns) });
    }
    // Two APIs may each declare a method of one name, which a call tells
    // apart by naming its API: each has a field of its own.
    for (entries.items, declarers.items, 0..) |*e, api, i| {
        const shared = for (entries.items, 0..) |o, j| {
            if (i != j and std.mem.eql(u8, o.name, e.name)) break true;
        } else false;
        if (shared) e.member = try sema.apiMember(ctx, a, api, e.name);
    }
    try ctx.object_tables.put(ctx.allocator, id, entries.items);
}

/// An API method a conformance must provide: its field, and the API of
/// the closure that declares it.
pub const ApiMethod = struct { api: sema.ApiRef, home: *const SemContext, field: Field };

pub fn checkConformance(ctx: *SemContext, index: usize) Error!void {
    const a = ctx.arena.allocator();
    const conf = ctx.conformances.items[index];
    const api_sym = sema.apiSymbol(ctx, conf.api) orelse return;
    const api_name = try sema.apiName(ctx, conf.api);
    if (sema.containsPoison(ctx, conf.ty)) return;
    // The type's own symbol, for a type a module declares.
    const decl = sema.nominalDecl(ctx, conf.ty);
    const tname: []const u8 = if (conf.kind == .header) ctx.symbols.items[decl.?.sym].name else try sema.formatType(ctx, conf.ty);
    if (conf.kind == .add and !try checkAddHome(ctx, conf, tname, api_name)) return;
    // Once in the program: a type and an API take one conformance.
    for (ctx.conformances.items[0..index]) |other| {
        if (!try sameProvider(ctx, conf.ty, other.ty)) continue;
        const overlap = if (conf.kind == .header and other.kind == .header) other.api.eql(conf.api) else try buildsOn(ctx, conf.api, other.api) or try buildsOn(ctx, other.api, conf.api);
        if (!overlap) continue;
        try ctx.err(conf.pos, "`{s}` provides `{s}` twice: a type provides an API once in the whole program", .{ tname, api_name });
        try ctx.note(other.pos, "`{s}` provides `{s}` here", .{ tname, try sema.apiName(ctx, other.api) });
        return;
    }
    // The built-in APIs it builds on, which the type's parts give.
    const closure = try sema.apiClosure(ctx, a, conf.api);
    for (closure) |c| {
        const csym = sema.apiSymbol(ctx, c) orelse continue;
        var it = csym.apis.iterator();
        while (it.next()) |b| {
            const lack = (try sema.lacks(ctx, conf.ty, b)) orelse continue;
            // An iterator is one by its `next`, not by its fields.
            const by_field = if (b == .Iter) null else try fieldLacking(ctx, decl, b);
            const detail = by_field orelse try sema.lackDetail(ctx, a, conf.ty, b, lack);
            const shown = if (std.mem.startsWith(u8, detail, "; ")) try a.print(": {s}", .{detail[2..]}) else detail;
            try ctx.err(conf.pos, "`{s}` provides `{s}`, which builds on `{s}`, but `{s}` {s}{s}", .{ tname, api_name, @tagName(b), tname, sema.cannotDo(b), shown });
            return;
        }
    }
    // Every method of the API and those it builds on.
    var wanted: std.ArrayList(ApiMethod) = .empty;
    for (closure) |c| {
        const home = sema.apiContext(ctx, c) orelse continue;
        const csym = sema.apiSymbol(ctx, c) orelse continue;
        for (csym.fields orelse &.{}) |f| try wanted.append(a, .{ .api = c, .home = home, .field = f });
    }
    const provider = providerMethods(conf, decl);
    // An addition's methods are its APIs'. One under a name its type has
    // already is reported where a call could mean either
    // (`StdFormCheck.addedCall`).
    if (conf.kind == .add) for (conf.methods) |m| {
        const declared = for (wanted.items) |w| {
            if (std.mem.eql(u8, w.field.name, m.name)) break true;
        } else false;
        if (!declared and !try anotherApiDeclares(ctx, conf, m.name)) try ctx.err(m.decl_pos, "`add {s}: {s}` declares `{s}`, which `{s}` does not: an addition's methods are its API's", .{ tname, api_name, m.name, api_name });
        if (declared) try checkPassedBy(ctx, conf, m, m.decl_pos, .declared);
    };
    // Its witness names each associated type, though another conformance
    // of the type may answer who asks for one (`obj X: A + B`, `B` over
    // `A`).
    try sema.inferAssoc(ctx, @intCast(index));
    if (!sema.fallibleArgsPass(.all)) for (ctx.conformances.items[index].assoc) |x| if (ctx.types.get(x.ty) == .fallible) {
        const shown = try sema.formatType(ctx, x.ty);
        const of = try sema.apiName(ctx, x.api);
        const ok = try sema.formatType(ctx, sema.okOf(ctx, x.ty));
        // Another module's API is not to be changed here.
        const fix = if (x.api.module_id == ctx.module_id)
            try a.print("declare `{s}!` where a method of `{s}` gives `{s}`", .{ x.name, of, x.name })
        else
            try a.print("handle the failure in the method of `{s}`, so that it gives {s} `{s}`", .{ tname, resolve.an(ok), ok });
        try ctx.err(conf.pos, "`{s}` would make `{s}` of `{s}` {s} `{s}`; an associated type stands for a value, never for a value or an error: {s}", .{ tname, x.name, of, resolve.an(shown), shown, fix });
    };
    var members: std.ArrayList(sema.WitnessMember) = .empty;
    defer ctx.conformances.items[index].members = members.items;
    for (wanted.items, 0..) |w, wi| {
        // One method meets every API that declares its name, and the
        // witness names it once.
        const first = for (wanted.items[0..wi]) |e| {
            if (std.mem.eql(u8, e.field.name, w.field.name)) break false;
        } else true;
        if (!first) {
            if (findMethod(provider, w.field.name)) |have| {
                if (have.own.bounds.len == 0 or conf.kind != .header) try checkMethodMeets(ctx, index, tname, w, have);
            }
            continue;
        }
        const have = findMethod(provider, w.field.name) orelse {
            // What one API requires, another's default does not give,
            // whichever is named first.
            const asked = for (wanted.items[wi..]) |e| {
                if (std.mem.eql(u8, e.field.name, w.field.name) and !e.field.is_default) break e;
            } else w;
            if (asked.field.is_default) {
                var given = w.field;
                if (w.home != @as(*const SemContext, ctx)) given.ty = try sema.importType(ctx, w.home, given.ty, w.api.module_id);
                try checkPassedBy(ctx, conf, given, conf.pos, .{ .default = w.api });
                try members.append(a, .{ .name = w.field.name, .from = .{ .default = w.api } });
                // Two defaults for one name, until the type writes it: from
                // the APIs this one builds on, or another API the type
                // provides.
                const other: ?sema.ApiRef = for (wanted.items[wi + 1 ..]) |e| {
                    if (std.mem.eql(u8, e.field.name, w.field.name) and e.field.is_default and !e.api.eql(w.api)) break e.api;
                } else try laterDefault(ctx, index, w.field.name, w.api);
                if (other) |o| {
                    const pair = inNameOrder(ctx, w.api, o);
                    try ctx.err(conf.pos, "`{s}` provides `{s}` and `{s}`, which both give `{s}` a default: declare `{s}` in `{s}` to choose", .{ tname, try sema.apiName(ctx, pair[0]), try sema.apiName(ctx, pair[1]), w.field.name, w.field.name, tname });
                }
                continue;
            }
            try ctx.err(conf.pos, "`{s}` provides `{s}` but has no method `{s}`; declare `{s}` in `{s}`", .{ tname, api_name, w.field.name, headerText(asked.home.source, asked.field.decl_pos), if (conf.kind == .add) try a.print("add {s}: {s}", .{ tname, api_name }) else tname });
            continue;
        };
        try members.append(a, .{ .name = w.field.name, .from = if (conf.kind == .add) .added else .own });
        // A method under bounds the header does not state meets no API on
        // it: only an addition under those bounds gives the API.
        if (conf.kind == .header and have.own.bounds.len > 0) {
            const tsym = ctx.symbols.items[decl.?.sym];
            const tparams = tsym.type_params orelse &.{};
            var names: std.ArrayList(u8) = .empty;
            for (tparams, 0..) |p, i| try names.print(a, "{s}{s}", .{ if (i > 0) ", " else "", ctx.symbols.items[p].name });
            const under = try sema.ownerBoundsText(ctx, ctx, a, tparams, have.own.bounds);
            try ctx.err(have.decl_pos, "`{s}.{s}` is declared under `{s}`, which `{s}[{s}]: {s}` does not state: a conformance is met only by methods its own bounds imply; take `{s}` off the header and write `add {s}[{s}]: {s}`, which declares `{s}`", .{ tname, have.name, under, tname, names.items, api_name, api_name, tname, try boundParamsText(ctx, a, tparams, have.own.bounds), api_name, have.name });
            continue;
        }
        try checkMethodMeets(ctx, index, tname, w, have);
        // A call through the API gives each argument by position, so a
        // method that meets it has no option (SPEC "Functions"); the API's
        // own method has none either (`checkApiDecl`).
        if (have.has_groups) for (ctx.group_params.get(have.decl_pos) orelse &.{}) |g| if (g) |x| {
            try ctx.err(have.decl_pos, "`{s}.{s}` meets `{s}` of `{s}`, so it takes no group, and it takes `{s}`: a call through the API gives each argument by position", .{ tname, have.name, w.field.name, try sema.apiName(ctx, w.api), x.group });
            break;
        };
        for (have.param_defaults orelse &.{}, 0..) |d, i| if (d != null) {
            const pname = if (have.param_names) |ns| (if (i < ns.len) ns[i] else "?") else "?";
            try ctx.err(have.decl_pos, "`{s}.{s}` meets `{s}` of `{s}`, so `{s}` has no default: a call through the API gives each argument by position", .{ tname, have.name, w.field.name, try sema.apiName(ctx, w.api), pname });
            break;
        };
        // A method that meets a `pub` API on a `pub` type is `pub`.
        if (conf.kind == .header and api_sym.flags.is_public and ctx.symbols.items[decl.?.sym].flags.is_public and !have.is_pub) {
            try ctx.err(have.decl_pos, "`{s}.{s}` meets `{s}`, a `pub` API, on `{s}`, a `pub` type, so it is `pub`: write `pub {s}`", .{ tname, have.name, api_name, tname, headerText(ctx.source, have.decl_pos) });
        }
    }
}

/// A method `m` that an addition declares, or that a type takes as an
/// API's default, by an addition or its header, with the very signature a
/// built-in API fixes under its name, `eq`, `order`, `hash_into`, or
/// `print`: `==`, `<`, hashing, or `print` would pass it by, and none is
/// a call to report, so the addition or the header is.
fn checkPassedBy(ctx: *SemContext, conf: sema.Conformance, m: Field, pos: u32, how: union(enum) { declared, default: sema.ApiRef }) Error!void {
    for ([_]sema.Api{ .Eq, .Hash, .Ord, .Print }) |api| {
        if (!std.mem.eql(u8, sema.apiMethodName(api).?, m.name)) continue;
        if ((try GenericCheck.apiMethodMismatch(ctx, api, m)) != null) return;
        const by: []const u8 = switch (api) {
            .Eq => "`==`",
            .Hash => "hashing",
            .Ord => "`<`",
            .Print => "`print`",
            else => unreachable,
        };
        if (conf.kind == .add) return ctx.err(pos, "`add {s}: {s}` {s} `{s}` with the signature `{s}` fixes, and {s} would pass it by: rename it", .{ try sema.formatType(ctx, conf.ty), try sema.apiName(ctx, conf.api), if (how == .declared) "declares" else "adopts the default", m.name, @tagName(api), by });
        const sym = ctx.symbols.items[sema.nominalDecl(ctx, conf.ty).?.sym];
        // Two edits where the header does not name the API: said, not
        // written out as a header that alone changes nothing.
        const named = if (sym.apis.contains(api)) "" else try ctx.arena.allocator().print(", and name `{s}` on its header", .{@tagName(api)});
        return ctx.err(pos, "`{s}` takes `{s}`'s default `{s}`, with the signature `{s}` fixes, and {s} would pass it by: declare `{s}` in `{s}`{s}", .{ sym.name, try sema.apiName(ctx, how.default), m.name, @tagName(api), by, m.name, sym.name, named });
    }
}

/// A generic type's parameters with the bounds a method adds written in:
/// `T: Print, U`.
pub fn boundParamsText(ctx: *SemContext, a: std.mem.Allocator, tparams: []const SymbolId, bounds: []const sema.OwnerBound) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (tparams, 0..) |p, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        const b = for (bounds) |b| {
            if (b.param == i) break b;
        } else null;
        if (b) |one| {
            try out.appendSlice(a, try sema.ownerBoundsText(ctx, ctx, a, tparams, &.{one}));
        } else try out.appendSlice(a, ctx.symbols.items[p].name);
    }
    return out.items;
}

/// The order an error names two APIs in: by name, and two of one name by
/// their modules' names. It never follows where they are declared, so an
/// error stays as it is when a declaration moves.
fn nameOrder(ctx: *const SemContext, x: sema.ApiRef, y: sema.ApiRef) std.math.Order {
    const xs = sema.apiSymbol(ctx, x) orelse return .eq;
    const ys = sema.apiSymbol(ctx, y) orelse return .eq;
    const by_name = std.mem.order(u8, xs.name, ys.name);
    if (by_name != .eq) return by_name;
    return std.mem.order(u8, sema.apiContext(ctx, x).?.name, sema.apiContext(ctx, y).?.name);
}

/// `x` and `y` as an error names them (`nameOrder`).
fn inNameOrder(ctx: *const SemContext, x: sema.ApiRef, y: sema.ApiRef) [2]sema.ApiRef {
    return if (nameOrder(ctx, y, x) == .lt) .{ y, x } else .{ x, y };
}

/// An API other than `api` that a conformance of the same type after
/// conformance `index` gives a default method `name`: the next one that the
/// header or the addition names, else the first by name (`nameOrder`) of
/// those given apart, so that one of each two says so, the same one
/// wherever the additions stand.
fn laterDefault(ctx: *SemContext, index: usize, name: []const u8, api: sema.ApiRef) Error!?sema.ApiRef {
    const conf = ctx.conformances.items[index];
    var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
    defer scratch.deinit();
    var least: ?sema.ApiRef = null;
    for (ctx.conformances.items, 0..) |o, i| {
        if (i == index or !try sameProvider(ctx, conf.ty, o.ty)) continue;
        const together = o.kind == conf.kind and (conf.kind == .header or o.pos == conf.pos);
        // One that writes the method itself says nothing of its own, so
        // it counts where it stands after this one.
        const writes = findMethod(providerMethods(o, sema.nominalDecl(ctx, o.ty)), name) != null;
        const order = if (together or writes) .eq else nameOrder(ctx, conf.api, o.api);
        if (order == .gt or (order == .eq and i < index)) continue;
        for (try sema.apiClosure(ctx, scratch.allocator(), o.api)) |c| {
            if (c.eql(api)) continue;
            const csym = sema.apiSymbol(ctx, c) orelse continue;
            const f = findMethod(csym.fields orelse &.{}, name) orelse continue;
            if (!f.is_default) continue;
            if (together) return c;
            if (least == null or nameOrder(ctx, c, least.?) == .lt) least = c;
            break;
        }
    }
    return least;
}

/// Why a value of `ty`, which holds a task (`sema.holdsTask`), holds
/// one: its first field that does (`taskField`), or "a `T` holds one".
pub fn taskWhy(ctx: *SemContext, ty: TypeId) Error![]const u8 {
    if (taskField(ctx, sema.nominalDecl(ctx, ty))) |f| return f;
    return ctx.arena.allocator().print("a `{s}` holds one", .{try sema.formatType(ctx, ty)});
}

/// The first field or payload of `decl` that holds a task (`sema.holdsTask`),
/// as `its field `t` is a `Task[Int]``; null when none of its own does.
pub fn taskField(ctx: *SemContext, decl: ?sema.NominalDecl) ?[]const u8 {
    const d = decl orelse return null;
    if (d.ctx != @as(*const SemContext, ctx)) return null;
    for (d.symbol().fields orelse &.{}) |*f| {
        for (sema.dataFields(f)) |df| {
            if (!sema.holdsTask(ctx, df.ty)) continue;
            return ctx.arena.allocator().print("its {s} `{s}` is a `{s}`", .{ if (f.is_variant) "payload" else "field", df.name, sema.formatType(ctx, df.ty) catch return null }) catch null;
        }
    }
    return null;
}

/// The first field of the object `decl` whose type lacks `api`, as the
/// end of an error says it: `; its field `cache` is a `*Cell[Int]``.
pub fn fieldLacking(ctx: *SemContext, decl: ?sema.NominalDecl, api: sema.Api) Error!?[]const u8 {
    const d = decl orelse return null;
    if (d.ctx != @as(*const SemContext, ctx)) return null;
    for (d.symbol().fields orelse &.{}) |f| {
        if (f.is_method or f.is_variant) continue;
        if (try sema.lacks(ctx, f.ty, api) == null) continue;
        return try ctx.arena.allocator().print("; its field `{s}` is a `{s}`", .{ f.name, try sema.formatType(ctx, f.ty) });
    }
    return null;
}

/// Whether another API of the addition that writes `conf` (`add Int:
/// Shape + Named`), or one it builds on, declares a method `name`.
pub fn anotherApiDeclares(ctx: *SemContext, conf: sema.Conformance, name: []const u8) Error!bool {
    var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
    defer scratch.deinit();
    for (ctx.conformances.items) |o| {
        if (o.kind != .add or o.pos != conf.pos or o.api.eql(conf.api)) continue;
        for (try sema.apiClosure(ctx, scratch.allocator(), o.api)) |c| {
            const csym = sema.apiSymbol(ctx, c) orelse continue;
            if (findMethod(csym.fields orelse &.{}, name) != null) return true;
        }
    }
    return false;
}

/// The methods a conformance provides its API by: an addition's own, or
/// the type's.
pub fn providerMethods(conf: sema.Conformance, decl: ?sema.NominalDecl) []const Field {
    if (conf.kind == .add) return conf.methods;
    return (decl orelse return &.{}).symbol().fields orelse &.{};
}

pub fn findMethod(fields: []const Field, name: []const u8) ?Field {
    for (fields) |f| if (f.is_method and !f.is_drop_method and std.mem.eql(u8, f.name, name)) return f;
    return null;
}

/// Whether built-in type `ty` has a member `name` no declaration holds:
/// the `len` and `is_empty` of text, an array, a slice, or a List, a
/// String's `add`, `push`, `reserve`, and `clear`, a `Symbol`'s `text`,
/// or a method std's prelude declares on it (`sema.preludeMethod`).
pub fn builtinMember(ctx: *SemContext, ty: TypeId, name: []const u8) bool {
    // A method std's prelude declares on the type is one of its own.
    if (sema.builtinOwnerOfType(ctx, ty)) |o| if (sema.preludeMethod(ctx, o, name) != null) return true;
    const t = ctx.types.get(ty);
    const has_len = switch (t) {
        .array, .slice, .string_view, .static, .string => true,
        .parameterized_nominal => sema.listElem(ctx, ty) != null or CompatCheck.cellListElement(ctx, ty) != null,
        else => false,
    };
    if (has_len and (std.mem.eql(u8, name, "len") or std.mem.eql(u8, name, "is_empty"))) return true;
    if (t == .string) if (std.meta.stringToEnum(sema.StringCall, name)) |op| switch (op) {
        .append, .push, .reserve, .truncate, .clear => return true,
        else => {},
    };
    return t == .symbol and std.mem.eql(u8, name, "text");
}

/// Whether API `a` is `b` or builds on it.
pub fn buildsOn(ctx: *SemContext, x: sema.ApiRef, y: sema.ApiRef) Error!bool {
    var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
    defer scratch.deinit();
    for (try sema.apiClosure(ctx, scratch.allocator(), x)) |c| if (c.eql(y)) return true;
    return false;
}

/// Whether `x` and `y`, types of this module's conformances, are one
/// type constructor: one conformance covers both.
pub fn sameProvider(ctx: *SemContext, x: TypeId, y: TypeId) Error!bool {
    if (x == y) return true;
    const gx = genericSym(ctx, x) orelse return false;
    const gy = genericSym(ctx, y) orelse return false;
    return gx == gy;
}

pub fn genericSym(ctx: *const SemContext, ty: TypeId) ?sema.SymbolRef {
    return switch (ctx.types.get(ty)) {
        .parameterized_nominal => |pn| pn.sym,
        // Every `Slot[n]` is one type constructor's.
        .slot => ctx.builtins.slot,
        else => null,
    };
}

/// An addition is written in the module of its API or of its type, and
/// in the type's own module only under a bound (`add Wrap[T: Shape]`);
/// there a header says the rest. False after a diagnostic.
pub fn checkAddHome(ctx: *SemContext, conf: sema.Conformance, tname: []const u8, api_name: []const u8) Error!bool {
    const own_type = switch (ctx.types.get(conf.ty)) {
        .nominal => |s| ctx.owns(s) and ctx.symbols.items[s.sym].decl_pos != sema.builtin_decl_pos,
        .parameterized_nominal => |pn| ctx.owns(pn.sym) and sema.symbolAt(ctx, pn.sym).decl_pos != sema.builtin_decl_pos,
        else => false,
    };
    if (own_type) {
        const conditional = for (conf.params) |p| {
            if (sema.hasBounds(ctx.symbols.items[p])) break true;
        } else false;
        if (conditional) return true;
        const decl = sema.nominalDecl(ctx, conf.ty).?.symbol();
        const is_enum = for (decl.fields orelse &.{}) |f| {
            if (f.is_variant) break true;
        } else false;
        const params: []const u8 = if (genericSym(ctx, conf.ty) != null) try ctx.arena.allocator().print("[{s}]", .{tparamNames(ctx, decl)}) else "";
        try ctx.err(conf.pos, "`{s}` is declared in this module, so it names `{s}` on its header: `{s} {s}{s}: {s}`; `add` is for a type of another module, a built-in type, or an API a type provides only under a bound", .{ decl.name, api_name, if (is_enum) "enum" else "obj", decl.name, params, api_name });
        return false;
    }
    if (conf.api.module_id != ctx.module_id) {
        try ctx.err(conf.pos, "`add {s}: {s}` is written in the module that declares `{s}`, or the one that declares `{s}`", .{ tname, api_name, api_name, tname });
        return false;
    }
    // It provides the APIs its API builds on too, each of which it may
    // provide only here as well: elsewhere two modules could each give
    // the type one, neither seeing the other.
    var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
    defer scratch.deinit();
    for (try sema.apiClosure(ctx, scratch.allocator(), conf.api)) |c| {
        if (c.module_id == ctx.module_id) continue;
        const cname = try sema.apiName(ctx, c);
        try ctx.err(conf.pos, "`add {s}: {s}` gives `{s}` `{s}` too, which `{s}` builds on, outside the module of `{s}` and of `{s}`: a type provides an API once in the whole program, in its own module or the API's", .{ tname, api_name, tname, cname, api_name, cname, tname });
        return false;
    }
    return true;
}

pub fn tparamNames(ctx: *SemContext, sym: sema.Symbol) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const a = ctx.arena.allocator();
    for (sym.type_params orelse &.{}, 0..) |tp, i| {
        if (i > 0) out.appendSlice(a, ", ") catch return "T";
        out.appendSlice(a, ctx.symbols.items[tp].name) catch return "T";
    }
    return out.items;
}

/// The header of the method whose name is at `pos` in `source`, as
/// written: `fun area(?@) -> Float`, without its comment.
pub fn headerText(source: []const u8, pos: u32) []const u8 {
    const start = (std.mem.findScalarLast(u8, source[0..pos], '\n') orelse 0);
    const end = std.mem.findScalarPos(u8, source, pos, '\n') orelse source.len;
    var line = source[start..end];
    if (std.mem.findScalar(u8, line, '#')) |h| line = line[0..h];
    line = std.mem.trim(u8, line, " \t\r\n");
    if (std.mem.startsWith(u8, line, "pub ")) line = line[4..];
    return line;
}

/// The method's name, parameters, and result, as its header writes them:
/// `size(?@) -> Int!Bad`; `with_result` false stops after the
/// parameters, `next(!@)`.
pub fn signatureText(source: []const u8, pos: u32, with_result: bool) []const u8 {
    const header = headerText(source, pos);
    const name_at = @intFromPtr(source.ptr + pos) -| @intFromPtr(header.ptr);
    if (name_at >= header.len) return header;
    const sig = header[name_at..];
    if (!with_result) {
        var depth: usize = 0;
        for (sig, 0..) |c, i| switch (c) {
            '(' => depth += 1,
            ')' => {
                depth -|= 1;
                if (depth == 0) return sig[0 .. i + 1];
            },
            else => {},
        };
        return sig;
    }
    return clauseless(sig);
}

/// `text` without its `from` and `keeps` clauses.
pub fn clauseless(text: []const u8) []const u8 {
    var end = text.len;
    for ([_][]const u8{ " from ", " keeps " }) |w| if (std.mem.find(u8, text, w)) |i| {
        end = @min(end, i);
    };
    return std.mem.trimEnd(u8, text[0..end], " ");
}

/// The result the header of the method at `pos` writes: `-> Int!Bad`.
pub fn resultText(source: []const u8, pos: u32) []const u8 {
    const sig = signatureText(source, pos, true);
    var depth: usize = 0;
    for (sig, 0..) |c, i| switch (c) {
        '(', '[' => depth += 1,
        ')', ']' => depth -|= 1,
        '-' => if (depth == 0 and i + 1 < sig.len and sig[i + 1] == '>') return sig[i..],
        else => {},
    };
    return "";
}

/// The header of the API's method at `pos` of `source`, as the method
/// `have` of this module writes its own: one declared outside its type
/// names the type (`fun Outside.go(?@)`, `fun Pair[K, V].go(?@)`).
fn headerFor(ctx: *SemContext, source: []const u8, pos: u32, have: Field) Error![]const u8 {
    const header = headerText(source, pos);
    const at = have.decl_pos;
    if (at == 0 or at >= ctx.source.len or !std.mem.startsWith(u8, ctx.source[at..], have.name) or ctx.source[at - 1] != '.') return header;
    var start: usize = at - 1;
    if (start > 0 and ctx.source[start - 1] == ']') start = std.mem.findScalarLast(u8, ctx.source[0..start], '[') orelse return header;
    while (start > 0 and (std.ascii.isAlphanumeric(ctx.source[start - 1]) or ctx.source[start - 1] == '_')) start -= 1;
    const name_at = @intFromPtr(source.ptr + pos) -| @intFromPtr(header.ptr);
    if (name_at >= header.len) return header;
    return ctx.arena.allocator().print("{s}{s}{s}", .{ header[0..name_at], ctx.source[start..at], header[name_at..] });
}

/// What an error says of a method that does not meet its API's. `names`:
/// only in what it calls a parameter, which `_` would mend.
const MethodLack = struct { text: []const u8, names: bool = false };

/// How the method `have` does not meet the API method `w` (of a
/// conformance of `tname`), which asks for the same self, parameters and
/// their modes, compile-time parameters, `once`, and result, its failure
/// included, and for `from` and `keeps` within the API's, by position.
/// Null when it meets it, and when another error says what is wrong.
fn methodLack(ctx: *SemContext, conf: sema.Conformance, tname: []const u8, w: ApiMethod, have: Field) Error!?MethodLack {
    const a = ctx.arena.allocator();
    const owner = try a.print("{s}.{s}", .{ tname, have.name });
    const aname = try sema.apiName(ctx, w.api);
    const src = w.home.source;
    const pos = w.field.decl_pos;
    const header = try headerFor(ctx, src, pos, have);
    if (have.self_mode != w.field.self_mode) {
        return .{ .text = try a.print("`{s}` takes `self` as `{s}`, but `{s}` declares `{s}`; a method meets its API with the same self: write `{s}`", .{ owner, selfSigil(have.self_mode), aname, signatureText(src, pos, false), header }) };
    }
    const want_ty = try apiMethodType(ctx, w, conf, have) orelse return null;
    const want = ctx.types.get(want_ty).function;
    const got = switch (ctx.types.get(have.ty)) {
        .function => |f| f,
        else => return null,
    };
    if (sema.containsPoison(ctx, have.ty) or sema.containsPoison(ctx, want_ty)) return null;
    if (want.ct_params.len != got.ct_params.len) {
        return .{ .text = try a.print("`{s}` takes {d} compile-time parameter{s}, but `{s}` declares `{s}`; a method meets its API with the same compile-time parameters: write `{s}`", .{ owner, got.ct_params.len, CompatCheck.plural(got.ct_params.len), aname, signatureText(src, pos, true), header }) };
    }
    // Each the same kind, of the same type, with the same bounds: a call
    // through the API passes what its brackets promise.
    const api_ct_syms = switch (w.home.types.get(w.field.ty)) {
        .function => |f| f.ct_syms,
        else => &.{},
    };
    for (want.ct_params, got.ct_params, 0..) |wc, gc, i| {
        const gsym: ?sema.Symbol = if (i < got.ct_syms.len and got.ct_syms[i].sym != sema.symbol_invalid) sema.symbolAt(ctx, got.ct_syms[i]).* else null;
        const gname = if (gsym) |s| s.name else "?";
        if (wc != gc) {
            const as: []const u8 = if (ctx.types.get(gc) == .type_var) "a type" else try a.print("`{s}`", .{try sema.formatType(ctx, gc)});
            return .{ .text = try a.print("`{s}` takes `{s}` as {s}, but `{s}` declares `{s}`; a method meets its API with the same compile-time parameters: write `{s}`", .{ owner, gname, as, aname, signatureText(src, pos, true), header }) };
        }
        if (ctx.types.get(gc) != .type_var or i >= api_ct_syms.len or api_ct_syms[i].sym == sema.symbol_invalid) continue;
        if (gsym == null) continue;
        const api_param = api_ct_syms[i];
        const unlike = (try unlikeBounds(a, sema.homeOf(w.home, api_param), api_param.sym, sema.homeOf(ctx, got.ct_syms[i]), got.ct_syms[i].sym)) orelse continue;
        // The body needs a bound its API's method does not state, which
        // its error asks for (`sema.reportStatedBound`): the API's
        // declaration and every implementation state it, which that
        // error says, as a suggestion, and this one is not reported.
        if (ctx.owns(got.ct_syms[i])) if (ctx.stated_errors.getPtr(ctx.localSym(got.ct_syms[i]))) |p| {
            if (p.api == null) {
                p.api = try a.print("; `{s}` declares `{s}`, so its declaration and every implementation of it state the bound too", .{ aname, have.name });
                const d = &ctx.diagnostics.items[p.index];
                d.message = try a.print("{s}{s}", .{ d.message, p.api.? });
                if (d.fix) |f| d.fix = try sema.suggestionOf(a, f);
            }
            return null;
        };
        const by: []const u8 = if (unlike.written.len == 0) "nothing" else try a.print("`{s}`", .{unlike.written});
        return .{ .text = try a.print("`{s}` bounds `{s}` by {s}, but `{s}` declares `{s}`; a method meets its API with the same compile-time parameters: write `{s}`", .{ owner, unlike.name, by, aname, signatureText(src, pos, true), header }) };
    }
    if (want.params.len != got.params.len) {
        return .{ .text = try a.print("`{s}` takes {d} parameter{s}, but `{s}` declares `{s}`; a method meets its API with the same parameters: write `{s}`", .{ owner, got.params.len - 1, CompatCheck.plural(got.params.len - 1), aname, signatureText(src, pos, false), header }) };
    }
    const names = have.param_names orelse &.{};
    for (want.params[1..], got.params[1..], 1..) |wp, gp, i| {
        if (wp == gp) continue;
        return .{ .text = try a.print("`{s}` takes `{s}` as `{s}`, but `{s}` declares `{s}`; a method meets its API with the same parameters: write `{s}`", .{ owner, if (i < names.len) names[i] else "?", try sema.formatType(ctx, gp), aname, signatureText(src, pos, false), header }) };
    }
    // The same names: a call through the API passes its arguments by the
    // API's names, which are the implementation's. A parameter its body
    // ignores may be `_`, as in any function (SPEC "Functions").
    const api_names = w.field.param_names orelse &.{};
    for (names, 0..) |n, i| {
        if (i == 0 or i >= api_names.len or std.mem.eql(u8, n, api_names[i])) continue;
        if (std.mem.eql(u8, n, "_") or std.mem.eql(u8, api_names[i], "_")) continue;
        return .{ .text = try a.print("`{s}` names its parameter `{s}` where `{s}` declares `{s}`; a method meets its API with the same names: write `{s}`", .{ owner, n, aname, api_names[i], header }), .names = true };
    }
    if (want.returns != got.returns) {
        const fails = ctx.types.get(want.returns) == .fallible or ctx.types.get(got.returns) == .fallible;
        const same_ok = sema.okOf(ctx, want.returns) == sema.okOf(ctx, got.returns);
        const got_shown = try sema.formatType(ctx, got.returns);
        const verb: []const u8 = if (ctx.types.get(got.returns) == .fallible) "fails with" else "gives";
        const what: []const u8 = if (fails and same_ok) "set" else "result";
        const result = resultText(src, pos);
        if (result.len == 0) {
            return .{ .text = try a.print("`{s}` {s} `{s}`, but `{s}` declares `{s}`, which gives nothing; a method meets its API with the same result: write `{s}`", .{ owner, verb, got_shown, aname, signatureText(src, pos, true), header }) };
        } else return .{ .text = try a.print("`{s}` {s} `{s}`, but `{s}` declares `{s}`; a method meets its API with the same {s}: write `{s}`", .{ owner, verb, got_shown, aname, signatureText(src, pos, true), what, result }) };
    }
    if (have.origins.once != w.field.origins.once) {
        const at = @ctz(have.origins.once ^ w.field.origins.once);
        const pname = if (at < names.len) names[at] else "?";
        return .{ .text = try a.print("`{s}` takes `{s}` {s} `once`, but `{s}` declares `{s}`; a method meets its API with the same `once`: write `{s}`", .{ owner, pname, if (have.origins.once & sema.paramBit(at) != 0) "with" else "without", aname, signatureText(src, pos, false), header }) };
    }
    // `keeps` and `from` may be narrower, never wider: a call through
    // the API keeps and views what the API says.
    const kept = have.origins.stores & have.origins.viewed;
    const api_kept = w.field.origins.stores & w.field.origins.viewed;
    if (kept & ~api_kept != 0) {
        const extra = kept & ~api_kept;
        const first = @ctz(extra);
        const pname = if (first < names.len) names[first] else "?";
        return .{ .text = try a.print("`{s}` keeps {s}, but `{s}.{s}` keeps {s}: a call through `{s}` would leave `{s}` free while `{s}` still views it; add `keeps {s}` to `{s}.{s}`", .{ owner, try maskNames(a, names, extra), aname, w.field.name, try maskNames(a, api_names, api_kept), aname, pname, tname, if (first < api_names.len) api_names[first] else pname, aname, w.field.name }) };
    }
    var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
    defer scratch.deinit();
    if ((try sema.viewTargets(ctx, scratch.allocator(), got.returns)).isEmpty()) return null;
    const viewed = have.origins.result & ~w.field.origins.result & CompatCheck.paramsMask(got.params.len);
    if (viewed != 0) {
        const first = @ctz(viewed);
        const pname = if (first < names.len) names[first] else "?";
        const fix = if (have.origins.declared)
            try a.print("add `{s}` to the `from` of `{s}.{s}`", .{ pname, aname, w.field.name })
        else
            try a.print("write `from {s}` on `{s}`", .{ try maskList(a, api_names, w.field.origins.result & CompatCheck.paramsMask(got.params.len)), owner });
        return .{ .text = try a.print("`{s}` may give a view of `{s}`, but `{s}.{s}` does not: a call through `{s}` would leave `{s}` free while the result still views it; {s}", .{ owner, pname, aname, w.field.name, aname, pname, fix }) };
    }
    return null;
}

/// The method `have` meets the API method `w` (`methodLack`). Where
/// another API the type provides with the same methods, or one this API
/// builds on, declares the name so that no one method meets both, the
/// error says that, whichever is named first: to write what one asks for
/// would break the other.
fn checkMethodMeets(ctx: *SemContext, index: usize, tname: []const u8, w: ApiMethod, have: Field) Error!void {
    const a = ctx.arena.allocator();
    const conf = ctx.conformances.items[index];
    const lack = try methodLack(ctx, conf, tname, w, have) orelse return;
    for (ctx.conformances.items, 0..) |c, i| {
        if (i != index and !switch (conf.kind) {
            .header => c.kind == .header and try sameProvider(ctx, conf.ty, c.ty),
            // One addition may give several APIs (`add Int: P + Q`), each
            // by its methods; another's are its own.
            else => c.kind == conf.kind and for (c.methods) |m| {
                if (m.decl_pos == have.decl_pos) break true;
            } else false,
        }) continue;
        for (try sema.apiClosure(ctx, a, c.api)) |api| {
            if (api.eql(w.api)) continue;
            const home = sema.apiContext(ctx, api) orelse continue;
            const sym = sema.apiSymbol(ctx, api) orelse continue;
            for (sym.fields orelse &.{}) |f| {
                if (!std.mem.eql(u8, f.name, have.name)) continue;
                const o: ApiMethod = .{ .api = api, .home = home, .field = f };
                const why = try methodsClash(ctx, conf, w, o, have) orelse continue;
                if (why == .names and !lack.names) continue;
                const pair: [2]ApiMethod = if (nameOrder(ctx, o.api, w.api) == .lt) .{ o, w } else .{ w, o };
                const text = try a.print("`{s}.{s}` is to meet `{s}`, which declares `{s}`, and `{s}`, which declares `{s}`; {s}", .{
                    tname,
                    have.name,
                    try sema.apiName(ctx, pair[0].api),
                    signatureText(pair[0].home.source, pair[0].field.decl_pos, true),
                    try sema.apiName(ctx, pair[1].api),
                    signatureText(pair[1].home.source, pair[1].field.decl_pos, true),
                    switch (why) {
                        .kind => "no one method meets both: rename it in one of the two, or provide them on two types",
                        .names => "only a parameter named `_` meets both",
                    },
                });
                // The other of the two says the same.
                for (ctx.diagnostics.items) |d| {
                    if (d.pos == have.decl_pos and std.mem.eql(u8, d.message, text)) return;
                }
                return ctx.err(have.decl_pos, "{s}", .{text});
            }
        }
    }
    try ctx.err(have.decl_pos, "{s}", .{lack.text});
}

/// Why no one method meets both API methods `x` and `y` of a name: they
/// differ in what a method has the same as its API (`methodLack`), or
/// only in what they call a parameter. Null when one could, and when
/// `have` takes another number of compile-time parameters than they do,
/// so that their types cannot be compared yet.
fn methodsClash(ctx: *SemContext, conf: sema.Conformance, x: ApiMethod, y: ApiMethod, have: Field) Error!?enum { kind, names } {
    if (x.field.self_mode != y.field.self_mode or x.field.origins.once != y.field.origins.once) return .kind;
    const x_ty = try apiMethodType(ctx, x, conf, have) orelse return null;
    const y_ty = try apiMethodType(ctx, y, conf, have) orelse return null;
    if (sema.containsPoison(ctx, x_ty) or sema.containsPoison(ctx, y_ty)) return null;
    const xf = ctx.types.get(x_ty).function;
    const yf = ctx.types.get(y_ty).function;
    if (xf.ct_params.len != yf.ct_params.len or xf.params.len != yf.params.len) return .kind;
    if (xf.ct_params.len != ctx.types.get(have.ty).function.ct_params.len) return null;
    if (!std.mem.eql(TypeId, xf.ct_params, yf.ct_params) or !std.mem.eql(TypeId, xf.params[1..], yf.params[1..]) or xf.returns != yf.returns) return .kind;
    for (x.home.types.get(x.field.ty).function.ct_syms, y.home.types.get(y.field.ty).function.ct_syms) |xp, yp| {
        if (xp.sym == sema.symbol_invalid or yp.sym == sema.symbol_invalid) continue;
        if (try unlikeBounds(ctx.arena.allocator(), sema.homeOf(x.home, xp), xp.sym, sema.homeOf(y.home, yp), yp.sym) != null) return .kind;
    }
    const x_names = x.field.param_names orelse &.{};
    const y_names = y.field.param_names orelse &.{};
    for (x_names, 0..) |n, i| {
        if (i == 0 or i >= y_names.len or std.mem.eql(u8, n, "_") or std.mem.eql(u8, y_names[i], "_")) continue;
        if (!std.mem.eql(u8, n, y_names[i])) return .names;
    }
    return null;
}

/// Whether type parameters `x` (of module `xc`) and `y` (of `yc`) are
/// bounded alike: the same built-in APIs and the same of a program's own,
/// with what each implies and builds on (`[K: Hash]` is `[K: Hash +
/// Eq]`).
pub fn sameBounds(xc: *const SemContext, x: sema.Symbol, yc: *const SemContext, y: sema.Symbol) Error!bool {
    if (!sema.boundApis(xc, x).eql(sema.boundApis(yc, y))) return false;
    var scratch = std.heap.ArenaAllocator.init(xc.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    var xs: std.ArrayList(sema.ApiRef) = .empty;
    var ys: std.ArrayList(sema.ApiRef) = .empty;
    for (x.user_apis) |r| try xs.appendSlice(a, try sema.apiClosure(xc, a, r));
    for (y.user_apis) |r| try ys.appendSlice(a, try sema.apiClosure(yc, a, r));
    for ([_][2][]const sema.ApiRef{ .{ xs.items, ys.items }, .{ ys.items, xs.items } }) |pair| {
        for (pair[0]) |r| {
            const found = for (pair[1]) |o| {
                if (o.eql(r)) break true;
            } else false;
            if (!found) return false;
        }
    }
    return true;
}

/// A type parameter, or an associated type of one, by its name and its
/// bounds as written.
const Unlike = struct { name: []const u8, written: []const u8 };

/// Type parameter `y` of module `yc`, or the associated type of it, at
/// any depth (`U.Item`), that is not bounded as `x` of module `xc` is
/// (`sameBounds`); null when all are. An associated type that only one of
/// them names has no bound of its own in the other, only what its API
/// gives it.
fn unlikeBounds(a: std.mem.Allocator, xc: *const SemContext, x: SymbolId, yc: *const SemContext, y: SymbolId) Error!?Unlike {
    const xs = xc.symbols.items[x];
    const ys = yc.symbols.items[y];
    if (!try sameBounds(xc, xs, yc, ys)) return .{ .name = ys.name, .written = try sema.formatBounds(yc, a, ys, null) };
    for (ys.assoc) |ya| {
        if (assocLike(xc, xs, yc.symbols.items[ya].assoc_of.?)) |xa| {
            if (try unlikeBounds(a, xc, xa, yc, ya)) |u| return u;
        } else if (boundedWithin(yc, ya)) |b| return .{ .name = b.name, .written = try sema.formatBounds(yc, a, b, null) };
    }
    for (xs.assoc) |xa| {
        if (assocLike(yc, ys, xc.symbols.items[xa].assoc_of.?) != null) continue;
        if (boundedWithin(xc, xa)) |b| return .{ .name = try a.print("{s}{s}", .{ ys.name, b.name[xs.name.len..] }), .written = "" };
    }
    return null;
}

/// The associated type of `base`, of module `c`, that is what `of` is of
/// another parameter.
fn assocLike(c: *const SemContext, base: sema.Symbol, of: sema.AssocOf) ?SymbolId {
    for (base.assoc) |s| {
        const o = c.symbols.items[s].assoc_of.?;
        if (std.mem.eql(u8, o.name, of.name) and o.api.sameApi(of.api)) return s;
    }
    return null;
}

/// Associated type `s` of module `c`, or one of its own, that has a bound.
fn boundedWithin(c: *const SemContext, s: SymbolId) ?sema.Symbol {
    const sym = c.symbols.items[s];
    if (sema.boundApis(c, sym).count() > 0 or sym.user_apis.len > 0) return sym;
    for (sym.assoc) |inner| if (boundedWithin(c, inner)) |b| return b;
    return null;
}

pub fn selfSigil(r: sema.SelfMode) []const u8 {
    return switch (r) {
        .read => "?@",
        .write => "!@",
        .value => "<@",
        .none => "nothing",
    };
}

/// The parameters `mask` names, as an error lists them: `` `s` ``,
/// `` `s`, `t` ``, or `nothing`.
pub fn maskNames(a: std.mem.Allocator, names: []const []const u8, mask: sema.ParamMask) Error![]const u8 {
    if (mask == 0) return "nothing";
    var out: std.ArrayList(u8) = .empty;
    for (names, 0..) |n, i| {
        if (i >= 64 or mask & sema.paramBit(i) == 0) continue;
        if (out.items.len > 0) try out.appendSlice(a, ", ");
        try out.print(a, "`{s}`", .{n});
    }
    return out.items;
}

/// The parameters `mask` names, joined for a `from` clause: `@, a`.
pub fn maskList(a: std.mem.Allocator, names: []const []const u8, mask: sema.ParamMask) Error![]const u8 {
    if (mask == 0) return "static";
    var out: std.ArrayList(u8) = .empty;
    for (names, 0..) |n, i| {
        if (i >= 64 or mask & sema.paramBit(i) == 0) continue;
        if (out.items.len > 0) try out.appendSlice(a, ", ");
        try out.appendSlice(a, n);
    }
    return out.items;
}

/// The type the API method `w` gives a conformance's method, in this
/// module's types: `Self` is the conformance's type, and each of the
/// API method's compile-time parameters the method's own (`have`), in
/// order. Null when the two take different numbers of them, which the
/// caller reports.
pub fn apiMethodType(ctx: *SemContext, w: ApiMethod, conf: sema.Conformance, have: Field) Error!?TypeId {
    const local_ty = if (w.home == @as(*const SemContext, ctx)) w.field.ty else try sema.importType(ctx, w.home, w.field.ty, w.api.module_id);
    const f = switch (ctx.types.get(local_ty)) {
        .function => |f| f,
        else => return null,
    };
    const got = switch (ctx.types.get(have.ty)) {
        .function => |g| g,
        else => return null,
    };
    const api_sym = sema.apiSymbol(ctx, w.api) orelse return null;
    const home_self = (api_sym.type_params orelse return null)[0];
    var params: std.ArrayList(SymbolRef) = .empty;
    var args: std.ArrayList(TypeId) = .empty;
    const a = ctx.arena.allocator();
    try params.append(a, w.home.ref(home_self));
    try args.append(a, conf.ty);
    // An associated type no method of the type gives (`sema.inferAssoc`)
    // stays the API's own, so what each method lacks is still said.
    for (sema.apiAssocParams(ctx, w.api)) |p| {
        const item = w.home.ref(p);
        if (try sema.assocSubst(ctx, item, .{ .params = params.items[0..1], .args = args.items[0..1] }) != null) continue;
        try params.append(a, item);
        try args.append(a, try ctx.intern(.{ .type_var = item }));
    }
    if (f.ct_syms.len == got.ct_syms.len) for (f.ct_syms, got.ct_syms, 0..) |p, g, i| {
        if (p.sym == sema.symbol_invalid or g.sym == sema.symbol_invalid) continue;
        try params.append(a, p);
        const is_type = ctx.types.get(got.ct_params[i]) == .type_var;
        try args.append(a, try ctx.intern(if (is_type) .{ .type_var = g } else .{ .ct_param = g }));
    };
    return try sema.substituteType(ctx, local_ty, .{ .params = params.items, .args = args.items });
}

/// Why `==` is not defined for a type, as a diagnostic says it.
pub fn notEquatableReason(ctx: *SemContext, n: sema.NotEquatable) Error![]const u8 {
    const a = ctx.arena.allocator();
    const t = try sema.formatType(ctx, n.ty);
    if (n.path.len > 0) return switch (n.why) {
        .handle => a.print("field `{s}` is a handle `{s}`, which could compare by identity or by content", .{ n.path, t }),
        .closure => a.print("field `{s}` is an owned closure `{s}`", .{ n.path, t }),
        .function => a.print("field `{s}` is a function value", .{n.path}),
        .no_eq => a.print("field `{s}` is a `{s}`, which has no `==`", .{ n.path, t }),
        .view => a.print("field `{s}` holds a `?T`, `!T`, or slice", .{n.path}),
        .drop => a.print("field `{s}` is a `{s}`: `{s}` declares `drop`", .{ n.path, t, t }),
        .unique => a.print("field `{s}` is a `{s}`, which is unique", .{ n.path, t }),
        .lanes => a.print("field `{s}` is a `{s}`, whose `==` compares lane by lane; compare the fields and reduce the mask: `(x.{s} == y.{s}).all()`", .{ n.path, t, n.path, n.path }),
        .float => a.print("field `{s}` is a `{s}`, and `==` calls `0.0` and `-0.0` equal and NaN equal to nothing", .{ n.path, t }),
        .own_eq => a.print("field `{s}` is a `{s}`, which declares its own `==` and no hash of its own", .{ n.path, t }),
        .object => a.print("field `{s}` is a `{s}`, and two API objects may hide two types, which `==` cannot compare", .{ n.path, t }),
    };
    return switch (n.why) {
        .handle => a.print("`{s}` is a handle, which could compare by identity or by content", .{t}),
        .closure => a.print("`{s}` is an owned closure", .{t}),
        .function => a.print("`{s}` is a function value", .{t}),
        .no_eq => a.print("`{s}` has no `==`", .{t}),
        .view => a.print("`{s}` is a view", .{t}),
        .drop => a.print("`{s}` declares `drop`", .{t}),
        .unique => a.print("`{s}` is unique", .{t}),
        .lanes => a.print("`{s}` holds a vector, whose `==` compares lane by lane", .{t}),
        .float => a.print("`==` calls `0.0` and `-0.0` equal and NaN equal to nothing; hash its bits, `x.bits().hash()`", .{}),
        .own_eq => sema.ownEqUnhashed(ctx, n.ty),
        .object => a.print("two API objects may hide two types, which `==` cannot compare", .{}),
    };
}

pub fn satisfies(ctx: *SemContext, ty: TypeId, req: Requirement) Error!bool {
    return switch (req) {
        .numeric, .bytes => sema.isNumeric(ctx, ty),
        .records => switch (try sema.bytesRecord(ctx, ty)) {
            // A generic body's bytes are not an embedded file's, known
            // where the call is written, so every bit pattern is a value.
            .record => |r| r.checks.len == 0,
            .not => false,
        },
        .ordered => sema.isNumeric(ctx, ty) or ctx.types.get(ty) == .string_view or ctx.types.get(ty) == .static or sema.isOrderedEnum(ctx, ty) or (try sema.lacks(ctx, ty, .Ord)) == null,
        .integer => sema.isInteger(ctx, ty),
        .signed => switch (ctx.types.get(ty)) {
            .int => |info| info.signed,
            .float => true,
            else => false,
        },
        .float => ctx.types.get(ty) == .float,
        .fits => |v| sema.isNumeric(ctx, ty) and CompatCheck.holdsInt(ctx, ty, v),
        .constant => |each| switch (ctx.types.get(ty)) {
            .int => |info| each[sema.eachIndex(info)] != null,
            else => false,
        },
        .divisor => |each| switch (ctx.types.get(ty)) {
            .int => |info| each[sema.eachIndex(info)] != @as(?sema.Wide, 0),
            else => true,
        },
        .wide_float => switch (ctx.types.get(ty)) {
            .float => |f| f.bits != 32,
            else => false,
        },
        .shift => |v| switch (ctx.types.get(ty)) {
            .int => |info| v < info.width(),
            else => false,
        },
        .copies => sema.copies(ctx, ty) != .no,
        .clones => (try sema.lacks(ctx, ty, .Clone)) == null,
        .no_cleanup => !sema.typeHasDropGlue(ctx, ty),
        .lane_count => switch (ctx.types.get(ty)) {
            .ct_value => |v| sema.lanesInRange(v.int),
            else => false,
        },
        .slot_count => sema.slotCount(ctx, ty) != null,
        .sized => !sema.holdsVector(ctx, ty),
        .array_len => switch (ctx.types.get(ty)) {
            .ct_value => |v| v.int >= 0 and v.int <= sema.max_array_len,
            else => false,
        },
        .matched_len => |lens| switch (ctx.types.get(ty)) {
            .ct_value => |v| for (lens) |iv| {
                if (v.int >= iv[0] and v.int <= iv[1]) break true;
            } else false,
            else => false,
        },
        .equatable => sema.isEquatable(ctx, ty),
        .hashable => CompatCheck.isText(ctx, ty) or (try sema.notHashable(ctx, ty, null)) == null,
        .whole_division => sema.isInteger(ctx, ty),
        // An API object prints only by the `Print` its braces or API name.
        .printable => try sema.printable(ctx, ty) and try sema.objectUnprinted(ctx, ty) == null,
        .not_error => ctx.types.get(ty) != .any_error and !sema.isErrorSet(ctx, ty),
        .error_set => sema.isErrorValue(ctx, ty),
        .not_function => ctx.types.get(ty) != .function,
        .no_write_view => !sema.nestsWriteView(ctx, ty),
        .named => sema.unnameable(ctx, ty) == null,
        .frozen => (try sema.frozenBlocker(ctx, ty)) == null,
        .no_task => !sema.holdsTask(ctx, ty),
        .actor_takes => !sema.holdsWriteView(ctx, ty),
        .word => sema.isWordValue(ctx, ty),
        .counted => ty == ctx.types.int_id,
        .task => |reach| (try sema.taskBlocker(ctx, ty, reach)) == null,
        .meets => |api| (try sema.lacks(ctx, ty, api)) == null,
        .order => (try sema.lacks(ctx, ty, .Ord)) == null,
        .extreme => |op| !try sema.declaresMember(ctx, ty, @tagName(op)),
    };
}
