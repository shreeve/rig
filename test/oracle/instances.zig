//! The generic instances a program makes, each checked as the ordinary
//! function it is with its types written out (SPEC "Generic bodies").
//!
//! For each call of a generic body at concrete types, the body's source
//! is written again after the program's own, as a function of that name's
//! instance: each type parameter replaced by its type, a method's self by
//! a first parameter. The front end reads the whole text again, the new
//! bodies are searched for the calls they make in turn, and so on until
//! no instance is new. The reference checker then decides each written
//! body by the ordinary rules, as it decides any function. A function
//! whose calls reach a refused instance is refused.
//!
//! Nothing here comes from the compiler's own check of instances: the
//! instances are the calls found in the bodies, not a list it keeps, and
//! no fact about a type argument is asked for. What can't be written (a
//! generic of another module, a type with no name in the source) is
//! undecided, with its reason, and said in the run's totals.

const std = @import("std");
const lib = @import("rig_lib");
const core = @import("core.zig");
const lower = @import("lower.zig");
const kinds = @import("kinds.zig");
const main = @import("main.zig");

const modules = lib.modules;
const sema = lib.sema;
const parser = lib.parser;
const diag = lib.diag;
const rig = lib.rig;
const ir = parser.ir;
const Sexp = parser.Sexp;
const TypeId = sema.TypeId;
const Unit = main.Unit;
const Verdict = main.Verdict;

pub const Error = std.mem.Allocator.Error;

/// A program that makes more instances than this is undecided: a generic
/// that calls itself at a growing type stops in the front end first.
const max_copies = 400;
const max_rounds = 24;

/// The name of the first parameter a method's self becomes.
const self_name = "self__";

/// What a function's calls reach: a written copy, or an instance that
/// can't be written, by its reason.
const Reach = struct {
    pos: u32,
    copy: ?usize = null,
    why: []const u8 = "",
    /// Which of the body's calls it is, in the order of the text; null for
    /// what no call reaches.
    call: ?u32 = null,
};

const Copy = struct {
    /// The function's name in the text, `inst__3`.
    name: []const u8,
    /// The instance, for messages: `H[?String].put`.
    label: []const u8,
    /// The body's declaration in the program, by its name's position.
    decl_pos: u32,
    /// What its text is written from.
    form: Form,
    reaches: std.ArrayList(Reach) = .empty,
    walked: bool = false,
    /// Why its written form is no checked function.
    failed: ?[]const u8 = null,
    /// The compiler refuses the body as declared, whatever its types: the
    /// error is there, not at a call.
    refused_as_declared: bool = false,
    /// Its written form is one test/oracle/generic-diff lists: refused for
    /// more than the instance needs.
    known: bool = false,
    verdict: Verdict = .{ .unknown = "not decided" },
};

/// What `check` found of one function of the program.
pub const Answer = struct {
    /// Its verdict with every instance it reaches; null where one can't
    /// be written and no other is refused.
    verdict: ?Verdict,
    /// The stricter rules (SPEC "Generic bodies") that bodies it reaches
    /// have a call for.
    stricter: Rules = .empty,
};

/// The calls for which the approved text refuses an instance more strictly
/// than its body with the types written out (SPEC "Generic bodies"), each
/// a name a line of test/oracle/differences gives as its class.
pub const Rule = enum {
    /// A function value given a write view of a `T` the body holds.
    @"function-value",
    /// A function or method that `keeps` a view, given one.
    @"keeps-call",
    /// What a function value or an API's method gives, held as a `T` or an
    /// associated type.
    result,
};
pub const Rules = std.EnumSet(Rule);

pub const Result = struct {
    answers: std.StringHashMapUnmanaged(Answer) = .empty,
    written: u32 = 0,
    /// The instances that can't be written, by reason, one for each call.
    undecided: std.ArrayList([]const u8) = .empty,
};

/// A body to write out: at which types, and which of the names a `from` or
/// `keeps` clause would list the front end said can hold nothing.
const Form = struct {
    m: *const modules.Module,
    d: Body,
    s: *const Subst,
    self_ty: ?[]const u8,
    name: []const u8,
    no_from: bool = false,
    no_keeps: bool = false,
    not_from: std.ArrayList([]const u8) = .empty,
    not_kept: std.ArrayList([]const u8) = .empty,
    /// The form with the `?` of each view it keeps written, once the front
    /// end has asked for one (`sayViews`).
    said: ?[]const u8 = null,

    /// Write the `?` the front end's error `d` asks for on the object of a
    /// method call whose result keeps a view of it (`y = x.dup()`), in the
    /// form at `start` of the text it read: on a value of a `T`, the call
    /// views it as it stands. False for any other error: a name returned,
    /// stored, or passed as it stands may be a view already over a `T`, and
    /// a copy at a written-out type, whose view is another one.
    fn sayViews(f: *Form, a: std.mem.Allocator, d: diag.Diagnostic, start: usize) !bool {
        const fix = d.fix orelse return false;
        const keeps = "` keeps a view of `";
        const k = std.mem.find(u8, d.message, keeps) orelse return false;
        const seen = d.message[k + keeps.len ..];
        const object = seen[0 .. std.mem.findScalar(u8, seen, '`') orelse return false];
        if (fix.edits.len != 1 or !std.mem.startsWith(u8, d.message[1..k], object) or d.message[1 + object.len] != '.') return false;
        const text = f.said orelse (try write(a, f)).?;
        var out: std.ArrayList(u8) = .empty;
        const e = fix.edits[0];
        if (e.start != e.end or !std.mem.eql(u8, e.text, "?") or e.start < start or e.start > start + text.len) return false;
        try out.appendSlice(a, text[0 .. e.start - start]);
        try out.append(a, '?');
        try out.appendSlice(a, text[e.start - start ..]);
        f.said = out.items;
        return true;
    }

    /// Leave out what the front end's `message` says a clause names for
    /// nothing at these types. False for any other message.
    fn relax(f: *Form, a: std.mem.Allocator, message: []const u8) !bool {
        // The clauses are written anew, and the `?`s asked for again.
        f.said = null;
        if (std.mem.find(u8, message, "which views nothing; `from` names") != null) {
            // One message for each name of the clause, which goes whole.
            f.no_from = true;
            return true;
        }
        if (std.mem.startsWith(u8, message, "`keeps ") and std.mem.find(u8, message, " nothing to write that could hold it") != null) {
            // One message for each name of the clause, which goes whole.
            f.no_keeps = true;
            return true;
        }
        if (std.mem.startsWith(u8, message, "`keeps ") and std.mem.find(u8, message, "is taken by value, so the callee owns it already") != null)
            return leaveOut(a, &f.not_kept, message["`keeps ".len..]);
        if (std.mem.startsWith(u8, message, "`") and std.mem.find(u8, message, "cannot hold a view of what") != null)
            return leaveOut(a, &f.not_from, message[1..]);
        return false;
    }

    /// Add the name `text` starts with to `list`; false where it is there.
    fn leaveOut(a: std.mem.Allocator, list: *std.ArrayList([]const u8), text: []const u8) !bool {
        var end: usize = 0;
        while (end < text.len and text[end] != ':' and text[end] != '`') end += 1;
        for (list.items) |n| if (std.mem.eql(u8, n, text[0..end])) return false;
        try list.append(a, try a.dupe(u8, text[0..end]));
        return true;
    }
};

