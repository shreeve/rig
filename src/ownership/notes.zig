//! Messages: diagnostics, and the notes that name both ends of a view
//! (where it was made, and where it is still used).

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const lowering = @import("../lower.zig");
const sema = @import("../sema.zig");
const diag = @import("../diag.zig");
const fixits = @import("../fixits.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const TypeId = sema.TypeId;
const SymbolId = sema.SymbolId;
const Error = std.mem.Allocator.Error;
const state = @import("state.zig");
const live = @import("live.zig");
const transfer = @import("transfer.zig");
const rules = @import("rules.zig");
const exits = @import("exits.zig");
const generic = @import("generic.zig");
const types = @import("types.zig");
const Checker = state.Checker;
const Flow = state.Flow;
const Loan = state.Loan;
const Owning = state.Owning;
const PathId = state.PathId;
const Reader = state.Reader;
const Sink = state.Sink;
const Value = state.Value;
const Var = state.Var;
const VarId = state.VarId;
const hasLoanFrom = state.hasLoanFrom;
const whole_path = state.whole_path;

/// Why `<` cannot leave a part that copies done (`MoveSource.part`).
pub const part_copies_rule = "cannot move out of `{s}`: it copies, so `<` would leave it as it was; remove the `<` to copy it";

/// Why a module's constant cannot be moved or dropped.
pub const module_level_rule = "cannot {s} module-level `{s}` inside a function; later calls would still use it";

/// What a loop's element is, after its name in a diagnostic.
pub const loop_elem = "an element of the List the loop walks, which keeps it";

/// `loop_elem`, and what to write for an element kept past the loop, its
/// name given twice more.
pub const loop_view_rule = loop_elem ++ ": write `?{s}` to keep a view of it, or `+{s}` to clone it";

/// The article before a type's name in a message: "an `Int`", "an
/// `R`" (said "ar").
pub fn article(name: []const u8) []const u8 {
    if (name.len == 0) return "a";
    if (name.len == 1 or !std.ascii.isLower(name[1])) return switch (name[0]) {
        'A', 'E', 'F', 'H', 'I', 'L', 'M', 'N', 'O', 'R', 'S', 'X' => "an",
        else => "a",
    };
    return switch (name[0]) {
        'A', 'E', 'I', 'O', 'a', 'e', 'i', 'o' => "an",
        else => "a",
    };
}

// -----------------------------------------------------------------------------
// Diagnostics
// -----------------------------------------------------------------------------

pub fn err(self: *Checker, pos: u32, comptime fmt: []const u8, args: anytype) Error!void {
    return errSpan(self, .{ .start = pos, .end = pos }, fmt, args);
}

/// An error at `pos` that loan `l` blocks, with both its ends.
pub fn errLoan(self: *Checker, pos: u32, l: Loan, comptime fmt: []const u8, args: anytype) Error!void {
    try err(self, pos, fmt, args);
    try noteEnds(self, l, pos);
}

/// Both ends of loan `l`, which blocks what is done at `pos`.
pub fn noteEnds(self: *Checker, l: Loan, pos: u32) Error!void {
    try noteLoan(self, l);
    try noteStillUsed(self, l, pos);
}

/// An error about `node`, reported at its span.
pub fn errAt(self: *Checker, node: Sexp, comptime fmt: []const u8, args: anytype) Error!void {
    return errSpan(self, span(self, node), fmt, args);
}

/// A bound on the checker's work is hit at `pos`, by `what` there:
/// the program is rejected, never accepted unchecked.
pub fn tooComplex(self: *Checker, pos: u32, what: []const u8) Error!void {
    return err(self, pos, "this {s} is too complex for the ownership checker; split it into smaller functions", .{what});
}

pub fn errSpan(self: *Checker, at: diag.Span, comptime fmt: []const u8, args: anytype) Error!void {
    self.last_err_kept = false;
    self.errors_found += 1;
    if (self.quiet > 0) return;
    const msg = try self.gpa.print(fmt, args);
    for (self.diagnostics.items) |d| {
        if (d.severity == .@"error" and d.pos == at.start and std.mem.eql(u8, d.message, msg)) {
            self.gpa.free(msg);
            return;
        }
    }
    try self.diagnostics.append(self.gpa, .{ .severity = .@"error", .pos = at.start, .end = at.end, .message = msg });
    self.last_err_kept = true;
}

pub fn note(self: *Checker, pos: u32, comptime fmt: []const u8, args: anytype) Error!void {
    return noteIn(self, 0, pos, fmt, args);
}

/// A note at `pos` in module `module_id`'s source (0 for this one).
pub fn noteIn(self: *Checker, module_id: u32, pos: u32, comptime fmt: []const u8, args: anytype) Error!void {
    if (self.quiet > 0 or !self.last_err_kept) return;
    const msg = try self.gpa.print(fmt, args);
    try self.diagnostics.append(self.gpa, .{ .severity = .note, .pos = pos, .message = msg, .module = module_id });
}

/// Where the step of `while` loop `node` runs: after its body.
pub fn stepAt(self: *const Checker, node: Sexp) u32 {
    return extent(self, ir.While.body(node)).hi +| 1;
}

/// The first and last leaf positions in `s`, every one where its
/// span puts it: a hidden leaf a rewrite padded past the source's end
/// (a chain's names, a closure's padded parameter) stands at its
/// home in the source (`Parser.span`), so no scope, statement, or
/// loop ends past every use. `lo > hi` when it has none.
pub fn extent(self: *const Checker, s: Sexp) Extent {
    switch (s) {
        .src => |leaf| {
            const at = if (leaf.pos < self.source.len) leaf.pos else startOf(self, s);
            return .{ .lo = at, .hi = at };
        },
        .list => |l| {
            const key = @intFromPtr(l.ptr);
            const slot = &self.extents[(key >> 4) % extent_slots];
            if (l.len >= 3 and slot.key == key and slot.len == l.len) return slot.ext;
            var lo: u32 = std.math.maxInt(u32);
            var hi: u32 = 0;
            for (s.items()) |c| {
                const e = extent(self, c);
                if (e.hi < e.lo) continue;
                lo = @min(lo, e.lo);
                hi = @max(hi, e.hi);
            }
            const ext: Extent = .{ .lo = lo, .hi = hi };
            if (l.len >= 3) slot.* = .{ .key = key, .len = l.len, .ext = ext };
            return ext;
        },
        else => return .{ .lo = std.math.maxInt(u32), .hi = 0 },
    }
}

pub const Extent = struct { lo: u32, hi: u32 };

/// A list's extent, by its items' address and count (`Checker.extents`).
pub const ExtentSlot = struct { key: usize = 0, len: u32 = 0, ext: Extent = .{ .lo = 0, .hi = 0 } };
pub const extent_slots = 1021;

/// The source range of a node: its span from the parser.
pub fn span(self: *const Checker, node: Sexp) diag.Span {
    return self.sema.span(node);
}

/// Where a node starts in the source.
pub fn startOf(self: *const Checker, node: Sexp) u32 {
    return span(self, node).start;
}

/// Note pointing at the move or drop that invalidated `v`.
pub fn noteInvalidated(self: *Checker, id: VarId, use_pos: u32) Error!void {
    const v = self.vars.items[id];
    const f = self.flows.items[id];
    // `>t` takes the task it waits for.
    const waited = f.status != .dropped and f.at > 0 and f.at <= self.source.len and self.source[f.at - 1] == '>' and if (v.ty) |t| sema.isTask(self.sema, t) or sema.isTaskSet(self.sema, t) else false;
    const what = if (f.status == .dropped) "dropped" else if (waited) "waited for" else "moved";
    const why = if (waited) "; a wait takes what it waits for, so it waits once" else "";
    try note(self, f.at, "`{s}` was {s} here{s}{s}", .{ try varText(self, v), what, prevIteration(self, f.at, use_pos), why });
}

/// ", in a previous iteration of the loop" where what happened at `at`
/// is seen at `pos` only on the loop's next pass, else "". Deferred
/// code runs after the code that follows it, and a loop's step after
/// its body.
pub fn prevIteration(self: *const Checker, at: u32, pos: u32) []const u8 {
    return if (self.loop != null and at >= (self.step_at orelse pos) and !self.in_defer) ", in a previous iteration of the loop" else "";
}

pub fn noteLoan(self: *Checker, loan: Loan) Error!void {
    if (self.quiet > 0 or !self.last_err_kept) return;
    const viewed = try pathText(self, loan.root, loan.path);
    if (loan.place_hold) {
        try note(self, loan.pos, "a view of `{s}` is made here, and the place is found up to each index before the index runs", .{viewed});
    } else if (loan.held_read != .none) {
        try note(self, loan.pos, "`{s}` read here: the value shares its storage, and {s}", .{ viewed, heldUse(loan.held_read) });
    } else if (loan.reserved) {
        try note(self, loan.pos, "a write view of `{s}` is made here, as `self`, which is read until the call starts", .{viewed});
    } else if (loan.read_of_write) {
        try note(self, loan.pos, "a write view of `{s}` is made here, and kept as a read view by a value that only reads it", .{viewed});
    } else if (self.kept_views.get(loan.pos)) |k| {
        try note(self, loan.pos, "a {s} view of `{s}` is made here, and `{s}` keeps it in `{s}` (its signature says `keeps {s}`), so the view lasts while `{s}` is used", .{ viewWord(self, loan), viewed, k.callee, k.holder, k.param, k.holder });
    } else try note(self, loan.pos, "a {s} view of `{s}` is made here", .{ viewWord(self, loan), viewed });
}

/// How what reads a value in place uses it, after the operands that
/// follow it run.
pub fn heldUse(reader: Reader) []const u8 {
    return switch (reader) {
        .none, .argument => "the call uses it after its later arguments run",
        .self => "the call uses it as `self` after its arguments run",
        .callee => "the call runs it after its arguments run",
        .operand => "the operator uses it after its right operand runs",
        .base => "it is indexed after its index runs",
    };
}

/// How a message names the view loan `l` records, by the sigil
/// written: a cell's `!c` is a write view though its loan is a read
/// loan, and a write self is one though it is read until its call
/// starts. A result that only reads what `!v` gave it is a read view.
pub fn viewWord(self: *const Checker, l: Loan) []const u8 {
    if (l.kind == .write or l.reserved) return "write";
    if (l.read_of_write) return "read";
    return if (bangAt(self, l.pos)) "write" else "read";
}

/// Whether `!` is written at `pos`, or just before it: a loan's
/// position is its sigil's (a write self) or its operand's, which the
/// sigil touches.
pub fn bangAt(self: *const Checker, pos: u32) bool {
    if (pos < self.source.len and self.source[pos] == '!') return true;
    return pos > 0 and pos <= self.source.len and self.source[pos - 1] == '!';
}

/// How a message names the view loan `l` records, after a use of
/// place `path` of the same var: `a read view of it`, or `a write
/// view of `p.a`` when that view is of another place.
pub fn viewOfText(self: *Checker, l: Loan, path: PathId) Error![]const u8 {
    return self.arena().print("a {s} view of {s}", .{ viewWord(self, l), try viewedText(self, l, path) });
}

/// How a message names what loan `l` is on, after a use of place
/// `path` of the same var: `it`, or the place `l` is on where that is
/// another.
pub fn viewedText(self: *Checker, l: Loan, path: PathId) Error![]const u8 {
    if (l.path == path) return "it";
    return self.arena().print("`{s}`", .{try pathText(self, l.root, l.path)});
}

// -----------------------------------------------------------------------------
// Where a view is still used: a conflict's second note
// -----------------------------------------------------------------------------

/// Note the other end of the view loan `l` records, which blocks
/// what is done at `at`: the use that keeps it in force. That is
/// the next use, after `at`, of what holds it, for a task its wait;
/// or the drop, at the end of its scope, of a task or of a value
/// whose `drop` body reads it; or the `task.select` whose arms hold
/// it. It mirrors `holderLive`, which decided the view is in force,
/// and reads only what the walk keeps anyway (the body's flow), so a
/// program without errors pays nothing for it.
pub fn noteStillUsed(self: *Checker, l: Loan, at: u32) Error!void {
    if (self.quiet > 0 or !self.last_err_kept) return;
    if (l.place_hold or l.held_read != .none) return;
    if (holderOf(self, l)) |h| return noteHolderUse(self, h, l, at, 0);
    return noteStmtUse(self, l, at);
}

/// The var whose value holds loan `l` and is still live after the
/// current point, as `findLoan` found it.
pub fn holderOf(self: *const Checker, l: Loan) ?VarId {
    for (self.flows.items, 0..) |f, h| {
        for (f.loans) |x| if (x.root == l.root and x.path == l.path and x.pos == l.pos and x.kind == l.kind and !x.ext) {
            if (live.holderLive(self, @intCast(h), null)) return @intCast(h);
            break;
        };
    }
    return null;
}

/// `noteStillUsed` for loan `l`, which the statement in flight holds:
/// the `task.select` whose arms hold it, or the call that takes it,
/// which runs after its arguments. A view made before the statement
/// came into it in a var's value, written as an argument.
pub fn noteStmtUse(self: *Checker, l: Loan, at_sigil: u32) Error!void {
    const stmt = self.cur_stmt;
    if (stmt == .nil) return;
    // A position may be a sigil's, before the leaf it touches.
    var at = at_sigil;
    while (at < self.source.len and std.mem.findScalar(u8, "!?<+~>*^-", self.source[at]) != null) at += 1;
    if (selectWith(self, stmt, at, l.pos)) |sel|
        return note(self, startOf(self, sel), "still used here: `{s}` makes every arm before it runs one, and each arm's views last until it returns", .{selectName(self, sel)});
    const sp = span(self, stmt);
    const inside = l.pos >= sp.start and l.pos < sp.end;
    const made = if (inside) l.pos else carrierIn(self, stmt, l) orelse return;
    const call = callWith(self, stmt, made, at, !inside) orelse return;
    const callee = ir.Call.callee(call);
    const pos = if (callee.isKind(.member)) startOf(self, ir.Member.name(callee)) else startOf(self, callee);
    try note(self, pos, "still used here, by the call, which runs after its arguments", .{});
}

/// The innermost call in `node` that has positions `a` and `b` in
/// it; when `direct`, `a` must be the last leaf of its self or of
/// an argument.
pub fn callWith(self: *const Checker, node: Sexp, a: u32, b: u32, direct: bool) ?Sexp {
    if (node != .list) return null;
    const sp = span(self, node);
    if (a < sp.start or a >= sp.end or b < sp.start or b >= sp.end) return null;
    for (node.items()) |c| if (callWith(self, c, a, b, direct)) |call| return call;
    if (!node.isKind(.call)) return null;
    if (!direct) return node;
    const callee = ir.Call.callee(node);
    if (callee.isKind(.member) and extent(self, ir.Member.object(callee)).hi == a) return node;
    for (ir.Call.args(node)) |arg| if (extent(self, arg).hi == a) return node;
    return null;
}

/// The leaf in `node` of a var whose value carried loan `l` into the
/// statement: it holds the loan still, or moved there.
pub fn carrierIn(self: *const Checker, node: Sexp, l: Loan) ?u32 {
    switch (node) {
        .src => |leaf| {
            const sym = self.sema.symbolOf(node) orelse return null;
            for (self.vars.items, self.flows.items) |v, f| if (v.sym != null and v.sym.? == sym) {
                if (f.status == .moved and f.at <= leaf.pos and f.at +| 1 >= leaf.pos) return leaf.pos;
                for (f.loans) |x| if (x.root == l.root and x.pos == l.pos) return leaf.pos;
            };
            return null;
        },
        .list => {
            for (node.items()) |c| if (carrierIn(self, c, l)) |p| return p;
            return null;
        },
        else => return null,
    }
}

/// `noteStillUsed` for loan `l`, which var `h` holds: the next use of
/// `h`, the deferred code or the caller that uses it, its drop, the
/// loop that reads it again, or where what views `h` in turn is
/// still used.
pub fn noteHolderUse(self: *Checker, h: VarId, l: Loan, at: u32, depth: u8) Error!void {
    if (depth > 16) return;
    const ctx = self.sema;
    const v = self.vars.items[h];
    if (v.call_held) return noteStmtUse(self, l, at);
    if (v.kind == .hidden and !v.temp_value and v.arm_of.len == 0 and v.erased_of.len == 0) {
        // The source a loop walks, held while it runs: it takes its
        // next element from it.
        var lp = self.loop;
        while (lp) |c| : (lp = c.parent) {
            if (!c.is_loop) continue;
            const body = if (c.node.isKind(.@"for")) ir.For.body(c.node) else if (c.node.isKind(.@"while")) ir.While.body(c.node) else continue;
            if (v.decl >= startOf(self, c.node) and v.decl < extent(self, body).lo)
                return note(self, startOf(self, c.node), "still used here, by the loop, which takes its next element from it", .{});
        }
        // What a `match` holds of its subject while it chooses an arm:
        // it reads the subject again after a guard (`walkMatch`).
        if (v.name.len == 0 and afterMatch(self, v.decl))
            return note(self, v.decl, "still used here, by the `match`, which reads its subject again after a guard to test the next arm", .{});
    }
    if (!v.temp_value and v.kind != .hidden and !self.isGlobal(h)) if (v.sym) |sym| {
        if (nextUse(self, v, sym, at)) |next| {
            const u = next.pos;
            // A task's use is its wait, `>t`: point at the wait.
            const wait = u > 0 and u <= self.source.len and self.source[u - 1] == '>' and if (v.ty) |ty| sema.isTask(ctx, ty) or sema.isTaskSet(ctx, ty) else false;
            if (next.ahead) return note(self, if (wait) u - 1 else u, "still used here", .{});
            if (inDeferred(self, u)) return note(self, u, "still used here, in deferred code, which runs at the end of its scope", .{});
            return note(self, u, "still used here, in the next iteration of the loop", .{});
        }
        if (v.kind == .param)
            return note(self, v.decl, "still used by the caller, through `{s}`, after the function returns", .{v.name});
    };
    // A value that owns what it holds uses its views where it is
    // dropped only through a `drop` body; a task's waits for its call.
    const owns = !v.payload_view and !v.loop_view and v.ref == .none;
    if (owns and v.name.len > 0) if (v.ty) |ty| if (sema.dropRunsBody(ctx, ty) != .no) {
        if (scopeEnd(self, h)) |e| {
            if (sema.isTaskSet(ctx, ty))
                return note(self, e, "`{s}` is dropped here, at the end of its scope, and waits for its tasks, which still use the view", .{v.name});
            if (sema.isTask(ctx, ty))
                return note(self, e, "`{s}` is dropped here, at the end of its scope, and waits for its task, which still uses the view", .{v.name});
            return note(self, e, "`{s}` is dropped here, at the end of its scope, and its `drop` body could still read the view", .{v.name});
        }
    };
    // Through a live var that views `h`, or the statement in flight.
    if (live.liveViewer(self, h, null, depth)) |w| return noteHolderUse(self, w.holder, w.loan, at, depth + 1);
    for (self.temps.items) |x| if (x.root == h) {
        if (x.held_read != .none) return note(self, x.pos, "still used here: {s}", .{heldUse(x.held_read)});
        return noteStmtUse(self, x, at);
    };
}

/// Whether `pos` follows the keyword `match`: a match's subject.
pub fn afterMatch(self: *const Checker, pos: u32) bool {
    const before = std.mem.trimEnd(u8, self.source[0..@min(pos, self.source.len)], " \t");
    if (!std.mem.endsWith(u8, before, "match")) return false;
    const k = before.len - "match".len;
    return k == 0 or !(std.ascii.isAlphanumeric(before[k - 1]) or before[k - 1] == '_');
}

/// The use of var `v` (symbol `sym`) that keeps it live past the
/// walk's point, as `holderLiveDepth` finds it: of those a path from
/// there reaches, one that runs later in this pass (`ahead`), the
/// first written after `at`; else one in the loop around, which runs
/// again; else one in deferred code. A use that reads the value comes
/// before one that only assigns the var.
pub fn nextUse(self: *const Checker, v: Var, sym: SymbolId, at: u32) ?struct { pos: u32, ahead: bool } {
    // By whether the use only assigns, then how it is reached.
    var best: [2][4]?u32 = @splat(@splat(null));
    for (live.usesAhead(self, sym)) |u| {
        if (u.pos == v.decl) continue;
        const how: usize = if (u.ahead) @as(usize, if (u.pos > at) 0 else 1) else if (inDeferred(self, u.pos)) 3 else 2;
        const slot = &best[@intFromBool(assignsOnly(self, u.pos))][how];
        if (slot.* == null or u.pos < slot.*.?) slot.* = u.pos;
    }
    for (best) |b| for (b, 0..) |p, how| if (p) |pos| return .{ .pos = pos, .ahead = how < 2 };
    return null;
}

/// Whether the name at `pos` is only assigned there (`x = e`, `x: T
/// = e`), not read.
pub fn assignsOnly(self: *const Checker, pos: u32) bool {
    var i = pos;
    while (i < self.source.len and (std.ascii.isAlphanumeric(self.source[i]) or self.source[i] == '_')) i += 1;
    while (i < self.source.len and self.source[i] == ' ') i += 1;
    if (i >= self.source.len) return false;
    if (self.source[i] == ':') return true;
    return self.source[i] == '=' and (i + 1 >= self.source.len or self.source[i + 1] != '=');
}

/// Whether `pos` lies in the body of a `defer` or `errdefer` of a
/// scope still open.
pub fn inDeferred(self: *const Checker, pos: u32) bool {
    for (self.scopes.items) |s| for (s.defers.items) |d| {
        const x = extent(self, d.body);
        if (pos >= x.lo and pos <= x.hi) return true;
    };
    return false;
}

/// Where var `id` is dropped at the end of its scope: just past the
/// scope's last character, or null where the scope's code is not
/// known.
pub fn scopeEnd(self: *const Checker, id: VarId) ?u32 {
    const s = self.scopes.items[exits.scopeOf(self, id)];
    return endOf(self, if (s.kind == .function) self.fn_body else s.node);
}

/// Just past the last character of `node`, or null for none.
pub fn endOf(self: *const Checker, node: Sexp) ?u32 {
    if (node == .nil) return null;
    const ext = extent(self, node);
    if (ext.hi < ext.lo) return null;
    var end = @min(@max(span(self, node).end, ext.hi +| 1), @as(u32, @intCast(self.source.len)));
    while (end > ext.hi +| 1 and std.ascii.isWhitespace(self.source[end - 1])) end -= 1;
    return end;
}

/// Note the views in `v`, which call `node` keeps through `param`, as
/// kept in what its write self or arguments lead to.
pub fn noteKept(self: *Checker, callee: Sexp, v: Value, param: []const u8, write_recv: ?VarId, arg_values: []const Value) Error!void {
    var holder = write_recv;
    if (holder == null) find: for (arg_values) |av| {
        for (av.loans) |l| if (l.kind == .write) {
            holder = l.root;
            break :find;
        };
    };
    const h = holder orelse return;
    const name = if (callee.isKind(.member)) types.text(self, ir.Member.name(callee)) else if (callee == .src) types.text(self, callee) else return;
    for (v.loans) |l| {
        if (l.ext) continue;
        try self.kept_views.put(self.gpa, l.pos, .{ .callee = name, .param = param, .holder = self.vars.items[h].name });
    }
}

/// The end of a conflict's message for a read held in place: what
/// holds it, and of what (`it`, or the place it reads).
pub fn heldReadClause(self: *Checker, reader: Reader, of: []const u8) Error![]const u8 {
    const who = switch (reader) {
        .none, .argument => "an earlier argument's",
        .self => "`self`'s",
        .callee => "the callee's",
        .operand => "the left operand's",
        .base => "the indexed value's",
    };
    return self.arena().print("while {s} read of {s} is still in use", .{ who, of });
}

/// Whether var `id` holds a handle to a cell (`*Cell[T]`, a
/// `Signal`, …), which changes only through its own calls: for
/// diagnostics.
pub fn holdsCellHandle(self: *const Checker, id: VarId) bool {
    const ctx = self.sema;
    const ty = self.vars.items[id].ty orelse return false;
    return switch (ctx.types.get(ty)) {
        .shared => |inner| sema.holdsMarkedValue(ctx, inner),
        else => false,
    };
}

/// How select call `sel` is written: `task.select`, or `task.poll`.
pub fn selectName(self: *const Checker, sel: Sexp) []const u8 {
    return if (self.sema.isPoll(sel)) "task.poll" else "task.select";
}

/// The `task.select` or `task.poll` in `node` that has positions `a`
/// and `b` in two of its arms.
pub fn selectWith(self: *const Checker, node: Sexp, a: u32, b: u32) ?Sexp {
    const ctx = self.sema;
    if (node != .list) return null;
    if (node.isKind(.call)) {
        var arm_a: ?usize = null;
        var arm_b: ?usize = null;
        for (ir.Call.args(node), 0..) |named, i| {
            const arg = lowering.argValue(named);
            if (!arg.isKind(.call) or ctx.selectArmOf(arg) == null) continue;
            const x = extent(self, arg);
            if (a >= x.lo and a <= x.hi) arm_a = i;
            if (b >= x.lo and b <= x.hi) arm_b = i;
        }
        if (arm_a != null and arm_b != null) return if (arm_a.? != arm_b.?) node else null;
    }
    for (node.items()) |c| if (selectWith(self, c, a, b)) |sel| return sel;
    return null;
}

/// The fix for a call that makes a write view of all of `recv` (place
/// `path` of var `id`) while loan `l` is on a part of it: a method
/// views all of its self (Core §5), so view only the fields it writes.
pub fn noteWholeSelf(self: *Checker, id: VarId, path: PathId, l: Loan, callee: Sexp, pos: u32) Error!void {
    if (self.paths.depth(l.path) <= self.paths.depth(path)) return;
    const recv = try pathText(self, id, path);
    const method = types.text(self, ir.Member.name(callee));
    try note(self, pos, "the call makes a write view of all of `{s}`: make write views of the fields it writes, `(!{s}.field).method(...)`, or make `{s}` a function of those fields", .{ recv, recv, method });
}

/// The fix for a call of an owned closure held in what the call
/// writes or moves: a handle of its own keeps the closure alive
/// whatever the call does to its holder (Core §7).
pub fn noteCloneCallee(self: *Checker, pos: u32) Error!void {
    const ctx = self.sema;
    const call = callWithCalleeAt(self, self.cur_stmt, pos) orelse return;
    const callee = ctx.calleeOf(call);
    if (sema.ownedClosureFn(ctx, types.exprType(self, callee) orelse return) == null) return;
    const args = ir.Call.args(call);
    const a = self.arena();
    var shown: std.ArrayList(u8) = .empty;
    for (args, 0..) |arg, i| {
        if (i > 0) try shown.appendSlice(a, ", ");
        try shown.appendSlice(a, spanText(self, arg));
    }
    try note(self, pos, "clone the handle first: `f = +{s}`, then `f({s})`", .{ spanText(self, callee), shown.items });
}

/// The call in `node` whose callee starts at `pos`.
pub fn callWithCalleeAt(self: *const Checker, node: Sexp, pos: u32) ?Sexp {
    if (node != .list) return null;
    const ctx = self.sema;
    if (node.isKind(.call)) {
        if (startOf(self, ctx.calleeOf(node)) == pos) return node;
    }
    for (node.items()) |c| if (callWithCalleeAt(self, c, pos)) |found| return found;
    return null;
}

// -----------------------------------------------------------------------------
// Reports
// -----------------------------------------------------------------------------

/// Report loan `l` on a var leaving scope, which `holder` (when
/// known) keeps. Where the scope ends as the code falls through, at
/// `drop` (and at `end` for liveness), the drop is what meets the
/// view.
pub fn reportShortLived(self: *Checker, l: Loan, holder: ?VarId, drop: ?struct { at: u32, end: u32 }) Error!void {
    const root = self.vars.items[l.root];
    if (root.erased_of.len > 0) return reportErasedCopy(self, l, root);
    if (root.arm_of.len > 0) return reportArmView(self, l);
    if (root.call_held) return reportCallHeld(self, l, holder);
    if (root.kind == .hidden and root.name.len > 0) return reportTempOutlived(self, l, holder);
    if (std.mem.eql(u8, root.name, rig.hiddenChainName())) if (madeAt(self, self.cur_stmt, l.pos) orelse madeAt(self, self.fn_body, l.pos)) |made| {
        // The binding a chain holds its source in is no name the
        // program wrote: say what it holds, the value the chain makes.
        const text = spanText(self, made);
        const at = startOf(self, made);
        const tail = try bindTailAt(self, l, holder, at, @intCast(text.len), text, "; bind it to a name first");
        try err(self, l.pos, "a view of the temporary `{s}` outlives the chain that makes it, which drops it{s}", .{ text, tail });
        return pendBindAt(self, l, at, tail);
    };
    if (drop) |d| if (holder) |h| if (self.vars.items[h].name.len > 0) {
        // A jump out of the scope that drops it first reported it
        // where the view is made: counted, as a repeated error is.
        for (self.diagnostics.items) |x| if (x.severity == .@"error" and x.pos == l.pos and std.mem.endsWith(u8, x.message, "does not live long enough")) {
            self.errors_found += 1;
            self.last_err_kept = false;
            return;
        };
        try err(self, d.at, "`{s}` is dropped here, at the end of its scope, while {s} is still in use", .{ root.name, try viewOfText(self, l, whole_path) });
        try noteLoan(self, l);
        if (self.quiet == 0 and self.last_err_kept) try noteHolderUse(self, h, l, d.end, 0);
        return noteStringViewOfString(self, l, self.vars.items[h].ty);
    };
    try err(self, l.pos, "`{s}` does not live long enough", .{root.name});
    if (holder) |h| {
        const hv = self.vars.items[h];
        if (hv.name.len > 0) {
            try note(self, root.decl, "`{s}` goes out of scope while `{s}` still views it", .{ root.name, hv.name });
            return noteStringViewOfString(self, l, hv.ty);
        }
    }
    try note(self, root.decl, "`{s}` goes out of scope while a view of it is still in use", .{root.name});
}

/// An API object that views a copy, a local of the block that erased
/// it (`Var.erased_of`), kept past that block by `l`.
pub fn reportErasedCopy(self: *Checker, l: Loan, root: Var) Error!void {
    const ctx = self.sema;
    const view = try sema.formatTypeIn(ctx, self.arena(), root.erased_view orelse return);
    const ty = root.ty orelse return;
    const why = if (ctx.types.get(ty) == .type_var)
        try std.fmt.allocPrint(self.arena(), "since a `{s}` may be held as a copy", .{try sema.formatTypeIn(ctx, self.arena(), ty)})
    else
        try std.fmt.allocPrint(self.arena(), "since `{s}` is plain data", .{try sema.formatTypeIn(ctx, self.arena(), ty)});
    try err(self, l.pos, "`{s}` of `{s}` views a copy held in this block, {s}, so it cannot leave the block; make the view of the value where it lives, or take `{s}: {s}`", .{ view, root.erased_of, why, root.erased_of, view });
}

/// A closure body stores, at `pos`, a view of an enclosing function's
/// value (loan `l`, `origins.enclosingLoan`) in `into`, which one of
/// its own parameters leads to: a call of the closure keeps no view in
/// what it is given but what its arguments carry (Core sentence 7).
/// What the closure captures as a write view may take it, which its
/// making records, so the hint is to capture the target.
pub fn reportEnclosingStore(self: *Checker, pos: u32, l: Loan, into: []const u8) Error!void {
    const name = self.vars.items[l.root].name;
    try err(self, pos, "cannot store a view of `{s}` in `{s}`: a call of this closure keeps no view of the enclosing function's `{s}` in what it is given; capture the place it goes into as a write view instead, `|!d, +{s}|` for a `d` of the enclosing function", .{ name, into, name, name });
}

/// Where loan `l` of a String outlives the String in a value of type
/// `held` whose only views are Strings (a `?String` field or result):
/// the `?String` was meant to own its text.
pub fn noteStringViewOfString(self: *Checker, l: Loan, held: ?TypeId) Error!void {
    return noteStringView(self, l, held, "store a `String` to own it");
}

/// `noteStringViewOfString` for a result: the function gives text of
/// its own by returning a `String`.
pub fn noteStringResultOfString(self: *Checker, l: Loan, held: ?TypeId) Error!void {
    return noteStringView(self, l, held, "return a `String` to give text of its own");
}

pub fn noteStringView(self: *Checker, l: Loan, held: ?TypeId, fix: []const u8) Error!void {
    const ctx = self.sema;
    const t = held orelse return;
    if (!types.isString(self, self.vars.items[l.root].ty) or !sema.holdsViewOnly(ctx, t)) return;
    try note(self, l.pos, "a `?String` views text it doesn't own; {s}", .{fix});
}

/// A view of a read match's binding `l` names, kept past its arm.
/// The hint offers a clone only of a binding that has one, and a
/// take only of a subject that is an owner's name, so each form it
/// names compiles.
pub fn reportArmView(self: *Checker, l: Loan) Error!void {
    var end = l.pos;
    while (end < self.source.len and (std.ascii.isAlphanumeric(self.source[end]) or self.source[end] == '_')) end += 1;
    const name = diag.textBetween(self.source, l.pos, end);
    const root = self.vars.items[l.root];
    const clones = if (self.arm_binds.get(l.pos)) |sym| sema.cloneable(self.sema, self.sema.symbols.items[sym].ty) != .no else false;
    const a = self.arena();
    const take = if (root.arm_take.len > 0) try std.fmt.allocPrint(a, "take the subject with `match <{s}` and move it with `<{s}`", .{ root.arm_take, name }) else "";
    const hint = if (clones and take.len > 0)
        try std.fmt.allocPrint(a, "use it in the arm, or keep an owner of what it holds: copy it with `+{s}`, or {s}", .{ name, take })
    else if (clones)
        try std.fmt.allocPrint(a, "use it in the arm, or keep an owner of what it holds: copy it with `+{s}`", .{name})
    else if (take.len > 0)
        try std.fmt.allocPrint(a, "use it in the arm, or {s}", .{take})
    else
        "use it in the arm";
    try err(self, l.pos, "a view of `{s}` does not outlive the `match` that reads `{s}`: {s}", .{ name, root.arm_of, hint });
}

/// The owner's name a read match on `scrut` (`x` or `?x`) could take
/// instead with `match <x`: a name whose value moves and is no view
/// or handle. Empty for any other subject.
pub fn takeableSubject(self: *Checker, scrut: Sexp) []const u8 {
    const ctx = self.sema;
    const name = if (scrut.isKind(.read)) ir.Read.operand(scrut) else scrut;
    if (name != .src) return "";
    const ty = types.exprType(self, name) orelse return "";
    if (sema.isReadOrWriteView(ctx, ty) or sema.moves(ctx, ty) != .yes) return "";
    switch (types.typeData(self, ty)) {
        .shared, .weak => return "",
        else => {},
    }
    return spanText(self, name);
}

/// A view `l` of what a call holds only while it runs, which the
/// call's result or `holder` keeps after the call returns.
pub fn reportCallHeld(self: *Checker, l: Loan, holder: ?VarId) Error!void {
    const name = self.vars.items[l.root].name;
    try err(self, l.pos, "a view of `{s}` outlives the call, which holds `{s}` only while it runs; bind `{s}` to a name first", .{ name, name, name });
    if (!self.last_err_kept) return;
    const h = holder orelse return;
    const hv = self.vars.items[h];
    if (hv.name.len > 0) try note(self, hv.decl, "`{s}` still holds it after the call", .{hv.name});
}

/// What holds the source of a `for` over an iterator, or of a chain,
/// when `holder` is the hidden binding of one (`rig.HiddenName`).
fn walkerOf(self: *const Checker, holder: ?VarId) ?[]const u8 {
    const name = self.vars.items[holder orelse return null].name;
    if (std.mem.eql(u8, name, rig.hiddenIteratorName())) return "loop";
    return if (std.mem.eql(u8, name, rig.hiddenChainName())) "chain" else null;
}

/// The innermost call in `node` that starts at `pos`: `mkl()` in
/// `mkl().find(f)`.
fn madeAt(self: *const Checker, node: Sexp, pos: u32) ?Sexp {
    if (node != .list) return null;
    for (node.items()) |c| if (madeAt(self, c, pos)) |found| return found;
    return if (node.isKind(.call) and startOf(self, node) == pos) node else null;
}

/// `: `t = mk()`, then `for l in ?t.lines()``: the line at `pos`, where
/// temporary `temp` is written, with a name in its place, viewed as
/// `kind` views it; each value made inside it that it views is bound
/// before it (`t1 = String("a")`, `t = mk(?t1)`), so no name holds a
/// view of a temporary (`diag.boundEach`). Nothing for a statement of
/// several lines.
pub fn boundFirst(self: *Checker, pos: u32, kind: state.LoanKind, temp: []const u8, ty: ?sema.TypeId) Error![]const u8 {
    var binds: [4]diag.Bind = undefined;
    const shown = if (ty) |t| try sema.formatTypeIn(self.sema, self.arena(), t) else "";
    binds[0] = .{ .pos = pos, .text = temp, .sigil = if (kind == .write) '!' else '?', .ty = shown };
    var n: usize = 1;
    var made = madeAt(self, self.cur_stmt, pos);
    while (n < binds.len) : (n += 1) {
        const inner = viewedMade(self, made orelse break) orelse break;
        binds[n] = .{ .pos = startOf(self, inner), .text = spanText(self, inner) };
        made = inner;
    }
    return diag.boundEach(self.arena(), self.source, binds[0..n]);
}

/// The end of a bind-first error: `clause`, then the binding of
/// temporary `l.root`, written as `temp`, and its statement
/// (`boundFirst`), found where it is made or where `l` is (`clause`
/// alone when it cannot be written so). Nothing where binding it first
/// is no fix: where the binding would run what the statement may not
/// (`hoistable`), or a var outside its block holds a view of it, or the
/// loop's temporary has no holder. What the rest of the function does
/// with the view decides the rest (`pendBind`).
pub fn bindTail(self: *Checker, l: Loan, holder: ?VarId, temp: []const u8, clause: []const u8) Error![]const u8 {
    const root = self.vars.items[l.root];
    return bindTailAt(self, l, holder, root.decl, @intCast(root.name.len), temp, clause);
}

/// `bindTail` for the temporary written at `at`, `len` bytes long.
pub fn bindTailAt(self: *Checker, l: Loan, holder: ?VarId, at: u32, len: u32, temp: []const u8, clause: []const u8) Error![]const u8 {
    const root = self.vars.items[l.root];
    if (root.loop_temp and holder == null) return "";
    // The binding goes on a line of its own above the statement's line,
    // which holds the temporary.
    const site = bindSite(self, l, at, len) orelse return "";
    const found = site.found;
    if (!hoistable(self, found.stmt, site.at, site.at + site.len)) return "";
    // A statement whose value is taken may give the view past a name
    // bound in its block.
    if (found.taken) return "";
    // Each var that holds the view now is of the statement's block.
    const blk = span(self, found.block);
    for (self.flows.items, 0..) |f, id| for (f.loans) |x| {
        if (x.root != l.root or id == l.root) continue;
        const sym = ownName(self, self.vars.items[id]) orelse continue;
        const d = self.sema.symbols.items[sym].decl_pos;
        if (d < blk.start or d >= blk.end) return "";
    };
    const made = try boundFirst(self, site.at, l.kind, temp, root.ty);
    const fix = if (made.len > 0) made else try boundFirst(self, l.pos, l.kind, temp, root.ty);
    return std.fmt.allocPrint(self.arena(), "{s}{s}", .{ clause, fix });
}

/// After an error that ends with `tail` (`bindTail`): its binding
/// stands only while what the rest of the function does with the view
/// keeps it in the statement's block (`finishBinds`). What may hold the
/// view: the vars that hold it now, and the names the statement
/// declares.
pub fn pendBind(self: *Checker, l: Loan, tail: []const u8) Error!void {
    return pendBindAt(self, l, self.vars.items[l.root].decl, tail);
}

/// `pendBind` for the temporary written at `at`.
fn pendBindAt(self: *Checker, l: Loan, at: u32, tail: []const u8) Error!void {
    if (tail.len == 0 or !self.last_err_kept) return;
    const msg = self.diagnostics.items[self.diagnostics.items.len - 1].message;
    const found = (bindSite(self, l, at, 0) orelse return).found;
    const block = stmtBlock(self, found.stmt);
    var defers: std.ArrayList(Sexp) = .empty;
    for (self.scopes.items) |sc| {
        if (sc.start > block) break;
        for (sc.defers.items) |d| try defers.append(self.arena(), d.body);
    }
    var holders: std.ArrayList(SymbolId) = .empty;
    for (self.flows.items, 0..) |f, id| for (f.loans) |x| {
        if (x.root == l.root and id != l.root) {
            if (ownName(self, self.vars.items[id])) |sym| try add(self, sym, &holders);
            break;
        }
    };
    try declared(self, headerOf(found.stmt), &holders);
    const ext = span(self, found.block);
    try self.binds.append(self.gpa, .{ .message = msg.ptr, .len = msg.len, .cut = msg.len - tail.len, .lo = ext.start, .hi = ext.end, .body = self.fn_body, .gives = self.func.ret_may_view, .defers = defers.items, .holders = holders.items });
}

/// At the end of a function: each pending binding whose view a name
/// declared outside its block may come to hold, a `break`, a `return`
/// or the function's last statement may give, or a `defer` before it
/// may read is taken off its error, which ends before it. A name holds
/// what it is set from, what a call that writes it (`!w.push(k)`) is
/// given, and what a header that binds it (`if e as v`) reads.
pub fn finishBinds(self: *Checker) Error!void {
    defer self.binds.clearRetainingCapacity();
    for (self.binds.items) |*b| {
        var names: std.ArrayList(SymbolId) = .empty;
        try names.appendSlice(self.arena(), b.holders);
        var leaves = false;
        while (true) {
            const n = names.items.len;
            try spread(self, b.body, &names, &leaves, b.gives);
            if (names.items.len == n) break;
        }
        // The function's last statement gives its value back.
        const stmts = b.body.items();
        if (b.gives and stmts.len > 1 and mentions(self, stmts[stmts.len - 1], names.items)) leaves = true;
        const outside = leaves or for (names.items) |sym| {
            const at = self.sema.symbols.items[sym].decl_pos;
            if (!lowered(self, sym) and (at < b.lo or at >= b.hi)) break true;
        } else for (b.defers) |d| {
            if (mentions(self, d, names.items)) break true;
        } else false;
        if (!outside) continue;
        for (self.diagnostics.items) |*d| if (d.message.ptr == b.message and d.message.len == b.len) {
            const cut = try self.gpa.dupe(u8, d.message[0..b.cut]);
            self.gpa.free(d.message);
            d.message = cut;
            break;
        };
    }
}

/// Add to `names` each name `node` gives a value one of them holds to;
/// `leaves` when a `break`, or a `return` of a function that `gives` a
/// value that may hold a view, gives one.
fn spread(self: *Checker, node: Sexp, names: *std.ArrayList(SymbolId), leaves: *bool, gives: bool) Error!void {
    if (node != .list) return;
    if (node.isKind(.set)) {
        if (mentions(self, ir.Set.value(node), names.items)) try add(self, rootName(self, ir.Set.target(node)), names);
    } else if (node.isKind(.call) or node.isKind(.write)) {
        if (mentions(self, node, names.items)) try written(self, node, names);
    } else if (node.isKind(.@"break") and keyword(self, node, "break") or node.isKind(.@"return") and keyword(self, node, "return") and gives) {
        // A lowering's own `break` (a chain's) gives nothing out.
        if (mentions(self, node, names.items)) leaves.* = true;
    } else if (headerOf(node) != .nil) {
        if (mentions(self, headerOf(node), names.items)) try declared(self, node, names);
    }
    for (node.items()) |c| try spread(self, c, names, leaves, gives);
}

/// What a statement reads first, which the names it binds take from:
/// an `if`'s or `while`'s condition, a `match`'s subject, a `for`'s
/// source, a binding itself; .nil for another.
fn headerOf(node: Sexp) Sexp {
    if (node.isKind(.@"if") or node.isKind(.@"while") or node.isKind(.match)) return node.items()[1];
    if (node.isKind(.@"for")) return ir.For.source(node);
    if (node.isKind(.set)) return node;
    return .nil;
}

/// Add each name `node` declares (a leaf where its symbol is declared).
fn declared(self: *Checker, node: Sexp, names: *std.ArrayList(SymbolId)) Error!void {
    switch (node) {
        .src => |leaf| if (self.sema.symbolOf(node)) |sym| {
            if (self.sema.symbols.items[sym].decl_pos == leaf.pos) try add(self, sym, names);
        },
        .list => for (node.items()) |c| try declared(self, c, names),
        else => {},
    }
}

/// Add the name of each place a call writes (`!w`, `!w.push(...)`).
fn written(self: *Checker, node: Sexp, names: *std.ArrayList(SymbolId)) Error!void {
    if (node != .list) return;
    if (node.isKind(.write)) return add(self, rootName(self, ir.Write.operand(node)), names);
    for (node.items()) |c| try written(self, c, names);
}

/// The name a place is a part of (`w` of `w.a[0]`).
fn rootName(self: *const Checker, node: Sexp) ?SymbolId {
    return switch (node) {
        .src => self.sema.symbolOf(node),
        .list => if (node.items().len > 1) rootName(self, node.items()[1]) else null,
        else => null,
    };
}

fn add(self: *Checker, sym: ?SymbolId, names: *std.ArrayList(SymbolId)) Error!void {
    const s = sym orelse return;
    if (std.mem.findScalar(SymbolId, names.items, s) == null) try names.append(self.arena(), s);
}

/// Whether `node` names one of `names`.
fn mentions(self: *const Checker, node: Sexp, names: []const SymbolId) bool {
    return switch (node) {
        .src => if (self.sema.symbolOf(node)) |sym| std.mem.findScalar(SymbolId, names, sym) != null else false,
        .list => for (node.items()) |c| {
            if (mentions(self, c, names)) break true;
        } else false,
        else => false,
    };
}

/// The name var `v` binds, when the function being walked declares it
/// (not a parameter of a function a call walks into).
fn ownName(self: *const Checker, v: Var) ?SymbolId {
    const sym = v.sym orelse return null;
    if (sym >= self.sema.symbols.items.len) return null;
    const at = self.sema.symbols.items[sym].decl_pos;
    return if (at >= self.fn_start and at < span(self, self.fn_body).end and !lowered(self, sym)) sym else null;
}

/// Whether a lowering declares `sym` (a chain's `chain source`, a
/// `for`'s `for iterator`): past the source, or no name a program
/// writes.
fn lowered(self: *const Checker, sym: SymbolId) bool {
    const s = self.sema.symbols.items[sym];
    return s.decl_pos >= self.source.len or std.mem.findScalar(u8, s.name, ' ') != null;
}

/// Where a temporary is written (`at`, `len` bytes), and the statement
/// a binding of it goes before.
const Site = struct { at: u32, len: u32, found: Found };

/// The site of the temporary of loan `l`, written at `at` (its var's
/// declaration, or the value a chain makes) or where the view is made:
/// the first that a statement starts the line of; null for neither.
fn bindSite(self: *const Checker, l: Loan, at: u32, len: u32) ?Site {
    for ([_]u32{ at, l.pos }) |pos| {
        const found = stmtAround(self, self.fn_body, pos, null, self.func.ret_may_view, false, .{});
        if (found.stmt != .nil and lineStart(self.source, pos) == lineStart(self.source, startOf(self, found.stmt)))
            return .{ .at = pos, .len = if (pos == at) len else @intCast(self.vars.items[l.root].name.len), .found = found };
    }
    return null;
}

/// A statement, the block it is of, and whether its value is taken (as
/// its block's, where that block's value is).
const Found = struct { stmt: Sexp = .nil, block: Sexp = .nil, taken: bool = false };

/// The statement a binding of the value made at `pos` goes before: the
/// innermost one in `node` around it that starts a line of a block
/// written on lines of its own (not a postfix `if`'s, nor one after
/// `else`), and its block; `best` for none. `owner` is the start of the
/// line of the statement a block of `node` belongs to; `taken`, whether
/// `node`'s value is (a function body's is when it returns one);
/// `nested`, whether `node` is an item of a block.
fn stmtAround(self: *const Checker, node: Sexp, pos: u32, owner: ?usize, taken: bool, nested: bool, best: Found) Found {
    if (node != .list) return best;
    // A block in a block is a lowering's (a `for` over a chain), of the
    // statement it stands for.
    const block = node.isKind(.block) and !nested;
    const items = node.items();
    for (items, 0..) |c, i| {
        // Its source: a statement's keyword (`if`, `match`) and a
        // literal's bracket are no leaves of it.
        const sp = span(self, c);
        if (sp.end <= sp.start or pos < sp.start or pos >= sp.end) continue;
        // A name deferred code binds and views is rejected there today
        // (a false rejection): offer no binding in it.
        if (c.isKind(.@"defer") or c.isKind(.@"errdefer")) return .{};
        const lo = sp.start;
        const line = lineStart(self.source, lo);
        // A mark before it (`!w.push(x)`) is of it.
        const starts = block and (owner == null or owner.? < line) and std.mem.trim(u8, self.source[line..lo], " \t!?<+*").len == 0;
        // A block's last statement gives its value; a loop's body gives
        // none, and a branch gives the value of what it is a branch of.
        const branch = node.isKind(.@"if") or node.isKind(.match) or node.isKind(.arm);
        const loop = node.isKind(.@"while") or node.isKind(.@"for") or node.isKind(.loop);
        const takes = if (block)
            taken and i == items.len - 1
        else if (loop and c.isKind(.block))
            false
        else if (branch and (c.isKind(.block) or c.isKind(.arm)))
            taken
        else
            true;
        return stmtAround(self, c, pos, if (block) owner else lineStart(self.source, startOf(self, node)), takes, node.isKind(.block), if (starts) .{ .stmt = c, .block = node, .taken = takes } else best);
    }
    return best;
}

/// The first var of the block a binding before `stmt` goes in: the
/// innermost scope the statement does not open.
fn stmtBlock(self: *const Checker, stmt: Sexp) u32 {
    const at = startOf(self, stmt);
    var i = self.scopes.items.len;
    while (i > 0) {
        i -= 1;
        const sc = self.scopes.items[i];
        if (sc.node != .nil and startOf(self, sc.node) >= at) continue;
        return sc.start;
    }
    return 0;
}

/// Whether `node` is written with keyword `word` (after a `?` or `+`).
fn keyword(self: *const Checker, node: Sexp, word: []const u8) bool {
    const at = startOf(self, node);
    if (at >= self.source.len) return false;
    return std.mem.startsWith(u8, std.mem.trimStart(u8, self.source[at..], "?+"), word);
}

/// Whether the value made at `pos` (to `end`) in `node` is made each
/// time `node` runs, once, before anything else may stop it: not in a
/// `while`'s header (made each pass), a loop's or branch's body, a
/// `match`'s arm, the right side of `and`, `or`, `??` or `catch`, or a
/// closure, where a binding before the statement would run it when the
/// statement does not, or once where it runs it again; nor in a value a
/// `break` or `return` gives, which leaves the binding's block. And
/// whether what runs before it in `node` is plain (`plain`), naming
/// nothing it names, so making it first changes no order.
fn hoistable(self: *const Checker, node: Sexp, pos: u32, end: u32) bool {
    if (node != .list) return true;
    const items = node.items();
    for (items, 0..) |c, i| {
        const sp = span(self, c);
        if (sp.end <= sp.start or pos < sp.start or pos >= sp.end) continue;
        // A chain's walk is lowered to a `while` no source writes: it
        // runs the value it walks once.
        if (node.isKind(.@"while") and keyword(self, node, "while") or node.isKind(.loop) and keyword(self, node, "loop") or node.isKind(.lambda)) return false;
        // A value a `break` or `return` gives leaves the block.
        if (node.isKind(.@"break") and keyword(self, node, "break") or node.isKind(.@"return") and keyword(self, node, "return")) return false;
        const first: usize = if (node.isKind(.@"for")) 4 else 1;
        const guards = node.isKind(.@"if") or node.isKind(.match) or node.isKind(.@"for") and keyword(self, node, "for") or
            node.isKind(.@"and") or node.isKind(.@"or") or node.isKind(.@"??") or node.isKind(.@"catch");
        if (guards and i != first) return false;
        // What runs before it: an assignment's place (written after its
        // value, so only plain), or the items before it (a call's callee
        // and its earlier arguments, an operator's left side); a `for`'s
        // names run nothing.
        if (node.isKind(.set)) {
            if (i == 4 and !plain(ir.Set.target(node))) return false;
        } else if (!guards) for (items[1..i]) |b| {
            if (!plain(b)) return false;
            const sym = rootName(self, if (b.isKind(.kwarg)) ir.Kwarg.value(b) else b) orelse continue;
            if (mentions(self, c, &[_]SymbolId{sym})) return false;
        };
        // The temporary itself (`a if c else b`) is bound whole.
        if (sp.start == pos and sp.end <= end) return true;
        return hoistable(self, c, pos, end);
    }
    return true;
}

/// Whether evaluating `node` does nothing and sees nothing a call made
/// after it could change: a name, a literal, or a field path of one
/// (`a.b`, `?a.b`); not a call, a `!` or `?` that may return, nor a
/// write view.
fn plain(node: Sexp) bool {
    if (node != .list) return true;
    const items = node.items();
    if (node.isKind(.member) or node.isKind(.read) or node.isKind(.paren) or node.isKind(.neg)) return items.len > 1 and plain(items[1]);
    if (node.isKind(.kwarg)) return items.len > 2 and plain(items[2]);
    return node.isKind(.enum_lit) and items.len <= 2;
}

/// Where the line holding `pos` starts.
fn lineStart(source: []const u8, pos: u32) usize {
    return if (std.mem.findScalarLast(u8, source[0..@min(pos, source.len)], '\n')) |i| i + 1 else 0;
}

/// The value made in its statement that call `call` views through an
/// argument its result carries (`String("a")` in `mk(?String("a"))`).
fn viewedMade(self: *Checker, call: Sexp) ?Sexp {
    if (!call.isKind(.call)) return null;
    const params = self.sema.callParamsOf(call) orelse return null;
    for (ir.Call.args(call), 0..) |arg, i| {
        const x = if (arg.isKind(.kwarg)) ir.get(arg, .value) else arg;
        if (!params.resultCarries(i) or !(x.isKind(.read) or x.isKind(.write))) continue;
        if (sema.madeIn(self.sema, x)) |m| return m;
    }
    return null;
}

/// The join kept value `expr` is, or a field or element of one is
/// read from: an `if` with an `else`, a `match`, a `??`, or a `catch`.
pub fn keptJoinRoot(expr: Sexp) ?Sexp {
    if (expr != .list) return null;
    var join = expr;
    while (join.isKind(.member) or join.isKind(.index)) join = ir.get(join, .object);
    if (join.isKind(.match) or join.isKind(.@"??") or join.isKind(.@"catch")) return join;
    if (join.isKind(.@"if") and ir.If.@"else"(join) != .nil) return join;
    return null;
}

/// M1 for kept value `expr`, whose leaves' copies were reported from
/// diagnostic `mark` on: those reports become one, naming each leaf a
/// name holds that it may give (`sema.keptJoinText`). A join whose
/// owner leaves are all views and values made there gives M3 instead,
/// for its made leaf read in place; with neither, the reports stay.
pub fn reportKeptJoin(self: *Checker, expr: Sexp, mark: usize) Error!void {
    const join = keptJoinRoot(expr) orelse return;
    const a = self.arena();
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.gpa);
    try sema.yieldedLeaves(self.gpa, self.source, join, &leaves);
    var owned: std.ArrayList(Sexp) = .empty;
    var made = false;
    var viewed_made: ?Sexp = null;
    for (leaves.items) |leaf| {
        const at = startOf(self, leaf);
        // A `?` or `!` written on a leaf views it.
        if ((leaf.isKind(.read) or leaf.isKind(.write)) and (self.source[at] == '?' or self.source[at] == '!')) continue;
        const x = if (leaf.isKind(.read)) ir.Read.operand(leaf) else leaf;
        // A literal is static data, not made, where a `String` is made of it too.
        if (sema.isLiteralLeafText(spanText(self, x)) or std.mem.eql(u8, spanText(self, x), "none")) continue;
        switch (types.hands(self, x).kind) {
            .made => {
                made = true;
                if (leaf.isKind(.read) and viewed_made == null) viewed_made = x;
            },
            .place => {
                const ty = types.exprType(self, x) orelse continue;
                // A leaf reached through a write view takes its `?` as an owner's does.
                const through_write = if (types.exprType(self, sema.pathRoot(x))) |rt| types.typeData(self, rt) == .write_view else false;
                if (!through_write and (types.isView(self, ty) or ty == self.sema.types.string_view_id or ty == self.sema.types.static_id)) continue;
                try owned.append(a, x);
            },
            // A part of a value made there keeps its own report: it is
            // neither moved nor viewed past the statement.
            .part_of_made => return,
            .view, .branches, .jump, .none => {},
        }
    }
    if (owned.items.len == 0 and viewed_made == null) return;
    const ty = types.exprType(self, expr);
    const clones = if (ty) |t| switch (sema.cloneable(self.sema, t)) {
        .copy, .bump, .text, .deep => true,
        .no, .depends => false,
    } else false;
    // With a made leaf, a part is neither moved nor viewed: with no
    // clone either, nothing is offered for the join, and each leaf's
    // report stays.
    if (made and !clones) for (owned.items) |o| if (o != .src) return;
    for (self.diagnostics.items[mark..]) |d| self.gpa.free(d.message);
    self.diagnostics.shrinkRetainingCapacity(mark);
    const pos = startOf(self, expr);
    if (owned.items.len == 0) {
        const m = viewed_made.?;
        return reportMadeLeaf(self, pos, try std.fmt.allocPrint(a, "`{s}`", .{spanText(self, m)}), .{ .join = join, .shown = expr, .written = false });
    }
    const bound = sema.bindsNewName(self.sema, self.cur_stmt, expr);
    // `<` is offered only for a name used no more after the statement.
    const movable = for (owned.items) |o| {
        if (o != .src) break false;
        const id = self.find(o) orelse break false;
        const sym = self.vars.items[id].sym orelse break false;
        if (live.usedAfter(self, sym, self.stmt_out)) break false;
    } else true;
    try err(self, pos, "{s}", .{try sema.keptJoinText(self.sema, a, expr, owned.items, made, clones, bound, movable, viewKept(self))});
}

