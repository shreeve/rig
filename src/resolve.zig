//! Declarations: the built-in generic types, symbol resolution, and
//! declared types.
//!
//! `resolveSymbols` walks the whole IR once, creating a Symbol for every
//! declaration and binding and a Scope for every node that opens one.
//! Each scope is recorded in the facts table under its node, so later
//! walks enter scopes by node identity rather than by visiting order.
//!
//! `resolveDeclarations` then turns every declared type expression into
//! a TypeId: function signatures, parameter types, object fields, enum
//! variants, methods, `drop` bodies, externs, and type aliases.
//! `TypeResolver.resolveType` is also used by the expression checker for
//! annotations inside bodies.
//!
//! Some rules on declared types depend on what other types hold (an
//! array cannot hold a resource), which is known only once every
//! declaration is resolved (`sema.computeContents`). Types spelled in
//! declarations queue those checks, and `checkDeclarations` runs them.

const std = @import("std");
const parser = @import("parser.zig");
const rig = @import("rig.zig");
const diag = @import("diag.zig");
const fixits = @import("fixits.zig");
const sema = @import("sema.zig");
const typecheck = @import("typecheck.zig");
const CompatCheck = @import("check/compat.zig");
const runtime = @import("runtime.zig");
const Wide = sema.Wide;

const Sexp = parser.Sexp;
const ir = parser.ir;
const Tag = rig.Tag;
const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;
const SymbolRef = sema.SymbolRef;
const ScopeId = sema.ScopeId;
const TypeId = sema.TypeId;
const Type = sema.Type;
const Symbol = sema.Symbol;
const Field = sema.Field;
const SelfMode = sema.SelfMode;
const NominalContext = sema.NominalContext;
const Error = std.mem.Allocator.Error;

const identAt = sema.identAt;
const srcPos = sema.srcPos;

// =============================================================================
// Symbol resolution
// =============================================================================

pub fn resolveSymbols(ctx: *SemContext, tree: Sexp, module_scope: ScopeId) Error!void {
    var r: SymbolResolver = .{ .ctx = ctx, .scope = module_scope, .module_scope = module_scope };
    defer r.pending.deinit(ctx.allocator);
    try r.walk(tree);
    try recordHeaderConformances(ctx);
    // Module-level names are visible throughout the module, so the
    // clash with them, and an `errdefer <u` whose name the walk had not
    // met, are judged once all are declared.
    // Each lands where the walk met it, so diagnostics stay in the
    // order a one-pass check would give.
    var inserted: usize = 0;
    for (r.pending.items) |p| {
        const start = ctx.diagnostics.items.len;
        switch (p.why) {
            .clash => |what| try r.reportShadowsDeclaration(p.node, what),
            .gives_up => |later| try r.reportNothingGivenUp(p.node, later),
        }
        const n = ctx.diagnostics.items.len - start;
        if (n == 0) continue;
        const group = try ctx.allocator.dupe(sema.Diagnostic, ctx.diagnostics.items[start..]);
        defer ctx.allocator.free(group);
        ctx.diagnostics.shrinkRetainingCapacity(start);
        try ctx.diagnostics.insertSlice(ctx.allocator, p.at + inserted, group);
        inserted += n;
    }
}

/// The names and scopes of `w`, the `while` the `for` over an
/// iterator `loop` was rewritten into (`rig.Parser.elaborateIterLoop`),
/// from those the walk gave the `for` (`walkFor`), as the walk of the
/// `while` would give them (`walkConditional`, `walkSet`): the
/// `for`'s scope, which binds the loop variable, is the scope of the
/// `as` that binds it, and a held source's binding `h` is declared in
/// a block of its own around the `while`. The source and the body
/// keep theirs, made where the walk met them in order: walked again
/// now, after the whole module, a name declared later would be seen.
pub fn resolveIterWhile(ctx: *SemContext, loop: Sexp, w: rig.Parser.IterWhile) Error!void {
    const scope = ctx.scopeOf(loop).?;
    try ctx.removeIn(.check, .scopes, loop.list.id);
    const as = ir.While.cond(w.loop);
    try ctx.record(.scopes, as, scope);
    if (ctx.symbolOf(ir.As.name(as))) |x| ctx.symbols.items[x].flags.as_bound = true;
    const view = ir.Member.object(ir.Call.callee(ir.As.value(as)));
    const hold = w.hold orelse {
        // `!it` was marked written by the `for`; it is by the view.
        if (ctx.writeSiteOf(loop)) |site| {
            try ctx.removeIn(.check, .write_sites, loop.list.id);
            try ctx.putIn(.check, .write_sites, view.list.id, site);
        }
        return;
    };
    const block = w.stmt;
    const outer = ctx.scopes.items[scope].parent orelse sema.scope_invalid;
    var r: SymbolResolver = .{ .ctx = ctx, .scope = outer, .module_scope = sema.module_scope };
    _ = try r.enter(block, .block);
    ctx.scopes.items[scope].parent = r.scope;
    const target = ir.Set.target(hold);
    const loop_name = if (ctx.parser) |p| p.marked(.loop_name, hold) else false;
    const h = (try r.declare(target, .local, .{ .pattern_bound = loop_name })).?;
    try ctx.recordWrite(view, h, .write_viewed);
}

/// Function `def`, a method of `nominal_sym` or a function of the
/// module, once its groups `flats` are its parameters
/// (`rig.Parser.flattenGroups`): each field's parameter declared where
/// the function's parameters are (`bindParams`), and its signature
/// resolved again, as the walk of the declaration would resolve it.
pub fn resolveFlattened(ctx: *SemContext, def: Sexp, nominal_sym: SymbolId, flats: []const rig.Parser.Flattened) Error!void {
    const scope = ctx.scopeOf(def) orelse return;
    var r: SymbolResolver = .{ .ctx = ctx, .scope = scope, .module_scope = sema.module_scope };
    defer r.pending.deinit(ctx.allocator);
    for (flats) |f| for (f.params) |leaf| {
        _ = try r.declare(leaf, .param, .{ .group_field = true });
    };
    var tr: TypeResolver = .{ .ctx = ctx, .scope = sema.module_scope };
    if (nominal_sym == sema.symbol_invalid) {
        _ = try tr.resolveFunction(def, sema.symbol_invalid);
        return;
    }
    const mpos = ir.get(def, .name).src.pos;
    tr.nominal = try sema.methodContext(ctx, nominal_sym, mpos);
    const fn_ty = try tr.resolveFunction(def, nominal_sym);
    const params = ir.get(def, .params);
    for (@constCast(ctx.symbols.items[nominal_sym].fields orelse &.{})) |*f| {
        if (!f.is_method or f.decl_pos != mpos) continue;
        f.ty = fn_ty;
        try tr.methodParams(f, params);
    }
}

/// Group `f`, used whole, bound at its function's start
/// (`rig.Parser.elaborateOptions`): its symbol is the binding's, a
/// constant local of the body, declared before the body's others, as the
/// walk of the fixed binding `net = Net(...)` would declare it.
pub fn bindGroup(ctx: *SemContext, f: rig.Parser.Flattened) Error!void {
    const id = ctx.symbolOf(f.name) orelse return;
    const body = ir.get(f.def, .body);
    const into = ctx.scopeOf(body) orelse return;
    const sym = &ctx.symbols.items[id];
    const from = &ctx.scopes.items[sym.scope];
    if (std.mem.indexOfScalar(SymbolId, from.symbols.items, id)) |i| _ = from.symbols.orderedRemove(i);
    if (from.by_name.get(sym.name) == id) {
        if (sym.prev_in_scope == sema.symbol_invalid) _ = from.by_name.remove(sym.name) else try from.by_name.put(ctx.allocator, sym.name, sym.prev_in_scope);
    }
    sym.* = .{ .name = sym.name, .kind = .local, .ty = ctx.types.unknown_id, .decl_pos = sym.decl_pos, .scope = into, .flags = .{ .fixed = true } };
    const to = &ctx.scopes.items[into];
    try to.symbols.insert(ctx.allocator, 0, id);
    if (!to.by_name.contains(sym.name)) try to.by_name.put(ctx.allocator, sym.name, id);
}

/// The names and scopes of the loops chains were rewritten into
/// (`rig.Parser.elaborateChains`), each `loops[i]` standing for
/// `chains[loops[i].chain]`, as the walk of the loop would give them.
/// Only the nodes the rewrite made are walked, those from `fresh` on:
/// what the chain held (its source, its stages' functions, a `for`'s
/// body) keeps the names the module's walk gave it, made where the walk
/// met them in order, and each scope of it that stood in the chain's
/// scope stands in the loop's (`adopt`). The names a `for` over a chain
/// binds stay its own, in the `for`'s scope, which stands around its
/// body's block, as the loop's `new x = item` binds them.
pub fn resolveChains(ctx: *SemContext, chains: []const rig.Chain, loops: []const rig.Parser.ChainLoop, fresh: parser.NodeId) Error!void {
    var r: SymbolResolver = .{ .ctx = ctx, .scope = sema.module_scope, .module_scope = sema.module_scope, .fresh = fresh, .loops = loops, .chains = chains };
    defer r.pending.deinit(ctx.allocator);
    r.walked = try ctx.allocator.alloc(bool, loops.len);
    defer ctx.allocator.free(r.walked);
    @memset(r.walked, false);
    // An outer chain's loop holds the loops of the chains in its source.
    var i = loops.len;
    while (i > 0) {
        i -= 1;
        if (!r.walked[i]) try r.walkLoop(i, chains[loops[i].chain].scope);
    }
}

const SymbolResolver = struct {
    ctx: *SemContext,
    scope: ScopeId,
    module_scope: ScopeId,
    /// Walking a chain's rewrite (`resolveChains`): the first node id it
    /// made, the loops, which of them are walked, and the scope the
    /// chain being walked stood in.
    fresh: parser.NodeId = 0,
    loops: []const rig.Parser.ChainLoop = &.{},
    chains: []const rig.Chain = &.{},
    walked: []bool = &.{},
    outer: ScopeId = sema.scope_invalid,
    /// The generic parameters of the generic type whose members are
    /// being walked.
    type_params: []const SymbolId = &.{},
    /// The parameters `misplacedBounds` reported, by where they are.
    misplaced: sema.FastMap(u32, void) = .empty,
    /// The type whose method is about to be walked (`ownerBounds`).
    owner: Sexp = .nil,
    /// What is judged after the whole module is walked: parameters and
    /// locals whose clash with a module-level declaration is checked, and
    /// each `errdefer <u` whose name none before it declares.
    pending: std.ArrayList(Pending) = .empty,
    /// The declaration about to be walked is `pub` (a function, a type,
    /// or a `pub` method of a `pub` type), as the error that its type
    /// parameters state their bounds names it (`markStated`). The walk
    /// of the declaration takes it.
    pub_decl: bool = false,
    /// The name being bound is a payload field's, in a variant pattern:
    /// the field's name where it is bound by name (`:file`, `file: f`),
    /// and "" where by position (`.not_found(f)`).
    field_binding: ?[]const u8 = null,
    /// The block whose statements are being walked, for `errdefer <u`
    /// (`placeGivesUp`).
    block: Sexp = .nil,
    /// The body last headed by names (a function's or a closure's
    /// parameters, the names of an `if`, a loop, an arm, or a `catch`),
    /// and the first of their scopes: its first lines may give them up.
    headed: Sexp = .nil,
    heads: ScopeId = 0,

    /// `node` is the name that may clash, and what it is called, or the
    /// `errdefer <u`, and the statements after it. `at` is where its
    /// diagnostics go.
    const Pending = struct { node: Sexp, at: usize, why: union(enum) { clash: []const u8, gives_up: []const Sexp } };

    fn walk(self: *SymbolResolver, sexp: Sexp) Error!void {
        if (self.fresh != 0 and sexp == .list) {
            for (self.loops, 0..) |l, i| if (l.node == .list and l.node.list.id == sexp.list.id) {
                return if (self.walked[i]) self.adopt(sexp) else self.walkLoop(i, self.scope);
            };
            if (sexp.list.id < self.fresh) return self.adopt(sexp);
        }
        return self.walkNode(sexp);
    }

    fn walkNode(self: *SymbolResolver, sexp: Sexp) Error!void {
        switch (sexp.kind() orelse return) {
            .module => {
                // A file's `use`s name its modules everywhere in it.
                for (ir.Module.decls(sexp)) |c| if (c.isKind(.use)) try self.walk(c);
                // The module's APIs, before any bound or header names one:
                // each name first, then what each builds on.
                for (ir.Module.decls(sexp)) |c| if (rig.unpub(c).isKind(.api)) try self.declareApi(rig.unpub(c));
                for (ir.Module.decls(sexp)) |c| if (rig.unpub(c).isKind(.api)) try self.walk(c);
                for (ir.Module.decls(sexp)) |c| if (rig.isModuleConst(c)) try self.walk(c);
                for (ir.Module.decls(sexp)) |c| if (!rig.isModuleConst(c) and !c.isKind(.use) and !rig.unpub(c).isKind(.api)) try self.walk(c);
            },
            .@"pub" => {
                const decl = ir.Pub.decl(sexp);
                self.pub_decl = if (decl.kind()) |k| switch (k) {
                    .fun, .sub, .generic_struct, .generic_enum, .@"struct", .@"enum" => true,
                    else => false,
                } else false;
                try self.walk(decl);
                self.pub_decl = false;
                // The symbol the declaration's name leaf names: a module
                // constant's value is walked before its name is declared.
                const kind = decl.kind() orelse return;
                const name = if (kind == .set) ir.Set.target(decl) else if (ir.has(kind, .name)) ir.get(decl, .name) else return;
                if (self.ctx.symbolOf(name)) |id| self.ctx.symbols.items[id].flags.is_public = true;
            },
            .fun, .sub => {
                const marked = rig.markerOf(sexp) == .@"inline";
                const id = try self.declare(ir.get(sexp, .name), .function, .{ .inline_marked = marked });
                if (id) |sym| {
                    try self.checkMarker(sexp, self.ctx.symbols.items[sym]);
                    if (marked and self.scope == sema.module_scope) try self.ctx.inline_decls.put(self.ctx.allocator, self.ctx.symbols.items[sym].decl_pos, sexp);
                }
                try self.walkFun(sexp);
            },
            .lambda => try self.walkLambda(sexp),
            .use => try self.walkUse(sexp),
            .type => try self.walkTypeAlias(sexp),
            .generic_struct, .generic_enum => try self.walkGenericType(sexp),
            .@"struct" => try self.walkNominalType(sexp, .{ .unique = ir.Struct.unique(sexp) != .nil, .exact = ir.Struct.exact(sexp) != .nil }),
            .@"enum" => try self.walkNominalType(sexp, .{}),
            .errors => try self.walkNominalType(sexp, .{ .error_set = true, .open_set = ir.get(sexp, .open) != .nil }),
            .api => try self.walkApi(sexp),
            .api_add => try self.walkAdd(sexp),
            // A union of error sets: a set of its own, with no members.
            .error_join => _ = try self.declare(ir.get(sexp, .name), .nominal_type, .{ .error_set = true }),
            .@"extern", .extern_fun, .extern_sub => {
                const name_node = ir.get(sexp, .name);
                _ = try self.declare(name_node, .@"extern", .{});
                try self.checkExternName(name_node);
            },
            // A Zig-backed constant: known at compile time, to Zig alone.
            .zig_const => _ = try self.declare(ir.ZigConst.name(sexp), .local, .{ .fixed = true, .comptime_known = true, .per_target = true }),
            .zig_extern => {
                if (!self.ctx.is_std) try self.ctx.errAt(sexp, "only the standard library binds declarations to Zig code with `extern zig`; write the function in Rig, or declare a C function with `extern fun` and call it in a `raw` block", .{});
                for (ir.ZigExtern.decls(sexp)) |d| {
                    const f = if (d.isKind(.@"pub")) ir.Pub.decl(d) else d;
                    // A Zig-backed constant takes no marker, and has no role for one.
                    const m: rig.Marker = if (f.isKind(.fun) or f.isKind(.sub)) rig.markerOf(f) else .none;
                    if (m != .none) try self.ctx.errAt(rig.markNode(f), "`{s}` is an `extern zig` function, whose body is Zig code: it takes no `{s}`", .{ identAt(self.ctx.source, ir.get(f, .name)) orelse "", @tagName(m) });
                    try self.walk(d);
                    // A function of `std.target`, `target.has_feature(f)`: its value
                    // is a fact of the target, as `target.arch` is, and a
                    // call on constants is a constant.
                    if (f.isKind(.fun) and std.mem.eql(u8, self.ctx.name, "std.target")) {
                        if (self.ctx.symbolOf(ir.get(f, .name))) |id| self.ctx.symbols.items[id].flags.per_target = true;
                    }
                }
            },
            .@"test" => try self.walkTest(sexp),
            .set => try self.walkSet(sexp),
            // `q, r = f()`: the value first, then each target's binding,
            // left to right (`(set op q _ (result_part))`).
            .destructure => {
                try self.walk(ir.Destructure.value(sexp));
                for (ir.Destructure.targets(sexp).items()) |t| try self.walk(t);
            },
            .block => {
                // The body of a `for` over a chain is its body block's
                // scope, inside the `for`'s, which binds its names.
                if (self.chainFor(sexp)) |loop| {
                    const names = self.ctx.scopeOf(loop).?;
                    const body = self.ctx.scopeOf(ir.For.body(loop)).?;
                    self.ctx.scopes.items[names].parent = self.scope;
                    try self.ctx.record(.scopes, sexp, body);
                    const saved_scope = self.scope;
                    const saved_outer = self.outer;
                    defer {
                        self.scope = saved_scope;
                        self.outer = saved_outer;
                    }
                    self.scope = body;
                    self.outer = body;
                    for (ir.Block.stmts(sexp)) |c| try self.walk(c);
                    return;
                }
                const prev = try self.enter(sexp, .block);
                defer self.scope = prev;
                const within = self.block;
                defer self.block = within;
                self.block = sexp;
                for (ir.Block.stmts(sexp)) |c| try self.walk(c);
            },
            .gives_up => try self.placeGivesUp(sexp),
            .@"for" => try self.walkFor(sexp),
            .@"if" => try self.walkConditional(ir.If.cond(sexp), &.{ir.If.then(sexp)}, ir.If.@"else"(sexp)),
            .write => {
                try self.markWritten(sexp, ir.Write.operand(sexp), .write_viewed);
                try self.walk(ir.Write.operand(sexp));
            },
            .@"while" => try self.walkConditional(ir.While.cond(sexp), &.{ ir.While.step(sexp), ir.While.body(sexp) }, .nil),
            .match => {
                // A `matches`: a name in its pattern matches every value
                // and is rejected (`typecheck.testCatchAll`), binding none.
                const tests = rig.isMatchesTest(sexp);
                try self.walk(ir.Match.subject(sexp));
                for (ir.Match.arms(sexp), 0..) |arm, i| try self.walkArm(arm, tests and i == 0);
            },
            .arm => try self.walkArm(sexp, false),
            .@"catch" => try self.walkCatch(sexp),
            else => for (rig.children(sexp)) |c| try self.walk(c),
        }
    }

    /// Walk `body`, whose names from scope `heads` on head it.
    fn walkHeaded(self: *SymbolResolver, body: Sexp, heads: ScopeId) Error!void {
        self.headed = body;
        self.heads = heads;
        try self.walk(body);
    }

    /// `errdefer <u` (`node`), a statement of a block, names `u`: it stands
    /// straight after the statement that declares `u`, or, where `u` heads the
    /// block, first in it. Only others of its form stand between. It is a rule
    /// of the text alone (CORE, "Defer").
    fn placeGivesUp(self: *SymbolResolver, node: Sexp) Error!void {
        const ctx = self.ctx;
        const leaf = ir.GivesUp.name(node);
        const name = identAt(ctx.source, leaf) orelse return;
        const stmts: []const Sexp = if (self.block == .nil) &.{} else ir.Block.stmts(self.block);
        const i = for (stmts, 0..) |s, i| {
            if (s == .list and s.list.id == node.list.id) break i;
        } else {
            // Alone where a block could stand: nothing declares a name before it.
            return ctx.errAt(node, "`errdefer <{s}` stands on a line of its own, straight after `{s}` is declared: there is no room for it here, so write what this is part of as a block", .{ name, name });
        };
        var first = i;
        while (first > 0 and stmts[first - 1].isKind(.gives_up)) first -= 1;
        for (stmts[first..i]) |e| if (std.mem.eql(u8, identAt(ctx.source, ir.GivesUp.name(e)) orelse "", name)) {
            return ctx.errAt(node, "`errdefer <{s}` is written twice: one line covers every error that leaves the function", .{name});
        };
        // A name not met yet may be the module's, declared further down.
        const id = ctx.lookupBefore(self.scope, name, leaf.src.pos) orelse
            return self.pending.append(ctx.allocator, .{ .node = node, .at = ctx.diagnostics.items.len, .why = .{ .gives_up = stmts[i + 1 ..] } });
        const sym = ctx.symbols.items[id];
        if (try self.notTheFunctions(node, name, sym)) return;
        try ctx.record(.given_up, node, id);
        const placed = if (first == 0 or (first == 1 and stmts[0].isKind(.rarely)))
            self.headed == .list and self.headed.list.id == self.block.list.id and sym.scope >= self.heads and sym.scope != self.scope
        else if (declaredIn(ctx, stmts[first - 1], name)) |at|
            at == sym.decl_pos
        else
            false;
        if (placed) return;
        const line = ctx.lineOf(sym.decl_pos);
        if (sym.kind == .local and !sym.flags.pattern_bound and !sym.flags.as_bound) {
            try ctx.errAt(node, "`errdefer <{s}` stands straight after `{s}` is declared, and from there covers every error that leaves the function: write it on the line after that, line {d}", .{ name, name, line });
        } else try ctx.errAt(node, "`errdefer <{s}` stands first where `{s}` is known, and from there covers every error that leaves the function: write it as the first line of the block that `{s}`, on line {d}, heads", .{ name, name, name, line });
    }

    /// Whether `sym`, which `errdefer <{name}` (`node`) names, is no value
    /// of the function's, after saying so.
    fn notTheFunctions(self: *SymbolResolver, node: Sexp, name: []const u8, sym: Symbol) Error!bool {
        switch (sym.kind) {
            .local, .param, .capture => if (sym.scope != self.module_scope) return false else try self.ctx.errAt(node, "`errdefer <{s}` gives up nothing: `{s}` is the module's, not the function's", .{ name, name }),
            else => try self.ctx.errAt(node, "`{s}` names no value, so there is nothing to give up", .{name}),
        }
        return true;
    }

    /// `errdefer <u` (`node`), written before `later`, names nothing the
    /// walk had met there: now that the module is walked, `u` is the
    /// module's, or declared by a statement of `later`, or nothing. A local
    /// `u` whose own value holds `node` is none of these.
    fn reportNothingGivenUp(self: *SymbolResolver, node: Sexp, later: []const Sexp) Error!void {
        const ctx = self.ctx;
        const leaf = ir.GivesUp.name(node);
        const name = identAt(ctx.source, leaf).?;
        if (ctx.lookupBefore(self.module_scope, name, leaf.src.pos)) |id| if (try self.notTheFunctions(node, name, ctx.symbols.items[id])) return;
        for (later) |s| if (declaredIn(ctx, s, name)) |at| {
            return ctx.errAt(node, "`errdefer <{s}` is written before `{s}` is declared, on line {d}, so there is no `{s}` to give up here: move it to the line after that", .{ name, name, ctx.lineOf(at), name });
        };
        try ctx.errAt(node, "use of unbound name `{s}`", .{name});
    }

    /// Where `stmt` binds `name`, by the name's own leaf, if it does.
    fn declaredIn(ctx: *const SemContext, stmt: Sexp, name: []const u8) ?u32 {
        const sets: []const Sexp = if (stmt.isKind(.destructure)) ir.Destructure.targets(stmt).items() else &.{stmt};
        for (sets) |s| if (s.isKind(.set)) {
            const target = ir.Set.target(s);
            if (target == .src and std.mem.eql(u8, identAt(ctx.source, target) orelse "", name)) return target.src.pos;
        };
        return null;
    }

    /// Walk `loops[i]`, a chain's loop, in `scope`: the scope the chain
    /// stood in, or, inside an outer chain's loop, where that loop holds
    /// it.
    fn walkLoop(self: *SymbolResolver, i: usize, scope: ScopeId) Error!void {
        self.walked[i] = true;
        const saved_scope = self.scope;
        const saved_outer = self.outer;
        defer {
            self.scope = saved_scope;
            self.outer = saved_outer;
        }
        self.scope = scope;
        self.outer = self.chains[self.loops[i].chain].scope;
        try self.walkNode(self.loops[i].node);
    }

    /// The `for` over a chain whose body's statements stand in `block`
    /// (`rig.Parser.ChainLoop.body`), if any.
    fn chainFor(self: *const SymbolResolver, block: Sexp) ?Sexp {
        if (self.fresh == 0) return null;
        for (self.loops) |l| if (l.body == .list and l.body.list.id == block.list.id) return l.loop;
        return null;
    }

    /// `node`, which the chain held and the module's walk gave its names
    /// and scopes: each of its outermost scopes that stood in the chain's
    /// scope stands in the current one.
    fn adopt(self: *SymbolResolver, node: Sexp) Error!void {
        if (node != .list) return;
        // A rewrite inside a node the chain held, as an inner chain in an
        // argument of the call an outer chain walks (`two(xs.map(f).sum())
        // .map(g).sum()`), is walked where it stands: its loop's scope,
        // not the outer one, holds the closures of its stages.
        if (node.list.id >= self.fresh) for (self.loops, 0..) |l, i| {
            if (l.node == .list and l.node.list.id == node.list.id and !self.walked[i]) return self.walkLoop(i, self.scope);
        };
        if (self.ctx.scopeOf(node)) |s| {
            if (self.ctx.scopes.items[s].parent == self.outer) self.ctx.scopes.items[s].parent = self.scope;
            // A closure padded to the values its stage passes
            // (`rig.Parser.padLambda`) declares its `_` parameters, as the
            // walk of it would.
            if (node.isKind(.lambda)) {
                const saved = self.scope;
                defer self.scope = saved;
                self.scope = s;
                for (ir.Lambda.params(node).items()) |p| if (sema.paramNameNode(p)) |n| {
                    if (self.ctx.symbolOf(n) == null) _ = try self.declare(n, .param, .{});
                };
            }
            return;
        }
        for (node.items()) |c| try self.adopt(c);
    }

    /// A marker the declaration cannot take: the program's `main`, which
    /// only the program calls, once, takes none.
    fn checkMarker(self: *SymbolResolver, node: Sexp, sym: sema.Symbol) Error!void {
        const m = rig.markerOf(node);
        if (m == .none) return;
        if (self.ctx.is_root and sym.scope == sema.module_scope and std.mem.eql(u8, sym.name, "main")) {
            try self.ctx.errAt(rig.markNode(node), "`main` is the program's entry point, which the program calls once: it takes no `{s}`", .{@tagName(m)});
        }
    }

    /// Open a scope for `node` and make it current; returns the previous scope.
    fn enter(self: *SymbolResolver, node: Sexp, kind: sema.ScopeKind) Error!ScopeId {
        const s = try self.ctx.pushScopeKind(self.scope, kind);
        try self.ctx.record(.scopes, node, s);
        const prev = self.scope;
        self.scope = s;
        return prev;
    }

    /// Declare a named symbol in the current scope and record the name
    /// fact. Module-level declarations must have unique names.
    fn declare(self: *SymbolResolver, name_node: Sexp, kind: sema.SymbolKind, flags: sema.SymbolFlags) Error!?SymbolId {
        const name = identAt(self.ctx.source, name_node) orelse return null;
        const pos = srcPos(name_node, 0);
        if (std.mem.eql(u8, name, "none")) {
            try self.ctx.err(pos, "`none` is the absent optional and cannot be used as a name", .{});
            return null;
        }
        // A parameter named `@` is checked as self once its
        // function is known to be a method (`resolveParamType`).
        if (std.mem.eql(u8, name, "@") and kind != .param and kind != .capture) {
            try self.ctx.err(pos, "`@` is a method's self and names nothing else", .{});
            return null;
        }
        // The lexer lets a keyword through only where it may name a
        // member, which includes a parameter list's `name:`.
        if (rig.keyword(name)) |kw| if (kw != .new) {
            try self.ctx.err(pos, "`{s}` is a keyword and cannot name a {s}", .{ name, if (kind == .param) "parameter" else "binding" });
            return null;
        };
        const sym: Symbol = .{
            .name = name,
            .kind = kind,
            .ty = self.ctx.types.unknown_id,
            .decl_pos = pos,
            .scope = self.scope,
            .flags = flags,
        };
        var dup = if (self.scope == self.module_scope) self.ctx.lookupInScopeOnly(self.scope, name) else null;
        // A module's own `Order`, `Printer`, or `Hasher` hides the
        // built-in one, which a type's own `order`, `print`, and
        // `hash_into` take (docs/design/apis.md).
        // So do its own `Table` and `Slot`.
        if (dup) |prev| if (self.ctx.ref(prev) == self.ctx.builtins.order or self.ctx.ref(prev) == self.ctx.builtins.printer or self.ctx.ref(prev) == self.ctx.builtins.hasher or self.ctx.ref(prev) == self.ctx.builtins.table or self.ctx.ref(prev) == self.ctx.builtins.slot) {
            dup = null;
        };
        // `String`, `Static`, and `Symbol` are built-in types, like `List`,
        // though no symbol holds them.
        // So are `Int`, `Float`, `Bool`, and the sized numbers, which no
        // type or API a module declares may take.
        const names_type = switch (kind) {
            .nominal_type, .generic_type, .type_alias, .api => true,
            else => false,
        };
        const reserved = self.scope == self.module_scope and (isNominalBuiltinName(name) or (names_type and isBuiltinTypeName(self.ctx, name)));
        if (reserved) try self.ctx.err(pos, "`{s}` is a reserved built-in nominal name and cannot be redefined", .{name});
        if (dup) |prev| {
            const p = self.ctx.symbols.items[prev];
            if (p.decl_pos == sema.builtin_decl_pos) {
                try self.ctx.err(pos, "`{s}` is a reserved built-in nominal name and cannot be redefined", .{name});
            } else if (kind == .module and p.kind == .module) {
                try self.ctx.err(pos, "two imports bind the name `{s}`; name one of them with `as`: `use ... as other`", .{name});
                try self.ctx.note(p.decl_pos, "`{s}` first imported here", .{name});
            } else {
                try self.ctx.err(pos, "duplicate declaration of `{s}`", .{name});
                try self.ctx.note(p.decl_pos, "`{s}` first declared here", .{name});
            }
        }
        const id = try self.ctx.addSymbol(sym);
        // A duplicate is still resolved and checked, under a symbol no
        // name reaches, so errors inside it are reported too.
        if (dup == null and !reserved) try self.ctx.addToScope(self.scope, id);
        try self.ctx.recordName(name_node, id);
        return id;
    }

    /// Bind a new local that must not shadow a visible local (SPEC:
    /// implicit shadowing is illegal; `new x = ...` is the explicit form).
    fn bindFresh(self: *SymbolResolver, name_node: Sexp, what: []const u8) Error!?SymbolId {
        const name = identAt(self.ctx.source, name_node) orelse return null;
        if (std.mem.eql(u8, name, "_")) return null;
        try self.checkShadowing(name_node, what);
        return self.declare(name_node, .local, .{ .pattern_bound = true });
    }

    /// Bind the name a pattern gives a variant's field, `binding`.
    fn bindField(self: *SymbolResolver, binding: Sexp) Error!void {
        if (try self.bindFieldFresh(binding)) |id| self.ctx.symbols.items[id].flags.payload_field = true;
    }

    fn bindFieldFresh(self: *SymbolResolver, binding: Sexp) Error!?SymbolId {
        self.field_binding = if (binding.isKind(.kwarg)) identAt(self.ctx.source, ir.Kwarg.name(binding)) orelse "" else "";
        defer self.field_binding = null;
        return self.bindFresh(sema.bindingName(binding), "pattern binding");
    }

    fn checkShadowing(self: *SymbolResolver, name_node: Sexp, what: []const u8) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        // A hidden name holds a space, so no program writes one: a chain's
        // loop inside another's closure declares its own.
        if (std.mem.indexOfScalar(u8, name, ' ') != null) return;
        const pos = srcPos(name_node, 0);
        if (self.visibleLocal(self.scope, name)) |prev| {
            if (self.ctx.symbols.items[prev].kind == .generic_param) return self.checkShadowsDeclaration(name_node, what);
            try self.ctx.err(pos, "{s} `{s}` shadows the local `{s}`; use a different name", .{ what, name, name });
            try self.ctx.note(self.ctx.symbols.items[prev].decl_pos, "`{s}` declared here", .{name});
            return;
        }
        if (self.scope != self.module_scope) try self.checkShadowsDeclaration(name_node, what);
    }

    /// A local of the function `from` is in (through blocks and lambdas),
    /// excluding module-level names.
    fn visibleLocal(self: *SymbolResolver, from: ScopeId, name: []const u8) ?SymbolId {
        var sid: ?ScopeId = from;
        while (sid) |s| {
            if (s == self.module_scope or s == sema.scope_invalid) return null;
            if (self.ctx.lookupInScopeOnly(s, name)) |id| if (!self.ctx.symbols.items[id].flags.group_field) return id;
            const scope = self.ctx.scopes.items[s];
            if (scope.kind == .function) return null;
            sid = scope.parent;
        }
        return null;
    }

    /// A local or parameter may not reuse the name of a module-level
    /// function, type, constant, extern, or module, or of a generic
    /// parameter of the enclosing generic type or function: Zig rejects
    /// the shadowing, and a name means one thing in a body.
    fn checkShadowsDeclaration(self: *SymbolResolver, name_node: Sexp, what: []const u8) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        const fn_param = if (self.ctx.lookup(self.scope, name)) |id| self.ctx.symbols.items[id].kind == .generic_param else false;
        const type_param = for (self.type_params) |tp| {
            if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) break true;
        } else false;
        if (fn_param or type_param) {
            try self.ctx.errAt(name_node, "{s} `{s}` has the name of the generic parameter `{s}`; use a different name", .{ what, name, name });
            return;
        }
        if (self.ctx.fileModule(name, srcPos(name_node, 0))) |module| return self.shadowsModule(name_node, what, module);
        try self.pending.append(self.ctx.allocator, .{ .node = name_node, .at = self.ctx.diagnostics.items.len, .why = .{ .clash = what } });
    }

    fn reportShadowsDeclaration(self: *SymbolResolver, name_node: Sexp, what: []const u8) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        const decl = self.ctx.lookupInScopeOnly(self.module_scope, name) orelse return;
        const sym = self.ctx.symbols.items[decl];
        if (sym.decl_pos == sema.builtin_decl_pos) return;
        try self.ctx.errAt(name_node, "{s} `{s}` has the same name as the module-level declaration `{s}`; use a different name", .{ what, name, name });
        try self.ctx.note(sym.decl_pos, "`{s}` declared here", .{name});
    }

    /// A parameter or local named like a module its file uses. A
    /// parameter can take the name only if the module is imported under
    /// another; a local can also hide the module with `new`.
    fn shadowsModule(self: *SymbolResolver, name_node: Sexp, what: []const u8, module: SymbolId) Error!void {
        const name = identAt(self.ctx.source, name_node).?;
        const decl = for (self.ctx.file_uses.items) |u| {
            if (u.sym == module) break u.decl;
        } else unreachable;
        const path = if (self.ctx.parser) |p| diag.textOf(self.ctx.source, p.span(ir.Use.name(decl))) else name;
        const other: []const u8 = if (name.len > 1) name[0..1] else "m";
        if (self.field_binding) |key| {
            const field: []const u8 = if (key.len > 0) try self.ctx.arena.allocator().print("{s}: {s}", .{ key, other }) else other;
            try self.ctx.errAt(name_node, "{s} `{s}` has the name of the module this file uses as `{s}`; bind the field under another name, `{s}`, or import the module under another name, `use {s} as {s}`", .{ what, name, name, field, path, other });
        } else if (std.mem.find(u8, what, "parameter") != null) {
            try self.ctx.errAt(name_node, "{s} `{s}` has the name of the module this file uses as `{s}`; import the module under another name, `use {s} as {s}`", .{ what, name, name, path, other });
        } else try self.ctx.errAt(name_node, "{s} `{s}` has the name of the module this file uses as `{s}`; import the module under another name, `use {s} as {s}`, or write `new {s} = ...`, which hides the module `{s}` for the rest of this scope", .{ what, name, name, path, other, name, name });
        try self.ctx.note(self.ctx.symbols.items[module].decl_pos, "`{s}` imported here", .{name});
    }

    /// The parameters and body of a `fun`, `sub`, or `drop`.
    fn walkFun(self: *SymbolResolver, node: Sexp) Error!void {
        const public = self.pub_decl;
        self.pub_decl = false;
        const prev = try self.enter(node, .function);
        defer self.scope = prev;
        const owner = self.owner;
        self.owner = .nil;
        if (owner != .nil and !node.isKind(.drop_decl)) try self.ownerBounds(node, owner, public);
        const tparams = sema.tparamsOf(node);
        const bounds = if (node.isKind(.fun) or node.isKind(.sub)) ir.get(node, .bounds) else Sexp.nil;
        if (owner != .nil and tparams != .nil) try self.misplacedBounds(node, owner, tparams, bounds);
        try self.bindParams(tparams, .compile_time, .nil, &.{}, bounds);
        try self.bindParams(ir.get(node, .params), .run_time, tparams, &.{}, .nil);
        if (tparams != .nil) {
            for (ir.get(node, .params).items()) |p| self.markSetParams(p);
            self.markSetParams(rig.returnType(node));
            if (rig.subFails(node)) self.markSetParam(rig.failSet(ir.Sub.fails(node)));
            var ids: std.ArrayList(SymbolId) = .empty;
            for (tparams.items()) |p| {
                const id = self.ctx.symbolOf(sema.paramNameNode(p) orelse continue) orelse continue;
                try ids.append(self.ctx.arena.allocator(), id);
            }
            try self.markStated(node, tparams, ids.items, public);
        }
        try self.walkHeaded(ir.get(node, .body), self.scope);
    }

    /// The type parameters `ids` of generic declaration `node`, whose
    /// compile-time parameters are `tparams`, state their bounds (0.7):
    /// a set parameter and a value parameter state none. The error that
    /// one does not names the declaration as written, `pub` if `public`.
    fn markStated(self: *SymbolResolver, node: Sexp, tparams: Sexp, ids: []const SymbolId, public: bool) Error!void {
        if (tparams == .nil) return;
        const decl = try oneLine(self.ctx.arena.allocator(), if (public) "pub " else "", diag.textBetween(self.ctx.source, self.ctx.startOf(node), self.ctx.span(tparams).end));
        for (ids) |id| {
            const sym = &self.ctx.symbols.items[id];
            if (sym.kind != .generic_param or sym.flags.set_param) continue;
            sym.flags.states_bounds = true;
            try self.ctx.stated.put(self.ctx.allocator, id, decl);
        }
    }

    /// `prefix` and then `text`, source that may span lines, on one line
    /// as an error names it: each comment dropped, each run of spaces and
    /// newlines one space, none inside brackets, and no comma before a
    /// closing one (`pub fun pick[K, T]`).
    fn oneLine(a: std.mem.Allocator, prefix: []const u8, text: []const u8) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, prefix);
        var space = false;
        var i: usize = 0;
        while (i < text.len) : (i += 1) {
            const c = text[i];
            if (c == '#') {
                while (i + 1 < text.len and text[i + 1] != '\n') i += 1;
                continue;
            }
            if (std.ascii.isWhitespace(c)) {
                space = true;
                continue;
            }
            if (c == ']' or c == ')') {
                if (std.mem.endsWith(u8, out.items, ",")) out.items.len -= 1;
            } else if (space and !std.mem.endsWith(u8, out.items, "[") and !std.mem.endsWith(u8, out.items, "(") and c != ',') {
                try out.append(a, ' ');
            }
            space = false;
            try out.append(a, c);
        }
        return out.items;
    }

    /// Each of the function's type parameters that `node`, part of its
    /// signature, writes after `!` (`T!E`, `sub(...)!E`): a set
    /// parameter, marked before any type names it.
    fn markSetParams(self: *SymbolResolver, node: Sexp) void {
        if (node.isKind(.error_union)) self.markSetParam(ir.ErrorUnion.set(node));
        if (node.isKind(.fun_type)) self.markSetParam(rig.failSet(ir.FunType.fails(node)));
        for (node.items()) |child| self.markSetParams(child);
    }

    fn markSetParam(self: *SymbolResolver, set: Sexp) void {
        if (set != .src) return;
        const name = identAt(self.ctx.source, set) orelse return;
        const id = self.ctx.lookupInScopeOnly(self.scope, name) orelse return;
        if (self.ctx.symbols.items[id].kind == .generic_param) self.ctx.symbols.items[id].flags.set_param = true;
    }

    fn walkTest(self: *SymbolResolver, node: Sexp) Error!void {
        const prev = try self.enter(node, .function);
        defer self.scope = prev;
        try self.walk(ir.Test.body(node));
    }

    fn walkLambda(self: *SymbolResolver, node: Sexp) Error!void {
        const captures = sema.captureList(ir.Lambda.captures(node));
        // A capture of a field path makes its view where the closure is
        // made, in the enclosing scope.
        for (captures) |cap| if (sema.captureValue(cap) != .nil) try self.walk(sema.captureValue(cap));
        const prev = try self.enter(node, .lambda);
        defer self.scope = prev;
        // A closure may capture self, `|?@|`, but takes no `@`.
        for (ir.Lambda.params(node).items()) |p| if (sema.paramNameNode(p)) |n| if (std.mem.eql(u8, identAt(self.ctx.source, n) orelse "", "@")) {
            try self.ctx.errAt(n, "`@` is a method's self and names nothing else", .{});
        };
        // Captures first, so a parameter that reuses a capture's name is caught.
        for (captures) |cap| {
            const name_node = sema.captureNameNode(cap) orelse continue;
            const name = identAt(self.ctx.source, name_node) orelse continue;
            if (self.ctx.lookupInScopeOnly(self.scope, name)) |first| {
                try self.ctx.errAt(name_node, "duplicate capture name `{s}`", .{name});
                try self.ctx.note(self.ctx.symbols.items[first].decl_pos, "first captured here", .{});
                continue;
            }
            // `|!x|` writes the binding it captures, as `!x` does; a
            // path's view, `!p.a`, says so itself.
            if (cap.isKind(.cap_write) and sema.captureValue(cap) == .nil) try self.markWritten(cap, name_node, .capture);
            _ = try self.declare(name_node, .capture, .{});
        }
        // Two captures, one a path inside the other, would view one place
        // twice: `|?p, ?p.a|`.
        for (captures, 0..) |cap, i| for (captures[0..i]) |earlier| {
            const a = identAt(self.ctx.source, sema.captureNameNode(cap) orelse continue) orelse continue;
            const b = identAt(self.ctx.source, sema.captureNameNode(earlier) orelse continue) orelse continue;
            const outer, const inner = if (a.len < b.len) .{ a, b } else .{ b, a };
            if (!sema.pathHolds(outer, inner)) continue;
            try self.ctx.errAt(sema.captureNameNode(cap).?, "capture `{s}` or `{s}`, not both: one holds the other", .{ outer, inner });
        };
        try self.bindParams(ir.Lambda.params(node), .run_time, .nil, captures, .nil);
        try self.walkHeaded(ir.Lambda.body(node), self.scope);
    }

    /// `params`: a parameter group, or `_`. `earlier`: the group bound
    /// before it (a function's compile-time parameters, before its
    /// run-time ones), whose names it may not reuse, or `_`. `bounds`:
    /// the declaration's `bounds` group for compile-time parameters, or `_`.
    fn bindParams(self: *SymbolResolver, params: Sexp, when: enum { compile_time, run_time }, earlier: Sexp, captures: []const Sexp, bounds: Sexp) Error!void {
        const ct = when == .compile_time;
        for (params.items(), 0..) |p, i| {
            const name_node = sema.paramNameNode(p) orelse continue;
            const name = identAt(self.ctx.source, name_node) orelse continue;
            const pos = srcPos(name_node, 0);
            var collides = false;
            for (captures) |cap| {
                const cn = sema.captureNameNode(cap) orelse continue;
                if (std.mem.eql(u8, identAt(self.ctx.source, cn) orelse "", name)) {
                    try self.ctx.err(pos, "closure parameter `{s}` has the name of the capture `{s}`", .{ name, name });
                    try self.ctx.noteAt(cn, "captured here", .{});
                    collides = true;
                }
            }
            if (collides) continue;
            // Any number of parameters may be ignored as `_`.
            for ([_][]const Sexp{ earlier.items(), params.items()[0..i] }) |before| for (before) |e| {
                if (std.mem.eql(u8, name, "_")) break;
                if (std.mem.eql(u8, sema.paramName(self.ctx.source, e) orelse "", name)) {
                    try self.ctx.err(pos, "duplicate parameter `{s}`", .{name});
                    collides = true;
                    break;
                }
            };
            if (collides) continue;
            // A group's field is no name of the body, so it shadows
            // nothing; emit names its parameter apart. Nor is a group's
            // name a parameter once the group is its fields'
            // (`typecheck.flattenGroups`).
            if (sema.groupFieldOf(p) != null or p.isKind(.group_param)) {} else if (self.ctx.scopes.items[self.scope].kind == .lambda) {
                try self.checkShadowingThroughLambda(name_node);
            } else if (!self.misplaced.contains(pos)) {
                try self.checkShadowsDeclaration(name_node, "parameter");
            }
            // A bare name among compile-time parameters is a type
            // parameter, its bounds in the declaration's `bounds` group.
            if (ct and p == .src) {
                const written = rig.Parser.boundsIn(bounds, name_node);
                // `[N: Int]`: a value parameter, written with a capital.
                if (self.boundNamesType(written)) |ty| {
                    try self.checkParamCase(name_node, ty);
                    _ = try self.declare(name_node, .param, .{ .comptime_known = true });
                    continue;
                }
                try self.checkParamCase(name_node, null);
                const b = try self.boundsOf(name_node, written);
                if (try self.declare(name_node, .generic_param, .{})) |id| {
                    self.ctx.symbols.items[id].apis = b.apis;
                    self.ctx.symbols.items[id].user_apis = b.user;
                    try self.noteAssocBounds(bounds, name_node, id);
                }
                continue;
            }
            if (ct) try self.checkParamCase(name_node, ir.get(p, .type));
            // `[T: {Shape}]`, reported: a type parameter with no bound.
            if (ct and objectBound(self.ctx.source, p)) {
                _ = try self.declare(name_node, .generic_param, .{});
                continue;
            }
            // A group's field is no name of the body: a local, a closure's
            // parameter, or a binding may take its name.
            _ = try self.declare(name_node, .param, .{ .comptime_known = ct, .group_field = sema.groupFieldOf(p) != null });
        }
    }

    /// A lambda's parameters live in the closure's own function, which
    /// Zig nests inside the enclosing one: they may not reuse its locals.
    fn checkShadowingThroughLambda(self: *SymbolResolver, name_node: Sexp) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        const parent = self.ctx.scopes.items[self.scope].parent orelse return;
        if (self.visibleLocal(parent, name)) |prev| {
            try self.ctx.errAt(name_node, "closure parameter `{s}` has the name of the local `{s}`; to capture the local, give it a sigil (`|+{s}|` copies or clones it, `|<{s}|` moves it, `|?{s}|` or `|!{s}|` makes a view of it, `|~{s}|` holds it weakly), or name the parameter differently", .{ name, name, name, name, name, name, name });
            try self.ctx.note(self.ctx.symbols.items[prev].decl_pos, "`{s}` declared here", .{name});
            return;
        }
        try self.checkShadowsDeclaration(name_node, "parameter");
    }

    /// Reports a C declaration whose name the emitted Zig cannot keep
    /// (`rig.zigRenames`: `std`, `rig`, `panic`, `debug`, `__rig*`):
    /// the linker finds a C name only as it is spelled.
    fn checkExternName(self: *SymbolResolver, name_node: Sexp) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        if (!rig.zigRenames(name)) return;
        try self.ctx.err(srcPos(name_node, 0), "a C declaration cannot be named `{s}`: the Zig that Rig writes uses that name itself, and C links a name only as it is spelled", .{name});
    }

    /// `use NAME`, `use a.b.NAME`, or either `as ALIAS`: the module's
    /// symbol is named by the alias, else the path's last name. It binds
    /// that name in its own file only (`SemContext.fileModule`), so it is
    /// in no scope; two `use`s of one file may not bind one name.
    fn walkUse(self: *SymbolResolver, node: Sexp) Error!void {
        const path = ir.Use.name(node);
        const alias = ir.Use.alias(node);
        const name_node = if (alias != .nil) alias else if (path.isKind(.member)) ir.Member.name(path) else path;
        const name = identAt(self.ctx.source, name_node) orelse return;
        const pos = srcPos(name_node, 0);
        // The prelude's hidden name holds no position in a file
        // (`Parser.preludeUse`); its `use` does.
        const file = sema.fileIndex(self.ctx.parts, self.ctx.startOf(node));
        // As for any binding (`declare`): `none` is the absent optional.
        if (std.mem.eql(u8, name, "none")) try self.ctx.err(pos, "`none` is the absent optional and cannot name a module; name it with `as`: `use ... as other`", .{});
        if (self.ctx.fileModule(name, pos)) |prev| {
            try self.ctx.err(pos, "two imports bind the name `{s}`; name one of them with `as`: `use ... as other`", .{name});
            try self.ctx.note(self.ctx.symbols.items[prev].decl_pos, "`{s}` first imported here", .{name});
            return;
        }
        // The module this file's `use` names.
        const target = for (self.ctx.imports) |imp| {
            if (std.mem.eql(u8, imp.local_name, name) and imp.file == file) break imp.module_id;
        } else null;
        const id = try self.ctx.addSymbol(.{
            .name = name,
            .kind = .module,
            .ty = self.ctx.types.unknown_id,
            .decl_pos = pos,
            .scope = self.module_scope,
        });
        try self.ctx.recordName(name_node, id);
        if (target) |t| try self.ctx.module_refs.put(self.ctx.allocator, id, t);
        try self.ctx.file_uses.append(self.ctx.allocator, .{ .file = file, .sym = id, .decl = node });
    }

    fn walkTypeAlias(self: *SymbolResolver, node: Sexp) Error!void {
        const id = (try self.declare(ir.Type.name(node), .type_alias, .{})) orelse return;
        try self.ctx.alias_targets.put(self.ctx.allocator, id, ir.Type.type(node));
    }

    /// A `generic_struct` or `generic_enum`.
    fn walkGenericType(self: *SymbolResolver, node: Sexp) Error!void {
        const public = self.pub_decl;
        self.pub_decl = false;
        const name_node = ir.get(node, .name);
        const unique = node.isKind(.generic_struct) and ir.GenericStruct.unique(node) != .nil;
        const id = (try self.declare(name_node, .generic_type, .{ .unique = unique })) orelse return;
        const name = self.ctx.symbols.items[id].name;
        const params = ir.get(node, .tparams);
        const bounds = ir.get(node, .bounds);
        var ids: std.ArrayList(SymbolId) = .empty;
        defer ids.deinit(self.ctx.allocator);
        for (params.items(), 0..) |p, i| {
            const pnode = sema.paramNameNode(p) orelse continue;
            const pname = identAt(self.ctx.source, pnode) orelse continue;
            const dup = for (params.items()[0..i]) |e| {
                if (std.mem.eql(u8, sema.paramName(self.ctx.source, e) orelse "", pname)) break true;
            } else false;
            if (dup) {
                try self.ctx.errAt(pnode, "duplicate generic parameter `{s}` on `{s}`", .{ pname, name });
                continue;
            }
            // Detached: reached through the type's `type_params`. A bare
            // name is a type parameter; `n: Int` a compile-time value,
            // whose type `resolveNominal` resolves.
            const value = p.isKind(.@":") and !objectBound(self.ctx.source, p);
            const written = rig.Parser.boundsIn(bounds, pnode);
            const typed = if (value or p.isKind(.@":")) null else self.boundNamesType(written);
            try self.checkParamCase(pnode, if (p.isKind(.@":")) ir.get(p, .type) else typed);
            const b: Bounds = if (value or typed != null) .{} else try self.boundsOf(pnode, written);
            const pid = try self.ctx.addSymbol(.{
                .name = pname,
                .kind = if (value) .param else .generic_param,
                .ty = self.ctx.types.unknown_id,
                .decl_pos = srcPos(pnode, 0),
                .scope = if (value) sema.scope_invalid else self.scope,
                .flags = .{ .comptime_known = value },
                .apis = b.apis,
                .user_apis = b.user,
            });
            try self.ctx.recordName(pnode, pid);
            try self.noteAssocBounds(bounds, pnode, pid);
            try ids.append(self.ctx.allocator, pid);
        }
        try self.ctx.setTypeParams(id, try self.ctx.arena.allocator().dupe(SymbolId, ids.items));
        try self.markStated(node, params, ids.items, public);
        for (ids.items) |pid| try self.ctx.generic_types.put(self.ctx.allocator, pid, node);
        const header = try self.headerApis(node);
        self.ctx.symbols.items[id].apis = header.apis;
        self.ctx.symbols.items[id].user_apis = header.user;
        self.type_params = self.ctx.symbols.items[id].type_params.?;
        defer self.type_params = &.{};
        try self.walkMembers(node, public);
    }

    /// A `struct`, `enum`, or `errors`.
    fn walkNominalType(self: *SymbolResolver, node: Sexp, flags: sema.SymbolFlags) Error!void {
        const public = self.pub_decl;
        self.pub_decl = false;
        const header = try self.headerApis(node);
        if (try self.declare(ir.get(node, .name), .nominal_type, flags)) |id| {
            self.ctx.symbols.items[id].apis = header.apis;
            self.ctx.symbols.items[id].user_apis = header.user;
        }
        try self.walkMembers(node, public);
    }

    /// The bounds `written` on the type parameter named at `name_node`
    /// (`Parser.boundsIn`); `sema.implied` adds what they imply. Each is
    /// an API; another name is reported.
    fn boundsOf(self: *SymbolResolver, name_node: Sexp, written: []const Sexp) Error!Bounds {
        if (name_node != .src) return .{};
        var out: Bounds = .{};
        var user: std.ArrayList(sema.ApiRef) = .empty;
        for (written) |leaf| {
            const text = diag.textOf(self.ctx.source, self.ctx.span(leaf));
            switch (try apiNamed(self.ctx, self.scope, leaf)) {
                .builtin => |api| {
                    if (out.apis.contains(api)) try self.ctx.errAt(leaf, "`{s}` is named twice in the bounds of `{s}`", .{ text, identAt(self.ctx.source, name_node).? });
                    out.apis.insert(api);
                },
                .user => |ref| {
                    if (containsRef(user.items, ref)) try self.ctx.errAt(leaf, "`{s}` is named twice in the bounds of `{s}`", .{ text, identAt(self.ctx.source, name_node).? });
                    try user.append(self.ctx.arena.allocator(), ref);
                },
                .reported => {},
                .none => try self.ctx.errAt(leaf, "`{s}` names no API; a bound is an API the program declares with `api`, or `Copy`, `Clone`, `Owned`, `Sends`, `Syncs`, `Eq`, `Hash`, `Ord`, `Print`, `Num`, `Integer`, `Signed`, or `Iter`", .{text}),
            }
        }
        out.user = user.items;
        return out;
    }

    /// The type a capital parameter's one bound, `written`, names, as
    /// `[N: Int]` does: it is a value parameter written with a capital,
    /// reported so (`checkParamCase`). Null when it names an API, or
    /// anything else.
    fn boundNamesType(self: *SymbolResolver, written: []const Sexp) ?Sexp {
        const bounds = written;
        if (bounds.len != 1) return null;
        const leaf = bounds[0];
        if (leaf != .src) {
            if (!leaf.isKind(.member) or self.foreignApi(leaf)) return null;
            // `geo.Shape` with no `geo` in scope is reported as a bound.
            const object = identAt(self.ctx.source, ir.Member.object(leaf)) orelse return null;
            return if (self.ctx.lookupAt(self.scope, object, srcPos(ir.Member.object(leaf), 0)) != null) leaf else null;
        }
        const text = identAt(self.ctx.source, leaf) orelse return null;
        if (rig.Api.named(text) != null) return null;
        if (isBuiltinTypeName(self.ctx, text) or isNominalBuiltinName(text)) return leaf;
        const id = self.ctx.lookup(self.scope, text) orelse return null;
        return switch (self.ctx.symbols.items[id].kind) {
            .nominal_type, .generic_type, .type_alias => leaf,
            else => null,
        };
    }

    /// Whether `member`, `m.Name`, names an API of an imported module.
    fn foreignApi(self: *SymbolResolver, member: Sexp) bool {
        const d = foreignSymbol(self.ctx, self.scope, member) orelse return false;
        return d.sym.kind == .api;
    }

    /// The APIs a type's header names (`obj Name: Eq + Hash`), each one
    /// whose meaning a type may give its own: `Eq`, `Hash`, `Ord`, or
    /// `Print`. Another name is reported.
    fn headerApis(self: *SymbolResolver, node: Sexp) Error!Bounds {
        var out: Bounds = .{};
        if (!ir.has(node.kind() orelse return out, .apis)) return out;
        const group = ir.get(node, .apis);
        if (group == .nil) return out;
        const tname = identAt(self.ctx.source, ir.get(node, .name)) orelse "";
        var user: std.ArrayList(sema.ApiRef) = .empty;
        for (group.items()) |leaf| {
            const text = if (leaf == .src) identAt(self.ctx.source, leaf) orelse "" else diag.textOf(self.ctx.source, self.ctx.span(leaf));
            const api = switch (try apiNamed(self.ctx, self.scope, leaf)) {
                .builtin => |api| api,
                .user => |ref| {
                    if (containsRef(user.items, ref)) {
                        try self.ctx.errAt(leaf, "`{s}` is named twice on the header of `{s}`", .{ text, tname });
                    } else try user.append(self.ctx.arena.allocator(), ref);
                    continue;
                },
                .reported => continue,
                .none => {
                    try self.ctx.errAt(leaf, "`{s}` names no API; a type's header names an API the program declares with `api`, or `Eq`, `Hash`, `Ord`, or `Print`, to give it a meaning of its own", .{text});
                    continue;
                },
            };
            switch (api) {
                .Copy, .Clone, .Owned, .Sends, .Syncs => {
                    try self.ctx.errAt(leaf, "`{s}` is a fact the compiler derives from a type's parts, and a type never names it; `{s}` provides it where its parts do", .{ text, tname });
                    continue;
                },
                .Iter => {
                    try self.ctx.errAt(leaf, "`Iter` is derived, and a type never names it: `{s}` provides it by declaring `fun next(!@) -> T?`, which a `for` loop calls", .{tname});
                    continue;
                },
                .Num, .Integer, .Signed => {
                    try self.ctx.errAt(leaf, "`{s}` is provided by the built-in numbers alone", .{text});
                    continue;
                },
                .Eq, .Hash, .Ord, .Print => {},
            }
            if (out.apis.contains(api)) try self.ctx.errAt(leaf, "`{s}` is named twice on the header of `{s}`", .{ text, tname });
            out.apis.insert(api);
        }
        out.user = user.items;
        return out;
    }

    /// `api Shape: Print`: the API, its hidden `Self` (the type that
    /// provides it, a type parameter of each method), the APIs it builds
    /// on, any built-in one among them, and its methods' scopes. A
    /// default's body is resolved here and checked where a call through
    /// a bound is built.
    fn declareApi(self: *SymbolResolver, node: Sexp) Error!void {
        const name_node = ir.Api.name(node);
        const id = (try self.declare(name_node, .api, .{})) orelse return;
        const name = self.ctx.symbols.items[id].name;
        if (rig.Api.named(name) != null) try self.ctx.errAt(name_node, "`{s}` is a built-in API; give this one another name", .{name});
        const self_param = try self.ctx.addSymbol(.{
            .name = "Self",
            .kind = .generic_param,
            .ty = self.ctx.types.unknown_id,
            .decl_pos = srcPos(name_node, 0),
            .scope = sema.scope_invalid,
            .user_apis = try self.ctx.arena.allocator().dupe(sema.ApiRef, &.{.{ .module_id = self.ctx.module_id, .sym = id }}),
        });
        // Each associated type, `type Item`: a hidden parameter after
        // `Self`, which each provider's methods determine.
        var params: std.ArrayList(SymbolId) = .empty;
        try params.append(self.ctx.arena.allocator(), self_param);
        const ref: sema.ApiRef = .{ .module_id = self.ctx.module_id, .sym = id };
        for (ir.rest(node, .members)) |m| {
            if (!m.isKind(.api_type)) continue;
            const tnode = ir.ApiType.name(m);
            const tname = identAt(self.ctx.source, tnode) orelse continue;
            const dup = for (params.items[1..]) |p| {
                if (std.mem.eql(u8, self.ctx.symbols.items[p].name, tname)) break true;
            } else false;
            if (dup) {
                try self.ctx.errAt(tnode, "`{s}` declares `type {s}` twice", .{ name, tname });
                continue;
            }
            if (!std.ascii.isUpper(tname[0])) try self.ctx.errAt(tnode, "an associated type is a type and starts with a capital letter: `type {c}{s}`", .{ std.ascii.toUpper(tname[0]), tname[1..] });
            const pid = try self.ctx.addSymbol(.{
                .name = tname,
                .kind = .generic_param,
                .ty = self.ctx.types.unknown_id,
                .decl_pos = srcPos(tnode, 0),
                .scope = sema.scope_invalid,
                .assoc_of = .{ .base = self_param, .api = .{ .user = .{ .api = ref, .via = ref } }, .name = tname },
            });
            try self.ctx.recordName(tnode, pid);
            try params.append(self.ctx.arena.allocator(), pid);
        }
        self.ctx.symbols.items[self_param].assoc = try self.ctx.arena.allocator().dupe(SymbolId, params.items[1..]);
        try self.ctx.setTypeParams(id, params.items);
    }

    fn walkApi(self: *SymbolResolver, node: Sexp) Error!void {
        const id = self.ctx.symbolOf(ir.Api.name(node)) orelse return;
        const name = self.ctx.symbols.items[id].name;
        var supers: Bounds = .{};
        var user: std.ArrayList(sema.ApiRef) = .empty;
        const group = ir.Api.apis(node);
        if (group != .nil) for (group.items()) |leaf| {
            const text = diag.textOf(self.ctx.source, self.ctx.span(leaf));
            switch (try apiNamed(self.ctx, self.scope, leaf)) {
                .builtin => |api| {
                    if (supers.apis.contains(api)) try self.ctx.errAt(leaf, "`{s}` is named twice on the header of `{s}`", .{ text, name });
                    supers.apis.insert(api);
                },
                .user => |ref| {
                    if (containsRef(user.items, ref)) {
                        try self.ctx.errAt(leaf, "`{s}` is named twice on the header of `{s}`", .{ text, name });
                    } else try user.append(self.ctx.arena.allocator(), ref);
                },
                .reported => {},
                .none => try self.ctx.errAt(leaf, "`{s}` names no API; an API builds on APIs the program declares with `api`, or on built-in ones: `api Named: Print`", .{text}),
            }
        };
        self.ctx.symbols.items[id].apis = supers.apis;
        self.ctx.symbols.items[id].user_apis = user.items;
        for (ir.rest(node, .members)) |m| {
            if (m.isKind(.fun) or m.isKind(.sub)) try self.walkFun(m);
        }
    }

    /// `add Int: Shape`, `add Wrap[T: Shape]: Shape`: the addition's own
    /// type parameters, each with its bounds, in a scope of its own, and
    /// its methods' scopes. Its type and APIs are resolved with the
    /// declarations (`TypeResolver.resolveAdd`).
    fn walkAdd(self: *SymbolResolver, node: Sexp) Error!void {
        const prev = try self.enter(node, .block);
        defer self.scope = prev;
        const ty = ir.ApiAdd.type(node);
        if (ty.isKind(.generic_inst)) for (ir.GenericInst.args(ty)) |arg| {
            const pname, const bounds: Sexp = if (arg.isKind(.kwarg)) .{ ir.Kwarg.name(arg), ir.Kwarg.value(arg) } else .{ arg, .nil };
            const text = identAt(self.ctx.source, pname) orelse continue;
            if (pname != .src or !std.ascii.isUpper(text[0])) continue;
            // `add List[Int]: Shape` names an instance, which
            // `resolveAdd` rejects; only a new name is a parameter.
            if (bounds == .nil and (isBuiltinTypeName(self.ctx, text) or isNominalBuiltinName(text) or self.ctx.lookup(self.scope, text) != null)) continue;
            var b: Bounds = .{};
            var user: std.ArrayList(sema.ApiRef) = .empty;
            var leaves: std.ArrayList(Sexp) = .empty;
            defer leaves.deinit(self.ctx.allocator);
            try plusLeaves(self.ctx.allocator, bounds, &leaves);
            for (leaves.items) |leaf| switch (try apiNamed(self.ctx, self.scope, leaf)) {
                .builtin => |api| b.apis.insert(api),
                .user => |ref| if (!containsRef(user.items, ref)) try user.append(self.ctx.arena.allocator(), ref),
                .reported => {},
                .none => try self.ctx.errAt(leaf, "`{s}` names no API; a bound is an API the program declares with `api`, or `Copy`, `Clone`, `Owned`, `Sends`, `Syncs`, `Eq`, `Hash`, `Ord`, `Print`, `Num`, `Integer`, `Signed`, or `Iter`", .{diag.textOf(self.ctx.source, self.ctx.span(leaf))}),
            };
            if (try self.declare(pname, .generic_param, .{})) |pid| {
                self.ctx.symbols.items[pid].apis = b.apis;
                self.ctx.symbols.items[pid].user_apis = user.items;
                // It states its bounds, as a declaration's does.
                const decl = try oneLine(self.ctx.arena.allocator(), "", diag.textBetween(self.ctx.source, self.ctx.startOf(node), self.ctx.span(ty).end));
                self.ctx.symbols.items[pid].flags.states_bounds = true;
                try self.ctx.stated.put(self.ctx.allocator, pid, decl);
            }
        };
        // `add Slot[n]`, `add Table[T, n]`: a lowercase name is a value
        // parameter of the addition, of the type's parameter's type
        // (`TypeResolver.addedType`), which takes no bound.
        if (ty.isKind(.generic_inst)) for (ir.GenericInst.args(ty)) |arg| {
            if (arg != .src) continue;
            const text = identAt(self.ctx.source, arg) orelse continue;
            if (!std.ascii.isLower(text[0]) or self.ctx.lookup(self.scope, text) != null) continue;
            _ = try self.declare(arg, .param, .{ .comptime_known = true });
        };
        for (ir.rest(node, .members)) |m| {
            if (m.isKind(.fun) or m.isKind(.sub)) try self.walkFun(m);
        }
    }

    /// Whether compile-time parameter `p` is `[T: {Shape}]`: a type
    /// parameter's name over an API object, which `checkParamCase`
    /// reports as a bound written as its object.
    fn objectBound(source: []const u8, p: Sexp) bool {
        if (!p.isKind(.@":") or !ir.get(p, .type).isKind(.api_object)) return false;
        const name = identAt(source, sema.paramNameNode(p) orelse return false) orelse return false;
        return name.len > 0 and std.ascii.isUpper(name[0]);
    }

    /// A compile-time parameter's name starts with a capital letter for a
    /// type parameter and a lowercase one for a value (`type`, its type),
    /// so `[T: Ord]` and `[n: Int]` read apart. `_` is either.
    fn checkParamCase(self: *SymbolResolver, name_node: Sexp, value_type: ?Sexp) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        if (name.len == 0 or name[0] == '_') return;
        const upper = std.ascii.isUpper(name[0]);
        const a = self.ctx.arena.allocator();
        if (value_type) |ty| {
            // `[T: {Shape}]`: a bound names the API, never its object.
            if (upper and ty.isKind(.api_object)) {
                const braces = diag.textOf(self.ctx.source, self.ctx.span(ty));
                try self.ctx.errAt(ty, "a bound names an API, not an object: `[{s}: {s}]`, and `{s}` is a value of some type that provides it", .{ name, std.mem.trim(u8, braces, "{} "), braces });
                return;
            }
            if (!upper) return;
            const lower = try a.dupe(u8, name);
            lower[0] = std.ascii.toLower(lower[0]);
            try self.ctx.errAt(name_node, "a compile-time value parameter starts with a lowercase letter: `[{s}: {s}]`; a type parameter has no type, and is written alone or with its bounds: `[{s}]`, `[{s}: Ord]`", .{ lower, diag.textOf(self.ctx.source, self.ctx.span(ty)), name, name });
            return;
        }
        if (upper) return;
        const cap = try a.dupe(u8, name);
        cap[0] = std.ascii.toUpper(cap[0]);
        try self.ctx.errAt(name_node, "a type parameter starts with a capital letter: `[{s}]`; a compile-time value parameter has a type: `[{s}: Int]`", .{ cap, name });
    }

    /// The methods of the type `node`, `pub` (`type_pub`) or not: each
    /// states the bounds of its own type parameters, and a `pub` method
    /// of a `pub` type is named `pub` in the error that one does not.
    fn walkMembers(self: *SymbolResolver, node: Sexp, type_pub: bool) Error!void {
        for (ir.rest(node, .members)) |m| {
            if (m.isKind(.fun) or m.isKind(.sub) or m.isKind(.drop_decl)) {
                self.pub_decl = type_pub and rig.Parser.inNames(ir.get(node, .pubs), rig.Parser.memberName(m));
                self.owner = node;
                defer self.owner = .nil;
                try self.walkFun(m);
            }
        }
    }

    /// The bounds written on associated types of type parameter `id`,
    /// named at `name_node` (`[S: Source, S.Item: Ord]`), from the
    /// declaration's `bounds` group, for `resolveAssocBounds`.
    fn noteAssocBounds(self: *SymbolResolver, bounds: Sexp, name_node: Sexp, id: SymbolId) Error!void {
        if (bounds != .list or name_node != .src) return;
        const name = identAt(self.ctx.source, name_node) orelse return;
        for (bounds.items()) |entry| {
            if (!entry.isKind(.assoc_bound)) continue;
            const owner = identAt(self.ctx.source, ir.get(entry, .owner)) orelse continue;
            if (std.mem.eql(u8, owner, name)) try self.ctx.assoc_bound_decls.append(self.ctx.allocator, .{ .param = id, .node = entry });
        }
    }

    /// The bounds a method declared outside its type's body, `type_node`,
    /// adds to the type's parameters (`fun Wrap[T: Print].show(?@)`), and
    /// the parameters of its own that have them, declared in its scope
    /// (`sema.OwnerMethod`).
    fn ownerBounds(self: *SymbolResolver, decl: Sexp, type_node: Sexp, public: bool) Error!void {
        const name = ir.get(decl, .name);
        if (name != .src) return;
        // The type's parameters as the method names them, in order, each
        // bare or bound (`Parser.tparamBounds`), and its `assoc_bound`s.
        const params = ir.get(decl, .owner_bounds);
        if (params != .list) return;
        var out: std.ArrayList(sema.OwnerBound) = .empty;
        var i: usize = 0;
        for (params.items()) |entry| {
            if (entry.isKind(.assoc_bound)) {
                try self.ctx.errAt(entry, "a method's bound on an associated type is not built yet: bound it in its type's own brackets", .{});
                continue;
            }
            defer i += 1;
            const leaf = if (entry == .src) entry else ir.get(entry, .name);
            const b = try self.boundsOf(leaf, rig.Parser.boundApis(entry));
            if (b.apis.count() == 0 and b.user.len == 0) continue;
            try out.append(self.ctx.arena.allocator(), .{ .param = @intCast(i), .apis = b.apis, .user_apis = b.user });
        }
        if (out.items.len == 0) return;
        const a = self.ctx.arena.allocator();
        const tparams = self.type_params;
        // A type written without parameters was reported with its method.
        if (tparams.len != i) return;
        const own = try a.alloc(SymbolId, tparams.len);
        const head = try oneLine(a, if (public) "pub " else "", diag.textBetween(self.ctx.source, self.ctx.startOf(decl), self.ctx.span(name).end));
        i = 0;
        for (params.items()) |entry| {
            if (entry.isKind(.assoc_bound)) continue;
            defer i += 1;
            const leaf = if (entry == .src) entry else ir.get(entry, .name);
            const of = self.ctx.symbols.items[tparams[i]];
            const value = of.kind == .param;
            const id = (try self.declare(leaf, of.kind, .{ .comptime_known = value })) orelse return;
            own[i] = id;
            try self.ctx.stands_for.put(self.ctx.allocator, id, tparams[i]);
            if (value) continue;
            const sym = &self.ctx.symbols.items[id];
            sym.apis = of.apis;
            sym.user_apis = of.user_apis;
            for (out.items) |b| if (b.param == i) {
                sym.apis.setUnion(b.apis);
                sym.user_apis = try std.mem.concat(a, sema.ApiRef, &.{ of.user_apis, b.user_apis });
            };
            sym.flags.states_bounds = true;
            try self.ctx.stated.put(self.ctx.allocator, id, head);
            try self.noteAssocBounds(ir.get(type_node, .bounds), leaf, id);
        }
        const made = try a.create(sema.OwnerMethod);
        made.* = .{ .bounds = out.items, .params = own };
        try self.ctx.owner_methods.put(self.ctx.allocator, name.src.pos, made);
    }

    /// Report a method of the body of generic type `type_node` that writes
    /// bounds of the type's parameters in its own brackets, where it would
    /// declare others of their names (`fun out[T: Copy](?@)`).
    fn misplacedBounds(self: *SymbolResolver, decl: Sexp, type_node: Sexp, tparams: Sexp, bounds: Sexp) Error!void {
        if (ir.get(decl, .outside) != .nil) return;
        const a = self.ctx.arena.allocator();
        var adds: std.ArrayList(sema.ParamBounds) = .empty;
        var first: Sexp = .nil;
        for (tparams.items()) |p| {
            if (p != .src) continue;
            const written = rig.Parser.boundsIn(bounds, p);
            if (written.len == 0 or self.boundNamesType(written) != null) continue;
            const name = identAt(self.ctx.source, p) orelse continue;
            const of = for (self.type_params) |t| {
                const sym = self.ctx.symbols.items[t];
                if (sym.kind == .generic_param and std.mem.eql(u8, sym.name, name)) break t;
            } else continue;
            const b = try self.boundsOf(p, written);
            if (b.apis.count() == 0 and b.user.len == 0) continue;
            var sym = self.ctx.symbols.items[of];
            sym.apis = b.apis;
            sym.user_apis = b.user;
            try adds.append(a, .{ .param = of, .adds = sym });
            if (first == .nil) first = p;
            try self.misplaced.put(a, p.src.pos, {});
        }
        if (first == .nil) return;
        try self.ctx.misplaced_bounds.put(self.ctx.allocator, ir.get(decl, .name).src.pos, {});
        try self.ctx.errAt(first, "`{s}` is a type parameter of `{s}`, which a method in the type's body cannot bound: declare the method outside it, `{s}`", .{ adds.items[0].adds.name, identAt(self.ctx.source, ir.get(type_node, .name)) orelse "", try sema.aloneForm(self.ctx, a, decl, type_node, adds.items) });
    }

    fn walkSet(self: *SymbolResolver, node: Sexp) Error!void {
        const kind = rig.bindingKindOf(ir.Set.op(node));
        const target = ir.Set.target(node);
        try self.walk(ir.Set.value(node));
        if (target != .src) {
            try self.markWritten(node, target, .elem_store);
            try self.walk(target);
            return;
        }
        // `_ = expr` discards the value; it binds nothing.
        if (std.mem.eql(u8, identAt(self.ctx.source, target).?, "_")) return;
        switch (kind) {
            .default => {
                if (self.assignable(target)) |existing| {
                    try self.ctx.recordName(target, existing);
                    try self.ctx.recordWrite(node, existing, .assign);
                    return;
                }
                try self.checkNewLocal(target);
                _ = try self.declare(target, .local, .{ .closure = ir.Set.value(node).isKind(.lambda) });
            },
            // A module constant (`Parser.moduleConsts`).
            .fixed => {
                try self.checkNewLocal(target);
                _ = try self.declare(target, .local, .{ .fixed = true, .closure = ir.Set.value(node).isKind(.lambda) });
            },
            .shadow => {
                // A name a `for` over a chain binds keeps its symbol
                // (`resolveChains`).
                if (self.fresh != 0 and self.ctx.symbolOf(target) != null) return;
                try self.checkCapturedRoot(target);
                // A name a `for` over a chain binds is a loop binding,
                // which may not hide a local, as any `for`'s may not.
                const loop_name = if (self.ctx.parser) |p| p.marked(.loop_name, node) else false;
                if (loop_name) try self.checkShadowing(target, "`for` binding");
                _ = try self.declare(target, .local, .{ .closure = ir.Set.value(node).isKind(.lambda), .pattern_bound = loop_name });
            },
            .@"+=", .@"-=", .@"*=", .@"/=", .@"%=", .@"+%=", .@"-%=", .@"*%=", .@"+|=", .@"-|=", .@"&=", .@"|=", .@"^=", .@"<<=", .@"<<%=", .@">>=" => {
                if (self.assignable(target)) |existing| {
                    try self.ctx.recordWrite(node, existing, .compound);
                } else if (self.scope == self.module_scope) {
                    // A module-level `K += 1` declares nothing it could
                    // update; the checker rejects it, and `K` is bound so
                    // its uses report nothing more.
                    _ = try self.declare(target, .local, .{ .fixed = true });
                }
            },
        }
    }

    /// `!x`, `!x.f`, and assignments to `x.f` / `x[i]` write the binding
    /// `x` is: it cannot be a constant. `node` is the site that writes it
    /// (`SemContext.recordWrite`).
    fn markWritten(self: *SymbolResolver, node: Sexp, place: Sexp, kind: sema.WriteKind) Error!void {
        const name = identAt(self.ctx.source, sema.pathRoot(place)) orelse return;
        const id = self.ctx.lookup(self.scope, name) orelse return;
        try self.ctx.recordWrite(node, id, kind);
    }

    /// The existing binding `x = ...` assigns to: a local or parameter of
    /// the current body, or a module-level constant (which typecheck then
    /// rejects as a reassignment).
    fn assignable(self: *SymbolResolver, target: Sexp) ?SymbolId {
        const name = identAt(self.ctx.source, target).?;
        if (self.ctx.lookupLocal(self.scope, name)) |id| {
            // A group's field is no name of the body: `timeout = 1` binds a
            // local of its own. `net.timeout = 1`, which the rewrite wrote
            // as the field's parameter, assigns it, and is refused.
            if (self.ctx.symbols.items[id].flags.group_field and !rig.isNamedLeaf(target)) return null;
            const k = self.ctx.symbols.items[id].kind;
            if (k == .local or k == .param or k == .capture) return id;
            return null;
        }
        const id = self.ctx.lookupInScopeOnly(self.module_scope, name) orelse return null;
        return if (self.ctx.symbols.items[id].kind == .local) id else null;
    }

    fn checkNewLocal(self: *SymbolResolver, name_node: Sexp) Error!void {
        if (self.scope == self.module_scope) return;
        try self.checkLambdaShadow(name_node);
        try self.checkShadowsDeclaration(name_node, "local");
    }

    /// A closure that captures a path, `|?p.a|`, reads the capture
    /// wherever its body writes the path (`Parser.namePaths`), so no `new
    /// p` inside it may make `p.a` mean another `p` (SPEC, "Closures").
    fn checkCapturedRoot(self: *SymbolResolver, name_node: Sexp) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        var sid: ?ScopeId = self.scope;
        while (sid) |s| : (sid = self.ctx.scopes.items[s].parent) {
            const scope = self.ctx.scopes.items[s];
            if (scope.kind == .function or scope.kind == .module) return;
            if (scope.kind != .lambda) continue;
            for (scope.symbols.items) |id| {
                const path = self.ctx.symbols.items[id].name;
                if (self.ctx.symbols.items[id].kind != .capture or !sema.pathHolds(name, path)) continue;
                return self.ctx.errAt(name_node, "`new {s}` would hide `{s}`, whose path `{s}` this closure captures; `{s}` in the closure is the capture, so name the new value otherwise", .{ name, name, path, path });
            }
        }
    }

    /// Inside a lambda, a new local may not reuse a name of the
    /// enclosing function's locals (Zig would reject the shadowing).
    fn checkLambdaShadow(self: *SymbolResolver, name_node: Sexp) Error!void {
        const name = identAt(self.ctx.source, name_node) orelse return;
        const root = self.ctx.bodyRoot(self.scope) orelse return;
        if (self.ctx.scopes.items[root].kind != .lambda) return;
        const parent = self.ctx.scopes.items[root].parent orelse return;
        if (self.visibleLocal(parent, name)) |prev| {
            try self.ctx.errAt(name_node, "`{s}` inside the closure shadows the local `{s}` of the enclosing function; closures reach outer values only through captures", .{ name, name });
            try self.ctx.note(self.ctx.symbols.items[prev].decl_pos, "`{s}` declared here", .{name});
        }
    }

    fn walkFor(self: *SymbolResolver, node: Sexp) Error!void {
        // `for x in !xs` writes `xs` through `x`.
        if (ir.For.mode(node).tag == .write) try self.markWritten(node, ir.For.source(node), .write_viewed);
        try self.walk(ir.For.source(node));
        {
            const prev = try self.enter(node, .block);
            defer self.scope = prev;
            _ = try self.bindFresh(ir.For.@"var"(node), "`for` binding");
            _ = try self.bindFresh(ir.For.index(node), "`for` binding");
            try self.walkHeaded(ir.For.body(node), self.scope);
        }
    }

    /// An `if` / `while`. Each `(as expr name)` in the condition opens a
    /// scope binding `name` over the parts of the condition after it and
    /// `bodies` (the branch or loop body the value is present in);
    /// `else_` is outside them.
    fn walkConditional(self: *SymbolResolver, cond: Sexp, bodies: []const Sexp, else_: Sexp) Error!void {
        if (rig.bindsInCondition(cond)) {
            const prev = self.scope;
            defer self.scope = prev;
            const heads: ScopeId = @intCast(self.ctx.scopes.items.len);
            try self.walkConditionParts(cond);
            for (bodies) |b| try self.walkHeaded(b, heads);
        } else {
            try self.walk(cond);
            for (bodies) |b| try self.walk(b);
        }
        try self.walk(else_);
    }

    /// The parts of a binding condition, in order; each `as` enters the
    /// scope of its binding, which the caller leaves.
    fn walkConditionParts(self: *SymbolResolver, cond: Sexp) Error!void {
        try rig.eachGuardPart(cond, self);
    }

    /// One part of a binding condition (`rig.eachGuardPart`).
    pub fn part(self: *SymbolResolver, p: Sexp) Error!void {
        if (p.isKind(.as_results)) {
            try self.walk(ir.AsResults.value(p));
            _ = try self.enter(p, .block);
            // Each name is new, as `as v`'s is (`bindFresh`); a name bound
            // twice here is the binding's own error.
            for (ir.AsResults.names(p).items()) |n| {
                if (n.isKind(.set)) try self.checkShadowing(ir.Set.target(n), "optional binding");
            }
            for (ir.AsResults.names(p).items()) |n| {
                try self.walk(n);
                if (!n.isKind(.set)) continue;
                if (self.ctx.symbolOf(ir.Set.target(n))) |id| self.ctx.symbols.items[id].flags.as_bound = true;
            }
            return;
        }
        // `s matches .circle(r)`: the fields its one arm's pattern binds, in
        // the arm's scope, visible to the parts after it and to the body.
        if (p.isKind(.as_match)) {
            try self.walk(ir.Match.subject(rig.asMatchOf(p)));
            const arm = rig.asMatchArm(p);
            _ = try self.enter(arm, .block);
            try self.bindPattern(ir.Arm.pattern(arm), true);
            return;
        }
        if (!p.isKind(.as)) return self.walk(p);
        try self.walk(ir.As.value(p));
        _ = try self.enter(p, .block);
        if (try self.bindFresh(ir.As.name(p), "optional binding")) |id| self.ctx.symbols.items[id].flags.as_bound = true;
    }

    /// `(catch value name-or-_ handler)`.
    fn walkCatch(self: *SymbolResolver, node: Sexp) Error!void {
        try self.walk(ir.Catch.value(node));
        const name = ir.Catch.name(node);
        if (name != .nil) {
            const prev = try self.enter(node, .block);
            defer self.scope = prev;
            _ = try self.bindFresh(name, "`catch` binding");
            try self.walkHeaded(ir.Catch.handler(node), self.scope);
        } else {
            try self.walk(ir.Catch.handler(node));
        }
    }

    /// A bare pattern name that names a module constant is that constant
    /// (`sema.patternConst`), alone or as a payload field's value
    /// (`.circle(K)`, `rig.payloadLeaf`): it compares with its value and
    /// binds nothing. Module constants are declared before any body is
    /// walked. A local of the name (`new ESC = 5`) hides the constant, as
    /// it does anywhere else: the name then binds, and shadows that local.
    fn constPattern(self: *SymbolResolver, pattern: Sexp) Error!bool {
        if (!leafBinds(self.ctx.source, pattern)) return false;
        const name = identAt(self.ctx.source, pattern).?;
        if (self.visibleLocal(self.scope, name) != null) return false;
        const id = self.ctx.lookupInScopeOnly(self.module_scope, name) orelse return false;
        if (!sema.isModuleConst(self.ctx, id)) return false;
        try self.ctx.recordName(pattern, id);
        return true;
    }

    /// Bind the names `pattern` binds in the current scope. Alternatives
    /// that bind a name bind one symbol, each alternative's leaf naming
    /// it, since the checker requires every alternative to bind the same
    /// names with the same types.
    /// `in_test`: the pattern of a `matches`, where a name that is no
    /// constant binds nothing.
    fn bindPattern(self: *SymbolResolver, pattern: Sexp, in_test: bool) Error!void {
        switch (pattern) {
            .src => if (leafBinds(self.ctx.source, pattern) and !try self.constPattern(pattern) and !in_test) {
                _ = try self.bindFresh(pattern, "pattern binding");
            },
            .list => if (pattern.isKind(.variant_pattern)) {
                for (ir.VariantPattern.bindings(pattern)) |b| if (!try self.constPattern(rig.payloadLeaf(b))) try self.bindField(b);
            } else if (pattern.isKind(.slice_pattern)) {
                // Each element a name binds, and the rest's name: always
                // new names, never constants, `matches` or not.
                const elems = ir.SlicePattern.elems(pattern);
                for (elems, 0..) |e, i| {
                    const b = rig.sliceBinding(e);
                    const name = identAt(self.ctx.source, b) orelse continue;
                    if (b != .src or std.mem.eql(u8, name, "_")) continue;
                    const twice = for (elems[0..i]) |o| {
                        if (std.mem.eql(u8, identAt(self.ctx.source, rig.sliceBinding(o)) orelse "", name)) break true;
                    } else false;
                    if (twice) {
                        try self.ctx.errAt(b, "`{s}` is bound twice in this slice pattern: each name binds one element; write `_` for an element you do not use", .{name});
                        continue;
                    }
                    _ = try self.bindFresh(b, "pattern binding");
                }
            } else if (pattern.isKind(.set_pattern)) {
                _ = try self.bindFresh(ir.SetPattern.name(pattern), "pattern binding");
            } else if (pattern.isKind(.alt_pattern)) {
                var seen: std.StringHashMapUnmanaged(?SymbolId) = .empty;
                defer seen.deinit(self.ctx.allocator);
                for (ir.AltPattern.alts(pattern)) |alt| {
                    if (try self.constPattern(alt)) continue;
                    const binds: []const Sexp = if (alt.isKind(.variant_pattern)) ir.VariantPattern.bindings(alt) else if (alt.isKind(.slice_pattern)) ir.SlicePattern.elems(alt) else if (leafBinds(self.ctx.source, alt) and !in_test) (&alt)[0..1] else &.{};
                    for (binds) |bound| {
                        if (alt.isKind(.variant_pattern) and try self.constPattern(rig.payloadLeaf(bound))) continue;
                        const b = if (alt.isKind(.slice_pattern)) rig.sliceBinding(bound) else sema.bindingName(bound);
                        const name = identAt(self.ctx.source, b) orelse continue;
                        if (std.mem.eql(u8, name, "_")) continue;
                        const got = try seen.getOrPut(self.ctx.allocator, name);
                        if (got.found_existing) {
                            if (got.value_ptr.*) |id| {
                                try self.ctx.recordName(b, id);
                                try self.ctx.putIn(.check, .rebinds, b.src.leaf, {});
                            }
                            continue;
                        }
                        got.value_ptr.* = if (alt.isKind(.variant_pattern)) try self.bindFieldFresh(bound) else try self.bindFresh(b, "pattern binding");
                        if (alt.isKind(.variant_pattern)) if (got.value_ptr.*) |id| {
                            self.ctx.symbols.items[id].flags.payload_field = true;
                        };
                    }
                }
            },
            else => {},
        }
    }

    fn walkArm(self: *SymbolResolver, node: Sexp, in_test: bool) Error!void {
        const prev = try self.enter(node, .block);
        defer self.scope = prev;
        const pattern = ir.Arm.pattern(node);
        try self.bindPattern(pattern, in_test);
        // A guard sees the pattern's bindings.
        try self.walk(ir.Arm.guard(node));
        try self.walkHeaded(ir.Arm.body(node), self.scope);
    }
};

// =============================================================================
// Declaration types
// =============================================================================

/// An API named where a type goes (docs/design/apis.md, "The errors a
/// reader meets first").
pub const api_not_type = "`{s}` is an API, not a type: write `[T: {s}]` for one type known when compiling, or `?{{{s}}}` for any type at run time";

/// What a type parameter's bounds, a type's header, or an API's header
/// name: built-in APIs, and APIs of a program's own.
const Bounds = struct {
    apis: sema.Apis = .empty,
    user: []const sema.ApiRef = &.{},
};

/// What a name in a bound or a header names: a built-in API, an API of a
/// program's own (`Shape`, `geo.Shape`), nothing of the kind, or a
/// mistake already reported (a module not imported, a private API).
pub const ApiNamed = union(enum) { builtin: rig.Api, user: sema.ApiRef, none, reported };

/// The old names of the task bounds, rejected toward the new ones, and
/// read as them.
fn renamedApi(ctx: *SemContext, leaf: Sexp, text: []const u8) Error!ApiNamed {
    const row = fixits.find(.api, "", "", text) orelse return .none;
    if (row.kind == .exact) if (rig.Api.named(row.new)) |api| {
        try ctx.errAtFixed(leaf, row, "`{s}` is now `{s}`{s}", .{ row.old, row.new, row.says });
        return .{ .builtin = api };
    };
    try ctx.errAtFix(leaf, row, "`{s}` is now `{s}`{s}", .{ row.old, row.new, row.says });
    return .reported;
}

pub fn apiNamed(ctx: *SemContext, scope: ScopeId, leaf: Sexp) Error!ApiNamed {
    if (leaf == .src) {
        const text = identAt(ctx.source, leaf) orelse return .none;
        if (rig.Api.named(text)) |api| return .{ .builtin = api };
        const id = ctx.lookup(scope, text) orelse return renamedApi(ctx, leaf, text);
        if (ctx.symbols.items[id].kind != .api) return renamedApi(ctx, leaf, text);
        try ctx.recordName(leaf, id);
        return .{ .user = .{ .module_id = ctx.module_id, .sym = id } };
    }
    if (!leaf.isKind(.member)) return .none;
    const object = ir.Member.object(leaf);
    if (identAt(ctx.source, object)) |m| if (ctx.lookupAt(scope, m, srcPos(object, 0)) == null) {
        try ctx.errAt(object, "use of unbound name `{s}`{s}", .{ m, try ctx.otherFileUse(m) });
        return .reported;
    };
    const d = foreignSymbol(ctx, scope, leaf) orelse return .none;
    if (d.sym.kind != .api) return .none;
    if (!d.sym.flags.is_public) {
        try sema.notPublic(ctx, srcPos(ir.Member.name(leaf), 0), identAt(ctx.source, ir.Member.object(leaf)) orelse "", d.sym.name, d.foreign);
        return .reported;
    }
    return .{ .user = .{ .module_id = d.module_id, .sym = d.id } };
}

/// The declaration `m.Name` names in an imported module, quietly; null
/// when `m` is no module this file imports or declares no `Name`.
fn foreignSymbol(ctx: *const SemContext, scope: ScopeId, member: Sexp) ?struct { foreign: *const SemContext, module_id: u32, id: SymbolId, sym: Symbol } {
    const object = ir.Member.object(member);
    const module_name = identAt(ctx.source, object) orelse return null;
    const name = identAt(ctx.source, ir.Member.name(member)) orelse return null;
    const f = ctx.foreignMemberAsWritten(ctx.lookupAt(scope, module_name, srcPos(object, 0)) orelse return null, name) orelse return null;
    return .{ .foreign = f.ctx, .module_id = f.module_id, .id = f.id, .sym = f.ctx.symbols.items[f.id] };
}

/// The named type inside a view, optional, handle, box, slice, or
/// array, as `add` would name it: `Square` in `?Square`.
fn innerNamed(node: Sexp) ?Sexp {
    var n = node;
    while (true) {
        if (n == .src or n.isKind(.member) or n.isKind(.generic_inst)) return n;
        n = switch (n.kind() orelse return null) {
            .read_view, .write_view, .optional, .shared, .boxed, .slice, .array_type => ir.get(n, .type),
            .weak => ir.Weak.operand(n),
            else => return null,
        };
    }
}

fn containsRef(refs: []const sema.ApiRef, ref: sema.ApiRef) bool {
    for (refs) |r| if (r.eql(ref)) return true;
    return false;
}

/// The names joined by `+` in `node`, `Shape + Print` as a compile-time
/// argument parses it (`add Wrap[T: Shape + Print]`), left to right.
fn plusLeaves(a: std.mem.Allocator, node: Sexp, out: *std.ArrayList(Sexp)) Error!void {
    if (node == .nil) return;
    if (node.isKind(.@"+")) {
        try plusLeaves(a, ir.get(node, .left), out);
        try plusLeaves(a, ir.get(node, .right), out);
        return;
    }
    try out.append(a, node);
}

/// Each header that names an API of a program's own is a conformance:
/// `obj Square: Shape`, `obj Box[T]: Shape` for every `Box[T]`
/// (`sema.Conformance`). Recorded once every symbol is declared, before
/// any type is resolved, so `sema.provides` answers for them throughout.
fn recordHeaderConformances(ctx: *SemContext) Error!void {
    for (ctx.symbols.items, 0..) |sym, i| {
        if (sym.user_apis.len == 0) continue;
        if (sym.kind != .nominal_type and sym.kind != .generic_type) continue;
        const id: SymbolId = @intCast(i);
        const ty = (try sema.makeNominalContext(ctx, id)).self_type;
        for (sym.user_apis) |api| try ctx.conformances.append(ctx.allocator, .{
            .api = api,
            .ty = ty,
            .module_id = ctx.module_id,
            .pos = sym.decl_pos,
            .kind = .header,
        });
    }
}

pub fn resolveDeclarations(ctx: *SemContext, tree: Sexp, module_scope: ScopeId) Error!void {
    if (!tree.isKind(.module)) return;
    try checkDetachedMethods(ctx, tree);
    try checkUseNames(ctx);
    try ctx.ct.declare(ctx, tree);
    try sema.cteval.markCalls(ctx, tree);
    const order = try orderModuleConsts(ctx, tree);
    try foldModuleConsts(ctx, order);
    var tr: TypeResolver = .{ .ctx = ctx, .scope = module_scope };
    for (ir.Module.decls(tree)) |decl| {
        if ((if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl).isKind(.errors)) tr.declares_errors = true;
    }
    // Each plain enum has its variants first: a compile-time parameter's
    // type and an object's `none` ask for a plain enum, wherever the enum
    // is declared.
    for (ir.Module.decls(tree)) |decl| {
        const d = rig.unpub(decl);
        if (sema.cteval.isBareEnum(d)) try resolveVariantsEarly(ctx, d);
    }
    // A union of error sets is resolved next, so any type that names it
    // (a task's `Task[T!L]`) sees the sets it joins, wherever it is
    // declared.
    for (ir.Module.decls(tree)) |decl| {
        if (rig.unpub(decl).isKind(.error_join)) try tr.resolveDecl(decl);
    }
    // The APIs, then the additions, whose conformances `sema.provides`
    // reads wherever a bound is checked.
    for (ir.Module.decls(tree)) |decl| if (rig.unpub(decl).isKind(.api)) try tr.resolveDecl(decl);
    try resolveAssocBounds(ctx);
    for (ir.Module.decls(tree)) |decl| if (rig.unpub(decl).isKind(.api_add)) {
        if (decl.isKind(.@"pub")) try ctx.errAt(decl, "an addition takes no `pub`: its methods belong to its API, which says who may call them", .{});
        try tr.resolveDecl(rig.unpub(decl));
    };
    for (ir.Module.decls(tree)) |decl| {
        if (rig.unpub(decl).isKind(.error_join) or rig.unpub(decl).isKind(.api) or rig.unpub(decl).isKind(.api_add)) continue;
        // A compile-time function is resolved with the constants
        // (`ensureCtFun`), and so are the variants of a plain enum, whose
        // methods are resolved here.
        if (rig.isCtFun(decl)) {
            if (ctx.symbolOf(ir.Fun.name(rig.unpub(decl)))) |id| _ = try ensureCtFun(ctx, id);
            continue;
        }
        const d = rig.unpub(decl);
        tr.part = if (d == .list and ctx.ct.early.contains(d.list.id)) .rest else .all;
        try tr.resolveDecl(decl);
    }
    try impliedFixpoint(ctx);
    try fillGroupDefaults(ctx);
    // An addition's value parameter (`add Ring[T, n]`) has the type of the
    // type's, which a type of this module resolves only now.
    for (ctx.conformances.items) |conf| {
        if (conf.kind != .add) continue;
        const pn = switch (ctx.types.get(conf.ty)) {
            .parameterized_nominal => |pn| pn,
            else => continue,
        };
        const tparams = sema.symbolAt(ctx, pn.sym).type_params orelse continue;
        for (pn.args, 0..) |arg, i| switch (ctx.types.get(arg)) {
            .ct_param => |p| if (i < tparams.len) {
                ctx.symbols.items[ctx.localSym(p)].ty = sema.homeOf(ctx, pn.sym).symbols.items[tparams[i]].ty;
            },
            else => {},
        };
    }
}

/// Each group field's default (`sema.GroupParam`), once every type is
/// resolved: the field's own, in the source of the module that declares
/// its type, filled at a call that leaves the field out, as a parameter's
/// default is. A field without one is a required name-only argument.
pub fn fillGroupDefaults(ctx: *SemContext) Error!void {
    if (ctx.group_params.count() == 0) return;
    for (ctx.symbols.items) |*sym| {
        if (sym.kind == .function and sym.flags.has_groups) try fillGroupFields(ctx, ctx.group_params.get(sym.decl_pos), sym.param_names, &sym.param_defaults);
        if (sym.kind != .nominal_type and sym.kind != .generic_type) continue;
        const fields = sym.fields orelse continue;
        for (@constCast(fields)) |*f| if (f.is_method and f.has_groups) try fillGroupFields(ctx, ctx.group_params.get(f.decl_pos), f.param_names, &f.param_defaults);
    }
}

fn fillGroupFields(ctx: *SemContext, groups_in: ?[]?sema.GroupParam, names_in: ?[]const []const u8, defaults: *?[]const ?Sexp) Error!void {
    const groups = groups_in orelse return;
    const names = names_in orelse return;
    const out = try ctx.arena.allocator().alloc(?Sexp, groups.len);
    if (defaults.*) |d| @memcpy(out, d[0..out.len]) else @memset(out, null);
    for (groups, 0..) |*slot, i| {
        if (slot.* == null) continue;
        const g = &slot.*.?;
        if (g.whole or i >= names.len) continue;
        const found: ?struct { fields: []const Field, source: []const u8 } = switch (ctx.types.get(g.ty)) {
            .nominal => |r| if (ctx.owns(r)) .{ .fields = ctx.symbols.items[r.sym].fields orelse &.{}, .source = ctx.source } else if (ctx.foreign_semas.get(r.module_id)) |fc| .{ .fields = fc.symbols.items[r.sym].fields orelse &.{}, .source = fc.source } else null,
            else => null,
        };
        const at = found orelse continue;
        for (at.fields) |f| {
            if (f.is_method or f.is_variant or !std.mem.eql(u8, f.name, names[i])) continue;
            g.default = f.default;
            g.source = at.source;
            out[i] = f.default;
        }
    }
    defaults.* = out;
}

/// The bounds each signature implies (`TypeResolver.implyBounds`), once
/// every declaration is resolved: a parameter named where another
/// declaration's parameter has bounds its own signature implies gets
/// them too (`Index[K]`, whose field names `Map[K, Int]`), however the
/// declarations are ordered.
fn impliedFixpoint(ctx: *SemContext) Error!void {
    var changed = true;
    while (changed) {
        changed = false;
        for (ctx.implications.items) |imp| {
            const home = sema.homeOf(ctx, imp.generic);
            const tparams = home.symbols.items[imp.generic.sym].type_params orelse continue;
            const from = home.symbols.items[tparams[imp.index]];
            const sym = &ctx.symbols.items[imp.param];
            const more = from.apis.unionWith(from.implied);
            if (more.differenceWith(sym.implied).count() == 0) continue;
            sym.implied.setUnion(more);
            changed = true;
        }
    }
}

/// Each bound written on an associated type (`[S: Source, S.Item: Ord]`)
/// given to it, once the APIs that declare associated types are known.
/// It names built-in APIs: an API of a program's own would need a witness
/// of the associated type, which no declaration takes yet.
fn resolveAssocBounds(ctx: *SemContext) Error!void {
    for (ctx.assoc_bound_decls.items) |d| {
        const src = ctx.source;
        const owner = identAt(src, ir.get(d.node, .owner)) orelse continue;
        const name = identAt(src, ir.get(d.node, .name)) orelse continue;
        const base = ctx.symbols.items[d.param];
        const api = switch (try sema.assocApiOf(ctx, d.param, name)) {
            .one => |api| api,
            .ambiguous => {
                try sema.reportTwoAssoc(ctx, d.node, owner, d.param, name);
                continue;
            },
            .none => {
                try ctx.errAt(d.node, "`{s}` has no associated type `{s}`: its bounds{s}{s} declare none; `Iter` gives `Item`, and an API gives what it declares with `type {s}`", .{ owner, name, if (sema.hasBounds(base)) ", " else "", if (sema.hasBounds(base)) try sema.formatBounds(ctx, ctx.arena.allocator(), base, null) else "", name });
                continue;
            },
        };
        const assoc = try sema.assocParam(ctx, d.param, api, name);
        for (ir.get(d.node, .apis).items()) |leaf| {
            const text = diag.textOf(src, ctx.span(leaf));
            switch (try apiNamed(ctx, sema.module_scope, leaf)) {
                .builtin => |b| {
                    if (ctx.symbols.items[assoc].apis.contains(b)) try ctx.errAt(leaf, "`{s}` is named twice in the bounds of `{s}.{s}`", .{ text, owner, name });
                    ctx.symbols.items[assoc].apis.insert(b);
                },
                .user => try ctx.errAt(leaf, "a bound by an API of a program's own on an associated type, `{s}.{s}: {s}`, is not built yet: bound it by the built-in APIs, `Ord`, `Print`, ...", .{ owner, name, text }),
                .reported => {},
                .none => try ctx.errAt(leaf, "`{s}` names no API; a bound is an API the program declares with `api`, or `Copy`, `Clone`, `Owned`, `Sends`, `Syncs`, `Eq`, `Hash`, `Ord`, `Print`, `Num`, `Integer`, `Signed`, or `Iter`", .{text}),
            }
        }
    }
}

/// Resolve the variants of plain enum `decl` (an `enum` none of whose
/// variants has a payload), with their values, ahead of the other
/// declarations, once: a constant's compile-time function may use them
/// before any declaration is resolved, and a signature or an object's
/// `none` before the enum's own. Its methods, which may name any type,
/// are resolved in order (`TypeResolver.part`).
fn resolveVariantsEarly(ctx: *SemContext, decl: Sexp) Error!void {
    const gop = try ctx.ct.early.getOrPut(ctx.allocator, decl.list.id);
    if (gop.found_existing) return;
    var tr: TypeResolver = .{ .ctx = ctx, .scope = sema.module_scope, .part = .variants };
    try tr.resolveDecl(decl);
}

/// Resolve the signature of compile-time function `id` of this module
/// (`cteval.CtFun`), once, with the plain enums its declaration names
/// before it. False when it has none: a rejected type, or a signature
/// that needs its own value.
pub fn ensureCtSig(ctx: *SemContext, id: SymbolId) Error!bool {
    const f = ctx.ct.funs.getPtr(id) orelse return false;
    switch (f.sig) {
        .done => return f.sig_ok,
        .open => {
            try ctx.errAt(ir.Fun.name(rig.unpub(f.decl)), "the signature of compile-time function `{s}` needs its own value", .{ctx.symbols.items[id].name});
            return false;
        },
        .new => {},
    }
    f.sig = .open;
    const decl = f.decl;
    const def = rig.unpub(decl);
    const mark = ctx.diagnostics.items.len;
    // A signature may name any type, so it is resolved outside the window
    // of a body checked early (`sema.beginEarlyContents`).
    const window = ctx.ct.window_open;
    if (window) try sema.endEarlyContents(ctx);
    try resolveEnumsNamed(ctx, def);
    var tr: TypeResolver = .{ .ctx = ctx, .scope = sema.module_scope };
    const fn_ty = try tr.resolveFunction(def, sema.symbol_invalid);
    if (!diag.hasErrorsIn(ctx.diagnostics.items[mark..])) try sema.cteval.checkSignature(ctx, def, fn_ty);
    if (window) _ = try sema.beginEarlyContents(ctx);
    const g = ctx.ct.funs.getPtr(id).?;
    g.sig = .done;
    g.sig_ok = !diag.hasErrorsIn(ctx.diagnostics.items[mark..]);
    return g.sig_ok;
}

/// Check compile-time function `id` of this module, once: its signature,
/// its body as any body is typed, and then against what runs at compile
/// time (`cteval.checkBody`). False when it cannot be run.
pub fn ensureCtFun(ctx: *SemContext, id: SymbolId) Error!bool {
    const f = ctx.ct.funs.getPtr(id) orelse return false;
    switch (f.body) {
        .done => return f.ok,
        .open => {
            try ctx.errAt(ir.Fun.name(rig.unpub(f.decl)), "compile-time function `{s}` needs its own value while it is checked", .{ctx.symbols.items[id].name});
            return false;
        },
        .new => {},
    }
    f.body = .open;
    const decl = f.decl;
    const def = rig.unpub(decl);
    const mark = ctx.diagnostics.items.len;
    var ok = try ensureCtSig(ctx, id);
    if (ok) ok = try sema.cteval.checkNames(ctx, def);
    if (ok) {
        const early = try sema.beginEarlyContents(ctx);
        try typecheck.checkCtFun(ctx, decl);
        if (early) try sema.endEarlyContents(ctx);
        ok = !diag.hasErrorsIn(ctx.diagnostics.items[mark..]);
    }
    if (ok) {
        try sema.cteval.checkBody(ctx, def);
        ok = !diag.hasErrorsIn(ctx.diagnostics.items[mark..]);
    }
    const g = ctx.ct.funs.getPtr(id).?;
    g.body = .done;
    g.ok = ok;
    return ok;
}

/// Resolve the variants of each plain enum of this module that `node`
/// names (`resolveVariantsEarly`): one a compile-time function names is
/// ordered before it, unless the function is checked out of order, for a
/// call another compile-time function's body makes.
fn resolveEnumsNamed(ctx: *SemContext, node: Sexp) Error!void {
    switch (node) {
        .src => {
            const name = identAt(ctx.source, node) orelse return;
            var id = ctx.lookupInScopeOnly(sema.module_scope, name) orelse return;
            // Through type aliases, as the signature resolves them.
            var hops: u32 = 0;
            while (ctx.symbols.items[id].kind == .type_alias and hops < 64) : (hops += 1) {
                const target = ctx.alias_targets.get(id) orelse return;
                if (target != .src) return resolveEnumsNamed(ctx, target);
                id = ctx.lookupInScopeOnly(sema.module_scope, identAt(ctx.source, target) orelse return) orelse return;
            }
            if (ctx.symbols.items[id].kind != .nominal_type and ctx.symbols.items[id].kind != .generic_type) return;
            try resolveVariantsEarly(ctx, sema.cteval.plainEnumDecl(ctx, id) orelse return);
        },
        .list => for (node.items()) |c| try resolveEnumsNamed(ctx, c),
        else => {},
    }
}

/// A `use` may not bind the name of a declaration of its module, which
/// its file sees too.
fn checkUseNames(ctx: *SemContext) Error!void {
    for (ctx.file_uses.items) |u| {
        const sym = ctx.symbols.items[u.sym];
        const decl = ctx.lookupInScopeOnly(sema.module_scope, sym.name) orelse continue;
        const d = ctx.symbols.items[decl];
        if (d.decl_pos == sema.builtin_decl_pos) continue;
        try ctx.err(sym.decl_pos, "`{s}` is a declaration of this module; import the module under another name: `use ... as other`", .{sym.name});
        try ctx.note(d.decl_pos, "`{s}` declared here", .{sym.name});
    }
}

/// The entry of parameter `name` in the brackets that open at `open`, as
/// written (`T: Copy`); null where they have none, or are not brackets.
fn bracketEntry(src: []const u8, open: usize, name: []const u8) ?[]const u8 {
    if (open >= src.len or src[open] != '[') return null;
    var i = open + 1;
    while (i < src.len) {
        while (i < src.len and src[i] == ' ') i += 1;
        const word = for (src[i..], i..) |c, j| {
            if (!std.ascii.isAlphanumeric(c) and c != '_') break src[i..j];
        } else return null;
        const end = sema.boundsEntryEnd(src, @intCast(i), word) orelse return null;
        if (std.mem.eql(u8, word, name)) return src[i..end];
        i = std.mem.findScalarPos(u8, src, end, ',') orelse return null;
        if (std.mem.trim(u8, src[end..i], " \t").len > 0) return null;
        i += 1;
    }
    return null;
}

/// Why each method declared outside a body names no type it can join
/// (`Parser.attachMethods` attached every one that does): a method is a
/// member of an `obj` or `enum` of its own module, named with the
/// type's parameters as its declaration names them.
fn checkDetachedMethods(ctx: *SemContext, tree: Sexp) Error!void {
    const p = ctx.parser orelse return;
    const src = ctx.source;
    for (p.detached.items) |decl| {
        const def = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
        const owner = ir.get(def, .owner);
        const name = identAt(src, ir.get(def, .name)) orelse "";
        const kw = if (def.isKind(.sub)) "sub" else "fun";
        if (owner.isKind(.member)) {
            const shown = diag.textOf(src, p.span(owner));
            const module = identAt(src, ir.Member.object(owner)) orelse shown;
            try ctx.errAt(owner, "methods of `{s}` are declared in module `{s}`, which declares the type", .{ shown, module });
            continue;
        }
        const tname = identAt(src, owner) orelse continue;
        const id = ctx.lookupInScopeOnly(sema.module_scope, tname);
        const sym = if (id) |i| ctx.symbols.items[i] else null;
        if (sym != null and sym.?.kind == .type_alias) {
            const target = ctx.alias_targets.get(id.?).?;
            const shown = diag.textOf(src, p.span(target));
            const plain = target == .src and declaredType(src, tree, shown) != null;
            if (plain) {
                try ctx.errAt(owner, "`{s}` is an alias of `{s}`; declare the method as `{s} {s}.{s}`", .{ tname, shown, kw, shown, name });
            } else try ctx.errAt(owner, "`{s}` is an alias of `{s}`; a method is declared on an `obj` or `enum` of this module", .{ tname, shown });
            continue;
        }
        if ((sym != null and sym.?.decl_pos == sema.builtin_decl_pos) or isBuiltinTypeName(ctx, tname) or isNominalBuiltinName(tname)) {
            try ctx.errAt(owner, "`{s}` is a built-in type; a method is declared on a type of this module", .{tname});
            continue;
        }
        const ty = declaredType(src, tree, tname) orelse {
            try ctx.errAt(owner, "`{s}` names no type declared in this module", .{tname});
            continue;
        };
        if (ty.isKind(.errors)) {
            try ctx.errAt(owner, "`{s}` is an error set; a method is declared on an `obj` or `enum`", .{tname});
            continue;
        }
        // The type is this module's: the parameters are named otherwise.
        const keyword = if (ty.isKind(.@"enum") or ty.isKind(.generic_enum)) "enum" else "obj";
        const tparams = rig.Parser.tparamsOf(ty);
        if (tparams == .nil) {
            try ctx.errAt(owner, "write `{s} {s}.{s}`: `{s} {s}` takes no compile-time parameters", .{ kw, tname, name, keyword, tname });
            continue;
        }
        var names: std.ArrayList(u8) = .empty;
        // As written, each with the bounds the method gives it.
        var given: std.ArrayList(u8) = .empty;
        for (tparams.items(), 0..) |tp, i| {
            const pname = sema.paramName(src, tp) orelse "_";
            for ([_]*std.ArrayList(u8){ &names, &given }) |out| if (i > 0) try out.appendSlice(ctx.arena.allocator(), ", ");
            try names.appendSlice(ctx.arena.allocator(), pname);
            try given.appendSlice(ctx.arena.allocator(), bracketEntry(src, sema.srcPos(owner, 0) + tname.len, pname) orelse pname);
        }
        const params = names.items;
        try ctx.errAt(owner, "write `{s} {s}[{s}].{s}`: a method names its type's parameters as `{s} {s}[{s}]` declares them", .{ kw, tname, given.items, name, keyword, tname, params });
    }
}

/// The `obj`, `enum`, or error set this module declares as `name`.
fn declaredType(src: []const u8, tree: Sexp, name: []const u8) ?Sexp {
    for (ir.Module.decls(tree)) |decl| {
        const d = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
        switch (d.kind() orelse continue) {
            .@"struct", .@"enum", .errors, .generic_struct, .generic_enum => {},
            else => continue,
        }
        if (std.mem.eql(u8, identAt(src, ir.get(d, .name)) orelse "", name)) return d;
    }
    return null;
}

/// Order the module constants so that each comes after the constants
/// its value and its type name (`SemContext.const_order`): a constant
/// may name any constant of its module, wherever it is declared, and
/// one that depends on itself is rejected and left out. A module-level
/// binding that is no constant (`k += 1`) comes last, for the checker
/// to reject.
fn orderModuleConsts(ctx: *SemContext, tree: Sexp) Error![]const Sexp {
    const a = ctx.allocator;
    var consts: std.ArrayList(Sexp) = .empty;
    defer consts.deinit(a);
    var index: std.AutoHashMapUnmanaged(SymbolId, u32) = .empty;
    defer index.deinit(a);
    var rest: std.ArrayList(Sexp) = .empty;
    defer rest.deinit(a);
    // The compile-time functions are ordered with the constants: a
    // constant may call one, and one may read a constant
    // (`foldModuleConsts`).
    for (ir.Module.decls(tree)) |decl| {
        if (!rig.isCtFun(decl)) continue;
        const id = ctx.symbolOf(ir.Fun.name(rig.unpub(decl))) orelse continue;
        if (index.contains(id)) continue;
        try index.put(a, id, @intCast(consts.items.len));
        try consts.append(a, decl);
    }
    // So are the plain enums, whose variants a compile-time function may
    // use, and whose values may name constants (`resolveVariantsEarly`).
    if (ctx.ct.funs.count() > 0) for (ir.Module.decls(tree)) |decl| {
        const d = rig.unpub(decl);
        if (!d.isKind(.@"enum")) continue;
        const id = ctx.symbolOf(ir.get(d, .name)) orelse continue;
        if (index.contains(id) or sema.cteval.plainEnumDecl(ctx, id) == null) continue;
        try index.put(a, id, @intCast(consts.items.len));
        try consts.append(a, decl);
    };
    for (ir.Module.decls(tree)) |decl| {
        if (!rig.isModuleConst(decl)) continue;
        const set = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
        const target = ir.Set.target(set);
        const id = if (target == .src and rig.bindingKindOf(ir.Set.op(set)) == .fixed) ctx.symbolOf(target) else null;
        if (id == null or index.contains(id.?)) {
            try rest.append(a, decl);
            continue;
        }
        try index.put(a, id.?, @intCast(consts.items.len));
        try consts.append(a, decl);
    }
    // What each constant names: `deps[starts[i]..starts[i + 1]]`.
    var deps: std.ArrayList(u32) = .empty;
    defer deps.deinit(a);
    const starts = try a.alloc(u32, consts.items.len + 1);
    defer a.free(starts);
    for (consts.items, 0..) |decl, i| {
        starts[i] = @intCast(deps.items.len);
        const set = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
        if (set.isKind(.fun)) {
            try constNamesIn(ctx, set, &index, &deps);
            continue;
        }
        // An enum depends on what its variants' values name; its
        // methods feed no value.
        if (set.isKind(.@"enum")) {
            for (ir.rest(set, .members)) |m| if (m.isKind(.valued)) try constNamesIn(ctx, ir.Valued.value(m), &index, &deps);
            continue;
        }
        try constNamesIn(ctx, ir.Set.value(set), &index, &deps);
        try constNamesIn(ctx, ir.Set.type(set), &index, &deps);
    }
    starts[consts.items.len] = @intCast(deps.items.len);

    // Depth first, with an explicit stack, so a long chain fits.
    const State = enum(u2) { new, open, done };
    const state = try a.alloc(State, consts.items.len);
    defer a.free(state);
    @memset(state, .new);
    const cyclic = try a.alloc(bool, consts.items.len);
    defer a.free(cyclic);
    @memset(cyclic, false);
    const Frame = struct { i: u32, next: u32 };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(a);
    ctx.const_order.clearRetainingCapacity();
    var order: std.ArrayList(Sexp) = .empty;
    for (0..consts.items.len) |root| {
        if (state[root] != .new) continue;
        state[root] = .open;
        try stack.append(a, .{ .i = @intCast(root), .next = starts[root] });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            if (top.next < starts[top.i + 1]) {
                const j = deps.items[top.next];
                top.next += 1;
                switch (state[j]) {
                    .new => {
                        state[j] = .open;
                        try stack.append(a, .{ .i = j, .next = starts[j] });
                    },
                    .open => if (!cyclic[j] and cycleHasConst(consts.items, stack.items, j)) try reportConstCycle(ctx, consts.items, stack.items, j, cyclic),
                    .done => {},
                }
                continue;
            }
            const done = stack.pop().?;
            state[done.i] = .done;
            if (cyclic[done.i]) continue;
            try order.append(ctx.arena.allocator(), consts.items[done.i]);
            if (rig.isModuleConst(consts.items[done.i])) try ctx.const_order.append(a, consts.items[done.i]);
        }
    }
    try ctx.const_order.appendSlice(a, rest.items);
    return order.items;
}

/// Whether the cycle open on `stack` from `j` on holds a constant or an
/// enum: one of compile-time functions alone is recursion, which is
/// allowed.
fn cycleHasConst(consts: []const Sexp, stack: anytype, j: u32) bool {
    var from: usize = stack.len;
    while (from > 0 and stack[from - 1].i != j) from -= 1;
    from -|= 1;
    for (stack[from..]) |f| if (!rig.isCtFun(consts[f.i])) return true;
    return false;
}

/// Each constant of `index` that a name leaf in `node` names, appended
/// to `out`: a member's name, a keyword argument's, and an enum literal's
/// name no constant of this module.
fn constNamesIn(ctx: *const SemContext, node: Sexp, index: *const std.AutoHashMapUnmanaged(SymbolId, u32), out: *std.ArrayList(u32)) Error!void {
    switch (node) {
        .src => {
            const text = identAt(ctx.source, node) orelse return;
            var id = ctx.lookupInScopeOnly(sema.module_scope, text) orelse return;
            // A type alias names what its target names, through a chain
            // of aliases (one longer than this is a cycle, reported
            // elsewhere).
            var hops: u32 = 0;
            while (ctx.symbols.items[id].kind == .type_alias and hops < 64) : (hops += 1) {
                const target = ctx.alias_targets.get(id) orelse return;
                if (target != .src) return constNamesIn(ctx, target, index, out);
                id = ctx.lookupInScopeOnly(sema.module_scope, identAt(ctx.source, target) orelse return) orelse return;
            }
            if (index.get(id)) |i| try out.append(ctx.allocator, i);
        },
        .list => switch (node.kind() orelse {
            // A group: a function's parameters.
            for (node.items()) |c| try constNamesIn(ctx, c, index, out);
            return;
        }) {
            .member => try constNamesIn(ctx, ir.Member.object(node), index, out),
            .kwarg => try constNamesIn(ctx, ir.Kwarg.value(node), index, out),
            .enum_lit, .builtin => for (rig.children(node)[1..]) |c| try constNamesIn(ctx, c, index, out),
            .symbol => {},
            else => for (rig.children(node)) |c| try constNamesIn(ctx, c, index, out),
        },
        else => {},
    }
}

/// The constants open on `stack` from `j` on name each other in a
/// cycle back to `j`: reported once, at `j`'s value, and each left out.
/// The cycle is reported at its first constant, which may be a
/// compile-time function's way back to itself (`N` → `f` → `N`); its
/// compile-time functions are left in, to be reported where they need
/// the constants.
fn reportConstCycle(ctx: *SemContext, consts: []const Sexp, stack: anytype, j: u32, cyclic: []bool) Error!void {
    const a = ctx.arena.allocator();
    var from: usize = stack.len;
    while (from > 0 and stack[from - 1].i != j) from -= 1;
    from -|= 1;
    const cycle = stack[from..];
    var first: usize = 0;
    while (rig.isCtFun(consts[cycle[first].i])) first += 1;
    var path: std.ArrayList(u8) = .empty;
    for (0..cycle.len) |k| {
        const i = cycle[(first + k) % cycle.len].i;
        try path.print(a, "`{s}` → ", .{constName(ctx, consts[i])});
        if (!rig.isModuleConst(consts[i])) continue;
        cyclic[i] = true;
        const set = if (consts[i].isKind(.@"pub")) ir.Pub.decl(consts[i]) else consts[i];
        if (ctx.symbolOf(ir.Set.target(set))) |id| ctx.symbols.items[id].ty = ctx.types.invalid_id;
    }
    const c = cycle[first].i;
    try path.print(a, "`{s}`", .{constName(ctx, consts[c])});
    const d = rig.unpub(consts[c]);
    if (d.isKind(.@"enum")) {
        // The compile-time functions on the cycle are left unchecked and
        // fail quietly where they are called: what they would report
        // follows from the cycle.
        for (cycle) |f| if (rig.isCtFun(consts[f.i])) if (ctx.symbolOf(ir.Fun.name(rig.unpub(consts[f.i])))) |id| if (ctx.ct.funs.getPtr(id)) |fun| {
            fun.* = .{ .decl = fun.decl, .sig = .done, .body = .done };
        };
        try ctx.errAt(ir.get(d, .name), "enum `{s}` depends on itself ({s})", .{ constName(ctx, consts[c]), path.items });
        return;
    }
    try ctx.errAt(ir.Set.value(d), "constant `{s}` depends on itself ({s})", .{ constName(ctx, consts[c]), path.items });
}

/// The name a constant or a compile-time function declares.
fn constName(ctx: *const SemContext, decl: Sexp) []const u8 {
    const def = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
    if (def.isKind(.fun) or def.isKind(.@"enum")) return identAt(ctx.source, ir.get(def, .name)) orelse "_";
    return identAt(ctx.source, ir.Set.target(def)) orelse "_";
}

/// Fold each integer module constant once, in dependency order
/// (`orderModuleConsts`), into `const_ints`, so any type in the module
/// can name it. Its literals take its declared type (`Int` without
/// one), as a local constant's do; one that does not fold, or does not
/// fit its type, is left for the checker to report.
/// A compile-time function in `order` is checked there, before the
/// constants that call it (`ensureCtFun`).
fn foldModuleConsts(ctx: *SemContext, order: []const Sexp) Error!void {
    for (order) |decl| {
        const set = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
        if (set.isKind(.fun)) {
            if (ctx.symbolOf(ir.Fun.name(set))) |id| _ = try ensureCtFun(ctx, id);
            continue;
        }
        if (set.isKind(.@"enum")) {
            try resolveVariantsEarly(ctx, set);
            continue;
        }
        try foldModuleConst(ctx, set);
    }
}

/// Fold integer module constant `set` into `const_ints`
/// (`foldModuleConsts`).
fn foldModuleConst(ctx: *SemContext, set: Sexp) Error!void {
    const target = ir.Set.target(set);
    if (target != .src or rig.bindingKindOf(ir.Set.op(set)) != .fixed) return;
    const id = ctx.symbolOf(target) orelse return;
    // A constant whose value names one the target sets is set by the
    // target too, and has no value Rig knows.
    if (sema.perTargetLeaf(ctx, ir.Set.value(set)) != null) {
        ctx.symbols.items[id].flags.per_target = true;
        return;
    }
    // One whose value holds an embedded file's bytes holds them too.
    if (sema.embedLeaf(ctx, ir.Set.value(set)) != null) ctx.symbols.items[id].flags.embeds = true;
    const ty = ir.Set.type(set);
    const declared: ?sema.IntInfo = if (ty == .nil) null else declaredIntType(ctx, ty) orelse return;
    const names: ConstNames = .{ .ctx = ctx, .scope = sema.module_scope, .literal = declared orelse .{}, .eval = ctx };
    const t = switch (sema.cteval.foldInt(ctx, ir.Set.value(set), names)) {
        .value => |t| t,
        else => return,
    };
    const int = declared orelse t.int orelse sema.IntInfo{};
    if (t.int) |i| if (!std.meta.eql(i, int)) return;
    if (!sema.intInfoFits(int, t.v)) return;
    try ctx.putIn(.check, .const_ints, id, .{ .value = t.v, .int = int });
}

/// Fold again each module constant not folded yet, once typecheck has
/// rewritten one's value (`Checker.checkRewritten`): a byte literal
/// folds as the byte it is, and so does a constant that names it.
pub fn refoldModuleConsts(ctx: *SemContext) Error!void {
    for (ctx.const_order.items) |decl| {
        const set = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
        if (!set.isKind(.set)) continue;
        const id = ctx.symbolOf(ir.Set.target(set)) orelse continue;
        if (ctx.const_ints.contains(id)) continue;
        try foldModuleConst(ctx, set);
    }
}

/// The integer type a constant's annotation names, through aliases;
/// null for any other type.
fn declaredIntType(ctx: *const SemContext, node: Sexp) ?sema.IntInfo {
    const name = identAt(ctx.source, node) orelse return null;
    if (sema.intTypeNamed(name)) |i| return i;
    return sema.aliasIntType(ctx, ctx.lookupInScopeOnly(sema.module_scope, name) orelse return null);
}

/// The checks on declared types that need to know what every type holds
/// (`sema.computeContents`).
pub fn checkDeclarations(ctx: *SemContext) Error!void {
    // A bound an instance lacks is reported once, at the parameter to
    // write it on, and holds from there on as though written: the types
    // that name that one have it implied, and an instance that met the
    // bounds before is asked again. So a type that only names one that
    // lacks a bound is not told to write it, whichever stands first (one
    // that names the `Signal` itself is, where it stands first).
    var met: std.ArrayList(DeferredCheck.Asked) = .empty;
    defer met.deinit(ctx.allocator);
    var added = false;
    for (ctx.deferred_checks.items) |check| switch (check) {
        .bounds => |c| if (try meetsBounds(ctx, c)) try met.append(ctx.allocator, c) else {
            added = true;
        },
        else => try runCheck(ctx, check),
    };
    while (added) {
        added = false;
        var i: usize = 0;
        while (i < met.items.len) {
            if (try meetsBounds(ctx, met.items[i])) {
                i += 1;
                continue;
            }
            _ = met.orderedRemove(i);
            added = true;
        }
    }
    ctx.deferred_checks.clearAndFree(ctx.allocator);
}

/// Whether the instance `c` spells meets its bounds; one it lacks is
/// reported, and implied from then on by what names it (`impliedFixpoint`).
fn meetsBounds(ctx: *SemContext, c: DeferredCheck.Asked) Error!bool {
    const pn = ctx.types.get(c.ty).parameterized_nominal;
    if (sema.symbolAt(ctx, pn.sym).type_params == null) return true;
    const met = try sema.checkBounds(ctx, sema.paramRefs(ctx, pn.sym), pn.args, c.pos, .{ .type = c.ty });
    if (!met) try impliedFixpoint(ctx);
    return met;
}

/// A rule on a spelled type that depends on what other types hold.
pub const DeferredCheck = union(enum) {
    /// `[N]T` spelled at `at`, with `T` spelled at `node`; `ty` is the
    /// array type, when its size is still to be checked.
    array: struct { node: Sexp, elem: TypeId, at: Sexp, ty: ?TypeId },
    /// `List[T]`, `^T`, `Cell[T]`, or `Signal[T]` spelled at `pos`.
    builtin: struct { pos: u32, sym: SymbolId, args: []const TypeId },
    /// An instance of a generic type the program declares, spelled at
    /// `pos`: none of its fields or methods may stack two holdings.
    instance_stacking: struct { pos: u32, ty: TypeId },
    /// A generic instance spelled at `pos` inside a generic declaration
    /// while declarations are resolved: its arguments meet its bounds by
    /// the declaration's, or those of a method under bounds of its own,
    /// asked once every implied bound is known (`TypeResolver.instanceOf`).
    bounds: Asked,
    /// `*fun(...) -> R`, with the function type spelled at `node`.
    /// A type spelled at `node` that stands at `home`, where a value
    /// holding a Cell may not (`sema.misplaced`).
    cell_home: struct { node: Sexp, ty: TypeId, home: sema.Home },

    const Asked = struct { pos: u32, ty: TypeId };
};

fn runCheck(ctx: *SemContext, check: DeferredCheck) Error!void {
    switch (check) {
        .array => |c| {
            if (c.ty) |ty| if (!try sema.checkArrayBytes(ctx, ctx.startOf(c.at), ty)) return;
            // `[N]T` in a generic type: every instance must supply plain
            // data for the parameters the element holds.
            var held: std.ArrayList(SymbolId) = .empty;
            defer held.deinit(ctx.allocator);
            try sema.heldTypeVars(ctx, c.elem, &held, ctx.allocator);
            for (held.items) |param| {
                try ctx.add(.generic_requirements, .{ .param = param, .req = .no_cleanup, .pos = ctx.startOf(c.node), .op = "keeps in an array a value" });
            }
        },
        .builtin => |c| if (try builtinElementError(ctx, c.sym, c.args)) |msg| try ctx.err(c.pos, "{s}", .{msg}),
        .instance_stacking => |c| try sema.checkInstanceStacked(ctx, c.ty, c.pos),
        .bounds => |c| _ = try meetsBounds(ctx, c),
        .cell_home => |c| if (sema.misplaced(ctx, c.ty, c.home) == .cell) {
            const shown = try sema.formatType(ctx, c.ty);
            try ctx.errAt(c.node, sema.cell_misplaced, .{ shown, shown });
        },
    }
}

/// What `sema.cteval.foldInt` knows where a compile-time integer is declared
/// (in a type, a module constant, an enum value): the names visible from
/// `scope`, a constant binding's and a module constant's value, and
/// `module.NAME`, each with its type.
pub const ConstNames = struct {
    ctx: *const SemContext,
    scope: ScopeId,
    /// The generic type's parameters, which are not constants.
    type_params: []const SymbolId = &.{},
    /// The integer type arithmetic on literals alone takes: a module
    /// constant's declared type.
    literal: ?sema.IntInfo = null,
    /// The context a compile-time call is computed in (`ctCall`); null
    /// where none is.
    eval: ?*SemContext = null,

    pub fn symbol(self: ConstNames, e: Sexp) ?SymbolId {
        const text = identAt(self.ctx.source, e) orelse return null;
        for (self.type_params) |tp| if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, text)) return tp;
        return self.ctx.symbolOf(e) orelse self.ctx.lookupBefore(self.scope, text, e.src.pos);
    }

    pub fn name(self: ConstNames, e: Sexp) ?sema.cteval.TypedInt {
        const id = self.symbol(e) orelse return null;
        const sym = self.ctx.symbols.items[id];
        if (sym.kind != .local or !sym.flags.fixed) return null;
        const c = self.ctx.const_ints.get(id) orelse return null;
        return .{ .v = c.value, .int = c.int };
    }

    pub fn member(self: ConstNames, e: Sexp) ?sema.cteval.TypedInt {
        const obj = ir.Member.object(e);
        if (obj != .src) return null;
        const id = self.ctx.lookupAt(self.scope, identAt(self.ctx.source, obj) orelse return null, obj.src.pos) orelse return null;
        const f = self.ctx.foreignMemberAsWritten(id, identAt(self.ctx.source, ir.Member.name(e)) orelse return null) orelse return null;
        if (!f.ctx.symbols.items[f.id].flags.is_public) return null;
        const c = f.ctx.const_ints.get(f.id) orelse return null;
        return .{ .v = c.value, .int = c.int };
    }

    pub fn literalInt(self: ConstNames, _: Sexp) ?sema.IntInfo {
        return self.literal;
    }

    /// A compile-time call's integer value, computed here
    /// (`cteval.foldCall`): `cap[8]` in a type, a constant, or an enum
    /// value. Without a context to compute it in, the value the checker
    /// recorded for the call.
    pub fn ctCall(self: ConstNames, e: Sexp) sema.cteval.CtFold {
        const ctx = self.eval orelse return sema.cteval.recordedInt(self.ctx, e);
        return sema.cteval.foldCall(ctx, e, self) catch .failed;
    }

    /// A compile-time call's value, as `ctCall` finds it; null after a
    /// diagnostic.
    pub fn ctValue(self: ConstNames, e: Sexp) Error!?sema.cteval.CtVal {
        const ctx = self.eval orelse return if (sema.cteval.recorded(self.ctx, e)) |r| r.value else null;
        return switch (try sema.cteval.valueCall(ctx, e, self)) {
            .called => |c| c.value,
            .not_call, .failed => null,
        };
    }
};

/// "type" when a generic type's parameters are all types, and
/// "compile-time" when some are values.
pub fn argsNoun(home: *const SemContext, tparams: []const SymbolId) []const u8 {
    for (tparams) |tp| if (home.symbols.items[tp].kind == .param) return "compile-time";
    return "type";
}

/// A compile-time argument written as a value: an integer, or arithmetic.
fn isValueSpelling(source: []const u8, node: Sexp) bool {
    return switch (node) {
        .src => sema.isIntLiteralText(identAt(source, node) orelse ""),
        .list => switch (node.kind() orelse return false) {
            .neg, .@"+", .@"-", .@"*", .@"/", .@"%" => true,
            else => false,
        },
        else => false,
    };
}

/// The type of a literal other than an integer: `Float`, `Bool`, or
/// `?String`.
fn literalTypeName(text: []const u8) ?[]const u8 {
    if (sema.isFloatLiteralText(text)) return "Float";
    if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "false")) return "Bool";
    if (sema.isStringLiteralText(text)) return "?String";
    return null;
}

/// The article for a type's name: "an `Int`", "a `Float`".
pub fn an(name: []const u8) []const u8 {
    return if (name.len > 0 and std.mem.findScalar(u8, "AEIO", name[0]) != null) "an" else "a";
}

pub const TypeResolver = struct {
    ctx: *SemContext,
    scope: ScopeId,
    nominal: NominalContext = NominalContext.none,
    /// The module declares an error set, which its fallible Zig-backed
    /// functions fail with.
    declares_errors: bool = false,
    /// Which members of a plain enum `resolveNominal` resolves: all of
    /// them, its variants alone (ahead of the other declarations,
    /// `resolveVariantsEarly`), or the rest, once its variants are.
    part: enum { all, variants, rest } = .all,
    /// The type parameters of the declaration whose signature is being
    /// resolved: a function's own, or a generic type's while its fields
    /// are. A generic type named there with one of them as an argument
    /// gives it the built-in bounds of that argument's parameter
    /// (`implyBounds`).
    implying: []const SymbolId = &.{},
    /// Within an `extern zig` block of std, whose functions may be
    /// declared `-> Never`.
    in_zig_extern: bool = false,
    /// The method whose body the types are spelled in, when one a call
    /// reaches (`Checker.bodyRef`): a generic instance spelled there is
    /// made where the method is reached (`SemContext.addUse`).
    body: ?sema.FnRef = null,
    /// What the type being resolved is spelled for, which an array of
    /// length `_` names when it has no value to take its length from.
    place: enum { other, parameter, field, result } = .other,

    /// The type a type name not found here was likely meant as: a
    /// built-in one written in lower case (`i32`, `string`), or a type
    /// it is a typo of.
    fn typeHint(self: *TypeResolver, name: []const u8, pos: u32) Error!sema.Hint {
        const a = self.ctx.arena.allocator();
        if (try sema.typeNameHint(self.ctx, name)) |hint| return hint;
        if (name.len > 0 and std.ascii.isLower(name[0])) {
            const upper = try a.dupe(u8, name);
            upper[0] = std.ascii.toUpper(upper[0]);
            if (std.mem.eql(u8, name, "str") or std.mem.eql(u8, name, "string")) return .{ .says = "; Rig's text is a `String` (owned), and `?String` is its read view" };
            if (isBuiltinTypeName(self.ctx, upper)) return .{ .says = try a.print("; Rig's types are capitalized: `{s}`", .{upper}) };
        }
        var s: sema.Suggest = .{ .name = name };
        self.ctx.offerVisible(&s, self.scope, pos, struct {
            fn keep(sym: sema.Symbol) bool {
                return switch (sym.kind) {
                    .nominal_type, .generic_type, .type_alias => true,
                    else => false,
                };
            }
        }.keep);
        for (self.nominal.type_params) |tp| s.offer(self.ctx.symbols.items[tp].name);
        for (primitive_type_names) |p| s.offer(p);
        return .{ .says = try s.hint(a) };
    }

    fn resolveDecl(self: *TypeResolver, sexp: Sexp) Error!void {
        switch (sexp.kind() orelse return) {
            .@"pub" => try self.resolveDecl(ir.Pub.decl(sexp)),
            .fun, .sub => _ = try self.resolveFunction(sexp, sema.symbol_invalid),
            .type => {
                const id = self.ctx.symbolOf(ir.Type.name(sexp)) orelse return;
                _ = try self.resolveAlias(id);
            },
            .@"extern" => {
                const name = ir.Extern.name(sexp);
                const ty = try self.resolveType(ir.Extern.type(sexp));
                const id = self.ctx.symbolOf(name) orelse return;
                const text = identAt(self.ctx.source, name) orelse "extern";
                if (self.ctx.types.get(ty) == .function) {
                    try self.ctx.errAt(name, "a C function is declared with `extern fun {s}(...)` or `extern sub {s}(...)`; `extern name: T` is for C data", .{ text, text });
                    self.ctx.symbols.items[id].ty = self.ctx.types.invalid_id;
                    return;
                }
                self.ctx.symbols.items[id].ty = ty;
                if (!self.isCAbiType(ty)) {
                    try self.ctx.errAt(name, "`extern` variable `{s}` cannot have type `{s}`; only integers, floats, and Bool cross the C boundary", .{ text, try sema.formatType(self.ctx, ty) });
                }
            },
            .extern_fun, .extern_sub => try self.resolveExternFun(sexp),
            .zig_extern => for (ir.ZigExtern.decls(sexp)) |d| {
                self.in_zig_extern = self.ctx.is_std;
                defer self.in_zig_extern = false;
                try self.resolveDecl(d);
                const decl = if (d.isKind(.@"pub")) ir.Pub.decl(d) else d;
                if (!decl.isKind(.zig_const)) try self.checkZigBacked(decl);
            },
            .zig_const => {
                const name = ir.ZigConst.name(sexp);
                const id = self.ctx.symbolOf(name) orelse return;
                const ty = try self.resolveType(ir.ZigConst.type(sexp));
                self.ctx.symbols.items[id].ty = ty;
                // Zig gives it a value of a type both sides spell alike.
                const plain = switch (self.ctx.types.get(ty)) {
                    .bool, .int => true,
                    .nominal => |r| sema.isBuiltinEnum(self.ctx, r),
                    else => false,
                };
                if (!plain and !self.isPoison(ty)) {
                    try self.ctx.errAt(ir.ZigConst.type(sexp), "a Zig-backed constant is a `Bool`, an integer, or a built-in enum, not `{s}`", .{try sema.formatType(self.ctx, ty)});
                    self.ctx.symbols.items[id].ty = self.ctx.types.invalid_id;
                }
            },
            .@"struct", .@"enum", .errors, .generic_struct, .generic_enum => try self.resolveNominal(sexp),
            .error_join => try self.resolveErrorJoin(sexp),
            .api => try self.resolveApi(sexp),
            .api_add => try self.resolveAdd(sexp),
            else => {},
        }
    }

    /// An API's methods, each a `Field` of the API's symbol, with `Self`
    /// its hidden type parameter: `?@` is a `?Self`. A method with a body
    /// is a default (`Field.is_default`).
    fn resolveApi(self: *TypeResolver, node: Sexp) Error!void {
        const id = self.ctx.symbolOf(ir.Api.name(node)) orelse return;
        const sym = self.ctx.symbols.items[id];
        const params = sym.type_params orelse return;
        const prev = self.nominal;
        // Its methods name its associated types bare, `Item`, as a type's
        // methods name its parameters.
        self.nominal = .{ .sym = id, .self_type = try self.ctx.intern(.{ .type_var = self.ctx.ref(params[0]) }), .type_params = params[1..] };
        defer self.nominal = prev;
        var fields: std.ArrayList(Field) = .empty;
        defer fields.deinit(self.ctx.allocator);
        try self.resolveApiMethods(node, sym.name, .api, &fields);
        self.ctx.symbols.items[id].fields = try self.ctx.arena.allocator().dupe(Field, fields.items);
    }

    /// The methods of an API or an addition (`owner`): each a method
    /// taking self first, no other member, none `pub`.
    fn resolveApiMethods(self: *TypeResolver, node: Sexp, owner: []const u8, comptime of: enum { api, add }, fields: *std.ArrayList(Field)) Error!void {
        var names: std.StringHashMapUnmanaged(u32) = .empty;
        defer names.deinit(self.ctx.allocator);
        for (ir.rest(node, .members)) |m| {
            if (isPubMember(node, m)) switch (of) {
                .api => try self.ctx.errAt(m, "an API's methods take no `pub`: they are as public as the API (`pub api {s}`)", .{owner}),
                .add => try self.ctx.errAt(m, "an addition's methods take no `pub`: they belong to its API, which says who may call them", .{}),
            };
            switch (m.kind() orelse .variant) {
                .fun, .sub => {},
                // An associated type is a parameter of the API (`declareApi`).
                .api_type => continue,
                else => {
                    try self.ctx.errAt(m, switch (of) {
                        .api => "an API declares methods only: no fields, variants, or `drop`",
                        .add => "an addition declares methods only: no fields, variants, or `drop`",
                    }, .{});
                    continue;
                },
            }
            const name = ir.get(m, .name);
            const mname = identAt(self.ctx.source, name) orelse continue;
            if (try self.checkDuplicateMember(&names, mname, name.src.pos, owner)) continue;
            try self.checkDropName(m, switch (of) {
                .api => "an API",
                .add => "an addition",
            });
            // Its signature is made where the method is reached, as a
            // type's method's is (`resolveFunction`).
            const prev_body = self.body;
            self.body = .{ .module = self.ctx.module_id, .pos = name.src.pos };
            const fn_ty = try self.resolveFunction(m, sema.symbol_invalid);
            self.body = prev_body;
            const params = ir.get(m, .params);
            if (of == .api and self.ctx.declaredNever(name.src.pos)) {
                try self.ctx.errAt(rig.returnType(m), "a call through an API may return, so an API asks for a `sub`: write `sub {s}(...)`, which a type's own method declared `-> Never` gives", .{mname});
                continue;
            }
            const self_mode: SelfMode = if (params.items().len > 0 and self.isSelfParam(params.items()[0])) self.classifySelf(fn_ty) else .none;
            if (self_mode == .none) {
                try self.ctx.err(name.src.pos, "`{s}.{s}` takes no self: an API's method takes self first, `fun {s}(?@)`", .{ owner, mname, mname });
                continue;
            }
            try fields.append(self.ctx.allocator, .{
                .name = mname,
                .ty = fn_ty,
                .decl_pos = name.src.pos,
                .is_method = true,
                .self_mode = self_mode,
                .is_default = of == .api and ir.get(m, .body) != .nil,
            });
            try self.methodParams(&fields.items[fields.items.len - 1], params);
        }
    }

    /// `add Int: Shape`: the type it names (a named type, never a view,
    /// handle, optional, array, slice, or function type), its own type
    /// parameters (`add Wrap[T: Shape]`), the APIs (each a program's own),
    /// and its methods, with `Self` and `@` the type. Each API becomes a
    /// `sema.Conformance`, checked with the module (`checkApis`).
    fn resolveAdd(self: *TypeResolver, node: Sexp) Error!void {
        const prev_scope = self.scope;
        defer self.scope = prev_scope;
        if (self.ctx.scopeOf(node)) |sc| self.scope = sc;
        const pos = self.ctx.startOf(node);
        const tnode = ir.ApiAdd.type(node);
        var params: std.ArrayList(SymbolId) = .empty;
        defer params.deinit(self.ctx.allocator);
        const ty = (try self.addedType(node, tnode, &params)) orelse return;
        var apis: std.ArrayList(sema.ApiRef) = .empty;
        defer apis.deinit(self.ctx.allocator);
        for (ir.ApiAdd.apis(node).items()) |leaf| {
            const text = diag.textOf(self.ctx.source, self.ctx.span(leaf));
            switch (try apiNamed(self.ctx, self.scope, leaf)) {
                .user => |ref| if (!containsRef(apis.items, ref)) try apis.append(self.ctx.allocator, ref),
                .builtin => try self.ctx.errAt(leaf, "`{s}` is a built-in API: `add` names APIs the program declares with `api`, and a type gives a built-in one a meaning of its own on its header", .{text}),
                .reported => {},
                .none => try self.ctx.errAt(leaf, "`{s}` names no API; `add` names APIs the program declares with `api`: `add Int: Shape`", .{text}),
            }
        }
        const prev = self.nominal;
        // `Self` and `@` name the type; the context's symbol is one of
        // its own, standing for the addition.
        const owner = try self.ctx.addSymbol(.{ .name = "Self", .kind = .type_alias, .ty = ty, .decl_pos = pos, .scope = sema.scope_invalid });
        self.nominal = .{ .sym = owner, .self_type = ty, .type_params = &.{} };
        defer self.nominal = prev;
        var fields: std.ArrayList(Field) = .empty;
        defer fields.deinit(self.ctx.allocator);
        try self.resolveApiMethods(node, try std.fmt.allocPrint(self.ctx.arena.allocator(), "add {s}", .{diag.textOf(self.ctx.source, self.ctx.span(tnode))}), .add, &fields);
        const methods = try self.ctx.arena.allocator().dupe(Field, fields.items);
        const own = try self.ctx.arena.allocator().dupe(SymbolId, params.items);
        for (apis.items) |api| try self.ctx.conformances.append(self.ctx.allocator, .{
            .api = api,
            .ty = ty,
            .module_id = self.ctx.module_id,
            .pos = pos,
            .kind = .add,
            .params = own,
            .methods = methods,
            .self_sym = owner,
        });
    }

    /// The type `add` names (`tnode`), with its own type parameters
    /// (`params`), or null after a diagnostic.
    fn addedType(self: *TypeResolver, node: Sexp, tnode: Sexp, params: *std.ArrayList(SymbolId)) Error!?TypeId {
        const text = diag.textOf(self.ctx.source, self.ctx.span(tnode));
        const apis_text = diag.textOf(self.ctx.source, self.ctx.span(ir.ApiAdd.apis(node)));
        const what: ?[]const u8 = switch (tnode.kind() orelse .member) {
            .read_view, .write_view => "a view",
            .optional => "an optional",
            .shared, .weak => "a handle",
            .boxed => "a box",
            .slice => "a slice",
            .array_type => "an array",
            .fun_type => "a function type",
            .error_union, .results_type => "a function's result",
            else => null,
        };
        if (what) |w| {
            const inner = innerNamed(tnode);
            // `add *Actor[T]`: no addition reaches an actor, through its
            // handle or its value.
            if (inner != null and try self.namesActor(inner.?)) {
                try self.ctx.errAt(tnode, sema.actor_added, .{text});
                return null;
            }
            if (inner) |n| {
                try self.ctx.errAt(tnode, "`add` names a type, and `{s}` is {s}: write `add {s}: {s}`", .{ text, w, diag.textOf(self.ctx.source, self.ctx.span(n)), apis_text });
            } else try self.ctx.errAt(tnode, "`add` names a type, and `{s}` is {s}", .{ text, w });
            return null;
        }
        if (!tnode.isKind(.generic_inst)) {
            const ty = try self.resolveType(tnode);
            if (self.isPoison(ty)) return null;
            // `type A = Actor[C]` then `add A: G`.
            if (sema.actorValue(self.ctx, ty) != null) {
                try self.ctx.errAt(tnode, sema.actor_added, .{try sema.formatType(self.ctx, ty)});
                return null;
            }
            return ty;
        }
        // `add Wrap[T: Shape]`: the generic type at the addition's own
        // parameters, one for each of the type's.
        const callee = ir.GenericInst.name(tnode);
        const gref: SymbolRef = if (callee.isKind(.member))
            (try self.qualifiedGeneric(callee)) orelse return null
        else blk: {
            const name = identAt(self.ctx.source, callee) orelse return null;
            const id = self.ctx.lookup(self.scope, name) orelse {
                const hint = try self.typeHint(name, srcPos(callee, 0));
                try self.ctx.errAtFix(callee, hint.row, "use of unbound type `{s}`{s}", .{ name, hint.says });
                return null;
            };
            if (self.ctx.symbols.items[id].kind != .generic_type) {
                try self.ctx.errAt(callee, "`{s}` is not a generic type; it takes no type arguments: `add {s}: {s}`", .{ name, name, apis_text });
                return null;
            }
            break :blk self.ctx.ref(id);
        };
        const ghome = sema.homeOf(self.ctx, gref);
        // An actor's value stands only behind its handle, whose methods
        // are messages (`sema.actorMisplaced`): no value of `Actor[T]`
        // is viewed as an API object, so an addition to it, for every
        // `T` or for one, could never take effect.
        if (gref == self.ctx.builtins.actor) {
            try self.ctx.errAt(tnode, sema.actor_added, .{text});
            return null;
        }
        const tparams = ghome.symbols.items[gref.sym].type_params orelse &.{};
        const args = ir.GenericInst.args(tnode);
        var tys: std.ArrayList(TypeId) = .empty;
        defer tys.deinit(self.ctx.allocator);
        for (args, 0..) |arg, i| {
            const leaf = if (arg.isKind(.kwarg)) ir.Kwarg.name(arg) else arg;
            const pid = self.ctx.symbolOf(leaf);
            // A value parameter of the type (`Slot[n]`, `Table[T, n]`) is
            // one of the addition's, `n`, of the type's parameter's type.
            const value = i < tparams.len and ghome.symbols.items[tparams[i]].kind == .param;
            if (value and pid != null and self.ctx.symbols.items[pid.?].kind == .param and self.ctx.symbols.items[pid.?].flags.comptime_known and !arg.isKind(.kwarg)) {
                self.ctx.symbols.items[pid.?].ty = ghome.symbols.items[tparams[i]].ty;
                try params.append(self.ctx.allocator, pid.?);
                try tys.append(self.ctx.allocator, try self.ctx.intern(.{ .ct_param = self.ctx.ref(pid.?) }));
                continue;
            }
            if (pid == null or value or self.ctx.symbols.items[pid.?].kind != .generic_param) {
                var names: std.ArrayList(u8) = .empty;
                for (tparams, 0..) |tp, j| {
                    if (j > 0) try names.appendSlice(self.ctx.arena.allocator(), ", ");
                    try names.appendSlice(self.ctx.arena.allocator(), ghome.symbols.items[tp].name);
                }
                try self.ctx.errAt(arg, "an addition covers every instance of its type: name each of its compile-time parameters, `add {s}[{s}]: {s}`", .{ diag.textOf(self.ctx.source, self.ctx.span(callee)), names.items, apis_text });
                return null;
            }
            try params.append(self.ctx.allocator, pid.?);
            try tys.append(self.ctx.allocator, try self.ctx.intern(.{ .type_var = self.ctx.ref(pid.?) }));
        }
        if (args.len != tparams.len) {
            try self.ctx.errAt(tnode, "`{s}` takes {d} compile-time parameter{s}, and `add` names {d}", .{ diag.textOf(self.ctx.source, self.ctx.span(callee)), tparams.len, if (tparams.len == 1) "" else "s", args.len });
            return null;
        }
        // `Slot[n]` is a number below `n`, a type of its own kind.
        if (gref == self.ctx.builtins.slot) return try self.ctx.intern(.{ .slot = tys.items[0] });
        return try self.ctx.internCopy(.{ .parameterized_nominal = .{ .sym = gref, .args = tys.items } });
    }

    /// Whether `node`, the named type inside a view, handle, or other
    /// form `add` refuses (`innerNamed`), is an actor's value:
    /// `Actor[T]`, or an alias of an `Actor[C]`.
    fn namesActor(self: *TypeResolver, node: Sexp) Error!bool {
        const leaf = if (node.isKind(.generic_inst)) ir.GenericInst.name(node) else node;
        if (leaf != .src) return false;
        const name = identAt(self.ctx.source, leaf) orelse return false;
        const id = self.ctx.lookup(self.scope, name) orelse return false;
        if (node.isKind(.generic_inst)) return self.ctx.ref(id) == self.ctx.builtins.actor;
        if (self.ctx.symbols.items[id].kind != .type_alias) return false;
        return sema.actorValue(self.ctx, try self.resolveAlias(id)) != null;
    }

    /// `error L = A | B`: the sets the union joins, each a set declared
    /// with `error` or another union (`Symbol.error_parts`).
    fn resolveErrorJoin(self: *TypeResolver, node: Sexp) Error!void {
        const sym = self.ctx.symbolOf(ir.get(node, .name)) orelse return;
        var parts: std.ArrayList(TypeId) = .empty;
        for (ir.ErrorJoin.parts(node).items()) |part| {
            const ty = try self.resolveType(part);
            if (ty == self.ctx.types.invalid_id) continue;
            if (!sema.isErrorSet(self.ctx, ty)) {
                try self.ctx.errAt(part, "`{s}` is not an error set: a union joins sets declared with `error`", .{try sema.formatType(self.ctx, ty)});
                continue;
            }
            try parts.append(self.ctx.arena.allocator(), ty);
        }
        self.ctx.symbols.items[sym].error_parts = parts.items;
    }

    // ---- functions ----------------------------------------------------------

    /// Resolve a `fun` / `sub` (or method) signature, write parameter
    /// types into the parameter symbols, and return the function type.
    /// Top-level functions also get the type on their symbol. A type
    /// parameter (`fun max[T]`) is bound in the function's scope, where
    /// the signature is resolved.
    fn resolveFunction(self: *TypeResolver, node: Sexp, nominal_sym: SymbolId) Error!TypeId {
        const is_sub = node.isKind(.sub);
        const name = ir.get(node, .name);
        const params = ir.get(node, .params);
        const prev_scope = self.scope;
        defer self.scope = prev_scope;
        if (self.ctx.scopeOf(node)) |s| self.scope = s;
        // A method's signature is made where a call reaches the method,
        // as its body is (`Checker.bodyRef`). (One called with no call
        // written, a `drop` or a built-in API's, has the signature its
        // API fixes, which names no instance deeper than its type.)
        const prev_body = self.body;
        defer self.body = prev_body;
        if (nominal_sym != sema.symbol_invalid) self.body = .{ .module = self.ctx.module_id, .pos = name.src.pos };

        // The compile-time parameters first: the other types may use
        // them (`fun zeros[n: Int] -> [n]Int`).
        var ct_types: std.ArrayList(TypeId) = .empty;
        defer ct_types.deinit(self.ctx.allocator);
        var ct_syms: std.ArrayList(SymbolId) = .empty;
        defer ct_syms.deinit(self.ctx.allocator);
        for (sema.tparamsOf(node).items()) |p| {
            const pty = try self.resolveCtParam(p);
            try ct_types.append(self.ctx.allocator, pty);
            const pid = self.ctx.symbolOf(sema.paramNameNode(p) orelse p) orelse sema.symbol_invalid;
            try ct_syms.append(self.ctx.allocator, pid);
            if (p != .src and pid != sema.symbol_invalid) self.ctx.symbols.items[pid].ty = pty;
        }
        const saved_implying = self.implying;
        defer self.implying = saved_implying;
        self.implying = ct_syms.items;
        const returns = rig.returnType(node);
        const never = self.namesNever(returns);
        if (never) try self.ctx.never_fns.put(self.ctx.allocator, name.src.pos, {});
        const fail_set = if (rig.subFails(node)) try self.resolveFailSet(rig.failSet(ir.Sub.fails(node))) else self.ctx.types.any_error_id;
        const return_ty = if (fail_set == self.ctx.types.invalid_id)
            self.ctx.types.invalid_id
        else if (rig.subFails(node))
            try self.ctx.intern(.{ .fallible = .{ .ok = self.ctx.types.void_id, .set = fail_set } })
        else if (returns == .nil or never) self.ctx.types.void_id else if (try self.failsAsNever(name, returns)) self.ctx.types.invalid_id else try self.resolveReturnType(returns);
        var param_types: std.ArrayList(TypeId) = .empty;
        defer param_types.deinit(self.ctx.allocator);
        for (params.items()) |p| {
            const pty = try self.resolveParamType(p);
            try param_types.append(self.ctx.allocator, pty);
            if (sema.paramNameNode(p)) |pn| {
                if (self.ctx.symbolOf(pn)) |pid| self.ctx.symbols.items[pid].ty = pty;
            }
        }
        self.implying = saved_implying;
        for (params.items(), param_types.items) |p, pty| try self.setParamAsValue(p, pty);
        if (returns != .nil) try self.setParamAsValue(returns, return_ty);
        const fn_ty = try self.ctx.intern(.{ .function = .{
            .params = try self.ctx.dupeIds(param_types.items),
            .returns = return_ty,
            .is_sub = is_sub or never,
            .ct_params = try self.ctx.dupeIds(ct_types.items),
            .ct_syms = try self.ctx.refs(ct_syms.items),
        } });
        try self.ctx.recordType(name, fn_ty);
        try self.recordFrom(node, params, returns);
        if (nominal_sym == sema.symbol_invalid) {
            if (self.ctx.symbolOf(name)) |fid| {
                self.ctx.symbols.items[fid].ty = fn_ty;
                self.ctx.symbols.items[fid].param_names = try self.paramNames(params);
                self.ctx.symbols.items[fid].param_defaults = try self.paramDefaults(fn_ty, params);
                self.ctx.symbols.items[fid].param_durations = try self.paramDurations(fn_ty, params);
                self.ctx.symbols.items[fid].flags.has_groups = try self.paramGroups(fn_ty, params, name.src.pos);
            }
        }
        return fn_ty;
    }

    /// Whether type node `node` is the name `Never`.
    fn namesNever(self: *const TypeResolver, node: Sexp) bool {
        return node == .src and std.mem.eql(u8, identAt(self.ctx.source, node) orelse return false, never_name);
    }

    /// `fun serve() -> Never!`: a function that can fail does return.
    /// Reported, naming the fallible `sub` it is; false for any other
    /// result.
    fn failsAsNever(self: *TypeResolver, name: Sexp, returns: Sexp) Error!bool {
        if (!returns.isKind(.error_union) or !self.namesNever(ir.ErrorUnion.type(returns))) return false;
        // The header as written: its name to the `->`.
        const src = self.ctx.source;
        const at = self.ctx.span(returns);
        const header = src[name.src.pos..at.start];
        const arrow = std.mem.lastIndexOf(u8, header, "->") orelse header.len;
        const set = ir.ErrorUnion.set(returns);
        try self.ctx.errAtFix(returns, comptime fixits.byId("never.fails"), "a function that can fail does return, with its error, so it is not `Never`; write `sub {s}!{s}`", .{ std.mem.trim(u8, header[0..arrow], " \t\r\n"), if (set == .nil) "" else try self.sourceText(set) });
        return true;
    }

    /// A set parameter written in a signature as a value's type: a value
    /// of one is only caught (errors-spec §3.5).
    fn setParamAsValue(self: *TypeResolver, node: Sexp, ty: TypeId) Error!void {
        if (sema.setParamAsValue(self.ctx, ty)) |sym| {
            const name = self.ctx.symbols.items[sym].name;
            return self.ctx.errAt(node, "`{s}` is an error set: it goes after `!` (`T!{s}`), and a value of it is caught (`catch |e|`)", .{ name, name });
        }
        if (sema.setParamUnviewed(self.ctx, ty)) |sym| {
            const name = self.ctx.symbols.items[sym].name;
            return self.ctx.errAt(node, "a function that fails with `{s}`, a set parameter, is passed as a view: take it as `?fun(...) -> T!{s}`, which views a function of any set", .{ name, name });
        }
    }

    /// A compile-time parameter's slot in `FunctionType.ct_params`: a
    /// type parameter (a bare name, `T`) is itself, a `type_var`; a value
    /// parameter (`n: Int`) is its type, which may not depend on a type
    /// parameter.
    fn resolveCtParam(self: *TypeResolver, p: Sexp) Error!TypeId {
        // `[T: {Shape}]` was reported; `T` stands for a type.
        if (SymbolResolver.objectBound(self.ctx.source, p)) {
            const id = self.ctx.symbolOf(sema.paramNameNode(p) orelse return self.ctx.types.invalid_id) orelse return self.ctx.types.invalid_id;
            return self.ctx.intern(.{ .type_var = self.ctx.ref(id) });
        }
        if (p != .src) {
            const ty = try self.resolveParamType(p);
            const type_node = ir.get(p, .type);
            const name = sema.paramName(self.ctx.source, p) orelse "n";
            if (sema.containsTypeVar(self.ctx, ty)) {
                try self.ctx.errAt(type_node, "compile-time parameter `{s}` cannot have the type `{s}`, a type parameter; its type must be known where the function is declared", .{ name, try sema.formatType(self.ctx, ty) });
                return self.ctx.types.invalid_id;
            }
            if (!isCtValueType(self.ctx, ty)) {
                try self.ctx.errAt(type_node, "compile-time parameter `{s}` cannot have the type `{s}`; a compile-time value is a number, `Bool`, `?String`, an enum whose variants carry nothing, or an optional of one", .{ name, try sema.formatType(self.ctx, ty) });
                return self.ctx.types.invalid_id;
            }
            return ty;
        }
        const id = self.ctx.symbolOf(p) orelse return self.ctx.types.invalid_id;
        const name = self.ctx.symbols.items[id].name;
        if (self.ctx.symbols.items[id].kind != .generic_param) return self.ctx.types.invalid_id;
        // Reusing the name of the type's own parameter was reported.
        for (self.nominal.type_params) |tp| if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) return self.ctx.types.invalid_id;
        if (isBuiltinName(self.ctx, name)) {
            try self.ctx.errAt(p, "generic parameter `{s}` has the name of a built-in type; use a different name, such as `T`", .{name});
            return self.ctx.types.invalid_id;
        }
        return self.ctx.intern(.{ .type_var = self.ctx.ref(id) });
    }

    /// The default value of each parameter, or null when none has one. A
    /// parameter with a default is an option, given by name (SPEC
    /// "Functions"), so `_` has none, and a required parameter follows an
    /// option only when it takes a function, which a closure written last
    /// fills.
    fn paramDefaults(self: *TypeResolver, fn_ty: TypeId, params: Sexp) Error!?[]const ?Sexp {
        if (params == .nil) return null;
        var any = false;
        const out = try self.ctx.arena.allocator().alloc(?Sexp, params.items().len);
        const types: []const TypeId = switch (self.ctx.types.get(fn_ty)) {
            .function => |f| f.params,
            else => &.{},
        };
        var option: ?[]const u8 = null;
        var group = false;
        for (params.items(), 0..) |p, i| {
            if (p.isKind(.default) and i < types.len) try self.literalDefault(p, types[i]);
            out[i] = if (p.isKind(.default)) ir.Default.value(p) else null;
            const name = sema.paramName(self.ctx.source, p) orelse "";
            // A group is a run of options (docs/design/options.md, section
            // 2); its fields' defaults are filled in once every type is
            // resolved (`fillGroupDefaults`), and a field without one is
            // required, given by name.
            if (p.isKind(.group_param) or sema.groupFieldOf(p) != null) {
                any = true;
                if (option == null) {
                    option = name;
                    group = p.isKind(.group_param);
                }
                continue;
            }
            if (out[i] != null) {
                any = true;
                if (std.mem.eql(u8, name, "_")) {
                    try self.ctx.err(sema.paramPos(p, self.ctx.startOf(p)), "`_` cannot have a default: an option is given by name, and `_` has none", .{});
                }
                if (option == null) option = name;
                continue;
            }
            const before = option orelse continue;
            if (i < types.len and (sema.callableFnTy(self.ctx, types[i]) != null or self.ctx.types.get(types[i]) == .function)) continue;
            if (group) {
                try self.ctx.err(sema.paramPos(p, self.ctx.startOf(p)), "`{s}` has no default but follows the group `{s}`, so it could only be given by name: move it before `{s}`, or give it a default", .{ name, before, before });
                continue;
            }
            try self.ctx.err(sema.paramPos(p, self.ctx.startOf(p)), "`{s}` has no default but follows the option `{s}`, so it could only be given by name: move it before `{s}`, or give it a default", .{ name, before, before });
        }
        return if (any) out else null;
    }

    /// Default `d`, of a parameter or a field of type `ty`, when it is a
    /// string literal that its type takes as another value: written as
    /// that value where it stands, before any call or constructor fills
    /// the default in, as typecheck writes one in a statement
    /// (`Checker.checkRewritten`). Where a `String` goes (also in a
    /// `String?`), it is the `String` it makes, `String("…")`
    /// (`ViewCheck.ownedString`), which typecheck rejects as a
    /// parameter's (`sema.madeDefault`); where a `U8` goes, its byte
    /// (`ViewCheck.byteString`). A literal that is no such byte stays, for
    /// typecheck to report (where a `[N]U8` goes, `checkDefaultValue`).
    fn literalDefault(self: *TypeResolver, d: Sexp, ty: TypeId) Error!void {
        const slot = &@constCast(d.items())[ir.slot(.default, .value)];
        const v = slot.*;
        if (v != .src or !sema.isStringLiteralText(identAt(self.ctx.source, v) orelse "")) return;
        const p = self.ctx.parser orelse return;
        var target = ty;
        while (true) switch (self.ctx.types.get(target)) {
            .optional => |inner| target = inner,
            .fallible => |f| target = f.ok,
            else => break,
        };
        if (target == self.ctx.types.string_id) return p.ownedStrings(slot, &.{v.src.pos});
        if (!CompatCheck.isU8(self.ctx, target)) return;
        const bytes = CompatCheck.textLiteralBytes(self.ctx.arena.allocator(), identAt(self.ctx.source, v).?) orelse return;
        if (bytes.len != 1) return;
        try p.byteLiterals(slot, &.{.{ .pos = v.src.pos, .bytes = bytes, .array = false }});
    }

    /// The parameters that take a duration form (`sema.duration`):
    /// those typed std.time's `Duration` or `Duration?`, in any module. A
    /// call writes a unit's keyword where one goes, so none of such a
    /// function's parameters is named for a unit.
    fn paramDurations(self: *TypeResolver, fn_ty: TypeId, params: Sexp) Error!sema.ParamMask {
        if (params == .nil) return 0;
        const f = switch (self.ctx.types.get(fn_ty)) {
            .function => |f| f,
            else => return 0,
        };
        var mask: sema.ParamMask = 0;
        for (f.params, 0..) |p, i| {
            if (i >= @bitSizeOf(sema.ParamMask)) break;
            // A unit's keyword never fills a group's field
            // (docs/design/options.md, section 4).
            if (i < params.items().len) {
                const node = params.items()[i];
                if (node.isKind(.group_param) or sema.groupFieldOf(node) != null) continue;
            }
            if (sema.durationParam(self.ctx, p) != null) mask |= sema.paramBit(i);
        }
        if (mask == 0) return 0;
        for (params.items()) |p| {
            if (sema.groupFieldOf(p) != null) continue;
            const name = sema.paramNameNode(p) orelse continue;
            const text = identAt(self.ctx.source, name) orelse continue;
            if (sema.duration.unitNs(text) == null) continue;
            try self.ctx.err(name.src.pos, "a function that takes a `Duration` names no parameter `{s}`: a call writes a duration with a unit's keyword, `ms: 40`, so rename it", .{text});
        }
        return mask;
    }

    /// The type of a group's field as its parameter has it (`field_of`):
    /// the type its declaration writes, resolved where the type is
    /// declared, for a type of this module; else the field's type in its
    /// module, brought here.
    fn groupFieldType(self: *TypeResolver, node: Sexp) Error!TypeId {
        const written = ir.FieldOf.ftype(node);
        if (written != .nil) {
            const prev_scope = self.scope;
            defer self.scope = prev_scope;
            const prev = self.nominal;
            defer self.nominal = prev;
            self.scope = sema.module_scope;
            self.nominal = NominalContext.none;
            return self.resolveType(written);
        }
        const group = try self.resolveType(ir.FieldOf.type(node));
        const name = identAt(self.ctx.source, ir.FieldOf.name(node)) orelse return self.ctx.types.invalid_id;
        return switch (self.ctx.types.get(group)) {
            .nominal => |n| if (self.ctx.owns(n)) self.ctx.types.invalid_id else blk: {
                const foreign = sema.otherModule(self.ctx, n.module_id) orelse break :blk self.ctx.types.invalid_id;
                for (foreign.symbols.items[n.sym].fields orelse &.{}) |f| {
                    if (f.is_method or f.is_variant or !std.mem.eql(u8, f.name, name)) continue;
                    break :blk try sema.importType(self.ctx, foreign, f.ty, n.module_id);
                }
                break :blk self.ctx.types.invalid_id;
            },
            else => self.ctx.types.invalid_id,
        };
    }

    /// The parameters that belong to a group (`sema.GroupParam`), or null
    /// when none does: a group as written, one the checks refused, or a field
    /// of one, which the Parser wrapper made a parameter. Each is marked on
    /// its symbol, so the body names none by itself.
    fn paramGroups(self: *TypeResolver, fn_ty: TypeId, params: Sexp, pos: u32) Error!bool {
        if (params == .nil) return false;
        const types: []const TypeId = switch (self.ctx.types.get(fn_ty)) {
            .function => |f| f.params,
            else => &.{},
        };
        var out: ?[]?sema.GroupParam = null;
        for (params.items(), 0..) |p, i| {
            const whole = p.isKind(.group_param);
            const of = sema.groupFieldOf(p);
            if (!whole and of == null) continue;
            if (out == null) {
                out = try self.ctx.arena.allocator().alloc(?sema.GroupParam, params.items().len);
                @memset(out.?, null);
            }
            const name = sema.paramNameNode(p) orelse continue;
            if (whole) {
                out.?[i] = .{ .group = identAt(self.ctx.source, name) orelse "", .ty = if (i < types.len) types[i] else self.ctx.types.invalid_id, .whole = true };
                if (self.ctx.symbolOf(name)) |id| self.ctx.symbols.items[id].flags.group = true;
            } else {
                const group = identAt(self.ctx.source, ir.FieldOf.group(of.?)) orelse "";
                out.?[i] = .{ .group = group, .ty = try self.resolveType(ir.FieldOf.type(of.?)) };
                if (self.ctx.symbolOf(name)) |id| {
                    self.ctx.symbols.items[id].flags.group_field = true;
                    try self.ctx.group_fields.put(self.ctx.allocator, id, group);
                }
            }
            if (sema.nominalRef(self.ctx, out.?[i].?.ty)) |r| {
                out.?[i].?.ref = r.ref;
                out.?[i].?.type_name = r.name;
            }
        }
        const groups = out orelse return false;
        try self.ctx.group_params.put(self.ctx.allocator, pos, groups);
        return true;
    }

    fn paramNames(self: *TypeResolver, params: Sexp) Error!?[]const []const u8 {
        if (params == .nil) return &.{};
        const names = try self.ctx.arena.allocator().alloc([]const u8, params.items().len);
        for (params.items(), 0..) |p, i| names[i] = sema.paramName(self.ctx.source, p) orelse return null;
        return names;
    }

    /// The set a `T!E`, `sub f()!E`, or `sub(...)!E` names: a set
    /// declared with `error`, or a union of sets; `error` for a bare `!`.
    fn resolveFailSet(self: *TypeResolver, node: Sexp) Error!TypeId {
        if (node == .nil) return self.ctx.types.any_error_id;
        const ty = try self.resolveType(node);
        if (ty == self.ctx.types.invalid_id) return ty;
        // A set parameter: each instance must bind it to an error set.
        if (sema.isSetParam(self.ctx, ty)) {
            const param = self.ctx.localSym(self.ctx.types.get(ty).type_var);
            for (self.ctx.generic_requirements.items) |r| {
                if (r.param == param and r.req == .error_set) return ty;
            }
            try self.ctx.add(.generic_requirements, .{ .param = param, .req = .error_set, .pos = self.ctx.startOf(node), .op = "`!`" });
            return ty;
        }
        if (!sema.isErrorSet(self.ctx, ty)) {
            try self.ctx.errAt(node, "`{s}` is not an error set: `T!E` names a set declared with `error`, or a union of sets", .{try sema.formatType(self.ctx, ty)});
            return self.ctx.types.invalid_id;
        }
        return ty;
    }

    /// Only a function's return type may be fallible (`T!`); Zig error
    /// unions with inferred error sets exist only there.
    fn resolveReturnType(self: *TypeResolver, node: Sexp) Error!TypeId {
        const saved_place = self.place;
        defer self.place = saved_place;
        self.place = .result;
        // Several results, `-> (A, B)`, also fallible or optional as a
        // whole: `-> (A, B)!`, `-> (A, B)?`.
        if (node.isKind(.results_type)) return self.resolveResults(node);
        const wrapped = if (node.isKind(.error_union) or node.isKind(.optional)) ir.get(node, .type) else Sexp.nil;
        if (wrapped.isKind(.results_type)) {
            const inner = try self.resolveResults(wrapped);
            if (self.isPoison(inner)) return inner;
            if (node.isKind(.optional)) return self.ctx.intern(.{ .optional = inner });
            const set = try self.resolveFailSet(ir.ErrorUnion.set(node));
            if (set == self.ctx.types.invalid_id) return set;
            return self.ctx.intern(.{ .fallible = .{ .ok = inner, .set = set } });
        }
        if (node.isKind(.error_union) and wrapped.isKind(.optional) and ir.Optional.type(wrapped).isKind(.results_type)) {
            try self.ctx.errAt(node, "several results are fallible, `(A, B)!`, or optional, `(A, B)?`, not both", .{});
            return self.ctx.types.invalid_id;
        }
        if (node.isKind(.error_union) and self.namesNever(ir.ErrorUnion.set(node))) {
            const shown = try self.sourceText(ir.ErrorUnion.type(node));
            const sp = self.ctx.span(node);
            const edit: diag.Edit = .{ .start = sp.start, .end = sp.end, .text = shown };
            try self.ctx.errAtEdits(node, comptime fixits.byId("never.set"), &.{edit}, "`Never` is not an error set: a function that cannot fail returns `{s}`; write `-> {s}`", .{ shown, shown });
            return self.ctx.types.invalid_id;
        }
        if (node.isKind(.error_union)) {
            const inner = try self.resolveType(ir.ErrorUnion.type(node));
            if (sema.isErrorValue(self.ctx, inner)) {
                const e = try sema.formatType(self.ctx, inner);
                try self.ctx.errAt(node, "`{s}!` would make a failure and a success both `{s}` values; return `{s}` or `{s}?`, or an object that holds one", .{ e, e, e, e });
                return self.ctx.types.invalid_id;
            }
            // Each instance must give `T` a type that is not an error.
            if (self.ctx.types.get(inner) == .type_var) {
                try self.ctx.add(.generic_requirements, .{ .param = self.ctx.localSym(self.ctx.types.get(inner).type_var), .req = .not_error, .pos = self.ctx.startOf(node), .op = "`!`" });
            }
            const set = try self.resolveFailSet(ir.ErrorUnion.set(node));
            if (set == self.ctx.types.invalid_id) return set;
            const ty = try self.ctx.intern(.{ .fallible = .{ .ok = inner, .set = set } });
            if (try self.misplacedAt(node, ty, .signature)) return self.ctx.types.invalid_id;
            return ty;
        }
        const ty = try self.resolveType(node);
        if (try self.misplacedAt(node, ty, .signature)) return self.ctx.types.invalid_id;
        return ty;
    }

    /// `(A, B)`, a function's several results (`sema.Type.results`):
    /// two or more, each a type one result may have, at most one of them
    /// a write view. Named results are not Rig's.
    fn resolveResults(self: *TypeResolver, node: Sexp) Error!TypeId {
        const t = self.ctx.types;
        const nodes = ir.ResultsType.types(node);
        var parts: std.ArrayList(TypeId) = .empty;
        defer parts.deinit(self.ctx.allocator);
        var poisoned = false;
        var writes: usize = 0;
        for (nodes) |n| {
            if (n.isKind(.@":")) {
                try self.ctx.errAt(n, "results are not named: write their types, `-> ({s})`, and name them where they are bound, `{s} = f()`", .{ try self.typesOnly(nodes), try self.namesOnly(nodes) });
                return t.invalid_id;
            }
            const ty = try self.resolveType(n);
            if (self.isPoison(ty)) {
                poisoned = true;
                continue;
            }
            switch (self.ctx.types.get(ty)) {
                .void => {
                    try self.ctx.errAt(n, "a result is a value: `Void` is none", .{});
                    poisoned = true;
                    continue;
                },
                .fallible => {
                    try self.ctx.errAt(n, "a single result is not fallible: several results fail as a whole, `(A, B)!`", .{});
                    poisoned = true;
                    continue;
                },
                else => {},
            }
            if (try self.misplacedAt(n, ty, .signature)) {
                poisoned = true;
                continue;
            }
            // A write view stands in a signature only as `!T` or `(!T)?`.
            if (self.ctx.types.get(sema.unwrapOptionals(self.ctx, ty)) == .write_view) writes += 1;
            try parts.append(self.ctx.allocator, ty);
        }
        if (poisoned) return t.invalid_id;
        if (writes > 1) {
            try self.ctx.errAt(node, "at most one of a function's results is a write view", .{});
            return t.invalid_id;
        }
        return self.ctx.internCopy(.{ .results = parts.items });
    }

    /// `(q: Int, r: Int)` as `Int, Int`: the types of named results.
    fn typesOnly(self: *TypeResolver, nodes: []const Sexp) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (nodes, 0..) |n, i| {
            if (i > 0) try out.appendSlice(self.ctx.arena.allocator(), ", ");
            const ty = if (n.isKind(.@":")) ir.get(n, .type) else n;
            try out.appendSlice(self.ctx.arena.allocator(), diag.textOf(self.ctx.source, self.ctx.span(ty)));
        }
        return out.items;
    }

    /// `(q: Int, r: Int)` as `q, r`: the names of named results.
    fn namesOnly(self: *TypeResolver, nodes: []const Sexp) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (nodes, 0..) |n, i| {
            if (i > 0) try out.appendSlice(self.ctx.arena.allocator(), ", ");
            const name = if (n.isKind(.@":")) ir.get(n, .name) else n;
            try out.appendSlice(self.ctx.arena.allocator(), if (n.isKind(.@":")) diag.textOf(self.ctx.source, self.ctx.span(name)) else "_");
        }
        return out.items;
    }

    /// The type of a field, or of a variant's payload field.
    fn resolveFieldType(self: *TypeResolver, node: Sexp) Error!TypeId {
        const saved_place = self.place;
        defer self.place = saved_place;
        self.place = .field;
        return self.resolveType(node);
    }

    /// `[_]T` spelled where no value gives its length: anywhere but a
    /// binding's annotation (`Checker.inferredArray`).
    fn lengthWithoutValue(self: *TypeResolver, node: Sexp) Error!TypeId {
        const spelled = diag.textOf(self.ctx.source, self.ctx.span(node));
        const elem = diag.textOf(self.ctx.source, self.ctx.span(ir.ArrayType.type(node)));
        switch (self.place) {
            .parameter => try self.ctx.errAt(node, "`{s}` takes its length from the value given it, and a parameter has none: take a slice, `[]{s}`, or name the length", .{ spelled, elem }),
            .field => try self.ctx.errAt(node, "`{s}` takes its length from the value given it, and a field has none: name the length", .{spelled}),
            .result => try self.ctx.errAt(node, "`{s}` takes its length from the value given it, and a result has none: return a `List[{s}]`, or name the length", .{ spelled, elem }),
            .other => try self.ctx.errAt(node, "`{s}` takes its length from a value, and only a binding's annotation is given one: name the length", .{spelled}),
        }
        return self.ctx.types.invalid_id;
    }

    /// `*(?T)`, `~(!T)`: a handle keeps a value alive, and a view is
    /// no value it could keep.
    fn handleOfView(self: *TypeResolver, node: Sexp, inner: TypeId) Error!TypeId {
        try self.ctx.errAt(node, "a handle holds a value, not a view: `{s}` has no handle", .{try sema.formatType(self.ctx, inner)});
        return self.ctx.types.invalid_id;
    }

    /// A parameter `?^T`: a read view of a box reads nothing a `?T`
    /// cannot, and a `?T` takes a `^T` too, where `?^T` turns a plain
    /// `T` away. A `!^T` stays, since it may replace the box, and so
    /// does a view of a box of a view, `?^?T`, whose box gives no `?T`.
    fn readBoxParam(self: *TypeResolver, node: Sexp, ty: TypeId) Error!void {
        const boxed = switch (self.ctx.types.get(ty)) {
            .read_view => |inner| sema.boxedType(self.ctx, inner) orelse return,
            else => return,
        };
        // A box of a view, `^?T`, gives no `?T`.
        if (self.ctx.types.get(boxed) == .read_view) return;
        const value = try sema.formatType(self.ctx, boxed);
        const want = try self.ctx.arena.allocator().print("?{s}", .{value});
        try self.ctx.errAt(node, "write `{s}`, not `{s}`: a `{s}` takes a `^{s}` too, and a read view of the box reads nothing more", .{ want, diag.textOf(self.ctx.source, self.ctx.span(node)), want, value });
    }

    pub fn resolveParamType(self: *TypeResolver, param: Sexp) Error!TypeId {
        const saved_place = self.place;
        defer self.place = saved_place;
        self.place = .parameter;
        switch (param) {
            .src => |s| {
                const name = identAt(self.ctx.source, param).?;
                if (std.mem.eql(u8, name, "@") and !self.nominal.isEmpty()) {
                    try self.ctx.err(s.pos, "self is declared with how the method takes it: `?@`, `!@`, or `<@`", .{});
                } else if (std.mem.eql(u8, name, "@")) {
                    try self.ctx.err(s.pos, "`@` is a method's self and names nothing else", .{});
                } else {
                    try self.ctx.err(s.pos, "parameter `{s}` needs a type annotation (`{s}: T`)", .{ name, name });
                }
                return self.ctx.types.invalid_id;
            },
            .list => {
                const h = param.kind() orelse return self.ctx.types.invalid_id;
                switch (h) {
                    .@":", .default, .group_param => {
                        // Self takes no type: it is `?@`, `!@`, or `<@`.
                        if (sema.paramNameNode(param)) |n| if (std.mem.eql(u8, identAt(self.ctx.source, n) orelse "", "@")) {
                            if (self.nominal.isEmpty()) {
                                try self.ctx.errAt(n, "`@` is a method's self and names nothing else", .{});
                            } else try self.ctx.errAt(n, "self takes no type: write `?@`, `!@`, or `<@`", .{});
                            return self.ctx.types.invalid_id;
                        };
                        const ty = try self.resolveType(ir.get(param, .type));
                        if (try self.misplacedAt(ir.get(param, .type), ty, .signature)) return self.ctx.types.invalid_id;
                        try self.readBoxParam(ir.get(param, .type), ty);
                        return ty;
                    },
                    // Self, `?@`, `!@`, or `<@`: `?Self`, `!Self`, or `Self`.
                    .read, .write, .move => {
                        const operand = ir.get(param, .operand);
                        const name = identAt(self.ctx.source, operand) orelse return self.ctx.types.invalid_id;
                        const pos = srcPos(operand, 0);
                        if (!std.mem.eql(u8, name, "@")) {
                            try self.ctx.err(pos, "sigil-prefixed parameter is only allowed for self, `@`; for other parameters use `{s}: ?Type` / `{s}: !Type` / `{s}: Type`", .{ name, name, name });
                            return self.ctx.types.invalid_id;
                        }
                        const sigil: []const u8 = switch (h) {
                            .read => "?",
                            .write => "!",
                            else => "<",
                        };
                        if (self.nominal.isEmpty()) {
                            try self.ctx.err(pos, "`{s}@` is only allowed in a method body (inside an object, enum, or errors declaration)", .{sigil});
                            return self.ctx.types.invalid_id;
                        }
                        if (sema.builtinOwnerOf(self.ctx, self.nominal.sym) == .list) return self.builtinListSelf(h, pos);
                        if (h == .move) _ = try self.misplacedAt(param, self.nominal.self_type, .signature);
                        return switch (h) {
                            .read => self.ctx.intern(.{ .read_view = self.nominal.self_type }),
                            .write => self.ctx.intern(.{ .write_view = self.nominal.self_type }),
                            else => self.nominal.self_type,
                        };
                    },
                    else => {},
                }
                try self.ctx.errAt(param, "unsupported parameter form", .{});
                return self.ctx.types.invalid_id;
            },
            else => return self.ctx.types.invalid_id,
        }
    }

    /// A Zig-backed `fun` or `sub` has a signature the checker can
    /// trust without a body. Its compile-time parameters are bare type
    /// parameters, which place no requirement on a type: a bound or a
    /// compile-time value would need requirements it cannot infer. One
    /// with type parameters cannot fail, since its errors are checked
    /// only against a function of known type. One that fails returns errors of its
    /// module's error sets, or `std.task`'s `Error` (a waiting point that
    /// a cancel stops), which the emitter hands `rig.expectShim` to check
    /// its Zig function against, so the module declares a set or uses
    /// `std.task`.
    fn checkZigBacked(self: *TypeResolver, node: Sexp) Error!void {
        const name = ir.get(node, .name);
        const text = identAt(self.ctx.source, name) orelse "it";
        const tparams = sema.tparamsOf(node).items();
        for (tparams) |tp| if (tp != .src or sema.hasBounds(self.ctx.symbols.items[self.ctx.symbolOf(tp) orelse continue])) {
            try self.ctx.errAt(tp, "a Zig-backed function takes only type parameters, each a bare name: write `{s}` in Rig", .{text});
            break;
        };
        const f = self.ctx.types.get(self.ctx.symbols.items[self.ctx.symbolOf(name) orelse return].ty);
        const fails = rig.subFails(node) or (f == .function and self.ctx.types.get(f.function.returns) == .fallible);
        if (fails and tparams.len > 0) {
            try self.ctx.errAt(name, "a Zig-backed function with type parameters cannot fail: write `{s}` in Rig", .{text});
        }
        const uses_stop = for (self.ctx.imports) |imp| {
            if (std.mem.eql(u8, imp.sema.name, "std.task")) break true;
        } else false;
        if (fails and !self.declares_errors and uses_stop) self.ctx.zig_fails_stop = true;
        if (fails and !self.declares_errors and !uses_stop) {
            try self.ctx.errAt(name, "`{s}` can fail, so its module must declare the errors its Zig function returns: add an error set, `error Name`, with a member for each, or `use std.task` when it fails only with `task.Error`", .{text});
        }
    }

    /// An `extern_fun` or `extern_sub`.
    fn resolveExternFun(self: *TypeResolver, node: Sexp) Error!void {
        const is_sub = node.isKind(.extern_sub);
        const name = ir.get(node, .name);
        const params = ir.get(node, .params);
        const returns: Sexp = if (is_sub) .nil else ir.ExternFun.returns(node);
        // Std's own Zig, as `os.exit` is, may be trusted never to return;
        // a C function may not (docs/SPEC.md, "Functions that never
        // return").
        const never = self.in_zig_extern and self.namesNever(returns);
        if (never) try self.ctx.never_fns.put(self.ctx.allocator, name.src.pos, {});
        const foreign = !never and self.namesNever(returns);
        if (foreign) try self.ctx.errAt(returns, "nothing checks that a function outside Rig never returns, so it is not declared `-> Never`: write `extern sub {s}(...)`, and a `panic(...)` after a call of it", .{identAt(self.ctx.source, name) orelse "it"});
        const return_ty = if (returns == .nil or never) self.ctx.types.void_id else if (foreign) self.ctx.types.invalid_id else try self.resolveReturnType(returns);
        // As for `fun`: an `extern fun` returns a value.
        if (!is_sub and !never and (returns == .nil or return_ty == self.ctx.types.void_id)) {
            try self.ctx.errAt(if (returns == .nil) name else returns, "an `extern fun` returns a value; declare `-> T`, or make `{s}` an `extern sub`", .{identAt(self.ctx.source, name) orelse "it"});
        }
        var ps: std.ArrayList(TypeId) = .empty;
        defer ps.deinit(self.ctx.allocator);
        for (params.items()) |p| {
            if (p.isKind(.default)) try self.ctx.err(sema.paramPos(p, self.ctx.startOf(p)), "an `extern` parameter cannot have a default value", .{});
            try ps.append(self.ctx.allocator, try self.resolveParamType(p));
        }
        const fn_ty = try self.ctx.intern(.{ .function = .{
            .params = try self.ctx.dupeIds(ps.items),
            .returns = return_ty,
            .is_sub = is_sub or never,
        } });
        const id = self.ctx.symbolOf(name) orelse return;
        self.ctx.symbols.items[id].ty = fn_ty;
        self.ctx.symbols.items[id].param_names = try self.paramNames(params);
        self.ctx.symbols.items[id].param_durations = try self.paramDurations(fn_ty, params);
        try self.recordFrom(node, params, returns);
        try self.checkExternSignature(name, fn_ty);
    }

    /// A `fun`'s `from` clause, which `sema.computeOrigins` reads once
    /// every type's contents are known.
    fn recordFrom(self: *TypeResolver, node: Sexp, params: Sexp, returns: Sexp) Error!void {
        try self.recordKeeps(node, params);
        if (!node.isKind(.fun) and !node.isKind(.extern_fun)) return;
        const names = ir.get(node, .origins);
        if (names == .nil) return;
        const name = ir.get(node, .name);
        if (name != .src) return;
        try self.ctx.declared_origins.put(self.ctx.allocator, name.src.pos, .{ .names = names, .params = params, .returns = returns });
    }

    /// A function's `keeps` clause, which `sema.computeOrigins` reads
    /// once every type's contents are known.
    fn recordKeeps(self: *TypeResolver, node: Sexp, params: Sexp) Error!void {
        try self.recordOnce(node, params);
        const names = ir.get(node, .keeps);
        if (names == .nil) return;
        const name = ir.get(node, .name);
        if (name != .src) return;
        try self.ctx.declared_keeps.put(self.ctx.allocator, name.src.pos, .{ .names = names, .params = params });
    }

    /// The parameters written `f: once ?fun() -> T`, which the function
    /// calls at most once, as a mask over its run-time parameters, which
    /// `sema.computeOrigins` reads into its origins. Only a closure is.
    fn recordOnce(self: *TypeResolver, node: Sexp, params: Sexp) Error!void {
        const once = switch (node.kind() orelse return) {
            .fun, .sub, .extern_fun, .extern_sub => ir.get(node, .once),
            else => return,
        };
        if (once == .nil) return;
        var mask: sema.ParamMask = 0;
        for (params.items(), 0..) |param, i| {
            const pn = sema.paramNameNode(param) orelse continue;
            if (!rig.Parser.inNames(once, pn)) continue;
            const ty = if (self.ctx.symbolOf(pn)) |id| self.ctx.symbols.items[id].ty else continue;
            if (sema.callableFn(self.ctx, ty) == null) {
                try self.ctx.errAt(param, "`once` marks a closure the function calls at most once, and `{s}` is a `{s}`: write it before a closure's type, `{s}: once ?fun() -> T`", .{ identAt(self.ctx.source, pn) orelse "f", try sema.formatType(self.ctx, ty), identAt(self.ctx.source, pn) orelse "f" });
                continue;
            }
            if (i >= @bitSizeOf(sema.ParamMask)) continue;
            mask |= sema.paramBit(i);
        }
        if (mask == 0) return;
        const name = ir.get(node, .name);
        if (name != .src) return;
        try self.ctx.declared_once.put(self.ctx.allocator, name.src.pos, mask);
    }

    /// C functions take and return only integers, floats, and Bool.
    fn checkExternSignature(self: *TypeResolver, name_node: Sexp, fn_ty_id: TypeId) Error!void {
        const f = self.ctx.types.get(fn_ty_id).function;
        const name = identAt(self.ctx.source, name_node) orelse "extern";
        const pos = srcPos(name_node, 0);
        if (self.ctx.types.get(f.returns) == .fallible) {
            try self.ctx.err(pos, "an `extern` function cannot return a fallible type `{s}`; C functions report failure through their return value", .{try sema.formatType(self.ctx, f.returns)});
        } else if (f.returns != self.ctx.types.void_id and !self.isCAbiType(f.returns)) {
            // Text from C is bytes no one checked: never a String.
            const peeled = sema.unwrapViews(self.ctx, f.returns);
            const text = switch (self.ctx.types.get(peeled)) {
                .string_view, .static => true,
                .optional => |inner| inner == self.ctx.types.string_view_id or inner == self.ctx.types.static_id or sema.unwrapViews(self.ctx, inner) == self.ctx.types.string_id,
                else => peeled == self.ctx.types.string_id,
            };
            const row = comptime fixits.byId("utf8.extern");
            try self.ctx.errFix(pos, if (text) row else null, "`extern` function `{s}` cannot return `{s}`; only integers, floats, and Bool cross the C boundary{s}", .{ name, try sema.formatType(self.ctx, f.returns), if (text) row.says else "" });
        }
        for (f.params) |p| {
            if (!self.isCAbiType(p)) {
                try self.ctx.err(pos, "`extern` function `{s}` cannot take `{s}`; only integers, floats, and Bool cross the C boundary", .{ name, try sema.formatType(self.ctx, p) });
            }
        }
    }

    fn isCAbiType(self: *TypeResolver, ty: TypeId) bool {
        if (ty == self.ctx.types.invalid_id) return true;
        return switch (self.ctx.types.get(ty)) {
            .int, .float, .bool => true,
            else => false,
        };
    }

    // ---- aliases ------------------------------------------------------------

    /// Resolve (once) and return an alias's target type.
    pub fn resolveAlias(self: *TypeResolver, id: SymbolId) Error!TypeId {
        if (self.ctx.symbols.items[id].ty != self.ctx.types.unknown_id) return self.ctx.symbols.items[id].ty;
        if (!self.ctx.alias_in_progress.contains(id)) try self.resolveNamedAliases(id);
        const sym = &self.ctx.symbols.items[id];
        if (sym.ty != self.ctx.types.unknown_id) return sym.ty;
        const target = self.ctx.alias_targets.get(id) orelse return self.ctx.types.invalid_id;
        if (self.ctx.alias_in_progress.contains(id)) {
            try self.ctx.err(sym.decl_pos, "type alias `{s}` refers to itself", .{sym.name});
            sym.ty = self.ctx.types.invalid_id;
            return sym.ty;
        }
        try self.ctx.alias_in_progress.put(self.ctx.allocator, id, {});
        defer _ = self.ctx.alias_in_progress.remove(id);
        var module_resolver: TypeResolver = .{ .ctx = self.ctx, .scope = sym.scope };
        var ty = try module_resolver.resolveType(target);
        // A type built on one already reported (`poison`) is not reported
        // again, but nests no deeper either.
        const info = self.ctx.typeInfo(ty);
        if (info.height > sema.max_alias_height) {
            const s = self.ctx.symbols.items[id];
            if (!info.poison) try self.ctx.err(s.decl_pos, "type alias `{s}` names a type nested more than {d} deep through the aliases it names; no type may nest so deep", .{ s.name, sema.max_alias_height });
            ty = self.ctx.types.invalid_id;
        }
        self.ctx.symbols.items[id].ty = ty;
        return ty;
    }

    /// An alias `resolveNamedAliases` resolves once those its target names
    /// (`named`, from `next` on) are resolved.
    const PendingAlias = struct { id: SymbolId, named: []const SymbolId, next: usize = 0 };

    /// Resolve the aliases alias `id`'s target names, and those theirs
    /// name in turn, deepest first, so that resolving `id` does not nest
    /// once per link of a chain of aliases (`type A = B`, `type B = C`,
    /// ...). The walk keeps a stack of its own. An alias met again on it
    /// refers to itself, reported there as `resolveAlias` reports one it
    /// meets again.
    fn resolveNamedAliases(self: *TypeResolver, id: SymbolId) Error!void {
        var arena = std.heap.ArenaAllocator.init(self.ctx.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        // An alias on the stack is open; one taken off it, closed.
        var open: std.AutoHashMapUnmanaged(SymbolId, bool) = .empty;
        var stack: std.ArrayList(PendingAlias) = .empty;
        try open.put(a, id, true);
        try stack.append(a, .{ .id = id, .named = try self.aliasesNamed(a, id) });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            if (top.next < top.named.len) {
                const d = top.named[top.next];
                top.next += 1;
                const sym = &self.ctx.symbols.items[d];
                if (sym.ty != self.ctx.types.unknown_id or self.ctx.alias_in_progress.contains(d)) continue;
                const gop = try open.getOrPut(a, d);
                if (gop.found_existing) {
                    if (gop.value_ptr.*) {
                        try self.ctx.err(sym.decl_pos, "type alias `{s}` refers to itself", .{sym.name});
                        sym.ty = self.ctx.types.invalid_id;
                    }
                    continue;
                }
                gop.value_ptr.* = true;
                try stack.append(a, .{ .id = d, .named = try self.aliasesNamed(a, d) });
                continue;
            }
            const done = stack.pop().?.id;
            try open.put(a, done, false);
            if (done != id) _ = try self.resolveAlias(done);
        }
    }

    /// The aliases the target of alias `id` names, in the order
    /// `resolveType` meets them: each name it reads as a type here that is
    /// an alias.
    fn aliasesNamed(self: *TypeResolver, a: std.mem.Allocator, id: SymbolId) Error![]const SymbolId {
        const target = self.ctx.alias_targets.get(id) orelse return &.{};
        const scope = self.ctx.symbols.items[id].scope;
        var out: std.ArrayList(SymbolId) = .empty;
        var todo: std.ArrayList(Sexp) = .empty;
        try todo.append(a, target);
        while (todo.pop()) |e| switch (e) {
            .src => {
                const name = identAt(self.ctx.source, e) orelse continue;
                if (std.mem.eql(u8, name, "error") or primitiveTypeId(self.ctx, name) != null or sizedType(name) != null) continue;
                const found = self.ctx.lookup(scope, name) orelse continue;
                if (self.ctx.symbols.items[found].kind == .type_alias) try out.append(a, found);
            },
            // `m.T` names another module's `T`, not this one's.
            .list => if (e.isKind(.member)) {
                try todo.append(a, ir.Member.object(e));
            } else {
                const items = e.items();
                var i = items.len;
                while (i > 0) {
                    i -= 1;
                    try todo.append(a, items[i]);
                }
            },
            else => {},
        };
        return out.items;
    }

    // ---- nominal types ------------------------------------------------------

    /// A `struct`, `enum`, `errors`, `generic_struct`, or `generic_enum`.
    fn resolveNominal(self: *TypeResolver, node: Sexp) Error!void {
        const sym_id = self.ctx.symbolOf(ir.get(node, .name)) orelse return;
        const head = node.kind().?;
        const generic = head == .generic_struct or head == .generic_enum;
        const is_enum = head == .@"enum" or head == .errors or head == .generic_enum;
        const members = ir.rest(node, .members);

        const prev = self.nominal;
        self.nominal = try sema.makeNominalContext(self.ctx, sym_id);
        defer self.nominal = prev;

        var fields: std.ArrayList(Field) = .empty;
        defer fields.deinit(self.ctx.allocator);
        // Each member's name -> where it is declared.
        var names: std.StringHashMapUnmanaged(u32) = .empty;
        defer names.deinit(self.ctx.allocator);
        const sym_name = self.ctx.symbols.items[sym_id].name;
        if (generic and self.part != .rest) try self.resolveValueParams(ir.get(node, .tparams));
        // Only a plain enum, without payloads or generic parameters, has
        // values, which its variants' fields record (`Field.value`). A
        // variant written with an empty payload, `a()`, is bare, as
        // `sema.isPlainEnum` counts it.
        const bare = sema.cteval.isBareEnum(node);
        const plain_enum = bare and !generic;
        if (head == .@"enum") for (members) |m| {
            if (m.isKind(.valued)) self.ctx.symbols.items[sym_id].flags.enum_valued = true;
            if (m.isKind(.variant)) self.ctx.symbols.items[sym_id].flags.enum_union = true;
        };
        var values: EnumValues = .{};
        defer values.seen.deinit(self.ctx.allocator);
        var none_line: ?Sexp = null;
        // A generic type's fields and payloads imply bounds on its
        // parameters; a method's signature implies them on its own.
        const saved_implying = self.implying;
        defer self.implying = saved_implying;
        if (generic) self.implying = self.ctx.symbols.items[sym_id].type_params orelse &.{};
        // The variants resolved first: the rest of the members follow
        // them, and none may reuse their names.
        const rest = self.part == .rest;
        if (rest) for (self.ctx.symbols.items[sym_id].fields orelse &.{}) |f| {
            try fields.append(self.ctx.allocator, f);
            try names.put(self.ctx.allocator, f.name, f.decl_pos);
        };

        for (members) |m| {
            // A variant is resolved with the variants, any other member
            // with the rest.
            const variant = m == .src or m.isKind(.valued) or (bare and m.isKind(.variant));
            if ((rest and variant) or (self.part == .variants and !variant)) continue;
            switch (m) {
                .src => |s| {
                    const vname = identAt(self.ctx.source, m).?;
                    if (!is_enum) {
                        try self.ctx.err(s.pos, "field `{s}` needs a type (`{s}: T`)", .{ vname, vname });
                        continue;
                    }
                    try self.noneMember(head, vname, s.pos);
                    if (try self.reservedEnumMember(plain_enum, .variant, vname, s.pos)) continue;
                    if (try self.checkDuplicateMember(&names, vname, s.pos, sym_name)) continue;
                    const value = if (plain_enum) try self.enumValue(&values, m, null) else null;
                    try fields.append(self.ctx.allocator, .{ .name = vname, .ty = self.ctx.types.void_id, .decl_pos = s.pos, .is_variant = true, .value = value });
                },
                .list => {
                    const h = m.kind() orelse continue;
                    switch (h) {
                        .@":", .default => {
                            const name_node = ir.get(m, .name);
                            const fname = identAt(self.ctx.source, name_node) orelse continue;
                            const fpos = srcPos(name_node, 0);
                            if (is_enum) {
                                try self.ctx.err(fpos, "an enum declares variants, not typed fields; write `{s}` or `{s}(field: T)`", .{ fname, fname });
                                continue;
                            }
                            if (try self.checkDuplicateMember(&names, fname, fpos, sym_name)) continue;
                            var fty = try self.resolveFieldType(ir.get(m, .type));
                            if (try self.fieldCallable(ir.get(m, .type), fty) or try self.misplacedAt(ir.get(m, .type), fty, .field)) fty = self.ctx.types.invalid_id;
                            if (h == .default) try self.literalDefault(m, fty);
                            try fields.append(self.ctx.allocator, .{ .name = fname, .ty = fty, .decl_pos = fpos, .default = if (h == .default) ir.Default.value(m) else null, .is_pub = isPubMember(node, m), .read_only = isReadOnlyMember(node, m) });
                        },
                        .valued => {
                            const name_node = ir.Valued.name(m);
                            const vname = identAt(self.ctx.source, name_node).?;
                            const vpos = name_node.src.pos;
                            if (!is_enum) {
                                try self.ctx.err(vpos, "field `{s}` needs a type (`{s}: T = value`)", .{ vname, vname });
                                continue;
                            }
                            if (head == .errors) {
                                try self.ctx.err(vpos, "error set members have no values; write `{s}`", .{vname});
                            } else if (!plain_enum) {
                                try self.ctx.errAt(ir.Valued.value(m), "{s} cannot give its variants values; only a plain enum can", .{if (generic) "a generic enum" else "an enum with payload variants"});
                            }
                            try self.noneMember(head, vname, vpos);
                            if (try self.reservedEnumMember(plain_enum, .variant, vname, vpos)) continue;
                            if (try self.checkDuplicateMember(&names, vname, vpos, sym_name)) continue;
                            const value = if (plain_enum) try self.enumValue(&values, name_node, ir.Valued.value(m)) else null;
                            try fields.append(self.ctx.allocator, .{ .name = vname, .ty = self.ctx.types.void_id, .decl_pos = vpos, .is_variant = true, .value = value });
                        },
                        .variant => {
                            if (!is_enum) {
                                try self.ctx.errAt(m, "only enums declare payload variants", .{});
                                continue;
                            }
                            const name_node = ir.Variant.name(m);
                            const vname = identAt(self.ctx.source, name_node).?;
                            try self.noneMember(head, vname, name_node.src.pos);
                            if (plain_enum) {
                                // `a()` of a plain enum: a bare variant, with
                                // its value.
                                if (try self.reservedEnumMember(plain_enum, .variant, vname, name_node.src.pos)) continue;
                                if (try self.checkDuplicateMember(&names, vname, name_node.src.pos, sym_name)) continue;
                                const value = try self.enumValue(&values, name_node, null);
                                try fields.append(self.ctx.allocator, .{ .name = vname, .ty = self.ctx.types.void_id, .decl_pos = name_node.src.pos, .is_variant = true, .value = value });
                                continue;
                            }
                            try self.resolveVariant(m, &fields, &names, sym_name, head == .errors);
                        },
                        .fun, .sub => {
                            if (head == .errors) {
                                try self.ctx.errAt(ir.get(m, .name), "an error set cannot declare methods; write a function that takes the error", .{});
                                continue;
                            }
                            const mname_node = ir.get(m, .name);
                            if (try self.reservedEnumMember(plain_enum, .method, identAt(self.ctx.source, mname_node) orelse "", mname_node.src.pos)) continue;
                            try self.checkDropName(m, if (is_enum) "an enum" else if (generic) "a generic object" else null);
                            try self.resolveMethod(m, isPubMember(node, m), sym_id, &fields, &names);
                        },
                        .none_value => {
                            const marker = ir.NoneValue.marker(m);
                            if (!std.mem.eql(u8, identAt(self.ctx.source, marker) orelse "", "none")) {
                                try self.ctx.errAt(marker, "a member line `name field == value` is the none of an object, written `none {s} == ...`", .{identAt(self.ctx.source, ir.NoneValue.field(m)) orelse "field"});
                            } else if (none_line != null) {
                                try self.ctx.errAt(m, "`{s}` names its none once", .{sym_name});
                            } else none_line = m;
                        },
                        .read, .write, .move => {
                            const n = identAt(self.ctx.source, ir.get(m, .operand)) orelse "name";
                            try self.ctx.err(sema.paramPos(m, 0), "sigil-prefixed member (`?{s}` / `!{s}` / `<{s}`) is not allowed in a nominal body; sigil-prefix sugar is only valid for a method's self, `@`", .{ n, n, n });
                        },
                        .drop_decl => {
                            if (head == .@"struct") {
                                try self.resolveDropDecl(m, sym_id, &fields);
                            } else {
                                const where: []const u8 = switch (head) {
                                    .errors => "error sets",
                                    .generic_struct => "generic objects",
                                    else => "enums",
                                };
                                try self.ctx.errAt(m, "`drop` bodies are only for non-generic objects, not {s}", .{where});
                            }
                        },
                        else => {},
                    }
                },
                else => {},
            }
        }

        const owned = try self.ctx.arena.allocator().dupe(Field, fields.items);
        self.ctx.symbols.items[sym_id].fields = owned;
        if (none_line) |line| try self.resolveNone(line, head, sym_id, owned);

        if (generic and self.part != .variants) try self.checkTypeParamNames(sym_id, members);
        if (head == .@"struct") {
            for (members) |m| {
                if (m.isKind(.drop_decl)) try self.enforceDropBody(ir.DropDecl.body(m));
            }
        }
    }

    /// `none id == 0` in the type `sym_id` of fields `fields`: the value
    /// its one field, an integer or a plain enum, never holds, which its
    /// optional holds for `none` (`SemContext.named_nones`). Only a
    /// non-generic object with one data field names one.
    fn resolveNone(self: *TypeResolver, line: Sexp, head: Tag, sym_id: SymbolId, fields: []const Field) Error!void {
        const name = self.ctx.symbols.items[sym_id].name;
        const field_node = ir.NoneValue.field(line);
        const fname = identAt(self.ctx.source, field_node) orelse return;
        if (head != .@"struct") {
            try self.ctx.errAt(line, "only an object names its none; `{s}` is {s}", .{ name, if (head == .generic_struct) "generic" else "an enum" });
            return;
        }
        var data: usize = 0;
        var field: ?Field = null;
        for (fields) |f| {
            if (f.is_method or f.is_variant) continue;
            data += 1;
            if (std.mem.eql(u8, f.name, fname)) field = f;
        }
        const f = field orelse {
            try self.ctx.errAt(field_node, "`{s}` has no field `{s}`", .{ name, fname });
            return;
        };
        if (data != 1) {
            try self.ctx.errAt(line, "an object names its none by its one field, and `{s}` has {d}", .{ name, data });
            return;
        }
        if (self.isPoison(f.ty)) return;
        const value_node = ir.NoneValue.value(line);
        var none: sema.NamedNone = .{ .field = f.name, .value = 0 };
        if (self.ctx.types.get(f.ty) == .int) {
            switch (sema.cteval.constIntBy(self.ctx, value_node, self.constNames())) {
                .value => |v| {
                    if (!sema.intFits(self.ctx, f.ty, v)) {
                        try self.ctx.errAt(value_node, "`{s}` is a `{s}`, which cannot hold {d}", .{ fname, try sema.formatType(self.ctx, f.ty), v });
                        return;
                    }
                    none.value = v;
                },
                else => {
                    try self.ctx.errAt(value_node, "the none of `{s}` is a constant integer", .{name});
                    return;
                },
            }
        } else if (sema.isPlainEnum(self.ctx, f.ty)) {
            const variant = if (value_node.isKind(.enum_lit)) identAt(self.ctx.source, ir.EnumLit.name(value_node)) else null;
            const enum_fields = (sema.nominalDecl(self.ctx, f.ty) orelse return).symbol().fields orelse return;
            const v = for (enum_fields) |ef| {
                if (ef.is_variant and variant != null and std.mem.eql(u8, ef.name, variant.?)) break ef;
            } else {
                try self.ctx.errAt(value_node, "the none of `{s}` is a variant of `{s}`: `.name`", .{ name, try sema.formatType(self.ctx, f.ty) });
                return;
            };
            none.value = v.value orelse 0;
            none.variant = v.name;
        } else {
            try self.ctx.errAt(field_node, "an object names its none by a field that is an integer or a plain enum; `{s}` is a `{s}`", .{ fname, try sema.formatType(self.ctx, f.ty) });
            return;
        }
        if (f.default) |d| if (std.meta.eql(sema.cteval.constIntBy(self.ctx, d, self.constNames()), .{ .value = none.value })) {
            try self.ctx.errAt(d, "`{s}`'s default is its none, which no `{s}` holds", .{ fname, name });
            return;
        };
        try self.ctx.named_nones.put(self.ctx.allocator, sym_id, none);
    }

    /// The types of a generic type's compile-time value parameters
    /// (`n: Int`), which are integers.
    fn resolveValueParams(self: *TypeResolver, tparams: Sexp) Error!void {
        for (tparams.items()) |p| {
            if (!p.isKind(.@":") or SymbolResolver.objectBound(self.ctx.source, p)) continue;
            const id = self.ctx.symbolOf(ir.get(p, .name)) orelse continue;
            const type_node = ir.get(p, .type);
            var ty = try self.resolveType(type_node);
            if (!self.isPoison(ty) and self.ctx.types.get(ty) != .int) {
                try self.ctx.errAt(type_node, "a compile-time value parameter of a type is an integer; `{s}` has the type `{s}`", .{ self.ctx.symbols.items[id].name, try sema.formatType(self.ctx, ty) });
                ty = self.ctx.types.invalid_id;
            }
            self.ctx.symbols.items[id].ty = ty;
        }
    }

    /// Whether `ty`, written `node` inside another type, is or holds a
    /// callable view, which no value holds. Reported.
    fn heldCallable(self: *TypeResolver, node: Sexp, ty: TypeId) Error!bool {
        if (!sema.holdsCallable(self.ctx, ty)) return false;
        try self.ctx.errAt(node, sema.held_callable, .{try sema.formatType(self.ctx, ty)});
        return true;
    }

    /// `ty`, written `node`, standing at `home` (`sema.misplaced`): a
    /// write view is decided at once, true when it is reported; a Cell
    /// once what every type holds is known. A type argument's Cell is
    /// decided with each instance (`checkGenericInstantiations`).
    pub fn misplacedAt(self: *TypeResolver, node: Sexp, ty: TypeId, home: sema.Home) Error!bool {
        if (self.isPoison(ty)) return false;
        if (try self.bareObject(node, ty, home)) return true;
        if (sema.objectCell(self.ctx, ty)) |cell| {
            try sema.objectUnbuiltError(self.ctx, self.ctx.startOf(node), sema.object_cell, .{try sema.formatType(self.ctx, cell)});
            return true;
        }
        if (sema.writeViewMisplaced(self.ctx, ty, home)) {
            try sema.reportWriteView(self.ctx, self.ctx.span(node), ty);
            return true;
        }
        // A frozen value lives only behind `*`, whose allocation holds it.
        if (sema.frozenMisplaced(self.ctx, ty, home)) {
            try self.ctx.errAt(node, sema.frozen_misplaced, .{try sema.formatType(self.ctx, ty)});
            return true;
        }
        // An actor's value lives only behind `*` or `~`, whose methods are
        // messages (a view of one is reported with its sigil, `resolveType`).
        if (sema.actorMisplaced(self.ctx, ty, home)) {
            try self.ctx.errAt(node, sema.actor_misplaced, .{try sema.formatType(self.ctx, ty)});
            return true;
        }
        switch (home) {
            .field, .handle, .viewed, .type_arg => {},
            .signature, .binding, .element, .optional => try self.checkWhenResolved(.{ .cell_home = .{ .node = node, .ty = ty, .home = home } }),
        }
        return false;
    }

    /// `?{Shape}?` or `!{Shape}!E`, `sexp`: a view's sigil over an API
    /// object with a suffix, `inner_node`, reads as the view of the
    /// suffixed object, which has no size of its own (a holding sigil,
    /// `^{Shape}?`, binds tighter than a suffix). The fix views the
    /// object first, `(?{Shape})?`. Reported.
    fn objectUnderSuffix(self: *TypeResolver, sexp: Sexp, inner_node: Sexp) Error!bool {
        const object = if (inner_node.isKind(.optional)) ir.get(inner_node, .type) else if (inner_node.isKind(.error_union)) ir.ErrorUnion.type(inner_node) else return false;
        if (!object.isKind(.api_object)) return false;
        const src = self.ctx.source;
        const whole = self.ctx.span(sexp);
        const inner = self.ctx.span(inner_node);
        const obj = self.ctx.span(object);
        const sigil = diag.textBetween(src, whole.start, inner.start);
        if (sigil.len != 1) return false;
        try self.ctx.errAt(sexp, "`{s}` reads as `{s}({s})`, and `{s}` has no size of its own: write `({s}{s}){s}`", .{
            diag.textOf(src, whole),
            sigil,
            diag.textOf(src, inner),
            diag.textOf(src, obj),
            sigil,
            diag.textOf(src, obj),
            diag.textBetween(src, obj.end, whole.end),
        });
        return true;
    }

    /// `{Shape}` at `home`, where it has no size of its own
    /// (`sema.Misplaced.unsized`). Reported.
    fn bareObject(self: *TypeResolver, node: Sexp, ty: TypeId, home: sema.Home) Error!bool {
        if (!sema.unsizedAt(self.ctx, ty, home)) return false;
        const shown = try sema.formatType(self.ctx, ty);
        try self.ctx.errAt(node, sema.object_unsized, .{ shown, shown, shown, shown, shown });
        return true;
    }

    /// `{Shape + Print}`: an API object's braces (docs/design/apis.md,
    /// Stages 4 and 5). They name one API of a program's own and, beside
    /// it, only `Owned`, `Print`, and `Clone`, which an object serves
    /// itself, and the crossing bound its form can use; each other name is
    /// reported with why. A handle's braces name no `Clone`, since its
    /// `+` counts; a `*{A + Syncs}` holds a frozen value, so no `Owned`;
    /// and a weak handle, which never crosses, no crossing bound.
    fn resolveApiObject(self: *TypeResolver, node: Sexp) Error!TypeId {
        const t = self.ctx.types;
        const src = self.ctx.source;
        const start = self.ctx.startOf(node);
        // The holding sigil written before the braces, for the fixes.
        const lead: u32 = if (start > 0 and std.mem.findScalar(u8, "?!^*~", src[start - 1]) != null) 1 else 0;
        const sigil: []const u8 = if (lead == 1) src[start - 1 .. start] else "?";
        const written = diag.textBetween(src, start - lead, self.ctx.span(node).end);
        var api: ?sema.ApiRef = null;
        var api_leaf: Sexp = .nil;
        var builtins: sema.Apis = .empty;
        var bad = false;
        // `Clone` in a handle's braces, reported once the API is known.
        var clone_leaf: Sexp = .nil;
        for (ir.ApiObject.apis(node)) |leaf| {
            const text = diag.textOf(src, self.ctx.span(leaf));
            // `{Source[Item: Int]}`: an associated type named.
            if (leaf.isKind(.generic_inst)) {
                const base = ir.GenericInst.name(leaf);
                const named = try apiNamed(self.ctx, self.scope, base);
                const assoc = switch (named) {
                    .user => |ref| if (sema.apiSymbol(self.ctx, ref)) |sym| sema.declaresAssoc(sym) else false,
                    .builtin => |b| b == .Iter,
                    .reported => {
                        bad = true;
                        continue;
                    },
                    .none => false,
                };
                if (assoc) {
                    try self.ctx.errAt(leaf, "an API object that names an associated type, `{s}`, is not built yet (docs/design/apis.md, Stage 4)", .{written});
                } else try self.ctx.errAt(leaf, "`{s}` names no API with an associated type; braces hold APIs, `?{{Shape}}`, and name an associated type only of an API that declares one", .{text});
                bad = true;
                continue;
            }
            switch (try apiNamed(self.ctx, self.scope, leaf)) {
                .builtin => |b| switch (b) {
                    // A handle's `+` adds a count, never a clone.
                    .Clone => if (sigil[0] == '*' or sigil[0] == '~') {
                        clone_leaf = leaf;
                    } else try self.namedOnce(leaf, &builtins, b, written),
                    .Owned, .Print => try self.namedOnce(leaf, &builtins, b, written),
                    .Copy => {
                        try self.ctx.errAt(leaf, "an API object never copies but as a view does: `?{{Shape}}` copies, `^{{Shape}}` moves; take `Copy` out of the braces", .{});
                        bad = true;
                    },
                    .Eq, .Hash, .Ord => {
                        try self.ctx.errAt(leaf, "two API objects may hide two types, which `{s}` cannot {s}; take `{s}` out of the braces", .{ if (b == .Ord) "<" else "==", if (b == .Ord) "order" else "compare", text });
                        bad = true;
                    },
                    .Num, .Integer, .Signed => {
                        try self.ctx.errAt(leaf, "`{s}` is provided by the built-in numbers alone, and an API object's methods are an API's of a program's own; take `{s}` out of the braces", .{ text, text });
                        bad = true;
                    },
                    // A crossing bound, where the form can use it: one
                    // spelling per meaning (docs/design/apis.md, Stage 5).
                    .Sends, .Syncs => switch (sigil[0]) {
                        '?' => if (b == .Sends) {
                            try self.ctx.errAt(leaf, "a read view goes to another task when its value syncs: write `?{{{s}}}`", .{try self.bracesWith(node, .Sends, .Syncs)});
                            bad = true;
                        } else try self.namedOnce(leaf, &builtins, b, written),
                        '!' => if (b == .Syncs) {
                            try self.ctx.errAt(leaf, "a write view is never read by two tasks at once: write `!{{{s}}}` for one that goes to another task", .{try self.bracesWith(node, .Syncs, .Sends)});
                            bad = true;
                        } else try self.namedOnce(leaf, &builtins, b, written),
                        '^' => try self.namedOnce(leaf, &builtins, b, written),
                        // A counted handle crosses by its count, atomic
                        // only for a frozen value, which many tasks read.
                        '*' => if (b == .Sends) {
                            try self.ctx.errAt(leaf, "a shared handle goes to another task when several tasks may read its value: write `*{{{s}}}`", .{try self.bracesWith(node, .Sends, .Syncs)});
                            bad = true;
                        } else try self.namedOnce(leaf, &builtins, b, written),
                        '~' => {
                            try self.ctx.errAt(leaf, "a weak handle never crosses: take `{s}` out of `{s}`", .{ @tagName(b), written });
                            bad = true;
                        },
                        else => {},
                    },
                    .Iter => {
                        try self.ctx.errAt(leaf, "`Iter` gives an `Item`, so an object of it names that type: `{s}{{Iter[Item: Int]}}`", .{sigil});
                        bad = true;
                    },
                },
                .user => |ref| {
                    if (api) |first| {
                        if (first.eql(ref)) {
                            try self.ctx.errAt(leaf, "`{s}` is named twice in `{s}`", .{ text, written });
                        } else {
                            const one = diag.textOf(src, self.ctx.span(api_leaf));
                            try self.ctx.errAt(leaf, "`{{{s} + {s}}}` names two APIs of a program's own, and an object has one table: declare `api Both: {s} + {s}` and write `{s}{{Both}}`", .{ one, text, one, text, sigil });
                        }
                        bad = true;
                        continue;
                    }
                    api = ref;
                    api_leaf = leaf;
                    // An API with `type Item` forms objects only with the type named.
                    if (sema.apiSymbol(self.ctx, ref)) |sym| if (sema.declaresAssoc(sym)) {
                        const item = sema.apiContext(self.ctx, ref).?.symbols.items[sym.type_params.?[1]].name;
                        try self.ctx.errAt(leaf, "`{s}` declares `type {s}`, so an object of it names that type: `{s}{{{s}[{s}: Int]}}`", .{ text, item, sigil, text, item });
                        bad = true;
                    };
                },
                .reported => bad = true,
                .none => {
                    bad = true;
                    if (try self.typeInBraces(leaf)) |kind| {
                        if (kind == .param) {
                            try self.ctx.errAt(leaf, "braces hold APIs, and `{s}` is a type parameter: write `[{s}: Shape]` and `{s}{s}`, or name an API, `{s}{{Shape}}`", .{ text, text, sigil, text, sigil });
                        } else {
                            const held = if (sigil[0] == '^') "a box of it" else "a view of it";
                            if (try self.providedApiText(leaf)) |provided| {
                                try self.ctx.errAt(leaf, "braces hold APIs, and `{s}` is a type: write `{s}{s}` for {s}, or name an API it provides, `{s}{{{s}}}`", .{ text, sigil, text, held, sigil, provided });
                            } else try self.ctx.errAt(leaf, "braces hold APIs, and `{s}` is a type: write `{s}{s}` for {s}, or name an API in the braces", .{ text, sigil, text, held });
                        }
                    } else try self.ctx.errAt(leaf, "`{s}` names no API; an API object's braces name an API the program declares with `api`, `{s}{{Shape}}`", .{ text, sigil });
                },
            }
        }
        if (bad) return t.invalid_id;
        const ref = api orelse {
            try self.ctx.errAt(node, "`{s}` names no API of a program's own, whose methods an object reaches: name one beside the built-in ones, `{s}{{Shape + {s}}}`", .{ written, sigil, diag.textOf(src, self.ctx.span(ir.ApiObject.apis(node)[0])) });
            return t.invalid_id;
        };
        const object: sema.ApiObject = .{ .api = ref, .builtins = builtins };
        if (clone_leaf != .nil) {
            try self.ctx.errAt(clone_leaf, "a `{s}{s}` is counted, so `+{s}` never clones its value: take `Clone` out of the braces", .{ sigil, try sema.objectSpelling(self.ctx, self.ctx.arena.allocator(), object), if (sigil[0] == '*') "s" else "w" });
            return t.invalid_id;
        }
        if (try self.handleBraces(node, sigil[0], object, written)) return t.invalid_id;
        return self.ctx.intern(.{ .api_object = object });
    }

    /// The braces `node` of a handle of an object, `*{...}` or `~{...}`,
    /// written `written`, against the holding they give
    /// (`sema.frozenObject`): a `*{A + Syncs}` holds a frozen value,
    /// which holds no view, so it names no `Owned`, and has no weak
    /// handle, so no `~{...}` names `Syncs` by its API. Reported.
    fn handleBraces(self: *TypeResolver, node: Sexp, sigil: u8, object: sema.ApiObject, written: []const u8) Error!bool {
        if (sigil != '*' and sigil != '~') return false;
        const bounds = sema.objectBounds(self.ctx, object);
        if (!bounds.contains(.Syncs)) return false;
        const a = self.ctx.arena.allocator();
        if (sigil == '~') {
            const api = try sema.apiName(self.ctx, object.api);
            try self.ctx.errAt(node, "`{s}` would be a weak handle of a frozen value: `{s}` builds on `Syncs`, so every `*{s}` holds one, which has no weak handle", .{ written, api, try sema.objectSpelling(self.ctx, a, object) });
            return true;
        }
        if (!object.builtins.contains(.Owned)) return false;
        var without = object;
        without.builtins.remove(.Owned);
        try self.ctx.errAt(node, "`*{s}` holds a frozen value, which holds no view: take `Owned` out of the braces", .{try sema.objectSpelling(self.ctx, a, without)});
        return true;
    }

    /// Built-in API `b` added to `builtins`, named by `leaf` in the braces
    /// `written`; named twice is reported.
    fn namedOnce(self: *TypeResolver, leaf: Sexp, builtins: *sema.Apis, b: sema.Api, written: []const u8) Error!void {
        if (builtins.contains(b)) try self.ctx.errAt(leaf, "`{s}` is named twice in `{s}`", .{ diag.textOf(self.ctx.source, self.ctx.span(leaf)), written });
        builtins.insert(b);
    }

    /// The names in the braces `node`, as written, with `drop` written
    /// `add` (once), for a fix: `Shape + Sends` as `Shape + Syncs`.
    fn bracesWith(self: *TypeResolver, node: Sexp, drop: sema.Api, add: sema.Api) Error![]const u8 {
        const a = self.ctx.arena.allocator();
        var out: std.ArrayList(u8) = .empty;
        const leaves = ir.ApiObject.apis(node);
        const has_add = for (leaves) |leaf| {
            if (std.mem.eql(u8, diag.textOf(self.ctx.source, self.ctx.span(leaf)), @tagName(add))) break true;
        } else false;
        for (leaves) |leaf| {
            var text = diag.textOf(self.ctx.source, self.ctx.span(leaf));
            if (std.mem.eql(u8, text, @tagName(drop))) {
                if (has_add) continue;
                text = @tagName(add);
            }
            if (out.items.len > 0) try out.appendSlice(a, " + ");
            try out.appendSlice(a, text);
        }
        return out.items;
    }

    /// What a name in an object's braces names when it is no API: a
    /// type, a type parameter, or neither (null).
    fn typeInBraces(self: *TypeResolver, leaf: Sexp) Error!?enum { type, param } {
        if (leaf.isKind(.member)) return if (foreignSymbol(self.ctx, self.scope, leaf)) |d| switch (d.sym.kind) {
            .nominal_type, .generic_type, .type_alias => .type,
            else => null,
        } else null;
        const name = identAt(self.ctx.source, leaf) orelse return null;
        if (std.mem.eql(u8, name, "Self")) return .param;
        for (self.nominal.type_params) |tp| {
            if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) return .param;
        }
        if (primitiveTypeId(self.ctx, name) != null or isBuiltinTypeName(self.ctx, name) or isNominalBuiltinName(name)) return .type;
        const id = self.ctx.lookup(self.scope, name) orelse return null;
        return switch (self.ctx.symbols.items[id].kind) {
            .generic_param => .param,
            .nominal_type, .generic_type, .type_alias => .type,
            else => null,
        };
    }

    /// The first API of a program's own that the type `leaf` names on
    /// its header, as the braces would name it; null when it names none.
    fn providedApiText(self: *TypeResolver, leaf: Sexp) Error!?[]const u8 {
        const name = identAt(self.ctx.source, leaf) orelse return null;
        const id = self.ctx.lookup(self.scope, name) orelse return null;
        const sym = self.ctx.symbols.items[id];
        if (sym.user_apis.len == 0) return null;
        return try sema.apiName(self.ctx, sym.user_apis[0]);
    }

    /// `*fun(...) -> R` / `*sub(...)`, function type `ty` written
    /// `fun_type`: an owned closure is a method on its own environment
    /// (docs/internals/INTERNALS.md, "Owned closures"), so its parameters and
    /// result stand where a function's do.
    fn ownedClosureSignature(self: *TypeResolver, fun_type: Sexp, ty: TypeId) Error!void {
        const f = self.ctx.types.get(ty).function;
        const is_fun_type = fun_type.isKind(.fun_type);
        const nodes: []const Sexp = if (is_fun_type) ir.FunType.params(fun_type).items() else &.{};
        for (f.params, 0..) |p, i| _ = try self.misplacedAt(if (i < nodes.len) nodes[i] else fun_type, p, .signature);
        if (f.is_sub) return;
        const at = if (is_fun_type and ir.FunType.returns(fun_type) != .nil) ir.FunType.returns(fun_type) else fun_type;
        _ = try self.misplacedAt(at, f.returns, .signature);
    }

    /// A field's type `ty`, written `node`: a callable view is not
    /// one. Reported.
    fn fieldCallable(self: *TypeResolver, node: Sexp, ty: TypeId) Error!bool {
        if (sema.callableFn(self.ctx, ty) == null) return false;
        try self.ctx.errAt(node, sema.held_callable, .{try sema.formatType(self.ctx, ty)});
        return true;
    }

    fn isPoison(self: *const TypeResolver, ty: TypeId) bool {
        return ty == self.ctx.types.invalid_id or ty == self.ctx.types.unknown_id;
    }

    /// A generic parameter may not take a name that means something else
    /// where it is used: a built-in or primitive type, `Self`, a
    /// module-level declaration (the generic type itself included), or a
    /// method of the type.
    fn checkTypeParamNames(self: *TypeResolver, sym_id: SymbolId, members: []const Sexp) Error!void {
        for (self.ctx.symbols.items[sym_id].type_params orelse &.{}) |tp| {
            const p = self.ctx.symbols.items[tp];
            if (isBuiltinName(self.ctx, p.name)) {
                try self.ctx.err(p.decl_pos, "generic parameter `{s}` has the name of a built-in type; use a different name, such as `T`", .{p.name});
            } else if (self.ctx.lookupInScopeOnly(sema.module_scope, p.name)) |decl| {
                try self.ctx.err(p.decl_pos, "generic parameter `{s}` has the same name as the module-level declaration `{s}`; use a different name", .{ p.name, p.name });
                try self.ctx.note(self.ctx.symbols.items[decl].decl_pos, "`{s}` declared here", .{p.name});
            } else for (members) |m| {
                if (!m.isKind(.fun) and !m.isKind(.sub)) continue;
                if (!std.mem.eql(u8, identAt(self.ctx.source, ir.get(m, .name)) orelse "", p.name)) continue;
                try self.ctx.err(p.decl_pos, "generic parameter `{s}` has the same name as a method of the type; use a different name", .{p.name});
                break;
            }
        }
    }

    /// The values a plain enum's variants have taken so far.
    const EnumValues = struct {
        /// The value of a variant without `= value`: the one after the
        /// previous variant's.
        next: Wide = 0,
        /// Each value taken -> the name of the variant that took it.
        seen: std.AutoHashMapUnmanaged(Wide, Sexp) = .empty,
        /// A value was rejected; the rest are not checked.
        failed: bool = false,
    };

    /// The value of a plain enum's variant named `name_node`, given by
    /// `value_node` or implicit: a constant integer that fits the
    /// emitted `enum(u32)` tag, which no other variant has. After a
    /// rejected value the rest are not checked, but every variant still
    /// has one, so the enum stays plain.
    fn enumValue(self: *TypeResolver, ev: *EnumValues, name_node: Sexp, value_node: ?Sexp) Error!Wide {
        const name = identAt(self.ctx.source, name_node).?;
        const value = blk: {
            const v = value_node orelse break :blk ev.next;
            if (ev.failed) break :blk ev.next;
            break :blk (try self.foldEnumValue(v, name)) orelse {
                ev.failed = true;
                break :blk ev.next;
            };
        };
        ev.next = value +| 1;
        if (ev.failed) return value;
        if (value < 0 or value > std.math.maxInt(u32)) {
            try self.ctx.errAt(value_node orelse name_node, "`{s}` has the value {d}, out of range: enum values run from 0 to {d}", .{ name, value, std.math.maxInt(u32) });
            ev.failed = true;
            return value;
        }
        const gop = try ev.seen.getOrPut(self.ctx.allocator, value);
        if (gop.found_existing) {
            const prev = identAt(self.ctx.source, gop.value_ptr.*).?;
            try self.ctx.errAt(name_node, "`{s}` has the value {d}, which `{s}` already has{s}", .{ name, value, prev, if (value_node != null) "" else " (a variant without `= value` takes the value after the previous variant's)" });
            try self.ctx.noteAt(gop.value_ptr.*, "`{s}` declared here", .{prev});
        } else gop.value_ptr.* = name_node;
        return value;
    }

    /// The value `= node` gives the variant `name`, as module constants
    /// are folded; null after a diagnostic.
    fn foldEnumValue(self: *TypeResolver, node: Sexp, name: []const u8) Error!?Wide {
        const what = "an enum value";
        const fold = sema.cteval.foldInt(self.ctx, node, ConstNames{ .ctx = self.ctx, .scope = sema.module_scope, .eval = self.ctx });
        switch (fold) {
            .value => |t| return t.v,
            .failed => {},
            .overflow, .mismatch => try self.reportFold(node, fold, what),
            .not_constant => if (sema.perTargetLeaf(self.ctx, node)) |leaf| {
                try self.ctx.errAt(node, "{s} must be known when Rig checks the program; " ++ sema.per_target_why, .{ what, try self.sourceText(leaf) });
            } else if (!node.isKind(.member) or !try self.memberNotCtInt(node, what)) {
                try self.ctx.errAt(node, "the value of `{s}` must be a constant integer", .{name});
            },
        }
        return null;
    }

    /// Reports a variant or error named `none`, declared at `pos` in a
    /// nominal of kind `head`: `.none` would read as `none`, the absent
    /// value of an optional, and in a `T?` of the enum could be taken
    /// for it. The member is still declared, so its uses draw no
    /// further errors.
    fn noneMember(self: *TypeResolver, head: Tag, name: []const u8, pos: u32) Error!void {
        if (!std.mem.eql(u8, name, "none")) return;
        try self.ctx.err(pos, "{s} cannot be named `none`: `none` is the absent value of an optional, and `.none` would read as it; choose another name", .{if (head == .errors) "an error" else "a variant"});
    }

    /// Whether `name`, a variant or a method declared at `pos` in an enum
    /// (`plain` when it has values), is one every plain enum has built
    /// in: `from_int` and `from_text`, named through the type as a
    /// variant is, and `text`, named through a value as a method is (a
    /// variant named `text` is `E.text`, and clashes with neither).
    /// Reported.
    fn reservedEnumMember(self: *TypeResolver, plain: bool, kind: enum { variant, method }, name: []const u8, pos: u32) Error!bool {
        if (!plain) return false;
        if (std.mem.eql(u8, name, "from_int") or std.mem.eql(u8, name, "from_text")) {
            try self.ctx.err(pos, "`{s}` is built into every plain enum", .{name});
            return true;
        }
        if (kind == .method and std.mem.eql(u8, name, "text")) {
            try self.ctx.err(pos, "`text` is built into every plain enum: `e.text` is the name of `e`'s variant; give the method another name", .{});
            return true;
        }
        return false;
    }

    /// Whether `name`, declared at `pos`, names an earlier member of
    /// `owner` (`names`: each member's name -> where it is declared).
    /// Reported.
    fn checkDuplicateMember(self: *TypeResolver, names: *std.StringHashMapUnmanaged(u32), name: []const u8, pos: u32, owner: []const u8) Error!bool {
        if (std.mem.eql(u8, name, "@")) {
            try self.ctx.err(pos, "`@` is a method's self and names nothing else", .{});
            return true;
        }
        const gop = try names.getOrPut(self.ctx.allocator, name);
        if (!gop.found_existing) {
            gop.value_ptr.* = pos;
            return false;
        }
        try self.ctx.err(pos, "duplicate member `{s}` in `{s}`", .{ name, owner });
        try self.ctx.note(gop.value_ptr.*, "first declared here", .{});
        return true;
    }

    /// A member of an error set (`in_errors`) may give a field a
    /// default, so a field added later breaks no member built by name.
    fn resolveVariant(self: *TypeResolver, variant: Sexp, fields: *std.ArrayList(Field), names: *std.StringHashMapUnmanaged(u32), owner: []const u8, in_errors: bool) Error!void {
        const name_node = ir.Variant.name(variant);
        const vname = identAt(self.ctx.source, name_node).?;
        const vpos = name_node.src.pos;
        if (try self.checkDuplicateMember(names, vname, vpos, owner)) return;
        var payload: std.ArrayList(Field) = .empty;
        defer payload.deinit(self.ctx.allocator);
        var payload_names: std.StringHashMapUnmanaged(u32) = .empty;
        defer payload_names.deinit(self.ctx.allocator);
        {
            for (ir.Variant.params(variant).items()) |p| {
                const defaulted = in_errors and p.isKind(.default);
                if (!p.isKind(.@":") and !defaulted) {
                    if (p.isKind(.default)) {
                        try self.ctx.errAt(ir.Default.name(p), "variant payload fields cannot have defaults", .{});
                        continue;
                    }
                    try self.ctx.errAt(p, "variant payload fields need types (`name: T`)", .{});
                    continue;
                }
                const field_name = ir.get(p, .name);
                const fname = identAt(self.ctx.source, field_name) orelse continue;
                if (try self.checkDuplicateMember(&payload_names, fname, srcPos(field_name, 0), vname)) continue;
                var fty = try self.resolveFieldType(ir.get(p, .type));
                if (try self.fieldCallable(ir.get(p, .type), fty) or try self.misplacedAt(ir.get(p, .type), fty, .field)) fty = self.ctx.types.invalid_id;
                try payload.append(self.ctx.allocator, .{
                    .name = fname,
                    .ty = fty,
                    .decl_pos = srcPos(field_name, 0),
                    .default = if (defaulted) ir.Default.value(p) else null,
                });
            }
        }
        try fields.append(self.ctx.allocator, .{
            .name = vname,
            .ty = self.ctx.types.void_id,
            .decl_pos = vpos,
            .payload = try self.ctx.arena.allocator().dupe(Field, payload.items),
            .is_variant = true,
        });
    }

    /// Whether `member`, a field or method of the type `ty`, is declared
    /// `pub`: its name is in the type's `pubs` group.
    fn isPubMember(ty: Sexp, member: Sexp) bool {
        return rig.Parser.inNames(ir.get(ty, .pubs), rig.Parser.memberName(member));
    }

    /// Whether `member`, a field of the type `ty`, is declared `pub ?name:
    /// T`: its name is in the type's `read_only` group.
    fn isReadOnlyMember(ty: Sexp, member: Sexp) bool {
        return rig.Parser.inNames(ir.get(ty, .read_only), rig.Parser.memberName(member));
    }

    /// The method `node`, declared `pub` (`is_pub`) or not.
    fn resolveMethod(self: *TypeResolver, node: Sexp, is_pub: bool, nominal_sym: SymbolId, fields: *std.ArrayList(Field), names: *std.StringHashMapUnmanaged(u32)) Error!void {
        const name = ir.get(node, .name);
        const mname = identAt(self.ctx.source, name).?;
        const mpos = name.src.pos;
        const owner = self.ctx.symbols.items[nominal_sym].name;
        if (try self.checkDuplicateMember(names, mname, mpos, owner)) return;
        // The prelude declares a built-in type's methods the compiler
        // does not implement, so no call means one where it meant the
        // other.
        if (sema.builtinOwnerOf(self.ctx, nominal_sym)) |o| if (sema.builtinMethodNamed(self.ctx, o, mname)) {
            try self.ctx.err(mpos, "`{s}.{s}` is a method the compiler implements on `{s}`; the prelude declares only methods `{s}` does not have", .{ o.shown(), mname, o.shown(), o.shown() });
            return;
        };
        // A method under bounds on its type's parameters is resolved over
        // its own (`sema.OwnerMethod`), which allow what its bounds do.
        const own = self.ctx.owner_methods.get(mpos);
        const outer = self.nominal;
        if (own) |o| {
            const tparams = self.ctx.symbols.items[nominal_sym].type_params.?;
            for (o.params, tparams, 0..) |p, t, i| {
                self.ctx.symbols.items[p].ty = self.ctx.symbols.items[t].ty;
                try self.ctx.implications.append(self.ctx.allocator, .{ .param = p, .generic = self.ctx.ref(nominal_sym), .index = @intCast(i) });
            }
            self.nominal = try sema.methodContext(self.ctx, nominal_sym, mpos);
        }
        const fn_ty = try self.resolveFunction(node, nominal_sym);
        const marked = rig.markerOf(node) == .@"inline";
        if (marked) try self.ctx.inline_decls.put(self.ctx.allocator, mpos, node);
        const params = ir.get(node, .params);
        for (params.items(), 0..) |p, i| {
            if (i == 0) continue;
            if (self.isSelfParam(p)) {
                try self.ctx.err(sema.paramPos(p, mpos), "self, `@`, must be the first parameter of a method", .{});
            }
            if (p.isKind(.read) or p.isKind(.write) or p.isKind(.move)) {
                try self.ctx.err(sema.paramPos(p, mpos), "sigil-prefixed parameter sugar (`?@` / `!@` / `<@`) is only allowed at the first parameter position", .{});
            }
        }
        const self_mode: SelfMode = if (params.items().len > 0 and self.isSelfParam(params.items()[0]))
            self.classifySelf(fn_ty)
        else
            .none;
        self.nominal = outer;
        const is_constant = node.isKind(.fun) and params == .nil and ir.get(node, .tparams) == .nil;
        if (is_constant) try self.ctx.constant_names.put(self.ctx.allocator, mname, {});
        try fields.append(self.ctx.allocator, .{
            .name = mname,
            .ty = fn_ty,
            .decl_pos = mpos,
            .is_method = true,
            .is_constant = is_constant,
            .own = own orelse &.{},
            .is_pub = is_pub,
            .outside = (node.isKind(.fun) or node.isKind(.sub)) and ir.get(node, .outside) != .nil,
            .inline_marked = marked,
            .self_mode = self_mode,
        });
        const f = &fields.items[fields.items.len - 1];
        f.ty = fn_ty;
        try self.methodParams(f, params);
    }

    /// Reject method `node` when it is named `drop` and takes only self: it
    /// reads as a `drop` body, and never runs by itself. `bodyless` says
    /// what declares it where no `drop` body can stand.
    fn checkDropName(self: *TypeResolver, node: Sexp, bodyless: ?[]const u8) Error!void {
        const name = ir.get(node, .name);
        const params = ir.get(node, .params).items();
        if (params.len != 1 or !self.isSelfParam(params[0]) or !std.mem.eql(u8, identAt(self.ctx.source, name) orelse "", "drop")) return;
        const what = "a method named `drop` that takes only self never runs by itself";
        if (bodyless) |where|
            try self.ctx.errAt(name, what ++ ", and {s} has no `drop` body: name the method something else, such as `close`", .{where})
        else
            try self.ctx.errAt(name, what ++ ": a `drop` body is written `drop(!@)`, with no `sub` or `fun`; name a method to call something else, such as `close`", .{});
    }

    /// Method `f`'s parameters as a call reads them: their names, their
    /// defaults, which are durations, and which belong to a group, from
    /// its signature `f.ty` and `params` as written.
    fn methodParams(self: *TypeResolver, f: *Field, params: Sexp) Error!void {
        f.param_names = try self.paramNames(params);
        f.param_defaults = try self.paramDefaults(f.ty, params);
        f.param_durations = try self.paramDurations(f.ty, params);
        f.has_groups = try self.paramGroups(f.ty, params, f.decl_pos);
    }

    /// The self of a method the prelude declares on `List[T]`, whose
    /// `T` is the method's first compile-time parameter
    /// (`Parser.builtinOwnerMethod`): `?@` is its elements as a read
    /// slice, `[]T`, and `!@` as a write slice, `![]T`, so a List, an
    /// array, and a slice are each a self; `<@` is the List.
    fn builtinListSelf(self: *TypeResolver, h: parser.Tag, pos: u32) Error!TypeId {
        const elem_sym = if (self.implying.len > 0) self.implying[0] else sema.symbol_invalid;
        if (elem_sym == sema.symbol_invalid or self.ctx.symbols.items[elem_sym].kind == .param) {
            try self.ctx.err(pos, "a method of a List names its element type first: `fun List[T].name(...)`", .{});
            return self.ctx.types.invalid_id;
        }
        self.ctx.symbols.items[elem_sym].flags.self_elem = true;
        const elem = try self.ctx.intern(.{ .type_var = self.ctx.ref(elem_sym) });
        const slice = try self.ctx.intern(.{ .slice = .{ .elem = elem } });
        return switch (h) {
            .read => slice,
            .write => self.ctx.intern(.{ .write_view = slice }),
            else => self.ctx.intern(.{ .parameterized_nominal = .{ .sym = self.ctx.builtins.list, .args = try self.ctx.dupeIds(&.{elem}) } }),
        };
    }

    /// How a method takes self, from the type `?@`, `!@`, or `<@`
    /// gave it (`resolveParamType`): `?Self`, `!Self`, or `Self`.
    fn classifySelf(self: *TypeResolver, fn_ty_id: TypeId) SelfMode {
        const fn_ty = self.ctx.types.get(fn_ty_id);
        if (fn_ty != .function or fn_ty.function.params.len == 0) return .none;
        const first = fn_ty.function.params[0];
        return switch (self.ctx.types.get(first)) {
            .read_view => .read,
            .write_view => .write,
            .nominal => |r| if (self.ctx.owns(r) or first == self.nominal.self_type) .value else .none,
            .parameterized_nominal => .value,
            // `add String`'s `?@`: a `?String` is a view of text.
            .string_view => if (self.nominal.self_type == self.ctx.types.string_id) .read else .none,
            // The prelude's `List[T]` method's `?@`: its elements.
            .slice => if (sema.builtinOwnerOf(self.ctx, self.nominal.sym) == .list) .read else .none,
            // An API's or an addition's `<@`: its `Self`.
            else => if (first == self.nominal.self_type) .value else .none,
        };
    }

    fn resolveDropDecl(self: *TypeResolver, node: Sexp, nominal_sym: SymbolId, fields: *std.ArrayList(Field)) Error!void {
        const pos = self.ctx.startOf(node);
        for (fields.items) |f| {
            if (f.is_drop_method) {
                try self.ctx.err(pos, "duplicate `drop` declaration on this object; an object has at most one `drop`", .{});
                return;
            }
        }
        const params = ir.DropDecl.params(node);
        const count: usize = params.items().len;
        var ptys: [1]TypeId = undefined;
        for (params.items(), 0..) |p, i| {
            const pty = try self.resolveParamType(p);
            if (i == 0) ptys[0] = pty;
            if (sema.paramNameNode(p)) |pn| {
                if (self.ctx.symbolOf(pn)) |pid| self.ctx.symbols.items[pid].ty = pty;
            }
        }
        if (count != 1) {
            try self.ctx.err(pos, "`drop` takes exactly one parameter, self: `drop(!@)`; got {d}", .{count});
            return;
        }
        const first = params.items()[0];
        if (!self.isSelfParam(first)) {
            try self.ctx.err(sema.paramPos(first, pos), "`drop` takes self: `drop(!@)`", .{});
            return;
        }
        const pty = self.ctx.types.get(ptys[0]);
        const ok = pty == .write_view and blk: {
            break :blk switch (self.ctx.types.get(pty.write_view)) {
                .nominal => |s| s == self.ctx.ref(nominal_sym),
                else => false,
            };
        };
        if (!ok) {
            try self.ctx.err(sema.paramPos(first, pos), "`drop` takes a write view of self: `drop(!@)`", .{});
            return;
        }
        const fn_ty = try self.ctx.intern(.{ .function = .{
            .params = try self.ctx.dupeIds(&ptys),
            .returns = self.ctx.types.void_id,
            .is_sub = true,
        } });
        try fields.append(self.ctx.allocator, .{
            .name = "drop",
            .ty = fn_ty,
            .decl_pos = pos,
            .is_method = true,
            .self_mode = .write,
            .is_drop_method = true,
        });
    }

    /// Inside `drop`, the body runs before the generated field drops, so
    /// it must not consume or replace `@`.
    fn enforceDropBody(self: *TypeResolver, body: Sexp) Error!void {
        const head = body.kind() orelse return;
        switch (head) {
            .drop => if (self.isSelf(ir.Drop.target(body))) {
                try self.ctx.errAt(ir.Drop.target(body), "cannot drop `@` inside its own drop body; the binding is being destroyed by the runtime", .{});
            },
            .move => if (self.isSelf(ir.Move.operand(body))) {
                try self.ctx.errAt(ir.Move.operand(body), "cannot move `@` out of its own drop body; the binding is being destroyed by the runtime", .{});
            },
            .@"return" => if (self.isSelf(ir.Return.value(body))) {
                try self.ctx.errAt(ir.Return.value(body), "cannot return `@` from its own drop body", .{});
            },
            .set => if (self.isSelf(ir.Set.target(body))) {
                try self.ctx.errAt(ir.Set.target(body), "cannot reassign `@` inside its own drop body; dropping the old value would run this body again", .{});
            },
            else => {},
        }
        for (rig.children(body)) |c| try self.enforceDropBody(c);
    }

    fn isSelf(self: *TypeResolver, node: Sexp) bool {
        return std.mem.eql(u8, identAt(self.ctx.source, node) orelse "", "@");
    }

    fn isSelfParam(self: *TypeResolver, param: Sexp) bool {
        return std.mem.eql(u8, sema.paramName(self.ctx.source, param) orelse "", "@");
    }

    // ---- type expressions ---------------------------------------------------

    /// `(item_type h)`, which only a chain's rewrite writes
    /// (`Parser.elaborateChains`): what the hidden binding `h` gives each
    /// step. A held source gives its items, as `for x in h` binds them
    /// (an iterator's `next`, a List's, array's, or slice's elements read
    /// as a `for` reads them); a bound closure, its result; any other
    /// binding, its own type.
    fn chainItemType(self: *TypeResolver, leaf: Sexp) Error!TypeId {
        const t = self.ctx.types;
        const name = identAt(self.ctx.source, leaf) orelse return t.invalid_id;
        const id = self.ctx.lookup(self.scope, name) orelse return t.invalid_id;
        try self.ctx.recordName(leaf, id);
        const ty = self.ctx.symbols.items[id].ty;
        const peeled = sema.unwrapViews(self.ctx, ty);
        switch (t.get(peeled)) {
            .function => |f| return switch (t.get(f.returns)) {
                .fallible => |fl| fl.ok,
                else => f.returns,
            },
            .slice => |sl| return self.readItem(sl.elem),
            .array => |arr| return self.readItem(arr.elem),
            .range => |r| return r,
            else => {},
        }
        if (sema.listElem(self.ctx, peeled)) |elem| return self.readItem(elem);
        switch (try sema.iterItem(self.ctx, peeled)) {
            .item => |item| return item,
            else => return ty,
        }
    }

    /// An element a `for` reads: a copy of plain data, a read view of
    /// anything else.
    fn readItem(self: *TypeResolver, elem: TypeId) Error!TypeId {
        if (sema.copies(self.ctx, elem) == .yes) return elem;
        return self.ctx.intern(.{ .read_view = elem });
    }

    /// `Item` alone, at `node` in an API built on one that declares `type
    /// Item`: reported, with the name it has there. An API writes only its
    /// own associated types alone.
    fn bareAssoc(self: *TypeResolver, node: Sexp, name: []const u8) Error!bool {
        if (self.nominal.isEmpty()) return false;
        const base = switch (self.ctx.types.get(self.nominal.self_type)) {
            .type_var => |p| self.ctx.localSym(p),
            else => return false,
        };
        if (try sema.assocApiOf(self.ctx, base, name) == .none) return false;
        try self.ctx.errAt(node, "`{s}` alone is an associated type this API declares, and it takes this one from an API it builds on, whose name here is `Self.{s}`", .{ name, name });
        return true;
    }

    pub fn resolveType(self: *TypeResolver, sexp: Sexp) Error!TypeId {
        const t = self.ctx.types;
        switch (sexp) {
            .nil => return t.void_id,
            .src => |s| {
                const name = identAt(self.ctx.source, sexp).?;
                // The keyword `error` is the type of an error of any set.
                if (std.mem.eql(u8, name, "error")) return t.any_error_id;
                if (std.mem.eql(u8, name, never_name)) {
                    try self.ctx.errAt(sexp, "`Never` stands only as a function's whole result, `-> Never`: no value has that type", .{});
                    return t.invalid_id;
                }
                if (primitiveTypeId(self.ctx, name)) |id| return id;
                if (sizedTypeId(self.ctx, name)) |id| return try id;
                if (!self.nominal.isEmpty()) {
                    if (std.mem.eql(u8, name, "Self")) return self.nominal.self_type;
                    for (self.nominal.type_params) |tp| {
                        if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) {
                            try self.ctx.recordName(sexp, tp);
                            if (self.ctx.symbols.items[tp].kind == .param) {
                                try self.ctx.err(s.pos, "`{s}` is a compile-time value, not a type", .{name});
                                return t.invalid_id;
                            }
                            return self.ctx.intern(.{ .type_var = self.ctx.ref(tp) });
                        }
                    }
                }
                if (self.ctx.lookup(self.scope, name)) |id| {
                    const sym = self.ctx.symbols.items[id];
                    switch (sym.kind) {
                        .nominal_type => {
                            try self.ctx.recordName(sexp, id);
                            return self.ctx.intern(.{ .nominal = self.ctx.ref(id) });
                        },
                        .type_alias => {
                            try self.ctx.recordName(sexp, id);
                            return self.resolveAlias(id);
                        },
                        .generic_type => {
                            if (try self.bareAssoc(sexp, name)) return t.invalid_id;
                            const arity = if (sym.type_params) |tps| tps.len else 0;
                            try self.ctx.err(s.pos, "generic type `{s}` requires type arguments; write `{s}[{s}]`", .{ name, name, if (arity > 1) "T, ..." else "T" });
                            return t.invalid_id;
                        },
                        // A function's own type parameter (`T` in `fun max[T]`).
                        .generic_param => {
                            try self.ctx.recordName(sexp, id);
                            return self.ctx.intern(.{ .type_var = self.ctx.ref(id) });
                        },
                        .api => {
                            try self.ctx.err(s.pos, api_not_type, .{ name, name, name });
                            return t.invalid_id;
                        },
                        else => {
                            try self.ctx.err(s.pos, "`{s}` is not a type", .{name});
                            return t.invalid_id;
                        },
                    }
                }
                if (try self.bareAssoc(sexp, name)) return t.invalid_id;
                const hint = try self.typeHint(name, s.pos);
                try self.ctx.errFix(s.pos, hint.row, "use of unbound type `{s}`{s}", .{ name, hint.says });
                return t.invalid_id;
            },
            .list => {
                const head = sexp.kind() orelse return t.invalid_id;
                switch (head) {
                    .item_type => return self.chainItemType(ir.get(sexp, .name)),
                    .field_of => return self.groupFieldType(sexp),
                    .item_value => {
                        const item = try self.chainItemType(ir.get(sexp, .name));
                        return switch (t.get(item)) {
                            .read_view => |inner| if (sema.copies(self.ctx, inner) == .yes) inner else item,
                            else => item,
                        };
                    },
                    .error_union => {
                        const inner = try self.resolveType(ir.ErrorUnion.type(sexp));
                        const ty = try self.ctx.intern(.{ .fallible = .{ .ok = inner } });
                        try self.ctx.errAt(sexp, "a fallible type `{s}` stands only where a call's result is named: a function's return type, or a task's, `Task[T!]`", .{try sema.formatType(self.ctx, ty)});
                        return t.invalid_id;
                    },
                    .optional, .read_view, .write_view, .weak, .slice => {
                        const inner_node = if (head == .weak) ir.Weak.operand(sexp) else ir.get(sexp, .type);
                        if ((head == .read_view or head == .write_view) and try self.objectUnderSuffix(sexp, inner_node)) return t.invalid_id;
                        const inner = try self.resolveType(inner_node);
                        if (inner == t.invalid_id) return t.invalid_id;
                        if (try self.heldCallable(inner_node, inner)) return t.invalid_id;
                        const home: sema.Home = switch (head) {
                            .optional => .optional,
                            .read_view, .write_view => .viewed,
                            .weak => .handle,
                            else => .element,
                        };
                        // `?Actor[T]`: a view of an actor views its handle.
                        if (home == .viewed and sema.actorMisplaced(self.ctx, inner, home)) {
                            try self.ctx.errAt(sexp, sema.actor_viewed, .{ if (head == .read_view) "?" else "!", try sema.formatType(self.ctx, inner) });
                            return t.invalid_id;
                        }
                        if (try self.misplacedAt(inner_node, inner, home)) return t.invalid_id;
                        // Nothing makes a write view of a read view's place
                        // (`sema.writesView`).
                        if (head == .write_view and inner == t.string_view_id) {
                            try self.ctx.errAt(sexp, sema.write_text_view, .{});
                            return t.invalid_id;
                        }
                        if (head == .write_view and self.ctx.types.get(inner) == .read_view) {
                            const shown = try sema.formatType(self.ctx, inner);
                            try self.ctx.errAt(sexp, sema.write_read_view, .{ shown, shown });
                            return t.invalid_id;
                        }
                        // `?fun(...)` written as such is a callable
                        // view; a `?T` of a function type is a read
                        // view of a function value.
                        if (head == .read_view and inner_node.isKind(.fun_type)) return sema.callableOfFn(self.ctx, inner);
                        if (head == .weak and sema.isReadOrWriteView(self.ctx, inner)) return self.handleOfView(sexp, inner);
                        if (head == .weak) try sema.requireHandleOf(self.ctx, self.nominal, self.body, inner, self.ctx.startOf(sexp), "`~`");
                        return self.ctx.intern(switch (head) {
                            .optional => .{ .optional = inner },
                            .read_view => .{ .read_view = inner },
                            .write_view => .{ .write_view = inner },
                            .weak => .{ .weak = inner },
                            else => .{ .slice = .{ .elem = inner } },
                        });
                    },
                    .shared => {
                        const inner_node = ir.Shared.type(sexp);
                        const inner = try self.resolveType(inner_node);
                        if (inner == t.invalid_id) return t.invalid_id;
                        if (try self.heldCallable(inner_node, inner) or try self.misplacedAt(inner_node, inner, .handle)) return t.invalid_id;
                        if (sema.heapStacked(self.ctx, inner)) {
                            try self.ctx.errAt(sexp, sema.heap_stacked, .{try self.stackedSpelling('*', inner)});
                            return t.invalid_id;
                        }
                        if (sema.isReadOrWriteView(self.ctx, inner)) return self.handleOfView(sexp, inner);
                        if (self.ctx.types.get(inner) == .function) try self.ownedClosureSignature(inner_node, inner);
                        try sema.requireHandleOf(self.ctx, self.nominal, self.body, inner, self.ctx.startOf(sexp), "`*`");
                        return self.ctx.intern(.{ .shared = inner });
                    },
                    .array_type => {
                        if (rig.inferredLength(self.ctx.source, sexp)) return self.lengthWithoutValue(sexp);
                        const len = try self.resolveCtInt(ir.ArrayType.size(sexp), .array_len);
                        const elem_node = ir.ArrayType.type(sexp);
                        const elem = try self.resolveType(elem_node);
                        if (self.isPoison(len) or try self.heldCallable(elem_node, elem) or try self.misplacedAt(elem_node, elem, .element)) return t.invalid_id;
                        const ty = try self.ctx.intern(.{ .array = .{ .elem = elem, .len = len } });
                        // Once every type's contents are known, a type too
                        // large is poison.
                        const ready = self.ctx.contents_ready;
                        if (ready and !try sema.checkArrayBytes(self.ctx, self.ctx.startOf(sexp), ty)) return t.invalid_id;
                        try self.checkWhenResolved(.{ .array = .{ .node = elem_node, .elem = elem, .at = sexp, .ty = if (ready) null else ty } });
                        return ty;
                    },
                    .fun_type => {
                        var ps: std.ArrayList(TypeId) = .empty;
                        defer ps.deinit(self.ctx.allocator);
                        for (ir.FunType.params(sexp).items()) |p| {
                            const pty = try self.resolveType(p);
                            try ps.append(self.ctx.allocator, if (try self.bareObject(p, pty, .signature)) t.invalid_id else pty);
                        }
                        const ret = if (ir.FunType.fails(sexp) != .nil)
                            try self.ctx.intern(.{ .fallible = .{ .ok = t.void_id, .set = try self.resolveFailSet(rig.failSet(ir.FunType.fails(sexp))) } })
                        else
                            try self.resolveReturnType(ir.FunType.returns(sexp));
                        if (try self.bareObject(ir.FunType.returns(sexp), ret, .signature)) return t.invalid_id;
                        // A function type returning nothing is spelled as a `sub`'s.
                        if (ir.FunType.returns(sexp) != .nil and sema.returnsNothing(self.ctx, ret)) {
                            try self.ctx.errAt(ir.FunType.returns(sexp), "a function type that returns nothing is a `sub` type: `sub(...){s}`", .{if (ret == t.void_id) "" else "!"});
                        }
                        return self.ctx.intern(.{ .function = .{
                            .params = try self.ctx.dupeIds(ps.items),
                            .returns = ret,
                            .is_sub = sema.returnsNothing(self.ctx, ret),
                        } });
                    },
                    .boxed => {
                        const inner_node = ir.Boxed.type(sexp);
                        const inner = try self.resolveType(inner_node);
                        if (sema.containsPoison(self.ctx, inner) or try self.heldCallable(inner_node, inner)) return t.invalid_id;
                        if (self.ctx.types.get(inner) == .function) {
                            try self.ctx.errAt(sexp, sema.boxed_function, .{});
                            return t.invalid_id;
                        }
                        if (sema.heapStacked(self.ctx, inner)) {
                            try self.ctx.errAt(sexp, sema.heap_stacked, .{try self.stackedSpelling('^', inner)});
                            return t.invalid_id;
                        }
                        return self.boxOf(inner, self.ctx.startOf(sexp));
                    },
                    .generic_inst => return self.resolveGenericInst(sexp),
                    .api_object => return self.resolveApiObject(sexp),
                    .member => {
                        if (try self.assocMember(sexp)) |ty| return ty;
                        return self.resolveQualified(ir.Member.object(sexp), ir.Member.name(sexp));
                    },
                    // Several results are a function's, after its `->`
                    // (`resolveReturnType`), and no value's type.
                    .results_type => {
                        try self.ctx.errAt(sexp, "`{s}` is a function's results, not a type a value can have: name an object for a stored pair", .{diag.textOf(self.ctx.source, self.ctx.span(sexp))});
                        return t.invalid_id;
                    },
                    else => {
                        try self.ctx.errAt(sexp, "unsupported type expression", .{});
                        return t.invalid_id;
                    },
                }
            },
            else => return t.invalid_id,
        }
    }

    /// Where a compile-time integer in a type goes: an array length, or
    /// a generic type's value parameter.
    pub const CtIntUse = union(enum) {
        array_len,
        arg: struct { param: SymbolRef, owner: []const u8, index: usize },
    };

    /// A compile-time integer in a type: an array length (`[n]T`) or a
    /// generic type's value argument (`Ring[Int, 4]`). An integer, a
    /// constant, or arithmetic on them is folded to a `ct_value`; a
    /// compile-time integer parameter is its `ct_param`, and each value
    /// it takes is checked (`Requirement.array_len`). Poison after a
    /// diagnostic.
    pub fn resolveCtInt(self: *TypeResolver, node: Sexp, use: CtIntUse) Error!TypeId {
        const t = self.ctx.types;
        const what: []const u8 = if (use == .array_len) "an array length" else "a compile-time argument";
        try self.recordCtNames(node);
        if (use == .arg and self.namesType(node)) {
            try self.ctx.errAt(node, "compile-time argument {d} of `{s}` is a value of type `{s}`, not a type", .{ use.arg.index + 1, use.arg.owner, try sema.formatType(self.ctx, sema.symbolAt(self.ctx, use.arg.param).ty) });
            return t.invalid_id;
        }
        const folded = (try self.ctIntOf(node, what)) orelse return t.invalid_id;
        const ct = folded.ty;
        const param_ty = if (use == .arg) sema.symbolAt(self.ctx, use.arg.param).ty else t.int_id;
        // A value argument has its parameter's type, as in an expression.
        if (use == .arg and folded.int != null and !self.isPoison(param_ty)) {
            const ty = try self.ctx.intern(.{ .int = folded.int.? });
            if (ty != param_ty) {
                const got = try sema.formatType(self.ctx, ty);
                const want = try sema.formatType(self.ctx, param_ty);
                try self.ctx.errAt(node, "compile-time argument {d} of `{s}` is `{s}`, {s} `{s}`; `{s}` takes {s} `{s}`", .{ use.arg.index + 1, use.arg.owner, try self.sourceText(node), an(got), got, sema.symbolAt(self.ctx, use.arg.param).name, an(want), want });
                return t.invalid_id;
            }
        }
        switch (self.ctx.types.get(ct)) {
            .ct_value => |v| switch (use) {
                .array_len => if (v.int < 0 or v.int > sema.max_array_len) {
                    try self.ctx.errAt(node, "array length {d} is out of range: an array length runs from 0 to {d}", .{ v.int, sema.max_array_len });
                    return t.invalid_id;
                },
                .arg => |a| if (!self.isPoison(param_ty) and !sema.intFits(self.ctx, param_ty, v.int)) {
                    const ty = try sema.formatType(self.ctx, param_ty);
                    try self.ctx.errAt(node, "compile-time argument {d} of `{s}` is `{d}`, which `{s}`, {s} `{s}`, cannot hold", .{ a.index + 1, a.owner, v.int, sema.symbolAt(self.ctx, a.param).name, an(ty), ty });
                    return t.invalid_id;
                },
            },
            .ct_param => |sym| {
                const ty = sema.symbolAt(self.ctx, sym).ty;
                if (use == .arg and !self.isPoison(param_ty) and !self.isPoison(ty) and ty != param_ty) {
                    const got = try sema.formatType(self.ctx, ty);
                    const want = try sema.formatType(self.ctx, param_ty);
                    try self.ctx.errAt(node, "compile-time argument {d} of `{s}` is `{s}`, {s} `{s}`; `{s}` takes {s} `{s}`", .{ use.arg.index + 1, use.arg.owner, sema.symbolAt(self.ctx, sym).name, an(got), got, sema.symbolAt(self.ctx, use.arg.param).name, an(want), want });
                    return t.invalid_id;
                }
                if (use == .array_len) try self.ctx.add(.generic_requirements, .{ .param = self.ctx.localSym(sym), .req = .array_len, .pos = self.ctx.startOf(node), .op = "an array length" });
            },
            else => {},
        }
        return ct;
    }

    /// A compile-time integer: its `ct_value` or `ct_param`, and for a
    /// value folded from typed constants, their type.
    const CtInt = struct { ty: TypeId, int: ?sema.IntInfo = null };

    /// The compile-time integer `node` is; null after a diagnostic about
    /// it as `what`.
    fn ctIntOf(self: *TypeResolver, node: Sexp, what: []const u8) Error!?CtInt {
        if (node == .src) if (try self.ctParamNamed(node)) |ct| return .{ .ty = ct };
        const names = self.constNames();
        const fold = sema.cteval.foldInt(self.ctx, node, names);
        switch (fold) {
            .value => |v| return .{ .ty = try sema.ctInt(self.ctx, v.v), .int = v.int },
            .overflow, .mismatch => {
                try self.reportFold(node, fold, what);
                return null;
            },
            .failed => return null,
            .not_constant => {},
        }
        // A compile-time call that gives no integer.
        if (try sema.cteval.notInt(self.ctx, node, what)) return null;
        const text = try self.sourceText(node);
        if (sema.perTargetLeaf(self.ctx, node)) |leaf| {
            try self.ctx.errAt(node, "{s} must be known when Rig checks the program; " ++ sema.per_target_why, .{ what, try self.sourceText(leaf) });
            return null;
        }
        if (node == .src and !sema.isIntLiteralText(text)) {
            if (literalTypeName(text)) |lit| {
                try self.ctx.errAt(node, "{s} is an integer; `{s}` is {s} `{s}`", .{ what, text, an(lit), lit });
                return null;
            }
            if (std.mem.eql(u8, text, "none")) {
                try self.ctx.errAt(node, "{s} is an integer; `none` is the absent optional", .{what});
                return null;
            }
            const id = self.lookupCt(node) orelse {
                if (isBuiltinTypeName(self.ctx, text)) return self.notAType(node, what);
                try self.ctx.errAt(node, "use of unbound name `{s}`", .{text});
                return null;
            };
            switch (self.ctx.symbols.items[id].kind) {
                .nominal_type, .generic_type, .type_alias, .generic_param => return self.notAType(node, what),
                else => {},
            }
            const sym = self.ctx.symbols.items[id];
            // A binding already reported.
            if (sym.ty == self.ctx.types.invalid_id) return null;
            if (sym.flags.comptime_known and sym.kind == .param and !self.isPoison(sym.ty)) {
                try self.ctx.errAt(node, "{s} is an integer; `{s}` is a compile-time `{s}`", .{ what, text, try sema.formatType(self.ctx, sym.ty) });
                return null;
            }
            if (sym.kind == .local and sym.flags.fixed) {
                if (sym.ty == self.ctx.types.unknown_id and sym.scope == sema.module_scope) {
                    // A module constant a signature names, checked later.
                    try self.ctx.errAt(node, "{s} is an integer; `{s}` is not an integer constant", .{ what, text });
                    return null;
                } else if (!self.isPoison(sym.ty) and !sema.isInteger(self.ctx, sym.ty)) {
                    const ty = try sema.formatType(self.ctx, sym.ty);
                    try self.ctx.errAt(node, "{s} is an integer; `{s}` is {s} `{s}`", .{ what, text, an(ty), ty });
                    return null;
                }
            }
            if (sema.changeLine(self.ctx, id)) |line| {
                try self.ctx.errAt(node, "{s} must be known at compile time; `{s}` changes at line {d}", .{ what, text, line });
                return null;
            }
        } else if (node.isKind(.member)) {
            if (try self.memberNotCtInt(node, what)) return null;
        } else if (try self.mentionsCtParam(node)) {
            try self.ctx.errAt(node, "{s} `{s}` does arithmetic on a compile-time parameter, which Rig cannot check for overflow or division by zero; use a parameter or a constant", .{ what, text });
            return null;
        } else if (self.dividesByZero(node)) {
            try self.ctx.errAt(node, "{s} `{s}` divides by zero", .{ what, text });
            return null;
        } else if (node.isKind(.call)) {
            try self.ctx.errAt(node, "{s} cannot call a function: `{s}` runs only when the program does", .{ what, text });
            return null;
        }
        try self.ctx.errAt(node, "{s} must be known at compile time; `{s}` is not: use an integer, a constant (`N = 4`), a compile-time parameter, or arithmetic on them", .{ what, text });
        return null;
    }

    /// Report why the compile-time integer `node`, used as `what`, has no
    /// value: `fold` overflows its type, or mixes two.
    fn reportFold(self: *TypeResolver, node: Sexp, fold: sema.cteval.CtFold, what: []const u8) Error!void {
        switch (fold) {
            .overflow => |o| {
                const at = try self.sourceText(o.node);
                const int = o.int orelse return self.ctx.errAt(o.node, "{s} `{s}` is too large to compute", .{ what, try self.sourceText(node) });
                const ty = try sema.formatType(self.ctx, try self.ctx.intern(.{ .int = int }));
                const b = sema.intRange(int);
                if (std.meta.eql(self.ctx.span(o.node), self.ctx.span(node)))
                    try self.ctx.errAt(node, "{s} `{s}` overflows `{s}` ({d}..{d})", .{ what, at, ty, b.min, b.max })
                else
                    try self.ctx.errAt(o.node, "{s} `{s}` overflows `{s}` ({d}..{d}) in `{s}`", .{ what, try self.sourceText(node), ty, b.min, b.max, at });
            },
            .mismatch => |m| try self.ctx.errAt(m.node, "{s} `{s}` combines `{s}` and `{s}`; convert one to the other's type", .{
                what,                                                                try self.sourceText(m.node),
                try sema.formatType(self.ctx, try self.ctx.intern(.{ .int = m.a })), try sema.formatType(self.ctx, try self.ctx.intern(.{ .int = m.b })),
            }),
            .value, .not_constant, .failed => unreachable,
        }
    }

    /// Whether `node` is a name that names a type.
    fn namesType(self: *TypeResolver, node: Sexp) bool {
        if (node != .src) return false;
        const name = identAt(self.ctx.source, node) orelse return false;
        for (self.nominal.type_params) |tp| if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) return self.ctx.symbols.items[tp].kind == .generic_param;
        const id = self.ctx.lookupBefore(self.scope, name, node.src.pos) orelse return isBuiltinTypeName(self.ctx, name) or std.mem.eql(u8, name, "Self");
        return switch (self.ctx.symbols.items[id].kind) {
            .nominal_type, .generic_type, .type_alias, .generic_param => true,
            else => false,
        };
    }

    /// Report why `module.NAME` is not a compile-time integer, when that
    /// is something other than its value; false when nothing was reported.
    fn memberNotCtInt(self: *TypeResolver, node: Sexp, what: []const u8) Error!bool {
        const obj = ir.Member.object(node);
        const module_name = identAt(self.ctx.source, obj) orelse return false;
        const mod_id = self.ctx.lookupAt(self.scope, module_name, srcPos(obj, 0)) orelse {
            try self.ctx.errAt(obj, "use of unbound name `{s}`{s}", .{ module_name, try self.ctx.otherFileUse(module_name) });
            return true;
        };
        if (self.ctx.symbols.items[mod_id].kind != .module) return false;
        const foreign = sema.otherModule(self.ctx, self.ctx.module_refs.get(mod_id) orelse return false) orelse return false;
        const name = identAt(self.ctx.source, ir.Member.name(node)) orelse return false;
        const fid = foreign.moduleMember(name) orelse {
            const hint = try sema.stdMemberHint(self.ctx, foreign, name, module_name);
            try self.ctx.errAtFix(node, hint.row, "no member `{s}` in module `{s}`{s}", .{ name, module_name, hint.says });
            return true;
        };
        const fsym = foreign.symbols.items[fid];
        if (!fsym.flags.is_public) {
            try sema.notPublic(self.ctx, self.ctx.startOf(node), module_name, name, foreign);
            return true;
        }
        switch (fsym.kind) {
            .nominal_type, .generic_type, .type_alias => {
                _ = try self.notAType(node, what);
                return true;
            },
            .local => if (!sema.isInteger(foreign, fsym.ty) and !sema.containsPoison(foreign, fsym.ty)) {
                const ty = try sema.formatTypeIn(foreign, self.ctx.arena.allocator(), fsym.ty);
                try self.ctx.errAt(node, "{s} is an integer; `{s}.{s}` is {s} `{s}`", .{ what, module_name, name, an(ty), ty });
                return true;
            },
            else => {},
        }
        return false;
    }

    fn notAType(self: *TypeResolver, node: Sexp, what: []const u8) Error!?CtInt {
        try self.ctx.errAt(node, "`{s}` is a type; {s} is an integer, a constant, a compile-time parameter, or arithmetic on them", .{ try self.sourceText(node), what });
        return null;
    }

    /// The `ct_param` of the compile-time integer parameter (or fixed
    /// local alias of one) a name leaf denotes; null for any other name.
    fn ctParamNamed(self: *TypeResolver, leaf: Sexp) Error!?TypeId {
        const name = identAt(self.ctx.source, leaf) orelse return null;
        for (self.nominal.type_params) |tp| {
            if (!std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) continue;
            if (self.ctx.symbols.items[tp].kind != .param) return null;
            return try self.ctx.intern(.{ .ct_param = self.ctx.ref(tp) });
        }
        const id = self.ctx.lookupBefore(self.scope, name, leaf.src.pos) orelse return null;
        if (self.ctx.ct_locals.get(id)) |ct| return ct;
        const sym = self.ctx.symbols.items[id];
        if (sym.kind != .param or !sym.flags.comptime_known or self.ctx.types.get(sym.ty) != .int) return null;
        return try self.ctx.intern(.{ .ct_param = self.ctx.ref(id) });
    }

    /// Record the symbol each name in a compile-time integer names.
    fn recordCtNames(self: *TypeResolver, node: Sexp) Error!void {
        switch (node) {
            .src => {
                const name = identAt(self.ctx.source, node) orelse return;
                for (self.nominal.type_params) |tp| if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, name)) return self.ctx.recordName(node, tp);
                try self.ctx.recordName(node, self.lookupCt(node) orelse return);
            },
            .list => if (node.isKind(.member)) {
                const obj = ir.Member.object(node);
                const id = self.ctx.lookupAt(self.scope, identAt(self.ctx.source, obj) orelse return, srcPos(obj, 0)) orelse return;
                if (self.ctx.symbols.items[id].kind == .module) try self.ctx.recordName(obj, id);
            } else for (node.items()) |c| try self.recordCtNames(c),
            else => {},
        }
    }

    /// Whether a name in `node` is a compile-time integer parameter.
    fn mentionsCtParam(self: *TypeResolver, node: Sexp) Error!bool {
        switch (node) {
            .src => return (try self.ctParamNamed(node)) != null,
            .list => {
                if (node.isKind(.member)) return false;
                for (node.items()) |c| if (try self.mentionsCtParam(c)) return true;
                return false;
            },
            else => return false,
        }
    }

    /// Whether `node` divides, or takes a remainder, by a constant zero.
    fn dividesByZero(self: *TypeResolver, node: Sexp) bool {
        const h = node.kind() orelse return false;
        if (h == .member) return false;
        if (h == .@"/" or h == .@"%") switch (sema.cteval.constIntBy(self.ctx, ir.get(node, .right), self.constNames())) {
            .value => |v| if (v == 0) return true,
            else => {},
        };
        for (node.items()) |c| if (self.dividesByZero(c)) return true;
        return false;
    }

    /// The constants names in a type denote.
    fn constNames(self: *const TypeResolver) ConstNames {
        return .{ .ctx = self.ctx, .scope = self.scope, .type_params = self.nominal.type_params, .eval = self.ctx };
    }

    /// The symbol a name leaf in a compile-time integer denotes.
    fn lookupCt(self: *const TypeResolver, leaf: Sexp) ?SymbolId {
        return self.ctx.lookupBefore(self.scope, identAt(self.ctx.source, leaf) orelse return null, leaf.src.pos);
    }

    fn sourceText(self: *const TypeResolver, node: Sexp) Error![]const u8 {
        const sp = self.ctx.span(node);
        return diag.textOf(self.ctx.source, sp);
    }

    /// A declaration `module.Name` names in an imported module, or null
    /// after a diagnostic.
    const ForeignDecl = struct { foreign: *SemContext, origin: u32, id: SymbolId, sym: Symbol, module_name: []const u8, name: []const u8, pos: u32 };

    fn foreignDecl(self: *TypeResolver, module_node: Sexp, name_node: Sexp) Error!?ForeignDecl {
        const module_name = identAt(self.ctx.source, module_node) orelse return null;
        const name = identAt(self.ctx.source, name_node) orelse return null;
        const pos = srcPos(name_node, 0);
        const mod_id = self.ctx.lookupAt(self.scope, module_name, srcPos(module_node, 0)) orelse {
            const other = try self.ctx.otherFileUse(module_name);
            if (other.len > 0) {
                try self.ctx.errAt(module_node, "use of unbound module `{s}`{s}", .{ module_name, other });
            } else try self.ctx.errAt(module_node, "use of unbound module `{s}`; import it with `use {s}`", .{ module_name, module_name });
            return null;
        };
        if (self.ctx.symbols.items[mod_id].kind != .module) {
            try self.ctx.errAt(module_node, "`{s}` is not a module; a qualified type is written `module.Type`", .{module_name});
            return null;
        }
        try self.ctx.recordName(module_node, mod_id);
        const origin = self.ctx.module_refs.get(mod_id) orelse return null;
        const foreign = sema.otherModule(self.ctx, origin) orelse return null;
        var used = name;
        const fid = foreign.moduleMember(name) orelse found: {
            const hint = try sema.stdMemberHint(self.ctx, foreign, name, module_name);
            // A type std renamed exactly is read as its new name.
            if (hint.row) |r| if (r.kind == .exact) if (foreign.moduleMember(r.new)) |id| {
                try self.ctx.errFixed(pos, r, "no type `{s}` in module `{s}`{s}", .{ name, module_name, hint.says });
                used = r.new;
                break :found id;
            };
            try self.ctx.errFix(pos, hint.row, "no type `{s}` in module `{s}`{s}", .{ name, module_name, hint.says });
            return null;
        };
        return .{ .foreign = foreign, .origin = origin, .id = fid, .sym = foreign.symbols.items[fid], .module_name = module_name, .name = used, .pos = pos };
    }

    /// Whether the declaration `d` names is public; reports it if not.
    fn checkPublic(self: *TypeResolver, d: ForeignDecl) Error!bool {
        if (d.sym.flags.is_public) return true;
        try sema.notPublic(self.ctx, d.pos, d.module_name, d.name, d.foreign);
        return false;
    }

    /// `module.Name`: a public type of an imported module.
    /// `S.Item`: an associated type of type parameter `S` (`Self` in an
    /// API), which its bounds declare (`sema.assocApiOf`); null when `S`
    /// names no type parameter, for a module's type to be looked up.
    fn assocMember(self: *TypeResolver, sexp: Sexp) Error!?TypeId {
        const obj = ir.Member.object(sexp);
        const name_node = ir.Member.name(sexp);
        const oname = identAt(self.ctx.source, obj) orelse return null;
        const name = identAt(self.ctx.source, name_node) orelse return null;
        const base: SymbolId = base: {
            if (!self.nominal.isEmpty()) {
                if (std.mem.eql(u8, oname, "Self")) switch (self.ctx.types.get(self.nominal.self_type)) {
                    .type_var => |p| break :base self.ctx.localSym(p),
                    else => return null,
                };
                for (self.nominal.type_params) |tp| if (std.mem.eql(u8, self.ctx.symbols.items[tp].name, oname)) {
                    if (self.ctx.symbols.items[tp].kind != .generic_param) return null;
                    break :base tp;
                };
            }
            const id = self.ctx.lookup(self.scope, oname) orelse return null;
            if (self.ctx.symbols.items[id].kind != .generic_param) return null;
            break :base id;
        };
        try self.ctx.recordName(obj, base);
        const bsym = self.ctx.symbols.items[base];
        switch (try sema.assocApiOf(self.ctx, base, name)) {
            .one => |api| return try self.ctx.intern(.{ .type_var = self.ctx.ref(try sema.assocParam(self.ctx, base, api, name)) }),
            .ambiguous => try sema.reportTwoAssoc(self.ctx, sexp, oname, base, name),
            .none => if (sema.hasBounds(bsym))
                try self.ctx.errAt(sexp, "`{s}` has no associated type `{s}`: its bounds, `{s}`, declare none; `Iter` gives `Item`, and an API gives what it declares with `type {s}`", .{ oname, name, try sema.formatBounds(self.ctx, self.ctx.arena.allocator(), bsym, null), name })
            else
                try self.ctx.errAt(sexp, "`{s}` has no associated type `{s}`: `{s}` has no bound; `[{s}: Iter]` gives it `Item`, and an API gives what it declares with `type {s}`", .{ oname, name, oname, oname, name }),
        }
        return self.ctx.types.invalid_id;
    }

    fn resolveQualified(self: *TypeResolver, module_node: Sexp, name_node: Sexp) Error!TypeId {
        const t = self.ctx.types;
        const d = (try self.foreignDecl(module_node, name_node)) orelse return t.invalid_id;
        switch (d.sym.kind) {
            .nominal_type, .type_alias => {},
            .generic_type => {
                const arity = if (d.sym.type_params) |tps| tps.len else 0;
                try self.ctx.err(d.pos, "generic type `{s}.{s}` requires type arguments; write `{s}.{s}[{s}]`", .{ d.module_name, d.name, d.module_name, d.name, if (arity > 1) "T, ..." else "T" });
                return t.invalid_id;
            },
            .api => {
                const q = try std.fmt.allocPrint(self.ctx.arena.allocator(), "{s}.{s}", .{ d.module_name, d.name });
                try self.ctx.err(d.pos, api_not_type, .{ q, q, q });
                return t.invalid_id;
            },
            else => {
                try self.ctx.err(d.pos, "`{s}.{s}` is not a type", .{ d.module_name, d.name });
                return t.invalid_id;
            },
        }
        if (!try self.checkPublic(d)) return t.invalid_id;
        if (d.sym.kind == .type_alias) return sema.importType(self.ctx, d.foreign, d.sym.ty, d.origin);
        return self.ctx.intern(.{ .nominal = .{ .module_id = d.origin, .sym = d.id } });
    }

    /// `module.Wrap` in `module.Wrap[Int]`: a public generic type of an
    /// imported module, by its declaration's ref.
    fn qualifiedGeneric(self: *TypeResolver, member: Sexp) Error!?SymbolRef {
        const d = (try self.foreignDecl(ir.Member.object(member), ir.Member.name(member))) orelse return null;
        switch (d.sym.kind) {
            .generic_type => {},
            .nominal_type, .type_alias => {
                try self.ctx.err(d.pos, "`{s}.{s}` is not a generic type; it takes no type arguments", .{ d.module_name, d.name });
                return null;
            },
            else => {
                try self.ctx.err(d.pos, "`{s}.{s}` is not a type", .{ d.module_name, d.name });
                return null;
            },
        }
        if (!try self.checkPublic(d)) return null;
        return .{ .module_id = d.origin, .sym = d.id };
    }

    /// What a task gives, `T!E` written as `Task[T!E]` or `Tasks[T!E]`:
    /// `E` holds `task.Error`, which waiting also fails with. `ok` is `T`
    /// when the caller has read it already (a type argument in an
    /// expression). Poison after a diagnostic.
    pub fn taskResult(self: *TypeResolver, a: Sexp, ok: ?TypeId) Error!TypeId {
        const t = self.ctx.types;
        const inner = ok orelse try self.resolveType(ir.ErrorUnion.type(a));
        const set = try self.resolveFailSet(ir.ErrorUnion.set(a));
        if (set != t.invalid_id and !try sema.setHoldsStop(self.ctx, set, self.ctx.arena.allocator())) {
            const shown = try sema.formatType(self.ctx, set);
            try self.ctx.errAt(a, "waiting for a task also fails with `task.Error`, and `{s}` does not hold it: join it into the set (`error L = {s} | task.Error`)", .{ shown, shown });
            return t.invalid_id;
        }
        if (sema.containsPoison(self.ctx, inner) or set == t.invalid_id) return t.invalid_id;
        return self.ctx.intern(.{ .fallible = .{ .ok = inner, .set = set } });
    }

    /// Run `check` now if every declared type's contents are known,
    /// otherwise once they are (`checkDeclarations`).
    fn checkWhenResolved(self: *TypeResolver, check: DeferredCheck) Error!void {
        if (self.ctx.contents_ready) return runCheck(self.ctx, check);
        try self.ctx.deferred_checks.append(self.ctx.allocator, check);
    }

    fn resolveGenericInst(self: *TypeResolver, sexp: Sexp) Error!TypeId {
        const t = self.ctx.types;
        const name_node = ir.GenericInst.name(sexp);
        var gref: SymbolRef = undefined;
        var pos: u32 = undefined;
        if (name_node.isKind(.member)) {
            // `lib.Wrap[Int]`: another module's generic type.
            gref = (try self.qualifiedGeneric(name_node)) orelse return t.invalid_id;
            pos = srcPos(ir.Member.name(name_node), 0);
        } else {
            const name = identAt(self.ctx.source, name_node).?;
            pos = name_node.src.pos;
            const sym_id = self.ctx.lookup(self.scope, name) orelse {
                const hint = try self.typeHint(name, pos);
                try self.ctx.errFix(pos, hint.row, "use of unbound type `{s}`{s}", .{ name, hint.says });
                return t.invalid_id;
            };
            try self.ctx.recordName(name_node, sym_id);
            if (self.ctx.symbols.items[sym_id].kind != .generic_type) {
                try self.ctx.err(pos, "`{s}` is not a generic type", .{name});
                return t.invalid_id;
            }
            gref = self.ctx.ref(sym_id);
        }
        const home = sema.homeOf(self.ctx, gref);
        const sym = home.symbols.items[gref.sym];
        // Another module's generic type is named as this module spells it.
        const name = if (home == @as(*const SemContext, self.ctx)) sym.name else try sema.formatTypeValue(self.ctx, self.ctx.arena.allocator(), .{ .nominal = gref });
        const tparams = sym.type_params orelse &.{};
        var supplied = ir.GenericInst.args(sexp);
        // `List[T, inline: n]`: the first `n` elements live inside the List.
        var inline_len: u32 = 0;
        if (supplied.len > 0 and supplied[supplied.len - 1].isKind(.kwarg)) {
            const kw = supplied[supplied.len - 1];
            supplied = supplied[0 .. supplied.len - 1];
            const key = identAt(self.ctx.source, ir.Kwarg.name(kw)) orelse "";
            if (gref != self.ctx.builtins.list or !std.mem.eql(u8, key, "inline")) {
                try self.ctx.errAt(kw, "`{s}:` names no argument of `{s}`; only a List takes one, `List[T, inline: n]`", .{ key, name });
                return t.invalid_id;
            }
            inline_len = (try self.inlineLen(ir.Kwarg.value(kw))) orelse return t.invalid_id;
        }
        if (supplied.len != tparams.len) {
            try self.ctx.err(pos, "generic type `{s}` expects {d} {s} argument{s}, got {d}", .{ name, tparams.len, argsNoun(home, tparams), if (tparams.len == 1) @as([]const u8, "") else "s", supplied.len });
            return t.invalid_id;
        }
        var args: std.ArrayList(TypeId) = .empty;
        defer args.deinit(self.ctx.allocator);
        var any_bad = false;
        // What a task gives may fail: `Task[Int!]`, `Tasks[Int!]` name a
        // call's result.
        const gives = gref == self.ctx.builtins.task or gref == self.ctx.builtins.tasks;
        for (supplied, tparams, 0..) |a, tp, i| {
            const arg = if (home.symbols.items[tp].kind == .param)
                try self.resolveCtInt(a, .{ .arg = .{ .param = home.ref(tp), .owner = name, .index = i } })
            else if (gives and a.isKind(.error_union)) try self.taskResult(a, null) else if (isValueSpelling(self.ctx.source, a)) blk: {
                try self.ctx.errAt(a, "`{s}` is a value; `{s}` takes a type", .{ try self.sourceText(a), home.symbols.items[tp].name });
                break :blk t.invalid_id;
            } else try self.resolveType(a);
            if (sema.containsPoison(self.ctx, arg) or try self.heldCallable(a, arg) or try self.misplacedAt(a, arg, .type_arg)) any_bad = true;
            try args.append(self.ctx.allocator, arg);
        }
        // An instance with a rejected argument is poison: what follows
        // from it was already reported.
        if (any_bad) return t.invalid_id;
        const inst = try self.instanceOf(gref, args.items, pos);
        if (inline_len == 0 or self.isPoison(inst)) return inst;
        return self.ctx.internCopy(.{ .parameterized_nominal = .{ .sym = gref, .args = args.items, .inline_len = inline_len } });
    }

    /// The most elements a List keeps inline: they live in its value, on
    /// the frame that holds it.
    const max_inline_len = 1024;

    /// `n` in `List[T, inline: n]`: a constant from 1 to `max_inline_len`;
    /// null after a diagnostic.
    pub fn inlineLen(self: *TypeResolver, node: Sexp) Error!?u32 {
        try self.recordCtNames(node);
        const folded = (try self.ctIntOf(node, "an inline length")) orelse return null;
        switch (self.ctx.types.get(folded.ty)) {
            .ct_value => |v| {
                if (v.int < 1 or v.int > max_inline_len) {
                    try self.ctx.errAt(node, "a List's inline length is from 1 to {d}; got {d}", .{ max_inline_len, v.int });
                    return null;
                }
                return @intCast(v.int);
            },
            else => {
                try self.ctx.errAt(node, "a List's inline length is a constant, from 1 to {d}", .{max_inline_len});
                return null;
            },
        }
    }

    /// The type `sigil` over `inner` would be, as a diagnostic spells it.
    fn stackedSpelling(self: *TypeResolver, sigil: u8, inner: TypeId) Error![]const u8 {
        // A suffix binds tighter than a holding sigil: `*(~T?)`.
        const shown = try sema.formatType(self.ctx, inner);
        if (self.ctx.types.get(inner) == .optional) return self.ctx.arena.allocator().print("{c}({s})", .{ sigil, shown });
        return self.ctx.arena.allocator().print("{c}{s}", .{ sigil, shown });
    }

    /// `^T`: the built-in box of `T`, spelled at `pos`.
    pub fn boxOf(self: *TypeResolver, inner: TypeId, pos: u32) Error!TypeId {
        return self.instanceOf(self.ctx.builtins.box, &.{inner}, pos);
    }

    /// The instance of generic `gref` at `args`, spelled at `pos`.
    fn instanceOf(self: *TypeResolver, gref: SymbolRef, args_in: []const TypeId, pos: u32) Error!TypeId {
        if (gref == self.ctx.builtins.simd) return simdInstance(self.ctx, args_in, pos);
        if (gref == self.ctx.builtins.slot) return slotInstance(self.ctx, args_in, pos);
        const sym = sema.symbolAt(self.ctx, gref).*;
        const ty = try self.ctx.internCopy(.{ .parameterized_nominal = .{ .sym = gref, .args = args_in } });
        const inst = self.ctx.types.get(ty).parameterized_nominal;
        if (sym.decl_pos == sema.builtin_decl_pos) {
            try self.checkWhenResolved(.{ .builtin = .{ .pos = pos, .sym = self.ctx.localSym(gref), .args = inst.args } });
        }
        // `*Frozen[T]` of a generic parameter: each instance's must freeze.
        if (gref == self.ctx.builtins.frozen and inst.args.len == 1) try sema.requireFrozen(self.ctx, self.nominal, self.body, inst.args[0], pos);
        if (!sema.containsTypeVar(self.ctx, ty)) {
            if (sym.decl_pos != sema.builtin_decl_pos) try self.checkWhenResolved(.{ .instance_stacking = .{ .pos = pos, .ty = ty } });
            _ = try self.ctx.addInstance(ty, pos);
        } else {
            // Spelled inside a generic declaration: each instantiation of
            // that generic instantiates this too, and meets its bounds by
            // the declaration's, those its signature implies included.
            // While declarations are resolved, the check waits until every
            // type's contents and implied bounds are known: a bound
            // implied by a type resolved later (`impliedFixpoint`), and
            // an argument made of other types (`Pair[T, U]`), are asked
            // then, whatever the declarations' order.
            if (sym.type_params) |tps| {
                try self.implyBounds(gref, tps, inst.args);
                if (!self.ctx.contents_ready) {
                    try self.ctx.deferred_checks.append(self.ctx.allocator, .{ .bounds = .{ .pos = pos, .ty = ty } });
                } else _ = try sema.checkBounds(self.ctx, sema.paramRefs(self.ctx, gref), inst.args, pos, .{ .type = ty });
            }
            _ = try self.ctx.addUse(ty, self.body, pos);
        }
        return ty;
    }

    /// A generic type `generic`, with parameters `tparams`, named at
    /// `args` in the signature of a declaration whose type parameters are
    /// `self.implying`: each of those that is an argument has the
    /// built-in bounds of the parameter it fills (open question 6 of
    /// APIs Stage 3: `K` in `Map[K, V]` is `K: Hash` without saying it).
    /// The parameter's own implied bounds count too, which a type
    /// resolved later may still add to (`impliedFixpoint`). An API of a
    /// program's own is never implied: it is a compile-time parameter of
    /// the declaration, its witness, so it is written.
    fn implyBounds(self: *TypeResolver, generic: SymbolRef, tparams: []const SymbolId, args: []const TypeId) Error!void {
        if (self.implying.len == 0) return;
        // A Signal's bound is stated where it is named, never implied.
        if (generic == self.ctx.builtins.signal) return;
        for (args, 0..) |arg, i| {
            if (i >= tparams.len) break;
            const p = switch (self.ctx.types.get(arg)) {
                .type_var => |p| p,
                else => continue,
            };
            if (std.mem.findScalar(SymbolId, self.implying, self.ctx.localSym(p)) == null) continue;
            const from = sema.homeOf(self.ctx, generic).symbols.items[tparams[i]];
            self.ctx.symbols.items[self.ctx.localSym(p)].implied.setUnion(from.apis.unionWith(from.implied));
            try self.ctx.implications.append(self.ctx.allocator, .{ .param = self.ctx.localSym(p), .generic = generic, .index = @intCast(i) });
        }
    }
};

/// `Simd[T, n]`, spelled at `pos`: a vector, a type of its own kind
/// (`Type.simd`), not a generic instance. Its lanes are a number or
/// `Bool`, and `n` is a power of two from 2 to 64; a compile-time
/// parameter `n` is checked at each instance (`Requirement.lane_count`).
/// Poison after a diagnostic.
pub fn simdInstance(ctx: *SemContext, args: []const TypeId, pos: u32) Error!TypeId {
    const t = ctx.types;
    if (args.len != 2 or sema.containsPoison(ctx, args[0]) or sema.containsPoison(ctx, args[1])) return t.invalid_id;
    const elem = args[0];
    const len = args[1];
    if (!sema.isLaneType(ctx, elem)) {
        try ctx.err(pos, "a lane of a `Simd` is a number or `Bool`; got `{s}`", .{try sema.formatType(ctx, elem)});
        return t.invalid_id;
    }
    switch (t.get(len)) {
        .ct_value => |v| if (!sema.lanesInRange(v.int)) {
            try ctx.err(pos, "a lane count is a power of two from 2 to 64; got {d}", .{v.int});
            return t.invalid_id;
        },
        .ct_param => |param| try ctx.add(.generic_requirements, .{ .param = ctx.localSym(param), .req = .lane_count, .pos = pos, .op = "a lane count" }),
        else => return t.invalid_id,
    }
    return ctx.intern(.{ .simd = .{ .elem = elem, .len = len } });
}

/// `Slot[n]`, spelled at `pos`: a number below `n`, a type of its own
/// kind (`Type.slot`), not a generic instance. A known `n` is at least 1;
/// a compile-time parameter `n` is checked at each instance
/// (`Requirement.slot_count`), so every slot is below a count that has
/// slots. Poison after a diagnostic.
pub fn slotInstance(ctx: *SemContext, args: []const TypeId, pos: u32) Error!TypeId {
    if (args.len != 1 or sema.containsPoison(ctx, args[0])) return ctx.types.invalid_id;
    switch (ctx.types.get(args[0])) {
        .ct_value => |v| if (v.int < 1 or v.int > sema.max_slot_count) {
            try ctx.err(pos, "a `Slot` names one of `n` slots; `n` is at least 1 and at most {d}; got {d}", .{ sema.max_slot_count, v.int });
            return ctx.types.invalid_id;
        },
        .ct_param => |param| try ctx.add(.generic_requirements, .{ .param = ctx.localSym(param), .req = .slot_count, .pos = pos, .op = "a slot count" }),
        else => return ctx.types.invalid_id,
    }
    return ctx.intern(.{ .slot = args[0] });
}

/// Element-type rules of the built-in generics. An instance over generic
/// parameters (`List[T]` in `Stack[T]`) is checked for each instantiation
/// instead (`sema.expandInstantiations`).
pub fn builtinElementError(ctx: *SemContext, sym_id: SymbolId, args: []const TypeId) Error!?[]const u8 {
    if (ctx.ref(sym_id) == ctx.builtins.table) return tableElementError(ctx, args);
    if (args.len != 1 or sema.containsTypeVar(ctx, args[0])) return null;
    const a = ctx.arena.allocator();
    const arg = try sema.formatType(ctx, args[0]);
    if (ctx.ref(sym_id) == ctx.builtins.cell) {
        // A Cell is a shared home, which holds no task, whatever its
        // loans (docs/design/concurrency.md, "Where a task may go"): a
        // cycle through it could keep a task from ever being waited for.
        if (sema.holdsTask(ctx, args[0])) return try a.print("a Cell holds no task, and `{s}` {s}: a cycle through a Cell could keep the task from ever being waited for; wait for it first and keep what it gives", .{ arg, if (sema.holdsCallLoans(ctx, args[0])) "is one" else "holds one" });
        if (sema.holdsNoLoanButText(ctx, args[0]) or sema.moves(ctx, args[0]) == .yes) return null;
        return try a.print("`Cell[T]` requires `T` to be a value that copies (Int, Bool, Float, `?String`), plain data (an object, enum, optional, or array that owns nothing), a type that releases what it owns (`*T`, `~T`, `List[T]`, `*sub()`, a struct holding one of those or with a `drop` body), or a type declared `unique`; got `{s}`", .{arg});
    }
    if (ctx.ref(sym_id) == ctx.builtins.list) {
        // A List holds any value, views included: its elements move in
        // and out whole, and each is a place (Core §5). A viewed
        // callable is only a parameter's, a local's, or a result's.
        if (!sema.holdsCallable(ctx, args[0])) return null;
        return try a.print(sema.held_callable, .{arg});
    }
    if (ctx.ref(sym_id) == ctx.builtins.frozen) {
        const blocker = try sema.frozenBlocker(ctx, args[0]) orelse return null;
        return try sema.frozenMessage(ctx, args[0], blocker);
    }
    if (ctx.ref(sym_id) == ctx.builtins.signal) {
        if (sema.holdsNoLoanButText(ctx, args[0])) return null;
        return try a.print("`Signal[T]` requires `T` to be a value that copies (Int, Bool, Float, `?String`) or plain data (an object, enum, optional, or array that owns nothing); got `{s}`", .{arg});
    }
    return null;
}

/// The element rule of `Table[T, n]` (Core §10, "Tables"): `n` is at
/// least 1, and `T` is a value with a default, which every slot holds
/// until it is written. A table of `T` whose default is all zeros is
/// reserved, at most `max_reserved_table_bytes` of address space; any
/// other is made up front, at most `max_made_table_bytes`
/// (`sema.tableFill`). An instance over generic parameters is checked for
/// each instantiation.
fn tableElementError(ctx: *SemContext, args: []const TypeId) Error!?[]const u8 {
    if (args.len != 2 or sema.containsTypeVar(ctx, args[0]) or sema.containsTypeVar(ctx, args[1])) return null;
    // A poison argument was reported where it was made.
    if (sema.containsPoison(ctx, args[0]) or sema.containsPoison(ctx, args[1])) return null;
    const a = ctx.arena.allocator();
    const n: u64 = switch (ctx.types.get(args[1])) {
        .ct_value => |v| if (v.int < 1 or v.int > sema.max_slot_count)
            return try a.print("a `Table` has `n` slots; `n` is at least 1 and at most {d}; got {d}", .{ sema.max_slot_count, v.int })
        else
            @intCast(v.int),
        else => return null,
    };
    const elem = args[0];
    const shown = try sema.formatType(ctx, elem);
    const table = try a.print("Table[{s}, {d}]", .{ shown, n });
    // An API object has no default value (Core §4): a slot that may be
    // empty holds an optional of it.
    // A table's slots hold no loan, so the object names `Owned`, which
    // a `*{A + Syncs}` meets as it is.
    if (sema.objectHeld(ctx, elem)) |h| if (h.form == .box or h.form == .shared or h.form == .weak) {
        var with = h.object;
        if (!sema.objectMeets(ctx, h.object, h.form, .Owned)) with.builtins.insert(.Owned);
        const sigil: []const u8 = switch (h.form) {
            .shared => "*",
            .weak => "~",
            else => "^",
        };
        return try a.print("an API object has no default value: write `{s}{s}?`", .{ sigil, try sema.objectSpelling(ctx, a, with) });
    };
    if (sema.holdsCallable(ctx, elem) or sema.mayHoldView(ctx, elem) or sema.isViewType(ctx, elem)) {
        return try a.print("a `Table` holds values; a view cannot be one, since every slot holds a value before it is written; got `{s}`", .{shown});
    }
    const fill = sema.tableFill(ctx, elem);
    if (fill == .none) {
        return try a.print("a `{s}` fills its slots with `{s}()`, and `{s}` has no default: a slot holds a number, `Bool`, `Slot`, String, List, optional, or object whose every field has a default", .{ table, shown, shown });
    }
    const size = (try sema.minBytes(ctx, elem)) orelse return null;
    const bytes = std.math.mul(u128, size, n) catch std.math.maxInt(u128);
    switch (fill) {
        .zeros => if (bytes > sema.max_reserved_table_bytes) {
            return try a.print("a `{s}` reserves {d} GiB of address space for its slots, past the {d} GiB a table reserves", .{ table, bytes >> 30, sema.max_reserved_table_bytes >> 30 });
        },
        .made => if (bytes > sema.max_made_table_bytes) {
            const why = if (sema.typeHasDropGlue(ctx, elem) or sema.isUnique(ctx, elem))
                try a.print("`{s}` owns what it holds", .{shown})
            else
                try a.print("`{s}()` is not all zeros", .{shown});
            return try a.print("a `{s}` makes every slot up front; {s}, so its {d} slots would take {d} MiB, past the {d} MiB a table makes up front: make `n` smaller, or give `{s}` defaults that are all zeros", .{ table, why, n, bytes >> 20, sema.max_made_table_bytes >> 20, shown });
        },
        .none => unreachable,
    }
    return null;
}

/// A leaf match pattern that binds its name: not the wildcard `_`, and
/// not a literal (`1`, `true`).
pub fn leafBinds(source: []const u8, pattern: Sexp) bool {
    const text = identAt(source, pattern) orelse return false;
    for ([_][]const u8{ "_", "true", "false" }) |word| if (std.mem.eql(u8, text, word)) return false;
    return !sema.isIntLiteralText(text) and !sema.isFloatLiteralText(text) and !sema.isStringLiteralText(text);
}

const primitive_type_names = [_][]const u8{ "Int", "Float", "Bool", "String", "Static", "Symbol", "Void" };

fn primitiveTypeId(ctx: *const SemContext, name: []const u8) ?TypeId {
    const t = ctx.types;
    const ids = [primitive_type_names.len]TypeId{ t.int_id, t.float_id, t.bool_id, t.string_id, t.static_id, t.symbol_id, t.void_id };
    for (primitive_type_names, ids) |n, id| {
        if (std.mem.eql(u8, name, n)) return id;
    }
    return null;
}

/// The bit width a sized type name spells: `I8`..`I128`, `U8`..`U128`,
/// `F32`, `F64`.
fn sizedTypeBits(name: []const u8) ?u8 {
    // No leading zero: `I08` is not `I8`.
    if (name.len < 2 or name.len > 4 or name[1] == '0') return null;
    const bits = std.fmt.parseInt(u8, name[1..], 10) catch return null;
    const ok = switch (name[0]) {
        'I', 'U' => bits == 8 or bits == 16 or bits == 32 or bits == 64 or bits == 128,
        'F' => bits == 32 or bits == 64,
        else => false,
    };
    return if (ok) bits else null;
}

/// A sized type. `I64` is `Int` and `F64` is `Float`: the same types
/// under their sized names.
fn sizedTypeId(ctx: *SemContext, name: []const u8) ?Error!TypeId {
    return ctx.intern(sizedType(name) orelse return null);
}

/// The type a sized type name spells: `I64` is `Int`, `F64` is `Float`.
fn sizedType(name: []const u8) ?Type {
    const bits = sizedTypeBits(name) orelse return null;
    return switch (name[0]) {
        'I' => .{ .int = .{ .bits = if (bits == 64) 0 else bits } },
        'U' => .{ .int = .{ .bits = bits, .signed = false } },
        else => .{ .float = .{ .bits = if (bits == 64) 0 else bits } },
    };
}

/// Every built-in type a name spells, once each (`I64` is `Int`): the
/// types `$name` of a type parameter names from a table (`emit`), which
/// is keyed by the Zig type. A `Static` is the Zig type of a `?String`, so
/// a type parameter bound to either is named `?String`.
pub fn builtinTypes(ctx: *const SemContext, a: std.mem.Allocator) Error![]const Type {
    var out: std.ArrayList(Type) = .empty;
    for (primitive_type_names) |name| {
        const ty = ctx.types.get(primitiveTypeId(ctx, name).?);
        if (ty != .static) try out.append(a, ty);
    }
    // The read view of a `String` has no name of its own, but `$name` names it.
    try out.append(a, ctx.types.get(ctx.types.string_view_id));
    // `error`, a keyword, is an error of any set.
    try out.append(a, ctx.types.get(ctx.types.any_error_id));
    var buf: [4]u8 = undefined;
    for ("IUF") |prefix| for ([_]u8{ 8, 16, 32, 64, 128 }) |bits| {
        const ty = sizedType(std.fmt.bufPrint(&buf, "{c}{d}", .{ prefix, bits }) catch unreachable) orelse continue;
        const seen = for (out.items) |t| {
            if (std.meta.eql(t, ty)) break true;
        } else false;
        if (!seen) try out.append(a, ty);
    };
    return out.items;
}

/// Whether `name` spells a built-in type: `Int`, `String`, `U8`, ...
/// `String`, `Static`, or `Symbol`: a built-in type no symbol holds,
/// whose name no module may declare.
fn isNominalBuiltinName(name: []const u8) bool {
    return std.mem.eql(u8, name, "String") or std.mem.eql(u8, name, "Static") or std.mem.eql(u8, name, "Symbol");
}

pub fn isBuiltinTypeName(ctx: *const SemContext, name: []const u8) bool {
    return primitiveTypeId(ctx, name) != null or sizedTypeBits(name) != null or std.mem.eql(u8, name, "error") or std.mem.eql(u8, name, never_name);
}

/// What a function that never returns declares as its whole result, and
/// nothing else names (`TypeResolver.namesNever`).
const never_name = "Never";

/// Whether `name` spells a numeric type: `Int`, `Float`, or a sized one.
/// Called like a function, such a name converts a number to that type.
pub fn isNumericTypeName(name: []const u8) bool {
    return std.mem.eql(u8, name, "Int") or std.mem.eql(u8, name, "Float") or sizedTypeBits(name) != null;
}

// =============================================================================
// Built-in generic types
//
// `Cell[T]`, `List[T]`, `^T`, and `Signal[T]`, and the enum `Endian`, registered
// once, in module 0, and seeded into every module scope before user
// declarations (`seedBuiltins`). The generics' methods
// are ordinary method Fields on generic symbols, so calls go through the
// same lookup and substitution as user generics; the runtime
// (`runtime.zig`) implements them.
// =============================================================================

const builtin_pos = sema.builtin_decl_pos;

// What the built-in methods that copy a `T` need of it: a `T` that
// copies (docs/CORE.md: sentence 1, for a copy out of what a method
// keeps; §5, "Only a value that copies is duplicated without `+`").

/// `c.get()` hands out a copy of the Cell's value.
const cell_get: sema.Needs = .{ .t = .copies, .op = "copies out with `Cell.get` a value", .says = .{
    .value_out = "write `(!cell).swap(<new)`, which puts `new` in and hands back the old value",
} };

/// `xs.get(i)` hands out a copy of an element.
const list_get: sema.Needs = .{ .t = .copies, .op = "copies an element out of a List", .says = .{
    .element_out = "read it in place with `v[i]`, or make a view of it with `?v[i]`",
} };

/// `List.filled(n, x)` writes a copy of `x` into every element.
const list_filled: sema.Needs = .{ .t = .copies, .op = "copies into every element of `List.filled` a value", .says = .{
    .into_elements = .{ .what = "`List.filled` copies its value into every element", .loop = "`for 0..n` with `!xs.push(+x)`" },
} };

/// `!xs.resize(n, x)` writes a copy of `x` into every element it adds.
/// The element type decides, so a call that only shrinks needs it too.
const list_resize: sema.Needs = .{ .t = .copies, .op = "copies into every element `resize` adds a value", .says = .{
    .into_elements = .{ .what = "`resize` copies its value into every element it adds", .loop = "`for xs.len..n` with `!xs.push(+x)`", .tail = "; `!xs.truncate(n)` shrinks any List" },
} };

/// `!xs.extend(?s)` copies each element of `s` into the List, which
/// keeps no loan of `s`: a `T` that copies and holds no view.
const list_extend: sema.Needs = .{ .t = .plain, .op = "copies into a List with `extend` a value", .says = .{
    .into_elements = .{ .what = "`extend` copies every element of its source", .loop = "`for y in ys` with `!xs.push(+y)`" },
} };

/// `!xs.extend_from_bytes(s)` makes each element it adds from bytes.
const list_bytes: sema.Needs = .{ .t = .records, .op = "makes a `T` from bytes", .says = .from_bytes };

/// `s.get()` hands out a copy of the Signal's value, which every
/// `Signal[T]` holds as plain data (`builtinElementError`).
const signal_get: sema.Needs = .{ .t = .copies, .op = "copies out with `Signal.get` a value", .says = .{
    .value_out = "a `Signal` holds only plain data",
} };

pub fn registerBuiltins(ctx: *SemContext, module_scope: ScopeId) Error!void {
    const b = &ctx.program_types.builtins;
    // Cell[T]: the slot a shared handle shares. What changes it takes
    // `!@`, so a call marks the change: `!c.set(5)`.
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Cell", &.{"T"});
        b.cell = ctx.ref(g.sym);
        const t = g.params[0];
        const self_ty = try ctx.intern(.{ .read_view = g.self_ty });
        const write_self = try ctx.intern(.{ .write_view = g.self_ty });
        try setFields(ctx, g.sym, &.{
            .{ .name = "value", .ty = t, .decl_pos = builtin_pos },
            try method(ctx, "get", .read, &.{self_ty}, t, &cell_get),
            try method(ctx, "set", .write, &.{ write_self, t }, ctx.types.void_id, null),
            // Swap in a new value and give back the old one, owned.
            try method(ctx, "swap", .write, &.{ write_self, t }, t, null),
            // A Cell of one word's (`Checker.cellMethod`): store `new` if
            // the value is still `old`, at once, and say whether it did;
            // and, for an Int, count, giving the new value.
            try method(ctx, "compare_swap", .write, &.{ write_self, t, t }, ctx.types.bool_id, null),
            try method(ctx, "add", .write, &.{ write_self, t }, t, null),
            try method(ctx, "sub", .write, &.{ write_self, t }, t, null),
        });
    }

    // Chan[T]: a bounded channel, behind `*`: `*Chan[Job](64)`. Sending
    // and receiving change it, so they take `!@`; each is a fallible
    // waiting point. `on_recv` and `on_send` are the arms of
    // `task.select` (`Checker.taskSelect`).
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Chan", &.{"T"});
        b.chan = ctx.ref(g.sym);
        const t = g.params[0];
        const write_self = try ctx.intern(.{ .write_view = g.self_ty });
        const fails = try ctx.intern(.{ .fallible = .{ .ok = ctx.types.void_id } });
        const gets = try ctx.intern(.{ .fallible = .{ .ok = try ctx.intern(.{ .optional = t }) } });
        try setFields(ctx, g.sym, &.{
            try method(ctx, "send", .write, &.{ write_self, t }, fails, null),
            try method(ctx, "recv", .write, &.{write_self}, gets, null),
            try method(ctx, "close", .write, &.{write_self}, ctx.types.void_id, null),
        });
    }

    // Actor[T]: a value one task at a time changes, the actor's own,
    // behind `*`: `*Actor(x)`. A method of `T` called through a handle
    // is a message (`Checker.actorCall`); it has no members of its own.
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Actor", &.{"T"});
        b.actor = ctx.ref(g.sym);
    }

    // Frozen[T]: a value no one changes again, behind `*`: `*Frozen(x)`.
    // Its handles are counted atomically, so they go to any task, and its
    // fields and methods are reached through them (`sema.unwrapAccess`).
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Frozen", &.{"T"});
        b.frozen = ctx.ref(g.sym);
    }

    // List[T]: growable buffer that owns its elements.
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "List", &.{"T"});
        b.list = ctx.ref(g.sym);
        const t = g.params[0];
        const read_self = try ctx.intern(.{ .read_view = g.self_ty });
        const write_self = try ctx.intern(.{ .write_view = g.self_ty });
        const opt_t = try ctx.intern(.{ .optional = t });
        // `retain`'s test reads each element.
        const read_t = try ctx.intern(.{ .read_view = t });
        const retain_f = try sema.callableOfFn(ctx, try ctx.intern(.{ .function = .{ .params = try ctx.dupeIds(&.{read_t}), .returns = ctx.types.bool_id, .is_sub = false } }));
        try setFields(ctx, g.sym, &.{
            try method(ctx, "push", .write, &.{ write_self, t }, ctx.types.void_id, null),
            try method(ctx, "clear", .write, &.{write_self}, ctx.types.void_id, null),
            try method(ctx, "truncate", .write, &.{ write_self, ctx.types.int_id }, ctx.types.void_id, null),
            try method(ctx, "reserve", .write, &.{ write_self, ctx.types.int_id }, ctx.types.void_id, null),
            try method(ctx, "shrink_to_fit", .write, &.{write_self}, ctx.types.void_id, null),
            try method(ctx, "get", .read, &.{ read_self, ctx.types.int_id }, opt_t, &list_get),
            try method(ctx, "pop", .write, &.{write_self}, opt_t, null),
            try method(ctx, "shift", .write, &.{write_self}, opt_t, null),
            try method(ctx, "unshift", .write, &.{ write_self, t }, ctx.types.void_id, null),
            try method(ctx, "retain", .write, &.{ write_self, retain_f }, ctx.types.void_id, null),
            try method(ctx, "insert_at", .write, &.{ write_self, ctx.types.int_id, t }, ctx.types.void_id, null),
            try method(ctx, "remove_at", .write, &.{ write_self, ctx.types.int_id }, t, null),
            try method(ctx, "swap_remove_at", .write, &.{ write_self, ctx.types.int_id }, t, null),
            try method(ctx, "resize", .write, &.{ write_self, ctx.types.int_id, t }, ctx.types.void_id, &list_resize),
            // It copies the elements, plain data, so the List keeps no
            // view of its source.
            copiesArgs(try method(ctx, "extend", .write, &.{ write_self, try ctx.intern(.{ .slice = .{ .elem = t } }) }, ctx.types.void_id, &list_extend)),
            // It copies the bytes, so the List keeps no view of them.
            copiesArgs(try method(ctx, "extend_from_bytes", .write, &.{ write_self, ctx.types.string_view_id }, ctx.types.void_id, &list_bytes)),
            // `List.filled(n, x)`: called through the type.
            try method(ctx, "filled", .none, &.{ ctx.types.int_id, t }, g.self_ty, &list_filled),
        });
    }

    try registerTables(ctx, module_scope);

    // `^T`: one T on the heap, owned by the box. Its fields and methods
    // are reached through it; `unbox` moves the value out. No name
    // reaches it: `^` writes the type, and the symbol is named for how
    // a diagnostic would spell it.
    {
        const g = try addGeneric(ctx, null, module_scope, "^", &.{"T"});
        b.box = ctx.ref(g.sym);
        const t = g.params[0];
        try setFields(ctx, g.sym, &.{
            .{ .name = "value", .ty = t, .decl_pos = builtin_pos },
            try method(ctx, "unbox", .value, &.{g.self_ty}, t, null),
        });
    }

    // Endian: the byte order `read` and `write` take, `.little` or `.big`.
    {
        const sym = try ctx.addSymbol(.{
            .name = "Endian",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.endian = ctx.ref(sym);
        try setFields(ctx, sym, &.{
            .{ .name = "little", .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true },
            .{ .name = "big", .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true },
        });
    }

    // Order: how two values order, `.less`, `.equal`, or `.greater`,
    // which a type's own `order` gives; `a.then(b)` breaks a tie
    // (docs/design/apis.md, Stage 2).
    {
        const sym = try ctx.addSymbol(.{
            .name = "Order",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.order = ctx.ref(sym);
        const self_ty = try ctx.intern(.{ .nominal = ctx.ref(sym) });
        try setFields(ctx, sym, &.{
            .{ .name = "less", .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true },
            .{ .name = "equal", .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true },
            .{ .name = "greater", .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true },
            try method(ctx, "then", .read, &.{ try ctx.intern(.{ .read_view = self_ty }), self_ty }, self_ty, null),
        });
    }

    // Printer: where a type's own `print` writes its printed form.
    // `!out.text(s)` writes text as it is; `!out.value(x)`, which typing
    // knows (`Checker.printerValue`), writes a value as `print` shows a
    // part of another.
    {
        const sym = try ctx.addSymbol(.{
            .name = "Printer",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.printer = ctx.ref(sym);
        const self_ty = try ctx.intern(.{ .nominal = ctx.ref(sym) });
        try setFields(ctx, sym, &.{
            try method(ctx, "text", .write, &.{ try ctx.intern(.{ .write_view = self_ty }), ctx.types.string_view_id }, ctx.types.void_id, null),
        });
    }

    // Hasher: what a type's own `hash_into` makes its hash of.
    // `!h.add(x)`, which typing knows (`Checker.hasherAdd`), mixes in the
    // hash of `x`, any value that provides `Hash`.
    {
        const sym = try ctx.addSymbol(.{
            .name = "Hasher",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.hasher = ctx.ref(sym);
        try setFields(ctx, sym, &.{});
    }

    // Arch: the target's processor architecture, which `std.target`'s
    // `arch` gives. Its variants are Zig's (`std.Target.Cpu.Arch`), all of
    // them, and it lowers to that type, so every target Zig compiles for
    // has a name and none needs mapping.
    {
        const sym = try ctx.addSymbol(.{
            .name = "Arch",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.arch = ctx.ref(sym);
        const names = @typeInfo(std.Target.Cpu.Arch).@"enum".field_names;
        var variants: [names.len]sema.Field = undefined;
        for (names, &variants) |n, *v| v.* = .{ .name = n, .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true };
        try setFields(ctx, sym, &variants);
    }

    // Os: the operating system the program is compiled for, which
    // `std.target`'s `os` gives. Like `Arch`, its variants are all of
    // Zig's (`std.Target.Os.Tag`), and it lowers to that type.
    {
        const sym = try ctx.addSymbol(.{
            .name = "Os",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.os = ctx.ref(sym);
        const names = @typeInfo(std.Target.Os.Tag).@"enum".field_names;
        var variants: [names.len]sema.Field = undefined;
        for (names, &variants) |n, *v| v.* = .{ .name = n, .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true };
        try setFields(ctx, sym, &variants);
    }

    // Feature: a CPU feature, which `std.target`'s `has` tests. Its
    // variants are the runtime's `Feature`: Zig's names for the features
    // of x86-64 and arm64, merged, and it lowers to that type.
    {
        const sym = try ctx.addSymbol(.{
            .name = "Feature",
            .kind = .nominal_type,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        try ctx.addToScope(module_scope, sym);
        b.feature = ctx.ref(sym);
        const names = @typeInfo(runtime.Feature).@"enum".field_names;
        var variants: [names.len]sema.Field = undefined;
        for (names, &variants) |n, *v| v.* = .{ .name = n, .ty = ctx.types.void_id, .decl_pos = builtin_pos, .is_variant = true };
        try setFields(ctx, sym, &variants);
    }

    // Simd[T, n: Int]: a vector of `n` lanes. An instance is a type of
    // its own kind (`simdInstance`), whose operators and methods typing
    // knows; the symbol only names it, so it is reserved like `List`.
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Simd", &.{ "T", "n" });
        b.simd = ctx.ref(g.sym);
        const n = ctx.symbols.items[g.sym].type_params.?[1];
        ctx.symbols.items[n].kind = .param;
        ctx.symbols.items[n].ty = ctx.types.int_id;
    }

    // Table[T, n: Int]: `n` slots from the start, each `T()` until
    // written (`tableElementError`); `!t.push(x)` writes slot `len` and
    // gives it as a `Slot[n]`, and `!t.grow(k)` pushes `k` slots at once,
    // each as it reads. Typing knows `len`, `t[s]`, and `for`, as
    // a List's. Slot[n: Int]: a number below `n`, a type of its own kind
    // (`slotInstance`), whose `of` typing knows. Neither name is reserved:
    // a module's own `Table` or `Slot` hides the built-in one.
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Table", &.{ "T", "n" });
        b.table = ctx.ref(g.sym);
        const n = ctx.symbols.items[g.sym].type_params.?[1];
        ctx.symbols.items[n].kind = .param;
        ctx.symbols.items[n].ty = ctx.types.int_id;
        const n_ty = try ctx.intern(.{ .ct_param = ctx.ref(n) });
        const self_ty = try ctx.intern(.{ .parameterized_nominal = .{ .sym = ctx.ref(g.sym), .args = try ctx.dupeIds(&.{ g.params[0], n_ty }) } });
        const write_self = try ctx.intern(.{ .write_view = self_ty });
        const slot = try ctx.intern(.{ .slot = n_ty });
        try setFields(ctx, g.sym, &.{
            try method(ctx, "push", .write, &.{ write_self, g.params[0] }, slot, null),
            try method(ctx, "grow", .write, &.{ write_self, ctx.types.int_id }, ctx.types.void_id, null),
        });
        const s = try addGeneric(ctx, module_scope, module_scope, "Slot", &.{"n"});
        b.slot = ctx.ref(s.sym);
        const sn = ctx.symbols.items[s.sym].type_params.?[0];
        ctx.symbols.items[sn].kind = .param;
        ctx.symbols.items[sn].ty = ctx.types.int_id;
    }

    // Signal[T]: a value that copies, plus subscriber closures notified on `set`.
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Signal", &.{"T"});
        b.signal = ctx.ref(g.sym);
        const t = g.params[0];
        // Its `get` and each round of `set` copy the value: a generic that
        // names `Signal[T]` states `T: Copy` (SPEC "Bounds").
        ctx.symbols.items[ctx.localSym(ctx.types.get(t).type_var)].apis.insert(.Copy);
        const self_ty = try ctx.intern(.{ .read_view = g.self_ty });
        const write_self = try ctx.intern(.{ .write_view = g.self_ty });
        // Subscribers are owned closures `*sub()`.
        const callback = try ctx.intern(.{ .function = .{ .params = &.{}, .returns = ctx.types.void_id, .is_sub = true } });
        const closure_handle = try ctx.intern(.{ .shared = callback });
        try setFields(ctx, g.sym, &.{
            .{ .name = "value", .ty = t, .decl_pos = builtin_pos },
            try method(ctx, "get", .read, &.{self_ty}, t, &signal_get),
            try method(ctx, "set", .write, &.{ write_self, t }, ctx.types.void_id, null),
            try method(ctx, "subscribe", .write, &.{ write_self, closure_handle }, ctx.types.void_id, null),
        });
    }

    // Task[T]: a call made a task, `f(x)&`, running at the same time as
    // the code after it; `T` is the call's result. Only `&` makes one, a
    // task is never copied or cloned, `wait` takes it and gives the
    // result, and `cancel`, for a `T` that can fail, stops it first
    // (docs/design/concurrency.md).
    {
        const g = try addGeneric(ctx, module_scope, module_scope, "Task", &.{"T"});
        b.task = ctx.ref(g.sym);
        ctx.symbols.items[g.sym].flags.unique = true;
        const t = g.params[0];
        try setFields(ctx, g.sym, &.{
            try method(ctx, "wait", .value, &.{g.self_ty}, t, null),
            try method(ctx, "cancel", .value, &.{g.self_ty}, t, null),
        });

        // Tasks[T]: a set of tasks of one type, `!ts.add(f(x)&)`, kept
        // with their loans until `>ts` or `wait_first`, or the set's
        // drop, which cancels those that can fail first. What the waits
        // give depends on whether `T` can fail, so typecheck types their
        // calls (`Checker.taskSetCall`); `len` is a member, as a List's.
        const s = try addGeneric(ctx, module_scope, module_scope, "Tasks", &.{"T"});
        b.tasks = ctx.ref(s.sym);
        ctx.symbols.items[s.sym].flags.unique = true;
        const st = s.params[0];
        const task_of = try ctx.intern(.{ .parameterized_nominal = .{ .sym = ctx.ref(g.sym), .args = try ctx.dupeIds(&.{st}) } });
        try setFields(ctx, s.sym, &.{
            try method(ctx, "add", .write, &.{ try ctx.intern(.{ .write_view = s.self_ty }), task_of }, ctx.types.void_id, null),
            try method(ctx, "wait_first", .value, &.{s.self_ty}, st, null),
        });
    }

    // The type parameter `T` of the built-in functions `max`, `min`, and
    // `clamp`: detached, as a generic's parameters are, and bound by
    // inference at each call (`Checker.extremeCall`).
    {
        const t = try ctx.addSymbol(.{
            .name = "T",
            .kind = .generic_param,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        b.extreme_t = ctx.ref(t);
    }
    ctx.builtin_end = @intCast(ctx.symbols.items.len);
}

/// Start the table and scope of module `ctx` with the built-ins, which
/// module 0's context registers once for the program (`builtinContext`):
/// their symbols, at the same ids, so a module reads a built-in from its
/// own table; the generics' parameters; the types they intern, as this
/// module's; and their names in the module's scope, where only
/// std.prelude names the tables. Then the prelude's names, around it.
pub fn seedBuiltins(ctx: *SemContext) Error!void {
    const base = try builtinContext(ctx);
    std.debug.assert(ctx.symbols.items.len == 1);
    try ctx.symbols.appendSlice(ctx.allocator, base.symbols.items[1..base.builtin_end]);
    ctx.builtin_end = base.builtin_end;
    var params = base.param_refs.iterator();
    while (params.next()) |e| try ctx.param_refs.put(ctx.allocator, e.key_ptr.*, e.value_ptr.*);
    for (base.interned.items) |t| try ctx.noteInterned(t);
    const b = ctx.builtins;
    const names_tables = ctx.is_std and std.mem.eql(u8, ctx.name, "std." ++ rig.builtin_module_name);
    const names_target = ctx.is_std and std.mem.eql(u8, ctx.name, "std.target");
    for (base.scopes.items[sema.module_scope].symbols.items) |id| {
        const r = ctx.ref(id);
        if (!names_tables and (r == b.ordered_map or r == b.ordered_set or r == b.unordered_map or r == b.unordered_set)) continue;
        // `Arch`, `Os`, and `Feature` are std.target's: `target.Os`.
        if (r == b.arch or r == b.os or r == b.feature) {
            if (names_target) try addTargetEnum(ctx, id);
            continue;
        }
        try ctx.addToScope(sema.module_scope, id);
    }
    try registerPrelude(ctx, sema.module_scope);
}

/// One of the enums std.target declares, `Arch`, `Os`, or `Feature`: in
/// its module, a public alias of the built-in `id`, which every module
/// reaches as `target.Os`, and no other module names bare.
fn addTargetEnum(ctx: *SemContext, id: SymbolId) Error!void {
    const alias = try ctx.addSymbol(.{
        .name = ctx.symbols.items[id].name,
        .kind = .type_alias,
        .ty = try ctx.intern(.{ .nominal = ctx.ref(id) }),
        .decl_pos = sema.imported_decl_pos,
        .scope = sema.module_scope,
        .flags = .{ .is_public = true },
    });
    try ctx.addToScope(sema.module_scope, alias);
}

/// Module 0's context, the program's own, which registers the built-ins
/// (`program.Types.base`): made by the first module checked, before any
/// module interns a type of its own.
fn builtinContext(ctx: *SemContext) Error!*const SemContext {
    const types = ctx.program_types;
    if (types.base) |b| return b;
    const a = ctx.allocator;
    const base = try a.create(SemContext);
    errdefer a.destroy(base);
    base.* = try SemContext.initIn(a, "", types);
    errdefer base.deinit();
    const scope = try base.pushScopeKind(sema.scope_invalid, .module);
    std.debug.assert(scope == sema.module_scope);
    try registerBuiltins(base, scope);
    types.base = base;
    return base;
}

/// The built-in types written in Rig that the module names
/// (`Parser.prelude_names`), std/prelude.rig's, in a scope around the
/// module's, so that any declaration of the module and any name of a
/// narrower scope hides one, as it would an outer name. Each is an alias
/// of its declaration: a generic type's names it by its ref (`from`, which
/// `SemContext.ref` gives), and `Lanes`, the one that is not generic, is
/// a type alias.
fn registerPrelude(ctx: *SemContext, module_scope: ScopeId) Error!void {
    const imp = for (ctx.imports) |imp| {
        if (std.mem.eql(u8, imp.local_name, rig.builtin_binding_name)) break imp;
    } else return;
    const names = if (ctx.parser) |p| p.prelude_names else std.math.maxInt(u16);
    if (names == 0) return;
    const scope = try ctx.pushScopeKind(sema.scope_invalid, .module);
    ctx.scopes.items[module_scope].parent = scope;
    const prelude = imp.sema;
    for (prelude.scopes.items[sema.module_scope].symbols.items) |fid| {
        const fsym = prelude.symbols.items[fid];
        if (names & rig.builtinTypeBit(fsym.name) == 0 or !fsym.flags.is_public or fsym.decl_pos >= sema.imported_decl_pos) continue;
        const id = switch (fsym.kind) {
            .generic_type => try ctx.addSymbol(.{
                .name = fsym.name,
                .kind = .generic_type,
                .ty = ctx.types.unknown_id,
                .decl_pos = sema.imported_decl_pos,
                .scope = scope,
                .flags = .{ .is_public = true },
                .from = .{ .module_id = imp.module_id, .sym = fid },
            }),
            .nominal_type => try ctx.addSymbol(.{
                .name = fsym.name,
                .kind = .type_alias,
                .ty = try ctx.intern(.{ .nominal = .{ .module_id = imp.module_id, .sym = fid } }),
                .decl_pos = sema.imported_decl_pos,
                .scope = scope,
                .flags = .{ .is_public = true },
            }),
            else => continue,
        };
        try ctx.addToScope(scope, id);
    }
}

/// Whether `name` is a built-in type's, which a type parameter may not
/// take: a primitive or sized number, `Self`, a built-in generic or enum,
/// or a type of the prelude (`registerPrelude`).
fn isBuiltinName(ctx: *const SemContext, name: []const u8) bool {
    if (primitiveTypeId(ctx, name) != null or isNumericTypeName(name) or std.mem.eql(u8, name, "Self") or std.mem.eql(u8, name, never_name)) return true;
    // A module's own declaration hides a prelude type of its name.
    if (ctx.lookupInScopeOnly(sema.module_scope, name)) |d| return ctx.symbols.items[d].decl_pos == sema.builtin_decl_pos;
    const outer = ctx.scopes.items[sema.module_scope].parent orelse return false;
    return ctx.lookupInScopeOnly(outer, name) != null;
}

const Generic = struct {
    sym: SymbolId,
    /// `type_var` TypeIds of the parameters, in order.
    params: []const TypeId,
    /// The type applied to its own parameters: `List[T]`.
    self_ty: TypeId,
};

/// A built-in generic type, named in `named_in` when a name reaches it.
fn addGeneric(ctx: *SemContext, named_in: ?ScopeId, module_scope: ScopeId, name: []const u8, param_names: []const []const u8) Error!Generic {
    const sym = try ctx.addSymbol(.{
        .name = name,
        .kind = .generic_type,
        .ty = ctx.types.unknown_id,
        .decl_pos = builtin_pos,
        .scope = module_scope,
    });
    if (named_in) |scope| try ctx.addToScope(scope, sym);

    const arena = ctx.arena.allocator();
    const param_syms = try arena.alloc(SymbolId, param_names.len);
    const param_tys = try arena.alloc(TypeId, param_names.len);
    for (param_names, 0..) |pname, i| {
        // Generic parameters are detached: in the symbol table, not in a scope.
        param_syms[i] = try ctx.addSymbol(.{
            .name = pname,
            .kind = .generic_param,
            .ty = ctx.types.unknown_id,
            .decl_pos = builtin_pos,
            .scope = module_scope,
        });
        param_tys[i] = try ctx.intern(.{ .type_var = ctx.ref(param_syms[i]) });
    }
    try ctx.setTypeParams(sym, param_syms);
    const self_ty = try ctx.intern(.{ .parameterized_nominal = .{ .sym = ctx.ref(sym), .args = param_tys } });
    return .{ .sym = sym, .params = param_tys, .self_ty = self_ty };
}

/// A built-in method, with what it needs of its type's parameter `T`
/// (`sema.Needs`), or null when it needs nothing: every method that
/// copies a `T`, out of what it keeps or into elements it makes, says so.
/// Method `m`, which keeps nothing it is given: its result and self
/// hold no view of an argument.
fn copiesArgs(m: Field) Field {
    var out = m;
    out.origins = .{ .result = 0, .stores = 0 };
    return out;
}

fn method(ctx: *SemContext, name: []const u8, self_mode: SelfMode, params: []const TypeId, returns: TypeId, needs: ?*const sema.Needs) Error!Field {
    const ty = try ctx.intern(.{ .function = .{
        .params = try ctx.dupeIds(params),
        .returns = returns,
        .is_sub = returns == ctx.types.void_id,
    } });
    return .{ .name = name, .ty = ty, .decl_pos = builtin_pos, .is_method = true, .self_mode = self_mode, .needs = needs };
}

/// The tables behind `Map` and `Set` (src/ordered.zig), `OrderedMap[K,
/// V]` and `OrderedSet[K]`, and behind `HashMap` and `HashSet`
/// (src/unordered.zig), `UnorderedMap[K, V]` and `UnorderedSet[K]`, whose
/// members std/prelude.rig's types call. Module 0 registers them with
/// the other built-ins, and only std.prelude's scope names them
/// (`seedBuiltins`): no program writes one. Each member's origins are those a
/// Rig declaration of its signature with no `from` or `keeps` would have
/// (`sema.signatureOrigins`), so a wrapper of the same signature passes
/// on exactly what it does.
fn registerTables(ctx: *SemContext, module_scope: ScopeId) Error!void {
    const b = &ctx.program_types.builtins;
    b.ordered_map = ctx.ref(try registerTable(ctx, module_scope, "OrderedMap", true, true));
    b.ordered_set = ctx.ref(try registerTable(ctx, module_scope, "OrderedSet", false, true));
    b.unordered_map = ctx.ref(try registerTable(ctx, module_scope, "UnorderedMap", true, false));
    b.unordered_set = ctx.ref(try registerTable(ctx, module_scope, "UnorderedSet", false, false));
}

/// One table (`registerTables`): a Map's, of keys and values, or a Set's,
/// of keys; walked in order by runs (`ordered`), or slot by slot.
fn registerTable(ctx: *SemContext, module_scope: ScopeId, name: []const u8, is_map: bool, ordered: bool) Error!SymbolId {
    const int = ctx.types.int_id;
    const opt_int = try ctx.intern(.{ .optional = int });
    const boolean = ctx.types.bool_id;
    const void_id = ctx.types.void_id;
    const g = try addGeneric(ctx, module_scope, module_scope, name, if (is_map) &.{ "K", "V" } else &.{"K"});
    const k = g.params[0];
    const read_self = try ctx.intern(.{ .read_view = g.self_ty });
    const write_self = try ctx.intern(.{ .write_view = g.self_ty });
    const read_k = try ctx.intern(.{ .read_view = k });
    var fields: std.ArrayList(Field) = .empty;
    defer fields.deinit(ctx.allocator);
    const a = ctx.allocator;
    try fields.append(a, try tableMethod(ctx, "find", .read, &.{ read_self, read_k }, opt_int));
    try fields.append(a, try tableMethod(ctx, "key", .read, &.{ read_self, int }, read_k));
    if (is_map) {
        const v = g.params[1];
        const read_v = try ctx.intern(.{ .read_view = v });
        const write_v = try ctx.intern(.{ .write_view = v });
        const opt_v = try ctx.intern(.{ .optional = v });
        const update_f = try sema.callableOfFn(ctx, try ctx.intern(.{ .function = .{ .params = try ctx.dupeIds(&.{ read_k, write_v }), .returns = void_id, .is_sub = true } }));
        const retain_f = try sema.callableOfFn(ctx, try ctx.intern(.{ .function = .{ .params = try ctx.dupeIds(&.{ read_k, write_v }), .returns = boolean, .is_sub = false } }));
        try fields.appendSlice(a, &.{
            try tableMethod(ctx, "value", .read, &.{ read_self, int }, read_v),
            try tableMethod(ctx, "value_mut", .write, &.{ write_self, int }, write_v),
            try tableMethod(ctx, "put", .write, &.{ write_self, k, v }, boolean),
            try tableMethod(ctx, "replace", .write, &.{ write_self, k, v }, opt_v),
            try tableMethod(ctx, "put_if_absent", .write, &.{ write_self, k, v }, boolean),
            // The unordered table's `ensure` gives a view of the value where
            // its probe found or put the key, and writes the count to the
            // HashMap's `len` only for a new one (`notFromLen`); the ordered
            // table's gives the entry's index.
            if (ordered) try tableMethod(ctx, "ensure", .write, &.{ write_self, k, v }, int) else try notFromLen(try tableMethod(ctx, "ensure", .write, &.{ write_self, k, v, try ctx.intern(.{ .write_view = int }) }, write_v)),
            try tableMethod(ctx, "insert_new", .write, &.{ write_self, k, v }, int),
            try tableMethod(ctx, "take", .write, &.{ write_self, read_k }, opt_v),
            try viewsEntries(try tableMethod(ctx, "update", .write, &.{ write_self, update_f }, void_id)),
            try viewsEntries(try tableMethod(ctx, "retain", .write, &.{ write_self, retain_f }, void_id)),
        });
    } else {
        const opt_k = try ctx.intern(.{ .optional = k });
        const retain_f = try sema.callableOfFn(ctx, try ctx.intern(.{ .function = .{ .params = try ctx.dupeIds(&.{read_k}), .returns = boolean, .is_sub = false } }));
        try fields.appendSlice(a, &.{
            try tableMethod(ctx, "add", .write, &.{ write_self, k }, boolean),
            try tableMethod(ctx, "take", .write, &.{ write_self, read_k }, opt_k),
            try tableMethod(ctx, "retain", .write, &.{ write_self, retain_f }, void_id),
        });
    }
    try fields.append(a, try tableMethod(ctx, "count", .read, &.{read_self}, int));
    if (is_map) {
        // A lookup that hands back the value's view at once, so the entry
        // it found is read where it was found, in either table: declared
        // as a Rig `fun get(?@, k: ?K) -> (?V)? from @` would be
        // (`fromSelf`, whose comment says why that is sound).
        const v = g.params[1];
        const opt_read_v = try ctx.intern(.{ .optional = try ctx.intern(.{ .read_view = v }) });
        const opt_write_v = try ctx.intern(.{ .optional = try ctx.intern(.{ .write_view = v }) });
        try fields.appendSlice(a, &.{
            try fromSelf(try tableMethod(ctx, "get", .read, &.{ read_self, read_k }, opt_read_v)),
            try fromSelf(try tableMethod(ctx, "edit", .write, &.{ write_self, read_k }, opt_write_v)),
        });
    }
    if (ordered) {
        try fields.appendSlice(a, &.{
            try tableMethod(ctx, "written", .read, &.{read_self}, int),
            try tableMethod(ctx, "holes", .read, &.{read_self}, boolean),
            try tableMethod(ctx, "live_from", .read, &.{ read_self, int }, int),
            try tableMethod(ctx, "gone_from", .read, &.{ read_self, int }, int),
            try tableMethod(ctx, "nth", .read, &.{ read_self, int }, int),
        });
    } else {
        try fields.appendSlice(a, &.{
            try tableMethod(ctx, "next_slot", .read, &.{ read_self, try ctx.intern(.{ .write_view = int }), try ctx.intern(.{ .write_view = int }) }, int),
        });
    }
    try fields.appendSlice(a, &.{
        try tableMethod(ctx, "clear", .write, &.{write_self}, void_id),
        try tableMethod(ctx, "reserve", .write, &.{ write_self, int }, void_id),
    });
    try setFields(ctx, g.sym, fields.items);
    return g.sym;
}

/// A member of a table, with the origins of its signature.
fn tableMethod(ctx: *SemContext, name: []const u8, self_mode: SelfMode, params: []const TypeId, returns: TypeId) Error!Field {
    var f = try method(ctx, name, self_mode, params, returns, null);
    var scratch = std.heap.ArenaAllocator.init(ctx.allocator);
    defer scratch.deinit();
    f.origins = try sema.signatureOrigins(ctx, scratch.allocator(), ctx.types.get(f.ty).function);
    return f;
}

/// `f`, which calls its function value with a view of each key and a
/// write view of the key's value, both the table's own
/// (`Field.views_entries`): as a Rig body that did so, it refuses an
/// instance whose value type can hold the key's view (SPEC "Generic
/// bodies").
fn viewsEntries(f: Field) Error!Field {
    var out = f;
    out.views_entries = true;
    return out;
}

/// The unordered table's `ensure` with its result's origin narrowed to
/// self, its key, and its value, as `from @, k, v` narrows a Rig
/// declaration's (`registerTable`): its last parameter, the HashMap's
/// `len`, is only written with the count, never handed back or stored.
fn notFromLen(f: Field) Error!Field {
    var out = f;
    out.origins.result &= sema.paramBit(0) | sema.paramBit(1) | sema.paramBit(2);
    out.origins.declared = true;
    return out;
}

/// `f` with its result's origin narrowed to self, as `from @` narrows a
/// Rig declaration's (`registerTable`): the `get` and `edit` of both the
/// ordered and the unordered table. Sound only because each runtime's
/// `get` and `edit` (src/ordered.zig, src/unordered.zig) hash the key
/// and compare it, and never return or store it or anything reached
/// through it; a runtime that returned something reached through `k`
/// would make the narrowing unsound.
fn fromSelf(f: Field) Error!Field {
    var out = f;
    out.origins.result &= sema.paramBit(0);
    out.origins.declared = true;
    return out;
}

fn setFields(ctx: *SemContext, sym: SymbolId, fields: []const Field) Error!void {
    ctx.symbols.items[sym].fields = try ctx.arena.allocator().dupe(Field, fields);
}

test "builtins: registered with methods" {
    var ctx = try SemContext.init(std.testing.allocator, "");
    defer ctx.deinit();
    const scope = try ctx.pushScopeKind(sema.scope_invalid, .module);
    try registerBuiltins(&ctx, scope);
    const list = ctx.lookup(scope, "List").?;
    try std.testing.expectEqual(ctx.builtins.list, ctx.ref(list));
    try std.testing.expectEqual(@as(usize, 17), ctx.symbols.items[list].fields.?.len);
    try std.testing.expect(ctx.lookup(scope, "T") == null);
}

test "builtins: a method that declares needs is a generic type's, with a T" {
    var ctx = try SemContext.init(std.testing.allocator, "");
    defer ctx.deinit();
    const scope = try ctx.pushScopeKind(sema.scope_invalid, .module);
    try registerBuiltins(&ctx, scope);
    var declared: usize = 0;
    for (ctx.symbols.items) |sym| for (sym.fields orelse &.{}) |f| if (f.needs != null) {
        // `meetsNeeds` reads `T` from the type's arguments at the call.
        try std.testing.expect(f.is_method);
        try std.testing.expectEqual(sema.SymbolKind.generic_type, sym.kind);
        try std.testing.expect(sym.type_params != null and sym.type_params.?.len >= 1);
        declared += 1;
    };
    // `Cell.get`, `List.get`, `List.filled`, `List.resize`,
    // `List.extend`, `List.extend_from_bytes`, `Signal.get`.
    try std.testing.expectEqual(@as(usize, 7), declared);
}

/// A type a compile-time argument can have: one written as a literal,
/// an enum value, or `none`.
fn isCtValueType(ctx: *const SemContext, ty: TypeId) bool {
    if (ty == ctx.types.invalid_id or ty == ctx.types.unknown_id) return true;
    return switch (ctx.types.get(ty)) {
        .optional => |inner| isCtValueType(ctx, inner),
        else => sema.isCopyPrimitive(ctx, ty) or sema.isPlainEnum(ctx, ty),
    };
}