const Program = struct {
    a: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    base: []const u8,
    /// The module as last read, and its functions.
    graph: *modules.ModuleGraph = undefined,
    m: *const modules.Module = undefined,
    copies: std.ArrayList(Copy) = .empty,
    by_key: std.StringHashMapUnmanaged(usize) = .empty,
    /// What each of the program's own functions reaches, by name.
    own: std.StringHashMapUnmanaged(std.ArrayList(Reach)) = .empty,

    // ---- reading the text ------------------------------------------------

    /// Read the program with every copy written so far. False when the
    /// front end no longer checks it for a reason outside the copies.
    fn load(p: *Program) !bool {
        // Each pass drops a clause or a copy, so few are needed.
        for (0..max_copies) |_| {
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(p.a, p.base);
            if (p.base.len > 0 and p.base[p.base.len - 1] != '\n') try text.append(p.a, '\n');
            const starts = try p.a.alloc(u32, p.copies.items.len);
            const changed = try p.a.alloc(bool, p.copies.items.len);
            @memset(changed, false);
            for (p.copies.items, starts) |c, *s| {
                s.* = @intCast(text.items.len);
                if (c.failed != null) continue;
                try text.append(p.a, '\n');
                try text.appendSlice(p.a, c.form.said orelse (try write(p.a, &c.form)).?);
                try text.append(p.a, '\n');
            }
            const graph = try p.a.create(modules.ModuleGraph);
            graph.* = modules.ModuleGraph.init(p.a, p.io);
            graph.held = .{ .path = p.path, .text = text.items };
            graph.loadRoot(p.path) catch return false;
            const m = for (graph.modules.items) |*m| {
                if (m.id == 1) break m;
            } else return false;
            p.graph = graph;
            p.m = m;
            // The errors of the front end's checks, which stop the module's
            // ownership check; the compiler's ownership errors are no part
            // of this.
            const diags = if (m.own_ran) m.sema.diagnostics.items[0..m.own_diags[0]] else m.sema.diagnostics.items;
            var again = false;
            for (diags) |d| {
                if (d.severity != .@"error" or d.lint) continue;
                if (d.pos < p.base.len) return false;
                var i = starts.len;
                while (i > 0) {
                    i -= 1;
                    if (d.pos < starts[i] or p.copies.items[i].failed != null) continue;
                    // One change of a copy a pass: the other errors' places
                    // are in the text before it.
                    if (changed[i]) break;
                    const form = &p.copies.items[i].form;
                    changed[i] = try form.sayViews(p.a, d, starts[i] + 1) or try form.relax(p.a, d.message);
                    if (!changed[i])
                        p.copies.items[i].failed = try p.a.print("its written form does not check: {s}", .{d.message});
                    again = true;
                    break;
                }
            }
            if (!again) return m.own_ran and m.ir != .nil;
        }
        return false;
    }

    fn units(p: *Program) !std.ArrayList(Unit) {
        var out: std.ArrayList(Unit) = .empty;
        try main.collectUnits(p.a, p.m, &out);
        return out;
    }

    fn copyOf(p: *const Program, name: []const u8) ?usize {
        for (p.copies.items, 0..) |c, i| if (c.failed == null and std.mem.eql(u8, c.name, name)) return i;
        return null;
    }

    // ---- finding the instances -------------------------------------------

    const Walk = struct {
        p: *Program,
        ctx: *sema.SemContext,
        out: *std.ArrayList(Reach),
        types: std.AutoHashMapUnmanaged(TypeId, void) = .empty,
        calls: u32 = 0,

        fn node(w: *Walk, e: Sexp) !void {
            if (w.ctx.erasureOf(e)) |er| try w.table(e, er);
            if (e != .list) return;
            if (e.isKind(.call)) {
                const first = w.out.items.len;
                try w.call(e);
                for (w.out.items[first..]) |*r| r.call = w.calls;
                w.calls += 1;
            }
            if (w.ctx.typeOf(e)) |ty| try w.typeSeen(ty, w.at(e));
            if (e.isKind(.@"for")) try w.loop(e);
            for (e.items()) |c| {
                if (c == .src) {
                    if (w.ctx.erasureOf(c)) |er| try w.table(c, er);
                    if (w.ctx.bindingTypeOf(c)) |ty| try w.typeSeen(ty, w.at(e));
                } else try w.node(c);
            }
        }

        fn at(w: *Walk, e: Sexp) u32 {
            return w.p.m.parser.span(e).start;
        }

        fn undecided(w: *Walk, pos: u32, why: []const u8) !void {
            try w.out.append(w.p.a, .{ .pos = pos, .why = why });
        }

        /// The call `e`: the generic body it runs, at the types it gives.
        fn call(w: *Walk, e: Sexp) !void {
            const p = w.p;
            const pos = w.at(e);
            var subst: Subst = .{ .a = p.a };
            if (w.ctx.genericCallOf(e)) |gc| try w.bindCall(&subst, e, gc);
            const callee = w.ctx.calleeOf(e);
            if (callee == .src) {
                const id = w.ctx.symbolOf(callee) orelse return;
                const sym = w.ctx.symbols.items[id];
                if (sym.kind != .function) return;
                if (sema.isAlias(sym)) {
                    if (subst.names.items.len > 0) try w.undecided(pos, "a generic of another module");
                    return;
                }
                const d = findBody(p.m, sym.decl_pos) orelse return;
                return w.reach(pos, d, &subst, null, null);
            }
            if (!callee.isKind(.member)) return;
            const mname = lower.leafText(ir.Member.name(callee), p.m.source);
            const obj = ir.Member.object(callee);
            // Through an API: the method the type's conformance names.
            if (w.ctx.dispatchOf(e)) |dis| switch (dis) {
                .direct => {},
                .dynamic => return,
                .static => |s| return w.provided(pos, s.witness, s.method, &subst),
            };
            if (obj == .src) if (w.ctx.symbolOf(obj)) |id| if (w.ctx.symbols.items[id].kind == .module) {
                if (subst.names.items.len > 0) try w.undecided(pos, "a generic of another module");
                return;
            };
            // `H[K].make(x)`: the type written; `x.m()`: the value's.
            const recv = if (w.ctx.instanceOf(obj)) |inst| switch (inst) {
                .type => |t| t,
                .function => return,
            } else blk: {
                const inner = if (obj.isKind(.read) or obj.isKind(.write) or obj.isKind(.move)) ir.get(obj, .operand) else obj;
                break :blk w.ctx.typeOf(inner) orelse {
                    // `H.make(x)`, whose type the arguments give.
                    if (obj == .src) if (w.ctx.symbolOf(obj)) |id| {
                        const f = fieldNamed(w.ctx.symbols.items[id].fields orelse &.{}, mname) orelse return;
                        const d = findBody(p.m, f.decl_pos) orelse return;
                        return w.reach(pos, d, &subst, w.ctx.typeOf(e), null);
                    };
                    return;
                };
            };
            try w.method(pos, recv, mname, &subst);
        }

        /// Method `mname` of a value of type `recv`, the type's own.
        fn method(w: *Walk, pos: u32, recv: TypeId, mname: []const u8, subst: *Subst) !void {
            var ty = w.held(recv);
            while (true) {
                const decl = sema.nominalDecl(w.ctx, ty) orelse return;
                if (fieldNamed(decl.symbol().fields orelse &.{}, mname)) |f| {
                    if (decl.module_id != null) {
                        if (!w.builtin(ty) and (subst.names.items.len > 0 or w.ctx.types.get(ty) == .parameterized_nominal)) try w.undecided(pos, "a generic of another module");
                        return;
                    }
                    const d = findBody(w.p.m, f.decl_pos) orelse return;
                    return w.reach(pos, d, subst, ty, null);
                }
                ty = sema.boxedNominal(w.ctx, ty) orelse return;
            }
        }

        fn held(w: *Walk, ty: TypeId) TypeId {
            var t = ty;
            while (true) switch (w.ctx.types.get(t)) {
                .read_view, .write_view, .shared => |inner| t = inner,
                else => return t,
            };
        }

        /// The method a type gives an API, which a call through the API
        /// reaches: its own, an addition's, or the API's default.
        fn provided(w: *Walk, pos: u32, witness: sema.Witness, mname: []const u8, subst: *Subst) !void {
            const c = switch (witness) {
                .conformance => |c| c,
                .param => return w.undecided(pos, "a call through a bound in a written instance"),
            };
            const found = sema.conformanceOf(w.ctx, .{ .conformance = .{ .module_id = c.module_id, .index = c.index } }) orelse return w.undecided(pos, "a conformance the oracle does not read");
            const member = for (found.conf.members) |x| {
                if (std.mem.eql(u8, x.name, mname)) break x;
            } else return w.undecided(pos, "a conformance the oracle does not read");
            switch (member.from) {
                .own => return w.method(pos, c.ty, mname, subst),
                .added => {
                    if (found.home != @as(*const sema.SemContext, w.ctx)) return w.undecided(pos, "an addition of another module");
                    const f = fieldNamed(found.conf.methods, mname) orelse return;
                    const d = findBody(w.p.m, f.decl_pos) orelse return;
                    return w.reach(pos, d, subst, c.ty, null);
                },
                .default => |ref| {
                    const home = sema.apiContext(w.ctx, ref) orelse return;
                    if (home != @as(*const sema.SemContext, w.ctx)) return w.undecided(pos, "an API's default of another module");
                    const api = sema.apiSymbol(w.ctx, ref) orelse return;
                    const f = fieldNamed(api.fields orelse &.{}, mname) orelse return;
                    const d = findBody(w.p.m, f.decl_pos) orelse return;
                    return w.reach(pos, d, subst, c.ty, ref);
                },
            }
        }

        /// The value `e`, made an object of an API: the object's table holds
        /// every method the API and those it builds on name.
        fn table(w: *Walk, e: Sexp, er: sema.Erasure) !void {
            const pos = w.at(e);
            const c = switch (er.witness) {
                .conformance => |c| c,
                // A generic body as declared: its instances are walked.
                .param => return,
            };
            const found = sema.conformanceOf(w.ctx, .{ .conformance = .{ .module_id = c.module_id, .index = c.index } }) orelse return w.undecided(pos, "a conformance the oracle does not read");
            for (found.conf.members) |x| {
                var none: Subst = .{ .a = w.p.a };
                try w.provided(pos, er.witness, x.name, &none);
            }
        }

        /// A `for` loop over a value of a program's own iterator: its `next`.
        fn loop(w: *Walk, e: Sexp) !void {
            const src = ir.get(e, .source);
            const inner = if (src.isKind(.read) or src.isKind(.write) or src.isKind(.move)) ir.get(src, .operand) else src;
            const ty = w.ctx.typeOf(inner) orelse return;
            var none: Subst = .{ .a = w.p.a };
            if (!w.builtin(w.held(ty))) try w.method(w.at(e), ty, "next", &none);
        }

        /// A type a body holds, and those of its fields. An instance of a
        /// generic type has every method of it, called or not: SPEC refuses
        /// it "at the call or type that makes it".
        fn typeSeen(w: *Walk, ty: TypeId, pos: u32) error{OutOfMemory}!void {
            if (ty == sema.type_invalid) return;
            if ((try w.types.getOrPut(w.p.a, ty)).found_existing) return;
            switch (w.ctx.types.get(ty)) {
                .read_view, .write_view, .shared, .weak, .optional => |inner| try w.typeSeen(inner, pos),
                .fallible => |f| try w.typeSeen(f.ok, pos),
                .slice => |s| try w.typeSeen(s.elem, pos),
                .array => |s| try w.typeSeen(s.elem, pos),
                .results => |rs| for (rs) |r| try w.typeSeen(r, pos),
                .nominal => {
                    const decl = sema.nominalDecl(w.ctx, ty) orelse return;
                    if (decl.module_id != null) return;
                    for (decl.symbol().fields orelse &.{}) |f| {
                        if (!f.is_method) try w.typeSeen(f.ty, pos);
                        for (f.payload orelse &.{}) |x| try w.typeSeen(x.ty, pos);
                    }
                },
                .parameterized_nominal => |pn| {
                    for (pn.args) |a| try w.typeSeen(a, pos);
                    if (w.builtin(ty)) return;
                    const decl = sema.nominalDecl(w.ctx, ty) orelse return;
                    if (decl.module_id != null) return;
                    const sym = decl.symbol();
                    const params = sym.type_params orelse return;
                    if (params.len != pn.args.len) return;
                    const refs = try w.p.a.alloc(sema.SymbolRef, params.len);
                    for (params, refs) |x, *r| r.* = w.ctx.ref(x);
                    const with = try sema.withAssoc(w.ctx, refs, pn.args);
                    const s: sema.TypeSubst = .{ .params = with.params, .args = with.args };
                    for (sym.fields orelse &.{}) |f| {
                        if (f.is_method) {
                            const d = findBody(w.p.m, f.decl_pos) orelse continue;
                            // One with type parameters of its own is no
                            // body until a call gives them.
                            if (!f.is_drop_method and ir.get(d.decl, .tparams) != .nil) continue;
                            var none: Subst = .{ .a = w.p.a };
                            try w.reach(pos, d, &none, ty, null);
                        }
                        if (!f.is_method) try w.typeSeen(try sema.substituteType(w.ctx, f.ty, s), pos);
                        for (f.payload orelse &.{}) |x| try w.typeSeen(try sema.substituteType(w.ctx, x.ty, s), pos);
                    }
                },
                else => {},
            }
        }

        /// A built-in generic, or a type of the prelude, whose methods the
        /// oracle knows by what their signatures say.
        fn builtin(w: *Walk, ty: TypeId) bool {
            return switch (w.ctx.types.get(sema.unwrapViews(w.ctx, ty))) {
                .parameterized_nominal => |pn| sema.isBuiltinGeneric(w.ctx, pn.sym) or lower.rigBuiltin(w.ctx, pn.sym),
                .nominal => false,
                else => true,
            };
        }

        /// The call's own compile-time arguments, by the names the
        /// declaration gives them.
        fn bindCall(w: *Walk, subst: *Subst, e: Sexp, gc: sema.GenericCall) !void {
            const values = w.ctx.ctArgsOf(e);
            for (gc.type_args, 0..) |t, i| {
                if (i < gc.params.len and gc.params[i].sym != sema.symbol_invalid) {
                    try subst.bind(w.ctx, sema.symbolAt(w.ctx, gc.params[i]).name, gc.params[i], t);
                } else if (i < values.len) {
                    const v = values[i];
                    const text = if (v.isKind(.kwarg)) ir.Kwarg.value(v) else v;
                    try subst.values.append(w.p.a, .{ .index = i, .text = diag.textOf(w.p.m.source, w.p.m.parser.span(text)) });
                } else try subst.values.append(w.p.a, .{ .index = i, .text = null });
            }
        }

        /// The call at `pos` runs body `d` at `subst`; `recv` is the type
        /// the body is a method of, and `api` the API whose default it is.
        /// Its instance is written, once, unless nothing in it is generic.
        fn reach(w: *Walk, pos: u32, d: Body, subst: *Subst, recv: ?TypeId, api: ?sema.ApiRef) !void {
            const p = w.p;
            const own = ir.get(d.decl, .tparams);
            const own_params: []const Sexp = if (!d.decl.isKind(.drop_decl) and own != .nil) own.items() else &.{};
            const outer: Sexp = switch (d.owner.kind() orelse .module) {
                .generic_struct, .generic_enum => ir.get(d.owner, .tparams),
                else => .nil,
            };
            const added = d.owner.isKind(.api_add) and ir.ApiAdd.type(d.owner).isKind(.generic_inst);
            if (own_params.len == 0 and outer == .nil and !added and api == null) return;
            // A compile-time function runs in the checker.
            if (rig.isCtFun(d.decl)) return;
            for (subst.values.items) |v| {
                if (v.index >= own_params.len) continue;
                const n = paramName(own_params[v.index], p.m.source) orelse continue;
                const text = v.text orelse return w.undecided(pos, "a compile-time value the call does not write");
                if (!plainValue(text)) return w.undecided(pos, "a compile-time value that is no number");
                try subst.names.append(p.a, .{ .name = n, .text = text });
            }
            if (outer != .nil or added) {
                const ty = recv orelse return w.undecided(pos, "a type the call does not say");
                const pn = switch (w.ctx.types.get(sema.unwrapViews(w.ctx, ty))) {
                    .parameterized_nominal => |pn| pn,
                    else => return w.undecided(pos, "an addition to a type of an unusual form"),
                };
                const names: []const Sexp = if (added) ir.rest(ir.ApiAdd.type(d.owner), .args) else outer.items();
                if (names.len != pn.args.len) return w.undecided(pos, "an addition to a type of an unusual form");
                const params: []const sema.SymbolId = if (added) &.{} else sema.symbolAt(w.ctx, pn.sym).type_params orelse &.{};
                for (names, pn.args, 0..) |n, t, i| {
                    const name = paramName(n, p.m.source) orelse return w.undecided(pos, "an addition to a type of an unusual form");
                    const ref: sema.SymbolRef = if (i < params.len) w.ctx.ref(params[i]) else (try w.addedParam(d, name)) orelse .{};
                    try subst.bind(w.ctx, name, ref, t);
                }
            }
            if (api) |ref| {
                const ty = recv.?;
                const sym = sema.apiSymbol(w.ctx, ref).?;
                const self_ref = w.ctx.ref((sym.type_params orelse return w.undecided(pos, "an API's default the oracle does not read"))[0]);
                try subst.bind(w.ctx, "Self", self_ref, ty);
                // The API's own `Item`. The list grows as it is read.
                for (try p.a.dupe(Subst.Name, subst.names.items)) |n| if (std.mem.startsWith(u8, n.name, "Self.")) {
                    try subst.names.append(p.a, .{ .name = n.name["Self.".len..], .text = n.text, .views = n.views });
                };
            } else if (recv) |ty| try subst.bind(w.ctx, "Self", .{}, sema.unwrapViews(w.ctx, ty));
            for (own_params) |x| {
                const n = paramName(x, p.m.source) orelse return w.undecided(pos, "a compile-time parameter of an unusual form");
                if (subst.get(n) == null) return w.undecided(pos, "a type the call does not say");
            }
            if (subst.unnamed) return w.undecided(pos, "a type with no name in the source");
            const self_text: ?[]const u8 = if (d.owner == .nil) null else blk: {
                if (recv) |ty| break :blk (try spell(p.a, w.ctx, sema.unwrapViews(w.ctx, ty))) orelse return w.undecided(pos, "a type with no name in the source");
                break :blk lower.leafText(ir.get(d.owner, .name), p.m.source);
            };

            var key: std.ArrayList(u8) = .empty;
            try key.appendSlice(p.a, try p.a.print("{d}", .{d.pos}));
            for (subst.names.items) |n| try key.appendSlice(p.a, try p.a.print("|{s}={s}", .{ n.name, n.text }));
            if (p.by_key.get(key.items)) |i| {
                try w.out.append(p.a, .{ .pos = pos, .copy = i });
                return;
            }
            if (p.copies.items.len >= max_copies) return w.undecided(pos, "more instances than the oracle writes");
            const i = p.copies.items.len;
            const name = try p.a.print("{s}{d}", .{ lower.instance_prefix, i });
            const kept = try p.a.create(Subst);
            kept.* = subst.*;
            const form: Form = .{ .m = p.m, .d = d, .s = kept, .self_ty = self_text, .name = name };
            if (try write(p.a, &form) == null) return w.undecided(pos, "a declaration of an unusual form");
            const base_name = if (d.decl.isKind(.drop_decl)) "drop" else lower.leafText(ir.get(d.decl, .name), p.m.source);
            try p.copies.append(p.a, .{
                .name = name,
                .label = try label(p.a, base_name, self_text, subst),
                .decl_pos = d.pos,
                .form = form,
            });
            try p.by_key.put(p.a, key.items, i);
            try w.out.append(p.a, .{ .pos = pos, .copy = i });
        }

        /// The symbol of an addition's type parameter `name`.
        fn addedParam(w: *Walk, d: Body, name: []const u8) !?sema.SymbolRef {
            for (w.ctx.conformances.items) |c| {
                const mine = for (c.methods) |f| {
                    if (f.decl_pos == d.pos) break true;
                } else false;
                if (!mine) continue;
                for (c.params) |s| if (std.mem.eql(u8, w.ctx.symbols.items[s].name, name)) return w.ctx.ref(s);
            }
            return null;
        }
    };

    /// Follow every function's calls until no instance is new.
    fn run(p: *Program) !bool {
        for (0..max_rounds) |round| {
            if (!try p.load()) return false;
            const us = try p.units();
            const before = p.copies.items.len;
            for (us.items) |u| {
                const copy = p.copyOf(u.name);
                if (copy) |i| {
                    if (p.copies.items[i].walked) continue;
                    p.copies.items[i].walked = true;
                } else if (round > 0 or main.isGeneric(u)) continue;
                var out: std.ArrayList(Reach) = .empty;
                var w: Walk = .{ .p = p, .ctx = p.m.sema, .out = &out };
                try w.node(u.decl);
                if (copy) |i| p.copies.items[i].reaches = out else try p.own.put(p.a, u.name, out);
            }
            if (p.copies.items.len == before) return true;
        }
        for (p.copies.items) |*c| if (!c.walked and c.failed == null) {
            c.failed = "instances nested deeper than the oracle writes";
        };
        return p.load();
    }
};