/// Whether the name the statement binds may hold a view: nothing else
/// in the function moves from it (`<x.v`), writes through it (`!x`), or
/// assigns it or a part of it (`x.n = 1`, `x.n += 1`, `x[i] = v`), as
/// the type checker's M1 decides (`sema.writtenElsewhere`).
fn viewKept(self: *Checker) bool {
    const stmt = self.cur_stmt;
    if (!stmt.isKind(.set)) return true;
    const target = ir.Set.target(stmt);
    if (target != .src) return true;
    const sym = self.sema.symbolOf(target) orelse return true;
    return !sema.writtenElsewhere(self.sema, self.fn_body, sym, target);
}

/// A view `l` of a statement's temporary that `holder` keeps past
/// the statement.
pub fn reportTempOutlived(self: *Checker, l: Loan, holder: ?VarId) Error!void {
    const name = self.vars.items[l.root].name;
    // A template is written as it is, between its own backticks.
    const temp = if (name.len > 0 and name[0] == '`') name else try std.fmt.allocPrint(self.arena(), "`{s}`", .{name});
    // A temporary made before it in the statement is dropped after
    // it, so holds the view past the temporary's drop.
    if (holder) |h| if (self.isStmtTemp(h) and self.vars.items[h].name.len > 0) {
        const hv = self.vars.items[h];
        const tail = try bindTail(self, l, holder, name, "; bind the value to a name first");
        try err(self, l.pos, "a view of the temporary {s} is held by `{s}`, a temporary its statement drops after it{s}", .{ temp, hv.name, tail });
        try pendBind(self, l, tail);
        if (self.last_err_kept) try note(self, hv.decl, "`{s}` is made before `{s}`, so dropped after it", .{ hv.name, name });
        return;
    };
    // A view the statement holds owns nothing it could drop: what
    // it views is held only while the statement runs.
    const is_view = if (self.vars.items[l.root].ty) |t| sema.isReadOrWriteView(self.sema, t) else false;
    if (self.vars.items[l.root].loop_temp) {
        // A name bound before the loop lives in the loop's block: binding
        // one is offered only where that outlives the holder (`bindTail`).
        const tail = try bindTail(self, l, holder, name, "; bind it to a name first");
        try err(self, l.pos, "a view of the temporary {s} outlives the loop, which drops it at its end{s}", .{ temp, tail });
        try pendBind(self, l, tail);
        if (!self.last_err_kept) return;
        const h = holder orelse return;
        const hv = self.vars.items[h];
        if (hv.name.len > 0) try note(self, hv.decl, "`{s}` still holds it where the loop goes on", .{hv.name});
        return;
    }
    if (!is_view) if (walkerOf(self, holder)) |walker| {
        const tail = try bindTail(self, l, holder, name, "; bind it to a name first");
        try err(self, l.pos, "the {s} would view {s} after it is dropped{s}", .{ walker, temp, tail });
        return pendBind(self, l, tail);
    };
    if (is_view) {
        // A value made in it that it views is bound before it
        // (`t1 = mk()`, `t = wid(!t1)`).
        const clause = try std.fmt.allocPrint(self.arena(), "; bind `{s}` to a name first", .{name});
        const tail = try bindTail(self, l, holder, name, clause);
        try err(self, l.pos, "a view reached through `{s}` outlives its statement, which holds `{s}`, itself a view, only while it runs{s}", .{ name, name, tail });
        try pendBind(self, l, tail);
    } else if (try madeLeafOf(self, self.vars.items[l.root].decl)) |m| {
        try reportMadeLeaf(self, l.pos, temp, m);
    } else {
        // Where no name bound before the statement would outlive the
        // view, binding it is no fix, and none is offered.
        const tail = try bindTail(self, l, holder, name, "; bind the value to a name first");
        try err(self, l.pos, "a view of the temporary {s} outlives its statement, which drops it{s}", .{ temp, tail });
        try pendBind(self, l, tail);
    }
    if (!self.last_err_kept) return;
    const h = holder orelse return;
    const hv = self.vars.items[h];
    if (hv.name.len > 0) try note(self, hv.decl, "`{s}` still holds it after the statement", .{hv.name});
}

