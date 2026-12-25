//! The walk: what each construct does to the abstract state, grouped by
//! the Core sentence it follows (docs/CORE.md section 2).

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const lowering = @import("../lower.zig");
const diag = @import("../diag.zig");
const self_check = @import("build_options").self_check;
const Sexp = parser.Sexp;
const ir = parser.ir;
const Tag = rig.Tag;
const TypeId = sema.TypeId;
const Error = std.mem.Allocator.Error;
const state = @import("state.zig");
const live = @import("live.zig");
const rules = @import("rules.zig");
const origins = @import("origins.zig");
const exits = @import("exits.zig");
const generic = @import("generic.zig");
const again = @import("again.zig");
const types = @import("types.zig");
const notes = @import("notes.zig");
const lowered = @import("lowered.zig");
const lir = @import("../lir.zig");
const Checker = state.Checker;
const Loan = state.Loan;
const LoanKind = state.LoanKind;
const LoopCtx = state.LoopCtx;
const Part = state.Part;
const PathId = state.PathId;
const Paths = state.Paths;
const Reader = state.Reader;
const Ref = state.Ref;
const Sink = state.Sink;
const State = state.State;
const Tail = state.Tail;
const Value = state.Value;
const Var = state.Var;
const VarId = state.VarId;
const Via = state.Via;
const containsLoan = state.containsLoan;
const sameNode = state.sameNode;
const stateAt = Checker.stateAt;
const unsigiled = state.unsigiled;
const whole_path = state.whole_path;
const ExitTo = exits.ExitTo;
const staticParamHint = generic.staticParamHint;
const module_level_rule = notes.module_level_rule;
const part_copies_rule = notes.part_copies_rule;

/// The call a destructure's value is: alone, or under `!`, `?`, or a
/// fallback that jumps.
pub fn resultsCall(value: Sexp) Sexp {
    return switch (value.kind() orelse return .nil) {
        .call => value,
        .propagate, .propagate_none => ir.get(value, .value),
        .@"??" => ir.@"??".left(value),
        .@"catch" => ir.Catch.value(value),
        else => .nil,
    };
}

pub fn hasLoanOn(loans: []const Loan, root: VarId) bool {
    for (loans) |l| if (l.root == root) return true;
    return false;
}

// -----------------------------------------------------------------------------
// Declarations, functions, statements, and blocks
// -----------------------------------------------------------------------------

pub fn walkDecl(self: *Checker, sexp: Sexp) Error!void {
    switch (rig.declClass(sexp.kind() orelse return)) {
        .module => {
            // What no function holds (the module's constants, and what
            // its types declare by value) is one compile-time body,
            // walked first, in the order it was lowered; then the code.
            // The body is done with before the code is walked, so it
            // and its index are freed then.
            const saved_lir = self.lir_body;
            const saved_phase = self.decl_phase;
            defer self.lir_body = saved_lir;
            defer self.decl_phase = saved_phase;
            self.lir_body = try lowered.enter(self, sexp);
            self.const_at = 0;
            self.decl_phase = .values;
            for (ir.Module.decls(sexp)) |c| if (rig.isModuleConst(c)) try walkDecl(self, c);
            for (ir.Module.decls(sexp)) |c| if (!rig.isModuleConst(c)) try walkDecl(self, c);
            self.lir_body = null;
            lowered.dropConstants(self);
            self.decl_phase = .code;
            for (ir.Module.decls(sexp)) |c| if (!rig.isModuleConst(c)) try walkDecl(self, c);
            // A body with an error in it may be walked in part.
            if (self_check and self.errors_found == 0) expectViewsWalked(self, sexp);
        },
        .code, .api => if (self.decl_phase != .values) try walkCode(self, sexp),
        .type => {
            const saved = self.decl_owner;
            defer self.decl_owner = saved;
            self.decl_owner = self.sema.symbolOf(ir.get(sexp, .name));
            for (ir.rest(sexp, .members)) |c| try walkDecl(self, c);
        },
        .public => try walkDecl(self, ir.Pub.decl(sexp)),
        .bodiless => {},
        .value => if (self.decl_phase == .values) try walkConstant(self, sexp),
        .none => rig.notDeclared(sexp),
    }
}

/// A statement of the module's compile-time body: its next statement,
/// as lowering made them in the order `walkDecl` walks them.
fn walkConstant(self: *Checker, sexp: Sexp) Error!void {
    const st = lowered.stmtsOf(self, self.lir_body.?.f.body);
    const i = self.const_at;
    self.const_at += 1;
    _ = try walkStmtValueE(self, if (i < st.len()) lowered.stmtAt(self, st.at(i)) else lowered.uncovered(self, sexp), null);
}

/// A function, method, drop body, test, or an API's defaults and an
/// addition's methods.
fn walkCode(self: *Checker, sexp: Sexp) Error!void {
    switch (sexp.kind() orelse return) {
        .fun, .sub => {
            // A method of a generic type: what its body requires of a
            // function value is checked at each call of it.
            const saved = self.method_pos;
            defer self.method_pos = saved;
            const name = ir.get(sexp, .name);
            if (self.fn_depth == 0) self.method_pos = if (generic.genericOwner(self) and name == .src) name.src.pos else null;
            try walkFun(self, sexp, name, sema.tparamsOf(sexp), ir.get(sexp, .params), rig.returnType(sexp), ir.get(sexp, .body));
        },
        .drop_decl => try walkFun(self, sexp, .nil, .nil, ir.DropDecl.params(sexp), .nil, ir.DropDecl.body(sexp)),
        .@"test" => try walkFun(self, sexp, .nil, .nil, .nil, .nil, ir.Test.body(sexp)),
        // An API's defaults, and an addition's methods (whose origins
        // its conformance holds, `declOrigins`).
        .api, .api_add => {
            const saved = self.decl_owner;
            defer self.decl_owner = saved;
            self.decl_owner = if (sexp.isKind(.api)) self.sema.symbolOf(ir.Api.name(sexp)) else null;
            for (ir.rest(sexp, .members)) |c| {
                if ((c.isKind(.fun) or c.isKind(.sub)) and ir.get(c, .body) != .nil) try walkDecl(self, c);
            }
        },
        else => rig.notDeclared(sexp),
    }
}

/// That the body `root` declares was walked, and a named one against the
/// signature its symbol holds: emit writes no other
/// (`SemContext.walked_bodies`).
fn noteWalked(self: *Checker, root: Sexp, name: Sexp) Error!void {
    if (name == .src and origins.originsOf(self, name) == null) return;
    if (sema.decisionKeyOf(root)) |k| try self.interner.walked_bodies.put(self.interner.allocator, k, {});
}

/// Walk a function, method, drop body or test body, declared by `root`.
/// `tparams`: its compile-time parameters, whose values (`n: Int`) are
/// Copy.
pub fn walkFun(self: *Checker, root: Sexp, name: Sexp, tparams: Sexp, params: Sexp, returns: Sexp, body: Sexp) Error!void {
    const top = self.fn_depth == 0 and self.item == null and self.asks == null;
    const found = self.errors_found;
    const reqs = self.plain_reqs.items.len;
    if (top) self.items_seen.clearRetainingCapacity();
    const again_body: sema.BodyAgain = .{ .root = root, .name = name, .tparams = tparams, .params = params, .returns = returns, .body = body, .owner = self.decl_owner, .method = self.method_pos };
    const tvars = if (top) try again.typeParams(self, again_body) else null;
    var open = false;
    if (tvars != null) self.open = &open;
    const walked = walkFunOnce(self, root, name, tparams, params, returns, body);
    if (tvars != null) self.open = null;
    try walked;
    if (top) try noteWalked(self, root, name);
    if (top and self.items_seen.items.len > 0) try generic.walkItemInstances(self, root, name, tparams, params, returns, body);
    if (tvars) |tv| if (self.errors_found == found) try again.record(self, again_body, tv, self.plain_reqs.items.len > reqs and again.anyOpen(self.sema, tv), open);
}

pub fn walkFunOnce(self: *Checker, root: Sexp, name: Sexp, tparams: Sexp, params: Sexp, returns: Sexp, body: Sexp) Error!void {
    const saved_func = self.func;
    const saved_body = self.fn_body;
    const saved_start = self.fn_start;
    const saved_loop = self.loop;
    const saved_reachable = self.reachable;
    defer {
        self.func = saved_func;
        self.fn_body = saved_body;
        self.fn_start = saved_start;
        self.loop = saved_loop;
        self.reachable = saved_reachable;
    }
    const ret_ty = types.fnReturnType(self, name);
    const returns_value = returns != .nil and !types.isVoid(self, ret_ty);
    self.func = .{ .ret_may_view = returns_value and types.returnMayView(self, ret_ty, returns), .ret_ty = if (returns_value) ret_ty else null, .origins = origins.declOrigins(self, name), .written_reqs_start = @intCast(self.written_reqs.items.len) };
    self.fn_body = body;
    self.fn_start = notes.startOf(self, root);
    self.loop = null;
    // The body runs when called, not here: its effects on anything
    // outside it are undone afterwards.
    const outer = try self.here();
    self.reachable = true;
    const top = self.fn_depth == 0;
    const saved_lir = self.lir_body;
    defer self.lir_body = saved_lir;
    self.lir_body = try lowered.enter(self, root);
    if (top) self.nll = true;
    defer if (top) {
        self.nll = false;
    };
    self.fn_depth += 1;
    defer self.fn_depth -= 1;

    try self.pushScopeFor(.function, .nil);
    for (tparams.items()) |p| if (p != .src) try bindParam(self, p);
    try bindParams(self, params);
    try origins.bindSelfPaths(self);
    const result = try walkBody(self, returns_value);
    if (self.reachable and name == .src and self.sema.declaredNever(name.src.pos)) try exits.neverEnded(self, name, body);
    try self.popScopeWith(result.loans);
    try generic.requireWritten(self);
    if (name != .nil) try origins.checkOrigins(self, name, params);
    try self.rewind(outer);
    if (top) try notes.finishBinds(self);
    // Nothing allocated for a module-level function outlives it.
    if (self.fn_depth == 1) _ = self.fn_arena_state.reset(.{ .retain_with_limit = 1 << 20 });
}

/// Walk a function body in the current scope. When the function
/// returns a value, its last expression is the return value, whose
/// loans it gives.
pub fn walkBody(self: *Checker, returns_value: bool) Error!Value {
    const st = lowered.stmtsOf(self, self.lir_body.?.f.body);
    var result: Value = .{};
    for (0..st.len()) |i| {
        if (try exits.unreached(self, st, i)) break;
        const e = lowered.stmtAt(self, st.at(i));
        if (returns_value and st.yields(i)) {
            const saved_stmt = self.cur_stmt;
            self.cur_stmt = e.node;
            defer self.cur_stmt = saved_stmt;
            result = try walkReturnValueE(self, .{ .node = e.node, .id = e.id }, null);
            self.point = live.outOf(st.at(i));
        } else _ = try walkStmtValueE(self, e, null);
    }
    return result;
}

/// Bind the run-time parameters `params` of the function or closure
/// being checked, each with its index.
pub fn bindParams(self: *Checker, params: Sexp) Error!void {
    self.func.binding_params = true;
    defer self.func.binding_params = false;
    for (params.items()) |p| try bindParam(self, p);
}

pub fn bindParam(self: *Checker, p: Sexp) Error!void {
    var name_node: Sexp = .nil;
    var type_node: Sexp = .nil;
    var sugar: Ref = .none;
    switch (p) {
        .src => name_node = p,
        .list => switch (p.kind() orelse return) {
            .@":", .default => {
                name_node = ir.get(p, .name);
                type_node = ir.get(p, .type);
            },
            // `?@` / `!@` sugar.
            .read => {
                name_node = ir.Read.operand(p);
                sugar = .read;
            },
            .write => {
                name_node = ir.Write.operand(p);
                sugar = .write;
            },
            // `<@`: `Self`, owned.
            .move => name_node = ir.Move.operand(p),
            else => {},
        },
        else => return,
    }
    if (name_node != .src) return;
    const pos = name_node.src.pos;
    const ty = types.symType(self, name_node);
    var ref = sugar;
    if (ref == .none) ref = types.refOfType(self, ty);
    if (ref == .none) ref = if (type_node.isKind(.read_view)) .read else if (type_node.isKind(.write_view)) .write else .none;
    const index = self.func.params;
    if (self.func.binding_params) self.func.params += 1;
    const id = try self.addVar(.{
        .name = types.text(self, name_node),
        .decl = pos,
        .sym = self.bindingOf(name_node),
        .ty = ty,
        .kind = .param,
        .ref = ref,
        .param_index = if (self.func.binding_params and index < @bitSizeOf(sema.ParamMask)) @intCast(index) else null,
        // Written `f: once ?fun() -> T`, as the function's origins record.
        .once = self.func.binding_params and index < @bitSizeOf(sema.ParamMask) and self.func.origins.once & sema.paramBit(index) != 0,
    }, .{});
    if (ty) |t| if (sema.mayBeTask(self.sema, t) and std.mem.eql(u8, types.text(self, name_node), "_")) try exits.checkUnnamed(self, name_node, t, .bound);
    // Views handed in by the caller: an external loan on the param
    // itself marks them as returnable and conflict-free. It is a
    // write loan when the param holds a write view, as `!T` or
    // inside an optional (`(!T)?`): whatever unwraps it writes
    // through that loan to what the caller owns (`callerOwns`).
    if (ref != .none or (ty != null and types.mayCarryLoan(self, ty))) {
        const writes = ref == .write or types.carriesWriteView(self, ty);
        self.replaceFlow(id, .{ .loans = try self.oneLoan(.{ .root = id, .kind = if (writes) .write else .read, .pos = pos, .ext = true }) });
    }
}

/// Walk one statement; its temporary views end with it. With
/// `sink`, its value is consumed there (a loop's `as` condition).
pub fn walkStmtValueE(self: *Checker, e: lowered.Expr, sink: ?Sink) Error!Value {
    const stmt = e.node;
    const p = notes.span(self, stmt);
    if (!p.isEmpty()) self.anchor = p.start;
    if (!self.reachable) {
        if (self_check) try noteUnwalked(self, stmt);
        return .{};
    }
    // The temporaries from before stay first: every state the
    // statement reaches keeps them, and a scope it leaves is younger.
    const temps_len = self.temps.items.len;
    const saved_stmt = self.cur_stmt;
    self.cur_stmt = stmt;
    defer self.cur_stmt = saved_stmt;
    const out = live.stmtOut(self, e);
    const saved_out = self.stmt_out;
    if (out) |o| self.stmt_out = o;
    defer self.stmt_out = saved_out;
    if (e.r) |r| self.point = live.inOf(r);
    const vars_mark: VarId = @intCast(self.vars.items.len);
    const v = if (sink) |k| try walkConsumedE(self, e, k) else try walkE(self, e);
    // Its temporaries end where it does.
    if (out) |o| self.point = o;
    self.temps.shrinkRetainingCapacity(@min(temps_len, self.temps.items.len));
    try endTemps(self, try lowered.stmtEnds(self, e, vars_mark));
    return v;
}

/// Walk a `(block ...)` in its own scope; its value is the value of
/// its last statement, which may not view the block's own locals.
pub fn walkBlock(self: *Checker, e: lowered.Expr) Error!Value {
    const block = e.node;
    const st = lowered.stmtsOf(self, lowered.blockOf(self, e) orelse lowered.uncovered(self, block));
    const t = takeTail(self, block);
    try self.pushScopeFor(.block, block);
    var v: Value = .{};
    for (0..st.len()) |i| {
        if (try exits.unreached(self, st, i)) break;
        const s = lowered.stmtAt(self, st.at(i));
        if (i + 1 < st.len()) _ = try walkStmtValueE(self, s, null) else v = try walkTailStmt(self, s, t);
    }
    v = try self.leaveScope(v);
    return if (self.reachable) v else .{};
}

/// Walk `stmt`, a block's last statement or a `match` arm's body, as
/// a statement whose value `t`, if any, consumes: its temporaries
/// end with it, and its tail name moves before the scope's defers
/// run, as emit takes it there.
pub fn walkTailStmt(self: *Checker, e: lowered.Expr, t: ?Tail) Error!Value {
    const stmt = e.node;
    if (t) |ctx| markTail(self, stmt, ctx);
    const v = try walkStmtValueE(self, e, null);
    if (t) |ctx| {
        self.tail = null;
        if (stmt == .src and self.reachable) try consumeTailName(self, stmt, ctx);
    }
    return v;
}

// -----------------------------------------------------------------------------
// Expressions: what each form hands over
// -----------------------------------------------------------------------------

/// Walk expression `e`, whose operands, in a lowered body, are its
/// LIR operation's.
pub fn walkE(self: *Checker, ex: lowered.Expr) Error!Value {
    const sexp = ex.node;
    const back = live.enter(self, ex);
    defer self.point = back;
    // An API object of a read view of plain data, or of a type
    // parameter's value, views a copy, a local of the erasing block
    // (`sema.Erasure.copy`): its loan is on that copy, which keeps
    // what the view kept, never on what the view reached.
    const ctx = self.sema;
    if (ctx.facts.erasures.count() > 0) if (ctx.erasureOf(sexp)) |e| if (e.copy) {
        const v = try walkUnerased(self, ex);
        const pos = notes.startOf(self, sexp);
        const viewed = if (sexp.isKind(.read)) ir.Read.operand(sexp) else sexp;
        const id = try self.addVar(.{ .name = try std.fmt.allocPrint(self.arena(), "the copy of {s}", .{notes.spanText(self, viewed)}), .decl = pos, .ty = e.from, .kind = .hidden, .erased_of = notes.spanText(self, viewed), .erased_view = e.view }, .{ .loans = v.loans });
        return .{ .loans = try self.oneLoan(.{ .root = id, .kind = .read, .pos = pos }) };
    };
    return walkUnerased(self, ex);
}

pub fn walkUnerased(self: *Checker, e: lowered.Expr) Error!Value {
    const sexp = e.node;
    const ctx = self.sema;
    switch (sexp) {
        // Plain data read through a view is copied where it stands,
        // and keeps nothing viewed (Core §6).
        .src => {
            if (bareView(self, sexp)) |view| return walkImplicitView(self, e, view);
            if (ctx.readsThrough(sexp)) if (ctx.typeOf(sexp)) |ty| {
                const reached = sema.unwrapViews(ctx, ty);
                if (!types.mayCarryLoan(self, reached) and !generic.genericType(self, reached)) {
                    const temps_start = self.temps.items.len;
                    _ = try walkName(self, sexp, false);
                    self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
                    return .{};
                }
            };
            return walkName(self, sexp, false);
        },
        .list => {},
        else => return .{},
    }
    const kind = sexp.kind() orelse return .{};
    // The value a header holds is read from its hidden var.
    if (self.held) |h| if (sexp.list.ptr == h.base.list.ptr) {
        try rules.checkReadable(self, h.id, takePlaceRead(self, sexp), notes.startOf(self, sexp));
        return live.varValue(self, h.id);
    };
    if (bareView(self, sexp)) |view| return walkImplicitView(self, e, view);
    // A temporary is taken into its statement's slot: a block or
    // `match` value's tail leaves its scope as it would for a binding.
    if (ctx.dropsTemp(sexp)) {
        try rules.checkBindingCopy(self, sexp);
        setTail(self, sexp, .binding);
        return holdTemp(self, sexp, try walkList(self, e, kind));
    }
    // A view its context reads through gives the value it reaches;
    // when that holds no view, the loans taken to reach it end here.
    if (ctx.readsThrough(sexp)) if (ctx.typeOf(sexp)) |ty| {
        const temps_start = self.temps.items.len;
        const view = try walkList(self, e, kind);
        try noteReached(self, sexp, view);
        return copiedOut(self, sema.unwrapViews(ctx, ty), temps_start, view);
    };
    const temps_start = self.temps.items.len;
    const v = try walkList(self, e, kind);
    // A value that can hold no view carries no loan: the loans taken
    // to make it end here, but for those something else holds (a
    // store, a temporary's `drop` body), which are not temporaries
    // (Core §6, sentence 6).
    if (carriesNoLoan(self, sexp)) self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
    return v;
}

/// Whether the value of `e` can carry no loan: its type holds no
/// view, it is no callable, whose captures it carries, no value of a
/// type parameter's type, which an instance's may hold, and no arm
/// of `task.select`, which views until its select returns.
pub fn carriesNoLoan(self: *const Checker, e: Sexp) bool {
    if (e.isKind(.lambda)) return false;
    const ty = types.exprType(self, e) orelse return false;
    if (types.mayCarryLoan(self, ty) or generic.genericType(self, ty)) return false;
    const ctx = self.sema;
    return sema.calledFn(ctx, ty) == null and !sema.holdsCallable(ctx, ty) and !(e.isKind(.call) and ctx.selectArmOf(e) != null);
}

/// `v`, a view walked from `temps_start`, read through for the value
/// of type `reached` it reaches: a copy of that value. When the value
/// holds no view, the loans taken to reach it end here. A view read
/// through a view is a copy of the view: it keeps what the view
/// keeps, not the view that reached it, and a `?String`'s views end
/// here but for those it keeps.
pub fn copiedOut(self: *Checker, reached: TypeId, temps_start: usize, v: Value) Error!Value {
    const ctx = self.sema;
    if (!types.mayCarryLoan(self, reached)) {
        generic.taintGeneric(self, reached, v);
        self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
        return .{};
    }
    if (sema.holdsViewOnly(ctx, reached)) return keepViewTemps(self, temps_start, try origins.carry(self, reached, v));
    return origins.carry(self, reached, v);
}

/// The value `holder`, the operand of `a ?? b` or `a catch b` (`node`),
/// gives the fallback form: what its payload views, copied out where
/// `node` copies it (`SemContext.copiesPayload`), else the payload as
/// it is. `t` consumes the form's value, if anything does.
pub fn walkPayloadHolder(self: *Checker, node: Sexp, he: lowered.Expr, t: ?Tail) Error!Value {
    const ctx = self.sema;
    if (!ctx.copiesPayload(node)) return walkTailPartE(self, he, passedOn(t, .fallback));
    const temps_start = self.temps.items.len;
    const v = try walkE(self, he);
    const viewed = sema.payloadViewed(ctx, ctx.typeOf(he.node) orelse return v) orelse return v;
    return copiedOut(self, viewed, temps_start, v);
}

pub fn walkList(self: *Checker, ex: lowered.Expr, kind: Tag) Error!Value {
    const sexp = ex.node;
    switch (kind) {
        // The type checker allows no declaration in a body.
        .fun, .sub, .drop_decl, .@"test", .@"struct", .@"enum", .errors, .generic_struct, .generic_enum, .api, .api_add, .module, .@"pub", .use, .type, .@"extern", .extern_fun, .extern_sub, .zig_extern, .zig_const, .error_join, .api_type => std.debug.panic("internal error: a `{s}` in a body", .{@tagName(kind)}),
        .set => try walkSet(self, sexp, lowered.stepsIn(self, ex)),
        .destructure => try walkDestructure(self, ex),
        .drop => try walkDrop(self, ex),
        .@"return" => try walkReturn(self, ex),
        .@"break" => try exits.walkJump(self, ex, .brk),
        .@"continue" => try exits.walkJump(self, ex, .cont),
        .panic => try walkPanic(self, ex),
        .@"defer", .@"errdefer" => try exits.walkDefer(self, ex),
        .gives_up => try exits.walkGivesUp(self, sexp),
        else => return switch (kind) {
            .block => walkBlock(self, ex),
            .move => blk: {
                if (self_check) expectRole(self, lowered.operand(self, ex, 0), .{ .use = .move });
                break :blk walkMove(self, lowered.operand(self, ex, 0));
            },
            // A view the type checker rejected makes no loan.
            .read, .write => if (types.rejected(self, sexp))
                walkRejectedView(self, lowered.operand(self, ex, 0))
            else if (blk: {
                if (self_check) expectRole(self, lowered.operand(self, ex, 0), .{ .use = if (sexp.isKind(.read)) .read_view else .write_view, .elems = viewsElements(self, sexp) });
                break :blk viewsElements(self, sexp);
            })
                // `?a` viewed as `?a[..]`, `!a` as `!a[..]`, `?t` of a
                // String as `?t[..]`.
                walkElems(self, ex, lowered.operand(self, ex, 0), if (sexp.isKind(.read)) .read else .write)
            else
                walkView(self, lowered.operand(self, ex, 0), loanOf(self, sexp)),
            .clone, .weak => walkCloneWeak(self, ex),
            .share => walkShare(self, ex),
            .box => blk: {
                if (self_check) expectRole(self, lowered.operand(self, ex, 0), .{ .sink = .box });
                break :blk walkConsumedE(self, lowered.operand(self, ex, 0), .box);
            },
            .lambda => walkLambda(self, ex, false),
            .@"if" => walkIf(self, ex),
            .@"while" => walkWhile(self, ex),
            .@"for" => walkFor(self, ex),
            .labeled => walkLabeled(self, ex),
            .match => walkMatch(self, ex),
            .@"catch" => walkCatch(self, ex),
            .@"??" => walkNullish(self, ex),
            .propagate, .propagate_none => walkPropagate(self, ex),
            .call => blk: {
                try exits.checkMadeBefore(self, ir.Call.args(sexp));
                break :blk walkCall(self, ex);
            },
            // A destructure's target takes its result's loans.
            .result_part => self.part_value,
            .member, .index, .inst => if (self.sema.instanceOf(sexp) != null) .{} else walkMember(self, ex),
            .kwarg => blk: {
                if (self_check) expectRole(self, lowered.operand(self, ex, 1), .{ .sink = .argument });
                break :blk walkConsumedE(self, lowered.operand(self, ex, 1), .argument);
            },
            .array => blk: {
                try exits.checkMadeBefore(self, ir.Array.elems(sexp));
                var v: Value = .{};
                for (0..ir.Array.elems(sexp).len) |i| {
                    if (self_check) expectRole(self, lowered.operand(self, ex, i), .{ .sink = .element });
                    v = try self.valueUnion(v, try walkConsumedE(self, lowered.operand(self, ex, i), .element));
                }
                break :blk v;
            },
            .array_fill => blk: {
                if (self_check) expectRole(self, lowered.operand(self, ex, 1), .{ .sink = .element });
                break :blk walkConsumedE(self, lowered.operand(self, ex, 1), .element);
            },
            // A template's value is a String made of its slots, which
            // it only reads, as `String(...)` reads its arguments: the
            // String holds their text, not them.
            .template => blk: {
                const temps_start = self.temps.items.len;
                try walkTemplateSlots(self, ex);
                self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
                break :blk .{};
            },
            // A block is walked by its region.
            .raw_block => walkTailPartE(self, .{ .node = ir.RawBlock.body(sexp), .id = ex.id, .r = ex.r }, takeTail(self, sexp)),
            .enum_lit, .symbol, .generic_inst => .{},
            .builtin => blk: {
                const saved = self.unrun;
                defer self.unrun = saved;
                self.unrun = saved or exits.givenTypes(self, sexp);
                var v: Value = .{};
                for (0..lowered.operandCount(ex)) |i| v = try self.valueUnion(v, try walkE(self, lowered.operand(self, ex, i)));
                break :blk v;
            },
            // Operators on values produce fresh Copy results. A binary
            // operator reads its left operand where it runs, and uses
            // it after the right one runs.
            // The right side of `and` and `or` runs only when the left
            // does not decide; the left is a `Bool`, which holds
            // nothing while it runs.
            .@"and", .@"or" => blk: {
                _ = try walkE(self, lowered.operand(self, ex, 0));
                _ = try walkMayRun(self, lowered.operand(self, ex, 1), null, ex, .{});
                break :blk .{};
            },
            .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .neg, .not, .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>", .@".." => blk: {
                const n = lowered.operandCount(ex);
                if (n == 2) {
                    _ = try walkThenHeld(self, lowered.operand(self, ex, 0), .operand, lowered.operand(self, ex, 1));
                } else for (0..n) |i| _ = try walkE(self, lowered.operand(self, ex, i));
                break :blk .{};
            },
            else => blk: {
                var v: Value = .{};
                for (0..lowered.operandCount(ex)) |i| v = try self.valueUnion(v, try walkE(self, lowered.operand(self, ex, i)));
                break :blk v;
            },
        },
    }
    return .{};
}

/// The operand of a view the type checker rejected: a closure
/// binding there was reported with it.
pub fn walkRejectedView(self: *Checker, e: lowered.Expr) Error!Value {
    const operand = e.node;
    const saved = self.viewing;
    defer self.viewing = saved;
    self.viewing = sema.decisionKeyOf(operand);
    if (operand == .src) if (self.find(operand)) |id| if (self.vars.items[id].closure) return .{};
    return walkE(self, e);
}

/// Walk an expression in a position that takes ownership of its value.
pub fn walkConsumedE(self: *Checker, e: lowered.Expr, sink: Sink) Error!Value {
    const expr = e.node;
    // A bare value viewed to read where a view is expected is walked as
    // `?expr` (`bareView`).
    if (self_check or self.sema.maybeBareView(expr)) if (lowered.implicitView(self, e)) |view| {
        if (self_check) {
            if (!self.sema.maybeBareView(expr)) noBareViewBit(self, expr);
            expectRole(self, e, .{ .use = .read_view, .implicit = true, .elems = viewsElements(self, expr) });
        }
        return walkImplicitView(self, e, view);
    };
    if (expr.isKind(.lambda)) {
        if (self_check) expectRole(self, e, .{ .use = .made });
        // A closure literal given to a call as a callable view
        // lives for the call; anywhere else it is reported by
        // walkLambda.
        if (sink == .argument and (types.viewsBy(self, expr, .callable) or self.in_rejected_call or types.rejected(self, expr))) self.lambda_ok = true;
        return walkE(self, e);
    }
    self.copy_reads = self.value_reads;
    self.value_reads = false;
    if (sink == .binding) try rules.checkBindingCopy(self, expr) else try rules.checkNoImplicitCopy(self, expr, sink, false);
    self.copy_reads = false;
    // Passing a held write view (`w`, `e.t`) passes it on: like `!w`,
    // it is a write view of its holder for as long as the result may
    // keep the view.
    // A `![]T` passed where a `[]T` is expected is viewed to read. One
    // read through for the plain data it reaches is copied where it
    // stands, as an operand is (Core §6), and passes nothing on.
    if (sink == .argument and isWriteViewPlace(self, expr) and !sema.copiedOut(self.sema, expr)) {
        if (self_check) expectRole(self, e, .{ .use = .pass_view, .read_only = types.viewsBy(self, expr, .read_only) });
        return walkView(self, e, if (types.viewsBy(self, expr, .read_only)) .read else .write);
    }
    if (self_check) expectRole(self, e, .{ .as_is = true });
    setTail(self, expr, sink);
    return walkE(self, e);
}

/// Mark `expr`, if it yields through its parts, as consumed by `sink`.
pub fn setTail(self: *Checker, expr: Sexp, sink: Sink) void {
    markTail(self, expr, .{ .node = 0, .sink = sink, .vars = @intCast(self.vars.items.len) });
}

/// Mark `expr`, a part of the value `t` consumes, as consumed too.
/// A loop's `else` is consumed by the loop's own value (`walkLoop`).
pub fn markTail(self: *Checker, expr: Sexp, t: Tail) void {
    const propagates = expr.isKind(.propagate) or expr.isKind(.propagate_none);
    if (!(propagates or sema.yieldsThroughParts(expr)) or expr.isKind(.@"while") or expr.isKind(.@"for") or expr.isKind(.labeled)) return;
    self.tail = t;
    self.tail.?.node = expr.list.id;
    self.tail.?.reads = t.reads or self.sema.readsThrough(expr);
}