/// The generic body whose own call makes a refused instance, by its name's
/// position, and why it is refused.
const Blame = struct { decl_pos: u32, finding: core.Finding };

/// The answer for a function whose own check gives `own` and whose calls
/// reach `reaches`: refused where any instance on the way is. Where every
/// way to a refused one goes through a generic body whose call writes the
/// instance's types itself (`Go.run` calling `@go(!q)` with a `Words`), the
/// body is what is refused, whoever calls it, and goes in `blamed`.
fn answerOf(p: *Program, m0: *const modules.Module, own: Verdict, reaches: []const Reach, blamed: *std.ArrayList(Blame)) !Answer {
    if (own == .reject) return .{ .verdict = own };
    var seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
    var decided = own == .accept;
    var rules: Rules = .empty;
    const Step = struct { reach: Reach, call: u32, by: ?u32 = null };
    var work: std.ArrayList(Step) = .empty;
    // What only a body's own call makes, once the rest is followed.
    var made: std.ArrayList(Step) = .empty;
    for (reaches) |r| try work.append(p.a, .{ .reach = r, .call = r.pos });
    var next: usize = 0;
    var left: usize = 0;
    var elsewhere = false;
    while (true) {
        const w = if (next < work.items.len) blk: {
            next += 1;
            break :blk work.items[next - 1];
        } else if (left < made.items.len) blk: {
            left += 1;
            break :blk made.items[left - 1];
        } else break;
        const i = w.reach.copy orelse {
            decided = false;
            continue;
        };
        if ((try seen.getOrPut(p.a, i)).found_existing) continue;
        const c = p.copies.items[i];
        if (findBody(m0, c.decl_pos)) |d| strictForms(m0, d.decl, &rules);
        if (c.failed != null) {
            decided = false;
            continue;
        }
        if (c.refused_as_declared or c.known) decided = false else switch (c.verdict) {
            .accept => {},
            .unknown => decided = false,
            .reject => |f| {
                const finding: core.Finding = .{ .rule = f.rule, .pos = w.call, .reason = try p.a.print("its instance `{s}` breaks a rule: {s}", .{ c.label, f.reason }) };
                const by = w.by orelse return .{ .verdict = .{ .reject = finding } };
                try blamed.append(p.a, .{ .decl_pos = by, .finding = finding });
                elsewhere = true;
            },
        }
        for (c.reaches.items) |r| {
            if (try writtenBy(m0, c.decl_pos, r)) |pos| {
                try made.append(p.a, .{ .reach = r, .call = pos, .by = c.decl_pos });
            } else try (if (w.by == null) &work else &made).append(p.a, .{ .reach = r, .call = w.call, .by = w.by });
        }
    }
    if (elsewhere) return .{ .verdict = .{ .unknown = "a generic body it reaches makes a refused instance" }, .stricter = rules };
    return .{ .verdict = if (decided) .accept else null, .stricter = rules };
}