/// A made leaf of a `??` or `catch` kept as a view (M3): the join, what
/// a fix clones (the join with the path read of it, `(o ?? mk()).name`,
/// or the `?` written over them), and whether that `?` is written.
const MadeLeaf = struct { join: Sexp, shown: Sexp, written: bool };

/// The `??` or `catch` of the statement being walked one of whose leaves
/// (`sema.yieldedLeaves`) is a view of the value made at `pos`, with what
/// stands over it (`MadeLeaf`); null when there is none.
fn madeLeafOf(self: *Checker, pos: u32) Error!?MadeLeaf {
    const m = try joinOfMadeLeaf(self, pos) orelse return null;
    // A bare join each leaf of which is made there is one temporary, as
    // on 0.7.5: bound to a name first, it is kept.
    return if (!m.written and try allMade(self, m.join)) null else m;
}

/// Whether each leaf `join` may give (`sema.yieldedLeaves`) is a value
/// made there, `?` written over it or not: none is a place or a view.
fn allMade(self: *Checker, join: Sexp) Error!bool {
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.gpa);
    try sema.yieldedLeaves(self.gpa, self.source, join, &leaves);
    for (leaves.items) |leaf| {
        const x = if (leaf.isKind(.read)) ir.Read.operand(leaf) else leaf;
        if (x != .list or transfer.resolvePlace(self, x) != null) return false;
        // A call's view result, optional or fallible too, views a place.
        var ty = types.exprType(self, x) orelse return false;
        while (true) ty = switch (types.typeData(self, ty)) {
            .optional => |inner| inner,
            .fallible => |f| f.ok,
            .read_view, .write_view, .string_view, .slice => return false,
            else => break,
        };
    }
    return leaves.items.len > 0;
}

