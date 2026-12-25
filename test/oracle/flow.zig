//! The dataflow over the core: which vars are live (backward), which
//! may be empty and which loans each var carries (forward, to a
//! fixpoint), and the checks each op must pass. A loan is live where a
//! var carrying it is live (Core: "a loan lasts until the last use of
//! every view that carries it").

const std = @import("std");
const core = @import("core.zig");

const VarId = core.VarId;
const LoanId = core.LoanId;

/// A set of small integers.
const Bits = struct {
    words: []u64,

    fn init(a: std.mem.Allocator, n: usize) !Bits {
        const w = try a.alloc(u64, (n + 63) / 64);
        @memset(w, 0);
        return .{ .words = w };
    }

    fn clone(self: Bits, a: std.mem.Allocator) !Bits {
        return .{ .words = try a.dupe(u64, self.words) };
    }

    fn set(self: Bits, i: usize) void {
        self.words[i / 64] |= @as(u64, 1) << @intCast(i % 64);
    }

    fn unset(self: Bits, i: usize) void {
        self.words[i / 64] &= ~(@as(u64, 1) << @intCast(i % 64));
    }

    fn has(self: Bits, i: usize) bool {
        return self.words[i / 64] & (@as(u64, 1) << @intCast(i % 64)) != 0;
    }

    fn clear(self: Bits) void {
        @memset(self.words, 0);
    }

    fn copyFrom(self: Bits, other: Bits) void {
        @memcpy(self.words, other.words);
    }

    /// self |= other; whether anything changed.
    fn merge(self: Bits, other: Bits) bool {
        var changed = false;
        for (self.words, other.words) |*x, y| {
            const n = x.* | y;
            if (n != x.*) changed = true;
            x.* = n;
        }
        return changed;
    }
};

/// What is known before an op: the vars that may be empty, the fields
/// moved out of a var that may be (`core.Func.holes`), and the loans
/// each var may carry.
const State = struct {
    empty: Bits,
    gone: Bits,
    /// The vars that may hold a task that can fail, waited for on no path
    /// here (T3).
    owed: Bits,
    /// The loans whose place may still be the one they were made on: its
    /// var's scope has not ended since, which a loop's next pass opens
    /// anew.
    same: Bits,
    holds: []Bits,

    fn init(a: std.mem.Allocator, nv: usize, nl: usize, nh: usize) !State {
        const holds = try a.alloc(Bits, nv);
        for (holds) |*h| h.* = try Bits.init(a, nl);
        return .{ .empty = try Bits.init(a, nv), .gone = try Bits.init(a, nh), .owed = try Bits.init(a, nv), .same = try Bits.init(a, nl), .holds = holds };
    }

    fn clone(self: State, a: std.mem.Allocator) !State {
        const holds = try a.alloc(Bits, self.holds.len);
        for (holds, self.holds) |*h, s| h.* = try s.clone(a);
        return .{ .empty = try self.empty.clone(a), .gone = try self.gone.clone(a), .owed = try self.owed.clone(a), .same = try self.same.clone(a), .holds = holds };
    }

    fn merge(self: State, other: State) bool {
        var changed = self.empty.merge(other.empty);
        changed = self.gone.merge(other.gone) or changed;
        changed = self.owed.merge(other.owed) or changed;
        changed = self.same.merge(other.same) or changed;
        for (self.holds, other.holds) |h, o| changed = h.merge(o) or changed;
        return changed;
    }
};