/// `t` for what a form consumed as `t` says passes through whole, as `how`
/// says.
fn passedOn(t: ?Tail, how: state.Passed) ?Tail {
    var p = t orelse return null;
    p.passed = how;
    return p;
}

/// The consuming context of the branching `node`, if any.
pub fn takeTail(self: *Checker, node: Sexp) ?Tail {
    var t = self.tail orelse return null;
    if (t.node != node.list.id) return null;
    self.tail = null;
    // What `node` gives is its parts' tails, which move out.
    t.passed = .no;
    return t;
}

/// Walk a part of a consumed value (a branch, an arm, a handler):
/// its tail leaves it. A block part moves its tail name before its
/// defers run (`walkBlock`); a bare name part moves here.
pub fn walkTailPartE(self: *Checker, e: lowered.Expr, t: ?Tail) Error!Value {
    const body = e.node;
    const ctx = t orelse return walkE(self, e);
    markTail(self, body, ctx);
    const v = try walkE(self, e);
    self.tail = null;
    if (body == .src) try consumeTailName(self, body, ctx);
    return v;
}

/// `node`, a bare name at the tail of a value `t` consumes, leaves
/// its binding there, as emit takes it. A name the value itself
/// declares, which `t.sink` could not check, or one the function
/// returns, moves out, as `<x` would. A match payload named there
/// moves out of its scrutinee, which the check before the walk could
/// not see (the name is bound in the arm). One a `??` or the like passes
/// through (`Tail.passed`) stays bound, so an owner there is reported.
pub fn consumeTailName(self: *Checker, node: Sexp, t: Tail) Error!void {
    const sink = t.sink;
    const ctx = self.sema;
    // A name viewed where it stands (`ViewCheck.unmarkedView`), as a
    // match payload is where its arm gives a `?T`, leaves as that view
    // and stays bound: it neither moves nor copies, as `return x` there.
    if (bareView(self, node) != null) return;
    const sym = ctx.symbolOf(node) orelse return;
    const id = self.find(node) orelse return;
    const v = self.vars.items[id];
    if (v.decl != ctx.symbols.items[sym].decl_pos) return;
    if (!self.flowLive(id)) return;
    if (t.passed != .no) {
        // `sink`'s check found no var for a name the value declares.
        if (id < t.vars) return;
        const saved = self.copy_reads;
        defer self.copy_reads = saved;
        self.copy_reads = t.reads;
        self.inner_name = t.passed;
        defer self.inner_name = .no;
        return rules.checkNoImplicitCopy(self, node, sink, false);
    }
    if (!v.payload_view) {
        if ((sink == .ret or id >= t.vars) and !v.closure and !v.capture_resource) {
            if (leavesAsWriteView(self, v, node, if (sink == .ret) self.func.ret_ty else null)) {
                _ = try moveWriteView(self, id, node.src.pos);
            } else if (!v.loop_view and returnMoves(self, v)) {
                _ = try moveVar(self, id, node.src.pos, .move);
            }
        }
        return;
    }
    const k = types.owningKind(self, v.ty) orelse return;
    if (k == .generic and v.via != .owned) {
        // A copy for plain data; each instantiation is checked.
        return notes.reportAlias(self, node.src.pos, v.name, .name, k, .binding, v.ty, null);
    }
    _ = try movePayload(self, id, node.src.pos, "move");
}

/// A place whose value holds a write view (`w`, or a `(!T)?` name;
/// no field or element holds one): passing it on passes that view on.
pub fn isWriteViewPlace(self: *Checker, expr: Sexp) bool {
    if (!types.carriesWriteView(self, types.exprType(self, expr))) return false;
    return switch (types.hands(self, expr).kind) {
        .place, .part_of_made => true,
        .made, .view, .branches, .jump, .none => false,
    };
}

// -----------------------------------------------------------------------------
// Sentence 1: a bare name or place only reads
// -----------------------------------------------------------------------------

/// A bare use of a name.
pub fn walkName(self: *Checker, node: Sexp, as_callee: bool) Error!Value {
    const pos = node.src.pos;
    const name = types.text(self, node);
    const id = self.find(node) orelse return .{};
    const v = self.vars.items[id];
    if (v.closure and !as_callee) {
        try notes.errClosureValue(self, pos, name);
        return .{};
    }
    if (v.once and std.mem.findScalar(u32, self.once_uses.items, pos) == null) {
        try notes.errOnceUse(self, node);
        return .{};
    }
    const place = takePlaceRead(self, node);
    try rules.checkReadable(self, id, place, pos);
    var value = live.varValue(self, id);
    if (origins.isSelfVar(self, id)) if (place) |e| if (resolvePlace(self, e)) |p| if (p.root == id) {
        value = try origins.tagSelf(self, value, id, p.path);
    };
    // What the binding carries is in use until its consumer is done
    // with the value read here (Core §6), whether or not the binding
    // is used again.
    try holdMoved(self, value);
    return value;
}

/// The place `walkMember` reads from `base`, once: a use touches the
/// path it names (Core §5). Null, the whole var, for any other read.
pub fn takePlaceRead(self: *Checker, base: Sexp) ?Sexp {
    const r = self.place_read orelse return null;
    if (!sameNode(r.base, base)) return null;
    self.place_read = null;
    return r.place;
}

/// The node a place's path starts from: its root's name, or a
/// header's held value.
pub fn placeBase(self: *const Checker, e: Sexp) Sexp {
    var base = e;
    while (base.isKind(.member) or base.isKind(.index)) {
        if (self.held) |h| if (base.list.ptr == h.base.list.ptr) break;
        base = ir.get(base, .object);
    }
    return base;
}

/// `?f` of closure binding `id`: a read loan on the closure, and the
/// loans its captures hold.
pub fn viewClosure(self: *Checker, id: VarId, pos: u32) Error!Value {
    const v = (try viewVar(self, id, whole_path, .read, pos)) orelse return .{};
    return .{ .loans = try self.unionLoans(v.loans, self.flows.items[id].loans) };
}

pub const Place = struct {
    root: VarId,
    whole: bool,
    /// The part of the root the place names: its fields up to the
    /// first step that ends a path (`extendsPath`).
    path: PathId = whole_path,
    /// A step has ended the path: no later field extends it.
    path_ended: bool = false,
    /// Some step goes through an element index.
    indexed: bool = false,
    /// Some step dereferences a shared handle.
    through_shared: bool = false,
    /// Some step goes through a view (a viewed root or a
    /// view-typed field).
    through_view: bool = false,
};

/// The var a place (`sema.Hands.Kind.place`) starts from, the path
/// it names below it, and how it gets there. Null for anything else,
/// and for a name the closure body did not capture (walking the
/// expression reports it). The path is decided here and nowhere else:
/// each loan, use, and store of the place carries it.
pub fn resolvePlace(self: *const Checker, e: Sexp) ?Place {
    // The value a header holds is its hidden var.
    if (self.held) |h| if (e == .list and e.list.ptr == h.base.list.ptr) return .{ .root = h.id, .whole = true };
    if (types.hands(self, e).kind != .place and !heldPath(self, e)) return null;
    switch (e) {
        .src => {
            const id = self.find(e) orelse return null;
            return .{ .root = id, .whole = true, .through_view = self.vars.items[id].ref != .none };
        },
        .list => switch (e.kind() orelse return null) {
            .member, .index => {
                const object = ir.get(e, .object);
                var p = resolvePlace(self, object) orelse return null;
                const at_root = p.whole;
                p.whole = false;
                if (e.isKind(.index)) p.indexed = true;
                if (!p.path_ended) {
                    if (self.paths.steps.get(e.list.id)) |step| {
                        p.path = step.path;
                        p.path_ended = step.ended;
                    } else {
                        if (self.paths.depth(p.path) < Paths.max_depth and extendsPath(self, e, at_root, origins.isSelfVar(self, p.root))) {
                            // Out of memory, the path is cut where it
                            // is, which only adds conflicts.
                            p.path = self.paths.child(self.gpa, p.path, types.text(self, ir.Member.name(e))) catch blk: {
                                p.path_ended = true;
                                break :blk p.path;
                            };
                        } else p.path_ended = true;
                        self.paths.steps.put(self.gpa, e.list.id, .{ .path = p.path, .ended = p.path_ended }) catch {};
                    }
                }
                if (types.exprType(self, object)) |t| {
                    const ty = types.typeData(self, t);
                    if (ty == .shared) p.through_shared = true;
                    if (ty == .read_view or ty == .write_view) p.through_view = true;
                }
                if (self_check) expectPlace(self, e, p);
                return p;
            },
            else => return null,
        },
        else => return null,
    }
}

/// In a self-checking build, that the place lowering recorded for
/// `member` or `index` node `e` (`lir.Place`) is `p`, as found here: its
/// root, how far its path goes and whether it ends, and whether it is
/// reached through an element or a shared handle. A place a header's
/// held base roots is not lowering's.
fn expectPlace(self: *const Checker, e: Sexp, p: Place) void {
    if (!self_check or self.held != null) return;
    const b = self.lir_body orelse return;
    const m = &(self.sema.lowered orelse return);
    const lp = m.placeOf(b.f, e) orelse {
        if (types.hands(self, e).kind != .place) return;
        const at = diag.lineCol(self.sema.source, self.sema.startOf(e));
        std.debug.panic("{s}:{d}:{d}: internal error: lir: a place the ownership checker finds that lowering does not record", .{ self.sema.name, at.line, at.col });
    };
    const root_ok = if (lp.root) |r| (b.f.vars.items[r].node == .src and b.f.vars.items[r].node.src.pos == self.vars.items[p.root].decl) else true;
    const self_root = origins.isSelfVar(self, p.root);
    var depth: u8 = 0;
    var ended = false;
    var indexed = false;
    var shared = false;
    for (lp.steps) |s| {
        if (s.kind == .index) indexed = true;
        if (s.through_shared) shared = true;
        if (ended) continue;
        if (s.kind == .field and (!s.root_read_view or self_root) and depth < Paths.max_depth) depth += 1 else ended = true;
    }
    if (root_ok and depth == self.paths.depth(p.path) and ended == p.path_ended and indexed == p.indexed and shared == p.through_shared) return;
    const at = diag.lineCol(self.sema.source, self.sema.startOf(e));
    std.debug.panic("{s}:{d}:{d}: internal error: lir: a place recorded as {d} steps (root ok {}, depth {d}, ended {}, indexed {}, shared {}) that the ownership checker finds at depth {d}, ended {}, indexed {}, shared {}", .{ self.sema.name, at.line, at.col, lp.steps.len, root_ok, depth, ended, indexed, shared, self.paths.depth(p.path), p.path_ended, p.indexed, p.through_shared });
}

/// Whether `e`, a step of a place, goes on the place's path (Core §5,
/// "A field is a place of its own"): a data field of a struct value,
/// of a box's value (a box has one owner), or of what the root's own
/// write view sees (`at_root`: `e`'s object is the root itself). Any
/// other step ends the path, and a loan is on the path so far: an
/// element or a slice (an index is a run-time value, and a push may
/// move the buffer), a handle (other handles reach its contents), a
/// read view (what it views is its own loans', not the holder's), an
/// optional's value (it exists only while present), or a member of
/// anything else.
pub fn extendsPath(self: *const Checker, e: Sexp, at_root: bool, self_root: bool) bool {
    const ctx = self.sema;
    if (!e.isKind(.member)) return false;
    var t = types.exprType(self, ir.Member.object(e)) orelse return false;
    // A self that `from` checks by path (`bindSelfPaths`) has paths
    // through a read view of self too, though no loan is on it.
    if (at_root) switch (ctx.types.get(t)) {
        .write_view => |inner| t = inner,
        .read_view => |inner| if (self_root) {
            t = inner;
        },
        else => {},
    };
    while (sema.boxedType(ctx, t)) |inner| t = inner;
    switch (ctx.types.get(t)) {
        .nominal => {},
        .parameterized_nominal => |pn| if (sema.isBuiltinGeneric(ctx, pn.sym)) return false,
        else => return false,
    }
    return sema.lookupDataFieldConst(ctx, t, types.text(self, ir.Member.name(e))) != null;
}

/// Walk the index expressions inside a place.
pub fn walkPlaceIndices(self: *Checker, e: lowered.Expr) Error!void {
    switch (e.node.kind() orelse return) {
        .member => try walkPlaceIndices(self, lowered.operand(self, e, 0)),
        .index => {
            try walkPlaceIndices(self, lowered.operand(self, e, 0));
            _ = try walkE(self, lowered.operand(self, e, 1));
        },
        else => {},
    }
}

/// The indices of place `e`, whose address is taken (a view, a
/// slice, a method's self): the place up to each index is found
/// before the index runs, so while the indices run, the place's path
/// `path` of `root` is held read, and an index cannot make a write
/// view of it or move it (`!ps[0].a[grow(!ps)]` would write into the
/// buffer `grow` freed). An assignment finds its target only after its
/// indices run (`walkFieldAssign`).
pub fn walkIndicesHeld(self: *Checker, e: lowered.Expr, root: VarId, path: PathId) Error!void {
    const mark = self.temps.items.len;
    try holdFound(self, e.node, root, path);
    var held = self.temps.items.len - mark;
    try walkPlaceIndices(self, e);
    while (held > 0 and mark < self.temps.items.len and self.temps.items[mark].place_hold) : (held -= 1) _ = self.temps.orderedRemove(mark);
}

/// Hold place `e`, `path` of `root`, while an index that runs after it is
/// found does: the place, and, where it is reached through a view, what
/// that views, where it is stored (`holdPlace`).
fn holdFound(self: *Checker, e: Sexp, root: VarId, path: PathId) Error!void {
    const pos = notes.startOf(self, e);
    try live.addTemp(self, .{ .root = root, .path = path, .kind = .read, .pos = pos, .place_hold = true });
    try holdReached(self, e, root);
}

/// `holdFound`'s hold of what the view views that place `e` of `root` is
/// reached through; of nothing where none is.
fn holdReached(self: *Checker, e: Sexp, root: VarId) Error!void {
    if (!throughView(self, e, root)) return;
    const pos = notes.startOf(self, e);
    for (live.varValue(self, root).loans) |l| if (!l.ext) try live.addTemp(self, .{ .root = l.root, .path = l.path, .kind = .read, .pos = pos, .place_hold = true });
}

/// The indices of place `e`, read or taken, each walked as
/// `walkIndexOf` walks it.
pub fn walkFoundIndices(self: *Checker, e: lowered.Expr) Error!void {
    switch (e.node.kind() orelse return) {
        .member => try walkFoundIndices(self, lowered.operand(self, e, 0)),
        .index => {
            const object = lowered.operand(self, e, 0);
            try walkFoundIndices(self, object);
            try walkIndexOf(self, object.node, lowered.operand(self, e, 1));
        },
        else => {},
    }
}

/// `index` of place `object`, read or taken: `object` is found before
/// the index runs (`v.constSlot(0).*.at(i)`). The index may make a
/// write view of the root or move it only where what it reads stays
/// put: the element is read from an array held inline in `object`, or from a
/// List's buffer that `at` reads after the index, and `object` lies
/// in its root's own storage (`staysInRoot`): `vs[grow(!vs)]` finds
/// `vs` where it was, and reads the element after. Anywhere else (a
/// List past another List's buffer or a box, a handle, a String) the
/// root is held read while the index runs: `v[0][grow(!v)]` would read
/// the buffer `grow` freed, and `h[reh(!h)]` the List a re-pointed
/// handle let go. A root that is a view stays where it is, but what it
/// views need not (`y = ?ds[0]`, `y.k[grow(!ds)]`): that is held always.
pub fn walkIndexOf(self: *Checker, object: Sexp, index: lowered.Expr) Error!void {
    const place = resolvePlace(self, object) orelse {
        _ = try walkE(self, index);
        return;
    };
    const mark = self.temps.items.len;
    if (readsAfterIndex(self, object) and staysInRoot(self, object)) {
        try holdReached(self, object, place.root);
    } else try holdFound(self, object, place.root, place.path);
    var held = self.temps.items.len - mark;
    _ = try walkE(self, index);
    while (held > 0 and mark < self.temps.items.len and self.temps.items[mark].place_hold) : (held -= 1) _ = self.temps.orderedRemove(mark);
}

/// Whether an element of place `object` is read where `object` is
/// found: from an array held inline in it, from a List's buffer,
/// which `at` reads after the index runs, or, for a root that is a
/// slice (`xs: ![]T`), from the elements it views, which a view of
/// it may write but never move or free. A root is what a view it is
/// views.
pub fn readsAfterIndex(self: *const Checker, object: Sexp) bool {
    const ty = stepType(self, object) orelse return false;
    const root = !object.isKind(.member) and !object.isKind(.index);
    return switch (types.typeData(self, ty)) {
        .array => true,
        .slice => root,
        else => types.holdsElems(self, ty),
    };
}

/// The type of `e`, a place or a step of one, as a step into it sees
/// it: a root that is a view is what it views.
pub fn stepType(self: *const Checker, e: Sexp) ?TypeId {
    const ty = types.exprType(self, e) orelse return null;
    if (e.isKind(.member) or e.isKind(.index)) return ty;
    return types.pointee(self, ty);
}

/// Whether place `e` is stored where its root's value is, every step
/// to it a field of an object or an element of an array held there
/// (`holdsInline`): a write of the root changes what is there but
/// never moves it. A root is what a view it is views.
pub fn staysInRoot(self: *const Checker, e: Sexp) bool {
    if (!e.isKind(.member) and !e.isKind(.index)) return true;
    const object = ir.get(e, .object);
    const ty = stepType(self, object) orelse return false;
    return holdsInline(self, ty) and staysInRoot(self, object);
}

/// Whether values of `ty` hold their parts where the value is: an
/// array, or an object a module declares (`obj P`, `obj Wrap[T]`,
/// declared in this module's source).
pub fn holdsInline(self: *const Checker, ty: TypeId) bool {
    const ctx = self.sema;
    return switch (ctx.types.get(ty)) {
        .array, .nominal => true,
        .parameterized_nominal => |pn| blk: {
            const sym = sema.symbolAt(ctx, pn.sym).*;
            break :blk sym.kind == .generic_type and sym.decl_pos < sema.imported_decl_pos;
        },
        else => false,
    };
}

/// A `member` or `index`. A place is read as far as its path: its
/// root's name is read there (`takePlaceRead`).
pub fn walkMember(self: *Checker, m: lowered.Expr) Error!Value {
    const e = m.node;
    const object_e = lowered.operand(self, m, 0);
    const object = object_e.node;
    // The outermost step of the place sets it; its root's name, read
    // first, takes it.
    var sets_read = false;
    defer if (sets_read) {
        self.place_read = null;
    };
    if (self.place_read == null) {
        self.place_read = .{ .base = placeBase(self, e), .place = e };
        sets_read = true;
    }
    // A value that is no place is read where it runs, and indexed
    // after its index runs; a place is found up to its index before
    // the index runs (`walkIndexOf`).
    const obj = if (e.isKind(.index) and resolvePlace(self, object) == null)
        try walkThenHeld(self, object_e, .base, lowered.operand(self, m, 1))
    else blk: {
        const v = try walkE(self, object_e);
        if (e.isKind(.index)) try walkIndexOf(self, object, lowered.operand(self, m, 1));
        break :blk v;
    };
    try noteReached(self, e, obj);
    if (!types.mayCarryLoan(self, types.exprType(self, e))) {
        generic.taintGeneric(self, types.exprType(self, e), obj);
        return .{};
    }
    return origins.carry(self, types.exprType(self, e), try origins.storedThroughView(self, e, obj));
}

/// The arguments of `print`, `panic`, `String(...)`, and `!t.append(...)`,
/// which are only read: a slice there is a read view, as `?a` would
/// be, and none is held past the call. `args` are operands of `owner`
/// from operand `first` on.
pub fn walkReadArgs(self: *Checker, owner: lowered.Expr, args: []const Sexp, first: usize) Error!void {
    for (args, 0..) |a, i| {
        // A template's slots are the call's arguments where it
        // stands, read at the call as the others are.
        const e = lowered.operand(self, owner, first + i);
        if (a.isKind(.template)) try walkTemplateSlots(self, e) else try walkReadArgE(self, e);
    }
}

/// The slots of template `t`, in order, each read as an argument of
/// `print` is (`walkReadArgs`).
pub fn walkTemplateSlots(self: *Checker, t: lowered.Expr) Error!void {
    for (0..rig.Template.slotCount(t.node)) |i| {
        // A slot is operand `2i + 1`, after its text; a show slot's
        // value is its operand 1, after its `=`. Under a format spec the
        // slot is its operand 0, and the spec's run-time width and
        // precision follow its text, each read as the slot is.
        const slot = lowered.operand(self, t, 2 * i + 1);
        const shown = if (slot.node.isKind(.spec)) lowered.operand(self, slot, 0) else slot;
        try walkReadArgE(self, if (shown.node.isKind(.show)) lowered.operand(self, shown, 1) else shown);
        if (slot.node.isKind(.spec)) for (2..lowered.operandCount(slot)) |k| try walkReadArgE(self, lowered.operand(self, slot, k));
    }
}

pub fn walkReadArgE(self: *Checker, e: lowered.Expr) Error!void {
    const a = e.node;
    if (self.sema.viewOf(a)) |view| if (view.implicit) {
        _ = try walkImplicitView(self, e, view);
        return;
    };
    _ = try walkRead(self, e, .argument);
}

// -----------------------------------------------------------------------------
// Sentence 2: `<x` moves, `+x` makes a new owner
// -----------------------------------------------------------------------------

pub const MoveVerb = enum {
    move,
    capture,

    pub fn text(m: MoveVerb) []const u8 {
        return switch (m) {
            .move => "move",
            .capture => "move-capture",
        };
    }
};

/// `<e`: a binding is ended, an optional part emptied (`walkTake`,
/// where typecheck recorded the take), and any other source is
/// rejected: `<` would leave it as it was, or move what its owner
/// still drops. A value made here is taken, and a branching value
/// leaf by leaf.
pub fn walkMove(self: *Checker, ie: lowered.Expr) Error!Value {
    const inner = ie.node;
    switch (sema.moveSource(self.sema, inner)) {
        .binding => {
            const place = resolvePlace(self, inner) orelse return walkE(self, ie);
            return moveVar(self, place.root, notes.startOf(self, inner), .move);
        },
        .capture => {
            const place = resolvePlace(self, inner) orelse return walkE(self, ie);
            // A capture that owns a resource, or holds a view, is
            // reported as one (`rejectConsumedView`).
            if (self.vars.items[place.root].capture_resource) return moveVar(self, place.root, notes.startOf(self, inner), .move);
            _ = try walkE(self, ie);
            try notes.errAt(self, inner, "cannot move `{s}`, a copy capture: the closure keeps it for every call; remove the `<` to copy it", .{types.text(self, inner)});
            return .{};
        },
        .optional_part => return walkTake(self, ie),
        .part => {
            if (resolvePlace(self, inner)) |place| return movePart(self, ie, place, null, false);
            // A path that starts from no var reaches its value through
            // a view or a handle when one of the values on it is one,
            // by its type: `(!s).items`, `(?s if c else ?t).items`,
            // `wrap(!s).items`.
            if (viewOnPath(self, inner)) |via| return movePart(self, ie, .{ .root = 0, .whole = false, .through_view = !via.shared, .through_shared = via.shared }, via.value, false);
            // A root no var holds here (an outer name a closure did not
            // capture): walking reports it.
            return walkE(self, ie);
        },
        .branch_part => return movePart(self, ie, .{ .root = 0, .whole = false }, sema.pathRoot(inner), true),
        // The type checker reported it (`rejectMadeParts`), and a
        // module with type errors is not checked here.
        .made_part => return walkE(self, ie),
        .declared => return moveDeclared(self, ie),
        .made => return walkE(self, ie),
        .branches => {
            if (try notes.reportMoveLeaves(self, inner)) return .{};
            return walkE(self, ie);
        },
    }
}

/// `<` of what lives for the whole program
/// (`sema.MoveSource.declared`): rejected, since nothing could end it.
pub fn moveDeclared(self: *Checker, ie: lowered.Expr) Error!Value {
    const inner = ie.node;
    _ = try walkE(self, ie);
    const pos = notes.startOf(self, inner);
    const shown = notes.spanText(self, inner);
    const ty = types.exprType(self, inner);
    if (ty != null and types.typeData(self, ty.?) == .function) {
        try notes.err(self, pos, "cannot move function `{s}`: a function lives for the whole program; remove the `<` to use it", .{shown});
    } else if (inner == .src or (inner.isKind(.member) and ir.Member.object(inner) == .src and namesModule(self, ir.Member.object(inner)))) {
        try notes.err(self, pos, module_level_rule, .{ "move", shown });
    } else try notes.err(self, pos, part_copies_rule, .{try notes.placeText(self, inner)});
    return .{};
}

pub fn namesModule(self: *const Checker, e: Sexp) bool {
    const ctx = self.sema;
    const id = ctx.symbolOf(e) orelse return false;
    return ctx.symbols.items[id].kind == .module;
}

/// The value a field or element path reaches its place through that
/// is a view (`?T`, `!T`, a slice) or a shared handle, by the type
/// of each value on the path, as `resolvePlace` judges a place's:
/// `(!s)` in `(!s).items[0]`, `wrap(!s)` in `wrap(!s).items`.
pub fn viewOnPath(self: *const Checker, e: Sexp) ?struct { value: Sexp, shared: bool } {
    var p = e;
    while (p.isKind(.member) or p.isKind(.index)) {
        const obj = ir.get(p, .object);
        if (types.exprType(self, obj)) |t| switch (types.typeData(self, t)) {
            .read_view, .write_view, .slice, .string_view => return .{ .value = obj, .shared = false },
            .shared => return .{ .value = obj, .shared = true },
            else => {},
        };
        p = obj;
    }
    return null;
}

/// `<p.f` of an optional field or element: the value is taken out
/// and `none` left behind, so the place stays whole. The place is
/// written: no other view of it may be live. What the value
/// views, the place viewed.
pub fn walkTake(self: *Checker, ie: lowered.Expr) Error!Value {
    const inner = ie.node;
    const place = resolvePlace(self, inner) orelse return walkViewedPath(self, ie);
    try walkFoundIndices(self, ie);
    const id = place.root;
    const pos = notes.startOf(self, inner);
    if (!try rules.checkLivePath(self, id, place.path, pos)) return .{};
    if (try rules.conflicts(self, id, place.path, .write, pos)) return .{};
    try self.markNone(place);
    if (!types.mayCarryLoan(self, types.exprType(self, inner))) {
        generic.taintGeneric(self, types.exprType(self, inner), live.varValue(self, id));
        return .{};
    }
    return live.varValue(self, id);
}

pub fn moveVar(self: *Checker, id: VarId, pos: u32, verb: MoveVerb) Error!Value {
    const v = self.vars.items[id];
    const vt = verb.text();
    if (v.closure) {
        try notes.errClosureValue(self, pos, v.name);
        return .{};
    }
    if (try rules.rejectConsumedView(self, id, pos, vt)) return .{};
    if (verb == .capture and v.kind == .param and v.ref != .none) {
        const handle = if (types.pointee(self, v.ty)) |t| types.typeData(self, t) == .shared or types.typeData(self, t) == .weak else false;
        if (handle) {
            try notes.err(self, pos, "cannot move-capture view parameter `{s}`; the caller still owns what it views. Capture a clone with `|+{s}|`", .{ v.name, v.name });
        } else try notes.err(self, pos, "cannot move-capture view parameter `{s}`; the caller still owns what it views. Capture the view with `|{s}{s}|`", .{ v.name, if (v.ref == .write) "!" else "?", v.name });
        return .{};
    }
    if (!(if (verb == .capture) try rules.checkCapturable(self, id, pos) else try rules.checkLive(self, id, pos))) return .{};
    const value = live.varValue(self, id);
    if (try rules.rejectGlobal(self, id, pos, vt)) return .{};

    // A payload that views its scrutinee cannot leave it, but for one
    // that holds a view, which moves as any view does; a copied payload
    // is not a view (`bindPayload`).
    if (v.payload_view and !payloadHoldsView(self, v)) return movePayload(self, id, pos, vt);

    if (try rules.conflicts(self, id, whole_path, .{ .consume = vt }, pos)) return .{};
    if (verb != .capture and !try origins.keepsWriter(self, v, pos)) return .{};
    // Emit arms a drop flag only for a binding a use may move
    // (`SemContext.moved`), so no other may move.
    const ctx = self.sema;
    if (v.sym) |sym| if (!ctx.mayMove(sym)) {
        try notes.err(self, pos, "internal error: `{s}` moves here, but no use is marked as one that may move it", .{v.name});
        return .{};
    };
    // `<x` ends `x`, whatever its type: a Copy value or a view is
    // copied out, and the name is done.
    try self.markInvalid(id, .moved, pos);
    try holdMoved(self, value);
    return value;
}

/// The loans a moved value carries stay in force until the end of the
/// statement or call that consumes it, so a later argument of the
/// same call cannot view or move their roots.
pub fn holdMoved(self: *Checker, value: Value) Error!void {
    for (value.loans) |l| if (!l.ext) try live.addTemp(self, l);
}

/// A match payload binding that holds a view by its type (a `?T`,
/// `!T`, or the text view a `String` field binds), of the value a match
/// views with its mark (`match !e`, `match ?e`): `<s` moves that view,
/// never what it sees, and the new holder carries the loan `s` holds on
/// the matched place (Core §2 sentence 2); a statement `<s` ends it. A
/// bare match's binding is for use, and is not moved.
pub fn payloadHoldsView(self: *const Checker, v: Var) bool {
    return v.payload_view and !v.bare_match and v.via == .viewed and v.ref != .none and types.isView(self, v.ty);
}

/// Move (or drop, `op`) a match payload binding out of its
/// scrutinee: a view of a value the match does not consume, so it is
/// rejected, with the way to take it.
pub fn movePayload(self: *Checker, id: VarId, pos: u32, op: []const u8) Error!Value {
    const v = self.vars.items[id];
    const viewed = if (v.alias_of) |root| self.vars.items[root].name else v.matched;
    switch (v.via) {
        .viewed => {
            try notes.err(self, pos, "cannot move out of `{s}`: it is a view of `{s}`", .{ v.name, viewed });
            return .{};
        },
        .shared => {
            try notes.err(self, pos, "cannot move out of `{s}`: `{s}` is a shared handle and other handles may still use it", .{ v.name, viewed });
            return .{};
        },
        .owned => {},
    }
    // Only a binding of a var the function owns is `owned`.
    const root = v.alias_of orelse return .{};
    const r = self.vars.items[root];
    if (try rules.rejectConsumedView(self, root, pos, op)) return .{};
    if (v.alias_path.len > 0) {
        try notes.err(self, pos, "cannot {s} `{s}` out of `{s}`: `{s}` still owns it (partial moves are not supported)", .{ op, v.name, v.alias_path, r.name });
        return .{};
    }
    // A bare match reads what it matches; `match <x` hands its
    // fields to the arm, if nothing uses `x` after (no view, closure,
    // task or `defer` of it; an enum, what a match takes, has no `drop`
    // body).
    try notes.err(self, pos, "cannot {s} `{s}` out of `{s}`: `match {s}` reads `{s}`; write `match <{s}` if nothing uses `{s}` after (no view, closure, task or `defer` of it)", .{ op, v.name, r.name, r.name, r.name, r.name, r.name });
    return .{};
}