/// `madeLeafOf`, for any join.
fn joinOfMadeLeaf(self: *Checker, pos: u32) Error!?MadeLeaf {
    var path: std.ArrayList(Sexp) = .empty;
    defer path.deinit(self.gpa);
    if (!try joinPath(self, self.cur_stmt, pos, &path)) {
        // A `?` written over a join made whole, `?(mk() ?? "none")`.
        const read = writtenJoinAt(self, self.cur_stmt, pos);
        if (read == .nil) return null;
        return .{ .join = ir.Read.operand(read), .shown = read, .written = true };
    }
    const join = path.items[path.items.len - 1];
    var shown = join;
    var i = path.items.len - 1;
    while (i > 0) {
        i -= 1;
        const up = path.items[i];
        if (up.isKind(.read) and self.source[startOf(self, up)] == '?') return .{ .join = join, .shown = up, .written = true };
        if (!(up.isKind(.member) or up.isKind(.index)) or !std.meta.eql(ir.get(up, .object), shown)) break;
        shown = up;
    }
    return .{ .join = join, .shown = shown, .written = false };
}

/// The written `?` in `node` over a `??` or `catch` that starts at `pos`;
/// `.nil` for none.
fn writtenJoinAt(self: *Checker, node: Sexp, pos: u32) Sexp {
    if (node != .list) return .nil;
    if (node.isKind(.read)) {
        const o = ir.Read.operand(node);
        if ((o.isKind(.@"??") or o.isKind(.@"catch")) and startOf(self, o) == pos and self.source[startOf(self, node)] == '?') return node;
    }
    for (node.items()) |c| {
        const r = writtenJoinAt(self, c, pos);
        if (r != .nil) return r;
    }
    return .nil;
}