/// The place of the call `r` in the body at `decl_pos` as declared, where
/// that call writes every type its instance is made at; null where a type
/// comes from the body's own instance.
fn writtenBy(m: *const modules.Module, decl_pos: u32, r: Reach) !?u32 {
    const d = findBody(m, decl_pos) orelse return null;
    var left = r.call orelse return null;
    const e = nthCall(d.decl, &left) orelse return null;
    const ctx = m.sema;
    const gc = ctx.genericCallOf(e) orelse return null;
    if (gc.type_args.len == 0) return null;
    for (gc.type_args) |t| if (ctx.typeInfo(t).has_type_var) return null;
    const callee = ctx.calleeOf(e);
    if (callee.isKind(.member) and overParam(ctx, ir.Member.object(callee))) {
        const through = if (ctx.dispatchOf(e)) |x| x.viaApi() else false;
        if (!through) return null;
    }
    return m.parser.span(e).start;
}

/// The call `left` calls after the first in `e`, in the order `Walk.node`
/// meets them: a body's written form has the calls of the body.
fn nthCall(e: Sexp, left: *u32) ?Sexp {
    if (e != .list) return null;
    if (e.isKind(.call)) {
        if (left.* == 0) return e;
        left.* -= 1;
    }
    for (e.items()) |c| if (nthCall(c, left)) |found| return found;
    return null;
}