/// `<p.f` or `<v[i]` of a part that can be neither ended nor emptied
/// (`MoveSource.part`): rejected. One that copies would stay as it
/// was; one that moves would stay owned by its parent, or by what
/// `via` reaches it through (`viewOnPath`, `branchesOnPath`),
/// whatever its syntax.
pub fn movePart(self: *Checker, ie: lowered.Expr, place: Place, via: ?Sexp, branching: bool) Error!Value {
    const inner = ie.node;
    _ = try walkE(self, ie);
    const ty = types.exprType(self, inner);
    const path = try notes.placeText(self, inner);
    const pos = notes.startOf(self, inner);
    // An optional is taken only out of a place (`sema.moveSource`).
    if (branching and ty != null and types.typeData(self, ty.?) == .optional) {
        const base = via.?;
        if (base.isKind(.@"if")) {
            try notes.err(self, pos, "cannot take out of `{s}`: `{s}` reads a binding where it stands; take it inside each branch", .{ notes.spanText(self, inner), notes.spanText(self, base) });
        } else try notes.err(self, pos, "cannot take out of `{s}`: `{s}` reads a binding where it stands, and `<` takes only out of a place", .{ notes.spanText(self, inner), notes.spanText(self, base) });
        return .{};
    }
    if (ty != null and (types.copies(self, ty) or types.refOfType(self, ty) == .read)) {
        try notes.err(self, pos, part_copies_rule, .{if (via != null) notes.spanText(self, inner) else path});
        return .{};
    }
    // A write view has one holder, which keeps it.
    if (via == null and types.refOfType(self, ty) == .write) {
        try notes.err(self, pos, "cannot move out of `{s}`: a write view has one holder, and `{s}` keeps it; pass it on with `!{s}`", .{ path, self.vars.items[place.root].name, path });
        return .{};
    }
    if (via) |l| {
        const shown = notes.spanText(self, inner);
        const viewed_handle = (l.isKind(.read) or l.isKind(.write)) and types.isHandleType(self, types.exprType(self, ir.get(l, .operand)));
        if (place.through_shared or viewed_handle) {
            const handle = if (viewed_handle) ir.get(l, .operand) else l;
            try notes.err(self, pos, "cannot move out of `{s}`: it is reached through the shared handle `{s}`, and other handles may still use it; clone it with `+({s})`", .{ shown, notes.spanText(self, handle), shown });
        } else if (branching) {
            try notes.err(self, pos, "cannot move out of `{s}`: `{s}` reads a binding where it stands, which would still drop it; exchange the part where it is owned, with `swap`", .{ shown, notes.spanText(self, l) });
        } else if ((l.isKind(.read) or l.isKind(.write)) and resolvePlace(self, ir.get(l, .operand)) != null) {
            // A view of a place: the place's own path names the part.
            try notes.err(self, pos, "cannot move out of `{s}`: it is reached through `{s}`, a view; {s}", .{ shown, notes.spanText(self, l), try notes.exchangeHint(self, ty, path, "exchange it instead") });
        } else try notes.err(self, pos, "cannot move out of `{s}`: it is reached through `{s}`, a view, which gives up nothing of what it views; exchange the part where it is owned, with `swap`", .{ shown, notes.spanText(self, l) });
        return .{};
    }
    if (place.through_view and viewsHidden(self, place.root)) {
        try notes.err(self, pos, held_part_rule, .{path});
    } else if (place.through_view) {
        try movedFromView(self, inner, place.root, path, pos);
    } else if (place.through_shared) {
        try notes.err(self, pos, "cannot move out of `{s}`: it is reached through a shared handle and other handles may still use it; clone it with `+{s}`", .{ path, path });
    } else if (place.indexed) {
        try notes.err(self, pos, "cannot move out of `{s}`: elements cannot be moved out of their container", .{path});
    } else return moveField(self, inner, place);
    return .{};
}

/// Report the move of `inner`, the place `path` reached through the view
/// `id`. Only a write view lets its part be exchanged.
fn movedFromView(self: *Checker, inner: Sexp, id: VarId, path: []const u8, pos: u32) Error!void {
    const v = self.vars.items[id];
    if (v.ref == .read) return notes.err(self, pos, "cannot move out of `{s}`: `{s}` is a read view, which gives up nothing of what it views; exchange the part where it is owned, with `swap`", .{ path, v.name });
    try notes.err(self, pos, "cannot move out of `{s}`: `{s}` is a view; {s}", .{ path, v.name, try notes.exchangeHint(self, types.exprType(self, inner), path, "exchange it instead") });
}

const held_part_rule = "cannot move out of `{s}`: it is part of a value its statement holds and drops; bind that value to a name first";

/// Whether var `id` is a loop's name for an element of a value that only
/// the loop holds (`holdBase`): nothing can exchange a part of it.
fn viewsHidden(self: *const Checker, id: VarId) bool {
    if (!self.vars.items[id].loop_view) return false;
    return for (self.flows.items[id].loans) |l| {
        if (self.vars.items[l.root].kind == .hidden) break true;
    } else false;
}

/// `<p.f` of a field of an object a local or parameter owns, which
/// copies not and that `<` does not take (`sema.moveSource`: it takes
/// an optional of a binding that can be assigned) (Core §5, "A field of an owned
/// object moves like a name"): `p.f` moves as a name does, and `p` is
/// partly moved (`Flow.parts`) until the field is assigned again.
/// Owning rules out views, handles, boxes, and elements, which
/// `movePart` reported; a type on the path with a `drop` body
/// expects every field; closures and deferred code move no field, as
/// they move no name. Emit gives the field a drop flag
/// (`SemContext.field_moves`).
pub fn moveField(self: *Checker, inner: Sexp, place: Place) Error!Value {
    const id = place.root;
    const v = self.vars.items[id];
    const path = try notes.placeText(self, inner);
    const root = v.name;
    const pos = notes.startOf(self, inner);
    if (v.payload_view) return movePayload(self, id, pos, "move");
    if (v.kind == .hidden or v.call_held or viewsHidden(self, id)) {
        try notes.err(self, pos, held_part_rule, .{path});
        return .{};
    }
    if (v.loop_view or v.elem_view or v.as_view or v.ref != .none) {
        try movedFromView(self, inner, id, path, pos);
        return .{};
    }
    if (try rules.rejectConsumedView(self, id, pos, "move a field out of")) return .{};
    if (try rules.rejectGlobal(self, id, pos, "move a field out of")) return .{};
    // Every step is a field of an object the step before holds by
    // value: no box, and no type with a `drop` body.
    var e = inner;
    while (e.isKind(.member)) {
        const object = ir.Member.object(e);
        const ty = types.exprType(self, object) orelse return .{};
        const ctx = self.sema;
        if (sema.boxedType(ctx, ty) != null) {
            try notes.err(self, pos, "cannot move out of `{s}`: a box frees what it holds as one; take the box's value with `<{s}.unbox()` first", .{ path, notes.spanText(self, object) });
            return .{};
        }
        if (types.dropBodyType(self, ty)) {
            try notes.err(self, pos, "cannot move out of `{s}`: `{s}` has a `drop` body, which expects every field; move `{s}` whole, or exchange the field: `old = swap(!{s}, v)`", .{ path, try sema.formatTypeIn(ctx, self.arena(), ty), notes.spanText(self, object), path });
            return .{};
        }
        e = object;
    }
    if (place.path_ended or place.path == whole_path) {
        try notes.err(self, pos, "cannot move out of `{s}`: only a field reached through fields `{s}` owns moves out; {s}", .{ path, root, try notes.exchangeHint(self, types.exprType(self, inner), path, "exchange it instead") });
        return .{};
    }
    if (!try rules.checkLivePath(self, id, place.path, pos)) return .{};
    if (try rules.conflicts(self, id, place.path, .{ .consume = "move" }, pos)) return .{};
    // Emit arms a drop flag only for a field the field-moves fact
    // records, so no other may move.
    const ctx = self.sema;
    if (v.sym) |sym| {
        const fields = try fieldPath(self, inner);
        const recorded = for (ctx.fieldMoves(sym)) |f| {
            if (std.mem.eql(u8, f, fields)) break true;
        } else false;
        if (!recorded) {
            try notes.err(self, pos, "internal error: `{s}` moves here, but the field-moves fact does not record it", .{path});
            return .{};
        }
    }
    const value = live.varValue(self, id);
    var f = self.flows.items[id];
    var parts: std.ArrayList(Part) = .empty;
    try parts.appendSlice(self.arena(), f.parts);
    try parts.append(self.arena(), .{ .path = place.path, .at = pos });
    f.parts = parts.items;
    try self.setFlow(id, f);
    try holdMoved(self, value);
    if (!types.mayCarryLoan(self, types.exprType(self, inner))) {
        generic.taintGeneric(self, types.exprType(self, inner), value);
        return .{};
    }
    return origins.carry(self, types.exprType(self, inner), value);
}

/// The fields of a field path below its root, `a.b` for `p.a.b`, as
/// `SemContext.field_moves` records them.
pub fn fieldPath(self: *Checker, e: Sexp) Error![]const u8 {
    var fields: std.ArrayList([]const u8) = .empty;
    var p = e;
    while (p.isKind(.member)) : (p = ir.Member.object(p)) try fields.append(self.arena(), types.text(self, ir.Member.name(p)));
    std.mem.reverse([]const u8, fields.items);
    return std.mem.join(self.arena(), ".", fields.items);
}

/// `+x` / `~x`. A clone that holds no view is made where it stands
/// and keeps nothing viewed there (Core §6): what its operand read
/// through is released, so `!m.take(+v.key)` ends `v`'s view of `m`
/// before the call makes a write view of `m`.
pub fn walkCloneWeak(self: *Checker, ex: lowered.Expr) Error!Value {
    const e = ex.node;
    const inner = ir.get(e, .operand);
    const temps_start = self.temps.items.len;
    const v = try walkE(self, lowered.operand(self, ex, 0));
    const p = resolvePlace(self, inner);
    const id: ?VarId = if (p != null and p.?.whole) p.?.root else null;
    const out = try newHandle(self, notes.startOf(self, inner), try notes.placeText(self, inner), types.exprType(self, e), id, v, e.isKind(.weak));
    if (!types.mayCarryLoan(self, types.exprType(self, e))) self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
    return out;
}

// -----------------------------------------------------------------------------
// Sentence 3: drop points
// -----------------------------------------------------------------------------

pub fn walkDrop(self: *Checker, e: lowered.Expr) Error!void {
    const node = e.node;
    const target = ir.Drop.target(node);
    // `<e` of anything but a name drops what it takes, as `_ = <e`
    // does (`walkSet`).
    if (target != .src) {
        const saved = self.binding;
        defer self.binding = saved;
        self.binding = .{ .name = "_", .value = target };
        const value_e = lowered.stepValue(self, lowered.stepsIn(self, e), target);
        if (self_check) expectRole(self, value_e, .{ .sink = .binding });
        _ = try walkConsumedE(self, value_e, .binding);
        return;
    }
    const pos = target.src.pos;
    const name = types.text(self, target);
    const id = self.find(target) orelse return;
    const v = self.vars.items[id];
    // Why `<x` cannot drop `x` is decided once (`sema.undroppable`),
    // which the type checker's hint for a statement `-x` reads too.
    const why: ?sema.Undroppable = sema.undroppable(self.sema, target);
    if (why) |w| return switch (w) {
        .view_param => notes.err(self, pos, "cannot drop view parameter `{s}`; the caller owns what it views", .{name}),
        .capture => if (v.ref != .none)
            notes.err(self, pos, "cannot drop captured view `{s}`; the closure holds it for every call. Use it through the view, or pass it to a call", .{name})
        else if (v.capture_resource)
            notes.err(self, pos, "cannot drop captured `{s}`: the closure keeps what it captures for every call", .{name})
        else
            notes.err(self, pos, "cannot drop captured `{s}`; the closure keeps what it captures for every call", .{name}),
        .loop_slot => notes.err(self, pos, "cannot drop `{s}`, " ++ notes.loop_elem, .{name}),
    };
    if (try rules.rejectConsumedView(self, id, pos, "drop")) return;
    if (try rules.rejectGlobal(self, id, pos, "drop")) return;
    if (!self.flowLive(id)) {
        if (self.flows.items[id].status == .moved) {
            try notes.err(self, pos, "cannot drop `{s}` after it was moved", .{name});
        } else try notes.err(self, pos, "cannot drop `{s}` twice", .{name});
        try notes.noteInvalidated(self, id, pos);
        return;
    }
    if (!try rules.checkParts(self, id, whole_path, pos)) return;
    if (v.payload_view and !payloadHoldsView(self, v)) {
        _ = try movePayload(self, id, pos, "drop");
        if (!self.flowLive(id)) try self.markInvalid(id, .dropped, pos);
        return;
    }
    if (self.findLoan(id, whole_path, .any, null)) |l|
        return notes.errLoan(self, pos, l, "cannot drop `{s}` while {s} is still in use", .{ name, try notes.viewOfText(self, l, whole_path) });
    try self.markInvalid(id, .dropped, pos);
}

// -----------------------------------------------------------------------------
// Sentence 4: `?x` and `!x` make views of a place
// -----------------------------------------------------------------------------

/// What view `e` (`?x` or `!x`) puts on `x` (`SemContext.loanOf`).
pub fn loanOf(self: *const Checker, e: Sexp) LoanKind {
    if (e.isKind(.read)) return .read;
    return switch (self.sema.loanOf(e)) {
        .read => .read,
        .write => .write,
    };
}

/// Whether `e`, a view written here, views the elements of its
/// operand (an array's or a List's, or a String's bytes) rather than a
/// view of the operand or of what it holds.
pub fn viewsElements(self: *const Checker, e: Sexp) bool {
    const view = self.sema.viewOf(e) orelse return false;
    for (view.steps()) |step| switch (step) {
        .lift => {},
        .elems, .text => return true,
        else => return false,
    };
    return false;
}

/// The view bare value `e` is, wherever the walk meets it: one viewed to
/// read with no `?` written (`View.implicit`), and a slice of what
/// holds its elements, which views it however it is written
/// (`SemContext.sliceViewOf`). Null for any other, and for the value a
/// view is being walked of. Every walk of an expression asks here, so
/// what a view keeps never depends on how it is spelled, or on which
/// construct reads it.
pub inline fn bareView(self: *const Checker, e: Sexp) ?sema.View {
    if (!self.sema.maybeBareView(e)) {
        if (self_check and bareViewIn(self, e) != null) noBareViewBit(self, e);
        return null;
    }
    return bareViewIn(self, e);
}

/// `e` is a bare view with no bit in `bare_views`, so a build that does
/// not check itself would walk it as no view and lose its loan.
fn noBareViewBit(self: *const Checker, e: Sexp) noreturn {
    const at = diag.lineCol(self.source, self.sema.startOf(e));
    std.debug.panic("{s}:{d}:{d}: internal error: `bare_views` leaves out a view", .{ self.sema.name, at.line, at.col });
}

fn bareViewIn(self: *const Checker, e: Sexp) ?sema.View {
    const ctx = self.sema;
    if (self.viewing) |v| if (sema.decisionKeyOf(e) == v) return null;
    if (ctx.viewOf(e)) |view| return if (view.implicit) view else null;
    if (!rig.isRangeIndex(e)) return null;
    const view = ctx.sliceViewOf(e) orelse return null;
    return if (view.has(.elems) or view.has(.text) or view.has(.read_only)) view else null;
}

/// In a self-checking build, that no path reaches statement `stmt`, so
/// the walk leaves it out (`expectViewsWalked`).
pub fn noteUnwalked(self: *Checker, stmt: Sexp) Error!void {
    if (self_check) if (sema.decisionKeyOf(stmt)) |k| try self.views_walked.put(self.gpa, k, {});
}

/// In a self-checking build, that every implicit view recorded in the code
/// of `e` was walked as one (`walkImplicitView`): one the walk missed
/// would view its value and keep nothing from changing it.
fn expectViewsWalked(self: *Checker, e: Sexp) void {
    if (!self_check) return;
    const key = sema.decisionKeyOf(e);
    const walked = if (key) |k| self.views_walked.contains(k) else false;
    if (self.sema.viewOf(e)) |view| if (view.implicit and !walked) {
        const at = diag.lineCol(self.sema.source, self.sema.startOf(e));
        std.debug.panic("{s}:{d}:{d}: internal error: an implicit view the ownership checker never walked", .{ self.sema.name, at.line, at.col });
    };
    if (e != .list) return;
    // A statement no path reaches is not walked.
    if (walked and self.sema.viewOf(e) == null) return;
    for (rig.children(e)) |c| expectViewsWalked(self, c);
}

/// `e`, a bare value viewed to read where a view is expected, walked as
/// the view `?e` would be: of its elements (`?a[..]`, `?t[..]`) when
/// the view's first row is theirs, of the value otherwise.
pub fn walkImplicitView(self: *Checker, e: lowered.Expr, view: sema.View) Error!Value {
    const back = live.enter(self, e);
    defer self.point = back;
    if (self_check) if (sema.decisionKeyOf(e.node)) |k| try self.views_walked.put(self.gpa, k, {});
    const saved = self.viewing;
    defer self.viewing = saved;
    self.viewing = sema.decisionKeyOf(e.node);
    for (view.steps()) |step| switch (step) {
        .lift => {},
        .elems, .text => return walkElems(self, e, e, .read),
        else => break,
    };
    return walkView(self, e, .read);
}

pub fn walkView(self: *Checker, ie: lowered.Expr, kind: LoanKind) Error!Value {
    const back = live.enter(self, ie);
    defer self.point = back;
    const inner = ie.node;
    const saved = self.viewing;
    defer self.viewing = saved;
    self.viewing = sema.decisionKeyOf(inner);
    if (rig.isRangeIndex(inner)) return walkElems(self, ie, lowered.operand(self, ie, 0), kind);
    // A field declared as a read view, reached through one, is copied:
    // `?r.hv` is `r.hv` (Core sentence 4). This comes before
    // `throughReadView`, which would make it a view of `r`'s value.
    if (kind == .read and origins.viewFieldOfView(self, inner)) return walkE(self, ie);
    if (kind == .read and origins.throughReadView(self, inner)) return origins.walkThroughView(self, ie);
    // A field or an element that holds a read view is copied, as it is
    // bare: the copy views what it views, never the place.
    if (kind == .read and (inner.isKind(.member) or inner.isKind(.index))) if (types.exprType(self, inner)) |t| switch (types.typeData(self, t)) {
        .read_view, .string_view, .slice => return walkE(self, ie),
        else => {},
    };
    const place = resolvePlace(self, inner) orelse {
        const since = self.values_made;
        const v = try walkViewedPath(self, ie);
        return if (kind == .write) writeViewTemp(self, inner, v, since) else v;
    };
    try walkIndicesHeld(self, ie, place.root, place.path);
    const id = place.root;
    const v = self.vars.items[id];
    const pos = notes.startOf(self, inner);
    if (v.closure) {
        if (kind == .read and place.whole) return viewClosure(self, id, pos);
        try notes.err(self, pos, "closure `{s}` cannot be given a write view; pass it as `?{s}`", .{ v.name, v.name });
        return .{};
    }
    return (try viewVar(self, id, place.path, kind, pos)) orelse .{};
}

/// `v`, the write view of path `node`, which starts from no var: the
/// statement temporary it starts from, made since `since`
/// (`Checker.values_made`), is given a write view (`!mk().bump()`, Core
/// sentence 4). Its var may be older than that (`beforeParts`).
pub fn writeViewTemp(self: *Checker, node: Sexp, v: Value, since: u32) Error!Value {
    var loans: ?[]Loan = null;
    for (v.loans, 0..) |l, i| {
        if (l.kind == .write or !self.isStmtTemp(l.root) or self.vars.items[l.root].value_made <= since) continue;
        const out = loans orelse try self.arena().dupe(Loan, v.loans);
        out[i].kind = .write;
        loans = out;
    }
    var w = v;
    if (loans) |ls| w.loans = ls;
    // A write view that lost its place would let what is stored through
    // it go unseen: the temporary the path starts from, where it is one,
    // is given one.
    const start = pathStart(self, node);
    if (self.sema.dropsTemp(start) and self.reachable) {
        const id = liveTemp(self, start, tempOf(self, start));
        for (w.loans) |l| {
            if (l.root == id and l.kind == .write) break;
        } else {
            const text = notes.spanText(self, start);
            if (self_check) {
                const at = diag.lineCol(self.source, notes.startOf(self, start));
                std.debug.panic("{s}:{d}:{d}: internal error: a write view of the temporary `{s}` holds no loan on it", .{ self.sema.name, at.line, at.col, text });
            }
            try notes.err(self, notes.startOf(self, start), "internal error: a write view of the temporary `{s}` holds no loan on it; bind the value to a name first", .{text});
        }
    }
    return w;
}

/// The value path `e` starts from, as `walkViewedPath` walks it.
fn pathStart(self: *Checker, e: Sexp) Sexp {
    var at = e;
    while ((at.isKind(.member) or at.isKind(.index)) and bareView(self, at) == null) at = if (at.isKind(.member)) ir.Member.object(at) else ir.Index.object(at);
    return at;
}

/// A view of a path that starts from no var (`?f(?h).r`): it keeps
/// what the path's start views, whatever the type of each step.
pub fn walkViewedPath(self: *Checker, e: lowered.Expr) Error!Value {
    if (!e.node.isKind(.member) and !e.node.isKind(.index)) return walkE(self, e);
    // A slice on the way is a view of its own (`?xs[1..][0]`).
    if (bareView(self, e.node) != null) return walkE(self, e);
    const obj = try walkViewedPath(self, lowered.operand(self, e, 0));
    if (e.node.isKind(.index)) _ = try walkE(self, lowered.operand(self, e, 1));
    return obj;
}

/// View place `path` of var `id` at `pos`: null when `id` is moved or
/// the view conflicts, both reported.
pub fn viewVar(self: *Checker, id: VarId, path: PathId, kind: LoanKind, pos: u32) Error!?Value {
    if (!try rules.checkLivePath(self, id, path, pos)) return null;
    if (try rules.conflicts(self, id, path, if (kind == .write) .write else .read, pos)) return null;
    const loan: Loan = .{ .root = id, .path = path, .kind = kind, .pos = pos };
    try live.addTemp(self, loan);
    const v = try viewOn(self, id, loan);
    // A place reached through a write view is stored where that views:
    // `id` may be used here for the last time, and the view made is
    // used until the statement is done with it.
    if (kind == .read and viewTarget(self, self.vars.items[id]) == .write_view) try holdMade(self, v);
    return v;
}

/// `v`, a view made here through a view, is in use until its statement
/// is done with it, as a view of a place an owner holds is: what it views
/// is held to read, whether or not the view it is made through is used
/// again (`holdMoved`).
pub fn holdMade(self: *Checker, v: Value) Error!void {
    for (v.loans) |l| {
        var held = l;
        held.kind = .read;
        if (!l.ext and !containsLoan(self.temps.items, held)) try live.addTemp(self, held);
    }
}

/// A view of the elements of `object`: `slice` is a slice of it
/// (`?xs[a..b]`, `!xs[a..b]`), or a view of the whole array viewed as
/// one (`?a`). A slice of a `?String` or a `[]T` views what that value
/// views. A slice of a List views the List, whose buffer it points
/// into, and one of a `![]T` views the `![]T`, as a view of a
/// view does. A slice of an array held in the storage of the var it
/// is reached from, which may be a copy (a by-value parameter, a loop
/// or pattern binding), also holds a frame loan on that var, so it
/// cannot outlive it.
pub fn walkElems(self: *Checker, se: lowered.Expr, oe: lowered.Expr, kind: LoanKind) Error!Value {
    const slice = se.node;
    const object = oe.node;
    // The place's own indexes, and a slice's bounds.
    const indices = if (rig.isRangeIndex(slice)) se else oe;
    // A slice the type checker rejected views nothing.
    if (types.rejected(self, slice)) {
        _ = try walkE(self, oe);
        try walkPlaceIndices(self, indices);
        return .{};
    }
    // What it views, as the type checker recorded it: the elements
    // or bytes the value holds, through handles and boxes, or a
    // `![]T` passed on. A view's elements are what the view views.
    const view = self.sema.sliceViewOf(slice) orelse self.sema.viewOf(slice) orelse return walkOperand(self, se, oe);
    if (!view.has(.elems) and !view.has(.text) and !view.has(.read_only)) return walkOperand(self, se, oe);
    const ty = types.exprType(self, object) orelse return walkOperand(self, se, oe);
    const peeled = types.pointee(self, ty) orelse ty;
    // An array reached through a read view (an element of a `[]T`)
    // is viewed as that view views it.
    if (origins.throughReadView(self, object)) {
        const v = try origins.walkThroughView(self, oe);
        if (rig.isRangeIndex(slice)) _ = try walkE(self, lowered.operand(self, se, 1));
        return v;
    }
    // A path from no var (a temporary's part, `?mk().v[..]`) keeps
    // what its start views, as a view of one does; `!mk()[..]` is a
    // write view of that temporary.
    const place = resolvePlace(self, object) orelse {
        const since = self.values_made;
        var v = try walkViewedPath(self, oe);
        if (kind == .write) v = try writeViewTemp(self, object, v, since);
        if (rig.isRangeIndex(slice)) _ = try walkE(self, lowered.operand(self, se, 1));
        return v;
    };
    try walkIndicesHeld(self, indices, place.root, place.path);
    const id = place.root;
    const pos = notes.startOf(self, slice);
    const v = (try viewVar(self, id, place.path, kind, pos)) orelse return .{};
    if (types.typeData(self, peeled) != .array) return v;
    return inFrame(self, object, v, .{ .root = id, .path = place.path, .kind = kind, .pos = pos });
}

/// `v`, a slice of the array at place `object`, which `loan` views, with
/// a frame loan on the var that stores the array (`walkElems`).
fn inFrame(self: *Checker, object: Sexp, v: Value, loan: Loan) Error!Value {
    if (!inVarStorage(self, object)) return v;
    var frame = loan;
    frame.frame = true;
    return .{ .loans = try self.unionLoans(v.loans, try self.oneLoan(frame)) };
}

/// A slice walked as a plain value, or a whole-array view's operand.
pub fn walkOperand(self: *Checker, se: lowered.Expr, oe: lowered.Expr) Error!Value {
    return walkE(self, if (rig.isRangeIndex(se.node)) se else oe);
}

/// Whether the value of place `e` is stored in the var the place
/// starts from, rather than behind a pointer, a handle, or a List's
/// buffer, whose own loans cover it. A read view copies only
/// scalars and views, which hold no array, so an array reached
/// through one is behind a pointer.
pub fn inVarStorage(self: *const Checker, e: Sexp) bool {
    if (types.exprType(self, e)) |ty| switch (types.typeData(self, ty)) {
        .write_view, .read_view, .shared, .slice => return false,
        else => if (types.holdsElems(self, ty)) return false,
    };
    if (e.isKind(.member) or e.isKind(.index)) return inVarStorage(self, ir.get(e, .object));
    // A loop's element bound where the source holds it (`in_slot`) is
    // stored in the source, whose loans cover it.
    if (resolvePlace(self, e)) |p| if (self.vars.items[p.root].in_slot != null) return false;
    return true;
}

/// The loans of a view of (a path inside) var `id`, by what the var
/// is (`viewTarget`).
pub fn viewOn(self: *Checker, id: VarId, loan: Loan) Error!Value {
    const held = self.flows.items[id].loans;
    if (loan.kind == .read) if (self.vars.items[id].in_slot) |slot| return .{ .loans = try self.unionLoans(slot, held) };
    const whole_read = loan.kind == .read and loan.path == whole_path;
    const target: ViewTarget = if (whole_read and holdsTextOrSlice(self, id)) .read_view else viewTarget(self, self.vars.items[id]);
    const v: Value = switch (target) {
        .write_view => .{ .loans = try self.unionLoans(try self.oneLoan(throughBinding(self, id, loan)), held) },
        .read_view => .{ .loans = held },
        .owner => .{ .loans = try self.oneLoan(loan) },
    };
    return if (origins.isSelfVar(self, id)) origins.tagSelf(self, v, id, loan.path) else v;
}

/// Whether var `id` holds a `?String` or a `[]T`. A view of it whole,
/// `?v`, is a copy of it, as `v` is, whatever the binding's access: it
/// reaches the bytes or elements, never the name.
fn holdsTextOrSlice(self: *const Checker, id: VarId) bool {
    return switch (types.typeData(self, self.vars.items[id].ty orelse return false)) {
        .string_view, .slice => true,
        else => false,
    };
}

/// `loan`, on var `id`, marked a loan on the binding only
/// (`Loan.deref`) when it is viewed through the write view `id` holds:
/// a local's, a pattern's, or a loop element's, whose own loans are
/// what it views (a header's view, a `for` source, a payload's
/// subject). A parameter's or a capture's view is the caller's or
/// the closure's, and a hidden var (a value a call holds, a read
/// match's arm, an API object's copy) and a frame loan are storage
/// of this function, which no view of it may outlive. Self is a
/// parameter, so no such loan is on it (`checkSelfPaths`).
pub fn throughBinding(self: *const Checker, id: VarId, loan: Loan) Loan {
    const v = self.vars.items[id];
    var out = loan;
    out.deref = !loan.frame and viewTarget(self, v) == .write_view and switch (v.kind) {
        .local, .pattern, .loop_elem => true,
        .param, .capture, .hidden => false,
    };
    return out;
}

pub const ViewTarget = enum {
    /// A loan on the var.
    owner,
    /// A loan on the var, so nothing writes through it while the view
    /// lives, and the loans it holds.
    write_view,
    /// The loans it holds, as a copy of the view carries.
    read_view,
};

/// What a view of var `v` puts a loan on, from the binding's access
/// (`SemContext.bindingAccess`, docs/internals/INTERNALS.md "Binding access"):
/// a binding a write may go through is a write view, one no write goes
/// through a read view, and any other var (one that owns or copies its
/// value, or a value no binding names) an owner.
pub fn viewTarget(self: *const Checker, v: Var) ViewTarget {
    const ctx = self.sema;
    const sym = v.sym orelse return .owner;
    const access = ctx.bindingAccess(sym) orelse return .owner;
    return switch (access) {
        .write => .write_view,
        .read => .read_view,
    };
}

/// A call whose result `v` only reads what it views has returned: the
/// write views its arguments made since `temps_start` end, as a view
/// ends at its last use (Core sentence 6), but for those
/// the call may have stored (`stored`), which last as long as before.
/// What the result keeps stays viewed, to read, for the rest of the
/// statement, as any temporary view is (Core §3).
pub fn endWriteViews(self: *Checker, temps_start: usize, stored: Value, v: Value) Error!Value {
    var i = @min(temps_start, self.temps.items.len);
    while (i < self.temps.items.len) {
        const l = self.temps.items[i];
        if (l.kind == .write and !hasLoanOn(stored.loans, l.root)) _ = self.temps.orderedRemove(i) else i += 1;
    }
    for (v.loans) |l| if (!l.ext) try live.addTemp(self, l);
    return v;
}

/// The views taken since `temps_start` to compute view `v` end,
/// but for those `v` keeps: `!it.next()` twice in one statement.
pub fn keepViewTemps(self: *Checker, temps_start: usize, v: Value) Error!Value {
    self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
    for (v.loans) |l| if (!l.ext) try live.addTemp(self, l);
    return v;
}

// -----------------------------------------------------------------------------
// Temporaries (Core section 3): a statement's hidden values
// -----------------------------------------------------------------------------