/// The nodes from `node` down to a `??` or `catch` in it a leaf of which
/// views the value made at `pos`, appended to `path`; false for none.
fn joinPath(self: *Checker, node: Sexp, pos: u32, path: *std.ArrayList(Sexp)) Error!bool {
    if (node != .list) return false;
    try path.append(self.gpa, node);
    if (node.isKind(.@"??") or node.isKind(.@"catch") or node.isKind(.match) or (node.isKind(.@"if") and ir.If.@"else"(node) != .nil)) {
        var leaves: std.ArrayList(Sexp) = .empty;
        defer leaves.deinit(self.gpa);
        try sema.yieldedLeaves(self.gpa, self.source, node, &leaves);
        // A made `catch` left viewed (`ExprCheck.madeViewed`) is no `?x`.
        for (leaves.items) |leaf| {
            const made = if (leaf.isKind(.read)) ir.Read.operand(leaf) else if (node.isKind(.@"catch") and std.meta.eql(leaf, ir.Catch.value(node))) leaf else continue;
            if (startOf(self, made) == pos) return true;
        }
    }
    for (node.items()) |c| if (try joinPath(self, c, pos, path)) return true;
    _ = path.pop();
    return false;
}

/// Whether a leaf of `join` takes its type only from its context: a
/// variant or object written with a leading `.`.
fn contextTyped(self: *Checker, join: Sexp) Error!bool {
    var leaves: std.ArrayList(Sexp) = .empty;
    defer leaves.deinit(self.gpa);
    try sema.yieldedLeaves(self.gpa, self.source, join, &leaves);
    for (leaves.items) |leaf| {
        const x = if (leaf.isKind(.read)) ir.Read.operand(leaf) else leaf;
        if (self.source[startOf(self, x)] == '.') return true;
    }
    return false;
}