/// Those a generic body `decl`, refused as declared, has a call for: a
/// bound API's method that `keeps` a view is refused in the body itself.
pub fn rulesOf(m: *const modules.Module, decl: Sexp) Rules {
    var rules: Rules = .empty;
    strictForms(m, decl, &rules);
    return rules;
}

/// Add to `rules` those `e`, a generic body as declared, has a call for.
fn strictForms(m: *const modules.Module, e: Sexp, rules: *Rules) void {
    if (e != .list) return;
    for (e.items()) |c| strictForms(m, c, rules);
    const ctx = m.sema;
    if (e.isKind(.@"for") and overParam(ctx, ir.get(e, .source))) rules.insert(.result);
    if (!e.isKind(.call)) return;
    const callee = ctx.calleeOf(e);
    const value = if (callee == .src) blk: {
        const id = ctx.symbolOf(callee) orelse break :blk false;
        break :blk ctx.symbols.items[id].kind != .function;
    } else if (callee.isKind(.member)) blk: {
        const ty = ctx.typeOf(ir.Member.object(callee)) orelse break :blk false;
        const d = sema.nominalDecl(ctx, ty) orelse break :blk false;
        const name = lower.leafText(ir.Member.name(callee), m.source);
        break :blk for (d.symbol().fields orelse &.{}) |f| {
            if (!f.is_method and std.mem.eql(u8, f.name, name)) break true;
        } else false;
    } else false;
    const through_api = if (ctx.dispatchOf(e)) |d| d.viaApi() else callee.isKind(.member) and overParam(ctx, ir.Member.object(callee));
    if ((value or through_api) and overParam(ctx, e)) rules.insert(.result);
    const writes = callee.isKind(.member) and ir.Member.object(callee).isKind(.write) and overParam(ctx, ir.Member.object(callee)) or for (ir.Call.args(e)) |x| {
        const v = if (x.isKind(.kwarg)) ir.Kwarg.value(x) else x;
        if (overParam(ctx, v) and (v.isKind(.write) or ctx.types.get(ctx.typeOf(v).?) == .write_view)) break true;
    } else false;
    if (!writes) return;
    if (value) rules.insert(.@"function-value");
    const name = if (callee == .src) callee else if (callee.isKind(.member)) ir.Member.name(callee) else return;
    if (name == .src and namesKeeper(m, lower.leafText(name, m.source))) rules.insert(.@"keeps-call");
}

/// Whether `e`'s type holds a type parameter.
fn overParam(ctx: *const sema.SemContext, e: Sexp) bool {
    const ty = ctx.typeOf(e) orelse return false;
    return ctx.typeInfo(ty).has_type_var;
}