/// An owning temporary only read where it stands lives in a hidden
/// var until its statement ends; what views it views that var. One a
/// part that runs on some paths only makes is held in the var made for
/// it before that part (`beforeParts`).
pub fn holdTemp(self: *Checker, node: Sexp, v: Value) Error!Value {
    const pos = notes.startOf(self, node);
    const lv = tempOf(self, node);
    const id = if (liveTemp(self, node, lv)) |id| blk: {
        self.valueMade(&self.vars.items[id]);
        try self.setFlow(id, .{ .loans = v.loans });
        break :blk id;
    } else try addTempVar(self, node, lv, v.loans);
    if (self.vars.items[id].ty) |ty| try exits.checkUnnamed(self, node, ty, .statement);
    // The temporary is in use until its consumer is done with it.
    const loan: Loan = .{ .root = id, .kind = .read, .pos = pos };
    try live.addTemp(self, loan);
    return .{ .loans = try self.oneLoan(loan) };
}

/// The hidden var lowering made for statement temporary `node`.
fn tempOf(self: *const Checker, node: Sexp) ?lir.VarId {
    const b = self.lir_body orelse return null;
    const lv = if (b.temps.count() == 0) null else b.temps.get(sema.decisionKeyOf(node) orelse return null);
    if (self_check and lv != (lowered.hiddenOf(self, node, .temp) orelse lowered.hiddenOf(self, node, .zig_temp))) std.debug.panic("internal error: `{s}` has another temporary's var", .{notes.spanText(self, node)});
    return lv;
}

/// The hidden var of statement temporary `node`, which views `loans`,
/// dropped where the region that declares `lv` ends (`endTemps`).
fn addTempVar(self: *Checker, node: Sexp, lv: ?lir.VarId, loans: []const Loan) Error!VarId {
    const id = try self.addVar(.{ .name = notes.spanText(self, node), .decl = notes.startOf(self, node), .ty = types.exprType(self, node), .kind = .hidden, .temp_value = true }, .{ .loans = loans });
    try lowered.noteMade(self, lv, id);
    return id;
}

/// The point before `parts`, each a part of a statement that runs on some
/// paths through it only: a `catch` handler, the right side of `and`,
/// `or`, or `??`, a branch of an `if`. Their temporaries are the
/// statement's (`sema.eachOfStmt`), as emit declares their slots for the
/// statement, and end where it does, so the hidden var of each
/// (`holdTemp`) is made here, before any path does: what one holds when a
/// part ends joins with a path that did not make it, and is still held
/// after. Every walk of such a part starts from this point, before it
/// opens a scope for the part's names (`Checker.endPart` checks that none
/// is forgotten).
pub fn beforeParts(self: *Checker, parts: []const Sexp) Error!state.Point {
    const Make = struct {
        c: *Checker,
        pub fn node(v: @This(), e: Sexp) Error!void {
            const lv = tempOf(v.c, e) orelse return;
            // One around it made it already, with its own parts.
            if (liveTemp(v.c, e, lv) == null) _ = try addTempVar(v.c, e, lv, &.{});
        }
    };
    const makes = if (self.lir_body) |b| b.temps.count() > 0 else false;
    if (makes) for (parts) |part| try sema.eachOfStmt(part, Make{ .c = self });
    return self.here();
}

/// The hidden var the walk made for statement temporary `node` (LIR
/// var `lv`) that has not ended yet, if any.
fn liveTemp(self: *Checker, node: Sexp, lv: ?lir.VarId) ?VarId {
    const id = lowered.madeOf(self, lv orelse return null) orelse return null;
    const v = self.vars.items[id];
    if (v.kind != .hidden or !v.temp_value or v.decl != notes.startOf(self, node)) return null;
    return id;
}

/// The statement temporaries `ids` end, newest first: a value that
/// still views one after its region would outlive it.
pub fn endTemps(self: *Checker, ids: []const VarId) Error!void {
    for (ids) |id| {
        try endLoansOn(self, id, .temp);
        try self.setFlow(id, .{ .status = .dropped, .at = self.vars.items[id].decl });
    }
}

/// A `holder`'s loans on hidden var `id` end, as `id` does: a
/// statement's temporary dropped (`temp`), or a call's storage gone as
/// it returns (`call`). A holder that still uses what it views is
/// reported, at its first loan on `id`.
fn endLoansOn(self: *Checker, id: VarId, why: enum { temp, call }) Error!void {
    if (!self.isViewed(id)) return;
    for (0..self.flows.items.len) |holder| {
        if (holder == id) continue;
        var f = self.flows.items[holder];
        if (!hasLoanOn(f.loans, id)) continue;
        const h: VarId = @intCast(holder);
        const uses = switch (why) {
            .temp => live.holdsPastDrop(self, h, 0),
            .call => self.reachable and live.holderLive(self, h, null),
        };
        if (uses) for (f.loans) |l| if (l.root == id) {
            switch (why) {
                .temp => try notes.reportTempOutlived(self, l, h),
                .call => try notes.reportCallHeld(self, l, h),
            }
            break;
        };
        var left: std.ArrayList(Loan) = .empty;
        for (f.loans) |l| if (l.root != id) try left.append(self.arena(), l);
        f.loans = left.items;
        try self.setFlow(h, f);
    }
}

/// A loan in `v` on one of the vars `ids`.
fn loanOn(v: Value, ids: []const VarId) ?Loan {
    for (v.loans) |l| if (std.mem.findScalar(VarId, ids, l.root) != null) return l;
    return null;
}

// -----------------------------------------------------------------------------
// Bindings and assignment (Core sections 5 and 6)
// -----------------------------------------------------------------------------

pub fn walkSet(self: *Checker, node: Sexp, set_steps: []const lir.Step) Error!void {
    const kind = rig.bindingKindOf(ir.Set.op(node));
    const target = ir.Set.target(node);
    const expr = ir.Set.value(node);
    // The value as the statement's last step stores, binds, or
    // discards it.
    const last: ?lir.Step = if (set_steps.len > 0) set_steps[set_steps.len - 1] else null;
    const target_id: ?lir.ExprId = if (last) |step| (if (step == .store) step.store.target else null) else null;
    const value_e = lowered.stepValue(self, set_steps, expr);
    if (target != .src) {
        // The steps in the order emit evaluates them
        // (`lower.eachSetStep`): the value, the base of the target's
        // path, and its indexes from the base outward.
        const Steps = struct {
            c: *Checker,
            set: Sexp,
            placed: bool,
            value_e: lowered.Expr,
            value: Value = .{},
            base: ?Value = null,
            base_node: Sexp = .nil,

            const Step = struct { e: lowered.Expr = .{ .node = .nil }, role: lowering.SetStep.Role };

            pub fn step(st: *@This(), s: Step) Error!void {
                switch (s.role) {
                    .value => {
                        if (self_check) expectRole(st.c, st.value_e, .{ .sink = .field });
                        st.value = try walkConsumedE(st.c, st.value_e, .field);
                    },
                    // The base of a target that is no place (a view,
                    // `(!h).r`, or a write view a call returns,
                    // `wrap(!h).r`) runs here; a place is found at
                    // the store.
                    .base => if (!st.placed) {
                        st.base = try walkE(st.c, s.e);
                        st.base_node = s.e.node;
                    },
                    .index => _ = try walkE(st.c, s.e),
                }
            }

            /// The steps of the target's path from `e`, as
            /// `lower.eachTargetStep` lists them.
            fn path(st: *@This(), e: lowered.Expr) Error!void {
                switch (e.node.kind() orelse return st.step(.{ .e = e, .role = .base })) {
                    .member => try st.path(lowered.operand(st.c, e, 0)),
                    .index => {
                        try st.path(lowered.operand(st.c, e, 0));
                        const index = lowered.operand(st.c, e, 1);
                        if (!index.node.isKind(.@"..")) return st.step(.{ .e = index, .role = .index });
                        for (0..2) |i| if (rig.children(index.node)[i] != .nil) try st.step(.{ .e = lowered.operand(st.c, index, i), .role = .index });
                    },
                    else => try st.step(.{ .e = e, .role = .base }),
                }
            }
        };
        var steps: Steps = .{ .c = self, .set = node, .placed = resolvePlace(self, target) != null, .value_e = value_e };
        try steps.step(.{ .role = .value });
        try steps.path(lowered.exprFor(self, target, target_id orelse lowered.uncovered(self, target)));
        if (set_steps.len > 0) live.atStep(self, &set_steps[set_steps.len - 1]);
        return walkFieldAssign(self, node, target, steps.value, steps.base, steps.base_node);
    }

    const pos = target.src.pos;
    const name = types.text(self, target);
    const is_lambda = expr.isKind(.lambda);
    // A write-view local re-pointed by a view its right side does not
    // read, and cannot leave early, never uses its old view again:
    // that view's loans end here (Core sentence 6), before the right
    // side makes a view anew.
    if (kind == .default and self.sema.repoints(node)) if (self.find(target)) |id| {
        if (!readsName(self, expr, name) and !leavesEarly(self, expr)) try self.setFlow(id, .{ .status = self.flows.items[id].status, .at = self.flows.items[id].at });
    };
    const value: Value = switch (kind) {
        .default, .fixed, .shadow => if (is_lambda) blk: {
            // A closure literal makes a new binding, or is reported
            // rebinding a closure; stored into any other existing
            // slot (a `fun` local, a write view) it would escape.
            self.lambda_ok = kind != .default or (if (self.find(target)) |id| self.vars.items[id].closure else true);
            break :blk try walkE(self, value_e);
        } else blk: {
            const saved = self.binding;
            defer self.binding = saved;
            self.binding = .{ .name = name, .value = expr };
            if (self_check) expectRole(self, value_e, .{ .sink = .binding });
            const v = try walkConsumedE(self, value_e, .binding);
            // A binding reported for taking a held write view holds
            // nothing, so its later uses report nothing more.
            break :blk if (self.binding.?.rejected) Value{} else v;
        },
        else => try walkE(self, value_e),
    };
    // The target takes the value where the store runs.
    if (set_steps.len > 0) live.atStep(self, &set_steps[set_steps.len - 1]);

    if (std.mem.eql(u8, name, "_")) {
        // `_ = <t` throws `t` away, as `<t` does.
        if (!expr.isKind(.move)) if (types.exprType(self, expr)) |ty| try exits.checkUnnamed(self, expr, ty, .discarded);
        return;
    }

    switch (kind) {
        .shadow => try bindNew(self, target, false, if (is_lambda) expr else .nil, value),
        .fixed => try bindNew(self, target, true, if (is_lambda) expr else .nil, value),
        .default => {
            if (self.find(target)) |id| {
                const repoints = self.sema.repoints(node);
                try reassign(self, id, pos, value, repoints);
                return;
            } else {
                try bindNew(self, target, false, if (is_lambda) expr else .nil, value);
            }
        },
        // Compound assignment (`+=`, ...).
        else => {
            const id = self.find(target) orelse return;
            try self.clearNones(id, whole_path);
            try rules.checkReadable(self, id, null, pos);
            try rules.checkAssignable(self, id, pos);
            return;
        },
    }
    if (is_lambda) self.vars.items[self.vars.items.len - 1].env_drop_reads = envDropReads(self, expr);
}

/// Whether `e` names `name` anywhere.
pub fn readsName(self: *const Checker, e: Sexp, name: []const u8) bool {
    switch (e) {
        .src => return std.mem.eql(u8, types.text(self, e), name),
        .list => {
            for (e.items()) |item| if (readsName(self, item, name)) return true;
            return false;
        },
        else => return false,
    }
}

/// Whether evaluating `e` may leave before it gives its value: a
/// propagation, a `return`, a `break`, a `continue`, a `panic`, or a
/// call that never returns inside it.
pub fn leavesEarly(self: *const Checker, e: Sexp) bool {
    if (e != .list) return false;
    if (rig.leavesBody(e) or self.sema.leaves(e)) return true;
    for (e.items()) |item| if (leavesEarly(self, item)) return true;
    return false;
}

/// Whether dropping the environment of closure literal `lambda` may
/// run a `drop` body (`sema.dropRunsBody`).
pub fn envDropReads(self: *const Checker, lambda: Sexp) bool {
    for (sema.captureList(ir.Lambda.captures(lambda))) |cap| {
        const ty = types.symType(self, sema.captureNameNode(cap).?) orelse return true;
        if (generic.dropReads(self, null, ty, true) catch true) return true;
    }
    return false;
}

/// A new binding named by `node`, holding `value`: the closure literal
/// `lambda`, or nil for any other.
pub fn bindNew(self: *Checker, node: Sexp, fixed: bool, lambda: Sexp, value: Value) Error!void {
    const closure = lambda != .nil;
    const pos = node.src.pos;
    const ty = types.symType(self, node);
    // A read binding whose type is no view, a type parameter's value
    // reached through a read view (`sema.decideBindingAccess`), is
    // its bytes where they stand: it keeps what it was bound from
    // viewed, and is taken only as a copy, as a `for` element is.
    const sym = self.bindingOf(node);
    const in_place = !closure and !types.isView(self, ty) and viewTarget(self, .{ .name = "", .decl = pos, .sym = sym }) == .read_view;
    _ = try self.addVar(.{
        .name = types.text(self, node),
        .decl = pos,
        .sym = sym,
        .ty = ty,
        .ref = types.refOfType(self, ty),
        .fixed = fixed or closure,
        .closure = closure,
        .lambda = lambda,
        .as_view = in_place,
    }, .{ .loans = if (closure or in_place) value.loans else if (types.mayCarryLoan(self, ty)) (try origins.carry(self, ty, value)).loans else generic.taintedNone(self, ty, value) });
}

/// `x = value`. A `!T` local given a view (`repoints`) points at
/// another place, as any binding takes a new value: the loans it held
/// end, and it holds the view's.
pub fn reassign(self: *Checker, id: VarId, pos: u32, value: Value, repoints: bool) Error!void {
    try self.clearNones(id, whole_path);
    const before = self.diagnostics.items.len;
    try rules.checkAssignable(self, id, pos);
    if (self.diagnostics.items.len != before and self.quiet == 0) return;
    const v = self.vars.items[id];
    try exits.checkOverwritten(self, id, pos, v.ref == .write and !repoints);
    if (v.kind == .capture and v.ref == .write) {
        // Assigning a captured write view writes into the value it
        // views.
        return storeThroughCapture(self, v, pos, value);
    }
    if (v.closure or v.fixed or v.loop_view or v.capture_resource) return;
    if (self.isGlobal(id) and !types.copies(self, v.ty)) return;
    if (self.findLoan(id, whole_path, .any, null) != null) return;
    if (v.ref == .write and !repoints) {
        // Assigning a write view writes into the value it views:
        // it still views it. Through a `!T` parameter (or a loop or
        // pattern binding) the new value may only carry views the
        // caller handed in; through a local, it lands in what the
        // local views, which then holds them.
        if (!try rules.checkLive(self, id, pos)) return;
        if (writesThroughLocal(self, id)) return storeThroughLocal(self, id, pos, value, 1);
        for (value.loans) |l| if (origins.isLocalLoan(self, l)) {
            const stored = self.vars.items[l.root].name;
            if (v.kind != .param) if (viewedRoot(self, id)) |root| {
                try notes.err(self, pos, "cannot store a view of `{s}` through `{s}`: `{s}` views `{s}`, which outlives it", .{ stored, v.name, v.name, self.vars.items[root].name });
                return;
            };
            try notes.err(self, pos, "cannot store a view of `{s}` through `{s}`: what `{s}` views outlives it", .{ stored, v.name, v.name });
            return;
        };
        return storeInViewed(self, id, pos, value, 1);
    }
    // The old value is dropped (if still owned) and the binding is
    // live again with the new value. Its `drop` body reads what it views.
    if (v.ty) |ty| if (try generic.dropReads(self, id, ty, true)) try rules.checkDeferredReach(self, id, pos);
    try self.setFlow(id, .{ .loans = if (types.mayCarryLoan(self, v.ty)) (try origins.carry(self, v.ty, value)).loans else generic.taintedNone(self, v.ty, value) });
}

/// Whether storing `value` in a place of type `ty` may store a loan:
/// it carries one and the place may hold a view, or the place's type
/// mentions a type parameter (`noteGenericStore`).
pub fn storesLoans(self: *const Checker, ty: ?TypeId, value: Value) bool {
    if (generic.holdsGeneric(self, ty)) return true;
    return value.loans.len > 0 and types.mayCarryLoan(self, ty);
}

/// The var a view held by var `id` views, when it holds one of
/// a var of this function.
pub fn viewedRoot(self: *const Checker, id: VarId) ?VarId {
    if (self.vars.items[id].ref == .none) return null;
    for (self.flows.items[id].loans) |l| if (!l.ext and l.root != id) return l.root;
    return null;
}

/// Var `id` is a local write view of a var of this function (a
/// `match !x` binding views `x` as one does): a store through it
/// lands in what it views.
pub fn writesThroughLocal(self: *const Checker, id: VarId) bool {
    const v = self.vars.items[id];
    if (v.ref != .write or !(v.kind == .local or (v.kind == .pattern and v.alias_of != null))) return false;
    return viewedRoot(self, id) != null;
}

/// `w = e` through local write view `id`: `e` is stored in what
/// `w` views. A view parameter or module-level binding reached
/// that way outlives this function's values.
pub fn storeThroughLocal(self: *Checker, id: VarId, pos: u32, value: Value, depth: u32) Error!void {
    const held = live.varValue(self, id);
    for (held.loans) |w| {
        if (w.kind != .write) continue;
        const r = self.vars.items[w.root];
        if (!w.ext and !origins.callerOwns(self, w.root) and !self.isGlobal(w.root)) continue;
        for (value.loans) |l| if (origins.isLocalLoan(self, l)) {
            try notes.err(self, pos, "cannot store a view of `{s}` through `{s}`: `{s}` outlives it", .{ self.vars.items[l.root].name, self.vars.items[id].name, r.name });
            return;
        };
    }
    try origins.absorbThroughWrites(self, held, value, pos, self.vars.items[id].name, depth);
}

/// The store of `value` into `target`, once its steps have run
/// (`walkSet`); `base` is what a base that is no place, `base_node`,
/// gave.
pub fn walkFieldAssign(self: *Checker, set: Sexp, target: Sexp, walked: Value, base: ?Value, base_node: Sexp) Error!void {
    // The field keeps what a value of its type carries, as a binding of
    // that type does (`bindNew`, Core sentence 7): a view reached
    // through a temporary view (`?pass(r).name[1..]`) keeps what that
    // view views, not the statement's temporary.
    const field_ty = types.exprType(self, target);
    const value = if (types.mayCarryLoan(self, field_ty) and !generic.holdsGeneric(self, field_ty)) try origins.carry(self, field_ty, walked) else walked;
    const place = resolvePlace(self, target) orelse {
        // A target whose path starts from a value no var holds is
        // reached through that value's write loans: what is stored
        // there lands in what they reach.
        const through = base orelse Value{};
        // An element of a Cell's List, marked `(!c)[i] = v`, is stored
        // in the Cell as one a name reaches is.
        if (inCellList(self, target)) return storeInCellList(self, target, value);
        if (!storesLoans(self, types.exprType(self, target), value)) return;
        return storeThroughView(self, through, value, notes.startOf(self, target), if (base_node == .nil) null else notes.spanText(self, base_node));
    };
    const id = place.root;
    const pos = notes.startOf(self, target);
    rules.noteWrite(self, id);
    try noteOldNone(self, set, place);
    if (!try fillParts(self, id, place, pos)) return;
    const v = self.vars.items[id];
    if (self.findLoan(id, place.path, .any, null)) |l| {
        const shown = try notes.placeText(self, target);
        const viewed = try notes.pathText(self, l.root, l.path);
        const of = if (std.mem.eql(u8, shown, viewed)) "it" else try self.arena().print("`{s}`", .{viewed});
        return notes.errLoan(self, pos, l, "cannot assign to `{s}` while a {s} view of {s} is still in use", .{ shown, notes.viewWord(self, l), of });
    }
    // An element of a Cell's List, or a field of one, is stored in
    // the Cell, which every handle to it reaches: it may hold no loan.
    if (inCellList(self, target)) return storeInCellList(self, target, value);
    if (!storesLoans(self, types.exprType(self, target), value)) return;
    // A value never holds a view of itself (Core §5): a part of `id`
    // may not take a loan on a part of `id`.
    if (try origins.selfViewIn(self, id, value.loans, &.{}, &.{})) |l| {
        try notes.err(self, pos, "cannot store in `{s}` a view of `{s}`: a value never holds a view of itself", .{ try notes.placeText(self, target), try notes.pathText(self, l.root, l.path) });
        return notes.noteLoan(self, l);
    }
    if (v.kind == .capture and !place.through_shared) return storeThroughCapture(self, v, pos, value);
    if (!place.through_shared and writesThroughLocal(self, id)) return storeThroughLocal(self, id, pos, value, origins.placeDepth(self, target, false));
    if (v.ref != .none or place.through_view or place.through_shared or self.isGlobal(id)) {
        // Stored into something the caller owns: only views the
        // caller handed in may go there.
        for (value.loans) |l| if (origins.isLocalLoan(self, l) or self.isGlobal(id) or origins.enclosingLoan(self, id, l)) {
            if (!origins.isLocalLoan(self, l) and !self.isGlobal(id)) return notes.reportEnclosingStore(self, pos, l, try notes.placeText(self, target));
            const stored = self.vars.items[l.root].name;
            const into = try notes.placeText(self, target);
            // A local view: what outlives it is what `v` views.
            if (v.kind != .param) if (viewedRoot(self, id)) |root| {
                try notes.err(self, pos, "cannot store a view of `{s}` in `{s}`: `{s}` views `{s}`, which outlives it", .{ stored, into, v.name, self.vars.items[root].name });
                return;
            };
            try notes.err(self, pos, "cannot store a view of `{s}` in `{s}`: `{s}` outlives it", .{ stored, into, v.name });
            return notes.noteStringViewOfString(self, l, types.exprType(self, target));
        };
        return storeInViewed(self, id, pos, value, origins.placeDepth(self, target, false));
    }
    var f = self.flows.items[id];
    f.loans = try self.unionLoans(f.loans, value.loans);
    try self.setFlow(id, f);
}

/// Assignment `set` stores into `place`: whether the field holds
/// `none` there is recorded, and false on any walk is final
/// (`old_nones`). After the store it holds a value.
pub fn noteOldNone(self: *Checker, set: Sexp, place: Place) Error!void {
    if (set == .list and set.list.id != 0 and self.reachable) {
        const none = place.path != whole_path and self.noneAt(place.root, place.path);
        const gop = try self.old_nones.getOrPut(self.gpa, set.list.id);
        if (!gop.found_existing) gop.value_ptr.* = .{ .set = set, .none = none } else gop.value_ptr.none = gop.value_ptr.none and none;
    }
    try self.clearNones(place.root, place.path);
}

/// `p.f = x` of a live `p` (Core §5): a field moved out at `p.f`, or
/// below it, is usable again, and drops nothing until then (emit
/// drops the old value behind its flag). A store below a field moved
/// out, or into a moved var, is reported. Returns whether the store
/// goes on.
pub fn fillParts(self: *Checker, id: VarId, place: Place, pos: u32) Error!bool {
    try rules.checkDeferredReach(self, id, pos);
    if (!self.flowLive(id)) return rules.checkLive(self, id, pos);
    const f = self.flows.items[id];
    if (f.parts.len == 0) return true;
    var kept: std.ArrayList(Part) = .empty;
    for (f.parts) |part| {
        if (place.path != whole_path and !place.path_ended and self.paths.within(part.path, place.path)) continue;
        if (self.paths.overlap(part.path, place.path)) {
            const moved = try notes.pathText(self, id, part.path);
            try notes.err(self, pos, "cannot assign to `{s}`: `{s}` was moved out; assign `{s}` whole first", .{ try notes.pathText(self, id, place.path), moved, moved });
            try notes.note(self, part.at, "`{s}` was moved here", .{moved});
            return false;
        }
        try kept.append(self.arena(), part);
    }
    if (kept.items.len == f.parts.len) return true;
    if (self.in_defer) {
        try notes.err(self, pos, "a `defer` body cannot assign `{s}`, a field moved out of `{s}`; it runs when the scope exits", .{ try notes.pathText(self, id, place.path), self.vars.items[id].name });
        return false;
    }
    var nf = f;
    nf.parts = kept.items;
    try self.setFlow(id, nf);
    return true;
}

/// `stored` is stored through the write view `viewed`, whatever the
/// syntax that reaches it: a write self (`wrap(!h).keep(v)`,
/// `(!a if c else !b).keep(v)`), or an assignment's target that no
/// var holds (`(!h).r = v`, `wrap(!h).r = v`). Whatever its write
/// loans reach holds `stored`'s loans from here on. `via` names
/// the write view an assignment stores through; a call has none.
pub fn storeThroughView(self: *Checker, viewed: Value, stored: Value, pos: u32, via: ?[]const u8) Error!void {
    try origins.absorbThroughWrites(self, viewed, stored, pos, via, null);
}

/// `value`, which carries only loans the caller handed in, was stored
/// into what var `id` reaches through a view: a parameter's value,
/// or the value a loop or pattern binding writes through. Whatever
/// holds the stored value now holds its loans: a parameter, as any
/// var does (`absorbLoans`), and a binding's write loans lead to it
/// within `depth` steps (`absorbThroughWrites`).
pub fn storeInViewed(self: *Checker, id: VarId, pos: u32, value: Value, depth: u32) Error!void {
    const v = self.vars.items[id];
    if (v.kind == .param) return origins.absorbLoans(self, id, value, pos, &.{}, v.name, false, &.{});
    return origins.absorbThroughWrites(self, live.varValue(self, id), value, pos, v.name, depth);
}

/// Store `value` into `target`, reached through capture `v` of the
/// closure being checked. The captured value outlives every call of
/// the closure, while its parameters and its own values (its locals,
/// and what it moved or copied into its environment) live for one
/// call at most: a loan on any of them is rejected. A loan the
/// closure captured is on a value outside it, and the closure's
/// creation already let the captured value hold it (`walkLambda`).
pub fn storeThroughCapture(self: *Checker, v: Var, pos: u32, value: Value) Error!void {
    if (!try origins.checkRunning(self, value, pos)) return;
    for (value.loans) |l| if (l.root >= self.func.closure_base) {
        const name = self.vars.items[l.root].name;
        try notes.err(self, pos, "cannot store a view of `{s}` through captured `{s}`: `{s}` outlives every call of the closure, and the closure's parameters and own values last one call at most; store a value that owns its data instead, or capture the view where the closure is made, `|!{s}, +{s}|` for a `{s}` of the enclosing function", .{ name, v.name, v.name, v.name, name, name });
        return;
    };
}

// -----------------------------------------------------------------------------
// Sentence 7: a call passes on only the views its signature shows
// -----------------------------------------------------------------------------

/// A call. A self it holds in storage of its own lives only while it
/// runs (`holdForCall`), so a view of that ends with it.
pub fn walkCall(self: *Checker, call: lowered.Expr) Error!Value {
    const node = call.node;
    const vars_mark: VarId = @intCast(self.vars.items.len);
    const once_mark = self.once_uses.items.len;
    const used = try rules.onceUses(self, node);
    const saved_waits = self.waits;
    const waits = origins.waitsForTasks(self, node);
    if (waits) self.waits = node;
    const temps_start = self.temps.items.len;
    const v = try walkCallBody(self, call);
    self.waits = saved_waits;
    // The tasks it was given have ended, however it returns: what the
    // statement still holds of them is what its value holds, which a
    // `catch` ends where the wait failed (`endCarried`). They stay in
    // `temps`: `print(>t, more(!xs))` reads what `t` gave after `more`
    // has run, so ending them here would let it read freed memory.
    if (waits) for (self.temps.items[@min(temps_start, self.temps.items.len)..]) |*l| {
        l.running = false;
    };
    self.once_uses.shrinkRetainingCapacity(once_mark);
    // A `once` parameter called, or passed to another, is used up.
    for (used) |u| if (self.flowLive(u.id)) try self.markInvalid(u.id, .moved, u.pos);
    const out = try endCallHeld(self, node, try lowered.endsAt(self, call, vars_mark, .call), v);
    // Each result keeps only what the call's value still carries.
    if (self.results_of) |r| if (sameNode(r.node, node) and out.loans.len != v.loans.len) {
        const parts = try self.arena().alloc(Value, r.parts.len);
        for (r.parts, parts) |part, *kept| {
            var loans: std.ArrayList(Loan) = .empty;
            for (part.loans) |l| if (containsLoan(out.loans, l)) try loans.append(self.arena(), l);
            kept.* = .{ .loans = loans.items };
        }
        self.results_of = .{ .node = node, .parts = parts };
    };
    // It never returns, so nothing after it on its path runs, as after a
    // `panic`.
    if (self.sema.neverReturns(node)) {
        self.reachable = false;
        return .{};
    }
    return out;
}

/// The operand of a call that is its first argument: after its task
/// mark and its callee.
const first_arg = 2;

/// Hold `v`, the value of self `node`, which the emitted call keeps
/// in storage of its own (a hidden var of life `call`), in a hidden
/// var the call views (`kind`), so a view of it is a view of that
/// storage.
pub fn holdForCall(self: *Checker, node: Sexp, v: Value, kind: LoanKind) Error!Value {
    const pos = notes.startOf(self, node);
    const id = try self.addVar(.{ .name = notes.spanText(self, node), .decl = pos, .ty = types.exprType(self, node), .kind = .hidden, .call_held = true }, .{ .loans = v.loans });
    try lowered.noteMade(self, lowered.hiddenOf(self, node, .self), id);
    return .{ .loans = try self.oneLoan(.{ .root = id, .kind = kind, .pos = pos }) };
}

/// The self, without its view sigils, a call holds in storage of its
/// own that lives only while it runs, and that it views (a copy, or a
/// value the storage owns). An argument the call holds is held by
/// pointer or owned by the callee, never viewed from such storage.
pub fn heldForCall(self: *const Checker, e: Sexp) ?Sexp {
    const node = lowering.viewedPlace(e);
    const s = (self.sema.lowered orelse return null).varOf(node, .self) orelse return null;
    if (s.life != .call or s.by == .pointer) return null;
    return node;
}

/// The storage `ids` the call `node` holds, newest first, ends as it
/// returns `v`: the result, unless the statement discards it, and
/// every var the call stored a view of it in, may not keep one.
pub fn endCallHeld(self: *Checker, node: Sexp, ids: []const VarId, v: Value) Error!Value {
    var out = v;
    for (ids) |id| {
        if (self.reachable) {
            // Only a value nothing uses (an expression statement's,
            // `sema.discardsValue`) may keep no loan without a report.
            const discarded = self.sema.discardsValue(node);
            if (!discarded) for (out.loans) |l| if (l.root == id) {
                try notes.reportCallHeld(self, l, null);
                break;
            };
        }
        var kept: std.ArrayList(Loan) = .empty;
        for (out.loans) |l| if (l.root != id) try kept.append(self.arena(), l);
        out.loans = kept.items;
        try endLoansOn(self, id, .call);
        var t: usize = 0;
        while (t < self.temps.items.len) {
            if (self.temps.items[t].root == id) _ = self.temps.orderedRemove(t) else t += 1;
        }
        try self.setFlow(id, .{ .status = .dropped, .at = notes.startOf(self, node) });
    }
    return out;
}

/// A write self, path `path` of `id`, is viewed when the call
/// `callee` names starts, before the callee stores anything: a loan
/// that conflicts with it is noted. The call's own reservation, temp
/// `reservation`, is no conflict.
fn checkWriteSelf(self: *Checker, id: VarId, path: PathId, reservation: usize, callee: Sexp) Error!void {
    const reserved = self.temps.orderedRemove(reservation);
    const at = notes.startOf(self, ir.Member.object(callee));
    if (try rules.conflictingLoan(self, id, path, .write, at)) |l| try notes.noteWholeSelf(self, id, path, l, callee, at);
    try self.temps.insert(self.gpa, reservation, reserved);
}

