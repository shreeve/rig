//! Generic bodies: what a body over type parameters requires of its
//! instances (`plain_reqs`, callables, associated types), checked at
//! each instance.

const std = @import("std");
const parser = @import("../parser.zig");
const sema = @import("../sema.zig");
const diag = @import("../diag.zig");
const lowering = @import("../lower.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const TypeId = sema.TypeId;
const SymbolId = sema.SymbolId;
const SymbolRef = sema.SymbolRef;
const Error = std.mem.Allocator.Error;
const state = @import("state.zig");
const transfer = @import("transfer.zig");
const rules = @import("rules.zig");
const origins = @import("origins.zig");
const types = @import("types.zig");
const notes = @import("notes.zig");
const again = @import("again.zig");
const Checker = state.Checker;
const Loan = state.Loan;
const PlainRequirement = state.PlainRequirement;
const Value = state.Value;
const VarId = state.VarId;
const containsLoan = state.containsLoan;
const unsigiled = state.unsigiled;

// -----------------------------------------------------------------------------
// Generic bodies: what an instance may do
// -----------------------------------------------------------------------------

/// A type parameter with bounds is checked against its bounds alone:
/// a body copies a `T` only when its bounds name `Copy`, and stores
/// one where no loan is tracked only when they name `Owned`. A
/// parameter of a declaration (every generic's, `sema.statedError`) gets
/// one error, at the parameter, with the bounds to write and a note
/// where the body first needs them.
pub fn checkBoundedCopies(self: *Checker) Error!void {
    const ctx = self.sema;
    const a = self.arena();
    const Stated = struct { param: sema.SymbolId, adds: sema.Apis, does: std.ArrayList([]const u8), pos: u32 };
    var stated: std.ArrayList(Stated) = .empty;
    for (self.plain_reqs.items[0..self.own_plain_reqs]) |r| {
        // A function value's requirement is no bound's: each instance,
        // or each call of the method, answers it (`checkCallables`).
        // So is a view a declared call keeps in the body's own value
        // (`.kept`), as one a function value stores there is
        // (`heldStore`).
        if (r.item.len > 0 or r.callable != null or r.again != null or (r.view and r.home == .kept)) continue;
        const sym = ctx.symbols.items[r.param];
        if (!sema.checkedByBounds(sym)) continue;
        // Where `$plain(T)` has held, a `T` copies and holds no loan.
        if (sema.narrowedAt(ctx, 0, r.pos, r.param)) continue;
        const api: sema.Api = if (r.view) .Owned else .Copy;
        if (sema.boundApis(ctx, sym).contains(api)) continue;
        if (try sema.boundsMisplaced(ctx, r.param, r.pos)) continue;
        if (sym.flags.states_bounds and ctx.stated.contains(r.param)) {
            const does = try sema.boundUse(a, api, sym.name, "");
            const s = for (stated.items) |*s| {
                if (s.param == r.param) break s;
            } else blk: {
                try stated.append(a, .{ .param = r.param, .adds = .empty, .does = .empty, .pos = r.pos });
                break :blk &stated.items[stated.items.len - 1];
            };
            s.adds.insert(api);
            const seen = for (s.does.items) |d| {
                if (std.mem.eql(u8, d, does)) break true;
            } else false;
            if (!seen) try s.does.append(a, does);
            continue;
        }
        const what = if (r.view) try std.fmt.allocPrint(a, "a value that holds no view, which {s} keeps", .{r.home.keeper()}) else if (r.element) "taking an element its collection still owns" else "a copy";
        try notes.err(self, r.pos, "{s}", .{try sema.unboundedMessage(ctx, a, sym, api, what)});
    }
    for (stated.items) |s| {
        const e = (try sema.statedError(ctx, a, s.param, s.adds, s.does.items)) orelse continue;
        const n = self.diagnostics.items.len;
        try notes.err(self, ctx.symbols.items[s.param].decl_pos, "{s}", .{e.message});
        if (self.diagnostics.items.len > n) self.diagnostics.items[n].fix = e.fix;
        try notes.note(self, s.pos, "here", .{});
    }
}

/// Generic bodies are checked once, for a `T` that may own a resource.
/// Each instantiation the module makes must fit that: an argument
/// with drop glue only where the bodies never copy a `T`, no write
/// view in an argument (a write view is never stored in a value),
/// and a view only where the body stores no `T` where no loan is
/// tracked. A method's instance checks its own parameters; its
/// type's are checked with self's instance. An instance an earlier
/// module made is checked there (`sema.checkedBefore`).
pub fn checkInstantiations(self: *Checker) Error!void {
    const ctx = self.sema;
    var key: sema.InstanceKey = .{};
    defer key.deinit(ctx.allocator);
    for (ctx.fn_instances.items) |f| {
        if (try sema.checkedBefore(ctx, try key.ofFn(ctx, f.inst)) != null) continue;
        // A method under bounds, refused where it is reached (`checkReaches`).
        if (f.inst.of != null and self.reach_said.contains(f.inst)) continue;
        const shown = try sema.formatFnInstanceIn(ctx, self.arena(), f.inst);
        var found = self.errors_found;
        for (f.inst.ownParams(), f.inst.ownArgs()) |param, arg| {
            if (types.carriesWriteView(self, arg)) {
                // The call's instance of the API's method reports it.
                if (f.through_api) continue;
                const pname = sema.symbolAt(ctx, param).name;
                try notes.err(self, f.site, "`{s}` cannot use `{s} = {s}`: a write view is never stored inside a value; take `!{s}` in its signature instead", .{ shown, pname, try sema.formatTypeIn(ctx, self.arena(), arg), pname });
                continue;
            }
            try checkCopies(self, f.site, shown, param, arg, f.inst.subst());
            try checkViews(self, f.site, shown, param, arg, f.inst.subst());
            try checkCallables(self, f.site, shown, param, arg, f.inst.subst(), null);
            if (try checkItems(self, f.site, shown, param, arg, f.inst.subst())) if (f.via) |via| try noteVia(self, f.site, shown, via);
            if (self.errors_found != found) self.instance_said = true;
            if (!self.instance_said and try again.checkInstance(self, f.site, shown, param, f.inst.subst())) {
                if (f.via) |via| try noteVia(self, f.site, shown, via);
                // Each instance is asked, whatever another's body breaks.
                found = self.errors_found;
            }
        }
        // An API's default with parameters of its own counts none as its
        // instance's own (`sema.implReach`): the reach asked its body at
        // `Self` alone and the call's instance of the API's method at the
        // others alone, each with every fact of the rest true. Here it is
        // asked at all of them, which the build looks for (`rig.asked`). What
        // `Self`, the first, is asked is of the API's other defaults.
        if (f.inst.own == 0 and self.errors_found == 0) for (f.inst.params[1..]) |param| {
            if (try again.checkInstance(self, f.site, shown, param, f.inst.subst())) break;
        };
    }
    var it = ctx.instantiation_sites.iterator();
    while (it.next()) |entry| {
        const pn = switch (ctx.types.get(entry.key_ptr.*)) {
            .parameterized_nominal => |pn| pn,
            else => continue,
        };
        const base = sema.symbolAt(ctx, pn.sym).*;
        if (base.decl_pos == sema.builtin_decl_pos) continue;
        if (base.type_params == null) continue;
        if (try sema.checkedBefore(ctx, try key.ofType(ctx, entry.key_ptr.*)) != null) continue;
        const site = entry.value_ptr.*;
        var found = self.errors_found;
        const shown = try sema.formatTypeIn(ctx, self.arena(), entry.key_ptr.*);
        for (sema.paramRefs(ctx, pn.sym), 0..) |param, i| {
            if (i >= pn.args.len) break;
            const arg = pn.args[i];
            const pname = sema.symbolAt(ctx, param).name;
            const aname = try sema.formatTypeIn(ctx, self.arena(), arg);
            if (types.carriesWriteView(self, arg)) {
                try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: a write view is never stored inside a value", .{ shown, pname, aname });
                continue;
            }
            const subst: sema.TypeSubst = .{ .params = sema.paramRefs(ctx, pn.sym), .args = pn.args };
            try checkCopies(self, site, shown, param, arg, subst);
            try checkViews(self, site, shown, param, arg, subst);
            try checkCallables(self, site, shown, param, arg, subst, pn.sym);
            _ = try checkItems(self, site, shown, param, arg, subst);
            if (self.errors_found != found) self.instance_said = true;
            if (!self.instance_said and try again.checkInstance(self, site, shown, param, subst)) found = self.errors_found;
        }
    }
}

/// The instance `via` makes the instance `shown`, at `site`.
fn noteVia(self: *Checker, site: u32, shown: []const u8, via: sema.InstanceRoot) Error!void {
    const by = switch (via) {
        .type => |t| try sema.formatTypeIn(self.sema, self.arena(), t),
        .func => |g| try sema.formatFnInstanceIn(self.sema, self.arena(), g),
    };
    try notes.note(self, site, "`{s}` is made by `{s}`", .{ shown, by });
}

/// What type parameter or associated type `sym` of `home` stands for at
/// `subst`; null where it still names a parameter, which another instance
/// binds, or follows an error.
pub fn standsFor(self: *Checker, home: *const sema.SemContext, sym: SymbolId, subst: sema.TypeSubst) Error!?TypeId {
    const ctx = self.sema;
    const t = subst.lookup(home.ref(sym)) orelse try sema.assocSubst(self.interner, home.ref(sym), subst) orelse return null;
    return if (ctx.typeInfo(t).has_type_var or sema.containsPoison(ctx, t)) null else t;
}

/// An instance whose argument for `param` holds a view, or a `?String`,
/// which may view a String, where a generic body stores a `param`
/// where no loan is tracked.
pub fn checkViews(self: *Checker, site: u32, shown: []const u8, param: SymbolRef, arg: TypeId, subst: sema.TypeSubst) Error!void {
    const ctx = self.sema;
    if (!types.mayCarryLoan(self, arg)) return;
    const pname = sema.symbolAt(ctx, param).name;
    const on = reqsOf(self, param);
    for (on.list) |r0| {
        const r = on.on(ctx, r0, param) orelse continue;
        if (!r.view) continue;
        if (!try sema.liveAt(ctx, r.module_id, r.pos, subst.params, subst.args)) continue;
        const why = (try sema.objectLoanReason(ctx, self.arena(), arg)) orelse if (sema.holdsMarkedView(ctx, arg)) "a view keeps what it views read-only" else "a `?String` may view a String (a `Static` holds no view)";
        if (r.home == .kept) {
            try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body lets a call keep a view of memory it owns in a value of its own that holds `{s}`s, where it tracks no view, and {s}; use a `{s}` that owns what it holds", .{ shown, pname, try sema.formatTypeIn(ctx, self.arena(), arg), pname, why, pname });
            try notes.noteIn(self, r.module_id, r.pos, "the call keeps the view here", .{});
            return;
        }
        try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body {s}, which holds no view, and {s}", .{ shown, pname, try sema.formatTypeIn(ctx, self.arena(), arg), try r.home.doing(self.arena(), pname), why });
        try notes.noteIn(self, r.module_id, r.pos, "`{s}` {s}", .{ pname, r.home.site() });
        return;
    }
}

/// An instance whose argument for `param` can hold a view, where a
/// generic body gives a function value a view of memory the body
/// owns and may put it in a `param` the body holds by value
/// (`PlainRequirement.callable`): refused where the function value's
/// type, at the instance, may keep the view there. At a type's
/// instance (`of`), a requirement a method's body makes is left to where
/// the program reaches the method (`checkReaches`), but for one that
/// gives the type a built-in API's meaning (`ownsApiAt`).
pub fn checkCallables(self: *Checker, site: u32, shown: []const u8, param: SymbolRef, arg: TypeId, subst: sema.TypeSubst, of: ?SymbolRef) Error!void {
    // An API method's result may hold a view though the argument holds
    // none: `M = Mv` whose `Item` is a `?String`.
    const carries = types.mayCarryLoan(self, arg);
    const on = reqsOf(self, param);
    for (on.list) |r0| {
        const r = on.on(self.sema, r0, param) orelse continue;
        if (r.callable == null) continue;
        if (!carries and !r.api and !r.assoc) continue;
        if (of) |sym| if (r.method) |m| if (!ownsApiAt(self.sema, sym, m)) continue;
        if (try callableRefuses(self, r, subst)) |inst| {
            try reportCallable(self, on.home, site, shown, r, arg, inst);
            return;
        }
    }
}

/// Whether the method at `pos` gives the type `sym` a built-in API's
/// meaning (`sema.ownApiMethod`): `print(x)`, `a == b`, a Set's hash,
/// and a sort run it where the program writes no call of it, so every
/// instance of the type reaches it.
fn ownsApiAt(ctx: *const sema.SemContext, sym: SymbolRef, pos: u32) bool {
    const decl = sema.symbolAt(ctx, sym).*;
    for (std.enums.values(sema.Api)) |api| {
        if (sema.ownApiMethod(decl, api)) |m| if (m.decl_pos == pos) return true;
    }
    return false;
}

/// The type of requirement `r`'s function value at `subst`, when that
/// instance refuses it: one that, at its arguments, may keep a view
/// argument's view in what it writes (its default origins, Core
/// sentence 7), or, for a result the body holds, gives a result that
/// can hold a view, its own or an argument's. Null where it does not,
/// or where the type still names a parameter another instance binds.
pub fn callableRefuses(self: *Checker, r: PlainRequirement, subst: sema.TypeSubst) Error!?TypeId {
    const ctx = self.sema;
    const interner = self.interner;
    if (!try sema.liveAt(ctx, r.module_id, r.pos, subst.params, subst.args)) return null;
    const inst = try sema.substituteType(interner, r.callable.?, subst);
    if (ctx.typeInfo(inst).has_type_var or sema.containsPoison(ctx, inst)) {
        try expectBound(self, r, inst, subst);
        return null;
    }
    if (r.api) return if (sema.mayHoldView(ctx, inst)) inst else null;
    const f = sema.calledFn(ctx, inst) orelse return null;
    if (r.in_result) return if (sema.mayHoldView(ctx, f.returns)) inst else null;
    // The views it is passed, not the function values: what one of
    // those holds is its own (Core sentence 7).
    var viewed: sema.ParamMask = 0;
    for (f.params, 0..) |pt, i| if (sema.viewParam(ctx, pt) and sema.calledFn(ctx, pt) == null) {
        viewed |= sema.paramBit(i);
    };
    var scratch = std.heap.ArenaAllocator.init(self.gpa);
    defer scratch.deinit();
    const o = try sema.defaultOrigins(ctx, scratch.allocator(), f);
    return if (o.stores & viewed != 0) inst else null;
}

/// What instance `subst` of requirement `r`'s body makes of its type, `inst`,
/// names no parameter that every use of the body binds
/// (`sema.alwaysBound`), where each argument is known: a compiler bug, and
/// an error in every build, never a check left out.
fn expectBound(self: *Checker, r: PlainRequirement, inst: TypeId, subst: sema.TypeSubst) Error!void {
    const ctx = self.sema;
    for (subst.args) |t| if (ctx.typeInfo(t).has_type_var or sema.containsPoison(ctx, t)) return;
    var held: std.ArrayList(SymbolId) = .empty;
    try sema.reachedTypeVars(ctx, inst, &held, self.arena());
    const home: *const sema.SemContext = if (r.module_id == 0) ctx else ctx.foreign_semas.get(r.module_id) orelse ctx;
    for (held.items) |p| if (p < home.symbols.items.len and sema.alwaysBound(home, p)) return unbound(self, home, p, r.pos);
}

/// Report that a use of a body of `home` gives its parameter `param` no
/// argument (`sema.alwaysBound`), which the body asks something of at `pos`.
fn unbound(self: *Checker, home: *const sema.SemContext, param: SymbolId, pos: u32) Error!void {
    try notes.err(self, if (home == self.sema) pos else 0, "internal error: a use of this generic body gives its `{s}` no argument, so what the body requires of it is not asked", .{home.symbols.items[param].name});
}

/// `shown` cannot use `param = arg` (requirement `r`): at `site`, with
/// a note at the body's call. `inst` is the function value's type
/// there.
pub fn reportCallable(self: *Checker, home: *const sema.SemContext, site: u32, shown: []const u8, r: PlainRequirement, arg: TypeId, inst: TypeId) Error!void {
    const ctx = self.sema;
    const a = self.arena();
    const pname = home.symbols.items[r.param].name;
    const aname = try sema.formatTypeIn(ctx, a, arg);
    const fname = try sema.formatTypeIn(ctx, a, inst);
    if (r.api) {
        try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body holds what an API method gives when passed a view of memory it owns, and tracks no view in it, but at `{s}` it is a `{s}`, which can hold the view; use a `{s}` whose method's result owns what it holds", .{ shown, pname, aname, aname, fname, pname });
        try notes.noteIn(self, r.module_id, r.pos, "the method is passed the view here", .{});
    } else if (r.assoc) {
        // The argument holds no view; one of its associated types can.
        try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body passes a `{s}` a view of memory it owns, and tracks no view in what the function value gives or writes, but at `{s}` that can hold the view; use a `{s}` whose associated types own what they hold", .{ shown, pname, aname, fname, aname, pname });
        try notes.noteIn(self, r.module_id, r.pos, "the function value is passed the view here", .{});
    } else if (r.in_result) {
        try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body holds as a `{s}` what a `{s}` gives when passed a view, and tracks no view in it, but a `{s}` can hold a view; use a `{s}` that owns what it holds", .{ shown, pname, aname, pname, fname, aname, pname });
        try notes.noteIn(self, r.module_id, r.pos, "the body holds the result as a `{s}` here", .{pname});
    } else {
        try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body passes a `{s}` a view beside a write view of a `{s}` it holds, whose views it does not track, and a `{s}` can hold the view; use a `{s}` that owns what it holds", .{ shown, pname, aname, fname, pname, aname, pname });
        try notes.noteIn(self, r.module_id, r.pos, "the body passes the views here", .{});
    }
}

/// The function value's type `callable` must keep no view of memory
/// the body owns in a value of a type parameter's type, at each
/// instance (`PlainRequirement.callable`): through what it writes, or,
/// `in_result`, through its result, which the body holds as one.
/// Recorded on the type parameters that hold the view: those of its
/// write parameters' types, or of its result's.
pub fn requireCallable(self: *Checker, pos: u32, callable: TypeId, in_result: bool) Error!void {
    const ctx = self.sema;
    if (!ctx.typeInfo(callable).has_type_var) return;
    const f = sema.calledFn(ctx, callable) orelse return;
    var held: std.ArrayList(SymbolId) = .empty;
    // Each of several results (`-> (K, ?String)`), as one.
    if (in_result) switch (ctx.types.get(f.returns)) {
        .results => |parts| for (parts) |part| try sema.reachedTypeVars(ctx, part, &held, self.arena()),
        else => try sema.reachedTypeVars(ctx, f.returns, &held, self.arena()),
    } else for (f.params) |pt| {
        if (types.carriesWriteView(self, pt)) try sema.reachedTypeVars(ctx, pt, &held, self.arena());
    }
    for (held.items) |sym| {
        // An associated type's instance is its base's (`M` of `M.Item`).
        const of = ctx.symbols.items[sym].assoc_of;
        const param = if (of) |o| o.base else sym;
        const req: PlainRequirement = .{ .param = param, .pos = pos, .callable = callable, .in_result = in_result, .assoc = of != null, .method = self.method_pos };
        if (hasRequirement(self, req)) continue;
        try self.plain_reqs.append(self.gpa, req);
    }
}

/// `requireCallable` for a function value's result, held as a value of
/// a type parameter's type, given `carried`: at once where it views
/// memory the body owns, and where it views only what a write view
/// parameter sees, at the body's end if the body writes through one
/// (`requireWritten`): what it views changes only then.
pub fn requireResult(self: *Checker, pos: u32, callable: TypeId, carried: state.Value) Error!void {
    if (types.viewsOwned(self, carried)) return requireCallable(self, pos, callable, true);
    try self.written_reqs.append(self.gpa, .{ .pos = pos, .callable = callable });
}

/// A call of a bound API method (`m.make(?t)`, `-> Item from s`) whose
/// result `ty` carries a type parameter or an associated type the call
/// makes (`sema.carriesUnownedParam`), given `carried`: the body tracks
/// no view in it, so each instance's must hold none. At once where it
/// views memory the body owns; where it views only what a write view
/// parameter sees, at the body's end if the body writes through one
/// (`requireWritten`), as for a function value's result.
pub fn requireApiResult(self: *Checker, pos: u32, ty: TypeId, carried: state.Value) Error!void {
    if (types.viewsOwned(self, carried)) return requireApiNow(self, pos, ty);
    try self.written_reqs.append(self.gpa, .{ .pos = pos, .callable = ty, .api = true });
}

/// `requireApiResult`'s requirement, on each type parameter whose
/// instance gives `ty`: an associated type's base (`M` of `M.Item`), or
/// the parameter itself.
pub fn requireApiNow(self: *Checker, pos: u32, ty: TypeId) Error!void {
    const ctx = self.sema;
    if (!ctx.typeInfo(ty).has_type_var) return;
    var held: std.ArrayList(SymbolId) = .empty;
    switch (ctx.types.get(ty)) {
        .results => |parts| for (parts) |part| try sema.reachedTypeVars(ctx, part, &held, self.arena()),
        else => try sema.reachedTypeVars(ctx, ty, &held, self.arena()),
    }
    for (held.items) |sym| {
        const param = if (ctx.symbols.items[sym].assoc_of) |of| of.base else sym;
        const req: PlainRequirement = .{ .param = param, .pos = pos, .callable = ty, .in_result = true, .api = true, .method = self.method_pos };
        if (hasRequirement(self, req)) continue;
        try self.plain_reqs.append(self.gpa, req);
    }
}

/// At the end of a body (a function's or a closure's), what its
/// `requireResult` and `heldStore` calls deferred: required if it
/// writes through a write view parameter anywhere.
pub fn requireWritten(self: *Checker) Error!void {
    const start = self.func.written_reqs_start;
    // A closure's are the enclosing body's too, whose write view
    // parameters its captures may view (`|?w, ?f| f(w)`), if it writes
    // none of its own: they wait for that body's end.
    if (!self.func.writes_param and self.func.in_closure) return;
    defer self.written_reqs.shrinkRetainingCapacity(start);
    if (!self.func.writes_param) return;
    for (self.written_reqs.items[start..]) |r| {
        if (r.api) try requireApiNow(self, r.pos, r.callable) else try requireCallable(self, r.pos, r.callable, r.in_result);
    }
}

pub fn hasRequirement(self: *const Checker, req: PlainRequirement) bool {
    for (self.plain_reqs.items) |r| {
        if (r.param == req.param and r.pos == req.pos and r.callable == req.callable and r.in_result == req.in_result and r.api == req.api and r.assoc == req.assoc and r.method == req.method and r.module_id == 0) return true;
    }
    return false;
}

/// Whether an API of `home` declares a method at `pos`: a body there
/// is the API's default.
fn apiMethodAt(home: *const sema.SemContext, pos: u32) bool {
    for (home.symbols.items) |s| {
        if (s.kind != .api) continue;
        for (s.fields orelse &.{}) |f| if (f.is_method and f.decl_pos == pos) return true;
    }
    return false;
}

/// What an API's default body requires of its `Self` (`@make(?t)` with
/// `-> Item from s`, held as an `Item`): the type the program reaches
/// the default on (`sema.BodyReach`) answers it with its own associated
/// types (`Item = ?String` refuses), at the call. One a generic body
/// reaches on its own parameters (`m.dflt()` of an `M: Dm`) is required
/// of that body in turn, at its instances.
pub fn checkDefaults(self: *Checker) Error!void {
    const ctx = self.sema;
    var reported: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer reported.deinit(self.gpa);
    for ([_][]const sema.BodyReach{ ctx.body_reaches.items, ctx.generic_reaches.items }) |reaches| for (reaches) |reach| {
        const home: *const sema.SemContext = if (reach.fun.module == ctx.module_id) ctx else ctx.foreign_semas.get(reach.fun.module) orelse continue;
        const subst: sema.TypeSubst = .{ .params = reach.params, .args = reach.args };
        // The body's own walk adds to `plain_reqs` as it goes.
        const count = if (home == ctx) self.plain_reqs.items.len else home.plainReqs().len;
        var ri: usize = 0;
        while (ri < count) : (ri += 1) {
            var r = if (home == ctx) self.plain_reqs.items[ri] else home.plainReqs()[ri];
            if (!r.api and !r.assoc) continue;
            const m = r.method orelse continue;
            const module = if (r.module_id == 0) home.module_id else r.module_id;
            if (m != reach.fun.pos or module != reach.fun.module) continue;
            // A generic type's own method is `checkReaches`'s.
            if (!apiMethodAt(home, reach.fun.pos)) break;
            if (home != ctx and r.module_id == 0) r.module_id = home.module_id;
            if (subst.lookup(home.ref(r.param)) == null) continue;
            const inst = try sema.substituteType(self.interner, r.callable.?, subst);
            if (sema.containsPoison(ctx, inst)) continue;
            if (ctx.typeInfo(inst).has_type_var) {
                // The reaching body's own parameters: its instances answer.
                const saved = self.method_pos;
                defer self.method_pos = saved;
                self.method_pos = null;
                if (r.api) try requireApiNow(self, reach.site, inst) else try requireCallable(self, reach.site, inst, r.in_result);
                continue;
            }
            if (reported.contains(reach.site)) continue;
            if (!try sema.liveAt(ctx, r.module_id, r.pos, subst.params, subst.args)) continue;
            if (try callableRefuses(self, r, subst)) |at| {
                try reported.put(self.gpa, reach.site, {});
                const a = self.arena();
                const tname = try sema.formatTypeIn(ctx, a, reach.recv);
                try notes.err(self, reach.site, "`{s}.{s}` is an API's default here, which holds what a call gives when passed a view of memory it owns, and tracks no view in it, but at `{s}` that is a `{s}`, which can hold the view; give `{s}` its own `{s}`, or associated types that own what they hold", .{ tname, reach.method, tname, try sema.formatTypeIn(ctx, a, at), tname, reach.method });
                try notes.noteIn(self, r.module_id, r.pos, "the default's call is passed the view here", .{});
            }
        }
    };
}

/// Each method of a generic type the program reaches (`BodyReach`), by
/// a call in any spelling (`x.go(v)`, `G[S].go(v)`, through a handle, an
/// alias, or an API), meets what the method's body requires
/// (`PlainRequirement.method`) at the arguments self's type gives:
/// refused where the program reaches it, or, where those arguments are
/// a generic body's own parameters, required of that body in turn.
/// Typecheck records every reach, so no spelling of a call is told apart
/// here. Repeated until no reach adds a requirement, as one method calls
/// another; a round adds only requirements not yet held, so this
/// settles. The bound is a backstop, as a loop's is: a chain it cannot
/// settle is rejected, never accepted.
pub fn checkReaches(self: *Checker) Error!void {
    const ctx = self.sema;
    var reported: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer reported.deinit(self.gpa);
    var changed = true;
    var changed_at: u32 = 0;
    var rounds: u32 = 0;
    while (changed and rounds < 1000) : (rounds += 1) {
        changed = false;
        for ([_][]const sema.BodyReach{ ctx.generic_reaches.items, ctx.body_reaches.items, ctx.repeat_reaches.items }) |reaches| for (reaches) |reach| {
            // One a generic body's instance reaches is required of that
            // body, which the instance answers; an API's method the body
            // calls is known only there.
            if (reach.via != null and reach.call != null) continue;
            const at = reach.call orelse reach.site;
            const subst: sema.TypeSubst = .{ .params = reach.params, .args = reach.args };
            // Another module's method's requirements are its module's.
            const home: *const sema.SemContext = if (reach.fun.module == ctx.module_id) ctx else ctx.foreign_semas.get(reach.fun.module) orelse continue;
            var ri: usize = 0;
            while (ri < (if (home == ctx) self.plain_reqs.items.len else home.plainReqs().len)) : (ri += 1) {
                var r = if (home == ctx) self.plain_reqs.items[ri] else home.plainReqs()[ri];
                if (home != ctx and r.module_id == 0) r.module_id = home.module_id;
                const m = r.method orelse continue;
                const callable = r.callable orelse continue;
                const module = if (r.module_id == 0) ctx.module_id else r.module_id;
                if (m != reach.fun.pos or module != reach.fun.module) continue;
                // An API's default is `checkDefaults`'s.
                if (apiMethodAt(home, reach.fun.pos)) break;
                const arg = subst.lookup(home.ref(r.param)) orelse {
                    if (sema.alwaysBound(home, r.param)) try unbound(self, home, r.param, r.pos);
                    continue;
                };
                if (!try sema.liveAt(ctx, r.module_id, r.pos, subst.params, subst.args)) continue;
                const inst = try sema.substituteType(self.interner, callable, subst);
                if (sema.containsPoison(ctx, inst)) continue;
                if (ctx.typeInfo(inst).has_type_var) {
                    // The reaching body's own parameters: its instances answer.
                    const saved = self.method_pos;
                    defer self.method_pos = saved;
                    self.method_pos = if (reach.in) |in| in.pos else null;
                    const before = self.plain_reqs.items.len;
                    if (r.api) try requireApiNow(self, at, inst) else try requireCallable(self, at, inst, r.in_result);
                    if (self.plain_reqs.items.len > before) {
                        changed = true;
                        changed_at = at;
                    }
                    continue;
                }
                if (!r.api and !r.assoc and !types.mayCarryLoan(self, arg)) continue;
                if (reported.contains(at)) continue;
                if (try callableRefuses(self, r, subst)) |inst_ty| {
                    try reported.put(self.gpa, at, {});
                    // A method under bounds is refused, never its type.
                    const tname = try sema.formatTypeIn(ctx, self.arena(), reach.recv);
                    const shown = if (home.owner_methods.contains(reach.fun.pos)) try std.fmt.allocPrint(self.arena(), "{s}.{s}", .{ tname, reach.method }) else tname;
                    try self.reach_said.put(self.gpa, .{ .name = reach.method, .params = reach.params, .args = reach.args, .own = 0 }, {});
                    try reportCallable(self, home, at, shown, r, arg, inst_ty);
                }
            }
        };
    }
    if (changed) try notes.tooComplex(self, changed_at, "call");
}

/// An instance whose argument for `param` gives one of its associated
/// types what may view memory the argument owns
/// (`SemContext.item_views`), where a generic body holds a value of
/// that associated type past a change of the `param` it came from
/// (`PlainRequirement.item`). Whether it was reported.
pub fn checkItems(self: *Checker, site: u32, shown: []const u8, param: SymbolRef, arg: TypeId, subst: sema.TypeSubst) Error!bool {
    const ctx = self.sema;
    const on = reqsOf(self, param);
    for (on.list) |r0| {
        const r = on.on(ctx, r0, param) orelse continue;
        if (r.item.len == 0) continue;
        if (!try sema.liveAt(ctx, r.module_id, r.pos, subst.params, subst.args)) continue;
        const assoc = for (on.home.symbols.items[param.sym].assoc) |a| {
            const of = on.home.symbols.items[a].assoc_of orelse continue;
            if (std.mem.eql(u8, of.name, r.item)) break a;
        } else continue;
        const item = ctx.item_views.get(.{ .assoc = on.home.ref(assoc), .base = arg }) orelse continue;
        const aname = on.home.symbols.items[assoc].name;
        const pname = on.home.symbols.items[param.sym].name;
        const iname = try sema.formatTypeIn(ctx, self.arena(), item);
        const bname = try sema.formatTypeIn(ctx, self.arena(), arg);
        try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: a `{s}` may view memory `{s}` owns, and the generic body holds an `{s}` past a change of the `{s}` it came from; use `{s}` itself, or give items that own what they hold", .{ shown, aname, iname, iname, bname, aname, pname, bname });
        try notes.noteIn(self, r.module_id, r.pos, "the `{s}` changes here while an `{s}` it gave is held", .{ pname, aname });
        return true;
    }
    return false;
}

/// The requirements generic bodies make of a parameter, in the module
/// that declares it: this one's as the checker holds them, another's as
/// its check recorded them (`SemContext.plain_reqs`).
pub const Reqs = struct {
    list: []const PlainRequirement,
    home: *const sema.SemContext,

    /// `r` when it is on `param`, with its module named as `ctx` names it.
    pub fn on(self: Reqs, ctx: *const sema.SemContext, r: PlainRequirement, param: SymbolRef) ?PlainRequirement {
        if (self.home.ref(r.param) != param) return null;
        var out = r;
        if (self.home != ctx and out.module_id == 0) out.module_id = self.home.module_id;
        return out;
    }
};

pub fn reqsOf(self: *const Checker, param: SymbolRef) Reqs {
    const ctx = self.sema;
    if (ctx.owns(param)) return .{ .list = self.plain_reqs.items, .home = ctx };
    const home = sema.homeOf(ctx, param);
    return .{ .list = home.plainReqs(), .home = home };
}

/// An instance whose argument for `param` owns a resource, where a
/// generic body copies a `param`.
pub fn checkCopies(self: *Checker, site: u32, shown: []const u8, param: SymbolRef, arg: TypeId, subst: sema.TypeSubst) Error!void {
    const ctx = self.sema;
    if (sema.moves(ctx, arg) != .yes) return;
    const pname = sema.symbolAt(ctx, param).name;
    const on = reqsOf(self, param);
    for (on.list) |r0| {
        const r = on.on(ctx, r0, param) orelse continue;
        if (r.view or r.item.len > 0 or r.callable != null or r.again != null) continue;
        if (!try sema.liveAt(ctx, r.module_id, r.pos, subst.params, subst.args)) continue;
        if (sema.typeHasDropGlue(ctx, arg)) {
            try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body copies a `{s}`, which would duplicate the resource `{s}` owns", .{ shown, pname, try sema.formatTypeIn(ctx, self.arena(), arg), pname, try sema.formatTypeIn(ctx, self.arena(), arg) });
        } else try notes.err(self, site, "`{s}` cannot use `{s} = {s}`: the generic body copies a `{s}`, and `{s}` is unique", .{ shown, pname, try sema.formatTypeIn(ctx, self.arena(), arg), pname, try sema.formatTypeIn(ctx, self.arena(), arg) });
        if (r.element) {
            try notes.noteIn(self, r.module_id, r.pos, "a `{s}` element is taken here while its collection still owns it; take the elements with `for x in <v`", .{pname});
        } else if (r.as_view) {
            try notes.noteIn(self, r.module_id, r.pos, "a `{s}` is taken here from inside an optional that still owns it, where `as` binds it", .{pname});
        } else try notes.noteIn(self, r.module_id, r.pos, "`{s}` copied here; move it with `<` instead", .{pname});
        return;
    }
}

/// What to write for a parameter that only ever gets literal text and
/// is stored where no loan is tracked: the loan `l` is the parameter's
/// own (`ext`), and a `Static` has none.
pub fn staticParamHint(l: Loan) []const u8 {
    return if (l.ext) "; if it is only passed literal text, declare the parameter `Static`, which holds no view" else "";
}

/// Every type parameter `ty` holds must be plain data in each
/// instance, because the value is copied (or taken as an `element`).
pub fn requirePlain(self: *Checker, pos: u32, ty: TypeId, element: bool) Error!void {
    return addRequirement(self, pos, ty, .{ .param = 0, .pos = pos, .element = element });
}

/// Every type parameter `ty` holds must hold no `?String` in each
/// instance, because the value is stored where no loan is tracked:
/// in a Cell, a Signal, a channel, an actor's value, or an owned
/// closure.
pub fn requireNoView(self: *Checker, pos: u32, ty: ?TypeId, home: sema.NoLoanHome) Error!void {
    return addRequirement(self, pos, ty orelse return, .{ .param = 0, .pos = pos, .view = true, .home = home });
}

pub fn addRequirement(self: *Checker, pos: u32, ty: TypeId, req: PlainRequirement) Error!void {
    const ctx = self.sema;
    var held: std.ArrayList(SymbolId) = .empty;
    // A value stored where no loan is tracked carries the loans of
    // every `T` it reaches, however deep; a copy or cleanup
    // requirement is about what it holds by value.
    if (req.view) try sema.reachedTypeVars(ctx, ty, &held, self.arena()) else try sema.heldTypeVars(ctx, ty, &held, self.arena());
    for (held.items) |param| {
        for (self.plain_reqs.items) |r| {
            if (r.param == param and r.pos == pos and r.view == req.view and r.item.len == 0 and r.again == null) break;
        } else {
            var r = req;
            r.param = param;
            try self.plain_reqs.append(self.gpa, r);
        }
    }
}

/// Whether the members being walked are a generic type's.
pub fn genericOwner(self: *const Checker) bool {
    const ctx = self.sema;
    const owner = self.decl_owner orelse return false;
    return ctx.symbols.items[owner].type_params != null;
}

/// Whether dropping a `ty`, var `id`'s value (null for one no var holds),
/// may run a `drop` body that reads what it views (`sema.dropRunsBody`).
/// What only an instance says is false in a body's first walk, but for a
/// value that holds a type parameter's by value where `by_value`; the second
/// asks it (`again.zig`).
pub fn dropReads(self: *const Checker, id: ?VarId, ty: TypeId, by_value: bool) Error!bool {
    const ctx = self.sema;
    switch (sema.dropRunsBody(ctx, ty)) {
        .no => return false,
        .yes => return true,
        .depends => {},
    }
    const info = ctx.typeInfo(ty);
    if (self.asks == null) {
        if (!info.poison or !by_value) again.differs(self);
        return by_value and (info.holds_type_var or info.poison);
    }
    if (info.poison) return true;
    // It reads no view the caller gave the body, which ends none.
    if (id) |v| for (self.flows.items[v].loans) |l| {
        if (!l.ext) break;
    } else return false;
    var held: std.ArrayList(SymbolId) = .empty;
    defer held.deinit(self.gpa);
    try sema.droppedTypeVars(ctx, ty, &held, self.gpa);
    for (held.items) |sym| if (try again.yes(self, .{ .reads = sym })) return true;
    return false;
}

/// Whether dropping a `ty` frees what a view of it sees, where only an
/// instance says so (`sema.maybeDropGlue`): as `dropReads`.
pub fn dropFrees(self: *const Checker, ty: TypeId) Error!bool {
    const ctx = self.sema;
    if (!sema.maybeDropGlue(ctx, ty)) return false;
    if (self.asks == null) {
        again.differs(self);
        return false;
    }
    var held: std.ArrayList(SymbolId) = .empty;
    defer held.deinit(self.gpa);
    try sema.heldTypeVars(ctx, ty, &held, self.gpa);
    for (held.items) |sym| if (try again.yes(self, .{ .frees = sym })) return true;
    return false;
}

/// What a call whose self is the place `path` of var `root` may store in it, of
/// `stored`: all but the views of that place that no argument carries (`given`
/// is what they do), so that only self gives. A method stores no view of its
/// self in it: a body that does is refused (`origins.selfViewIn`). Where the
/// var is a write view, self is the place it views, which its write loans say,
/// since no value holds a write view (CORE §5).
pub fn notItself(self: *Checker, stored: Value, given: Value, root: VarId, path: state.PathId) Error!Value {
    const Spot = struct { root: VarId, path: state.PathId };
    var spots: std.ArrayList(Spot) = .empty;
    try spots.append(self.arena(), .{ .root = root, .path = path });
    var i: usize = 0;
    while (i < spots.items.len) : (i += 1) {
        const at = spots.items[i];
        if (self.vars.items[at.root].ref != .write) continue;
        for (self.flows.items[at.root].loans) |l| {
            if (l.ext or l.kind != .write) continue;
            for (spots.items) |x| {
                if (x.root == l.root and x.path == l.path) break;
            } else try spots.append(self.arena(), .{ .root = l.root, .path = l.path });
        }
    }
    var out: std.ArrayList(Loan) = .empty;
    for (stored.loans) |l| {
        const by_self = for (spots.items) |x| {
            if (l.root == x.root and self.paths.within(l.path, x.path)) break true;
        } else false;
        const by_arg = for (given.loans) |g| {
            if (g.root == l.root and g.path == l.path and g.kind == l.kind and g.ext == l.ext) break true;
        } else false;
        if (!by_self or by_arg) try out.append(self.arena(), l);
    }
    return .{ .loans = out.items };
}

// -----------------------------------------------------------------------------
// Generic types: what a type parameter may hold
// -----------------------------------------------------------------------------

/// Whether a value of `ty` could hold a view only in a type parameter's
/// value.
pub fn genericOnly(self: *const Checker, ty: TypeId) bool {
    return !sema.mayHoldView(self.sema, ty);
}

/// A generic body is checked once, a value of a type parameter's type
/// carrying no loan (SPEC "Generic bodies"). A value of an associated
/// type (`S.Item`) that a call gives is checked again as at an
/// instance whose associated type may view memory its base owns: the
/// body is walked once more with such a value a view that only reads
/// whatever the call was passed (`item`). An error that walk finds and
/// the first did not is a change of the base while such a value lives,
/// recorded as a requirement on the base (`PlainRequirement.item`):
/// each instance meets it unless its associated type may view memory
/// its base owns (`checkItems`). The walk reports nothing itself.
pub fn walkItemInstances(self: *Checker, root: Sexp, name: Sexp, tparams: Sexp, params: Sexp, returns: Sexp, body: Sexp) Error!void {
    const ctx = self.sema;
    const seen = try self.gpa.dupe(SymbolId, self.items_seen.items);
    defer self.gpa.free(seen);
    for (seen) |assoc| {
        const of = ctx.symbols.items[assoc].assoc_of orelse continue;
        const reqs = self.plain_reqs.items.len;
        const diags = self.diagnostics.items.len;
        const found = self.errors_found;
        self.item = assoc;
        const walked = transfer.walkFunOnce(self, root, name, tparams, params, returns, body);
        self.item = null;
        try walked;
        const at: ?u32 = for (self.diagnostics.items[diags..]) |d| {
            if (d.severity == .@"error") break d.pos;
        } else null;
        for (self.diagnostics.items[diags..]) |d| self.gpa.free(d.message);
        self.diagnostics.shrinkRetainingCapacity(diags);
        self.plain_reqs.shrinkRetainingCapacity(reqs);
        self.errors_found = found;
        if (at) |pos| try self.plain_reqs.append(self.gpa, .{ .param = of.base, .pos = pos, .item = of.name });
    }
}

/// Whether a value of `ty` is judged as a read view of anything
/// (`types.mayCarryLoan`, `origins.viewsOnlyRead`, `origins.mayOwnView`):
/// in a second walk, one that reaches a type parameter's or an associated
/// type's value that may hold a view (`again.holder`); in a walk as an
/// instance (`item`, `walkItemInstances`), one that reaches the associated
/// type it judges; or, in a closure
/// body, a value of a type parameter's type that may hold a view in an
/// instance (`sema.holdsUnownedParam`). A closure body is checked as the
/// instance whose type parameters are read views, as a `?String` is:
/// what reaches such a value is tracked in it as any view's loans are,
/// through locals, containers, loops, and calls, so a closure keeps no
/// view of an enclosing value where its caller cannot see it
/// (`origins.enclosingLoan`).
pub inline fn holdsItem(self: *const Checker, ty: ?TypeId) bool {
    const t = ty orelse return false;
    return self.sema.typeInfo(t).has_type_var and holdsParam(self, t);
}

/// `holdsItem` of a type that names a type parameter.
fn holdsParam(self: *const Checker, t: TypeId) bool {
    if (self.func.in_closure and sema.holdsUnownedParam(self.sema, t)) return true;
    if (self.item) |it| return sema.reachesTypeVar(self.sema, t, it);
    return (again.holder(self, t) catch return true) != null;
}

/// Note the associated types a value of `ty`, a call's result,
/// reaches (`items_seen`).
pub fn noteItems(self: *Checker, ty: ?TypeId) Error!void {
    if (self.item != null or self.asks != null) return;
    const ctx = self.sema;
    const t = ty orelse return;
    if (!ctx.typeInfo(t).has_type_var) return;
    var held: std.ArrayList(SymbolId) = .empty;
    try sema.reachedTypeVars(ctx, t, &held, self.arena());
    for (held.items) |sym| {
        if (ctx.symbols.items[sym].assoc_of == null) continue;
        if (std.mem.findScalar(SymbolId, self.items_seen.items, sym) == null) try self.items_seen.append(self.gpa, sym);
    }
}

/// A store of `stored` in what var `id` leads to, a type that holds a
/// type parameter (`genericType`), whose loans a generic body does not
/// track: a parameter the caller viewed is noted as holding them
/// (`noteGenericStore`, `recordStore`), through the write views a
/// local holds.
pub fn genericStoreIn(self: *Checker, id: VarId, stored: Value, pos: u32, depth: u32) Error!void {
    if (!holdsGeneric(self, types.pointee(self, self.vars.items[id].ty))) return;
    if (depth > 16) return notes.tooComplex(self, pos, "store");
    const c = self.vars.items[id];
    if (c.kind == .param and c.ref != .none) {
        // The caller's value outlives this function's own values, as
        // for any type (`absorbLoans`): a call through a bound that
        // keeps what it is passed stores it there. (A function value
        // keeps nothing; its default origins only say it may.)
        if (self.api_call) for (stored.loans) |l| if (l.root != id and origins.isLocalLoan(self, l)) {
            try notes.err(self, pos, "cannot let this call store a view of `{s}` in `{s}`: `{s}` outlives it", .{ self.vars.items[l.root].name, c.name, c.name });
            return;
        };
        try heldStore(self, id, stored, true);
        var out: std.ArrayList(Loan) = .empty;
        var locals: std.ArrayList(VarId) = .empty;
        for (stored.loans) |l| if (l.root != id) {
            if (!origins.isLocalLoan(self, l)) try out.append(self.arena(), l) else try locals.append(self.arena(), l.root);
        };
        origins.recordStore(self, id, out.items, pos);
        // A local stored here may hold a view of a parameter, through any
        // number of locals (`h = R(r: mk)`): a `T` read out of it is
        // read out of that parameter (`taintHeld`), so the parameter is
        // stored here too. A closure made with a write capture of `id`
        // stores each other capture's value here (`walkLambda`), so
        // `|!dst, ?h| !dst.push(h.r.v)` stores `mk` in `dst`.
        if (locals.items.len > 0) {
            const held = heldParams(self, locals.items);
            for (self.vars.items, 0..) |v, p| if (v.kind == .param and p != id and !(self.func.in_closure and p < self.func.closure_base)) if (v.param_index) |i| {
                if (held & sema.paramBit(i) != 0) origins.recordParamStore(self, id, i, pos);
            };
        }
        return;
    }
    // A value of a type parameter's type this body owns: it tracks no
    // view in one (SPEC "Generic bodies"), so a call that keeps what
    // it is passed may not store a view there.
    if (self.api_call and c.ref == .none and depth == 0) for (stored.loans) |l| if (l.root != id) {
        const shown = try sema.formatTypeIn(self.sema, self.arena(), (types.pointee(self, c.ty) orelse c.ty) orelse sema.type_invalid);
        try notes.err(self, pos, "cannot let this call store a view of `{s}` in `{s}`, a `{s}`: a generic body tracks no view a value of a type parameter holds", .{ self.vars.items[l.root].name, c.name, shown });
        return;
    };
    if (c.ref == .none) {
        try heldStore(self, id, stored, false);
        // A declared callee that keeps a view of memory the body owns in
        // it (`rn.go(prep, !ks, ?g)` with `keeps g`, `g = |?t| t`): the
        // body tracks no view there, so each instance's must hold none,
        // as for a function value's store (`heldStore`).
        if (self.held_store == null and !self.capturing) for (stored.loans) |l| if (l.root != id and types.ownsLoan(self, l, 0)) {
            try requireNoView(self, pos, types.pointee(self, c.ty) orelse c.ty, .kept);
            break;
        };
        // What a value of the body's takes reaches a value of the type
        // parameter's type in it, as a value of that type does
        // (`taintGeneric`): a closure's capture stored in a captured
        // local, or a call's argument.
        taintLoans(self, stored.loans, id);
    }
    for (self.flows.items[id].loans) |l| {
        if (l.kind == .write and l.root != id) try genericStoreIn(self, l.root, stored, pos, depth + 1);
    }
}

/// A call of a function value (`held_store`) may store the loans in
/// `stored` in what var `id` leads to, a value of a type parameter's
/// type whose loans the body does not track. Where one is not the
/// write argument's own and is on memory the body owns (for a view
/// parameter `id`, the parameter itself or a value of the body's),
/// each instance's type of the function value must keep none there
/// (`requireCallable`), as for any other loan not on a parameter. One
/// on what a write view parameter sees is required so if the body
/// writes through one (`requireWritten`), as for a result. A
/// loan on another view parameter stays tracked, as any view is: a
/// view parameter `id` records it
/// (`recordStore`), and a value of the body's carries it as a value
/// of a type parameter's type does (`taintGeneric`), returned or
/// stored wherever the body returns or stores one.
pub fn heldStore(self: *Checker, id: VarId, stored: Value, viewed: bool) Error!void {
    const hs = self.held_store orelse return;
    var required = false;
    var deferred = false;
    for (stored.loans) |l| {
        if (containsLoan(hs.own, l)) continue;
        // A view of what a write view parameter sees (`prep(!ks,
        // ?w.name)`), which the body may change while the value it is
        // put in lives (`w.name = …`): required at the body's end if it
        // writes through one (`requireWritten`), as for a result.
        if (l.root != id and !types.ownsLoan(self, l, 0) and types.viewsOwnedOrWritten(self, .{ .loans = &.{l} })) {
            if (!deferred) try self.written_reqs.append(self.gpa, .{ .pos = hs.pos, .callable = hs.callable, .in_result = false });
            deferred = true;
            if (origins.paramOf(self, l)) |i| self.func.generic |= sema.paramBit(i);
            continue;
        }
        if (viewed) {
            if (l.root != id and !origins.isLocalLoan(self, l)) continue;
        } else if (!types.ownsLoan(self, l, 0)) if (origins.paramOf(self, l)) |i| {
            self.func.generic |= sema.paramBit(i);
            continue;
        };
        if (!required) try requireCallable(self, hs.pos, hs.callable, false);
        required = true;
    }
}

/// Whether `ty` holds a type parameter by value and so may hold a view
/// in an instance, though a generic body tracks no loan in a value of
/// it (SPEC "Generic bodies"): what reaches one is recorded for the
/// body check instead (`taintGeneric`, `noteGenericStore`). A type
/// parameter whose bounds give `Owned` holds none in any instance
/// (`sema.holdsUnownedParam`).
pub fn genericType(self: *const Checker, ty: ?TypeId) bool {
    const ctx = self.sema;
    const t = ty orelse return false;
    return !types.mayCarryLoan(self, t) and sema.holdsUnownedParam(ctx, t);
}

/// Whether a value of `ty` may hold a value of a type parameter's
/// type that may hold a view in an instance
/// (`sema.holdsUnownedParam`), which a generic body tracks no loan
/// in.
pub fn holdsGeneric(self: *const Checker, ty: ?TypeId) bool {
    const ctx = self.sema;
    return sema.holdsUnownedParam(ctx, ty orelse return false);
}

/// `v`'s loans reach a value of type `ty`, which a generic body keeps
/// no loan in (`genericType`): the parameters they are on may be
/// returned or stored wherever such a value is (`checkOrigins`).
pub fn taintGeneric(self: *Checker, ty: ?TypeId, v: Value) void {
    if (v.loans.len == 0 or !genericType(self, ty)) return;
    taintLoans(self, v.loans, null);
}

/// The parameters `loans` are on, but for var `into`'s own, may be
/// returned or stored wherever a value of a type parameter's type is
/// (`taintGeneric`); so may a parameter a local a loan is on views,
/// through any chain of locals (`taintHeld`).
fn taintLoans(self: *Checker, loans: []const Loan, into: ?VarId) void {
    for (loans) |l| if (l.root != into) {
        if (origins.paramOf(self, l)) |i| taintParam(self, l, i) else taintHeld(self, l.root);
    };
}

/// Parameter `i`, which loan `l` is on, may be returned or stored
/// wherever a value of a type parameter's type is; for self, where the
/// loan is past the paths a method's `from @a.b` names, it is noted,
/// unless the loan is what a by-value parameter holds (`heldByValue`),
/// which stands for its whole value.
fn taintParam(self: *Checker, l: Loan, i: u8) void {
    self.func.generic |= sema.paramBit(i);
    if (heldByValue(self, l)) return;
    if (self.func.generic_self_path == null and origins.isSelfVar(self, l.root) and !origins.withinSelfPaths(self, l.path)) self.func.generic_self_path = .{ .path = l.path, .at = l.pos };
}

/// A value of a type parameter's type read through a view of local
/// `root` is read out of what `root` holds: each parameter that `root`
/// views, itself or through the locals its loans are on, any number of
/// them (`o = R(r: ?mk)`, then `deep(?o)`), may be returned or stored
/// wherever such a value is (Core sentence 7). Where the walk cannot be
/// made, every parameter is.
fn taintHeld(self: *Checker, root: VarId) void {
    const Taint = struct {
        c: *Checker,
        fn param(t: @This(), h: Loan, i: u8) void {
            taintParam(t.c, h, i);
        }
    };
    if (!walkHeld(self, &.{root}, Taint{ .c = self })) taintEveryParam(self);
}

/// The one walk of what locals hold (`taintHeld`, `heldParams`): from
/// `roots`, each local once, through the loans each one's flow holds,
/// calling `visit.param` for each loan on a parameter. False where the
/// walk could not be made (out of memory), which each caller answers
/// by taking every parameter.
fn walkHeld(self: *Checker, roots: []const VarId, visit: anytype) bool {
    const n = self.vars.items.len;
    const a = self.arena();
    var seen = std.DynamicBitSetUnmanaged.initEmpty(a, n) catch return false;
    var work: std.ArrayList(VarId) = .empty;
    for (roots) |r| if (r < n and !seen.isSet(r)) {
        seen.set(r);
        work.append(a, r) catch return false;
    };
    while (work.pop()) |id| {
        if (id >= self.flows.items.len) continue;
        for (self.flows.items[id].loans) |h| {
            if (h.root >= n or seen.isSet(h.root)) continue;
            if (origins.paramOf(self, h)) |i| {
                visit.param(h, i);
                continue;
            }
            seen.set(h.root);
            work.append(a, h.root) catch return false;
        }
    }
    return true;
}

/// The parameters the locals `roots` view, through any number of locals
/// (`walkHeld`); all of them where the walk cannot be made.
fn heldParams(self: *Checker, roots: []const VarId) sema.ParamMask {
    var mask: sema.ParamMask = 0;
    const Collect = struct {
        m: *sema.ParamMask,
        fn param(c: @This(), _: Loan, i: u8) void {
            c.m.* |= sema.paramBit(i);
        }
    };
    if (!walkHeld(self, roots, Collect{ .m = &mask })) return ~@as(sema.ParamMask, 0);
    return mask;
}

/// The second fix for a clause that leaves out parameter `param`,
/// whose views reach a returned or stored value of type `dest` only
/// through a type parameter: bounding that parameter `Owned`, which
/// holds only where no instance is a view, so the hint says so (SPEC
/// "Generic bodies": with `T: Owned` neither counts). Null unless
/// exactly one such parameter is reached by both `param`'s type and
/// `dest` (`p: ?Pair[A, B]` returned as `p.second: B` names `B`, never
/// `A`), so that following the hint compiles.
pub fn ownedAlternative(self: *Checker, param: Sexp, dest: ?TypeId) Error!?[]const u8 {
    const ctx = self.sema;
    const pn = sema.paramNameNode(param) orelse return null;
    const from_ty = types.symType(self, pn) orelse return null;
    const to_ty = dest orelse return null;
    var from: std.ArrayList(sema.SymbolId) = .empty;
    var to: std.ArrayList(sema.SymbolId) = .empty;
    try sema.reachedTypeVars(ctx, from_ty, &from, self.arena());
    try sema.reachedTypeVars(ctx, to_ty, &to, self.arena());
    var found: ?sema.Symbol = null;
    for (to.items) |id| {
        if (std.mem.findScalar(sema.SymbolId, from.items, id) == null) continue;
        const sym = sema.symbolAt(ctx, ctx.ref(id)).*;
        if (sym.flags.set_param or sema.boundOwned(ctx, sym)) continue;
        if (found != null) return null;
        found = sym;
    }
    const sym = found orelse return null;
    const bounds = try sema.formatBounds(ctx, self.arena(), sym, .Owned);
    return try std.fmt.allocPrint(self.arena(), "; or, if `{s}` never holds a view, add `Owned` to its bounds: `[{s}: {s}]`", .{ sym.name, sym.name, bounds });
}

/// `taintHeld` with no walk: every parameter.
fn taintEveryParam(self: *Checker) void {
    for (self.vars.items, 0..) |v, id| if (v.kind == .param and !(self.func.in_closure and id < self.func.closure_base)) if (v.param_index) |i| {
        self.func.generic |= sema.paramBit(i);
    };
}

/// The value of var `id`, a parameter taken by value of a type that
/// holds a type parameter, which may hold views in an instance: an
/// external loan on itself (`heldByValue`), as one whose type may carry a
/// loan holds from its binding (`transfer.bindParam`). A parameter is
/// never assigned, so that is all it holds.
pub fn paramHeld(self: *Checker, id: VarId) Value {
    const loans = self.arena().alloc(Loan, 1) catch {
        if (self.vars.items[id].param_index) |i| self.func.generic |= sema.paramBit(i);
        return .{};
    };
    loans[0] = .{ .root = id, .kind = .read, .pos = self.vars.items[id].decl, .ext = true };
    return .{ .loans = loans };
}

/// Whether `l` is what a parameter taken by value, of a type that holds
/// a type parameter, holds from its caller (`paramHeld`): an
/// external loan on the parameter, which goes where the parameter's value
/// goes, and is taken where a value of a type parameter's type is read
/// out of what holds it (`genericValue`, `taintGeneric`), not where the
/// value only moves (`l = <mk`).
pub fn heldByValue(self: *const Checker, l: Loan) bool {
    if (!l.ext or l.root >= self.vars.items.len) return false;
    const v = self.vars.items[l.root];
    return v.kind == .param and v.ref == .none and genericType(self, v.ty);
}

/// The value of a var of a type that holds a type parameter
/// (`genericType`), whose `loans` are its flow's: what its binding views
/// (a match payload's view of the matched value) is taken here
/// (`taintGeneric`), and what a parameter taken by value holds
/// (`heldByValue`) goes on with the value.
pub fn genericValue(self: *Checker, loans: []const Loan) Value {
    var held: usize = 0;
    for (loans) |l| {
        if (heldByValue(self, l)) held += 1 else taintLoans(self, &.{l}, null);
    }
    if (held == 0) return .{};
    if (held == loans.len) return .{ .loans = loans };
    const out = self.arena().alloc(Loan, held) catch {
        taintLoans(self, loans, null);
        return .{};
    };
    var i: usize = 0;
    for (loans) |l| if (heldByValue(self, l)) {
        out[i] = l;
        i += 1;
    };
    return .{ .loans = out };
}

/// No loans, for a value of `ty` that carries none, after `v`'s reach
/// it (`taintGeneric`), but for what a parameter taken by value holds
/// (`heldByValue`), which a name the value is bound or assigned to keeps
/// (`l = <mk`): it is taken where something is read out of that name.
pub fn taintedNone(self: *Checker, ty: ?TypeId, v: Value) []const Loan {
    if (v.loans.len == 0 or !genericType(self, ty)) return &.{};
    return genericValue(self, v.loans).loans;
}

/// The body stores, at `pos`, a value whose type mentions a type
/// parameter in what parameter var `into` leads to: whatever reached
/// such a value may be stored there (`checkOrigins`).
pub fn noteGenericStore(self: *Checker, into: VarId, pos: u32) void {
    const i = self.vars.items[into].param_index orelse return;
    for (self.func.generic_stores[0..self.func.generic_store_count]) |s| if (s.param == i) return;
    if (self.func.generic_store_count == self.func.generic_stores.len) return;
    self.func.generic_stores[self.func.generic_store_count] = .{ .param = i, .pos = pos, .name = self.vars.items[into].name };
    self.func.generic_store_count += 1;
}

/// The type of the function call `node` calls, when it names a type
/// parameter of the body: a function value's (a parameter, local,
/// capture, or field holding one, or a closure called where it is
/// written), or a generic function's signature at the call's type
/// arguments; null for a method.
pub fn calledValueType(self: *Checker, node: Sexp, callee: Sexp, field_call: bool) Error!?TypeId {
    const ctx = self.sema;
    if (callee.isKind(.member) and !field_call) return null;
    if (callee == .src) if (ctx.symbolOf(callee)) |id| if (ctx.symbols.items[id].kind == .function) {
        // A named function: generic, at the body's own parameters.
        const gc = ctx.genericCallOf(node) orelse return null;
        const interner = self.interner;
        const ty = try sema.substituteType(interner, ctx.symbols.items[id].ty, .{ .params = gc.params, .args = gc.type_args });
        if (!ctx.typeInfo(ty).has_type_var or sema.calledFn(ctx, ty) == null) return null;
        return ty;
    };
    if (ctx.callTargetOf(node)) |t| if (t == .function) return null;
    const ty = types.exprType(self, callee) orelse return null;
    if (!ctx.typeInfo(ty).has_type_var) return null;
    _ = sema.calledFn(ctx, ty) orelse return null;
    return ty;
}

/// `p.f(...)` where `f` is a data field holding a plain function or
/// an owned closure (not a method): the call has no self
/// (`lower.hasSelf`), and neither can keep a view of an
/// argument in `p`.
pub fn callsFunctionField(self: *const Checker, call: Sexp, callee: Sexp) bool {
    const ctx = self.sema;
    return !lowering.isTypeCallee(ctx, ir.Member.object(callee)) and !lowering.hasSelf(ctx, call);
}

/// Whether `call` reaches the method `callee` of a built-in type through
/// the type, self its first argument: `Cell[T].set(!c, v)` for
/// `!c.set(v)`. A function of the program's own has a declaration
/// (`CallTarget`), whose body its own check judges.
pub fn builtinThroughType(self: *const Checker, call: Sexp, callee: Sexp) bool {
    const ctx = self.sema;
    if (ctx.callTargetOf(call)) |t| if (t == .function) return false;
    return rules.namesType(self, ir.Member.object(callee)) and !lowering.hasSelf(ctx, call);
}

/// The type of what the method call `call` of `callee` runs on, its
/// views and handles kept: what is written before the method, or the
/// method's first parameter where that names the type
/// (`builtinThroughType`).
pub fn selfType(self: *const Checker, call: Sexp, callee: Sexp) ?TypeId {
    if (!builtinThroughType(self, call, callee)) return types.exprType(self, ir.Member.object(callee));
    const f = sema.calledFn(self.sema, types.exprType(self, callee) orelse return null) orelse return null;
    return if (f.params.len > 0) f.params[0] else null;
}

/// Whether the method call `call` of `callee` reaches a built-in table's
/// method that gives views of its entries to a function value
/// (`Field.views_entries`).
pub fn viewsEntries(self: *const Checker, call: Sexp, callee: Sexp) bool {
    const ctx = self.sema;
    const recv = types.pointee(self, selfType(self, call, callee)) orelse return false;
    const pn = switch (ctx.types.get(recv)) {
        .parameterized_nominal => |pn| pn,
        else => return false,
    };
    if (!sema.isHashTable(ctx, pn.sym)) return false;
    const name = types.text(self, ir.Member.name(callee));
    for (sema.symbolAt(ctx, pn.sym).fields orelse &.{}) |f| {
        if (f.is_method and std.mem.eql(u8, f.name, name)) return f.views_entries;
    }
    return false;
}