const Checker = struct {
    a: std.mem.Allocator,
    f: *core.Func,
    nv: usize,
    nl: usize,
    live_out: []Bits,
    /// The read loan each write loan reads as, in what a call returns.
    twins: []?LoanId,
    /// For a function that holds a task: the loan each write loan is in a
    /// task's place a call may have stored it in (`core.Loan.stored`).
    in_place: []?LoanId = &.{},
    /// For a function that makes a task: the caller's loan on each
    /// parameter whose value may write what it views, as one to write.
    writes_of: []?LoanId = &.{},
    /// For a loan on a part of what a write view views (`deref`, with a
    /// path): the same loan on all of it. Defining the view anew points
    /// it at another value, which the path does not describe.
    wholes: []?LoanId = &.{},
    /// Scratch: an op's flow before its write loans are read only.
    full: Bits = undefined,
    /// Scratch: what an op stores (`gains`, `through`), before and after
    /// its write loans are read only; and `take`'s loans.
    stored: Bits = undefined,
    stored_full: Bits = undefined,
    stored_wo: Bits = undefined,
    stored_full_wo: Bits = undefined,
    seen: Bits = undefined,
    work: Bits = undefined,
    /// Scratch: what each of a call's several results carries.
    part_flows: []Bits = &.{},
    /// Each write-view parameter's `held` loan.
    held_of: []?LoanId = &.{},
    /// The write-view parameter each local write view was moved or
    /// copied out of, through any temporaries (`viewsOf`).
    view_of: []?VarId = &.{},
    /// Scratch for `untake`: the vars the taken place is reached through.
    chain: []bool = &.{},
    finding: ?core.Finding = null,

    fn report(self: *Checker, rule: core.Rule, pos: u32, comptime fmt: []const u8, args: anytype) !void {
        if (self.finding != null) return;
        self.finding = .{ .rule = rule, .pos = pos, .reason = try self.a.print(fmt, args) };
    }

    fn name(self: *Checker, v: VarId) []const u8 {
        return self.f.vars.items[v].name;
    }

    // ---- liveness -------------------------------------------------------

    /// live-before from live-after, across one op.
    fn liveStep(self: *Checker, op: core.Op, live: Bits) void {
        if (op.def) |d| live.unset(d);
        for (op.parts) |p| live.unset(p.v);
        if (op.kill) |k| {
            live.unset(k);
            // A user `drop` body reads what the value views; any other
            // drop only releases memory, and uses no view (Core s6).
            if (self.f.vars.items[k].drop_reads) live.set(k);
        }
        for (op.reads) |v| live.set(v);
        for (op.moves) |v| live.set(v);
        for (op.uses) |v| live.set(v);
        for (op.keep) |v| live.set(v);
    }

    fn liveness(self: *Checker) !void {
        const blocks = self.f.blocks.items;
        self.live_out = try self.a.alloc(Bits, blocks.len);
        const live_in = try self.a.alloc(Bits, blocks.len);
        for (self.live_out, live_in) |*o, *i| {
            o.* = try Bits.init(self.a, self.nv);
            i.* = try Bits.init(self.a, self.nv);
        }
        const tmp = try Bits.init(self.a, self.nv);
        var changed = true;
        while (changed) {
            changed = false;
            var bi = blocks.len;
            while (bi > 0) {
                bi -= 1;
                const b = blocks[bi];
                for (b.succs.items) |s| changed = self.live_out[bi].merge(live_in[s]) or changed;
                tmp.copyFrom(self.live_out[bi]);
                var oi = b.ops.items.len;
                while (oi > 0) {
                    oi -= 1;
                    self.liveStep(b.ops.items[oi], tmp);
                }
                changed = live_in[bi].merge(tmp) or changed;
            }
        }
    }

    // ---- loans ----------------------------------------------------------

    /// The loans an op hands to what it defines (Core: one view makes one
    /// loan, which every copy of the view carries).
    /// A call's result, and what it stores, carry the loans of only some
    /// of what it reads and takes (`skip` the others, Core s7).
    fn flowOf(self: *Checker, op: core.Op, st: State, out: Bits, skip: []const VarId, with_loan: bool) void {
        out.clear();
        for (op.reads) |v| if (std.mem.findScalar(VarId, skip, v) == null) {
            _ = out.merge(st.holds[v]);
        };
        for (op.moves) |v| if (std.mem.findScalar(VarId, skip, v) == null) {
            _ = out.merge(st.holds[v]);
        };
        if (op.carry) {
            for (self.f.loans.items, 0..) |l, li| {
                if (l.pointer and !l.external) out.unset(li);
            }
        }
        if (op.unpoint) {
            const extra = self.full;
            extra.clear();
            for (self.f.loans.items, 0..) |l, li| {
                if (!out.has(li) or !l.pointer or l.external) continue;
                out.unset(li);
                _ = extra.merge(st.holds[l.root]);
            }
            _ = out.merge(extra);
        }
        if (op.untake) self.untake(op.reads[0], op.def, st, out);
        if (op.loan) |l| if (with_loan) out.set(l);
    }

    /// What a value taken out of a place reached from `root` carries:
    /// what the place's value held. A write loan in `out` is a view on
    /// the path to the place, never in the value, which holds no write
    /// view (Core §5); it stands for what its target holds. The caller's
    /// loan on a write-view parameter on the path stands for its `held`
    /// twin. A value that may hold a write view keeps every loan.
    fn untake(self: *Checker, root: VarId, def: ?VarId, st: State, out: Bits) void {
        if (def) |d| if (self.f.vars.items[d].holds_writes) return;
        @memset(self.chain, false);
        self.chain[root] = true;
        var changed = true;
        var rounds: usize = 0;
        while (changed and rounds <= self.nl) : (rounds += 1) {
            changed = false;
            for (self.f.loans.items, 0..) |l, li| {
                if (!out.has(li) or l.external or l.mode != .write) continue;
                out.unset(li);
                _ = out.merge(st.holds[l.root]);
                self.chain[l.root] = true;
                changed = true;
            }
        }
        for (self.f.loans.items, 0..) |l, li| {
            if (!out.has(li) or !l.external or l.held or !self.chain[l.root]) continue;
            const held = self.held_of[l.root] orelse continue;
            out.unset(li);
            out.set(held);
        }
    }

    /// What a generic body's call stores where only `T`s go
    /// (`core.Op.caller_only`): each loan on a place here stands for what
    /// that place holds, until only the caller's loans are left.
    fn callerLoans(self: *Checker, st: State, out: Bits) void {
        const work = self.work;
        const seen = self.seen;
        work.copyFrom(out);
        seen.clear();
        out.clear();
        var pending = true;
        while (pending) {
            pending = false;
            for (self.f.loans.items, 0..) |l, li| {
                if (!work.has(li) or seen.has(li)) continue;
                seen.set(li);
                if (l.external) {
                    out.set(li);
                } else if (work.merge(st.holds[l.root])) pending = true;
            }
        }
    }

    /// Add the flowing loans a var can carry: none if its type holds no
    /// view, and only those it keeps (`core.Func.keeps`): a `?String` read
    /// out through a `?String` carries the `?String`'s loans, not the loan
    /// on the place it was read from. With `slices` (`core.Op.slices`), a
    /// pointer loan brings the one on its place's elements.
    fn take(self: *Checker, v: VarId, st: State, flow: Bits, slices: bool) void {
        const vr = self.f.vars.items[v];
        if (!vr.holds_views) return;
        // A loan the var does not keep stands for the loans its place's
        // var holds now, judged the same way.
        const seen = self.seen;
        seen.clear();
        var pending = true;
        const work = self.work;
        work.copyFrom(flow);
        while (pending) {
            pending = false;
            for (self.f.loans.items, 0..) |l, li| {
                if (!work.has(li) or seen.has(li)) continue;
                seen.set(li);
                if (slices) if (self.f.elemsOf(v, li)) |e| st.holds[v].set(e);
                if (l.external or self.f.keeps(v, li)) {
                    st.holds[v].set(li);
                } else if (l.root != v and work.merge(st.holds[l.root])) pending = true;
            }
        }
    }

    /// A var a call or store may have left a view in takes the flowing
    /// loans, but never a loan on itself.
    fn gain(self: *Checker, g: VarId, st: State, flow: Bits, slices: bool) void {
        self.gainOnly(g, st, flow, slices);
        self.toCaller(g, st, flow, false);
    }

    /// What is stored in a var that took a write-view parameter's view
    /// (`x = <w`, `if <w as x`) is stored in what the caller viewed: the
    /// parameter, which the caller reads after the return, takes it too
    /// (Core s7).
    fn toCaller(self: *Checker, v: VarId, st: State, flow: Bits, by_take: bool) void {
        const p = self.view_of[v] orelse return;
        if (by_take) self.take(p, st, flow, false) else self.gainOnly(p, st, flow, false);
    }

    /// Whether what a call stores in `v`'s place may write what it views
    /// from there on: a write view, or a task the call made and gave one,
    /// whose loan its type does not name.
    fn keepsWrites(self: *Checker, v: VarId) bool {
        const vr = self.f.vars.items[v];
        return vr.holds_writes or vr.holds_task;
    }

    fn gainOnly(self: *Checker, g: VarId, st: State, flow: Bits, slices: bool) void {
        const vr = self.f.vars.items[g];
        if (!vr.holds_views) return;
        const in_place = vr.holds_task and !vr.holds_writes;
        for (self.f.loans.items, 0..) |l, li| {
            if (!flow.has(li) or (!l.external and l.root == g)) continue;
            if (!vr.holds_pointers and !(l.external or self.f.keeps(g, li))) continue;
            st.holds[g].set(if (in_place) self.in_place[li] orelse li else li);
            if (slices) if (self.f.elemsOf(g, li)) |e| st.holds[g].set(if (in_place) self.in_place[e] orelse e else e);
        }
    }

    /// Whether `v` is a write-view parameter: what it views is the
    /// caller's, which holds what the body stored there after `v` itself
    /// is moved on (`x = <w`).
    fn callerReaches(self: *Checker, v: VarId) bool {
        const vr = self.f.vars.items[v];
        return vr.param and vr.kind == .write_view;
    }

    /// `v` is defined anew: a loan another var still holds on a part of
    /// what it viewed is on all of it from here (`wholes`).
    fn widen(self: *Checker, v: VarId, st: State) void {
        for (self.wholes, 0..) |whole, li| {
            const w = whole orelse continue;
            if (self.f.loans.items[li].root != v) continue;
            for (st.holds) |h| if (h.has(li)) {
                h.unset(li);
                h.set(w);
            };
        }
    }

    /// Add to what a task is given the caller's loans to write: those of a
    /// parameter that a value here may write by, given whole (`f(<p)&`).
    fn callerWrites(self: *Checker, op: core.Op, st: State, flow: Bits) void {
        for ([_][]const VarId{ op.reads, op.moves }) |g| for (g) |v| {
            const vr = self.f.vars.items[v];
            if (vr.marked or !(vr.kind == .write_view or vr.holds_writes)) continue;
            for (self.f.loans.items, 0..) |l, li| {
                if (l.external and st.holds[v].has(li)) if (self.writes_of[l.root]) |w| flow.set(w);
            }
        };
    }

    /// Replace each write loan in a flow by its read twin.
    fn readOnly(self: *Checker, flow: Bits) void {
        for (self.twins, 0..) |twin, li| {
            if (twin) |t| if (flow.has(li)) {
                flow.unset(li);
                flow.set(t);
            };
        }
    }

    // ---- holes ----------------------------------------------------------

    /// The path of `v` an op touches (Core §5: "A use touches the path it
    /// names"): what its access names, or else all of `v`.
    fn touched(op: core.Op, v: VarId) []const core.Step {
        if (op.access) |acc| if (acc.root == v and !acc.deref) return acc.path;
        return &.{};
    }

    /// Whether `op` touches a path of `v` that overlaps `hole`: the path
    /// its access names, or each of the places it reaches (`Op.paths`),
    /// or else all of `v`.
    fn touchesHole(op: core.Op, v: VarId, hole: []const core.Step) bool {
        if (op.access) |acc| if (acc.root == v and !acc.deref) return !disjoint(hole, acc.path);
        var any = false;
        for (op.paths) |p| if (p.v == v) {
            any = true;
            if (!disjoint(hole, p.path)) return true;
        };
        return !any;
    }

    /// Whether `op` assigns the path of `v` it touches (`p.f = x`), which
    /// makes a field moved out there, or below, usable again.
    fn assigns(op: core.Op, v: VarId) bool {
        if (op.what != .assign or op.weak == null or op.weak.? != v) return false;
        const acc = op.access orelse return false;
        return acc.root == v and !acc.deref and acc.kind == .write and acc.path.len > 0;
    }

    /// Whether `path` starts with `prefix`.
    fn within(prefix: []const core.Step, path: []const core.Step) bool {
        if (prefix.len > path.len) return false;
        for (prefix, path[0..prefix.len]) |s, t| {
            if (s == .elem or t == .elem) {
                if (!(s == .elem and t == .elem)) return false;
            } else if (!std.mem.eql(u8, s.field, t.field)) return false;
        }
        return true;
    }

    /// `v` holds a whole value from here (a definition, a drop, or a
    /// move of all of it): no field of it is moved out.
    fn fillHoles(self: *Checker, v: VarId, st: State) void {
        for (self.f.holes.items, 0..) |h, i| if (h.root == v) st.gone.unset(i);
    }

    fn pathText(self: *Checker, v: VarId, path: []const core.Step) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(self.a, self.name(v));
        for (path) |s| switch (s) {
            .field => |f| {
                try out.append(self.a, '.');
                try out.appendSlice(self.a, f);
            },
            .elem => try out.appendSlice(self.a, "[_]"),
        };
        return out.items;
    }

    /// Apply an op to the state (after its checks).
    fn transfer(self: *Checker, op: core.Op, st: State, flow: Bits) void {
        // A field assigned again is usable, and so is all below it.
        if (op.weak) |w| if (assigns(op, w)) {
            const path = touched(op, w);
            for (self.f.holes.items, 0..) |h, i| {
                if (h.root == w and within(path, h.path)) st.gone.unset(i);
            }
        };
        if (op.def) |d| self.fillHoles(d, st);
        for (op.parts) |p| self.fillHoles(p.v, st);
        for (op.moves) |v| self.fillHoles(v, st);
        if (op.kill) |k| self.fillHoles(k, st);
        if (op.hole) |h| st.gone.set(h);
        self.settle(op, st);
        if (op.def) |d| self.widen(d, st);
        self.flowOf(op, st, flow, op.no_result, op.result_loan);
        if (op.made) self.callerLoans(st, flow);
        const stored = self.stored;
        self.flowOf(op, st, stored, op.no_store, op.store_loan);
        if (op.caller_only) self.callerLoans(st, stored);
        // What a call hands back or stores is a read view of what it was
        // given write views of, unless it may itself be or hold a write
        // view (Core s7: a result that holds no write view carries its
        // loans as read loans, even of a write view argument), and a write
        // view pushed into a List of them stays one (Core §5).
        const stored_full = self.stored_full;
        stored_full.copyFrom(stored);
        if (op.what == .call) {
            self.readOnly(stored);
            const wants_write = op.task_writes or if (op.def) |d| self.f.vars.items[d].kind == .write_view or self.f.vars.items[d].holds_writes else false;
            if (!wants_write) self.readOnly(flow);
            if (op.task_writes) self.callerWrites(op, st, flow);
        }
        // Each of several results carries what its own type could view,
        // as a read loan unless it may itself be or hold a write view.
        for (op.parts, self.part_flows[0..op.parts.len]) |p, pf| {
            self.widen(p.v, st);
            self.flowOf(op, st, pf, p.no_result, p.result_loan);
            const pv = self.f.vars.items[p.v];
            if (op.what == .call and !(pv.kind == .write_view or pv.holds_writes)) self.readOnly(pf);
        }
        // What the receiver itself takes leaves out the call's own view of
        // it: a callee cannot store a view of `@` through `@`, whose
        // write it is (the compiler rejects `!@w.push(?@n)`). In
        // another `!` argument it may store that view, which keeps the
        // receiver viewed while the argument holds it (SPEC "Second-class
        // views").
        const stored_wo = self.stored_wo;
        const stored_full_wo = self.stored_full_wo;
        stored_wo.copyFrom(stored);
        stored_full_wo.copyFrom(stored_full);
        if (op.what == .call) if (op.loan) |own| {
            stored_full_wo.unset(own);
            stored_wo.unset(own);
            if (self.twins[own]) |tw| stored_wo.unset(tw);
        };
        // A call may store what it was handed in what it was given write
        // views of (Core s6, SPEC §7 "Second-class views"), before its
        // result is handed back: a loan its result does not keep stands
        // for what its place holds after the call (`take`).
        for (op.gains) |g| {
            const own_recv = op.recv_root != null and op.recv_root.? == g;
            const sf = if (own_recv) stored_full_wo else stored_full;
            const sr = if (own_recv) stored_wo else stored;
            self.gain(g, st, if (self.keepsWrites(g)) sf else sr, op.slices);
        }
        // What a write view stores into, or lets a call store into, is
        // what its write loans are on.
        for (op.through) |t| {
            const own_recv = (op.recv_view != null and op.recv_view.? == t) or (op.recv_root != null and op.recv_root.? == t);
            const sf = if (own_recv) stored_full_wo else stored_full;
            const sr = if (own_recv) stored_wo else stored;
            for (self.f.loans.items, 0..) |l, li| {
                if (!st.holds[t].has(li) or l.external or l.mode == .read or !l.stores_views) continue;
                self.gain(l.root, st, if (self.keepsWrites(l.root)) sf else sr, op.slices);
            }
        }
        for (op.moves) |v| {
            st.empty.set(v);
            // What the caller viewed keeps what was stored in it.
            if (!self.callerReaches(v)) st.holds[v].clear();
        }
        if (op.def) |d| {
            st.holds[d].clear();
            self.take(d, st, flow, op.slices);
            st.empty.unset(d);
        }
        for (op.parts, self.part_flows[0..op.parts.len]) |p, pf| {
            st.holds[p.v].clear();
            self.take(p.v, st, pf, op.slices);
            st.empty.unset(p.v);
        }
        if (op.weak) |w| {
            self.take(w, st, flow, op.slices);
            self.toCaller(w, st, flow, true);
        }
        if (op.loan) |l| st.same.set(l);
        if (op.kill) |k| {
            // Where its scope ends, a name of the round is another place in
            // the next one. Any other kill, `<x` or a new value, leaves the
            // place, so the bit stays. No program shows it: such a kill
            // reaches the whole of `k`, itself or in the assignment that
            // follows it, and is refused while a live name holds a loan of it.
            if (op.scope_end) for (self.f.loans.items, 0..) |l, li| {
                if (l.root == k) st.same.unset(li);
            };
            st.empty.set(k);
            st.holds[k].clear();
            // A read view made through a write view limits the write
            // view's uses (`Loan.deref`), which end with it: a loop's next
            // pass binds another. What the write view sees stays viewed,
            // by the loans the view carries of it.
            if (op.scope_end) for (self.f.loans.items, 0..) |l, li| {
                if (l.deref and l.mode == .read and !l.external and l.root == k) for (0..self.nv) |u| st.holds[u].unset(li);
            };
        }
    }

    /// Who holds a task that can fail after an op (T3). A header's value is
    /// copied into the name that takes it (lower.zig `bindHeld`): the name
    /// has it then.
    fn settle(self: *Checker, op: core.Op, st: State) void {
        for (op.moves) |v| st.owed.unset(v);
        if (op.kill) |k| st.owed.unset(k);
        for (op.absent) |v| st.owed.unset(v);
        if (op.def) |d| {
            const owes = self.f.vars.items[d].owes();
            if (owes) st.owed.set(d) else st.owed.unset(d);
            if (owes and op.what == .copy) for (op.reads) |v| st.owed.unset(v);
        }
        for (op.parts) |p| if (self.f.vars.items[p.v].owes()) st.owed.set(p.v);
        for (op.asks) |v| st.owed.set(v);
    }

    /// T3 (s3, §7): no op drops a task that can fail unasked, or writes over
    /// one, and no path leaves the function while one is held.
    fn checkOwed(self: *Checker, op: core.Op, st: State) !void {
        if (!asks_tasks) return;
        if (op.kill) |k| if (st.owed.has(k) and !op.given_up) {
            if (self.f.vars.items[k].hidden) return self.report(.T3, op.pos, "a task that can fail and that no name owns is dropped here, and its error is lost", .{});
            return self.report(.T3, op.pos, "`{s}` can fail, and is dropped here without being waited for or given up: its error is lost", .{self.name(k)});
        };
        if (op.writes_over) return self.report(.T3, op.pos, "a task that can fail is written over through a view of it: its error is lost", .{});
        if (op.def) |d| if (st.owed.has(d) and std.mem.findScalar(VarId, op.moves, d) == null) {
            return self.report(.T3, op.pos, "`{s}` can fail, and is written over here without being waited for or given up: its error is lost", .{self.name(d)});
        };
        if (op.what == .ret) for (0..self.nv) |v| {
            if (!st.owed.has(v) or std.mem.findScalar(VarId, op.reads, @intCast(v)) != null) continue;
            return self.report(.T3, op.pos, "the function is left while `{s}`, which can fail, is held: its error is lost", .{self.name(@intCast(v))});
        };
    }

    // ---- checks ---------------------------------------------------------

    /// Whether an access conflicts with a loan a var carries: on the same
    /// var, at places neither of which is beside the other (Core s5:
    /// `p` and `p.a`, `p.a` and `p.a.b`, but not `p.a` and `p.b`).
    fn conflicts(l: core.Loan, li: LoanId, acc: core.Access) bool {
        if (l.external or l.root != acc.root) return false;
        if (acc.except) |e| if (e == li) return false;
        if (disjoint(l.path, acc.path)) return false;
        return switch (acc.kind) {
            .read => l.mode == .write,
            .reserve => l.mode != .read,
            .write, .whole => true,
        };
    }

    /// Whether `op` stores in var `v`: its assignment target, a var it
    /// gains, or what a view it stores through holds a write loan on,
    /// where that place can hold a view (Core s7: what is stored carries
    /// the loans of what "could hold it"; a `String` holds none).
    fn storesInto(self: *Checker, op: core.Op, st: State, v: VarId) bool {
        if (op.weak != null and op.weak.? == v) return true;
        if (std.mem.findScalar(VarId, op.gains, v) != null) return true;
        for (op.through) |t| for (self.f.loans.items, 0..) |l, li| {
            if (st.holds[t].has(li) and !l.external and l.mode != .read and l.stores_views and l.root == v) return true;
        };
        return false;
    }

    /// Whether loan `li` is a view `op`'s store goes in by: the call's own
    /// view of its receiver, or a write loan a view it stores through
    /// holds; or the read twin of one, as a call's stores carry them.
    fn goesInBy(self: *Checker, op: core.Op, st: State, li: LoanId) bool {
        for (self.f.loans.items, 0..) |l, x| {
            const is = x == li or (x < self.twins.len and self.twins[x] != null and self.twins[x].? == li);
            if (!is) continue;
            if (op.what == .call and op.loan != null and op.loan.? == x) return true;
            if (l.mode == .read or l.external) continue;
            for (op.through) |t| if (st.holds[t].has(x)) return true;
        }
        return false;
    }

    /// The loan by which what `v` holds writes, a task or what holds one.
    fn writesBy(self: *Checker, v: VarId, st: State) ?core.Loan {
        for (self.f.loans.items, 0..) |l, li| {
            if (st.holds[v].has(li) and l.mode == .write and !l.stored) return l;
        }
        return null;
    }

    /// Note the parameters whose loans a task carries out at `op`, a
    /// return: in the result, or in what the caller or a closure's
    /// environment reaches afterwards (`core.Func.lets_out`).
    fn letsOut(self: *Checker, op: core.Op, st: State) !void {
        for ([_][]const VarId{ op.reads, op.keep }, 0..) |g, i| for (g) |v| {
            if (st.empty.has(v) or !self.f.vars.items[v].holds_task) continue;
            for (self.f.loans.items, 0..) |l, li| {
                if (!st.holds[v].has(li) or !l.external or (i == 1 and l.root == v)) continue;
                if (std.mem.findScalar(VarId, self.f.lets_out.items, l.root) == null) try self.f.lets_out.append(self.a, l.root);
            }
        };
    }

    fn disjoint(x: []const core.Step, y: []const core.Step) bool {
        const n = @min(x.len, y.len);
        for (x[0..n], y[0..n]) |s, t| {
            if (s == .elem or t == .elem) return false;
            if (!std.mem.eql(u8, s.field, t.field)) return true;
        }
        return false;
    }

    fn checkOp(self: *Checker, op: core.Op, st: State, live_after: Bits) !void {
        // C1 (s1, s2): every var read, moved, or used holds a value.
        const groups = [_][]const VarId{ op.reads, op.moves, op.uses };
        for (groups) |g| for (g) |v| {
            if (st.empty.has(v)) {
                const vr = self.f.vars.items[v];
                if (vr.hidden) {
                    try self.report(.C1, op.pos, "use of a value that was moved", .{});
                } else try self.report(.C1, op.pos, "use of `{s}` after move", .{vr.name});
                return;
            }
        };
        // C1 (§5): a field moved out of a name is used only once assigned
        // again, and no use but assigning it touches all of the name
        // while a field is moved out (Core §5).
        if (self.f.holes.items.len > 0) for (groups) |g| for (g) |v| {
            const path = touched(op, v);
            const refills = assigns(op, v);
            for (self.f.holes.items, 0..) |h, i| {
                if (h.root != v or !st.gone.has(i) or !touchesHole(op, v, h.path)) continue;
                if (refills and within(path, h.path)) continue;
                const moved = try self.pathText(v, h.path);
                if (path.len >= h.path.len) {
                    try self.report(.C1, op.pos, "use of `{s}` after move", .{try self.pathText(v, path)});
                } else try self.report(.C1, op.pos, "`{s}` is partly moved: `{s}` was moved out; assign it first", .{ try self.pathText(v, path), moved });
                return;
            }
        };
        // C4 (s5, s6): an access meets no live loan it conflicts with.
        if (op.access) |acc| {
            const live = try live_after.clone(self.a);
            if (op.def) |d| live.unset(d);
            for (op.parts) |p| live.unset(p.v);
            for (op.reads) |v| live.set(v);
            for (op.moves) |v| live.set(v);
            for (op.uses) |v| live.set(v);
            for (0..self.nv) |u| {
                if (!live.has(u)) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[u].has(li)) continue;
                    // A call's own loan is that of the view it was given
                    // of its receiver. The loan a view makes is new: a var
                    // that carries it has it from a loop's pass before, on
                    // the same place unless that was a name of that pass.
                    if (op.loan) |own| if (own == li and (op.what == .call or !st.same.has(li))) continue;
                    if (!conflicts(l, @intCast(li), acc)) continue;
                    try self.report(.C4, op.pos, "cannot {s} `{s}` while a {s} loan of it is live (L{d}, carried by `{s}`#{d})", .{
                        switch (acc.kind) {
                            .read => "read",
                            .reserve, .write => "write",
                            .whole => "move",
                        },
                        self.name(acc.root),
                        if (l.mode == .read) "read" else "write",
                        li,
                        self.name(@intCast(u)),
                        u,
                    });
                    return;
                }
            }
        }
        // C4 (s5): of several results, one that keeps a write view is the
        // only view of what it views: no other result carries that
        // view.
        if (op.parts.len > 1) {
            for (op.parts, self.part_flows[0..op.parts.len]) |p, pf| {
                self.flowOf(op, st, pf, p.no_result, p.result_loan);
                const pv = self.f.vars.items[p.v];
                if (!(pv.kind == .write_view or pv.holds_writes)) self.readOnly(pf);
            }
            for (op.parts, self.part_flows[0..op.parts.len], 0..) |p, pf, i| {
                if (!self.f.vars.items[p.v].holds_views) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!pf.has(li) or l.external or l.mode != .write or !self.f.keeps(p.v, li)) continue;
                    const twin = self.twins[li];
                    for (op.parts, self.part_flows[0..op.parts.len], 0..) |q, qf, j| {
                        if (j == i or !self.f.vars.items[q.v].holds_views) continue;
                        const other = (qf.has(li) and self.f.keeps(q.v, li)) or (twin != null and qf.has(twin.?) and self.f.keeps(q.v, twin.?));
                        if (!other) continue;
                        try self.report(.C4, op.pos, "two results of one call view `{s}`, and one of them writes it", .{self.name(l.root)});
                        return;
                    }
                }
            }
        }
        // C9 (§5): a value never holds a view of itself. What an op
        // stores in a var (an assignment's target; what a call may store
        // in its write arguments and receiver, and in what their write
        // loans are on) carries no loan on that var, but the views the
        // store goes in by: the call's own view of its receiver, and the
        // write loans the views it stores through hold.
        if (op.weak != null or op.gains.len > 0 or op.through.len > 0) {
            const stored = self.stored;
            if (op.what == .call) {
                self.flowOf(op, st, stored, op.no_store, op.store_loan);
                if (op.caller_only) self.callerLoans(st, stored);
            } else self.flowOf(op, st, stored, op.no_result, op.result_loan);
            for (self.f.loans.items, 0..) |l, li| {
                if (!stored.has(li) or l.external) continue;
                if (!self.storesInto(op, st, l.root) or self.goesInBy(op, st, @intCast(li))) continue;
                try self.report(.C9, op.pos, "a value carrying a loan on `{s}` would be stored in `{s}`: a value never holds a view of itself", .{ self.name(l.root), self.name(l.root) });
                return;
            }
        }
        // C5 (s3, s6, §3): a var is not dropped while a loan of its own
        // storage is live, on any path where it holds a value (a
        // statement temporary one branch made).
        if (op.kill) |k| {
            for (0..self.nv) |u| {
                if (!live_after.has(u) and !(u == k and self.f.vars.items[k].drop_reads)) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (l.external or l.deref or l.root != k or !st.holds[u].has(li)) continue;
                    if (op.scope_end) {
                        const vr = self.f.vars.items[k];
                        if (vr.hidden)
                            try self.report(.C5, op.pos, "a loan of a temporary outlives its statement", .{})
                        else
                            try self.report(.C5, op.pos, "`{s}` does not live long enough: a loan of it is still live", .{vr.name});
                    } else try self.report(.C5, op.pos, "cannot drop `{s}` while a loan of it is live", .{self.name(k)});
                    return;
                }
            }
        }
        // Core §7: deferred code uses no view of a name declared after its
        // `defer`, one that keeps its value to the block's end included.
        for (op.later) |k| for ([_][]const VarId{ op.reads, op.moves, op.uses, op.keep, if (op.kill) |x| (if (self.f.vars.items[x].drop_reads) &.{x} else &.{}) else &.{} }) |g| for (g) |u| {
            for (self.f.loans.items, 0..) |l, li| {
                if (l.external or l.deref or l.root != k or !st.holds[u].has(li)) continue;
                try self.report(.C5, op.pos, "deferred code reads `{s}`, declared after its `defer`, through a view", .{self.name(k)});
                return;
            }
        };
        // T2 (SPEC §18, "Loans"): a task that carries a write loan is
        // bound where it is made and waited for there; no other move,
        // return, or store takes it on, since no value holds a write view.
        // A store through a write view of a task's place is no binding: the
        // place is the caller's, or another name's. So no call stores a task
        // that writes, and what one may have stored (`Loan.stored`) only reads.
        // One that gives a write view stays there whatever it was given (§5).
        if (!op.binds_task) for ([_][]const VarId{ op.moves, if (op.what == .ret or op.what == .assign) op.reads else &.{} }) |g| for (g) |v| {
            const vv = self.f.vars.items[v];
            if (!vv.task or vv.waits) continue;
            if (op.def) |d| if (self.f.vars.items[d].waits) continue;
            if (vv.gives_write) return self.report(.T2, op.pos, "a task that gives a write view is waited for or dropped where it is bound, or given to a call that waits for it", .{});
            if (self.writesBy(v, st)) |l| return self.report(.T2, op.pos, "a task given a write view of `{s}` keeps that loan while it runs, so it stays where it is bound and is waited for there", .{self.name(l.root)});
        };
        // A closure that took such a task keeps it: what a call of it gives
        // back or stores carries read loans, while the task still writes.
        for (op.lets_out) |v| if (self.writesBy(v, st)) |l| return self.report(.T2, op.pos, "a closure lets out a task given a write view of `{s}`, which keeps that loan while it runs", .{self.name(l.root)});
        if (op.what == .ret) try self.letsOut(op, st);
        try self.checkOwed(op, st);
        // C8 (s9): an owned closure, a Cell, or a Signal takes no value
        // that carries a loan.
        if (op.no_loans) {
            for (op.moves) |v| {
                if (self.f.vars.items[v].holds_task) {
                    try self.report(.C8, op.pos, "a task would be stored where every handle reaches it; a task may carry a loan, and no shared home holds one", .{});
                    return;
                }
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li)) continue;
                    try self.report(.C8, op.pos, "a value carrying a loan of `{s}` would be stored where every handle reaches it; an owned closure, a Cell, a Signal, an actor's value, or a channel holds only values that carry no loan", .{self.name(l.root)});
                    return;
                }
            }
        }
        // C6 (s7): what leaves the function views only what it was given
        // views of, or what lives for the whole program. What a closure
        // captured to write outlives each call, so it keeps no view of
        // what one call received (Core §7).
        if (op.what == .ret) {
            if (self.f.never) return self.report(.N1, op.pos, "a function declared `-> Never` returns here", .{});
            // A function that says what its result views views nothing
            // else its caller gave it a view of (Core s7).
            if (self.f.from) |from| for (op.reads) |v| {
                if (st.empty.has(v)) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li) or !l.external) continue;
                    const i = std.mem.findScalar(VarId, self.f.params.items, l.root) orelse continue;
                    if (i < 64 and from & (@as(u64, 1) << @intCast(i)) != 0) continue;
                    try self.report(.C6, op.pos, "a view of `{s}` leaves the function, whose `from` does not name it", .{self.name(l.root)});
                    return;
                }
            };
            // A function keeps a view parameter only where its `keeps`
            // names it: what its caller reaches through a write
            // parameter holds no other view parameter's loans.
            if (self.f.keeps_named) |keeps| for (op.keep) |v| {
                if (st.empty.has(v) and !self.callerReaches(v)) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li) or !l.external or l.root == v) continue;
                    const i = std.mem.findScalar(VarId, self.f.params.items, l.root) orelse continue;
                    if (i >= 64) continue;
                    const bit = @as(u64, 1) << @intCast(i);
                    if (self.f.viewed & bit == 0 or keeps & bit != 0) continue;
                    try self.report(.C6, op.pos, "a view of `{s}` is kept in `{s}`, which its caller reaches, but `keeps` does not name it", .{ self.name(l.root), self.name(v) });
                    return;
                }
            };
            for (op.keep) |v| {
                if (st.empty.has(v) or !self.f.vars.items[v].capture) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li) or !l.call_only) continue;
                    try self.report(.C6, op.pos, "a view of `{s}`, which lasts one call, is stored in what the closure captured", .{self.name(l.root)});
                    return;
                }
            }
            // What one call received is the caller's, which may outlive
            // the closure: it keeps no view of what the closure captured
            // (Core §7; the call does not pass those loans on).
            for (op.keep) |v| {
                if (st.empty.has(v) or !self.f.vars.items[v].call_only) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li) or !self.f.vars.items[l.root].capture) continue;
                    try self.report(.C6, op.pos, "a view of `{s}`, which the closure captured, is stored in what one call received", .{self.name(l.root)});
                    return;
                }
            }
            // A closure's result is handed out at every call: it views no
            // place the closure captured to write (Core §7: only a
            // captured read view may be the closure's value).
            for (op.reads) |v| {
                if (st.empty.has(v)) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li)) continue;
                    const root = self.f.vars.items[l.root];
                    if (!root.capture or root.kind != .write_view or l.held) continue;
                    try self.report(.C6, op.pos, "a view of `{s}`, which the closure captured to write, leaves each call", .{root.name});
                    return;
                }
            }
            for ([_][]const VarId{ op.reads, op.keep }) |g| for (g) |v| {
                if (st.empty.has(v)) continue;
                for (self.f.loans.items, 0..) |l, li| {
                    if (!st.holds[v].has(li) or l.external or l.deref) continue;
                    try self.report(.C6, op.pos, "a view of `{s}` leaves the function, which was given no view of it", .{self.name(l.root)});
                    return;
                }
            };
        }
    }
};