/// What the walk decides of an operand, each field null where it
/// decides nothing of it.
pub const Role = struct {
    use: ?lir.Operand.Use = null,
    sink: ?lir.Operand.Sink = null,
    implicit: ?bool = null,
    elems: ?bool = null,
    read_only: ?bool = null,
    /// Consumed as it is: no view passed on, none made with no sigil.
    as_is: bool = false,
};

/// In a self-checking build, that the role lowering recorded for
/// operand `e` (`lir.Operand`) is `want`, what the walk decides of it.
pub fn expectRole(self: *const Checker, e: lowered.Expr, want: Role) void {
    if (!self_check) return;
    const b = self.lir_body orelse return;
    const o = b.f.roleOf(e.id orelse return);
    const ok = (want.use == null or want.use.? == o.use) and (want.sink == null or want.sink.? == o.sink) and
        (want.implicit == null or want.implicit.? == o.implicit) and (want.elems == null or want.elems.? == o.elems) and
        (want.read_only == null or want.read_only.? == o.read_only) and
        (!want.as_is or (o.use != .pass_view and !o.implicit));
    if (ok) return;
    const at = diag.lineCol(self.sema.source, self.sema.startOf(e.node));
    std.debug.panic("{s}:{d}:{d}: internal error: lir: an operand recorded as {any} that the ownership checker walks as {any}", .{ self.sema.name, at.line, at.col, o, want });
}

pub fn walkCallBody(self: *Checker, call: lowered.Expr) Error!Value {
    const node = call.node;
    const temps_start = self.temps.items.len;
    // Compile-time arguments (`f[3](x)`) are constants: no effect.
    const callee = self.sema.calleeOf(node);
    // The callee as written, or the function an instance names.
    const written = lowered.operand(self, call, 1);
    const callee_e = if (sema.decisionKeyOf(written.node) == sema.decisionKeyOf(callee)) written else lowered.operand(self, written, 0);
    const args = ir.Call.args(node);
    // How the callee is written, how the call takes its self, and what
    // it keeps, as lowering found them.
    const rec = lowered.callOf(self, call);
    if (rec.flags.swap) return walkSwapCall(self, call, args, self.sema.swapCallOf(node).? == .places);
    // The value the call calls (a closure's captures, what a callable
    // view views), which its result always carries, and its
    // self's value.
    var result: Value = .{};
    var recv_value: Value = .{};
    // What self holds, before the call views it: what a
    // result through a path of self carries (`selfPathsResult`).
    var recv_held: Value = .{};
    // A function a field holds is called, which reaches nothing of
    // the value holding it.
    var field_call = false;

    // Method call: self is viewed for the whole call. A
    // write self is reserved (read) while the arguments are
    // evaluated and must be otherwise unviewed when the call starts.
    var recv_root: ?VarId = null;
    // The place of `recv_root` self is (`resolvePlace`).
    var recv_path: PathId = whole_path;
    var recv_mode: sema.SelfMode = .read;
    var reservation: usize = 0;
    // What the call reads in place before its arguments run (the value
    // it calls, or a self that is no place) is copied there, so it
    // is held until the call runs (`holdRead`).
    const callee_found = self.errors_found;
    // An actor's call and a select's arm keep no loan in their result:
    // the actor holds a count of its own, and a select ends its arms.
    const actor_call = rec.flags.keeps_no_loan;
    // What the call puts on the place self is: a read loan, a write
    // loan where `!` makes a write view (`loanOf`).
    var recv_loan: LoanKind = .read;
    if (rec.callee == .field_fn) {
        // A function held in a field is called with the arguments
        // alone; it reaches nothing of the value holding it.
        result = try walkE(self, lowered.operand(self, callee_e, 0));
        field_call = true;
        if (self.errors_found == callee_found) try holdRead(self, callee, .callee);
    } else if (rec.callee == .member) {
        const object_e = lowered.operand(self, callee_e, 0);
        var obj = ir.Member.object(callee);
        var obj_e = object_e;
        var explicit_write = false;
        if (obj.isKind(.write) or obj.isKind(.read)) {
            explicit_write = obj.isKind(.write);
            obj = ir.get(obj, .operand);
            obj_e = lowered.operand(self, object_e, 0);
        }
        // A type or a module named before the function is no self: it
        // has no value, and nothing of it is taken.
        recv_mode = if (rec.self) |s| s.mode else .read;
        recv_loan = if (explicit_write) loanOf(self, ir.Member.object(callee)) else if (recv_mode == .write) .write else .read;
        const place = if (recv_mode == .value) null else resolvePlace(self, obj);
        if (place) |p| {
            const found = self.errors_found;
            // Self is passed by address: its indices are held
            // as a viewed place's are.
            const mark = self.temps.items.len;
            try live.addTemp(self, .{ .root = p.root, .path = p.path, .kind = .read, .pos = notes.startOf(self, obj), .place_hold = true });
            // `!xs[a..b].m()` and `?xs[a..b].m()` name the view the call
            // makes of the slice, which `recv_loan` holds.
            const saved = self.viewing;
            defer self.viewing = saved;
            const object = ir.Member.object(callee);
            if (object.isKind(.write) or object.isKind(.read)) self.viewing = sema.decisionKeyOf(obj);
            const recv_val = try walkE(self, obj_e);
            self.viewing = saved;
            if (mark < self.temps.items.len and self.temps.items[mark].place_hold) _ = self.temps.orderedRemove(mark);
            const id = p.root;
            // A self already reported (used while a write loan is live)
            // is not reported again as a conflicting write view. A scalar
            // that is only read is passed by value, so the call views
            // nothing of it; one written, `!n.edge()`, is viewed as any
            // other is.
            if (self.flowLive(id) and (recv_loan == .write or !types.isScalar(self, self.vars.items[id].ty)) and self.errors_found == found) {
                const pos = notes.startOf(self, obj);
                reservation = self.temps.items.len;
                try live.addTemp(self, .{ .root = id, .path = p.path, .kind = .read, .pos = pos, .reserved = recv_loan == .write });
                // Self reached through a view is where that views.
                if (throughView(self, obj, id)) try holdLoans(self, live.varValue(self, id).loans, obj, .self);
                recv_root = id;
                recv_path = p.path;
                const kind = recv_loan;
                recv_held = recv_val;
                recv_value = if (actor_call or handsOutValues(self, node, obj)) recv_val else try self.valueUnion(recv_val, try viewOn(self, id, .{ .root = id, .path = p.path, .kind = kind, .pos = pos }));
            }
        } else if (recv_mode == .value) {
            // A consuming self is taken like an argument: a name
            // it yields through a branch is moved with `<`.
            recv_value = try walkConsumedE(self, object_e, .argument);
        } else {
            recv_value = try walkThroughViews(self, object_e, obj);
            recv_held = recv_value;
            if (self.errors_found == callee_found) try holdRead(self, ir.Member.object(callee), .self);
            if ((recv_mode == .read or recv_mode == .write) and !actor_call and !rules.namesType(self, callee) and !handsOutValues(self, node, obj)) {
                const kind = recv_loan;
                // A self the call holds in storage of its own is
                // viewed from there; any other is viewed where its
                // leaves are.
                recv_value = if (if (rec.wrap.held) heldForCall(self, obj) else null) |held|
                    try holdForCall(self, held, recv_value, kind)
                else
                    try self.valueUnion(recv_value, try selfLeaves(self, obj, kind));
            }
        }
    } else if (rec.callee == .name) {
        // A callable's result may view what the callable holds: a
        // closure its captures, a callable view what it views.
        result = try walkName(self, callee, true);
        if (self.errors_found == callee_found) try holdRead(self, callee, .callee);
    } else if (rec.callee == .lambda) {
        self.lambda_ok = true;
        result = try walkE(self, callee_e);
    } else {
        result = try walkE(self, callee_e);
        if (self.errors_found == callee_found) try holdRead(self, callee, .callee);
    }

    // A call of a function value whose type names a type parameter:
    // what the value may keep of a view of memory the body owns, put
    // in a value of a type parameter's type, each instance answers
    // (`requireCallable`).
    const value_ty = try generic.calledValueType(self, node, callee, field_call);

    // `print`, `String(...)`, and `!t.append(...)` only read their
    // arguments, and hold none of them past the call: a String keeps
    // their text, not them.
    if (rec.flags.text_only) {
        try walkReadArgs(self, call, args, first_arg);
        if (recv_root) |id| if (recv_loan == .write) try checkWriteSelf(self, id, recv_path, reservation, callee);
        self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
        return .{};
    }
    // Every handle to a Cell, Signal, or channel reaches what it
    // holds, so what goes in (`Cell(v)`, `set`, `swap`, `subscribe`,
    // `send`) may not hold a view. Of the arms of `task.select`, only a
    // send's puts a value in its channel, as `send` does.
    const arm = if (actor_call) self.sema.selectArmOf(node) else null;
    // `Cell[T].set(!c, v)`: self is the first argument, and `v` the next.
    const first_value: usize = @intFromBool(callee.isKind(.member) and generic.builtinThroughType(self, node, callee));
    // Only the compiler's own methods put it there unseen: one declared
    // in Rig, an addition's, stores what its signature says it keeps.
    const into = if ((arm != null and arm.? != .send) or self.sema.methodOf(node) == .declared)
        null
    else if (callee.isKind(.member) and !rules.namesType(self, callee))
        types.builtinName(self, generic.selfType(self, node, callee))
    else if (rules.namesType(self, callee)) types.builtinName(self, types.exprType(self, node)) else null;
    const cell: ?[]const u8 = if (into != null and !std.mem.eql(u8, into.?, "List")) into else null;
    // `!xs.extend(?s)` copies `s`'s elements and keeps no loan of
    // them: in a generic body, each instance's hold no view.
    const extends = into != null and std.mem.eql(u8, into.?, "List") and callee.isKind(.member) and std.mem.eql(u8, types.text(self, ir.Member.name(callee)), "extend");
    // A channel's values and an actor's value hold no view (SPEC
    // "Channels", "Actors"): one made in a generic body asks each
    // instance for a type that holds none.
    if (self.sema.isChanMake(node)) try generic.requireNoView(self, notes.startOf(self, node), types.exprType(self, node), .channel_made);
    if (self.sema.isActorMake(node) or self.sema.isActorSupervised(node)) try generic.requireNoView(self, notes.startOf(self, node), types.exprType(self, node), .actor_made);
    // A consuming self is passed like an argument.
    const consumed_recv = if (recv_mode == .value and callee.isKind(.member)) recv_value else Value{};
    // Which arguments the call passes loans on from (Core sentence
    // 7): the callee's origins, by the parameter each argument fills.
    const params = self.sema.callParamsOf(node);
    // A value of the associated type a walk as an instance judges
    // carries what the call is passed, whatever the callee's origins
    // say of a type parameter (`walkItemInstances`).
    // A type parameter's value is one the callee's origins name.
    const carry_all = if (self.func.in_closure or self.item != null) generic.holdsItem(self, types.exprType(self, node)) else try again.holdsAssoc(self, types.exprType(self, node));
    try generic.noteItems(self, types.exprType(self, node));
    // What the result carries of self and arguments.
    var from_args: Value = .{};
    if (params == null or carry_all or params.?.resultCarriesSelf()) {
        // A `from` that names paths of self narrows what the result
        // carries of self (Core sentence 7).
        const paths: []const sema.SelfPath = if (!try again.viewsItself(self, node, callee))
            &.{.{ .fields = &.{}, .via_view = true }}
        else if (params) |p| p.origins.self_paths else &.{};
        const recv_part = if (paths.len > 0 and callee.isKind(.member) and recv_mode != .value and !actor_call and !field_call)
            try origins.selfPathsResult(self, paths, recv_root, recv_path, recv_loan, notes.startOf(self, ir.Member.object(callee)), recv_held, recv_value)
        else
            recv_value;
        result = try self.valueUnion(result, recv_part);
        from_args = recv_value;
    }
    const arg_values = try self.arena().alloc(Value, args.len);
    // What the call may store, and what its result carries. A method
    // may store a view of what its self holds, or is, in what it
    // was given a write view of (`h.r = ?@items[..]`).
    var stored: Value = if (params == null or params.?.storesSelf()) recv_value else .{};
    // Whether it may store a value of a type parameter's type, which
    // carries no loan in a generic body (`noteGenericStore`).
    var stores_generic = (params == null or params.?.storesSelf()) and callee.isKind(.member) and generic.holdsGeneric(self, types.pointee(self, types.exprType(self, unsigiled(ir.Member.object(callee)))));
    // What of `stored` the arguments carry.
    var arg_stored: Value = .{};
    var carried: Value = .{};
    // What the callables the call is passed whose results are values of
    // a type parameter's type hold, which its result carries as it
    // carries its callee's (`origins.callsForGeneric`).
    var called: Value = .{};
    // A closure literal passed to a call the type checker rejected
    // was reported there.
    const saved_rejected = self.in_rejected_call;
    defer self.in_rejected_call = saved_rejected;
    const saved_call = self.arg_call;
    defer self.arg_call = saved_call;
    self.arg_call = node;
    for (args, arg_values, 0..) |a, *v, i| {
        const av = lowering.argValue(a);
        self.in_rejected_call = types.rejected(self, node);
        const found = self.errors_found;
        if (self_check) expectRole(self, lowered.operand(self, call, first_arg + i), .{ .sink = .argument });
        v.* = try walkConsumedE(self, lowered.operand(self, call, first_arg + i), .argument);
        if (self.errors_found == found) try holdRead(self, a, .argument);
        // A value handed over that carries a write loan (a write view
        // a method's result keeps of its self) keeps its root under
        // a write view until the call returns, as a write view in the
        // argument does (Core sentence 5): a later argument may not
        // view, read, or move it.
        for (v.loans) |l| if (l.kind == .write and !l.ext and !containsLoan(self.temps.items[@min(temps_start, self.temps.items.len)..], l)) try live.addTemp(self, l);
        // A generic body's `T` holds no loan here, but an instance's
        // may be a `?String` viewing a String.
        // A send arm stores its value, its first argument, alone.
        if (extends and i == first_value) try generic.requireNoView(self, notes.startOf(self, a), types.exprType(self, a), .list_extend);
        const stores_arg = cell != null and i >= first_value and (arm == null or i == 0);
        if (stores_arg) try generic.requireNoView(self, notes.startOf(self, a), types.exprType(self, av), if (std.mem.eql(u8, cell.?, "Chan")) .channel else if (std.mem.eql(u8, cell.?, "Signal")) .signal else .cell);
        if (stores_arg and v.loans.len > 0 and !types.rejected(self, av)) {
            const held = v.*;
            v.* = .{};
            if (origins.readsPlainValue(self, a)) continue;
            // A view of a `?String` stores the `?String` it reaches: what
            // it views, not the view.
            const loans = (try origins.carry(self, types.reachedType(self, types.exprType(self, av)), held)).loans;
            if (loans.len == 0) continue;
            try notes.errAt(self, a, "cannot store a view of `{s}` in a `{s}`: every handle to it could reach the view; a value stored in a Cell or Signal may not hold one{s}", .{ self.vars.items[loans[0].root].name, cell.?, staticParamHint(loans[0]) });
            continue;
        }
        if (!origins.keepsCallable(self, node, a)) continue;
        // `!dst.copy(src)` stores copies of the elements `src` views,
        // which carry what those elements carry, not `src`'s loan
        // on what holds them (Core sentence 7).
        if (params == null or params.?.stores(i)) {
            const adds = if (origins.copiedElem(self, callee)) |elem| try origins.carry(self, elem, v.*) else v.*;
            stored = try self.valueUnion(stored, adds);
            if (self.asks != null) arg_stored = try self.valueUnion(arg_stored, adds);
            if (generic.holdsGeneric(self, types.exprType(self, av))) stores_generic = true;
        }
        if (params == null or carry_all or params.?.resultCarries(i)) {
            if (origins.callsForGeneric(self, a)) called = try self.valueUnion(called, v.*) else carried = try self.valueUnion(carried, v.*);
        }
    }
    // What a function value's result, a type parameter's value, keeps of the
    // views the call is passed, each instance answers (`requireResult`, below).
    const by_value = (self.asks != null or again.unmet(self)) and value_ty != null and !self.api_call and callsValue(self, callee, field_call);
    if (by_value and self.asks == null) again.differs(self);
    if (self.asks) |asks| if (by_value) try asks.value_calls.append(self.gpa, notes.startOf(self, node));
    const unasked = self.asks != null and by_value and if (types.exprType(self, node)) |t| generic.genericOnly(self, t) and generic.holdsGeneric(self, t) else false;
    result = try self.valueUnion(result, if (unasked) called else try self.valueUnion(carried, called));
    from_args = try self.valueUnion(from_args, try self.valueUnion(carried, called));
    // A table's `update` and `retain` give views of their own entries
    // to the function value they are given (`Field.views_entries`).
    if (callee.isKind(.member) and !field_call and generic.viewsEntries(self, node, callee)) for (args) |a| {
        const t = types.exprType(self, lowering.argValue(a)) orelse continue;
        const ctx = self.sema;
        if (sema.calledFn(ctx, t) != null) try generic.requireCallable(self, notes.startOf(self, node), t, false);
    };
    // What the call keeps by its callee's `keeps`, for a conflict's note.
    if (params) |p| if (p.origins.stores & p.origins.viewed != 0) {
        const write_recv = if (recv_loan == .write) recv_root else null;
        if (p.keepsViewedSelf()) try notes.noteKept(self, callee, recv_value, "@", write_recv, arg_values);
        for (arg_values, 0..) |v, i| if (p.keepsViewed(i)) try notes.noteKept(self, callee, v, p.paramName(i) orelse "?", write_recv, arg_values);
    };

    if (recv_root) |id| if (recv_loan == .write) try checkWriteSelf(self, id, recv_path, reservation, callee);

    // The callee may store what its arguments view into anything it
    // can mutate: self, and whatever the write views passed
    // to it lead to (`!x`, a write view passed on or moved in, a
    // value holding one). A built-in element method (`!dst.fill(v)`,
    // `!dst.copy(src)`) stores elements, which hold a view only where
    // the element type does (`storesNothing`).
    const saved_api = self.api_call;
    defer self.api_call = saved_api;
    self.api_call = if (self.sema.dispatchOf(node)) |d| d.viaApi() else false;
    if ((stored.loans.len > 0 or stores_generic) and !origins.storesNothing(self, callee)) {
        // What self is given: in a second walk, no view of itself.
        const self_obj = if (callee.isKind(.member)) ir.Member.object(callee) else .nil;
        const self_place: ?Place = if (self.asks == null) null else if (recv_root) |id|
            .{ .root = id, .path = recv_path, .whole = recv_path == whole_path }
        else if (recv_mode == .value and self_obj.isKind(.write))
            resolvePlace(self, ir.get(self_obj, .operand))
        else
            null;
        const stored_elsewhere = if (self_place) |p| try generic.notItself(self, stored, arg_stored, p.root, p.path) else stored;
        // A read view of self is never written through (Core sentence 9:
        // what changes through one is a Cell, which holds no loan). A
        // write view of self holds what the call stores, whatever
        // its form: what its write view reaches, a place's var, or the
        // write loans its value carries (a write view a call returns,
        // each branch of a branching self, a value the call holds).
        if (recv_mode == .write and callee.isKind(.member)) {
            const obj = ir.Member.object(callee);
            // What self is, not the view of it.
            const self_ty = types.pointee(self, types.exprType(self, obj));
            if (types.mayCarryLoan(self, self_ty) or generic.genericType(self, self_ty)) {
                const pos = notes.startOf(self, obj);
                const viewed: Value = if (recv_root) |id| .{ .loans = try self.oneLoan(.{ .root = id, .path = recv_path, .kind = .write, .pos = pos }) } else recv_value;
                try storeThroughView(self, viewed, stored_elsewhere, pos, null);
            }
        }
        // Only a value that can write leads a store: a write view, or a
        // value holding a write view. A read view that carries the
        // write loans of what reached it (a parameter's own, a write
        // view's) writes nothing.
        if (callee.isKind(.member) and types.mayWrite(self, types.exprType(self, ir.Member.object(callee)))) {
            try origins.absorbThroughWrites(self, consumed_recv, stored_elsewhere, notes.startOf(self, callee), null, null);
        }
        // The loans of the function values the call is passed are
        // theirs, not views it is given (`heldStore`), but for those on
        // memory the body owns: what a function value gives may view
        // what it captured, so `prep(!ks, ?g)` with `g = |?t| t` gives
        // `prep` a view of `t` beside a write view of `ks`.
        var passed_fns: Value = .{};
        if (value_ty != null) for (args, arg_values) |a, v| {
            const t = types.exprType(self, lowering.argValue(a)) orelse continue;
            const ctx = self.sema;
            if (sema.calledFn(ctx, t) != null) {
                for (v.loans) |l| if (!types.ownsLoan(self, l, 0)) {
                    passed_fns = try self.valueUnion(passed_fns, .{ .loans = try self.oneLoan(l) });
                };
            }
        };
        for (args, arg_values) |a, v| {
            if (!types.mayWrite(self, types.exprType(self, lowering.argValue(a)))) continue;
            const saved_held = self.held_store;
            defer self.held_store = saved_held;
            self.held_store = if (value_ty) |t| .{ .callable = t, .pos = notes.startOf(self, node), .own = (try self.valueUnion(v, passed_fns)).loans, .asked = by_value } else null;
            try origins.absorbThroughWrites(self, v, stored, notes.startOf(self, a), null, null);
            // A function value given a write view of a value of the
            // body's that holds a type parameter's type beside views of
            // memory the body owns may put what those views reach in it
            // (`prep(!lvl)` pushing what `lvl.src` views into `lvl.ks`),
            // where the body tracks none (`swap(!lvl.ks, List())`): each
            // instance's must keep no view there, as for a view beside it
            // (`heldStore`).
            if (value_ty) |t| for (v.loans) |l| {
                if (l.kind != .write or !generic.holdsGeneric(self, types.pointee(self, self.vars.items[l.root].ty))) continue;
                if (types.viewsOwned(self, live.varValue(self, l.root))) try generic.requireCallable(self, notes.startOf(self, node), t, false);
            };
        }
    }

    // The views passed to the call end when it returns, unless its
    // result can carry them.
    // In a closure body, which is checked as the instance whose type
    // parameters are read views (`generic.holdsItem`), the same call
    // given a view of memory the enclosing body owns (a captured view of
    // a body local, `|?mk, ?t| mk(t)`) makes the same value of a type
    // parameter's type for the enclosing body, which holds it, returns
    // it or stores it where it tracks no view: each instance's must hold
    // none, as for the call outside a closure.
    // A result that holds a view of its own beside a value of a type
    // parameter's type (`Pr[K]` with `s: ?String`, `(K, ?String)`)
    // keeps the loans the view field needs, but a `K` read out of it
    // (`mk(?t).k`) carries none: the same holds of it, inside a closure
    // or out. Only a `K` the result makes, not one it views
    // (`sema.carriesUnownedParam`): a view type's `K` is what it views.
    // A static call of an API's method (`Maker.make(?m, ?t)`) is the
    // API's, below.
    if (value_ty) |t| if (!self.api_call) if (types.exprType(self, node)) |rty| {
        if ((self.func.in_closure or types.mayCarryLoan(self, rty)) and sema.carriesUnownedParam(self.sema, rty) and types.viewsOwnedOrWritten(self, carried))
            try generic.requireResult(self, notes.startOf(self, node), t, carried);
    };
    // A bound API method's result (`m.make(?t)` with `-> Item from s`)
    // is the same: what the method gives at each instance is its
    // implementation's, which may be a view of what it is passed
    // (`M.Item = ?String`).
    // Called as `Maker.make(?m, ?t)`, self is the first argument, and
    // every argument counts.
    if (self.api_call) if (types.exprType(self, node)) |rty| if (sema.carriesUnownedParam(self.sema, rty)) {
        var given = carried;
        if (self.sema.dispatchOf(node)) |d| if (d == .static and d.static.self_arg) for (arg_values) |v| {
            given = try self.valueUnion(given, v);
        };
        if (types.viewsOwnedOrWritten(self, given)) try generic.requireApiResult(self, notes.startOf(self, node), rty, given);
    };
    if (!types.mayCarryLoan(self, types.exprType(self, node))) {
        // A function value's result, held as a value of a type
        // parameter's type, given a view of memory the body owns or may
        // write (through a write view parameter): each instance's must
        // hold no view, the value's own or the argument's, so what the
        // value holds is not kept here.
        if (value_ty) |t| if (generic.genericType(self, types.exprType(self, node)) and types.viewsOwnedOrWritten(self, carried)) {
            try generic.requireResult(self, notes.startOf(self, node), t, carried);
            generic.taintGeneric(self, types.exprType(self, node), try self.valueUnion(carried, called));
            self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
            return .{};
        };
        generic.taintGeneric(self, types.exprType(self, node), if (field_call) from_args else result);
        // An arm of `task.select` views until the select returns, which
        // makes every arm before it waits (the arm's storage lives for
        // the select): the select ends them.
        if (arm == null) self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
        return .{};
    }
    // The result views only what could hold it (Core sentence 7). A
    // `?String`'s views end here but for those it keeps.
    const ty = types.exprType(self, node) orelse return result;
    const ctx = self.sema;
    if (sema.resultsOf(ctx, ty)) |tys| return callResults(self, node, temps_start, stored, result, tys);
    if (sema.holdsViewOnly(ctx, ty)) return keepViewTemps(self, temps_start, try origins.carryResult(self, ty, result));
    // A task, `f(x)&`, is its call, still running (`carryAs`).
    const kept = if (ir.Call.task(node) != .nil) try origins.running(self, node, ty, try origins.carry(self, ty, result), recv_value, arg_values) else try origins.carryResult(self, ty, result);
    if (origins.viewsOnlyRead(self, ty)) return endWriteViews(self, temps_start, stored, kept);
    return kept;
}

/// Whether a call of `callee` runs a function value, whose type alone says what
/// it keeps, not a function its declaration names, whose origins say so.
fn callsValue(self: *const Checker, callee: Sexp, field_call: bool) bool {
    if (field_call) return true;
    if (callee.isKind(.member)) return false;
    const id = self.sema.symbolOf(callee) orelse return true;
    return self.sema.symbols.items[id].kind != .function;
}

/// A call that gives several results, `-> (A, B)`: each carries the
/// loans its own type can hold of what the call passes on, as one
/// result does (`carryResult` of each), recorded for the targets that
/// take them (`results_of`). A write view an argument made ends as
/// the call returns when no result carries a loan on its place and the
/// call stored none (`stored`), as for one result; every other view
/// lasts to the statement's end (Core §2, "Several results"). The
/// results are views of one call, so no two may break sentence 5: a
/// write loan one carries and a loan another carries on the same place
/// are reported (the declaration rejects them first, `sema`'s
/// `checkResultViews`, but a function value's type may say less).
pub fn callResults(self: *Checker, node: Sexp, temps_start: usize, stored: Value, result: Value, tys: []const TypeId) Error!Value {
    const ctx = self.sema;
    const parts = try self.arena().alloc(Value, tys.len);
    var whole: Value = .{};
    var view_only = true;
    var read_only = true;
    for (tys, parts) |t, *part| {
        part.* = if (types.mayCarryLoan(self, t)) try origins.carryResult(self, t, result) else .{};
        whole = try self.valueUnion(whole, part.*);
        if (!types.mayCarryLoan(self, t) or sema.holdsViewOnly(ctx, t)) continue;
        view_only = false;
        if (!origins.viewsOnlyRead(self, t)) read_only = false;
    }
    for (parts, 0..) |a, i| for (a.loans) |l| {
        if (l.kind != .write) continue;
        for (parts, 0..) |b, k| if (k != i) for (b.loans) |m| if (m.root == l.root and self.paths.overlap(m.path, l.path)) {
            if (ctx.taskJoinOf(node) != null) {
                // Each value keeps what every task of the call was given.
                const args = ir.Call.args(node);
                const other = notes.spanText(self, args[k]);
                try notes.err(self, notes.startOf(self, args[k]), "`{s}` gives a view, `{s}`, beside the write view `{s}` gives, and what `task.all` gives keeps every view its tasks were given, so both would view `{s}`: wait for `{s}` on its own, `>t`", .{ other, try sema.formatTypeIn(ctx, self.arena(), tys[k]), notes.spanText(self, args[i]), self.vars.items[l.root].name, other });
            } else try notes.err(self, notes.startOf(self, node), "the results of this call would view `{s}` twice while one of them writes it: a write view is the only view of what it views while it lives", .{self.vars.items[l.root].name});
            self.results_of = .{ .node = node, .parts = parts };
            return whole;
        };
    };
    self.results_of = .{ .node = node, .parts = parts };
    if (view_only) return keepViewTemps(self, temps_start, whole);
    if (read_only) return endWriteViews(self, temps_start, stored, whole);
    // A write view no result carries, and the call did not store, has
    // had its last use as the call returns.
    var i = @min(temps_start, self.temps.items.len);
    while (i < self.temps.items.len) {
        const l = self.temps.items[i];
        if (l.kind == .write and !hasLoanOn(stored.loans, l.root) and !hasLoanOn(whole.loans, l.root)) _ = self.temps.orderedRemove(i) else i += 1;
    }
    return whole;
}

/// `q, r = f()`: the call's several results go into the statement's
/// hidden results var, which holds the loans of every result no
/// target has taken yet; each target then takes its own, left to
/// right, as the binding `x = e` it is (`walkSet` of `(set op x _
/// (result_part))`), so a target is bound only while no result still
/// pending views it. A result no target takes (`_`) stays in the var,
/// which the statement's end drops (`endTemps`), when its drop
/// runs a `drop` body; any other reads none of its views. This walks
/// the desugaring: the results statement temporaries, each taken by
/// its binding (docs/internals/INTERNALS.md, "Several results").
pub fn walkDestructure(self: *Checker, e: lowered.Expr) Error!void {
    const node = e.node;
    const value = ir.Destructure.value(node);
    const targets = ir.Destructure.targets(node).items();
    // A write-view local a target re-points never uses its old view
    // again, when the value does not read it and cannot leave early:
    // its loans end before the call makes a view anew, as for `w = e`.
    const ctx = self.sema;
    if (!leavesEarly(self, value)) for (targets) |t| {
        if (!t.isKind(.set) or !ctx.repoints(t)) continue;
        const name = types.text(self, ir.Set.target(t));
        if (readsName(self, value, name)) continue;
        if (self.find(ir.Set.target(t))) |id| try self.setFlow(id, .{ .status = self.flows.items[id].status, .at = self.flows.items[id].at });
    };
    const saved_results = self.results_of;
    defer self.results_of = saved_results;
    self.results_of = null;
    const temps_start = self.temps.items.len;
    // The value as the statement binds it to the results it holds.
    const steps = lowered.stepsIn(self, e);
    const value_e: lowered.Expr = for (steps) |step| switch (step) {
        .bind => |x| break lowered.exprFor(self, value, x.value),
        else => {},
    } else lowered.uncovered(self, value);
    // Each target's steps are a stretch of its targets' region's.
    const target_steps = lowered.stepsIn(self, .{ .node = node, .r = lowered.lastRegion(steps) });
    if (self_check) expectRole(self, value_e, .{ .sink = .binding });
    const whole = try walkConsumedE(self, value_e, .binding);
    if (!self.reachable) return;
    const call = resultsCall(value);
    const parts: []const Value = blk: {
        if (self.results_of) |r| if (sameNode(r.node, call) and r.parts.len == targets.len) break :blk r.parts;
        const all = try self.arena().alloc(Value, targets.len);
        @memset(all, whole);
        break :blk all;
    };
    // Which results the statement holds to its end: each a target
    // takes, until it takes it, and each `_` discards whose drop runs
    // a `drop` body, which could read what it views. Any other
    // discarded result uses none of its views (Core sentence 6), so
    // its loans end here, but for those another result keeps.
    const held = try self.arena().alloc(bool, targets.len);
    const tys: []const TypeId = if (types.exprType(self, value)) |t| sema.resultsOf(self.sema, t) orelse &.{} else &.{};
    var kept: Value = .{};
    for (targets, held, parts, 0..) |t, *h, part, k| {
        h.* = t.isKind(.set) or k >= tys.len or try generic.dropReads(self, null, tys[k], true);
        if (h.*) kept = try self.valueUnion(kept, part);
        if (!t.isKind(.set) and k < tys.len) try exits.checkUnnamed(self, t, tys[k], .result);
    }
    const pos = notes.startOf(self, node);
    const id = try self.addVar(.{ .name = "the call's results", .decl = pos, .ty = types.exprType(self, value), .kind = .hidden }, .{ .loans = kept.loans });
    // That var holds what the results carry from here, and each
    // target what it takes (Core sentence 6). What else the call
    // keeps viewed (`callResults`) stays.
    for (parts) |part| for (part.loans) |l| {
        var i = @min(temps_start, self.temps.items.len);
        while (i < self.temps.items.len) {
            if (self.temps.items[i].sameAs(l)) _ = self.temps.orderedRemove(i) else i += 1;
        }
    };
    try lowered.noteMade(self, lowered.hiddenOf(self, node, .results), id);
    const saved_part = self.part_value;
    defer self.part_value = saved_part;
    for (targets, 0..) |t, j| {
        if (!t.isKind(.set)) continue;
        // The result leaves the temporary for its binding, which keeps
        // the loans of those still pending and of those held to the
        // statement's end.
        var left: Value = .{};
        for (targets, parts, held, 0..) |o, part, h, k| {
            if (k == j or (k < j and o.isKind(.set)) or !h) continue;
            left = try self.valueUnion(left, part);
        }
        try self.setFlow(id, .{ .loans = left.loans });
        if (try pendingView(self, t, targets, parts, held, j)) continue;
        self.part_value = parts[j];
        try walkSet(self, t, lowered.targetSteps(self, target_steps, targets, j));
    }
}