/// M3: a view of `temp`, a value made in its statement as a leaf of the
/// join `m` names, kept past the statement. Its fix is the clone of the
/// whole join, which takes the made value and clones the rest, where the
/// value has a clone; else the form that uses each where it is made.
fn reportMadeLeaf(self: *Checker, pos: u32, temp: []const u8, m: MadeLeaf) Error!void {
    const a = self.arena();
    // A `?` written over the join is left out; a bare join is
    // parenthesized, as `+` takes it.
    const ext = span(self, m.shown);
    var shown = self.source[ext.start + @intFromBool(m.written) .. ext.end];
    // A block form is shown by its first line.
    const nl = std.mem.indexOfScalar(u8, shown, '\n');
    if (nl) |n| shown = std.mem.trimEnd(u8, shown[0..n], " :") else if (!m.written and std.meta.eql(m.shown, m.join)) shown = try std.fmt.allocPrint(a, "({s})", .{shown});
    const fix = if (m.written) try std.fmt.allocPrint(a, "a view of the temporary {s} outlives its statement, which drops it", .{temp}) else try std.fmt.allocPrint(a, "`{s}` may give the new value {s}, and a view of a value made here ends with the statement", .{ shown, temp });
    // `+` before a block does not parse: the made leaf stays, and each
    // other leaf is cloned (errata 3), as M1 on a block clones it.
    if (nl != null) {
        var leaves: std.ArrayList(Sexp) = .empty;
        defer leaves.deinit(self.gpa);
        try sema.yieldedLeaves(self.gpa, self.source, m.join, &leaves);
        var each: std.ArrayList(u8) = .empty;
        for (leaves.items) |leaf| {
            const x = if (leaf.isKind(.read) and self.source[startOf(self, leaf)] != '?') ir.Read.operand(leaf) else leaf;
            switch (types.hands(self, x).kind) {
                .made, .jump, .none => continue,
                else => {},
            }
            try each.print(a, "{s}`+{s}`", .{ if (each.items.len > 0) " and " else "", spanText(self, x) });
        }
        const clones = if (types.exprType(self, m.join)) |ty| sema.cloneable(self.sema, sema.unwrapViews(self.sema, ty)) != .no else false;
        if (each.items.len == 0 or !clones) return err(self, pos, "{s}", .{fix});
        return err(self, pos, "{s}: write {s} in {s} for a value of its own", .{ fix, each.items, if (std.mem.indexOf(u8, each.items, " and ") == null) "its arm" else "their arms" });
    }
    const ty = types.exprType(self, m.join) orelse return err(self, pos, "{s}", .{fix});
    const value = sema.unwrapViews(self.sema, ty);
    // `+(…)` is a value of its own only bound to a new name: a call, an
    // element, or a field that keeps it would view a temporary again.
    if (sema.cloneable(self.sema, value) != .no) {
        // A leaf whose type only its context gives (`.pt(x: 4)`) has
        // none under `+`: no fix that compiles is offered.
        if (try contextTyped(self, m.join)) return err(self, pos, "{s}", .{fix});
        if (!sema.bindsNewName(self.sema, self.cur_stmt, m.shown)) return err(self, pos, "{s}: bind `+{s}` to a name first, and use a view of that name", .{ fix, shown });
        return err(self, pos, "{s}: write `+{s}` for a value of its own", .{ fix, shown });
    }
    const name = try sema.formatTypeIn(self.sema, self.arena(), value);
    if (m.join.isKind(.@"??")) {
        const left = ir.@"??".left(m.join);
        const lt = span(self, left);
        return err(self, pos, "{s}, and {s} `{s}` has no clone: use each where it is made, with `if {s} as c` … `else` …", .{ fix, article(name), name, self.source[lt.start..lt.end] });
    }
    return err(self, pos, "{s}, and {s} `{s}` has no clone: use each where it is made", .{ fix, article(name), name });
}

/// A statement's temporary, made since there were `depth` vars, that
/// `holder` (whose flow is `f`) still views after the statement,
/// which drops it: reported once.
pub fn reportTempHolder(self: *Checker, f: Flow, holder: VarId, depth: u32) Error!void {
    for (f.loans) |l| {
        if (l.root < depth or !self.isStmtTemp(l.root)) continue;
        if (live.holderLive(self, holder, self.stmt_out)) try reportTempOutlived(self, l, holder);
        return;
    }
}

/// Report each var below `depth` that keeps a loan on a var at
/// `depth` or above, which leaves scope, where the holder is live at
/// point `at` (after the walk's point when null); or, when it is not,
/// a loan on a statement's temporary that it keeps past its
/// statement. Each holder is reported once.
pub fn reportDropped(self: *Checker, depth: u32, at: ?live.Loc) Error!void {
    if (!self.viewedFrom(depth)) return;
    for (self.flows.items[0..@min(depth, self.flows.items.len)], 0..) |f, holder| {
        if (!hasLoanFrom(f.loans, depth)) continue;
        if (!(try reportHolder(self, f, @intCast(holder), depth, at, .nil, null))) try reportTempHolder(self, f, @intCast(holder), depth);
    }
}