/// The write-view parameter each local write view holds the view of,
/// taken from it by a move or a copy, directly or through other locals:
/// what is stored through such a local lands in what the caller viewed.
fn viewsOf(a: std.mem.Allocator, f: *const core.Func) ![]?VarId {
    const out = try a.alloc(?VarId, f.vars.items.len);
    @memset(out, null);
    for (f.params.items) |p| {
        const pv = f.vars.items[p];
        if (pv.kind == .write_view and !pv.capture) out[p] = p;
    }
    var changed = true;
    while (changed) {
        changed = false;
        for (f.blocks.items) |b| for (b.ops.items) |op| {
            if (op.what != .move and op.what != .copy) continue;
            const d = op.def orelse continue;
            const dv = f.vars.items[d];
            if (dv.kind != .write_view or dv.param or dv.capture or out[d] != null) continue;
            const srcs = if (op.what == .move) op.moves else op.reads;
            if (srcs.len != 1) continue;
            if (out[srcs[0]]) |p| {
                out[d] = p;
                changed = true;
            }
        };
    }
    // A parameter is its own; only the locals are noted.
    for (f.params.items) |p| out[p] = null;
    return out;
}

/// Whether T3 is checked: not in an instance of a method that nothing calls
/// (instances.zig), whose errors no run loses.
pub var asks_tasks = true;