/// The target of `set` (the `j`th of `targets`) names a binding that
/// a result still pending views: binding it would change or drop what
/// that result views (`s, rest = split(?s)`). Reported, true.
pub fn pendingView(self: *Checker, set: Sexp, targets: []const Sexp, parts: []const Value, held: []const bool, j: usize) Error!bool {
    const target = ir.Set.target(set);
    if (target != .src) return false;
    const ctx = self.sema;
    const sym = ctx.symbolOf(target) orelse return false;
    if (ctx.symbols.items[sym].decl_pos == target.src.pos) return false;
    const id = self.find(target) orelse return false;
    for (targets, parts, held, 0..) |o, part, h, k| {
        if (k == j or (k < j and o.isKind(.set)) or !h) continue;
        for (part.loans) |l| if (l.root == id and !l.ext) {
            if (o.isKind(.set)) {
                try notes.err(self, target.src.pos, "cannot bind `{s}` while `{s}` views it", .{ types.text(self, target), types.text(self, ir.Set.target(o)) });
            } else try notes.err(self, target.src.pos, "cannot bind `{s}` while the result `_` discards views it: that result's `drop` body runs at the statement's end", .{types.text(self, target)});
            return true;
        };
    }
    return false;
}

/// A value read in place, by value, before the operands after it run
/// (`reader`: a call argument, a method's self, the value a call
/// calls, a binary operator's left operand, an indexed value that is
/// no place), when the value shares storage the place it reads owns
/// (a List's buffer, a box, a shared handle, a struct holding one;
/// through a write view, what it reaches). Its consumer uses that
/// value only after the later operands run, so until then the place's
/// root holds a read loan, and a later operand cannot make a write view
/// of it or move it. A place reached through a view is stored where that
/// views, so what its root views is held too: a name that is a view
/// ends at its last use, which this read may be. Plain data is copied
/// whole when it is read.
pub fn holdRead(self: *Checker, operand: Sexp, reader: Reader) Error!void {
    const e = lowering.argValue(operand);
    const place = resolvePlace(self, e) orelse return holdBranchReads(self, e, reader);
    return holdPlace(self, e, place, reader);
}

/// `holdRead`'s hold of `e`, which is `place`: through a write view, of
/// what the view reaches, which for a slice is its elements.
fn holdPlace(self: *Checker, e: Sexp, place: Place, reader: Reader) Error!void {
    const ctx = self.sema;
    const v = self.vars.items[place.root];
    if (v.closure or !self.flowLive(place.root)) return;
    var ty = types.exprType(self, e) orelse return;
    var elems = false;
    while (true) switch (ctx.types.get(ty)) {
        .write_view => |inner| {
            ty = inner;
            elems = ctx.types.get(ty) == .slice;
        },
        .read_view => |inner| ty = inner,
        else => break,
    };
    if (!elems and !sema.readByAddress(ctx, ty)) return;
    if (v.ref != .read) try live.addTemp(self, .{ .root = place.root, .path = place.path, .kind = .read, .pos = notes.startOf(self, e), .held_read = reader });
    if ((elems or usedInPlace(self, ty, reader)) and throughView(self, e, place.root)) try holdLoans(self, live.varValue(self, place.root).loans, e, reader);
}

/// Whether place `e` of `root` is reached through a view or a handle: `root`
/// is a view, or a step of the path goes through one.
fn throughView(self: *const Checker, e: Sexp, root: VarId) bool {
    return self.vars.items[root].ref != .none or viewOnPath(self, e) != null;
}

/// The places a value that is no place reads in place: what a read
/// branching value (`a if c else b`, `o ?? d`, `e catch d`, `o?`) may
/// be (`sema.valueLeaves`), and a field or element of one, held as
/// `holdRead` holds a place. The value is copied where it runs, so a
/// place holding a Cell is held against any later view: one that
/// changes the Cell would leave the copy stale.
pub fn holdBranchReads(self: *Checker, e: Sexp, reader: Reader) Error!void {
    // A field or element that owns storage is read where the value
    // holding it is.
    if (isPartOfNoPlace(self, e)) {
        const ctx = self.sema;
        const ty = types.exprType(self, e) orelse return;
        if (!sema.readByAddress(ctx, ty)) return;
        return holdBranchReads(self, ir.get(e, .object), reader);
    }
    var leaves: std.ArrayList(Sexp) = .empty;
    try sema.valueLeaves(self.arena(), e, &leaves);
    for (leaves.items) |leaf| {
        if (isPartOfNoPlace(self, leaf)) try holdBranchReads(self, leaf, reader) else if (resolvePlace(self, leaf)) |p| try holdPlace(self, leaf, p, reader);
    }
}

/// What a method called on `obj`, a self that is no place, is
/// given a view of: the method runs on self where it is, so a view it
/// returns may view whatever self may be (Core sentence 7).
/// For each leaf of the value its fields and elements are read from
/// (`sema.valueLeaves`: each branch of `a if c else b`, `o ?? d`,
/// `e catch d`), a loan on the place a name holds, or on the
/// statement's temporary a made value is, which ends with the
/// statement (Core §3).
pub fn selfLeaves(self: *Checker, obj: Sexp, kind: LoanKind) Error!Value {
    var base = obj;
    while (isPartOfNoPlace(self, base)) base = ir.get(base, .object);
    // A value its statement keeps in a slot (`dropsTemp`), a copy of a
    // branching value's leaf included, is viewed there.
    const ctx = self.sema;
    if (ctx.dropsTemp(base)) {
        const pos = notes.startOf(self, base);
        if (liveTemp(self, base, tempOf(self, base))) |id| return .{ .loans = try self.oneLoan(.{ .root = id, .kind = .read, .pos = pos }) };
    }
    var leaves: std.ArrayList(Sexp) = .empty;
    try sema.valueLeaves(self.arena(), base, &leaves);
    var out: Value = .{};
    for (leaves.items) |leaf| {
        const pos = notes.startOf(self, leaf);
        if (resolvePlace(self, leaf)) |p| {
            if (!self.flowLive(p.root)) continue;
            out = try self.valueUnion(out, try viewOn(self, p.root, .{ .root = p.root, .path = p.path, .kind = kind, .pos = pos }));
            continue;
        }
        if (isPartOfNoPlace(self, leaf)) {
            out = try self.valueUnion(out, try selfLeaves(self, leaf, kind));
            continue;
        }
        // A name that is no var (a module's, a constant's) names no
        // storage of this function.
        if (leaf == .src) continue;
        // A made value: the temporary its statement holds, made here
        // if the value needs no drop.
        const held = liveTemp(self, leaf, tempOf(self, leaf));
        const loan: Loan = .{ .root = held orelse (try holdTemp(self, leaf, .{})).loans[0].root, .kind = .read, .pos = pos };
        out = try self.valueUnion(out, .{ .loans = try self.oneLoan(loan) });
    }
    return out;
}

/// `e`, a value read where it stands that is no place (`node`, without
/// its sigils: a method's self, a `for`'s source), walked. A part reached
/// through a view on its path (`first(?l).inn`, `head(mk()).m`, a
/// shared handle's target) is that view's place, which the reader
/// views where it is: so its value keeps what each such leaf's start
/// keeps, as `?first(?l).inn` does (`walkViewedPath`), and not only
/// what the part's own type can hold (`walkMember`). The walk is
/// `walkE`'s; the starts' values are noted on the way (`walkNotingStarts`).
pub fn walkThroughViews(self: *Checker, e: lowered.Expr, node: Sexp) Error!Value {
    var leaves: std.ArrayList(Sexp) = .empty;
    try sema.valueLeaves(self.arena(), node, &leaves);
    const steps = try startSteps(self, leaves.items, true);
    if (steps.len == 0) return walkE(self, e);
    const w = try walkNotingStarts(self, e, steps);
    return .{ .loans = try self.unionLoans(w.value.loans, w.starts) };
}

/// Adds what `v` views to the loans noted (`path_reads`) for each walk
/// that notes them at step `e`.
fn noteReached(self: *Checker, e: Sexp, v: Value) Error!void {
    var reads = self.path_reads;
    if (reads == null) return;
    const key = sema.decisionKeyOf(e) orelse return;
    while (reads) |r| : (reads = r.outer) {
        if (std.mem.findScalar(u64, r.steps, key) != null) r.loans = try self.unionLoans(r.loans, v.loans);
    }
}

/// `e`, a value `reader` uses after the operands after it run, walked
/// and held (`holdRead`): what the value reads in place, and, where it
/// reads through a view it makes (`?z` compared, `(?z if c else y)`,
/// `view(?z).s`), what that views.
pub fn walkRead(self: *Checker, e: lowered.Expr, reader: Reader) Error!struct { value: Value, held: usize } {
    const found = self.errors_found;
    const node = lowering.argValue(e.node);
    // Most operands are a name, a place, a literal, or a call: none makes a
    // view it reads through, but one `readsThrough` names, and what a name
    // that is a view reaches, `holdPlace` holds.
    const place = resolvePlace(self, node);
    const whole = place != null or !(node.isKind(.member) or node.isKind(.index) or sema.isBranchingForm(node));
    if (whole and (node == .src or !self.sema.readsThrough(node))) {
        const value = try walkE(self, e);
        const mark = self.temps.items.len;
        if (self.errors_found == found) if (place) |p| try holdPlace(self, node, p, reader);
        return .{ .value = value, .held = self.temps.items.len - mark };
    }
    var leaves: std.ArrayList(Sexp) = .empty;
    try sema.valueLeaves(self.arena(), node, &leaves);
    var steps: std.ArrayList(u64) = .empty;
    try steps.appendSlice(self.arena(), try startSteps(self, leaves.items, true));
    if (self.sema.readsThrough(node)) try steps.append(self.arena(), sema.decisionKeyOf(node).?);
    for (leaves.items) |leaf| if (self.sema.readsThrough(leaf)) try steps.append(self.arena(), sema.decisionKeyOf(leaf).?);
    const w = try walkNotingStarts(self, e, steps.items);
    const mark = self.temps.items.len;
    if (self.errors_found == found) {
        try holdRead(self, e.node, reader);
        if (if (types.exprType(self, node)) |ty| usedInPlace(self, ty, reader) or (reader == .base and basedInPlace(self, node, ty)) else true) try holdLoans(self, w.starts, node, reader);
    }
    return .{ .value = w.value, .held = self.temps.items.len - mark };
}

/// Whether `reader` uses the value a view of type `ty` reaches where that
/// is, after the operands after it: one read by address
/// (`sema.readByAddress`), but for an operand of a type parameter's type
/// with `Copy`, which is copied out of the view as it is read.
fn usedInPlace(self: *const Checker, ty: TypeId, reader: Reader) bool {
    const value = sema.unwrapViews(self.sema, ty);
    if (reader == .operand and sema.copies(self.sema, value) == .yes) return false;
    return sema.readByAddress(self.sema, value);
}

/// Whether an element is read from `node`, of type `ty`, where a view
/// reaches it: `node` is a view, or a path through one
/// (`view(?z).k[i]`). A value that branches and is plain data is copied
/// before the index runs (`lower.copiedBase`).
fn basedInPlace(self: *const Checker, node: Sexp, ty: TypeId) bool {
    return types.pointee(self, ty) != null or !sema.isBranchingForm(node);
}

/// What `loans` view is read in place at `e` by `reader`: each place is
/// held as `holdPlace` holds the place `e` is.
fn holdLoans(self: *Checker, loans: []const Loan, e: Sexp, reader: Reader) Error!void {
    for (loans) |l| if (!l.ext) try live.addTemp(self, .{ .root = l.root, .path = l.path, .kind = .read, .pos = notes.startOf(self, e), .held_read = reader });
}

/// For each of `leaves` that is a part of no place, the step of its
/// path whose object is no part: the value the path starts from, whose
/// loans `walkMember` notes there (`path_reads`). With `viewed`, only
/// the leaves reached through a view or a shared handle (`viewOnPath`).
fn startSteps(self: *Checker, leaves: []const Sexp, viewed: bool) Error![]const u64 {
    var steps: std.ArrayList(u64) = .empty;
    for (leaves) |leaf| if (isPartOfNoPlace(self, leaf) and (!viewed or viewOnPath(self, leaf) != null)) {
        var step = leaf;
        while (isPartOfNoPlace(self, ir.get(step, .object))) step = ir.get(step, .object);
        if (sema.decisionKeyOf(step)) |k| try steps.append(self.arena(), k);
    };
    return steps.items;
}

/// `walkE` of `e`, noting the loans of the value each path start of
/// `steps` (`startSteps`) gives on the way.
fn walkNotingStarts(self: *Checker, e: lowered.Expr, steps: []const u64) Error!struct { value: Value, starts: []const Loan } {
    const saved = self.path_reads;
    defer self.path_reads = saved;
    var reads: state.PathReads = .{ .steps = steps, .outer = saved };
    if (steps.len > 0) self.path_reads = &reads;
    const v = try walkE(self, e);
    return .{ .value = v, .starts = reads.loans };
}

/// Whether the method `call` runs on `obj` gives values alone, never a
/// view of self (`sema.givesValues`).
fn handsOutValues(self: *const Checker, call: Sexp, obj: Sexp) bool {
    return sema.givesValues(self.sema, call, types.exprType(self, obj));
}

/// Whether `e` is a field or element of a value that is no place.
pub fn isPartOfNoPlace(self: *Checker, e: Sexp) bool {
    if (!e.isKind(.member) and !e.isKind(.index)) return false;
    return resolvePlace(self, e) == null and !rig.isRangeIndex(e);
}

/// Walk `earlier`, then `later` while what `earlier` reads in place is
/// held (`holdRead`): the consumer of both, a binary operator or an
/// index of a value that is no place, uses `earlier` after `later`
/// runs. The hold ends there.
pub fn walkThenHeld(self: *Checker, earlier: lowered.Expr, reader: Reader, later: lowered.Expr) Error!Value {
    const first = try walkRead(self, earlier, reader);
    var held = first.held;
    const mark = self.temps.items.len - held;
    _ = try walkE(self, later);
    while (held > 0 and mark < self.temps.items.len and self.temps.items[mark].held_read == reader) : (held -= 1) {
        _ = self.temps.orderedRemove(mark);
    }
    return first.value;
}

/// `swap(!a, !b)` (`swap` true) / `old = swap(!place, v)`: the places
/// are given as write views for the call, and `v` moves in. The two places
/// may be different fields of one value (`swap(!t.left, !t.right)`),
/// two places, neither of which holds the other (Core sentence 5). A
/// swap with a value is `t = <place; place = v` (`takenValue`): its
/// result is no view of the place.
pub fn walkSwapCall(self: *Checker, call: lowered.Expr, args: []const Sexp, swap: bool) Error!Value {
    const start = self.temps.items.len;
    const first = try walkConsumedE(self, lowered.operand(self, call, first_arg), .argument);
    const viewed = self.temps.items.len;
    var saved: std.ArrayList(Loan) = .empty;
    defer saved.deinit(self.gpa);
    if (if (swap) notes.sameCollection(self, args[0], args[1]) else null) |e| {
        // Two elements of one collection: its own `swap` exchanges
        // them. Said once, here.
        try notes.err(self, notes.startOf(self, ir.Write.operand(args[1])), "cannot change `{s}` while a write view of it is still in use: to swap two elements of `{s}`, write `!{s}.swap({s}, {s})`", .{ e.base, e.base, e.base, e.i, e.j });
        try saved.appendSlice(self.gpa, self.temps.items[start..viewed]);
        self.temps.shrinkRetainingCapacity(start);
    }
    const second = try walkConsumedE(self, lowered.operand(self, call, first_arg + 1), .argument);
    try self.temps.appendSlice(self.gpa, saved.items);
    // What a swap with a value hands back views what the place's value viewed,
    // and each place now views what went in. A `swap`'s two views are
    // the ways in, not views stored.
    var result: Value = .{};
    const ty = types.exprType(self, args[1]);
    if (!swap and types.mayCarryLoan(self, ty)) result = try takenValue(self, args[0], ty, first) else if (!swap) generic.taintGeneric(self, ty, first);
    // A `swap` stores in each place the value the other held, which
    // carries what that held (`takenValue`).
    const views = if (swap) try self.unionLoans(first.loans, second.loans) else first.loans;
    const into_first = if (swap) try self.valueUnion(second, try takenValue(self, args[1], types.pointee(self, types.exprType(self, args[1])), second)) else second;
    try origins.absorbThroughViews(self, first, into_first, views, notes.startOf(self, args[1]), null, null);
    if (swap) try origins.absorbThroughViews(self, second, try self.valueUnion(first, try takenValue(self, args[0], types.pointee(self, types.exprType(self, args[0])), first)), views, notes.startOf(self, args[0]), null, null);
    self.temps.shrinkRetainingCapacity(start);
    return result;
}

/// What `swap(!p, v)` hands back, as `t = <p; p = v` takes it: the
/// value that was in `p`, which carries what `p`'s value held and no
/// loan on `p`, as `walkTake` gives `<p.f`. A place no var holds
/// (`!f().x`) is known only by the loans of its view.
pub fn takenValue(self: *Checker, view: Sexp, ty: ?TypeId, first: Value) Error!Value {
    const inner = if (view.isKind(.write)) ir.Write.operand(view) else view;
    const place = resolvePlace(self, inner) orelse return origins.carry(self, ty, first);
    return origins.carry(self, ty, live.varValue(self, place.root));
}

// -----------------------------------------------------------------------------
// Sentence 8: counted handles; closures (Core section 7)
// -----------------------------------------------------------------------------

/// The value of type `ty` that a clone or weak handle (`+x`, `~x`,
/// `|+x|`, `|~x|`) makes from var `id` or another value carrying `v`.
/// A new handle is independent of the view it was reached through
/// (a loop element, a `?*T` parameter), but reaches whatever the
/// shared value holds; a write view held there cannot be duplicated,
/// whoever made it.
pub fn newHandle(self: *Checker, pos: u32, what: []const u8, ty: ?TypeId, id: ?VarId, v: Value, weak: bool) Error!Value {
    if (!types.mayCarryLoan(self, ty)) {
        generic.taintGeneric(self, ty, v);
        return .{};
    }
    const out = heldThroughHandle(self, ty, id) orelse v;
    if (types.carriesWriteView(self, ty)) {
        try notes.err(self, pos, "cannot {s} `{s}`: it holds a write view, which cannot be duplicated", .{ if (weak) "take a weak handle to" else "clone", what });
        for (out.loans) |l| if (l.kind == .write) {
            try notes.noteLoan(self, l);
            break;
        };
        return .{};
    }
    // A clone of a type parameter's value carries what a store put in the
    // value cloned.
    if (self.asks != null) return origins.carry(self, ty, out);
    if (out.loans.len > 0) again.differs(self);
    return out;
}

/// What a shared value of handle type `ty` holds: nothing when its
/// type holds no view, the loans of the collection a loop element
/// `id` walks, or null to use the handle's own loans.
pub fn heldThroughHandle(self: *const Checker, ty: ?TypeId, id: ?VarId) ?Value {
    const t = types.pointee(self, ty) orelse return null;
    const boxed: TypeId = switch (types.typeData(self, t)) {
        .shared, .weak => |b| b,
        .optional => |o| switch (types.typeData(self, o)) {
            .shared, .weak => |b| b,
            else => return null,
        },
        else => return null,
    };
    if (!types.mayCarryLoan(self, boxed)) return .{};
    if (id) |i| if (self.vars.items[i].elem_of) |c| return .{ .loans = self.flows.items[c].loans };
    return null;
}

pub fn walkShare(self: *Checker, ex: lowered.Expr) Error!Value {
    const node = ex.node;
    const inner = ir.Share.operand(node);
    // `*|...| body`: an owned closure.
    if (inner.isKind(.lambda)) {
        self.lambda_ok = true;
        return walkLambda(self, lowered.operand(self, ex, 0), true);
    }
    // `*w` upgrading a weak handle it reads reads it, as a `?@`
    // method reads its self; one it takes is moved, as `*<x` moves
    // `x`. The new handle reaches what `w` reaches.
    const ctx = self.sema;
    if (ctx.upgradeOf(node)) |how| {
        const ie = lowered.operand(self, ex, 0);
        const v = if (how == .reads) try walkE(self, ie) else try walkConsumedE(self, ie, .allocation);
        return if (types.mayCarryLoan(self, types.exprType(self, node))) v else .{};
    }
    return walkConsumedE(self, lowered.operand(self, ex, 0), .allocation);
}

/// A closure literal; `owned` for `*|...| body`.
pub fn walkLambda(self: *Checker, le: lowered.Expr, owned: bool) Error!Value {
    const node = le.node;
    const params = ir.Lambda.params(node);
    const body = ir.Lambda.body(node);
    if (!self.lambda_ok) {
        try notes.errAt(self, node, "closures cannot escape their defining scope; bind the closure to a local (`f = |...| ...`) and call `f()`, or make it owned (`*|...| body`) to pass, store, or return it", .{});
    }
    self.lambda_ok = false;
    if (sema.decisionKeyOf(node)) |k| try self.interner.walked_bodies.put(self.interner.allocator, k, {});

    // Captures take effect on the enclosing scope, at construction.
    var value: Value = .{};
    var cap_values: std.ArrayList(Value) = .empty;
    const caps = sema.captureList(ir.Lambda.captures(node));
    for (caps, 0..) |cap, ci| {
        const cv = try applyCapture(self, cap, lowered.captureOf(self, le, ci, sema.captureValue(cap)));
        try cap_values.append(self.arena(), cv);
        if (owned) try generic.requireNoView(self, sema.captureNameNode(cap).?.src.pos, types.symType(self, sema.captureNameNode(cap).?), .closure);
        // An API object may hold a loan its type does not show: an
        // owned closure keeps one only where its braces name `Owned`.
        const ctx = self.sema;
        if (owned) if (types.symType(self, sema.captureNameNode(cap).?)) |ct| if (try sema.objectLoanReason(ctx, self.arena(), ct)) |why| {
            try notes.err(self, sema.captureNameNode(cap).?.src.pos, "an owned closure holds no view, and {s}", .{why});
            value = try self.valueUnion(value, cv);
            continue;
        };
        // An owned closure is a shared handle that may be stored
        // anywhere, including in a Cell or Signal: it holds no view.
        if (owned and cv.loans.len > 0) {
            const name = types.text(self, sema.captureNameNode(cap).?);
            const l = cv.loans[0];
            const mode = sema.captureModeOf(cap).?;
            if (mode == .cap_read or mode == .cap_write) {
                try notes.err(self, sema.captureNameNode(cap).?.src.pos, "an owned closure cannot capture a view of `{s}`: it can be stored anywhere, so it could outlive `{s}`; capture an owned value, or use a stack closure (`|...|`)", .{ name, name });
                value = try self.valueUnion(value, cv);
                continue;
            }
            try notes.err(self, sema.captureNameNode(cap).?.src.pos, "an owned closure cannot capture `{s}`, which holds a view{s}{s}{s}; capture an owned value, or use a stack closure (`|...|`){s}", .{
                name,
                if (l.ext) "" else " of `",
                if (l.ext) "" else self.vars.items[l.root].name,
                if (l.ext) "" else "`",
                staticParamHint(l),
            });
            try notes.noteLoan(self, l);
        }
        value = try self.valueUnion(value, cv);
    }
    // The body may store what one capture views into what a
    // captured write view leads to, as a call may with its
    // arguments: that value now holds those loans. Only a capture
    // that can write leads a store (as for a call's arguments).
    const self_views = self.closure_self_views.items.len;
    defer self.closure_self_views.shrinkRetainingCapacity(self_views);
    self.capturing = true;
    if (!owned and caps.len > 1) for (caps, cap_values.items) |cap, cv| {
        const pos = sema.captureNameNode(cap).?.src.pos;
        if (sema.captureModeOf(cap).? != .cap_write and !types.mayWrite(self, types.symType(self, sema.captureNameNode(cap).?))) continue;
        try origins.absorbThroughWrites(self, cv, value, pos, null, null);
    };
    self.capturing = false;

    // The body is checked as its own function; it cannot affect the
    // enclosing state.
    const snap = try self.here();
    const saved_func = self.func;
    const saved_loop = self.loop;
    const fn_ty = types.exprType(self, node);
    const ret_ty: ?TypeId = if (fn_ty) |t| switch (types.typeData(self, t)) {
        .function => |f| f.returns,
        else => null,
    } else null;
    const returns_value = ret_ty != null and !types.isVoid(self, ret_ty);
    self.func = .{
        .in_closure = true,
        .ret_may_view = returns_value and types.mayCarryLoan(self, ret_ty),
        .ret_ty = if (returns_value) ret_ty else null,
        .closure_base = @intCast(self.vars.items.len),
        .origins = try origins.typeOrigins(self, fn_ty),
        .written_reqs_start = @intCast(self.written_reqs.items.len),
    };
    self.loop = null;
    self.reachable = true;
    const saved_lir = self.lir_body;
    defer self.lir_body = saved_lir;
    self.lir_body = try lowered.enter(self, node);
    try self.pushScopeFor(.closure, body);
    for (caps, cap_values.items) |cap, cv| {
        const name = sema.captureNameNode(cap).?;
        const ty = types.symType(self, name);
        // A capture the type checker rejected holds nothing.
        const resource = !types.isPoisonType(self, ty) and switch (sema.captureModeOf(cap).?) {
            .cap_clone => !types.copies(self, ty),
            .cap_weak, .cap_move, .cap_read, .cap_write => true,
        };
        // A closure its callee calls at most once (`f: once ?fun()`)
        // takes what it owns of its captures, as a function takes a
        // parameter given by value.
        const once = if (self.sema.symbolOf(name)) |sym| self.sema.isOnceCapture(sym) else false;
        _ = try self.addVar(.{
            .name = types.text(self, name),
            .decl = name.src.pos,
            .sym = self.bindingOf(name),
            .ty = ty,
            .kind = if (once) .local else .capture,
            .ref = types.refOfType(self, ty),
            .capture_resource = resource and !once,
        }, .{ .loans = cv.loans });
    }
    try bindParams(self, params);
    const result = try walkBody(self, returns_value);
    try self.popScopeWith(result.loans);
    try generic.requireWritten(self);
    try origins.checkOrigins(self, .nil, params);
    self.func = saved_func;
    self.loop = saved_loop;
    try self.rewind(snap);
    return if (owned) .{} else value;
}

pub fn applyCapture(self: *Checker, cap: Sexp, value: lowered.Expr) Error!Value {
    // A field path is viewed, copied, taken, or held weakly as its
    // sigil does it in an expression.
    if (sema.captureValue(cap) != .nil) return walkE(self, value);
    const mode = sema.captureModeOf(cap).?;
    const node = sema.captureNameNode(cap).?;
    const pos = node.src.pos;
    const name = types.text(self, node);
    // The name declares the capture; the binding it captures is the
    // capture's origin. Unresolved or nested captures are diagnosed by
    // ctx.
    const cap_sym = self.sema.symbolOf(node) orelse return .{};
    const id = self.varOf(self.sema.symbols.items[cap_sym].origin) orelse return .{};
    const v = self.vars.items[id];
    if (v.closure) {
        if (mode == .cap_read) return viewClosure(self, id, pos);
        // Reported by the type checker.
        if (types.isPoisonType(self, types.symType(self, node))) return .{};
        try notes.err(self, pos, "cannot capture closure `{s}`; closures cannot be copied. Capture a read view of it with `|?{s}|`", .{ name, name });
        return .{};
    }
    if (mode == .cap_move) {
        if (!self.sema.isOnceCapture(cap_sym) and try origins.givesWriter(self, v.ty)) {
            try notes.err(self, pos, "`{s}` is a task that gives a write view, and only a closure called once, as `time.within` calls its own, may take it: wait for it first, `w = >{s}`, and capture `!w`", .{ name, name });
            return .{};
        }
        return moveVar(self, id, pos, .capture);
    }
    // `|?x|` / `|!x|` view `x` for as long as the closure lives.
    if (mode == .cap_read or mode == .cap_write) return (try viewVar(self, id, whole_path, if (mode == .cap_read) .read else .write, pos)) orelse .{};
    if (!try rules.checkCapturable(self, id, pos)) return .{};
    if (self.findLoan(id, whole_path, .write, null)) |l| {
        try notes.errLoan(self, pos, l, "cannot capture `{s}` while {s} is still in use", .{ name, try notes.viewOfText(self, l, whole_path) });
        return .{};
    }
    // `|+x|` through a view captures a copy or a clone of what the
    // view sees, which keeps what that holds, not the view's loan
    // on it (Core §7, sentence 7).
    const ty = types.symType(self, node);
    const through = types.refOfType(self, v.ty) != .none and types.refOfType(self, ty) == .none;
    const held = if (through) try origins.carry(self, ty, live.varValue(self, id)) else live.varValue(self, id);
    return newHandle(self, pos, name, ty, id, held, mode == .cap_weak);
}

// -----------------------------------------------------------------------------
// Sentence 9: shared storage and cells
// -----------------------------------------------------------------------------

/// `value` stored into `target`, an element of the List a Cell holds
/// (`inCellList`): every handle to the Cell reaches it, so it holds no
/// view.
pub fn storeInCellList(self: *Checker, target: Sexp, value: Value) Error!void {
    const pos = notes.startOf(self, target);
    try generic.requireNoView(self, pos, types.exprType(self, target), .cell);
    const loans = (try origins.carry(self, types.exprType(self, target), value)).loans;
    if (loans.len > 0) try notes.err(self, pos, "cannot store a view of `{s}` in a `Cell`: every handle to it could reach the view; a value stored in a Cell or Signal may not hold one{s}", .{ self.vars.items[loans[0].root].name, staticParamHint(loans[0]) });
}