/// Report each loan on a var at `depth` or above that `holder`
/// (whose flow is `f`) keeps, where the holder is live at point `at`
/// (after the walk's point when null). Whether it is. `scope` is the
/// code of a scope that ends as the code falls through, which drops
/// those vars at its end, `end` (`.nil` for another exit).
pub fn reportHolder(self: *Checker, f: Flow, holder: VarId, depth: u32, at: ?live.Loc, scope: Sexp, end: ?u32) Error!bool {
    if (!live.holderLive(self, holder, at)) return false;
    // Where the scope that drops them ends, when it ends as the code
    // falls through: worked out only here, for the message.
    const drop_at = endOf(self, scope);
    // A read view made through a write view may outlive that view's name:
    // what the write view sees stays viewed, by the loans the read view
    // carries of it.
    for (f.loans) |l| if (l.root >= depth and !(l.deref and l.kind == .read)) try reportShortLived(self, l, holder, if (drop_at) |d| (if (end) |e| .{ .at = d, .end = e } else null) else null);
    return true;
}

/// `<e` of a branching value (`a if c else b`, `a ?? b`, `e catch h`,
/// `e!`, `e?`): `<` takes only what its leaves give up, a value made
/// there. Any other leaf (`sema.moveLeaves`) would be left as it was,
/// or moved while its owner still drops it, so the move is written
/// where the leaf is. The first such leaf is reported; whether one was.
pub fn reportMoveLeaves(self: *Checker, top: Sexp) Error!bool {
    const ctx = self.sema;
    var leaves: std.ArrayList(sema.MoveLeaf) = .empty;
    try sema.moveLeaves(self.arena(), ctx, top, &leaves);
    for (leaves.items) |leaf| switch (leaf.source) {
        // The type checker reported it.
        .made_part => {},
        else => {
            try reportMoveLeaf(self, leaf, top, try movedEachLeaf(self, top, leaves.items));
            return true;
        },
    };
    return false;
}

/// Whether `<` written on `leaf` itself moves it: a binding, an optional
/// part taken, or an optional field that moves like a name.
fn movesWhereItIs(self: *Checker, leaf: sema.MoveLeaf) bool {
    return switch (leaf.source) {
        .binding, .optional_part => true,
        .part => if (types.exprType(self, leaf.node)) |ty| types.typeData(self, ty) == .optional else false,
        else => false,
    };
}

/// `top`, the branching value `<` is written over, with the `<` on each
/// leaf in `leaves` instead (`<a if c else <b`), where `<` there moves
/// each; null where one does not (a capture, a part that cannot move).
/// Where a name it moves is used later, a move of it is no fix: a value
/// that copies is copied (the `<` removed), one with a clone is cloned on
/// that leaf (`+a if c else <b`), and any other gets no fix. A part is
/// never asked about: `<h.p` leaves `none`, which a later use may read.
fn movedEachLeaf(self: *Checker, top: Sexp, leaves: []const sema.MoveLeaf) Error!?MovedEach {
    var used = false;
    for (leaves) |leaf| {
        if (leaf.source == .made_part) continue;
        if (!movesWhereItIs(self, leaf)) return null;
        switch (laterFix(self, leaf, top)) {
            .move => {},
            .clone => used = true,
            .copy, .none => |how| return .{ .how = how },
        }
    }
    const sp = span(self, top);
    var out: std.ArrayList(u8) = .empty;
    var at = sp.start;
    var n: usize = 0;
    var clones: usize = 0;
    for (leaves) |leaf| {
        if (leaf.source == .made_part) continue;
        const start = span(self, leaf.node).start;
        if (start < at or start > sp.end) return null;
        const cloned = used and laterFix(self, leaf, top) == .clone;
        try out.appendSlice(self.arena(), self.source[at..start]);
        try out.append(self.arena(), if (cloned) '+' else '<');
        n += 1;
        if (cloned) clones += 1;
        at = start;
    }
    try out.appendSlice(self.arena(), self.source[at..sp.end]);
    return .{ .how = if (used) .clone else .move, .text = out.items, .leaves = n, .clones = clones };
}

/// What to write on `leaf` of the branching value `top` in place of the
/// `<` over it: a move, or, for a name used later, a clone, a copy, or
/// nothing.
fn laterFix(self: *Checker, leaf: sema.MoveLeaf, top: Sexp) MovedEach.How {
    if (leaf.source != .binding or !usedLater(self, leaf.node, top)) return .move;
    // A write view of it still in use leaves it unusable: no clone or
    // copy of it can be read here either.
    if (writtenLater(self, leaf.node)) return .none;
    const ty = types.exprType(self, top);
    if (types.copies(self, ty)) return .copy;
    return switch (sema.cloneable(self.sema, ty orelse return .none)) {
        .no, .depends => .none,
        else => .clone,
    };
}

/// Whether binding `name`, a leaf of `top`, may be used once `top` has
/// its value: later in the statement, after it, in a `defer`, or in the
/// next turn of a loop (`live.usedAfter`), or through a view of it still
/// in use, a capture's or an earlier argument's among them
/// (`live.viewedByLive`); where it cannot tell, it may.
fn usedLater(self: *Checker, name: Sexp, top: Sexp) bool {
    const id = self.find(name) orelse return true;
    const sym = self.vars.items[id].sym orelse return true;
    if (live.usedAfter(self, sym, self.stmt_out) or live.viewedByLive(self, id, self.stmt_out, 0)) return true;
    const stmt = self.cur_stmt;
    // `a.name = f(<(a if c else b))` assigns a part of `a` last.
    if (stmt.isKind(.set)) {
        const target = ir.Set.target(stmt);
        if (target != .src and self.sema.symbolOf(sema.pathRoot(target)) == sym) return true;
    }
    return namedFrom(self, stmt, sym, span(self, top).end);
}

/// Whether `node` names binding `sym` at `from` or after it.
fn namedFrom(self: *Checker, node: Sexp, sym: SymbolId, from: u32) bool {
    if (node == .src) return node.src.pos >= from and self.sema.symbolOf(node) == sym;
    if (node != .list) return false;
    for (node.items()) |c| if (namedFrom(self, c, sym, from)) return true;
    return false;
}

/// Whether a write view of binding `name` (a capture's or an earlier
/// argument's among them) is still in use after the statement or in it
/// (`live.liveViewer`).
fn writtenLater(self: *Checker, name: Sexp) bool {
    const id = self.find(name) orelse return true;
    for (self.temps.items) |l| if (l.root == id and l.kind == .write) return true;
    const v = live.liveViewer(self, id, self.stmt_out, 0) orelse return false;
    return v.loan.kind == .write;
}

/// A branching value with the `<` (or, on a name used later, the `+`) on
/// each leaf it moves, how many, and how many are clones; or the copy the
/// `<` removed gives, or no fix.
const MovedEach = struct {
    how: How,
    text: []const u8 = "",
    leaves: usize = 0,
    clones: usize = 0,

    const How = enum { move, clone, copy, none };
};

/// `each` is `top` with the `<` on each leaf (`movedEachLeaf`), shown as
/// the fix where it moves them all.
pub fn reportMoveLeaf(self: *Checker, leaf: sema.MoveLeaf, top: Sexp, each: ?MovedEach) Error!void {
    const place = leaf.node;
    // A part of a branching value is shown as written.
    const shown = if (leaf.source == .branch_part) spanText(self, place) else try placeText(self, place);
    const at_exit = top.isKind(.propagate) or top.isKind(.propagate_none);
    const ty = types.exprType(self, place);
    // An optional field that moves like a name (`sema.moveSource`) is
    // moved inside the branch, as a binding is.
    const moves = leaf.source == .part and ty != null and types.typeData(self, ty.?) == .optional;
    switch (leaf.source) {
        .capture => try errAt(self, place, "`<` here would leave `{s}` as it was: the closure keeps its capture for every call; remove the `<` to copy it", .{shown}),
        .declared => try errAt(self, place, "`<` here would leave `{s}` as it was: it lives for the whole program; remove the `<` to copy it", .{shown}),
        else => if (moves or leaf.source == .binding or leaf.source == .optional_part) {
            const verb = if (leaf.source == .optional_part) "take" else "move";
            if (at_exit) {
                try errAt(self, place, "`<` here would copy `{s}` out without moving it; {s} it before the `?` or `!`: `(<{s}){s}`", .{ shown, verb, shown, if (top.isKind(.propagate)) "!" else "?" });
            } else if (each) |fix| switch (fix.how) {
                // Every leaf `<` would leave moves where it is: the fix
                // moves each, and more than one is "each branch".
                .move => if (fix.leaves > 1) {
                    try errAt(self, place, "`<` here would copy `{s}` out without moving it; {s} each branch: `{s}`", .{ shown, verb, fix.text });
                } else try errAt(self, place, "`<` here would copy `{s}` out without moving it; {s} it inside the branch: `{s}`", .{ shown, verb, fix.text }),
                // A name moved there is used later: no move is a fix.
                .copy => try errAt(self, place, "`<` here would copy `{s}` out without moving it, and a name it would move is used later; remove the `<` to copy it", .{shown}),
                .clone => try errAt(self, place, "`<` here would copy `{s}` out without moving it, and a name it would move is used later; write `{s}` to clone {s}", .{ shown, fix.text, if (fix.leaves == 1) "it" else if (fix.clones == fix.leaves) "each branch" else "the name used later" }),
                .none => try errAt(self, place, "`<` here would copy `{s}` out without moving it, and a name it would move is used later", .{shown}),
            } else switch (laterFix(self, leaf, top)) {
                .move => try errAt(self, place, "`<` here would copy `{s}` out without moving it; {s} it inside the branch: `<{s}`", .{ shown, verb, shown }),
                .clone => try errAt(self, place, "`<` here would copy `{s}` out without moving it, and it is used later; clone it inside the branch: `+{s}`", .{ shown, shown }),
                .copy => try errAt(self, place, "`<` here would copy `{s}` out without moving it, and it is used later; remove the `<` to copy it", .{shown}),
                .none => try errAt(self, place, "`<` here would copy `{s}` out without moving it, and it is used later", .{shown}),
            }
        } else if (ty != null and (types.copies(self, ty) or types.refOfType(self, ty) == .read)) {
            try errAt(self, place, "`<` here would leave `{s}` as it was: it copies; remove the `<` to copy it", .{shown});
        } else if (leaf.source == .branch_part) {
            try errAt(self, place, "`<` here would copy `{s}` out without moving it, and the binding its branch reads would still drop it; exchange the part where it is owned, with `swap`", .{shown});
        } else try errAt(self, place, "`<` here would copy `{s}` out without moving it, and a field that is not optional cannot be moved out; {s}", .{ shown, try exchangeHint(self, ty, shown, "exchange it") }),
    }
}

/// What a bare use that would copy a moving value names: a binding,
/// or a field or element, which stays where it is.
pub const Aliased = enum { name, field, element };