/// Whether a function or method called `name` that `keeps` a view is
/// declared here.
fn namesKeeper(m: *const modules.Module, name: []const u8) bool {
    for (ir.Module.decls(m.ir)) |d0| {
        const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
        const one = [_]Sexp{d};
        const members: []const Sexp = switch (d.kind() orelse continue) {
            .fun, .sub => &one,
            .@"struct", .@"enum", .generic_struct, .generic_enum, .api, .api_add => ir.rest(d, .members),
            else => continue,
        };
        for (members) |c0| {
            const c = if (c0.isKind(.@"pub")) ir.Pub.decl(c0) else c0;
            if (!c.isKind(.fun) and !c.isKind(.sub)) continue;
            const n = ir.get(c, .name);
            if (n == .src and ir.get(c, .keeps) != .nil and std.mem.eql(u8, lower.leafText(n, m.source), name)) return true;
        }
    }
    return false;
}

fn fieldNamed(fields: []const sema.Field, name: []const u8) ?sema.Field {
    for (fields) |f| if (f.is_method and !f.is_drop_method and std.mem.eql(u8, f.name, name)) return f;
    return null;
}

/// A function's body in the program's module, with the declaration it is
/// a member of.
const Body = struct { decl: Sexp, owner: Sexp = .nil, pos: u32 };

fn findBody(m: *const modules.Module, pos: u32) ?Body {
    for (ir.Module.decls(m.ir)) |d0| {
        const d = if (d0.isKind(.@"pub")) ir.Pub.decl(d0) else d0;
        switch (d.kind() orelse continue) {
            .fun, .sub => if (at(m, d, pos)) return .{ .decl = d, .pos = pos },
            .@"struct", .@"enum", .generic_struct, .generic_enum, .api, .api_add => for (ir.rest(d, .members)) |c0| {
                const c = if (c0.isKind(.@"pub")) ir.Pub.decl(c0) else c0;
                if (at(m, c, pos)) return .{ .decl = c, .owner = d, .pos = pos };
            },
            else => {},
        }
    }
    return null;
}

/// Whether `d` is a body declared at `pos`: its name's place, or, for a
/// `drop`, any place in it.
fn at(m: *const modules.Module, d: Sexp, pos: u32) bool {
    if (d.isKind(.drop_decl)) {
        const s = m.parser.span(d);
        return pos >= s.start and pos < s.end;
    }
    if (!d.isKind(.fun) and !d.isKind(.sub)) return false;
    const n = ir.get(d, .name);
    return n == .src and n.src.pos == pos and ir.get(d, .body) != .nil;
}

fn paramName(x: Sexp, source: []const u8) ?[]const u8 {
    if (x == .src) return lower.leafText(x, source);
    if (x.isKind(.@":") or x.isKind(.bound)) return lower.leafText(ir.get(x, .name), source);
    if (x.isKind(.kwarg)) return lower.leafText(ir.Kwarg.name(x), source);
    return null;
}

fn plainValue(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |c| if (!std.ascii.isDigit(c) and c != '_') return false;
    return true;
}

/// What each name of a generic declaration stands for in an instance.
const Subst = struct {
    a: std.mem.Allocator,
    names: std.ArrayList(Name) = .empty,
    values: std.ArrayList(struct { index: usize, text: ?[]const u8 }) = .empty,
    /// A type the source can't name is among them.
    unnamed: bool = false,

    /// `views`: the type may hold a view.
    const Name = struct { name: []const u8, text: []const u8, views: bool = false, plain: bool = false };

    fn get(s: *const Subst, name: []const u8) ?[]const u8 {
        for (s.names.items) |n| if (std.mem.eql(u8, n.name, name)) return n.text;
        return null;
    }

    /// `name` is `ty`, and `name.Item` what `ty` gives the associated type.
    fn bind(s: *Subst, ctx: *sema.SemContext, name: []const u8, ref: sema.SymbolRef, ty: TypeId) !void {
        const text = (try spell(s.a, ctx, ty)) orelse {
            s.unnamed = true;
            return;
        };
        var k = kinds.Kinds.init(s.a, ctx, true);
        try s.names.append(s.a, .{ .name = name, .text = text, .views = try mayView(&k, ty), .plain = (try k.of(ty)).kind == .plain });
        if (ref.sym == sema.symbol_invalid) return;
        const with = try sema.withAssoc(ctx, &.{ref}, &.{ty});
        for (with.params[1..], with.args[1..]) |p, t| {
            const of = sema.symbolAt(ctx, p).assoc_of orelse continue;
            const item = (try spell(s.a, ctx, t)) orelse {
                s.unnamed = true;
                return;
            };
            try s.names.append(s.a, .{ .name = try s.a.print("{s}.{s}", .{ name, of.name }), .text = item, .views = try mayView(&k, t), .plain = (try k.of(t)).kind == .plain });
        }
    }
};

fn mayView(k: *kinds.Kinds, ty: TypeId) !bool {
    return (try k.of(ty)).holds_views;
}

/// Type `ty` as this module's source writes it, or null.
fn spell(a: std.mem.Allocator, ctx: *const sema.SemContext, ty: TypeId) error{OutOfMemory}!?[]const u8 {
    if (ty == sema.type_invalid or ctx.typeInfo(ty).has_type_var) return null;
    return switch (ctx.types.get(ty)) {
        .invalid, .unknown, .none_literal, .noreturn, .range, .results, .any_error => null,
        .optional => |o| switch (ctx.types.get(o)) {
            .callable, .read_view, .write_view, .optional, .string_view, .slice => try a.print("({s})?", .{(try spell(a, ctx, o)) orelse return null}),
            .function => null,
            else => try a.print("{s}?", .{(try spell(a, ctx, o)) orelse return null}),
        },
        .read_view => |o| try a.print("?{s}", .{(try spell(a, ctx, o)) orelse return null}),
        .write_view => |o| try a.print("!{s}", .{(try spell(a, ctx, o)) orelse return null}),
        .callable => |f| try a.print("?{s}", .{(try spell(a, ctx, f)) orelse return null}),
        .slice => |s| try a.print("[]{s}", .{(try spell(a, ctx, s.elem)) orelse return null}),
        .shared => |o| switch (ctx.types.get(o)) {
            .function => try a.print("*{s}", .{(try spell(a, ctx, o)) orelse return null}),
            else => try sema.formatTypeIn(ctx, a, ty),
        },
        .parameterized_nominal => |pn| blk: {
            const text = try sema.formatTypeIn(ctx, a, ty);
            const open = std.mem.findScalar(u8, text, '[') orelse break :blk text;
            if (pn.inline_len > 0 or std.mem.find(u8, text[0..open], "std.") != null or text[0] == '^') break :blk if (text[0] == '^') text else null;
            var out: std.ArrayList(u8) = .empty;
            try out.appendSlice(a, text[0 .. open + 1]);
            for (pn.args, 0..) |x, i| {
                if (i > 0) try out.appendSlice(a, ", ");
                try out.appendSlice(a, (try spell(a, ctx, x)) orelse return null);
            }
            try out.append(a, ']');
            break :blk out.items;
        },
        else => blk: {
            const text = try sema.formatTypeIn(ctx, a, ty);
            break :blk if (std.mem.find(u8, text, "std.") != null or std.mem.find(u8, text, "<") != null) null else text;
        },
    };
}