/// Whether place `target` is, or is a field of, an element of the List
/// a Cell holds (`c[i] = v`, `c[i].f = v`).
pub fn inCellList(self: *const Checker, target: Sexp) bool {
    const ctx = self.sema;
    var e = target;
    while (e.isKind(.member) or e.isKind(.index)) : (e = ir.get(e, .object)) {
        if (!e.isKind(.index)) continue;
        const ty = types.exprType(self, ir.Index.object(e)) orelse continue;
        switch (ctx.types.get(sema.unwrapReadAccess(ctx, ty))) {
            .parameterized_nominal => |pn| if (pn.sym == ctx.builtins.cell) return true,
            else => {},
        }
    }
    return false;
}

// -----------------------------------------------------------------------------
// Sentence 10: `e!` and `e?` propagate
// -----------------------------------------------------------------------------

/// `e!` / `e?`: on failure or `none`, control leaves for the caller.
pub fn walkPropagate(self: *Checker, ex: lowered.Expr) Error!Value {
    const node = ex.node;
    const t = takeTail(self, node);
    const ty = types.exprType(self, node);
    // `m?` copies out the value inside `m`, which matters only where that
    // value owns or holds a write view (`checkNoImplicitCopy`).
    const copies = node.isKind(.propagate_none) and types.owningKind(self, ty) == null and !types.carriesWriteView(self, ty);
    const v = try walkTailPartE(self, lowered.operand(self, ex, 0), if (copies) null else passedOn(t, .propagated));
    if (self.reachable and !self.unrun) {
        const at = self.point;
        defer self.point = at;
        live.atFailure(self, ex);
        // What `e?` passes on is no error, so one it drops is lost unseen.
        if (node.isKind(.propagate_none)) try exits.checkGivenUp(self, node, "?") else try exits.checkPassedOn(self, node);
        _ = try exits.exitTo(self, .{ .exit = .{ .propagate = self.sema.exitFails(node) } });
    }
    return v;
}

/// `(catch expr name? handler)`: the handler runs when `expr` fails.
pub fn walkCatch(self: *Checker, ex: lowered.Expr) Error!Value {
    const node = ex.node;
    const t = takeTail(self, node);
    const from = self.temps.items.len;
    const v1 = try walkPayloadHolder(self, node, lowered.operand(self, ex, 0), t);
    const carried = Carried.of(self, v1, from);
    const handler = ir.Catch.handler(node);
    const base = try beforeParts(self, &.{handler});
    // The handler runs once the value failed: an error views nothing,
    // so the views the value carried have ended there.
    endCarried(self, carried);
    try self.pushScopeFor(.block, handler);
    const name = ir.Catch.name(node);
    if (name != .nil) {
        _ = try self.addVar(.{ .name = types.text(self, name), .decl = name.src.pos, .sym = self.bindingOf(name), .ty = types.symType(self, name) }, .{});
    }
    var v2 = try walkTailPartE(self, lowered.exprIn(self, handler, lowered.argRegion(self, ex, 1) orelse lowered.uncovered(self, handler)), t);
    try self.endPart(base.vars);
    v2 = try self.leaveScope(v2);
    const s = try self.leave(base, live.ptOf(self, ex));
    try self.apply(try self.join(stateAt(base), s));
    return self.valueUnion(v1, v2);
}

/// The views a value carried, as the statement's temporaries that
/// walking it added: `temps[from..to]`, of which those the value holds.
/// Equal loans elsewhere in `temps` belong to other parts of the
/// statement, which still hold them.
pub const Carried = struct {
    loans: []const Loan = &.{},
    from: usize = 0,
    to: usize = 0,

    /// What `v`, walked from `temps[from..]` to now, carried.
    pub fn of(self: *const Checker, v: Value, from: usize) Carried {
        const to = self.temps.items.len;
        return .{ .loans = v.loans, .from = @min(from, to), .to = to };
    }
};

/// End the temporaries `c` names that its value held: on a path where
/// the value holds nothing (Core §4, `a ?? b` and `a catch b`). Only
/// those: an equal view another part of the statement holds stays in
/// use, and so does a view of `c`'s part that its value did not hold.
/// Without that last one no program was found that goes wrong: every
/// call of the part has returned, and what outlives it with views of
/// its own (a temporary with a task or a `drop` body, a holder a call
/// stored one in) is a var, whose loans are not in `temps`. It is the
/// rule's word, and a test holds it (concurrency-gives, "gives a value
/// that holds a read view, beside a place its task wrote").
fn endCarried(self: *Checker, c: Carried) void {
    const to = @min(c.to, self.temps.items.len);
    if (c.loans.len == 0 or c.from >= to) return;
    var n = c.from;
    for (self.temps.items[c.from..], c.from..) |l, i| {
        if (i < to and containsLoan(c.loans, l)) continue;
        self.temps.items[n] = l;
        n += 1;
    }
    self.temps.shrinkRetainingCapacity(n);
}

/// `a ?? b`: `b` runs only when `a` is `none`. It may be a jump, which
/// leaves the rest of the code reachable through the other path.
pub fn walkNullish(self: *Checker, ex: lowered.Expr) Error!Value {
    const node = ex.node;
    const t = takeTail(self, node);
    const from = self.temps.items.len;
    const v1 = try walkPayloadHolder(self, node, lowered.operand(self, ex, 0), t);
    return self.valueUnion(v1, try walkMayRun(self, lowered.operand(self, ex, 1), t, ex, Carried.of(self, v1, from)));
}

// -----------------------------------------------------------------------------
// Return
// -----------------------------------------------------------------------------

pub fn walkReturn(self: *Checker, e: lowered.Expr) Error!void {
    const node = e.node;
    const value = ir.Return.value(node);
    const value_e = lowered.stepValue(self, lowered.stepsIn(self, e), value);
    var result: Value = .{};
    // `return a, b`: each part leaves the function as `return x`
    // does, left to right.
    if (value.isKind(.results)) {
        try exits.checkMadeBefore(self, ir.Results.values(value));
        const tys: []const TypeId = if (self.func.ret_ty) |r| sema.resultsOf(self.sema, r) orelse &.{} else &.{};
        for (0..lowered.operandCount(value_e)) |i| {
            const ty: ?TypeId = if (i < tys.len) tys[i] else null;
            result = try self.valueUnion(result, try walkReturnValueE(self, lowered.operand(self, value_e, i), ty));
        }
    } else if (value != .nil) result = try walkReturnValueE(self, value_e, null);
    live.atJump(self, lowered.stepsIn(self, e));
    try exits.checkGivenUp(self, node, "return");
    _ = try exits.exitTo(self, .{ .exit = .{ .@"return" = self.sema.exitFails(node) }, .result = result.loans });
    self.reachable = false;
}

/// A value leaving the function: a bare local moves out; anything
/// else must not copy an owning value; views must come from
/// view parameters.
/// `part`, for a part of `return a, b`, is the type of the result it
/// gives, by which its loans are judged (Core sentence 7, per result).
/// Gives the loans the result keeps.
pub fn walkReturnValueE(self: *Checker, e: lowered.Expr, part: ?TypeId) Error!Value {
    const expr = e.node;
    var value: Value = .{};
    if (expr == .src and (types.erasesCopy(self, expr) or bareView(self, expr) != null)) {
        // A read view erased to an API object of a copy, a local of
        // this block (`walk`), and a name viewed where it stands
        // (`ViewCheck.unmarkedView`), which does not move.
        value = try walkE(self, e);
    } else if (expr == .src) {
        try rules.checkNoImplicitCopy(self, expr, .ret, true);
        if (self.find(expr)) |id| {
            const v = self.vars.items[id];
            if (v.closure) {
                value = try walkName(self, expr, false);
            } else if (!v.capture_resource and leavesAsWriteView(self, v, expr, part orelse self.func.ret_ty)) {
                value = try moveWriteView(self, id, expr.src.pos);
            } else if (v.loop_view) {
                if (try rules.checkLive(self, id, expr.src.pos)) value = live.varValue(self, id);
            } else if (!v.capture_resource) {
                if (returnMoves(self, v)) {
                    value = try moveVar(self, id, expr.src.pos, .move);
                } else if (try rules.checkLive(self, id, expr.src.pos)) {
                    value = live.varValue(self, id);
                }
            }
        }
    } else if (sema.yieldsValue(self.source, expr)) {
        try rules.checkNoImplicitCopy(self, expr, .ret, true);
        setTail(self, expr, .ret);
        value = try walkE(self, e);
    } else {
        _ = try walkE(self, e);
        return .{};
    }
    const ret = part orelse self.func.ret_ty;
    const may_view = if (part) |t| types.mayCarryLoan(self, t) else self.func.ret_may_view;
    var kept: Value = .{};
    if (may_view and self.reachable) {
        // A result keeps only the loans its own type could hold.
        kept = if (part) |t| try origins.carry(self, t, value) else value;
        try rules.checkEscape(self, kept);
        _ = try origins.checkRunning(self, kept, notes.startOf(self, expr));
        origins.recordResult(self, kept, expr);
    } else if (self.reachable and generic.genericType(self, ret)) {
        kept = value;
        origins.recordResult(self, value, expr);
    }
    // A result that holds a value of a type parameter's type may carry,
    // in an instance, whatever reached one (`taintGeneric`).
    if (self.reachable and generic.holdsGeneric(self, ret) and self.func.generic_returned_at == null) self.func.generic_returned_at = notes.startOf(self, expr);
    return kept;
}

/// A bare name that leaves the function moves out: a match payload
/// out of its scrutinee, and an owning value out of its binding, so
/// deferred code at that exit sees it moved. A payload that is a read
/// view copies (Core sentence 1), as it does as the tail value.
pub fn returnMoves(self: *const Checker, v: Var) bool {
    if (v.payload_view) return v.ref != .read or types.owningKind(self, v.ty) != null;
    return types.owningKind(self, v.ty) != null;
}

/// Whether `v`, named at `node` where its value leaves for good (a
/// result of type `sink`, or the value of the block that declares
/// it), hands out the write view it holds: then the view leaves, as
/// `<v` would (Core sentence 1). A result that copies the value the
/// view sees (`w: !Int` returned as an `Int`) only reads it. A match
/// payload leaves as `returnMoves` says.
pub fn leavesAsWriteView(self: *const Checker, v: Var, node: Sexp, sink: ?TypeId) bool {
    if (v.closure or v.payload_view) return false;
    if (v.ref != .write and !types.carriesWriteView(self, v.ty)) return false;
    if (sink) |t| if (!types.carriesWriteView(self, t)) return false;
    const ctx = self.sema;
    return !ctx.readsThrough(node);
}

/// Move out the write view var `id` holds, where it leaves
/// (`leavesAsWriteView`): no loan on it may be in force (a closure or
/// a task it was given to), and nothing that runs after, a `defer`, a
/// task waited for at the scope's end, or a `drop` body, may use it.
/// What it views stays viewed while the value it leaves in is formed
/// (`holdMoved`).
pub fn moveWriteView(self: *Checker, id: VarId, pos: u32) Error!Value {
    if (!try rules.checkLive(self, id, pos)) return .{};
    const value = live.varValue(self, id);
    if (try rules.conflicts(self, id, whole_path, .{ .consume = "move" }, pos)) return .{};
    try self.markInvalid(id, .moved, pos);
    try holdMoved(self, value);
    return value;
}

// -----------------------------------------------------------------------------
// Branches
// -----------------------------------------------------------------------------

pub fn walkIf(self: *Checker, e: lowered.Expr) Error!Value {
    const node = e.node;
    const t = takeTail(self, node);
    const cond = ir.If.cond(node);
    const lir_if = lowered.controlAs(self, e, .@"if");
    if (rig.isAsPart(cond) or rig.isConditionJoin(cond)) return walkIfBinding(self, node, lir_if, t);
    const then_b = ir.If.then(node);
    const else_b = ir.If.@"else"(node);
    // The condition is a header, its own statement.
    _ = try walkStmtValueE(self, lowered.exprFor(self, cond, lir_if.cond), null);
    const base = try beforeParts(self, &.{ then_b, else_b });
    const past = live.ctlOf(node).exit;
    const then_runs = try again.compiled(self, notes.startOf(self, then_b));
    if (!then_runs) self.reachable = false;
    const v1 = if (!then_runs) Value{} else try walkTailPartE(self, branchOf(self, then_b, lir_if, true), t);
    const s1 = try self.leave(base, past);
    const else_runs = try again.elseCompiled(self, cond);
    if (!else_runs) self.reachable = false;
    const v2 = if (else_b == .nil or !else_runs) Value{} else try walkTailPartE(self, branchOf(self, else_b, lir_if, false), t);
    const s2 = try self.leave(base, past);
    try self.apply(try self.join(s1, s2));
    return self.valueUnion(v1, v2);
}

/// Branch `b` of an `if` (`then` or else), from the region LIR made
/// for it.
fn branchOf(self: *const Checker, b: Sexp, i: lir.Expr.If, then: bool) lowered.Expr {
    return lowered.exprIn(self, b, if (then) i.then else i.@"else" orelse lowered.uncovered(self, b));
}

/// `if a as x` and `if a as x and ...`: the parts run in order, each
/// binding in a scope over the rest and the then-branch. The `else`
/// runs when a part fails, so it starts from the join of the states
/// after each part, with their bindings gone.
pub fn walkIfBinding(self: *Checker, node: Sexp, lir_if: lir.Expr.If, t: ?Tail) Error!Value {
    const then_b = ir.If.then(node);
    const else_b = ir.If.@"else"(node);
    const base = try beforeParts(self, &.{ then_b, else_b });
    const depth = self.scopes.items.len;
    // A failing part goes on to the `else`, or past the `if`.
    const cond = ir.If.cond(node);
    const cond_e = lowered.exprFor(self, cond, lir_if.cond);
    const past = live.ctlOf(node).exit;
    const fails = try walkConditionParts(self, cond_e, then_b, .{ .to = base, .resume_at = if (lir_if.@"else") |r| live.inOf(r) else past }, self.loop);
    var v1 = try walkTailPartE(self, branchOf(self, then_b, lir_if, true), t);
    try self.endPart(base.vars);
    while (self.scopes.items.len > depth) v1 = try self.leaveScope(v1);
    const s1 = try self.leave(base, past);
    try self.apply(try joinAll(self, fails));
    const v2 = if (else_b != .nil) try walkTailPartE(self, branchOf(self, else_b, lir_if, false), t) else Value{};
    const s2 = try self.leave(base, past);
    try self.apply(try self.join(s1, s2));
    return self.valueUnion(v1, v2);
}

/// The parts of a binding condition, in order. Each `as` moves the
/// value inside its optional into a binding, in a new scope over
/// `body`, which the caller pops. The binding holds what the value
/// views; the loans taken to compute it end there, so the path
/// where there is no value is free to use them. A part that fails
/// takes the exit `fail`, inside `loop`, with the effects of the
/// parts before it and its own, and none of the later ones': the
/// states it leaves with, one per part, which the caller joins
/// (`joinAll`) once back at `fail.to`.
pub fn walkConditionParts(self: *Checker, cond: lowered.Expr, body: Sexp, fail: ExitTo, loop: ?*LoopCtx) Error![]const State {
    const Parts = struct {
        c: *Checker,
        body: Sexp,
        fail: ExitTo,
        loop: ?*LoopCtx,
        fails: *std.ArrayList(State),
        /// The parts of `e`, as `rig.eachGuardPart` lists them.
        fn each(v: @This(), e: lowered.Expr) Error!void {
            if (rig.isConditionJoin(e.node)) {
                try v.each(lowered.operand(v.c, e, 0));
                try v.each(lowered.operand(v.c, e, 1));
                return;
            }
            const before: u32 = @intCast(v.c.vars.items.len);
            try walkConditionPart(v.c, e, v.body);
            if (v.fail.to) |to| try exits.checkUnbound(v.c, to.vars, before, e.node);
            const saved = v.c.loop;
            defer v.c.loop = saved;
            v.c.loop = v.loop;
            try v.fails.append(v.c.arena(), try exits.exitTo(v.c, v.fail));
        }
    };
    var fails: std.ArrayList(State) = .empty;
    try (Parts{ .c = self, .body = body, .fail = fail, .loop = loop, .fails = &fails }).each(cond);
    return fails.items;
}

/// The join of `states`, all relative to the current point.
pub fn joinAll(self: *Checker, states: []const State) Error!State {
    var out: State = .{ .reachable = false };
    for (states) |s| out = try self.join(out, s);
    return out;
}

/// One part of a condition (`rig.eachGuardPart`).
pub fn walkConditionPart(self: *Checker, ce: lowered.Expr, body: Sexp) Error!void {
    const cond = ce.node;
    // Each part is a header, its own statement: its temporaries end
    // with it, after the binding takes what it binds.
    if (cond.isKind(.as_results)) return walkResultsBinding(self, ce, body);
    if (cond.isKind(.as_match)) return walkAsMatch(self, ce, body);
    if (!cond.isKind(.as)) {
        _ = try walkStmtValueE(self, ce, null);
        return;
    }
    // A bare place is bound as `if ?p as x` binds it, and a part of a
    // made value in a hidden var the `if` holds, in a scope the
    // caller ends with the body's (docs/internals/INTERNALS.md, "Header
    // subjects").
    const header = self.sema.headerOf(cond);
    const saved_held = self.held;
    defer self.held = saved_held;
    const value = lowered.operand(self, ce, 0);
    if (header == .held) try holdBase(self, cond, value);
    const temps_start = self.temps.items.len;
    const vars_mark: VarId = @intCast(self.vars.items.len);
    const bound = if (header != null) try walkView(self, value, .read) else try walkConsumedE(self, value, .binding);
    self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
    try self.pushScopeFor(.block, body);
    const name = ir.As.name(cond);
    try bindNew(self, name, false, .nil, bound);
    if (header == null) try checkUnnamedBinding(self, name);
    // The binding holds the value from the part's own point on.
    if (live.ptOf(self, ce)) |p| self.point = p;
    try endTemps(self, try lowered.endsAt(self, value, vars_mark, .header));
}

/// Walk `part` of `e`, which runs on some paths through `e` only: the
/// right side of `and`, `or`, and `??`. What follows starts from the
/// join of the state before it with the state after it. The value
/// before it, which carried `ended`, holds nothing where it runs: a
/// `none`, or a `Bool`.
pub fn walkMayRun(self: *Checker, part: lowered.Expr, t: ?Tail, e: lowered.Expr, ended: Carried) Error!Value {
    const base = try beforeParts(self, &.{part.node});
    endCarried(self, ended);
    const v = try walkTailPartE(self, part, t);
    const s = try self.leave(base, live.ptOf(self, e));
    try self.apply(try self.join(stateAt(base), s));
    return v;
}

/// Hold the value the header `node` makes of which its subject is a
/// part (`SemContext.heldBaseOf`) in a hidden var of a scope opened
/// for the construct: `var _h = <base`, whose part the construct
/// views, the root of the path its subject `subject` reads. The caller
/// pops the scope where the construct ends.
pub fn holdBase(self: *Checker, node: Sexp, subject: lowered.Expr) Error!void {
    const ctx = self.sema;
    const base = ctx.heldBaseOf(node) orelse return;
    const v = try walkConsumedE(self, lowered.baseOf(self, subject, base), .binding);
    try self.pushScopeFor(.block, node);
    const id = try self.addVar(.{ .name = notes.spanText(self, base), .decl = notes.startOf(self, base), .ty = types.exprType(self, base), .kind = .hidden }, .{ .loans = v.loans });
    self.held = .{ .base = base, .id = id };
}

/// Whether place `e` is a path from the value a header holds.
pub fn heldPath(self: *const Checker, e: Sexp) bool {
    const h = self.held orelse return false;
    const base = sema.pathRoot(e);
    return base == .list and base.list.ptr == h.base.list.ptr;
}

pub const Scrutinee = struct {
    root: ?VarId = null,
    via: Via = .owned,
    /// The matched field (`h.s`) when it is not a whole binding.
    path: []const u8 = "",
    /// The place of `root` the subject is (`resolvePlace`), which its
    /// bindings view.
    place: PathId = whole_path,
    /// The subject as written, when no var holds the value it reads
    /// (`Var.matched`); empty when the match takes it.
    shown: []const u8 = "",
    /// The place a match that reads it names, as written: `<` on it
    /// would give the bindings their fields (`Var.read_subject`).
    read_place: []const u8 = "",
    /// The loans of the rest a pattern binds (`[_, ..rest]`) of an array
    /// in a place: a slice of it, as `?a[1..]` is, though the array is
    /// plain data the match copies.
    rest: []const Loan = &.{},
    /// A match whose bindings write (`match !w`, or a subject that is a
    /// write view): a field is a place there, never copied out.
    write: bool = false,
    /// The subject carries `?` or `!` (`match ?e`, `match !e`).
    marked: bool = false,
    /// The match drops the subject: a value made there or taken with `<`,
    /// and no view.
    takes: bool = false,
};

/// Whether a `match` reads the value its subject `e` gives where
/// another value holds it (`Hands`): storage, a view, a branching
/// value that may be a name's, or a view a call returns. A value
/// made there is the match's own.
pub fn readsInPlace(self: *const Checker, e: Sexp) bool {
    return switch (types.hands(self, e).kind) {
        .place, .part_of_made, .view, .branches => true,
        .made => if (types.exprType(self, e)) |t| types.typeData(self, t) == .read_view or types.typeData(self, t) == .write_view else false,
        .jump, .none => false,
    };
}

pub fn walkMatch(self: *Checker, me: lowered.Expr) Error!Value {
    const match = me.node;
    const tail_ctx = takeTail(self, match);
    const scrut = ir.Match.subject(match);
    const saved_arm = self.arm;
    defer self.arm = saved_arm;
    // A bare place is matched as `match ?p`; a part of a made value
    // in a hidden var the match holds (docs/internals/INTERNALS.md, "Header
    // subjects").
    const saved_held = self.held;
    defer self.held = saved_held;
    const ctrl = lowered.controlAs(self, me, .match);
    const scrut_e = lowered.exprFor(self, scrut, ctrl.subject);
    const subject = try walkSubject(self, match, scrut_e);
    const info, const scrut_value, const header_temps = .{ subject.info, subject.value, subject.header_temps };
    var outlived = false;
    // The match reads its subject again after a guard runs, to test
    // the next arm's pattern: what the subject views stays viewed while
    // the arm is chosen, through every guard. (An arm's bindings hold
    // their own loans on it.)
    var held: std.ArrayList(Loan) = .empty;
    for (subject.read) |l| if (std.mem.findScalar(VarId, header_temps, l.root) == null) try held.append(self.arena(), l);
    const hold = try self.addVar(.{ .name = "", .decl = notes.startOf(self, scrut), .kind = .hidden }, .{ .loans = held.items });

    const base = try self.here();
    // The state an arm starts from: the entry state joined with what
    // each failed guard before it left.
    var start = stateAt(base);
    var acc: ?State = null;
    var value: Value = .{};
    var catch_all = false;
    const arms = ir.Match.arms(match);
    const past = live.ctlOf(match).exit;
    for (arms, 0..) |arm, i| {
        const pattern = ir.Arm.pattern(arm);
        const guard = ir.Arm.guard(arm);
        const body = ir.Arm.body(arm);
        try self.apply(start);
        try self.pushScopeFor(.block, arm);
        self.arm = .{ .subject = notes.spanText(self, scrut), .take = notes.takeableSubject(self, scrut) };
        // A guarded arm may not run for the values its pattern
        // matches. The views the guard takes end with it.
        const bound = self.vars.items.len;
        self.point = live.inOf(ctrl.arms[i]);
        if (try bindPattern(self, pattern, info, scrut_value) and guard == .nil) catch_all = true;
        // A binding that views a temporary the subject made would
        // outlive it.
        if (!outlived) if (tempOutlived(self, bound, header_temps)) |o| {
            try notes.reportTempOutlived(self, o.l, o.id);
            outlived = true;
        };
        var failed: ?State = null;
        if (guard != .nil) {
            // A header, its own statement, which its arm's region tests.
            _ = try walkStmtValueE(self, lowered.guardOf(self, ctrl, i, guard), null);
            // A failing guard goes on to the next arm, or past the match.
            const next: ?live.Loc = if (i + 1 < ctrl.arms.len) live.inOf(ctrl.arms[i + 1]) else past;
            failed = try exits.exitTo(self, .{ .to = base, .resume_at = next });
        }
        // The arm is chosen: the subject is read no more.
        if (self.flows.items[hold].loans.len > 0) try self.setFlow(hold, .{});
        // The body is a statement of its own (`sema.isArmBody`): its
        // temporaries end with it, in the arm's scope.
        var v = try walkTailStmt(self, lowered.armBody(self, ctrl, i, body), tail_ctx);
        v = try self.leaveScope(v);
        value = try self.valueUnion(value, v);
        const s = try self.leave(base, past);
        acc = if (acc) |a| try self.join(a, s) else s;
        if (failed) |f| start = try self.join(start, f);
    }
    if (!outlived) if (subject.dropped) |l| try readsDropped(self, match, l);
    // Without a catch-all arm, no arm may run, unless sema found that
    // they cover every value.
    if (!catch_all and !(acc != null and self.sema.isExhaustive(match))) acc = if (acc) |a| try self.join(a, start) else start;
    try self.apply(acc orelse start);
    if (self.flows.items[hold].loans.len > 0) try self.setFlow(hold, .{});
    // The value the match held ends with it.
    if (self.sema.headerOf(match) == .held) value = try self.leaveScope(value);
    return value;
}

/// `s matches .circle(r)`, a part of a condition: the one-arm `match` it is
/// (`rig.asMatchOf`), its subject reached as `walkMatch` reaches a
/// match's and its pattern bound as an arm's, in a new scope over
/// `body`, which the caller pops. The values the pattern does not
/// match go on to the `else`.
pub fn walkAsMatch(self: *Checker, pe: lowered.Expr, body: Sexp) Error!void {
    const part = pe.node;
    const match = rig.asMatchOf(part);
    const scrut = ir.Match.subject(match);
    const pattern = ir.Arm.pattern(rig.asMatchArm(part));
    const saved_arm = self.arm;
    defer self.arm = saved_arm;
    // A part of a made value in a hidden var the condition holds, in
    // a scope the caller ends with the body's.
    const saved_held = self.held;
    defer self.held = saved_held;
    const subject = try walkSubject(self, match, lowered.asMatchSubject(self, pe, match, scrut));
    const info, const scrut_value, const header_temps = .{ subject.info, subject.value, subject.header_temps };
    try self.pushScopeFor(.block, body);
    self.arm = .{ .subject = notes.spanText(self, scrut), .take = notes.takeableSubject(self, scrut) };
    const bound = self.vars.items.len;
    _ = try bindPattern(self, pattern, info, scrut_value);
    // A binding that views a temporary the subject made would outlive
    // it.
    if (tempOutlived(self, bound, header_temps)) |o| return notes.reportTempOutlived(self, o.l, o.id);
    if (subject.dropped) |l| try readsDropped(self, match, l);
}

/// The first loan a binding made since var `bound` holds on one of
/// `temps`, a header's temporaries, while the binding is live: it
/// would outlive them.
fn tempOutlived(self: *const Checker, bound: usize, temps: []const VarId) ?struct { l: Loan, id: VarId } {
    for (bound..self.vars.items.len) |id| for (self.flows.items[id].loans) |l| {
        if (std.mem.findScalar(VarId, temps, l.root) != null and live.holderLive(self, @intCast(id), null)) return .{ .l = l, .id = @intCast(id) };
    };
    return null;
}

/// A `match`'s subject, or an `as` match's, as its arms see it.
const Subject = struct {
    info: Scrutinee,
    value: Value,
    header_temps: []const VarId,
    /// What a match with a guard reads its subject through: the loans
    /// of `value`, and of plain data it reads where it is
    /// (`walkReadInPlace`).
    read: []const Loan,
    /// The loan on one of `header_temps` the subject holds where a
    /// pattern compares what a view in it reaches (`tail(mk())` with
    /// `"abc"`, `tok(mk())` with `.name("abc")`): after the header dropped
    /// it (`readsDropped`).
    dropped: ?Loan = null,
};

/// The patterns of `match` read the view its subject returns, which
/// holds loan `l` on a temporary the header dropped.
fn readsDropped(self: *Checker, match: Sexp, l: Loan) Error!void {
    const word = if (rig.isMatchesTest(match)) "matches" else "match";
    const v = self.vars.items[l.root];
    const fix = try notes.bindTail(self, l, null, v.name, "");
    try notes.err(self, l.pos, "this `{s}` reads the view its subject returns after its header drops the temporary `{s}` it points into; bind `{s}` to a name first{s}", .{ word, v.name, v.name, fix });
    try notes.pendBind(self, l, fix);
}

/// Walk `scrut_e`, the subject of `match`: a bare place is matched as
/// `match ?p` is, and a part of a made value in a hidden var the
/// construct holds, in a scope the caller ends (its `self.held` restored
/// by the caller). The subject is a header: its temporaries end with it,
/// and its loans with it, but for what the arms' bindings hold on what
/// they view.
fn walkSubject(self: *Checker, match: Sexp, scrut_e: lowered.Expr) Error!Subject {
    const scrut = ir.Match.subject(match);
    const header = self.sema.headerOf(match);
    if (header == .held) try holdBase(self, match, scrut_e);
    var info: Scrutinee = .{};
    var node = scrut;
    const written = scrut.isKind(.read) or scrut.isKind(.write);
    const viewed = written or header == .viewed or header == .held or bareView(self, scrut) != null;
    info.marked = written;
    if (viewed) {
        if (written) node = ir.get(scrut, .operand);
        info.via = .viewed;
    }
    info.write = scrut.isKind(.write) or if (types.exprType(self, scrut)) |t| types.typeData(self, t) == .write_view else false;
    if (resolvePlace(self, node)) |p| {
        info.root = p.root;
        info.place = p.path;
        const v = self.vars.items[p.root];
        if (p.through_view or v.payload_view) info.via = .viewed;
        if (p.through_shared) info.via = .shared;
        if (types.exprType(self, node)) |t| if (types.typeData(self, t) == .shared) {
            info.via = .shared;
        };
        if (!p.whole) info.path = try notes.placeText(self, node);
        if (lowering.matchMode(self.sema, match) != .consume and !scrut.isKind(.write)) {
            info.read_place = notes.spanText(self, node);
            if (sema.matchesSlices(match)) if (types.exprType(self, node)) |t| if (types.typeData(self, types.pointee(self, t) orelse t) == .array) {
                const on: Loan = .{ .root = p.root, .path = p.path, .kind = .read, .pos = notes.startOf(self, node) };
                info.rest = (try inFrame(self, node, try viewOn(self, p.root, on), on)).loans;
            };
        }
    } else if (lowering.matchMode(self.sema, match) != .consume and readsInPlace(self, scrut)) {
        // A value no var holds, which the match reads where it is:
        // its bindings view it, as they view a place.
        info.via = .viewed;
        if (types.exprType(self, node)) |t| if (types.typeData(self, t) == .shared) {
            info.via = .shared;
        };
        info.shown = notes.spanText(self, node);
    }
    // A branch of two places, whose value the match reads there, has an
    // error before this: it would be no value the match drops.
    info.takes = !viewed and info.root == null and info.via != .shared and !types.isView(self, types.exprType(self, scrut));
    const scrut_temps = self.temps.items.len;
    const vars_mark: VarId = @intCast(self.vars.items.len);
    const in_place = !viewed and hasGuard(match) and lowering.rereadsSubject(self.sema, match);
    var read: []const Loan = &.{};
    const value = if (header == .viewed or (header == .held and !written)) try walkView(self, scrut_e, .read) else if (in_place) try walkReadInPlace(self, scrut_e, &read) else try walkE(self, scrut_e);
    read = try self.unionLoans(value.loans, read);
    const header_temps = try lowered.endsAt(self, scrut_e, vars_mark, .header);
    // A view the subject yields, which the construct reads where it
    // points (its tag, its payloads, its text) after the header: one
    // that carries a loan on a temporary the header made reads it after
    // its drop. What a pattern's name keeps is reported at the name
    // (`tempOutlived`), and what a pattern compares through a view the
    // subject holds by the caller; any other pattern reads what the match
    // holds.
    var dropped = loanOn(value, header_temps);
    if (dropped) |l| if (lowering.holdsView(self.sema, match)) {
        try readsDropped(self, match, l);
        dropped = null;
    } else if (!lowering.comparesViewed(self.sema, match)) {
        dropped = null;
    };
    try endTemps(self, header_temps);
    self.temps.shrinkRetainingCapacity(@min(scrut_temps, self.temps.items.len));
    return .{ .info = info, .value = value, .header_temps = header_temps, .read = read, .dropped = dropped };
}