/// A bare use that would copy a value that moves: say what holds the
/// value, and every way to write what is meant (move, clone, view).
pub fn reportAlias(self: *Checker, pos: u32, what: []const u8, aliased: Aliased, k: Owning, sink: Sink, ty: ?TypeId, part: ?Sexp) Error!void {
    if (k == .generic) {
        // Fine for plain data: each instantiation is checked.
        if (ty) |t| try generic.requirePlain(self, pos, t, false);
        return;
    }
    const a = self.arena();
    const ctx = self.sema;
    const t = ty orelse return;
    const shown = try sema.formatTypeIn(ctx, a, t);
    const is_name = aliased == .name;
    var fixes: std.ArrayList([]const u8) = .empty;
    // A name moves; a part moves out only from an optional, which
    // `<` leaves `none`, unless nothing can assign its binding
    // (`sema.moveSource`).
    // A part of what a match binds by reading a place moves once the
    // match takes the place: `<` there comes first.
    const subject: []const u8 = if (part) |p| if (transfer.resolvePlace(self, p)) |at| self.vars.items[at.root].read_subject else "" else "";
    if (!is_name and subject.len > 0 and sema.cloneable(ctx, t) != .bump) {
        try fixes.append(a, try a.print("`<{s}` where it is matched, so its fields are owned, then `<{s}` to move this one", .{ subject, what }));
    }
    if (is_name) {
        // `<v?` would move what `v?` gives, not `v`.
        try fixes.append(a, if (self.inner_name == .propagated) try a.print("`(<{s})` to move it", .{what}) else try a.print("`<{s}` to move it", .{what}));
    } else if (types.typeData(self, t) == .optional) if (part) |p| {
        // `<b.o?`, as `<v?`, would move what `b.o?` gives.
        const end = span(self, p).end;
        const passed = end < self.source.len and self.source[end] == '?';
        const moved = try a.print("{s}<{s}{s}", .{ if (passed) "(" else "", what, if (passed) ")" else "" });
        if (sema.moveSource(ctx, p) == .part) {
            try fixes.append(a, try a.print("`{s}` to move it out", .{moved}));
        } else if (!ctx.untakeableAt(p)) try fixes.append(a, try a.print("`{s}` to take it out (leaving `none`)", .{moved}));
    };
    switch (sema.cloneable(ctx, t)) {
        .no => {},
        .bump => try fixes.append(a, try a.print("`+{s}` for another handle", .{what})),
        else => try fixes.append(a, try a.print("`+{s}` to {s}", .{ what, if (sink == .argument) "pass a clone" else "clone it" })),
    }
    if (sink == .binding and self.inner_name == .no) try fixes.append(a, try a.print("`?{s}` to view it", .{what}));
    const callee = if (sink == .argument) try ownerCallee(self, pos) else null;
    var msg: std.ArrayList(u8) = .empty;
    if (callee) |f| {
        try msg.print(a, "`{s}` takes ownership of {s} `{s}`, and `{s}` can't be copied", .{ f.name, article(shown), shown, what });
    } else {
        const holds = switch (k) {
            .shared, .weak => try a.print("is {s} `{s}` handle", .{ article(shown), shown }),
            .unique => try a.print("is a unique `{s}`", .{shown}),
            else => try a.print("owns {s} `{s}`", .{ article(shown), shown }),
        };
        const into = switch (sink) {
            .binding => if (self.inner_name != .no) "out" else "by `=`",
            .argument => "into an argument",
            .field => "into a field",
            .element => "into an array",
            .allocation => "into a counted handle",
            .box => "into a box",
            .ret => "out by `return`",
            .brk => "out by `break`",
        };
        try msg.print(a, "`{s}` {s}, which can't be copied {s}", .{ what, holds, into });
    }
    if (fixes.items.len > 0) {
        try msg.appendSlice(a, ": write ");
        for (fixes.items, 0..) |fix, n| {
            if (n > 0) try msg.appendSlice(a, if (n + 1 < fixes.items.len) ", " else if (fixes.items.len > 2) ", or " else " or ");
            try msg.appendSlice(a, fix);
        }
    } else {
        try msg.appendSlice(a, if (aliased == .element) ", has no clone, and can't be moved out of what holds it" else ", has no clone, and can't be moved out of its parent");
    }
    if (callee) |f| {
        const param = f.param orelse shown;
        if (param.len == 0) {
            try msg.print(a, "; if `{s}` only reads it, make its parameter a read view", .{f.name});
        } else try msg.print(a, "; if `{s}` only reads it, make its parameter {s} `?{s}`", .{ f.name, article(param), param });
    }
    const n = self.diagnostics.items.len;
    self.alias_reports += 1;
    try err(self, pos, "{s}", .{msg.items});
    // An error of a set with fields moves since 0.7 (`json.Error`'s
    // `at` made it copy before): which of `<` and `+` keeps the meaning
    // is the writer's to say.
    if (self.diagnostics.items.len > n and sema.isErrorSet(ctx, t) and sema.setHasFields(ctx, t)) self.diagnostics.items[n].fix = &error_moves;
}

const error_moves: diag.Fix = .{ .rule = fixits.byId("error.moves").id, .kind = .suggestion };

/// The function or method whose argument at `pos` is the one being
/// walked (`arg_call`), when it is declared: its parameter could be
/// a view. Null for a constructor, a closure, or a built-in method.
/// `param` is the parameter's declared type where it mentions a type
/// parameter (`T`), which the hint writes in place of the argument's,
/// or empty where that parameter is not known.
pub fn ownerCallee(self: *Checker, pos: u32) Error!?struct { name: []const u8, param: ?[]const u8 = null } {
    const call = self.arg_call orelse return null;
    const ctx = self.sema;
    const args = ir.Call.args(call);
    const index = for (args, 0..) |arg, i| {
        const sp = ctx.span(arg);
        if (pos >= sp.start and pos < sp.end) break i;
    } else return null;
    const callee = ir.Call.callee(call);
    if (callee == .src) {
        const sym = ctx.symbols.items[ctx.symbolOf(callee) orelse return null];
        if (sym.kind != .function) return null;
        const f = switch (ctx.types.get(sym.ty)) {
            .function => |f| f,
            else => return .{ .name = types.text(self, callee) },
        };
        // A generic parameter is named as declared; a positional
        // argument fills the parameter at its place.
        if (!sema.isGenericFn(ctx, f)) return .{ .name = types.text(self, callee) };
        // By name, the parameter is not known here: the hint names
        // no type (`param` empty).
        for (args[0 .. index + 1]) |arg| if (arg.isKind(.kwarg)) return .{ .name = types.text(self, callee), .param = "" };
        if (index >= f.params.len) return .{ .name = types.text(self, callee), .param = "" };
        if (!sema.containsTypeVar(ctx, f.params[index])) return .{ .name = types.text(self, callee) };
        return .{ .name = types.text(self, callee), .param = try sema.formatTypeIn(ctx, self.arena(), f.params[index]) };
    }
    if (!callee.isKind(.member) or rules.namesType(self, callee) or generic.callsFunctionField(self, call, callee)) return null;
    var obj = ir.Member.object(callee);
    if (obj.isKind(.write) or obj.isKind(.read) or obj.isKind(.move)) obj = ir.get(obj, .operand);
    if (types.builtinName(self, types.exprType(self, obj)) != null) return null;
    return .{ .name = types.text(self, ir.Member.name(callee)) };
}

/// A store of view `l` into var `id`, which `l` is a loan on a part
/// of (`absorbLoans`): the part it went in by is the view in `views`
/// on `id`, if there is one.
pub fn reportSelfView(self: *Checker, id: VarId, l: Loan, views: []const Loan, pos: u32, via: ?[]const u8) Error!void {
    const into_path = for (views) |x| {
        if (x.root == id and !x.ext) break x.path;
    } else whole_path;
    const into = try pathText(self, id, into_path);
    const viewed = try pathText(self, l.root, l.path);
    // One the closure's captures were reported for, where it is made.
    const pair = try std.fmt.allocPrint(self.arena(), "{s} <- {s}", .{ into, viewed });
    for (self.closure_self_views.items) |p| if (std.mem.eql(u8, p, pair)) return;
    if (self.capturing) try self.closure_self_views.append(self.arena(), pair);
    if (via != null) {
        try err(self, pos, "cannot store in `{s}` a view of `{s}`: a value never holds a view of itself", .{ into, viewed });
    } else try err(self, pos, "cannot let this call store a view of `{s}` in `{s}`: a value never holds a view of itself", .{ viewed, into });
    try noteLoan(self, l);
}

/// How a move-out diagnostic says to exchange `path`, of type `ty`:
/// with `swap`, or, for a Cell, which `swap` never exchanges, with the
/// Cell's own swap; a value that holds a Cell is never exchanged
/// (`sema.holdsMarkedValue`, the one classifier).
pub fn exchangeHint(self: *Checker, ty: ?TypeId, path: []const u8, lead: []const u8) Error![]const u8 {
    const ctx = self.sema;
    if (ty) |t| if (sema.holdsMarkedValue(ctx, t)) {
        if (sema.isCell(ctx, t)) return std.fmt.allocPrint(self.arena(), "exchange its value with the Cell's own swap instead: `old = (!{s}).swap(v)`", .{path});
        return std.fmt.allocPrint(self.arena(), "it changes only by its marked calls, and is never exchanged whole", .{});
    };
    return std.fmt.allocPrint(self.arena(), "{s}: `old = swap(!{s}, v)`", .{ lead, path });
}

/// What to write instead of taking a captured `name` of type `ty` out
/// of its closure: what `+` gives, where it gives anything, and for
/// a shared handle a weak one too.
pub fn captureFix(self: *Checker, name: []const u8, ty: ?TypeId) Error![]const u8 {
    const ctx = self.sema;
    const t = ty orelse return "";
    const a = self.arena();
    return switch (sema.cloneable(ctx, t)) {
        .no, .depends => "",
        .bump => if (types.owningKind(self, t)) |k| switch (k) {
            .shared => a.print("; write `+{s}` for another handle, or `~{s}` for a weak one", .{ name, name }),
            else => a.print("; write `+{s}` for another weak handle", .{name}),
        } else "",
        else => a.print("; write `+{s}` for a clone", .{name}),
    };
}

/// A closure binding used as a value.
pub fn errClosureValue(self: *Checker, pos: u32, name: []const u8) Error!void {
    try err(self, pos, "closure `{s}` cannot be moved, returned, stored, or copied; call it as `{s}()`, pass it to a call as `?{s}`, or make the literal owned (`*|...| body`) to pass it around", .{ name, name, name });
}

pub fn errOnceUse(self: *Checker, e: Sexp) Error!void {
    const name = types.text(self, e);
    try err(self, e.src.pos, "`{s}` is called at most once (`once`), so it is only called, `{s}()`, or passed to another `once` parameter", .{ name, name });
}

/// `!a[i]` and `!a[j]`: write views of two elements of the one
/// collection `a`, as the source spells them.
pub fn sameCollection(self: *const Checker, a: Sexp, b: Sexp) ?struct { base: []const u8, i: []const u8, j: []const u8 } {
    if (!a.isKind(.write) or !b.isKind(.write)) return null;
    const ea = ir.Write.operand(a);
    const eb = ir.Write.operand(b);
    if (!ea.isKind(.index) or !eb.isKind(.index) or rig.isRangeIndex(ea) or rig.isRangeIndex(eb)) return null;
    const base = spanText(self, ir.Index.object(ea));
    if (base.len == 0 or !std.mem.eql(u8, base, spanText(self, ir.Index.object(eb)))) return null;
    return .{ .base = base, .i = spanText(self, ir.Index.index(ea)), .j = spanText(self, ir.Index.index(eb)) };
}

// -----------------------------------------------------------------------------
// Names of places and values, as messages spell them
// -----------------------------------------------------------------------------

pub fn spanText(self: *const Checker, node: Sexp) []const u8 {
    const sp = span(self, node);
    return diag.textOf(self.source, sp);
}

/// Place `path` of var `root`, as the source names it (`p.a.b`).
/// How var `v` is named to a reader: its name, or, for the parameter
/// a group's field became, `group.field`, as the body reads it.
pub fn varText(self: *Checker, v: Var) Error![]const u8 {
    const sym = v.sym orelse return v.name;
    const group = self.sema.group_fields.get(sym) orelse return v.name;
    return sema.memberText(self.arena(), group, v.name);
}

pub fn pathText(self: *Checker, root: VarId, path: PathId) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(self.arena(), try varText(self, self.vars.items[root]));
    try self.paths.appendText(self.arena(), &out, path);
    // Self's member is `@name`, with no `.`.
    if (std.mem.eql(u8, self.vars.items[root].name, "@") and out.items.len > 2) _ = out.orderedRemove(1);
    return out.items;
}

/// `placeText` of `obj`, the object of a field or an element: in
/// parentheses where it is no name, path, or call (`(a if c else b).name`),
/// as the parser drops them and the text must read back as one value.
fn objectText(self: *Checker, obj: Sexp) Error![]const u8 {
    const text = try placeText(self, obj);
    var inner = obj;
    while (inner == .list and isSigil(inner)) inner = ir.get(inner, .operand);
    const bare = switch (inner) {
        .list => switch (inner.kind() orelse return text) {
            .member, .index, .call, .inst, .paren, .array => true,
            else => false,
        },
        else => true,
    };
    return if (bare) text else self.arena().print("({s})", .{text});
}

fn isSigil(e: Sexp) bool {
    return switch (e.kind() orelse return false) {
        .read, .write, .move, .clone, .share, .box, .weak => true,
        else => false,
    };
}

pub fn placeText(self: *Checker, e: Sexp) Error![]const u8 {
    switch (e) {
        .src => return types.text(self, e),
        .list => switch (e.kind() orelse return "expression") {
            .member => return sema.memberText(self.arena(), try objectText(self, ir.Member.object(e)), types.text(self, ir.Member.name(e))),
            .index => return self.arena().print("{s}[{s}]", .{ try objectText(self, ir.Index.object(e)), spanText(self, ir.Index.index(e)) }),
            // A sigil: the place it wraps.
            .read, .write, .move, .clone, .share, .box, .weak => return placeText(self, ir.get(e, .operand)),
            // Any other value (`mk()`): as written.
            else => return spanText(self, e),
        },
        else => return "expression",
    }
}