fn label(a: std.mem.Allocator, name: []const u8, self: ?[]const u8, s: *const Subst) ![]const u8 {
    if (self) |t| return a.print("{s}.{s}", .{ t, name });
    var args: std.ArrayList(u8) = .empty;
    for (s.names.items) |n| {
        if (std.mem.findScalar(u8, n.name, '.') != null) continue;
        if (args.items.len > 0) try args.appendSlice(a, ", ");
        try args.appendSlice(a, n.text);
    }
    return a.print("{s}[{s}]", .{ name, args.items });
}

/// Whether `text` names something of `s` whose type may hold a view.
fn mentions(s: *const Subst, text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        if (!std.ascii.isAlphanumeric(text[i]) and text[i] != '_') {
            i += 1;
            continue;
        }
        const from = i;
        while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) i += 1;
        if (from > 0 and text[from - 1] == '.') continue;
        for (s.names.items) |n| {
            const root = n.name[0 .. std.mem.findScalar(u8, n.name, '.') orelse n.name.len];
            if (n.views and std.mem.eql(u8, root, text[from..i])) return true;
        }
    }
    return false;
}

/// `form`'s body as an ordinary function, each name of its types replaced; a
/// method's self is its first parameter. Null where the declaration has no
/// form this reads.
///
/// A generic signature says by its types alone what a call may keep and give
/// back of a `T`: a `T` result may view what any `T` it was given views. At
/// written-out types only `from` and `keeps` say so, and the clauses here
/// name each parameter whose type names one that may hold a view.
fn write(a: std.mem.Allocator, form: *const Form) !?[]const u8 {
    const m = form.m;
    const d = form.d;
    const src = m.source;
    const span = m.parser.span(d.decl);
    // From the start of its line, for its column.
    var line = span.start;
    while (line > 0 and src[line - 1] != '\n') line -= 1;
    var col: usize = 0;
    while (line + col < src.len and src[line + col] == ' ') col += 1;
    const is_drop = d.decl.isKind(.drop_decl);
    var i: usize = if (is_drop) line + col else ir.get(d.decl, .name).src.pos;
    while (i < src.len and (std.ascii.isAlphanumeric(src[i]) or src[i] == '_')) i += 1;
    if (i < src.len and src[i] == '[') i = matching(src, i) orelse return null;
    if (i >= src.len or src[i] != '(') return null;
    const close = matching(src, i) orelse return null;

    // The declaration's lines: those after its first that are deeper than
    // it, or blank.
    var head = close;
    while (head < src.len and src[head] != '\n') head += 1;
    var end = head;
    while (end < src.len) {
        const from = end + 1;
        var k = from;
        while (k < src.len and src[k] == ' ') k += 1;
        const blank = k >= src.len or src[k] == '\n';
        if (!blank and k - from <= col) break;
        end = k;
        while (end < src.len and src[end] != '\n') end += 1;
    }

    // A type that is no plain name is written once, as an alias.
    var out: std.ArrayList(u8) = .empty;
    var s: Subst = .{ .a = a };
    for (form.s.names.items, 0..) |n, k| {
        const simple = for (n.text) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.') break false;
        } else true;
        if (simple) {
            try s.names.append(a, n);
            continue;
        }
        const alias = try a.print("Ty_{s}_{d}", .{ form.name, k });
        try out.appendSlice(a, try a.print("type {s} = {s}\n\n", .{ alias, n.text }));
        try s.names.append(a, .{ .name = n.name, .text = alias, .views = n.views });
    }

    const word = if (is_drop or d.decl.isKind(.sub)) "sub" else "fun";
    try out.appendSlice(a, try a.print("{s} {s}(", .{ word, form.name }));
    // The parameters a result of a `T` may view by its type, and those whose
    // `T` the body may store.
    var given: std.ArrayList([]const u8) = .empty;
    var stored: std.ArrayList([]const u8) = .empty;
    var params = std.mem.trim(u8, src[i + 1 .. close - 1], " \n");
    if (params.len > 0) {
        const sigil: ?u8 = if (params[0] == '@') 0 else if (params.len > 1 and params[1] == '@') params[0] else null;
        if (sigil) |c| {
            const ty = form.self_ty orelse return null;
            params = params[if (c == 0) 1 else 2..];
            const mark: []const u8 = switch (c) {
                '!' => "!",
                '<' => "",
                0, '?' => "?",
                else => return null,
            };
            try out.appendSlice(a, try a.print("{s}: {s}{s}", .{ self_name, mark, s.get("Self") orelse ty }));
            try given.append(a, self_name);
            if (c == '<' and mentions(&s, "Self")) try stored.append(a, self_name);
        }
    }
    try rewrite(a, params, &s, 0, &out);
    try out.append(a, ')');
    const decl_params: Sexp = if (is_drop) .nil else ir.get(d.decl, .params);
    if (decl_params != .nil) for (decl_params.items()) |x| {
        const n = sema.paramNameNode(x) orelse continue;
        if (n != .src or lower.leafText(n, src)[0] == '@') continue;
        const at_x = m.parser.span(x);
        const text = src[at_x.start..at_x.end];
        try given.append(a, lower.leafText(n, src));
        const ty = std.mem.trim(u8, text[(std.mem.findScalar(u8, text, ':') orelse text.len - 1) + 1 ..], " ");
        const view = ty.len > 0 and (ty[0] == '?' or ty[0] == '!' or std.mem.startsWith(u8, ty, "[]"));
        if (!view and mentions(&s, text)) try stored.append(a, lower.leafText(n, src));
    };

    // The rest of the first line: the result, and its clauses.
    var first = src[close..head];
    if (std.mem.find(u8, first, " #")) |c| first = first[0..c];
    const keeps_at = std.mem.find(u8, first, " keeps ");
    const from_at = std.mem.find(u8, first, " from ");
    const result = first[0..@min(from_at orelse first.len, keeps_at orelse first.len)];
    try rewrite(a, result, &s, 0, &out);
    if (!form.no_from and result.len > 0) {
        const named = if (from_at) |k| first[k + " from ".len .. if (keeps_at) |q| (if (q > k) q else first.len) else first.len] else "";
        try clause(a, " from ", named, if (from_at == null and mentions(&s, result)) given.items else &.{}, form.not_from.items, &s, &out);
    }
    if (!form.no_keeps) {
        const named = if (keeps_at) |k| first[k + " keeps ".len .. if (from_at) |q| (if (q > k) q else first.len) else first.len] else "";
        try clause(a, " keeps ", named, stored.items, form.not_kept.items, &s, &out);
    }
    try rewrite(a, src[head..end], &s, col, &out);
    return out.items;
}

/// A clause naming what the declaration's does, `named`, and `given`, less
/// those in `not`.
fn clause(a: std.mem.Allocator, word: []const u8, named: []const u8, given: []const []const u8, not: []const []const u8, s: *const Subst, out: *std.ArrayList(u8)) !void {
    var names: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, named, ", ");
    while (it.next()) |n| {
        var text: std.ArrayList(u8) = .empty;
        try rewrite(a, n, s, 0, &text);
        try names.append(a, text.items);
    }
    for (given) |g| {
        const have = for (names.items) |n| {
            if (std.mem.eql(u8, n, g)) break true;
        } else false;
        if (!have) try names.append(a, g);
    }
    var any = false;
    for (names.items) |n| {
        const root = n[0 .. std.mem.findScalar(u8, n, '.') orelse n.len];
        const out_of_it = for (not) |x| {
            if (std.mem.eql(u8, x, n) or std.mem.eql(u8, x, root)) break true;
        } else false;
        if (out_of_it) continue;
        try out.appendSlice(a, if (any) ", " else word);
        try out.appendSlice(a, n);
        any = true;
    }
}