fn hasGuard(match: Sexp) bool {
    for (ir.Match.arms(match)) |arm| if (ir.Arm.guard(arm) != .nil) return true;
    return false;
}

/// Walk `e`, plain data a match reads where it is (`rereadsSubject`),
/// which copies and so keeps nothing viewed. What the match reads it
/// through goes in `read`: the loans a view of each place `e` may be
/// holds, and for a path from a value (`head(l).n`), that value's.
fn walkReadInPlace(self: *Checker, e: lowered.Expr, read: *[]const Loan) Error!Value {
    var leaves: std.ArrayList(Sexp) = .empty;
    try sema.valueLeaves(self.arena(), e.node, &leaves);
    const w = try walkNotingStarts(self, e, try startSteps(self, leaves.items, false));
    const v = w.value;
    read.* = w.starts;
    for (leaves.items) |leaf| if (resolvePlace(self, leaf)) |p| if (self.flowLive(p.root)) {
        const on: Loan = .{ .root = p.root, .path = p.path, .kind = .read, .pos = notes.startOf(self, leaf) };
        read.* = try self.unionLoans(read.*, (try viewOn(self, p.root, on)).loans);
    };
    return v;
}

/// A match that takes its value drops the payload fields the variant pattern
/// `pattern` gives no name (`exits.checkUnnamed`).
fn checkUnnamedFields(self: *Checker, pattern: Sexp, info: Scrutinee) Error!void {
    if (!info.takes) return;
    for (self.sema.payloadUnnamed(pattern)) |t| if (types.known(self, t)) |ty| try exits.checkUnnamed(self, pattern, ty, .field);
}

/// Bind a pattern's names. Returns true for a catch-all pattern.
pub fn bindPattern(self: *Checker, pattern: Sexp, info: Scrutinee, scrut_value: Value) Error!bool {
    switch (pattern) {
        .src => {
            const name = types.text(self, pattern);
            if (std.mem.eql(u8, name, "_")) return true;
            // Literal patterns match one value; an identifier binds the
            // whole scrutinee and matches everything.
            if (!rig.isIdentStart(name[0]) or std.mem.eql(u8, name, "true") or std.mem.eql(u8, name, "false")) return false;
            // A module constant's name compares with its value.
            const ctx = self.sema;
            if (sema.patternConst(ctx, pattern) != null) return false;
            _ = try bindPayload(self, pattern, info, scrut_value);
            return true;
        },
        .list => {
            try checkUnnamedFields(self, pattern, info);
            if (pattern.isKind(.variant_pattern)) {
                const ctx = self.sema;
                for (ctx.payloadBindings(pattern) orelse &.{}) |b| {
                    if (b == .src and !std.mem.eql(u8, types.text(self, b), "_")) _ = try bindPayload(self, b, info, scrut_value);
                }
            }
            // A slice pattern's names each view the matched value, as a
            // payload's do: an element (or a copy of one) and the rest.
            if (pattern.isKind(.slice_pattern)) for (ir.SlicePattern.elems(pattern)) |e| {
                const b = rig.sliceBinding(e);
                if (b != .src or std.mem.eql(u8, types.text(self, b), "_") or self.sema.symbolOf(b) == null) continue;
                _ = try bindPayload(self, b, info, if (e.isKind(.rest_pattern)) .{ .loans = try self.unionLoans(scrut_value.loans, info.rest) } else scrut_value);
            };
            // Alternatives that bind bind one symbol per name, at the
            // first alternative that binds it; every alternative binds
            // the same names with the same types, so they are bound
            // as that one binds them.
            if (pattern.isKind(.alt_pattern)) {
                var bound = false;
                for (ir.AltPattern.alts(pattern)) |alt| {
                    if (bound or !alt.isKind(.variant_pattern) or !sema.matchesBinds(self.sema, alt)) {
                        try checkUnnamedFields(self, alt, info);
                        continue;
                    }
                    _ = try bindPattern(self, alt, info, scrut_value);
                    bound = true;
                }
            }
            // `g: E =>` binds the whole error, narrowed to a set, as a
            // payload is bound: a view of the matched value under
            // `match e`, the value itself under `match <e`.
            if (pattern.isKind(.set_pattern)) {
                const b = ir.SetPattern.name(pattern);
                if (b == .src and !std.mem.eql(u8, types.text(self, b), "_")) _ = try bindPayload(self, b, info, scrut_value);
            }
            return false;
        },
        else => return false,
    }
}

pub fn bindPayload(self: *Checker, node: Sexp, info: Scrutinee, scrut_value: Value) Error!VarId {
    const pos = node.src.pos;
    const ty = types.symType(self, node);
    // The bytes of a String field are a view of it, as any read view of
    // a field is, though a `?String` copies.
    const text_view = if (self.sema.payloadFieldOf(node)) |field| sema.viewsStringBytes(self.sema, field, ty orelse sema.type_invalid) else false;
    var v: Var = .{ .name = types.text(self, node), .decl = pos, .sym = self.bindingOf(node), .ty = ty, .kind = .pattern, .ref = if (text_view) .read else types.refOfType(self, ty), .read_subject = info.read_place, .bare_match = !info.marked };
    var loans: []const Loan = &.{};
    // A payload that copies (`sema.copies`) is copied out of the
    // matched value, which stays whole. A view the match makes of a
    // field (`match ?e`) views the matched value instead.
    const copied = types.copies(self, ty) and v.ref == .none;
    // A field that is itself a read view, by its type with the
    // subject's type arguments applied (`?T` of a `w: G[?T]`, in a
    // generic body too), read by a read match: the binding is a copy of
    // that view (Core §2 sentences 1 and 4), which views what the
    // matched value views, never the matched value. Under a write match
    // the field is a place, and its binding a view of it.
    const view_copy = !copied and !text_view and !info.write and v.ref == .read and
        types.readsView(self, self.sema.payloadFieldOf(node) orelse sema.type_invalid);
    // A copy views what the matched value views.
    if (copied and !types.mayCarryLoan(self, ty)) generic.taintGeneric(self, ty, scrut_value);
    if (view_copy) {
        // A place's value holds its views in its flow; a value no var
        // holds carries them.
        loans = if (info.root) |r| self.flows.items[r].loans else scrut_value.loans;
    } else if (copied and types.mayCarryLoan(self, ty)) {
        const r_loans: []const Loan = if (info.root) |r| self.flows.items[r].loans else &.{};
        loans = (try origins.carry(self, ty, .{ .loans = try self.unionLoans(scrut_value.loans, r_loans) })).loans;
    } else if (!copied) {
        // The binding views the matched value unless the match takes
        // it: a place's (`alias_of`), or one no var holds, which a
        // binding of a view type views by its type, and any other
        // (a `T` of a generic body) by this fact.
        v.payload_view = info.root != null or (info.shown.len > 0 and v.ref == .none);
        if (info.root == null and v.payload_view) {
            v.via = info.via;
            v.matched = info.shown;
        }
        if (info.root) |r| {
            v.alias_of = r;
            v.alias_path = info.path;
            v.via = info.via;
            // The binding views the matched value: its root stays
            // viewed (under a write view when the view holds a write
            // view, which must not be reached twice), and a viewed
            // root passes on a view of what it holds.
            const on: Loan = .{ .root = r, .path = info.place, .kind = if (types.carriesWriteView(self, ty)) .write else .read, .pos = pos };
            // A payload reached through the read view a name holds is
            // what that view views, not the name, as `?item.field` is
            // (Core sentence 7).
            const through = on.kind == .read and types.readsView(self, self.vars.items[r].ty);
            loans = if (through) &.{} else try self.oneLoan(if (info.via == .viewed) throughBinding(self, r, on) else on);
            if (through or info.via == .viewed) loans = try self.unionLoans(loans, self.flows.items[r].loans);
        } else {
            loans = scrut_value.loans;
        }
    }
    // A read match's binding that is no plain data of a subject emit
    // matches as a copy (not `lower.matchesInPlace`) is usable
    // within its arm only, so a view of it never outlives the copy
    // (docs/internals/INTERNALS.md, "Header subjects").
    const ctx = self.sema;
    if (v.sym) |sym| if (ctx.symbols.items[sym].flags.arm_view) {
        const arm = self.arm.hidden orelse blk: {
            const id = try self.addVar(.{ .name = "", .decl = pos, .kind = .hidden, .arm_of = self.arm.subject, .arm_take = self.arm.take }, .{});
            self.arm.hidden = id;
            break :blk id;
        };
        try self.arm_binds.put(self.gpa, pos, sym);
        loans = try self.unionLoans(loans, try self.oneLoan(.{ .root = arm, .kind = .read, .pos = pos }));
    };
    return self.addVar(v, .{ .loans = loans });
}

// -----------------------------------------------------------------------------
// Loops
// -----------------------------------------------------------------------------

pub const LoopSpec = struct {
    /// The `while` or `for` node.
    node: Sexp,
    /// Its LIR: the body's region, and a `while`'s condition and step.
    lir_body: lir.RegionId,
    lir_cond: ?lir.ExprId = null,
    lir_step: ?lir.RegionId = null,
    cond: ?Sexp = null,
    cond_always_true: bool = false,
    /// `while a as x` or `while a as x and ...`: a condition of parts
    /// (`walkConditionParts`).
    cond_binds: bool = false,
    cont: ?Sexp = null,
    body: Sexp,
    /// `for` loops: element bindings and the source loan.
    elem1: Sexp = .nil,
    elem2: Sexp = .nil,
    source_root: ?VarId = null,
    /// The place of `source_root` the source is (`resolvePlace`).
    source_path: PathId = whole_path,
    /// `for x in <v`, or a collection the source makes: the loans it
    /// held, which its elements carry.
    moved: []const Loan = &.{},
    /// A source made in the header and walked in place (a call's
    /// view), or a view held in a place: the loans its value carries,
    /// which the loop holds for its whole run, as it holds a place's
    /// loan, while the header's own loans end with it (Core §3).
    held: []const Loan = &.{},
    source_loan: LoanKind = .read,
    source_pos: u32 = 0,
    resource_list: bool = false,
    /// The loop walks a collection it does not consume.
    elem_view: bool = false,
    /// It binds each element where it stands (`lir.Step.each.in_place`).
    in_place: bool = false,
};

/// `if f() as a, b`: each name is a new binding that takes its result,
/// as a destructure's target does (`walkDestructure`), in a scope over
/// `body`, which the caller pops. The loans taken to make the results
/// end with the header, as `as`'s do, and so do those of a result no
/// name takes.
pub fn walkResultsBinding(self: *Checker, ce: lowered.Expr, body: Sexp) Error!void {
    const cond = ce.node;
    const value = ir.AsResults.value(cond);
    const names = ir.AsResults.names(cond).items();
    const temps_start = self.temps.items.len;
    const vars_mark: VarId = @intCast(self.vars.items.len);
    const saved_results = self.results_of;
    defer self.results_of = saved_results;
    self.results_of = null;
    const value_e = lowered.operand(self, ce, 0);
    const whole = try walkConsumedE(self, value_e, .binding);
    const parts: []const Value = blk: {
        if (self.results_of) |r| if (sameNode(r.node, value) and r.parts.len == names.len) break :blk r.parts;
        const all = try self.arena().alloc(Value, names.len);
        @memset(all, whole);
        break :blk all;
    };
    self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
    try self.pushScopeFor(.block, body);
    const saved_part = self.part_value;
    defer self.part_value = saved_part;
    for (names, parts, 1..) |n, part, k| {
        if (!n.isKind(.set)) continue;
        self.part_value = part;
        try walkSet(self, n, lowered.stepsIn(self, .{ .node = n, .r = lowered.argRegion(self, ce, k) }));
    }
    try endTemps(self, try lowered.endsAt(self, value_e, vars_mark, .header));
}

pub fn walkWhile(self: *Checker, e: lowered.Expr) Error!Value {
    const node = e.node;
    const cond = ir.While.cond(node);
    const step = ir.While.step(node);
    const l = lowered.controlAs(self, e, .loop);
    return walkLoop(self, .{
        .node = node,
        .lir_body = l.body,
        .lir_cond = l.cond,
        .lir_step = l.step,
        .cond = cond,
        .cond_binds = rig.isAsPart(cond) or rig.isConditionJoin(cond),
        .cond_always_true = cond == .src and std.mem.eql(u8, types.text(self, cond), "true"),
        .cont = if (step == .nil) null else step,
        .body = ir.While.body(node),
    });
}

/// The loans of `value`, the collection a `for` takes from its source
/// `source_e`: its elements may not view a temporary of the header, made
/// since `mark`, which ends before the body runs.
fn takenLoans(self: *Checker, value: Value, source_e: lowered.Expr, mark: VarId) Error![]const Loan {
    if (value.loans.len > 0) if (loanOn(value, try lowered.endsAt(self, source_e, mark, .header))) |l| try notes.reportTempOutlived(self, l, null);
    return value.loans;
}

pub fn walkFor(self: *Checker, e: lowered.Expr) Error!Value {
    const node = e.node;
    const mode = ir.For.mode(node).tag;
    const source = ir.For.source(node);
    const each = lowered.controlAs(self, e, .each);
    const source_e = lowered.exprFor(self, source, each.source);
    var spec: LoopSpec = .{
        .node = node,
        .lir_body = each.body,
        .body = ir.For.body(node),
        .elem1 = ir.For.@"var"(node),
        .elem2 = ir.For.index(node),
        .in_place = each.in_place,
    };
    // A bare place is walked as `for x in ?p`, an array made here as
    // `for x in <e`, and a part of a made value in a hidden var the
    // loop holds (docs/internals/INTERNALS.md, "Header subjects").
    const header = self.sema.headerOf(node);
    const saved_held = self.held;
    defer self.held = saved_held;
    if (header == .held) try holdBase(self, node, source_e);
    // The source is a header: its temporaries end with it, before
    // the loop walks what it gives.
    const vars_mark: VarId = @intCast(self.vars.items.len);
    var ends: ?[]const VarId = null;
    // A source the loop consumes (`lower.forConsumes`) is taken,
    // as emit hands its elements over.
    const consumes = lowering.forConsumes(self.sema, node);
    if (mode == .move) {
        spec.moved = try takenLoans(self, try walkMove(self, source_e), source_e, vars_mark);
    } else if (header == .taken or consumes) {
        spec.moved = try takenLoans(self, try walkConsumedE(self, source_e, .binding), source_e, vars_mark);
    } else {
        spec.elem_view = true;
        const found = self.errors_found;
        const temps_start = self.temps.items.len;
        // `for x in !xs[a..b]` writes the elements through the loan the
        // loop takes below, not through a read view of the slice.
        const value = value: {
            const saved = self.viewing;
            defer self.viewing = saved;
            if (mode == .write) self.viewing = sema.decisionKeyOf(source);
            // A part of a view a call gives (`first(?rs).ins`) is walked
            // where that view points, so the loop holds what it views.
            // A source the header copies (plain data, a read view; not
            // bound in place) keeps only what the copy holds (Core §1).
            const copied = !each.in_place and types.copies(self, types.exprType(self, source));
            const walked = if (copied) try walkE(self, source_e) else try walkThroughViews(self, source_e, source);
            // A read view the header makes keeps what a binding of its
            // type keeps (`bindNew`, Core sentence 7): `for v in
            // ?first(rs).xs[0..]` walks what `s = ?first(rs).xs[0..]`
            // would view, not the temporary view `first(rs)`.
            const source_ty = types.exprType(self, source);
            if (mode != .write and resolvePlace(self, source) == null and types.isView(self, source_ty) and !generic.holdsGeneric(self, source_ty)) break :value try origins.carry(self, source_ty, walked);
            break :value walked;
        };
        // The type checker let the loop read a source a call gives in
        // place where the recorded fact says its loans name only places
        // (`sema.livesIn`, CORE §9); the loans walked here agree, or
        // the fact is wrong.
        ends = try lowered.endsAt(self, source_e, vars_mark, .header);
        if (self_check) if (sema.livesIn(self.sema, source).onlyPlaces()) if (loanOn(value, ends.?) != null) {
            const lc = diag.lineCol(self.source, notes.startOf(self, source));
            std.debug.panic("{d}:{d}: internal error: the loop's source was decided to live only in places (`lives_in`), but its loans name a value made in its header", .{ lc.line, lc.col });
        };
        if (loanOn(value, ends.?)) |l| try notes.reportTempOutlived(self, l, null);
        // The elements of a collection the source makes (an array of
        // views, a call's result) carry the views it holds.
        if (resolvePlace(self, source) == null) {
            spec.moved = value.loans;
            spec.held = value.loans;
            spec.source_pos = notes.startOf(self, source);
            self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
        }
        // A source already reported (used while a write loan is live) is
        // not reported again as a conflicting view.
        // A read view held in a binding or a part of a value (`all`,
        // `s.names`, a `?List[T]` or a `[]T`) is read as any view is, and its
        // elements view what it views, not the place holding it: the
        // loop walks the view it read, as `?all[0]` does, and holds what
        // that views until it ends.
        const held_view = if (resolvePlace(self, source) != null) mode != .write and types.readsView(self, types.exprType(self, source)) else false;
        if (held_view) {
            spec.moved = value.loans;
            spec.held = value.loans;
            spec.source_pos = notes.startOf(self, source);
            // Its elements are slot views, as `for x in ?p`'s are.
            spec.resource_list = sema.forViewsSlot(self.sema, node);
        }
        if (self.errors_found == found and !held_view) if (resolvePlace(self, source)) |p| {
            const id = p.root;
            const kind: LoanKind = if (mode == .write) .write else .read;
            spec.source_root = id;
            spec.source_path = p.path;
            spec.source_loan = kind;
            spec.source_pos = notes.startOf(self, source);
            spec.resource_list = sema.forViewsSlot(self.sema, node);
            if (!self.flowLive(id) or try rules.conflicts(self, id, p.path, if (kind == .write) .write else .read, spec.source_pos)) {
                spec.source_root = null;
            }
        };
    }
    try endTemps(self, ends orelse try lowered.endsAt(self, source_e, vars_mark, .header));
    const in_temp = try holdLoopTemp(self, node, header, &spec);
    var v = try walkLoop(self, spec);
    // The value the loop held ends with it.
    if (header == .held or in_temp) v = try self.leaveScope(v);
    return v;
}

/// A loop that binds its elements in place (`lir.Step.each.in_place`) in
/// a value its header makes, no place (`for x in ?mk().arr`), walks that
/// temporary, which lives until the loop ends: its elements' slots are
/// a hidden var's, in a scope the caller leaves after the loop, so a view
/// of one is not kept past the loop (Core §3), at any element type.
/// Whether it made one.
fn holdLoopTemp(self: *Checker, node: Sexp, header: ?sema.Header, spec: *LoopSpec) Error!bool {
    if (!spec.in_place or spec.source_root != null or header == .held) return false;
    const source = ir.For.source(node);
    const made = sema.madeIn(self.sema, source) orelse return false;
    try self.pushScopeFor(.block, node);
    // A view of it is in use where a holder is read past the pass that
    // made it: from the loop's head, on a next pass or after the loop.
    self.scopes.items[self.scopes.items.len - 1].exit = live.ctlOf(node).head;
    const id = try self.addVar(.{ .name = notes.spanText(self, made), .decl = notes.startOf(self, made), .ty = types.exprType(self, made), .kind = .hidden, .loop_temp = true }, .{ .loans = spec.moved });
    spec.source_root = id;
    spec.source_path = whole_path;
    spec.source_loan = .read;
    spec.source_pos = notes.startOf(self, source);
    return true;
}

/// `(labeled name stmt)`: a labeled loop, or a labeled `match`, `raw`
/// block, or block, which `break $name` leaves.
pub fn walkLabeled(self: *Checker, e: lowered.Expr) Error!Value {
    const node = e.node;
    const stmt = ir.Labeled.stmt(node);
    if (stmt.isKind(.@"while") or stmt.isKind(.@"for")) {
        self.pending_reads = self.sema.readsThrough(node);
        const v = try walkE(self, lowered.within(self, e, stmt));
        self.pending_reads = false;
        return v;
    }
    var ctx: LoopCtx = .{ .node = stmt, .point = try self.here(), .scope_depth = self.scopes.items.len, .parent = self.loop, .is_loop = false };
    self.loop = &ctx;
    defer self.loop = ctx.parent;
    _ = try walkStmtValueE(self, lowered.within(self, e, stmt), null);
    try self.joinAt(ctx.point, ctx.breaks.items, live.ctlOf(stmt).exit);
    return .{};
}

pub fn walkLoop(self: *Checker, spec: LoopSpec) Error!Value {
    var ctx: LoopCtx = .{ .node = spec.node, .point = try self.here(), .scope_depth = self.scopes.items.len, .parent = self.loop, .reads = self.pending_reads or self.sema.readsThrough(spec.node) };
    self.pending_reads = false;
    self.loop = &ctx;
    defer self.loop = ctx.parent;
    const entry = ctx.point;

    // The loop head: relative to the entry, the join of the entry, the
    // end of the body, and every `continue`.
    var head = stateAt(entry);
    // Inside another loop's fixpoint nothing is reported, so the last
    // round, which walked the body from the settled head, is the
    // final walk.
    const outer_quiet = self.quiet > 0;
    self.quiet += 1;
    // The join only grows the state, over finitely many variables and
    // loans, so this reaches a fixpoint. The bound is a backstop: a
    // loop the analysis cannot settle is rejected, never accepted.
    var rounds: usize = 0;
    var it: Iteration = undefined;
    const converged = while (rounds < 100_000) : (rounds += 1) {
        try self.apply(head);
        it = try loopIteration(self, spec, &ctx);
        try self.rewind(entry);
        const next = try self.join(head, it.back);
        if (self.statesEql(next, head)) break true;
        head = next;
    } else false;
    self.quiet -= 1;
    if (!converged) try notes.errAt(self, spec.body, "this loop is too complex for the ownership checker; split it into smaller functions", .{});

    if (!outer_quiet or !converged) {
        try self.apply(head);
        it = try loopIteration(self, spec, &ctx);
        try self.rewind(entry);
    }
    try self.apply(try joinAll(self, it.exit));
    // A `loop` used as a value yields a `break` value.
    self.loop = ctx.parent;
    try self.joinAt(ctx.point, ctx.breaks.items, live.ctlOf(spec.node).exit);
    // What that value views stays viewed while the statement goes on, as
    // what a call's result views does: `(?t).find(f)` beside an operand
    // that moves `t`. The loop's own temporaries ended with its body.
    for (ctx.value.loans) |l| if (!l.ext) try live.addTemp(self, l);
    return ctx.value;
}

/// One walk of a loop: the states at the back edge and where the
/// condition fails, relative to the loop entry.
pub const Iteration = struct { back: State, exit: []const State };

pub fn loopIteration(self: *Checker, spec: LoopSpec, ctx: *LoopCtx) Error!Iteration {
    ctx.breaks.clearRetainingCapacity();
    ctx.conts.clearRetainingCapacity();
    ctx.step_conts.clearRetainingCapacity();
    ctx.step_point = null;
    ctx.value = .{};
    const depth = self.scopes.items.len;
    // The loop ends when its condition fails: for a binding
    // condition, when a part fails, with the bindings before it gone.
    // A failing part leaves the loop.
    const at = live.ctlOf(spec.node);
    // Each pass starts at the loop's head.
    if (at.head) |h| self.point = h;
    const fail: ExitTo = .{ .to = ctx.point, .resume_at = at.exit };
    var exit: []const State = &.{};
    if (spec.cond_binds) {
        exit = try walkConditionParts(self, lowered.exprFor(self, spec.cond.?, spec.lir_cond.?), spec.body, fail, ctx.parent);
    } else {
        if (spec.cond) |c| _ = try walkStmtValueE(self, lowered.exprFor(self, c, spec.lir_cond.?), null);
        if (!spec.cond_always_true) exit = try self.arena().dupe(State, &.{try exits.exitTo(self, fail)});
    }
    // The loop is `loop { x = a or break; body: { body }; step }`
    // (docs/internals/INTERNALS.md, "Loops"): a `continue` in the body leaves
    // the body's block for the step. A step that runs after the body
    // (`lir.StepPoint`) runs in the bindings' scope, after the
    // body's own scope ends; any other runs after the bindings' scope
    // ends.
    const step_inside = spec.node.isKind(.@"while") and lowering.stepPoint(self.sema, spec.node) == .after_body;
    if (step_inside) {
        ctx.step_point = try self.here();
        ctx.step_depth = self.scopes.items.len;
    }
    try self.pushScopeFor(.block, spec.body);
    try bindLoopElems(self, spec);
    _ = try walkStmtValueE(self, lowered.exprIn(self, spec.body, spec.lir_body), null);
    if (step_inside) {
        while (self.scopes.items.len > ctx.step_depth) try self.popScope();
        if (ctx.step_conts.items.len > 0) try self.joinAt(ctx.step_point.?, ctx.step_conts.items, at.step);
        ctx.step_point = null;
        try walkStep(self, spec);
    }
    while (self.scopes.items.len > depth) try self.popScope();

    // A `continue` and the end of the body go back to the loop's
    // head through any other step, as does a `continue` in the
    // condition (which the type checker rejects when the step runs
    // after the body, since it would skip binding what the step
    // reads); a `continue` in the step ends it.
    if (ctx.conts.items.len > 0) try self.joinAt(ctx.point, ctx.conts.items, at.head);
    if (!step_inside) if (spec.cont != null) {
        ctx.conts.clearRetainingCapacity();
        try walkStep(self, spec);
        if (ctx.conts.items.len > 0) try self.joinAt(ctx.point, ctx.conts.items, at.head);
    };
    return .{ .back = try exits.exitTo(self, .{ .to = ctx.point, .resume_at = at.head }), .exit = exit };
}

/// Walk the step of the `while` loop `spec` walks, which runs after
/// its body (`stepAt`), from the region LIR made for it.
pub fn walkStep(self: *Checker, spec: LoopSpec) Error!void {
    const saved = self.step_at;
    defer self.step_at = saved;
    if (saved == null) self.step_at = notes.stepAt(self, spec.node);
    const step = spec.cont.?;
    _ = try walkStmtValueE(self, lowered.bodyStmt(self, step, spec.lir_step orelse lowered.uncovered(self, step)), null);
}

/// The `_` that `name`, a loop's or an `as`'s, may be takes a value it drops
/// (`exits.checkUnnamed`): no symbol holds its type, which the type checker
/// records where it takes one.
fn checkUnnamedBinding(self: *Checker, name: Sexp) Error!void {
    if (name != .src or !std.mem.eql(u8, types.text(self, name), "_")) return;
    if (types.exprType(self, name)) |ty| try exits.checkUnnamed(self, name, ty, .bound);
}

pub fn bindLoopElems(self: *Checker, spec: LoopSpec) Error!void {
    var elem_loans: []const Loan = &.{};
    if (spec.source_root) |root| if (self.flowLive(root)) {
        // The source stays viewed for the whole loop; a write view a
        // binding holds passes on what it views (`throughBinding`).
        const on: Loan = .{ .root = root, .path = spec.source_path, .kind = spec.source_loan, .pos = spec.source_pos };
        // A source reached through a name that is a read view (`for v in
        // ?r.ins` inside `for r in rs` of an `rs: ?List[R]`) is viewed as
        // that view views it, as `?r.ins[0]` is (`viewOn`, Core sentence 4).
        // So is an element a loop binds where it stands (`in_slot`): `for x
        // in row` inside `for row in grid` views `grid`, as `?row[0]` does.
        const through_read = spec.source_loan == .read and (viewTarget(self, self.vars.items[root]) == .read_view or self.vars.items[root].in_slot != null);
        elem_loans = if (through_read or throughBinding(self, root, on).deref) (try viewOn(self, root, on)).loans else try self.oneLoan(on);
        _ = try self.addVar(.{ .name = "", .decl = spec.source_pos, .kind = .hidden }, .{ .loans = elem_loans });
    };
    if (spec.held.len > 0) _ = try self.addVar(.{ .name = "", .decl = spec.source_pos, .kind = .hidden }, .{ .loans = spec.held });
    if (spec.elem1 == .src) {
        const pos = spec.elem1.src.pos;
        const ty = types.symType(self, spec.elem1);
        _ = try self.addVar(.{
            .name = types.text(self, spec.elem1),
            .decl = pos,
            .sym = self.bindingOf(spec.elem1),
            .ty = ty,
            .kind = .loop_elem,
            .ref = types.refOfType(self, ty),
            .loop_view = spec.resource_list,
            .elem_view = spec.elem_view,
            .elem_of = if (elem_loans.len > 0) spec.source_root else null,
            .in_slot = if (spec.in_place) try self.unionLoans(elem_loans, spec.moved) else null,
        }, .{ .loans = if (types.mayCarryLoan(self, ty)) try self.unionLoans(elem_loans, spec.moved) else generic.taintedNone(self, ty, .{ .loans = try self.unionLoans(elem_loans, spec.moved) }) });
        if (!spec.elem_view) try checkUnnamedBinding(self, spec.elem1);
    }
    if (spec.elem2 == .src) {
        const pos = spec.elem2.src.pos;
        _ = try self.addVar(.{ .name = types.text(self, spec.elem2), .decl = pos, .sym = self.bindingOf(spec.elem2), .ty = types.symType(self, spec.elem2), .kind = .loop_elem }, .{});
    }
}

/// `panic(a, b)`: its values are read as `print` reads them, and the
/// program ends there. No scope is left: no drop or `defer` runs, so
/// nothing after it is reached.
pub fn walkPanic(self: *Checker, ex: lowered.Expr) Error!void {
    const node = ex.node;
    const temps_start = self.temps.items.len;
    try walkReadArgs(self, ex, ir.Panic.args(node), 0);
    self.temps.shrinkRetainingCapacity(@min(temps_start, self.temps.items.len));
    self.reachable = false;
}

/// The binding `break value` moves out: a bare name declared since
/// the loop's entry (`vars`), so its scope ends at this `break`,
/// whose value owns, as `return x` moves one (`returnMoves`).
pub fn breakMovesName(self: *Checker, value: Sexp, vars: u32) Error!?VarId {
    if (value != .src) return null;
    const id = self.find(value) orelse return null;
    if (id < vars) return null;
    const v = self.vars.items[id];
    if (v.closure or v.loop_view or v.capture_resource or v.alias_of != null or !returnMoves(self, v)) return null;
    try rules.checkNoImplicitCopy(self, value, .brk, true);
    return id;
}