pub fn check(a: std.mem.Allocator, f: *core.Func) !?core.Finding {
    if (f.early) |e| return e;
    // The caller's loan on each parameter that can carry one.
    var entry_loans: std.ArrayList(struct { VarId, LoanId }) = .empty;
    for (f.params.items) |p| {
        if (!f.vars.items[p].holds_views) continue;
        try f.loans.append(a, .{ .root = p, .path = &.{}, .mode = .read, .external = true, .call_only = f.vars.items[p].call_only, .pointer = false, .pos = 0 });
        try entry_loans.append(a, .{ p, @intCast(f.loans.items.len - 1) });
    }
    // What the value each write-view parameter views holds: the caller's
    // too, reached only by a value taken out through it (`untake`).
    const held_of = try a.alloc(?LoanId, f.vars.items.len);
    @memset(held_of, null);
    for (f.params.items) |p| {
        const pv = f.vars.items[p];
        if (!pv.holds_views or pv.kind != .write_view) continue;
        try f.loans.append(a, .{ .root = p, .path = &.{}, .mode = .read, .external = true, .call_only = pv.call_only, .held = true, .pointer = false, .pos = 0 });
        held_of[p] = @intCast(f.loans.items.len - 1);
    }
    const makes_task = for (f.blocks.items) |b| {
        if (for (b.ops.items) |op| {
            if (op.task_writes) break true;
        } else false) break true;
    } else false;
    const writes_of = try a.alloc(?LoanId, f.vars.items.len);
    @memset(writes_of, null);
    if (makes_task) for (f.params.items) |p| {
        const pv = f.vars.items[p];
        if (!pv.holds_views or pv.marked or !(pv.kind == .write_view or pv.holds_writes)) continue;
        try f.loans.append(a, .{ .root = p, .path = &.{}, .mode = .write, .external = true, .call_only = pv.call_only, .pointer = false, .pos = 0 });
        writes_of[p] = @intCast(f.loans.items.len - 1);
    };
    const n = f.loans.items.len;
    var twins = try a.alloc(?LoanId, n);
    for (twins, 0..) |*t, li| {
        const l = f.loans.items[li];
        t.* = null;
        if (l.mode == .read or l.external) continue;
        var twin = l;
        twin.mode = .read;
        try f.loans.append(a, twin);
        t.* = @intCast(f.loans.items.len - 1);
    }
    var in_place = try a.alloc(?LoanId, f.loans.items.len);
    @memset(in_place, null);
    const holds_task = for (f.vars.items) |v| {
        if (v.holds_task) break true;
    } else false;
    if (holds_task) {
        for (0..n) |li| if (twins[li] != null) {
            var stored = f.loans.items[li];
            stored.stored = true;
            try f.loans.append(a, stored);
            in_place[li] = @intCast(f.loans.items.len - 1);
        };
        const all = try a.alloc(?LoanId, f.loans.items.len);
        @memset(all, null);
        @memcpy(all[0..n], twins);
        for (in_place, 0..) |s, li| if (s) |x| {
            all[x] = twins[li];
        };
        twins = all;
    }
    // A loan on a part of what a write view views, and its read twin,
    // each have one on all of it (`Checker.wholes`).
    const m = f.loans.items.len;
    const wholes = try a.alloc(?LoanId, m);
    const origin = try a.alloc(LoanId, m);
    for (origin, 0..) |*o, li| o.* = @intCast(li);
    // `twins` gives a stored loan the twin of the loan it is made from.
    for (twins[0..n], 0..) |twin, li| if (twin) |t| {
        origin[t] = @intCast(li);
    };
    for (in_place, 0..) |s, li| if (s) |x| {
        origin[x] = @intCast(li);
    };
    for (wholes, 0..) |*w, li| {
        const l = f.loans.items[li];
        w.* = null;
        if (!l.deref or l.external or l.path.len == 0) continue;
        var whole = l;
        whole.path = &.{};
        try f.loans.append(a, whole);
        w.* = @intCast(f.loans.items.len - 1);
    }
    if (holds_task) {
        const all = try a.alloc(?LoanId, f.loans.items.len);
        @memset(all, null);
        @memcpy(all[0..in_place.len], in_place);
        for (in_place, 0..) |s, li| if (s) |x| if (wholes[li]) |w| {
            all[w] = wholes[x].?;
        };
        in_place = all;
    }
    // Each loan added here is kept as the lowering decided for the loan
    // it derives from; a caller's loan is external.
    if (f.keep.len > 0) {
        const nv = f.vars.items.len;
        const nl = f.loans.items.len;
        const of = try a.alloc(LoanId, nl);
        for (of, 0..) |*o, li| o.* = if (li < m) origin[li] else 0;
        for (wholes, 0..) |w, li| if (w) |x| {
            of[x] = origin[li];
        };
        const keep = try a.alloc(bool, nv * nl);
        @memset(keep, true);
        for (0..nv) |v| for (0..nl) |li| {
            if (of[li] >= f.keep_loans) continue;
            keep[v * nl + li] = f.keep[v * f.keep_loans + of[li]];
        };
        // The loan on the elements of each, made from it as it was made
        // from the loan it derives from (`core.Func.elems`).
        if (f.elems.len > 0) {
            const elems = try a.alloc(?LoanId, nl);
            @memset(elems, null);
            for (f.elems, 0..) |el, li| if (el) |e| {
                elems[li] = e;
                if (twins[li]) |t| elems[t] = twins[e];
                if (in_place[li]) |s| elems[s] = in_place[e];
            };
            for (wholes, 0..) |w, li| if (w) |x| if (elems[li]) |e| {
                elems[x] = wholes[e];
            };
            const slice_keep = try a.alloc(bool, nv * nl);
            @memset(slice_keep, false);
            for (0..nv) |v| for (0..nl) |li| {
                if (elems[li] != null) slice_keep[v * nl + li] = f.slice_keep[v * f.keep_loans + of[li]];
            };
            f.elems = elems;
            f.slice_keep = slice_keep;
        }
        f.keep = keep;
        f.keep_loans = nl;
    }
    var c: Checker = .{ .a = a, .f = f, .nv = f.vars.items.len, .nl = f.loans.items.len, .live_out = &.{}, .twins = twins, .in_place = in_place, .writes_of = writes_of, .wholes = wholes, .held_of = held_of, .chain = try a.alloc(bool, f.vars.items.len) };
    try c.liveness();
    c.view_of = try viewsOf(a, f);
    c.full = try Bits.init(a, c.nl);
    c.stored = try Bits.init(a, c.nl);
    c.stored_full = try Bits.init(a, c.nl);
    c.stored_wo = try Bits.init(a, c.nl);
    c.stored_full_wo = try Bits.init(a, c.nl);
    c.seen = try Bits.init(a, c.nl);
    c.work = try Bits.init(a, c.nl);
    var most_parts: usize = 0;
    for (f.blocks.items) |b| for (b.ops.items) |op| {
        most_parts = @max(most_parts, op.parts.len);
    };
    c.part_flows = try a.alloc(Bits, most_parts);
    for (c.part_flows) |*pf| pf.* = try Bits.init(a, c.nl);

    const blocks = f.blocks.items;
    const in_states = try a.alloc(?State, blocks.len);
    @memset(in_states, null);
    var entry = try State.init(a, c.nv, c.nl, f.holes.items.len);
    for (0..c.nv) |v| entry.empty.set(v);
    for (f.params.items) |p| {
        entry.empty.unset(p);
        if (f.vars.items[p].owes()) entry.owed.set(p);
    }
    for (entry_loans.items) |pl| entry.holds[pl[0]].set(pl[1]);
    in_states[0] = entry;

    const flow = try Bits.init(a, c.nl);
    var changed = true;
    while (changed) {
        changed = false;
        for (blocks, 0..) |b, bi| {
            const in = in_states[bi] orelse continue;
            const st = try in.clone(a);
            for (b.ops.items) |op| c.transfer(op, st, flow);
            for (b.succs.items) |s| {
                if (in_states[s]) |*existing| {
                    if (existing.merge(st)) changed = true;
                } else {
                    in_states[s] = try st.clone(a);
                    changed = true;
                }
            }
        }
    }

    // The checks, on the fixpoint.
    const live = try Bits.init(a, c.nv);
    for (blocks, 0..) |b, bi| {
        const in = in_states[bi] orelse continue;
        const st = try in.clone(a);
        // live-after for each op, from the block's end backward.
        const after = try a.alloc(Bits, b.ops.items.len);
        live.copyFrom(c.live_out[bi]);
        var oi = b.ops.items.len;
        while (oi > 0) {
            oi -= 1;
            after[oi] = try live.clone(a);
            c.liveStep(b.ops.items[oi], live);
        }
        for (b.ops.items, 0..) |op, i| {
            try c.checkOp(op, st, after[i]);
            if (c.finding) |found| return found;
            c.transfer(op, st, flow);
        }
    }
    return null;
}