/// The place after the bracket that closes the one at `i`.
fn matching(src: []const u8, i: usize) ?usize {
    var depth: usize = 0;
    var k = i;
    while (k < src.len) : (k += 1) switch (src[k]) {
        '(', '[', '{' => depth += 1,
        ')', ']', '}' => {
            depth -= 1;
            if (depth == 0) return k + 1;
        },
        '"' => {
            k += 1;
            while (k < src.len and src[k] != '"') : (k += 1) if (src[k] == '\\') {
                k += 1;
            };
        },
        '#' => while (k + 1 < src.len and src[k + 1] != '\n') {
            k += 1;
        },
        else => {},
    };
    return null;
}

/// `text` with each name of `s` replaced and `@` read as the parameter
/// `self__`, `col` columns to the left, in a string only inside `{...}`.
fn rewrite(a: std.mem.Allocator, text: []const u8, s: *const Subst, col: usize, out: *std.ArrayList(u8)) error{OutOfMemory}!void {
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '\n') {
            try out.append(a, c);
            i += 1;
            var k: usize = 0;
            while (k < col and i < text.len and text[i] == ' ') : (k += 1) i += 1;
        } else if (c == '#') {
            while (i < text.len and text[i] != '\n') i += 1;
        } else if (c == '\'') {
            const from = i;
            i += 1;
            while (i < text.len and text[i] != '\'' and text[i] != '\n') i += if (text[i] == '\\') 2 else 1;
            i = @min(i + 1, text.len);
            try out.appendSlice(a, text[from..i]);
        } else if (c == '"') {
            try out.append(a, c);
            i += 1;
            while (i < text.len and text[i] != '"') {
                if (text[i] == '\\' and i + 1 < text.len) {
                    try out.appendSlice(a, text[i .. i + 2]);
                    i += 2;
                } else if (text[i] == '{') {
                    const end = matching(text, i) orelse text.len;
                    if (end - i < 2) {
                        try out.append(a, text[i]);
                        i += 1;
                        continue;
                    }
                    try out.append(a, '{');
                    try rewrite(a, text[i + 1 .. end - 1], s, 0, out);
                    try out.append(a, '}');
                    i = end;
                } else {
                    try out.append(a, text[i]);
                    i += 1;
                }
            }
            if (i < text.len) {
                try out.append(a, '"');
                i += 1;
            }
        } else if (c == '@') {
            try out.appendSlice(a, self_name);
            i += 1;
            if (i < text.len and (std.ascii.isAlphabetic(text[i]) or text[i] == '_')) try out.append(a, '.');
        } else if (std.ascii.isAlphanumeric(c) or c == '_') {
            const from = i;
            while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) i += 1;
            const word = text[from..i];
            // A member's name, or an argument's, is no parameter.
            const member = from > 0 and (text[from - 1] == '.' or text[from - 1] == '@');
            const named = i < text.len and text[i] == ':';
            const to = if (member or named) null else s.get(word);
            if (to) |t| {
                // `S.Item`, whole.
                if (i + 1 < text.len and text[i] == '.') {
                    var k = i + 1;
                    while (k < text.len and (std.ascii.isAlphanumeric(text[k]) or text[k] == '_')) k += 1;
                    if (s.get(try a.print("{s}{s}", .{ word, text[i..k] }))) |item| {
                        try out.appendSlice(a, item);
                        i = k;
                        continue;
                    }
                }
                try out.appendSlice(a, t);
            } else try out.appendSlice(a, word);
        } else {
            try out.append(a, c);
            i += 1;
        }
    }
}

/// The written forms test/oracle/generic-diff lists, each `program\x00NAME`,
/// NAME a generic function's or its type's.
pub const Known = std.StringHashMapUnmanaged(void);

/// The verdict of each of the root module's functions that is no generic
/// body, with every instance it reaches; null where the program makes
/// none, or the oracle can't read it this way.
pub fn check(a: std.mem.Allocator, io: std.Io, name: []const u8, path: []const u8, known: *const Known, m0: *const modules.Module) !?Result {
    if (m0.parts.len > 0 or !m0.own_ran) return null;
    var p: Program = .{ .a = a, .io = io, .path = path, .base = m0.source };
    if (!try p.run()) return null;
    var res: Result = .{};
    var any = false;
    var it = p.own.valueIterator();
    while (it.next()) |r| any = any or r.items.len > 0;
    if (!any) return null;

    lower.setProgram(p.graph.modules.items);
    lower.instances_written = true;
    defer lower.instances_written = false;
    const us = try p.units();
    for (p.copies.items) |*c| {
        const d = findBody(m0, c.decl_pos) orelse continue;
        const of = if (d.owner == .nil) d.decl else d.owner;
        if (!of.isKind(.drop_decl) and !of.isKind(.api_add))
            c.known = known.contains(try std.mem.concat(a, u8, &.{ name, "\x00", lower.leafText(ir.get(of, .name), m0.source) }));
        const span = m0.parser.span(d.decl);
        for (m0.sema.diagnostics.items) |x| {
            if (x.severity == .@"error" and x.module == 0 and x.pos >= span.start and x.pos < span.end) c.refused_as_declared = true;
        }
    }
    for (us.items) |u| if (p.copyOf(u.name)) |i| {
        // At plain data alone, the body as declared is the whole check: no
        // `T` in it owns or views anything.
        const plain = for (p.copies.items[i].form.s.names.items) |n| {
            if (!n.plain) break false;
        } else true;
        p.copies.items[i].verdict = if (plain) .accept else try main.decide(a, p.m, u, null);
        res.written += 1;
    };
    for (p.copies.items) |c| {
        const why = if (c.failed) |x| x else if (c.refused_as_declared)
            "its body is refused as declared"
        else if (c.known and c.verdict == .reject)
            "its written form is refused for more than the instance needs (test/oracle/generic-diff)"
        else if (c.verdict == .unknown) c.verdict.unknown else continue;
        try res.undecided.append(a, why);
    }
    var blamed: std.ArrayList(Blame) = .empty;
    for (us.items) |u| {
        const reaches = p.own.get(u.name) orelse continue;
        if (reaches.items.len == 0) continue;
        const own = try main.decide(a, p.m, u, null);
        for (reaches.items) |r| if (r.copy == null) try res.undecided.append(a, r.why);
        try res.answers.put(a, u.name, try answerOf(&p, m0, own, reaches.items, &blamed));
    }
    // Each body blamed is one of the program's functions, so a program with
    // a refused instance has a refused function.
    for (blamed.items) |b| {
        const at_decl = p.m.parser.span(findBody(p.m, b.decl_pos).?.decl).start;
        const unit = for (us.items) |u| {
            if (p.copyOf(u.name) == null and p.m.parser.span(u.decl).start == at_decl) break u;
        } else unreachable;
        try res.answers.put(a, unit.name, .{ .verdict = .{ .reject = b.finding } });
    }
    return res;
}
