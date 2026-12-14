//! Proven checks: which of a node's tests are known to pass
//! (docs/internals/INTERNALS.md, "Proven checks").
//!
//! A check is the test an operation makes before it acts: `s[i]` tests
//! `0 <= i` and `i < s.len`, `s.read[T, e](i)` tests `0 <= i` and
//! `i + @size(T) <= s.len`, and `i + c` tests that the sum fits. This pass
//! runs on a module the ownership checker accepted and records on each
//! such node the tests that a guard or a check already made, on every
//! path to it, about values nothing has written since
//! (`SemContext.recordProven`). Emit omits those tests; a debug build
//! still makes each one, as an assertion of the proof.
//!
//! The pass tracks seven facts about bindings, by symbol:
//!
//! - `nonneg(i)`: `0 <= i`;
//! - `zero(c)`: `c == 0`, after `c = 0`;
//! - `below(i, k, b)`: `i + k <= b`, exactly, where the bound `b` is
//!   `len(s)`, the length of a slice view `s`, or `int(n)`, the value of
//!   an `Int` binding `n`;
//! - `fits(s)`: `s.len <= max_len`, which holds where a length is read
//!   (`rig.lenOf`: by construction, or tested);
//! - `eq(n, s)`: `n == s.len`, after `n = s.len`;
//! - `upto(d, f, h)`: `0 <= d.f <= h`, after `d = g(...)` where `g`
//!   bounds the field `f` of its result;
//! - `nonempty(s)`: `1 <= s.len`, from a guard `s.len > 0`.
//!
//! A counter `c` of a `for x in s` (`Pass.countFacts`) has `zero(c)` as
//! the loop starts and one write in it, `c += 1` or `c = c + 1`, that
//! runs at most once an iteration, and no other read of it there (a pure
//! count): each iteration starts with `c + 1 <=
//! s.len`, the room the loop's own binding of `0..s.len` would have.
//!
//! A mask `m` is `s.len - 1` (or `-% 1`) under `nonempty(s)`, or a binding
//! with `nonneg(m)`: `e & m` is then `0 <= e & m <= m`, whatever `e` is,
//! so an index `s[e & m]` and a binding `i = e & m` have the room `m` has.
//!
//! What a function bounds of its result (`sema.ResultBound`) is found
//! first, for every function of the module, from its return values:
//! each is a literal, a constructor whose field is a literal, or a call
//! of a function that bounds the same (`Summaries`). A caller's add
//! `i + x` is proven when `x` is such a field or result and `i` has room
//! below a bound.
//!
//! A body is cut into units by its LIR (`src/lower.zig`), the order emit
//! writes it in: a statement's region, a guard part, a `while` step's
//! region, a `for` source, a `match`'s selection, a `raw` block (`Shape`).
//! Inside a unit nothing is ordered: every check in unit `u` is proved
//! from the facts at its entry less every write anywhere in `u` (`E - K(u)`),
//! and a fact `u` makes (a guard, a check that ran, `i = 0`) holds only
//! once `u` is done, and only if `u` writes nothing it names. Between
//! units the walk follows the regions: block order, guard parts, the
//! loop step and the jumps to it (`JumpDest`), a selection before its
//! arms, the defers at a block's end. Where control flow joins, the facts
//! are those from before the construct less every write inside it. The
//! storage lowering makes for a unit's values is declared and bound in
//! the unit's own region, where emit writes it, so no hoist carries a
//! check, a write, or a value into another unit.
//!
//! What makes a fact, what a fact proves, and which writes end one are
//! positive lists: a shape not listed makes nothing and proves nothing.
//! Writes are the ones resolve and typecheck record (`recordWrite`).
//!
//! Its soundness rests on the Core: a binding changes only where an
//! assignment or a `!` says so (sentences 4 and 9), every such site is
//! recorded, and a write view made before a guard and used after it makes
//! the guard's read a rejection (sentences 5 and 6), so in an accepted
//! module no write slips between a fact and its use unseen.

const std = @import("std");
const stable = @import("stable.zig");
const parser = @import("parser.zig");
const rig = @import("rig.zig");
const sema = @import("sema.zig");
const arith = @import("arith.zig");
const lowering = @import("lower.zig");
const diag = @import("diag.zig");
const lir = @import("lir.zig");

const Sexp = parser.Sexp;
const ir = parser.ir;
const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;
const ScopeId = sema.ScopeId;
const NodeKey = sema.NodeKey;
const Proven = sema.Proven;
const RegionId = lir.RegionId;
const ExprId = lir.ExprId;

/// The longest length a length read gives (`arith.max_len`).
pub const max_len = arith.max_len;
/// The largest constant a fact or a use names, so every sum the pass
/// reasons about fits in an `Int`.
pub const max_k: u64 = 1 << 62;

/// What a length bound is the length of: an own binding, or a List in a
/// field of one, reached through fields of objects held by value.
const Place = struct {
    root: SymbolId,
    /// The field path from the root (`Pass.paths`), 0 for the binding
    /// itself.
    path: u32 = 0,
    /// A List, whose length a write view of it may change; else a slice
    /// view, whose length only an assignment of the binding changes.
    list: bool = false,
};

const Bound = union(enum) {
    /// The length of a place.
    len: Place,
    /// The value of an `Int` binding.
    int: SymbolId,
};

const Below = struct { i: SymbolId, k: u64, b: Bound };

/// `0 <= d.name <= hi`, of an object binding `d`.
const Upto = struct { d: SymbolId, name: []const u8, hi: u64 };

/// `n == s.len`.
const Eq = struct { n: SymbolId, s: Place };

/// Where a slice of text may start or end, as the pass names it
/// (`Pass.atOf`); every binding is an own one.
const At = union(enum) {
    /// `i + k` of an `Int` binding `i`.
    sym: struct { i: SymbolId, k: u64 },
    /// `i + x.len` of an `Int` binding `i` and text `x`.
    sym_len: struct { i: SymbolId, x: SymbolId },
    /// `p.len` of text `p`.
    len_of: SymbolId,
    /// `s.len - c` of the text sliced.
    len_less: u64,
    /// `s.len - x.len` of the text sliced and text `x`.
    len_less_len: SymbolId,
    /// A literal.
    lit: u64,
};

/// `at` is a rune boundary of text `s`, an own `?String` or `Static`
/// binding (0.7 item 17): a rune of `s` starts there, or it is outside
/// `0..s.len`, where a slice's bounds test fails first. `s` is
/// `any_text` for a boundary of all text, 0, and an own object binding
/// for one of the text field of its type's `EndsPair` (0.7.1 item 17b).
/// It takes the text to be UTF-8: text made in `raw`, read by std I/O
/// (unchecked until 0.8), or embedded (`$embed`) may not be, which a
/// debug build asserts (`rig.rawTextPanic`).
const Rune = struct { at: At, s: SymbolId };
const any_text: SymbolId = std.math.maxInt(SymbolId);

/// `c == s[at]`, of a `U8` binding `c` and text `s`.
const ByteOf = struct { c: SymbolId, at: At, s: SymbolId };

const Fact = union(enum) {
    nonneg: SymbolId,
    zero: SymbolId,
    below: Below,
    fits: Place,
    eq: Eq,
    upto: Upto,
    nonempty: Place,
    rune: Rune,
    byte: ByteOf,
};

/// A mask `m` of `e & m` (`Pass.maskOf`): an own `Int` binding, or `s.len
/// - 1` (or `s.len -% 1`) of a place, written where it is used.
const Mask = union(enum) {
    sym: SymbolId,
    len_less_one: Place,
};

/// A fact, and the flag it holds under: 0 for a fact of every path, or
/// the statement whose flag tested it (docs/internals/INTERNALS.md,
/// "Flags").
const Entry = struct { fact: Fact, flag: NodeKey = 0 };

/// The flag a fact made from facts under flags `x` and `y` holds under,
/// or null when they are two different flags.
fn joinFlags(x: NodeKey, y: NodeKey) ?NodeKey {
    if (x == 0) return y;
    if (y == 0 or y == x) return x;
    return null;
}

fn sameBelow(x: Below, i: SymbolId, b: Bound) bool {
    return x.i == i and std.meta.eql(x.b, b);
}

fn sameUpto(x: Upto, d: SymbolId, name: []const u8) bool {
    return x.d == d and std.mem.eql(u8, x.name, name);
}

/// The facts that hold at a point of the walk.
const State = struct {
    facts: std.ArrayList(Entry) = .empty,
    /// No path reaches the point: the identity of `meet`.
    dead: bool = false,

    fn clone(st: *const State, a: std.mem.Allocator) !State {
        return .{ .facts = try st.facts.clone(a), .dead = st.dead };
    }

    /// Whether `fact` holds on every path, or (`flag` not 0) while flag
    /// `flag` holds.
    fn holds(st: *const State, fact: Fact, flag: NodeKey) bool {
        for (st.facts.items) |e| if ((e.flag == 0 or e.flag == flag) and std.meta.eql(e.fact, fact)) return true;
        return false;
    }

    fn has(st: *const State, fact: Fact) bool {
        return st.holds(fact, 0);
    }

    fn hasNonneg(st: *const State, i: SymbolId, flag: NodeKey) bool {
        return st.holds(.{ .nonneg = i }, flag);
    }

    /// The flag `0 <= i` holds under: 0 on every path, else the first
    /// flag it holds under; null when it does not hold.
    fn nonnegFlag(st: *const State, i: SymbolId) ?NodeKey {
        var found: ?NodeKey = null;
        for (st.facts.items) |e| if (e.fact == .nonneg and e.fact.nonneg == i) {
            if (e.flag == 0) return 0;
            if (found == null) found = e.flag;
        };
        return found;
    }

    /// The largest `k` with `below(i, k, b)`, on every path or while flag
    /// `flag` holds, or null.
    fn belowK(st: *const State, i: SymbolId, b: Bound, flag: NodeKey) ?u64 {
        var best: ?u64 = null;
        for (st.facts.items) |e| if ((e.flag == 0 or e.flag == flag) and e.fact == .below and sameBelow(e.fact.below, i, b)) {
            best = @max(best orelse 0, e.fact.below.k);
        };
        return best;
    }

    /// The smallest `hi` of `upto(d, name, hi)` on every path, or null.
    fn uptoHi(st: *const State, d: SymbolId, name: []const u8) ?u64 {
        var best: ?u64 = null;
        for (st.facts.items) |e| if (e.flag == 0 and e.fact == .upto and sameUpto(e.fact.upto, d, name)) {
            best = @min(best orelse std.math.maxInt(u64), e.fact.upto.hi);
        };
        return best;
    }

    /// Add `fact` under `flag`, and what it gives with the facts held:
    /// `below(i, k, int(n))` with `eq(n, s)` is `below(i, k, len(s))`, and
    /// with `below(n, j, b)` it is `below(i, k + j, b)`.
    fn add(st: *State, a: std.mem.Allocator, fact: Fact, flag: NodeKey) std.mem.Allocator.Error!void {
        if (!try st.put(a, fact, flag)) return;
        switch (fact) {
            .below => |nb| try st.derive(a, nb, flag),
            .eq => |e| {
                var i: usize = 0;
                while (i < st.facts.items.len) : (i += 1) {
                    const f = st.facts.items[i];
                    if (f.fact == .below and f.fact.below.b == .int and f.fact.below.b.int == e.n) {
                        const tag = joinFlags(f.flag, flag) orelse continue;
                        try st.add(a, .{ .below = .{ .i = f.fact.below.i, .k = f.fact.below.k, .b = .{ .len = e.s } } }, tag);
                    }
                }
            },
            else => {},
        }
    }

    /// Record `fact` under `flag` unless what is held already gives it:
    /// one `below` per binding, bound, and flag (the largest `k`), and one
    /// `upto` per binding, field, and flag (the smallest `hi`). Whether
    /// it added anything.
    fn put(st: *State, a: std.mem.Allocator, fact: Fact, flag: NodeKey) std.mem.Allocator.Error!bool {
        switch (fact) {
            .nonneg, .zero, .fits, .eq, .nonempty, .rune, .byte => if (st.holds(fact, flag)) return false,
            .upto => |nu| for (st.facts.items) |*e| if (e.flag == flag and e.fact == .upto and sameUpto(e.fact.upto, nu.d, nu.name)) {
                if (nu.hi >= e.fact.upto.hi) return false;
                e.fact.upto.hi = nu.hi;
                return true;
            },
            .below => |nb| {
                if (st.belowK(nb.i, nb.b, flag)) |k| if (nb.k <= k) return false;
                for (st.facts.items) |*e| if (e.flag == flag and e.fact == .below and sameBelow(e.fact.below, nb.i, nb.b)) {
                    e.fact.below.k = nb.k;
                    return true;
                };
            },
        }
        try st.facts.append(a, .{ .fact = fact, .flag = flag });
        return true;
    }

    /// What `below(i, k, b)` gives with the facts held, one step: with
    /// `eq(n, s)` for `b = int(n)`, `below(i, k, len(s))`; with `below(n,
    /// j, c)` for `b = int(n)`, `below(i, k + j, c)`; and with `below(h, j,
    /// int(i))`, `below(h, j + k, b)`.
    fn derive(st: *State, a: std.mem.Allocator, nb: Below, flag: NodeKey) std.mem.Allocator.Error!void {
        var i: usize = 0;
        while (i < st.facts.items.len) : (i += 1) {
            const f = st.facts.items[i];
            const tag = joinFlags(f.flag, flag) orelse continue;
            switch (f.fact) {
                .eq => |e| if (nb.b == .int and e.n == nb.b.int)
                    try st.add(a, .{ .below = .{ .i = nb.i, .k = nb.k, .b = .{ .len = e.s } } }, tag),
                .below => |fb| {
                    if (nb.b == .int and fb.i == nb.b.int and fb.i != nb.i and nb.k + fb.k <= max_k)
                        _ = try st.put(a, .{ .below = .{ .i = nb.i, .k = nb.k + fb.k, .b = fb.b } }, tag);
                    if (fb.b == .int and fb.b.int == nb.i and fb.i != nb.i and nb.k + fb.k <= max_k)
                        _ = try st.put(a, .{ .below = .{ .i = fb.i, .k = fb.k + nb.k, .b = nb.b } }, tag);
                },
                else => {},
            }
        }
    }

    /// The facts both `x` and `y` hold: of each pair of entries about the
    /// same binding and bound, under one flag or none, the fact with the
    /// smaller `k` (`below`) or the larger `hi` (`upto`).
    fn meet(a: std.mem.Allocator, x: *const State, y: *const State) !State {
        if (x.dead) return y.clone(a);
        if (y.dead) return x.clone(a);
        var out: State = .{};
        for (x.facts.items) |ex| for (y.facts.items) |ey| {
            const tag = joinFlags(ex.flag, ey.flag) orelse continue;
            switch (ex.fact) {
                .below => |b| if (ey.fact == .below and sameBelow(ey.fact.below, b.i, b.b)) {
                    _ = try out.put(a, .{ .below = .{ .i = b.i, .k = @min(b.k, ey.fact.below.k), .b = b.b } }, tag);
                },
                .upto => |u| if (ey.fact == .upto and sameUpto(ey.fact.upto, u.d, u.name)) {
                    _ = try out.put(a, .{ .upto = .{ .d = u.d, .name = u.name, .hi = @max(u.hi, ey.fact.upto.hi) } }, tag);
                },
                else => if (std.meta.eql(ex.fact, ey.fact)) {
                    _ = try out.put(a, ex.fact, tag);
                },
            }
        };
        return out;
    }

    /// Drop every fact under a flag `keep` refuses.
    fn dropFlags(st: *State, ctx: anytype, comptime keep: fn (@TypeOf(ctx), NodeKey) bool) void {
        var n: usize = 0;
        for (st.facts.items) |e| if (e.flag == 0 or keep(ctx, e.flag)) {
            st.facts.items[n] = e;
            n += 1;
        };
        st.facts.shrinkRetainingCapacity(n);
    }
};

/// What a write does to the facts about the binding it writes.
const Effect = struct {
    sym: SymbolId,
    /// `i += c` or `i = i + c` with a literal `c >= 0`: the sum either
    /// panics or is at least `i`, so `0 <= i` stays true.
    keeps_nonneg: bool,
    /// A write through a slice view (`!s`, `s[j] = x`) changes elements,
    /// never the view's length.
    keeps_len: bool,
    /// A store into an element of a List binding (`v[j] = x`, `v[j].f =
    /// x`) changes elements, never the List's length.
    keeps_list_len: bool,
    /// `i = e & m`: the mask of every such write of `i` (`maskWrite`),
    /// null when one write of `i` is another shape or another mask.
    mask: ?Mask = null,
};

/// The writes inside a construct, merged by binding; `all` for a `raw`
/// block, after which no fact is kept.
const Kills = struct {
    all: bool = false,
    effects: std.ArrayList(Effect) = .empty,

    fn add(k: *Kills, a: std.mem.Allocator, e: Effect) !void {
        for (k.effects.items) |*x| if (x.sym == e.sym) {
            x.keeps_nonneg = x.keeps_nonneg and e.keeps_nonneg;
            x.keeps_len = x.keeps_len and e.keeps_len;
            x.keeps_list_len = x.keeps_list_len and e.keeps_list_len;
            if (x.mask == null or e.mask == null or !std.meta.eql(x.mask.?, e.mask.?)) x.mask = null;
            return;
        };
        try k.effects.append(a, e);
    }

    fn merge(k: *Kills, a: std.mem.Allocator, other: *const Kills) !void {
        k.all = k.all or other.all;
        for (other.effects.items) |e| try k.add(a, e);
    }

    fn effectOn(k: *const Kills, sym: SymbolId) ?Effect {
        for (k.effects.items) |e| if (e.sym == sym) return e;
        return null;
    }

    /// Whether a write in `k` may make `f` false.
    fn ends(k: *const Kills, f: Fact) bool {
        if (k.all) return true;
        return switch (f) {
            .nonneg => |i| if (k.effectOn(i)) |e| !e.keeps_nonneg else false,
            .zero => |c| k.effectOn(c) != null,
            .fits => |s| k.movesLen(s),
            .below => |b| k.effectOn(b.i) != null or switch (b.b) {
                .len => |s| k.movesLen(s),
                .int => |n| k.effectOn(n) != null,
            },
            .eq => |e| k.effectOn(e.n) != null or k.movesLen(e.s),
            .upto => |u| k.effectOn(u.d) != null,
            .nonempty => |s| k.movesLen(s),
            .rune => |r| (r.s != any_text and k.effectOn(r.s) != null) or k.movesAt(r.at),
            .byte => |b| k.effectOn(b.c) != null or k.effectOn(b.s) != null or k.movesAt(b.at),
        };
    }

    /// Whether a write in `k` may change where `at` is.
    fn movesAt(k: *const Kills, at: At) bool {
        return switch (at) {
            .sym => |x| k.effectOn(x.i) != null,
            .sym_len => |x| k.effectOn(x.i) != null or k.effectOn(x.x) != null,
            .len_of, .len_less_len => |x| k.effectOn(x) != null,
            .len_less, .lit => false,
        };
    }

    /// Whether a write in `k` may change the length of `s`: any write of
    /// the binding a field path starts from, and of a binding itself, one
    /// that does not keep its length.
    fn movesLen(k: *const Kills, s: Place) bool {
        const e = k.effectOn(s.root) orelse return false;
        if (s.path != 0) return true;
        return !(if (s.list) e.keeps_list_len else e.keeps_len);
    }
};

/// End every fact a write in `k` may have made false.
fn applyKills(st: *State, k: *const Kills) void {
    var keep: usize = 0;
    for (st.facts.items) |e| if (!k.ends(e.fact)) {
        st.facts.items[keep] = e;
        keep += 1;
    };
    st.facts.shrinkRetainingCapacity(keep);
}

pub const Error = std.mem.Allocator.Error;

/// A `while` the walk is inside, whose step a `continue` may go to.
/// A unit's kind: a statement, which leaves when it is a jump, a `while`
/// step, or a `for` source.
const UnitKind = enum { stmt, step, source };

/// What a statement is to the walk (`Pass.shapeOf`): one unit, or the
/// regions of its LIR it orders.
const Shape = union(enum) {
    /// One unit.
    unit: Sexp,
    /// A `raw` block, or a node that is never a statement: one opaque
    /// unit.
    raw: Sexp,
    /// A block's region: its statements in order.
    block: RegionId,
    /// The region of a block a label names.
    labeled: RegionId,
    @"if": struct { node: Sexp, then: RegionId, @"else": ?RegionId },
    @"while": struct { node: Sexp, body: RegionId, step: ?RegionId },
    @"for": struct { node: Sexp, body: RegionId },
    match: struct { node: Sexp, arms: []const RegionId },
    @"defer": struct { node: Sexp, body: RegionId },
};

const LoopFrame = struct {
    node: NodeKey,
    /// The facts every `continue` to the step carries, met.
    step_in: State = .{ .dead = true },
    /// The blocks open around the loop (`Pass.depth`): a flag made inside
    /// it is out of the step's scope.
    depth: u32 = 0,
};

/// A use's tests: an index or byte access at `i + c` of `width` elements
/// into `s`, or an add of `c` to `i`.
const Use = union(enum) {
    range: struct { i: SymbolId, c: u64, s: Place, width: u64 },
    add: struct { i: SymbolId, c: u64 },
};

/// A mirror index `b - c - i` (`Pass.mirrorOf`).
const Mirror = struct { i: SymbolId, c: u64, b: Bound };

/// A test of a flag: `nonneg(i)`, or `below(i, k, len(s))`.
const FlagFact = Fact;

const Pass = struct {
    ctx: *SemContext,
    a: std.mem.Allocator,
    /// The scope of the function or closure whose body is being walked:
    /// a fact names only that body's own locals and parameters.
    body_root: ?ScopeId = null,
    /// What the walk proved of each node, before it is recorded: a node
    /// reached twice keeps only what both visits proved.
    proven: std.AutoHashMapUnmanaged(NodeKey, Proven) = .empty,
    /// The writes under each list node (`killsOf`), computed once.
    kills_memo: std.AutoHashMapUnmanaged(NodeKey, Kills) = .empty,
    /// The `defer`s registered in the blocks of the body open at the
    /// current point, which a jump out of them runs.
    defers: std.ArrayList(Sexp) = .empty,
    /// The `while` loops of the body around the current point.
    loops: std.ArrayList(LoopFrame) = .empty,
    /// The body being walked, lowered.
    f: *const lir.Func = undefined,
    /// The region of each block inside a unit's expression, by the
    /// block's key, in the bodies listed so far (`blockRegion`), and the
    /// body listed last.
    block_regions: sema.FastMap(u64, RegionId) = .empty,
    block_scanned: ?*const lir.Func = null,
    /// Each field path a place names (`Place.path`, from 1), by its
    /// dotted text, and its field names.
    paths: std.StringHashMapUnmanaged(u32) = .empty,
    path_fields: std.ArrayList([]const []const u8) = .empty,
    /// What the walk proved of each node while a flag holds
    /// (`sema.ProvenIf`), before it is recorded; a node reached twice
    /// keeps only what both visits proved under the same flag.
    proven_if: std.AutoHashMapUnmanaged(NodeKey, sema.ProvenIf) = .empty,
    /// Each flag's tests, by its statement, and the blocks open where it
    /// is made (`depth`).
    flag_tests: std.AutoHashMapUnmanaged(NodeKey, []const FlagFact) = .empty,
    flag_depth: std.AutoHashMapUnmanaged(NodeKey, u32) = .empty,
    /// The blocks of the body open at the current point.
    depth: u32 = 0,
    /// Whether the body being walked may make flags: a function's, not a
    /// closure's.
    flags_on: bool = false,
    /// Each function of the module, by where its name is declared
    /// (`Summaries.fns`), and whether one of a `U8` gives true, or false,
    /// only for an ASCII byte (`fnAscii`), by `pos << 1 | want`.
    fns: ?*const std.AutoHashMapUnmanaged(u32, Sexp) = null,
    fn_ascii: std.AutoHashMapUnmanaged(u64, bool) = .empty,
    /// Whether the body being walked may slice (`slicesText`), so the
    /// walk finds rune boundaries.
    runes_on: bool = false,
    /// The module's text fields whose ends a List field records
    /// (`EndsPair`).
    ends: []const EndsPair = &.{},

    // ------------------------------------------------------------------
    // Subjects and bounds (positive lists)
    // ------------------------------------------------------------------

    fn source(p: *const Pass) []const u8 {
        return p.ctx.source;
    }

    /// A local or parameter of the body being walked: not a capture, a
    /// field, a module constant, or another body's binding.
    fn ownBinding(p: *const Pass, sym: SymbolId) bool {
        const s = p.ctx.symbols.items[sym];
        if (s.kind != .local and s.kind != .param) return false;
        const root = p.body_root orelse return false;
        return p.ctx.bodyRoot(s.scope) == root;
    }

    /// `i`, a binding a fact may be about, and `n` of a bound `int(n)`:
    /// an own binding of type `Int` (not a view of one).
    fn intLocal(p: *const Pass, e: Sexp) ?SymbolId {
        if (e != .src) return null;
        const sym = p.ctx.symbolOf(e) orelse return null;
        if (!p.ownBinding(sym)) return null;
        if (p.ctx.symbols.items[sym].ty != p.ctx.types.int_id) return null;
        return sym;
    }

    /// A slice view: a `?String`, `[]T`, or `![]T`.
    fn isSliceView(p: *const Pass, ty: sema.TypeId) bool {
        const types = p.ctx.types;
        return switch (types.get(ty)) {
            .string_view, .slice => true,
            .write_view => |inner| types.get(inner) == .slice,
            else => false,
        };
    }

    /// A `List[T]` or a `String`, held by value: it owns its elements or
    /// bytes, and only a write of it changes how many there are.
    fn isList(p: *const Pass, ty: sema.TypeId) bool {
        return switch (p.ctx.types.get(ty)) {
            .string => true,
            .parameterized_nominal => |pn| pn.sym == p.ctx.builtins.list,
            else => false,
        };
    }

    /// An object held by value, whose fields change only where a write of
    /// what holds it says so.
    fn isObject(p: *const Pass, ty: sema.TypeId) bool {
        return switch (p.ctx.types.get(ty)) {
            .nominal => true,
            else => false,
        };
    }

    /// `ty` without the read or write view around it.
    fn peelView(p: *const Pass, ty: sema.TypeId) sema.TypeId {
        return switch (p.ctx.types.get(ty)) {
            .read_view, .write_view => |inner| inner,
            else => ty,
        };
    }

    /// `s` of a bound `len(s)` (a positive list): an own binding that is
    /// a slice view, whose length changes only when the binding is
    /// assigned; an own binding that is a List, a String, or a view of
    /// one; or a field path `d.f.g` from an own binding `d`, an object or a
    /// view of one, through fields that hold objects by value, to a List
    /// or a String, whose length changes only where a write of `d` says
    /// so.
    fn lenPlace(p: *Pass, e: Sexp) Error!?Place {
        if (e == .src) {
            const sym = p.ctx.symbolOf(e) orelse return null;
            if (!p.ownBinding(sym)) return null;
            const ty = p.ctx.symbols.items[sym].ty;
            if (p.isSliceView(ty)) return .{ .root = sym };
            if (p.isList(p.peelView(ty))) return .{ .root = sym, .list = true };
            return null;
        }
        if (!e.isKind(.member)) return null;
        if (!p.isList(p.ctx.typeOf(e) orelse return null)) return null;
        var names: [8][]const u8 = undefined;
        var n: usize = 0;
        var cur = e;
        while (cur.isKind(.member)) {
            if (n == names.len) return null;
            names[n] = sema.identAt(p.source(), ir.Member.name(cur)) orelse return null;
            n += 1;
            cur = ir.Member.object(cur);
            if (cur.isKind(.member) and !p.isObject(p.ctx.typeOf(cur) orelse return null)) return null;
        }
        if (cur != .src) return null;
        const sym = p.ctx.symbolOf(cur) orelse return null;
        if (!p.ownBinding(sym)) return null;
        if (!p.isObject(p.peelView(p.ctx.symbols.items[sym].ty))) return null;
        std.mem.reverse([]const u8, names[0..n]);
        const text = try std.mem.join(p.a, ".", names[0..n]);
        const gop = try p.paths.getOrPut(p.a, text);
        if (!gop.found_existing) {
            try p.path_fields.append(p.a, try p.a.dupe([]const u8, names[0..n]));
            gop.value_ptr.* = @intCast(p.path_fields.items.len);
        }
        return .{ .root = sym, .path = gop.value_ptr.*, .list = true };
    }

    /// An index as a use names it: `i`, `i + c`, or `c + i`, of an own
    /// `Int` `i` and a literal `c`.
    fn indexOf(p: *const Pass, e: Sexp) ?struct { i: SymbolId, c: u64 } {
        if (p.intLocal(e)) |i| return .{ .i = i, .c = 0 };
        const pc = p.plusConst(e, true) orelse return null;
        if (pc.c > max_k) return null;
        return .{ .i = pc.i, .c = pc.c };
    }

    /// An integer literal written in decimal, hex, octal, or binary.
    fn intLiteral(p: *const Pass, e: Sexp) ?u64 {
        return literalOf(p.ctx, e);
    }

    /// `d`, a binding an `upto` may be about: an own binding whose type is
    /// an object held by value (not a view of one), whose fields change
    /// only where a write of `d` says so.
    fn structLocal(p: *const Pass, e: Sexp) ?SymbolId {
        if (e != .src) return null;
        const sym = p.ctx.symbolOf(e) orelse return null;
        if (!p.ownBinding(sym)) return null;
        return switch (p.ctx.types.get(p.ctx.symbols.items[sym].ty)) {
            .nominal => sym,
            else => null,
        };
    }

    /// `0 <= x <= hi` of an `Int` addend `x`: `d.f` under `upto(d, f,
    /// hi)`, or `g(...).f` or `g(...)` where `g` bounds that field or its
    /// result (`sema.ResultBound`).
    fn addendBound(p: *const Pass, e: Sexp, st: *const State) ?u64 {
        if (p.ctx.typeOf(e) != p.ctx.types.int_id) return null;
        if (e.isKind(.member)) {
            const name = sema.identAt(p.source(), ir.Member.name(e)) orelse return null;
            const obj = ir.Member.object(e);
            if (p.structLocal(obj)) |d| return st.uptoHi(d, name);
            if (obj.isKind(.call)) if (resultBoundOf(p.ctx, obj)) |b| return b.field(name);
            return null;
        }
        if (e.isKind(.call)) if (resultBoundOf(p.ctx, e)) |b| return b.whole;
        return null;
    }

    /// `s.len` of a place (`lenPlace`).
    fn lenOf(p: *Pass, e: Sexp) Error!?Place {
        if (!e.isKind(.member)) return null;
        const name = sema.identAt(p.source(), ir.Member.name(e)) orelse return null;
        if (!std.mem.eql(u8, name, "len")) return null;
        return p.lenPlace(ir.Member.object(e));
    }

    /// A bound as a guard writes it: `s.len`, or a bare `n`.
    fn boundOf(p: *Pass, e: Sexp) Error!?Bound {
        if (try p.lenOf(e)) |s| return .{ .len = s };
        if (p.intLocal(e)) |n| return .{ .int = n };
        return null;
    }

    /// `i + c` (or `c + i`) with a literal `c`, of type `Int`: the
    /// binding and the constant. `+%` is another node and never counts.
    fn plusConst(p: *const Pass, e: Sexp, either_order: bool) ?struct { i: SymbolId, c: u64 } {
        if (!e.isKind(.@"+")) return null;
        if (p.ctx.typeOf(e) != p.ctx.types.int_id) return null;
        const l = ir.get(e, .left);
        const r = ir.get(e, .right);
        if (p.intLocal(l)) |i| if (p.intLiteral(r)) |c| return .{ .i = i, .c = c };
        if (either_order) if (p.intLocal(r)) |i| if (p.intLiteral(l)) |c| return .{ .i = i, .c = c };
        return null;
    }

    /// The size in bytes of the type a `read` or `write` names, when it is
    /// concrete: a number, or a `Simd` of `n` numbers, `n` times the size
    /// of one (its bytes are read as an integer of that size is).
    fn numSize(p: *const Pass, ty: sema.TypeId) ?u64 {
        return switch (p.ctx.types.get(ty)) {
            .int => |info| info.width() / 8,
            .float => |info| (if (info.bits == 0) 64 else info.bits) / 8,
            .simd => |v| switch (p.ctx.types.get(v.elem)) {
                .int, .float => (p.numSize(v.elem) orelse return null) * (sema.simdLen(p.ctx, v) orelse return null),
                else => null,
            },
            else => null,
        };
    }

    /// `s.read[T, e](i)` or `!s.write[T, e](i, v)` of a slice view `s`, an
    /// own `Int` `i`, and a concrete `T`: the callee, `i`, `s`, and the
    /// width.
    fn byteAccess(p: *Pass, call: Sexp) Error!?struct { callee: Sexp, i: SymbolId, s: Place, width: u64 } {
        if (!call.isKind(.call)) return null;
        const callee = p.ctx.calleeOf(call);
        const ec = p.ctx.elemCallOf(callee) orelse return null;
        if (ec.op != .read and ec.op != .write) return null;
        const width = p.numSize(ec.num) orelse return null;
        var obj = ir.Member.object(callee);
        if (ec.op == .write and obj.isKind(.write)) obj = ir.Write.operand(obj);
        const args = ir.Call.args(call);
        if (args.len == 0) return null;
        const i = p.intLocal(args[0]) orelse return null;
        const s = (try p.lenPlace(obj)) orelse return null;
        if (s.list) return null;
        return .{ .callee = callee, .i = i, .s = s, .width = width };
    }

    // ------------------------------------------------------------------
    // Rune boundaries of text (0.7 item 17)
    // ------------------------------------------------------------------

    /// `s`, text a `Rune` may be about: an own `?String` or `Static`
    /// binding, whose bytes nothing changes while it names them.
    fn textLocal(p: *const Pass, e: Sexp) ?SymbolId {
        if (e != .src) return null;
        const sym = p.ctx.symbolOf(e) orelse return null;
        if (!p.ownBinding(sym)) return null;
        return switch (p.ctx.types.get(p.ctx.symbols.items[sym].ty)) {
            .string_view, .static => sym,
            else => null,
        };
    }

    /// `c` of a `ByteOf`: an own `U8` binding.
    fn byteLocal(p: *const Pass, e: Sexp) ?SymbolId {
        if (e != .src) return null;
        const sym = p.ctx.symbolOf(e) orelse return null;
        if (!p.ownBinding(sym)) return null;
        return switch (p.ctx.types.get(p.ctx.symbols.items[sym].ty)) {
            .int => |info| if (info.width() == 8 and !info.signed) sym else null,
            else => null,
        };
    }

    /// `x.len` of text `x`.
    fn textLen(p: *const Pass, e: Sexp) ?SymbolId {
        if (!e.isKind(.member)) return null;
        const name = sema.identAt(p.source(), ir.Member.name(e)) orelse return null;
        if (!std.mem.eql(u8, name, "len")) return null;
        return p.textLocal(ir.Member.object(e));
    }

    /// Where `e`, an end of a slice of text `s` or an index into it, is,
    /// as a `Rune` names it.
    fn atOf(p: *const Pass, e: Sexp, s: SymbolId) ?At {
        if (p.intLiteral(e)) |c| return if (c <= max_k) .{ .lit = c } else null;
        if (p.intLocal(e)) |i| return .{ .sym = .{ .i = i, .k = 0 } };
        if (p.plusConst(e, true)) |pc| return if (pc.c <= max_k) .{ .sym = .{ .i = pc.i, .k = pc.c } } else null;
        if (p.textLen(e)) |x| return .{ .len_of = x };
        if (!e.isKind(.@"+") and !e.isKind(.@"-")) return null;
        if (p.ctx.typeOf(e) != p.ctx.types.int_id) return null;
        const l = ir.get(e, .left);
        const r = ir.get(e, .right);
        if (e.isKind(.@"+")) {
            if (p.intLocal(l)) |i| if (p.textLen(r)) |x| return .{ .sym_len = .{ .i = i, .x = x } };
            if (p.intLocal(r)) |i| if (p.textLen(l)) |x| return .{ .sym_len = .{ .i = i, .x = x } };
            return null;
        }
        if (e.isKind(.@"-") and p.textLen(l) == s) {
            if (p.intLiteral(r)) |c| return if (c <= max_k) .{ .len_less = c } else null;
            if (p.textLen(r)) |x| return .{ .len_less_len = x };
        }
        return null;
    }

    /// The place one byte past `at`.
    fn atNext(at: At) ?At {
        return switch (at) {
            .sym => |x| if (x.k < max_k) .{ .sym = .{ .i = x.i, .k = x.k + 1 } } else null,
            .lit => |c| if (c < max_k) .{ .lit = c + 1 } else null,
            .len_less => |c| if (c >= 1) .{ .len_less = c - 1 } else null,
            else => null,
        };
    }

    /// Whether `at` is a rune boundary of text `s` on every path: 0 and
    /// `s.len` always are.
    fn isRune(st: *const State, at: At, s: SymbolId) bool {
        switch (at) {
            .lit => |c| if (c == 0) return true,
            .len_of => |x| if (x == s) return true,
            .len_less => |c| if (c == 0) return true,
            else => {},
        }
        for (st.facts.items) |e| if (e.flag == 0 and e.fact == .rune and (e.fact.rune.s == s or e.fact.rune.s == any_text) and std.meta.eql(e.fact.rune.at, at)) return true;
        return false;
    }

    /// `rune(at, s)` of one text `s` in `st`, if any.
    fn runeOfOne(st: *const State, at: At) ?Fact {
        for (st.facts.items) |e| if (e.flag == 0 and e.fact == .rune and std.meta.eql(e.fact.rune.at, at)) return e.fact;
        return null;
    }

    /// A byte of text: `s[at]`, or a `U8` binding with `byte(c, at, s)`.
    const TextByte = struct { at: At, s: SymbolId };

    fn byteAt(p: *const Pass, e: Sexp, st: *const State) ?TextByte {
        if (e.isKind(.index)) {
            const s = p.textLocal(ir.Index.object(e)) orelse return null;
            const ix = ir.Index.index(e);
            if (ix.isKind(.@"..")) return null;
            return .{ .at = p.atOf(ix, s) orelse return null, .s = s };
        }
        const c = p.byteLocal(e) orelse return null;
        for (st.facts.items) |f| if (f.flag == 0 and f.fact == .byte and f.fact.byte.c == c) return .{ .at = f.fact.byte.at, .s = f.fact.byte.s };
        return null;
    }

    /// What a test of a byte is about: a byte of text the walk reads
    /// (`byteAt`, from the facts `st`), or, for a function's result, its
    /// one parameter, by name.
    const ByteSubject = union(enum) {
        walk: *const State,
        param: []const u8,
    };

    /// What `e` tests a byte to be, when `e` is `want`: the byte, when
    /// that makes it ASCII, below 0x80; else null. `x == c` and `x < c`
    /// with a constant ASCII bound, `and`, `or`, and `not` of such tests,
    /// and a call of a function of this module whose one-line body is one.
    fn asciiWhen(p: *Pass, e: Sexp, want: bool, subject: ByteSubject, depth: u8) Error!?TextByte {
        const kind = e.kind() orelse return null;
        switch (kind) {
            .@"not" => return p.asciiWhen(ir.get(e, .operand), !want, subject, depth),
            .@"and", .@"or" => {
                // `a and b` true, or `a or b` false, holds both parts;
                // otherwise one, either.
                const both = (kind == .@"and") == want;
                const x = try p.asciiWhen(ir.get(e, .left), want, subject, depth);
                if (both and x != null) return x;
                const y = try p.asciiWhen(ir.get(e, .right), want, subject, depth);
                if (both) return y;
                if (x == null or y == null or !std.meta.eql(x.?, y.?)) return null;
                return x;
            },
            .@"==", .@"!=", .@"<", .@"<=", .@">", .@">=" => {
                var op = kind;
                var x = ir.get(e, .left);
                var c = p.intLiteral(ir.get(e, .right));
                if (c == null) {
                    c = p.intLiteral(x);
                    x = ir.get(e, .right);
                    op = switch (kind) {
                        .@"<" => .@">",
                        .@"<=" => .@">=",
                        .@">" => .@"<",
                        .@">=" => .@"<=",
                        else => kind,
                    };
                }
                const k = c orelse return null;
                // `x op k` is `want` only where `x < 0x80`.
                const ascii = switch (op) {
                    .@"==" => want and k < 0x80,
                    .@"!=" => !want and k < 0x80,
                    .@"<" => if (want) k <= 0x80 else false,
                    .@"<=" => if (want) k < 0x80 else false,
                    .@">" => if (want) false else k < 0x80,
                    .@">=" => if (want) false else k <= 0x80,
                    else => false,
                };
                if (!ascii) return null;
                return p.subjectOf(x, subject);
            },
            .call => {
                if (depth == 0) return null;
                const args = ir.Call.args(e);
                if (args.len != 1) return null;
                const b = p.subjectOf(args[0], subject) orelse return null;
                const f = calledFn(p.ctx, e) orelse return null;
                if (f.ctx != p.ctx) return null;
                return if (try p.fnAscii(f.pos, want, depth - 1)) b else null;
            },
            else => return null,
        }
    }

    fn subjectOf(p: *const Pass, e: Sexp, subject: ByteSubject) ?TextByte {
        switch (subject) {
            .walk => |st| return p.byteAt(e, st),
            .param => |name| {
                if (e != .src) return null;
                const sym = p.ctx.symbolOf(e) orelse return null;
                if (p.ctx.symbols.items[sym].kind != .param) return null;
                const text = sema.identAt(p.source(), e) orelse return null;
                // The parameter stands for the byte the call names.
                return if (std.mem.eql(u8, text, name)) .{ .at = .{ .lit = 0 }, .s = any_text } else null;
            },
        }
    }

    /// Whether the function of this module declared at `pos`, of one `U8`
    /// parameter, gives `want` only for an ASCII byte: its body is one
    /// expression that `asciiWhen` reads so.
    fn fnAscii(p: *Pass, pos: u32, want: bool, depth: u8) Error!bool {
        const key = (@as(u64, pos) << 1) | @intFromBool(want);
        if (p.fn_ascii.get(key)) |hit| return hit;
        // A function reached again before it is read gives nothing.
        try p.fn_ascii.put(p.a, key, false);
        const decl = (p.fns orelse return false).get(pos) orelse return false;
        const params = ir.get(decl, .params);
        if (params != .list or params.items().len != 1) return false;
        const name = sema.identAt(p.source(), sema.paramNameNode(params.items()[0]) orelse return false) orelse return false;
        const body = ir.get(decl, .body);
        if (!body.isKind(.block)) return false;
        const stmts = ir.Block.stmts(body);
        if (stmts.len != 1) return false;
        const ok = (try p.asciiWhen(stmts[0], want, .{ .param = name }, depth)) != null;
        try p.fn_ascii.put(p.a, key, ok);
        return ok;
    }

    /// `String.m(s, ...)` of a method `m` the prelude declares on text:
    /// `m`, and the arguments, self first.
    fn textCall(p: *const Pass, call: Sexp) ?struct { name: []const u8, args: []const Sexp } {
        if (!call.isKind(.call)) return null;
        const callee = ir.Call.callee(call);
        if (!callee.isKind(.member)) return null;
        const owner = ir.Member.object(callee);
        if (!owner.isKind(.member)) return null;
        const home = ir.Member.object(owner);
        const home_name = sema.identAt(p.source(), home) orelse return null;
        if (!std.mem.eql(u8, home_name, rig.builtin_binding_name)) return null;
        const owner_name = sema.identAt(p.source(), ir.Member.name(owner)) orelse return null;
        if (!std.mem.eql(u8, owner_name, rig.BuiltinOwner.string.hiddenName())) return null;
        return .{ .name = sema.identAt(p.source(), ir.Member.name(callee)) orelse return null, .args = ir.Call.args(call) };
    }

    /// The bytes of a plain text literal with no escape: its length.
    fn literalLen(p: *const Pass, e: Sexp) ?u64 {
        if (e != .src) return null;
        const t = rig.leafText(p.source(), e.src);
        if (t.len < 2 or t[0] != '"' or t[t.len - 1] != '"') return null;
        if (std.mem.indexOfAny(u8, t[1 .. t.len - 1], "\\\"{") != null) return null;
        return t.len - 2;
    }

    /// The rune boundaries a guard `g` makes true on its true edge: a
    /// test that a byte of text is ASCII (its place, and the next), and
    /// `s.starts_with(x)`, `x.len`, and `s.ends_with(x)`, `s.len - x.len`.
    fn genRuneGuard(p: *Pass, g: Sexp, before: *const State, out: *State) Error!void {
        if (try p.asciiWhen(g, true, .{ .walk = before }, 3)) |b| {
            try out.add(p.a, .{ .rune = .{ .at = b.at, .s = b.s } }, 0);
            if (atNext(b.at)) |n| try out.add(p.a, .{ .rune = .{ .at = n, .s = b.s } }, 0);
            return;
        }
        const tc = p.textCall(g) orelse return;
        if (tc.args.len != 2) return;
        const prefix = std.mem.eql(u8, tc.name, "starts_with");
        if (!prefix and !std.mem.eql(u8, tc.name, "ends_with")) return;
        const s = p.textLocal(tc.args[0]) orelse return;
        const at: At = if (p.textLocal(tc.args[1])) |x|
            (if (prefix) .{ .len_of = x } else .{ .len_less_len = x })
        else if (p.literalLen(tc.args[1])) |n|
            (if (prefix) .{ .lit = n } else .{ .len_less = n })
        else
            return;
        try out.add(p.a, .{ .rune = .{ .at = at, .s = s } }, 0);
    }

    /// `s.index_of(x) as k` (or `last_index_of`): `k` and `k + x.len` are
    /// rune boundaries of `s`, as each starts or ends a match of text.
    fn genRuneAs(p: *Pass, g: Sexp, out: *State) Error!void {
        if (!g.isKind(.as)) return;
        const k = p.intLocal(ir.As.name(g)) orelse return;
        const tc = p.textCall(ir.As.value(g)) orelse return;
        if (tc.args.len != 2) return;
        if (!std.mem.eql(u8, tc.name, "index_of") and !std.mem.eql(u8, tc.name, "last_index_of")) return;
        const s = p.textLocal(tc.args[0]) orelse return;
        try out.add(p.a, .{ .rune = .{ .at = .{ .sym = .{ .i = k, .k = 0 } }, .s = s } }, 0);
        if (p.textLocal(tc.args[1])) |x| {
            if (x != k) try out.add(p.a, .{ .rune = .{ .at = .{ .sym_len = .{ .i = k, .x = x } }, .s = s } }, 0);
        } else if (p.literalLen(tc.args[1])) |n| try out.add(p.a, .{ .rune = .{ .at = .{ .sym = .{ .i = k, .k = n } }, .s = s } }, 0);
    }

    /// The rune boundaries a store makes: `c = s[at]` gives `byte(c,
    /// at, s)`; `i = 0` a boundary of all text; and `i = j` and `i = j +
    /// c` move the boundaries of `j` to `i`.
    fn genRuneStore(p: *Pass, set: Sexp, before: *const State, out: *State) Error!void {
        const target = ir.Set.target(set);
        const value = ir.Set.value(set);
        if (p.byteLocal(target)) |c| {
            const b = p.byteAt(value, before) orelse return;
            if (!value.isKind(.index)) return;
            return out.add(p.a, .{ .byte = .{ .c = c, .at = b.at, .s = b.s } }, 0);
        }
        const i = p.intLocal(target) orelse return;
        if (p.intLiteral(value)) |c| {
            if (c == 0) try out.add(p.a, .{ .rune = .{ .at = .{ .sym = .{ .i = i, .k = 0 } }, .s = any_text } }, 0);
            return;
        }
        // `i = Int(x.ends[k])`, or `0 if c else Int(x.ends[k])`: a
        // boundary of `x.text` (`EndsPair`).
        if (p.endsValue(value)) |x| return out.add(p.a, .{ .rune = .{ .at = .{ .sym = .{ .i = i, .k = 0 } }, .s = x } }, 0);
        const j: SymbolId, const c: u64 = if (p.intLocal(value)) |j| .{ j, 0 } else if (p.plusConst(value, true)) |pc| .{ pc.i, pc.c } else return;
        if (j == i) return;
        for (before.facts.items) |f| if (f.flag == 0 and f.fact == .rune) {
            const r = f.fact.rune;
            switch (r.at) {
                .sym => |x| if (x.i == j and x.k >= c) try out.add(p.a, .{ .rune = .{ .at = .{ .sym = .{ .i = i, .k = x.k - c } }, .s = r.s } }, 0),
                .sym_len => |x| if (x.i == j and c == 0 and x.x != i) try out.add(p.a, .{ .rune = .{ .at = .{ .sym_len = .{ .i = i, .x = x.x } }, .s = r.s } }, 0),
                else => {},
            }
        };
    }

    /// `i += c`: each boundary `i + k` with `k >= c` is `i + (k - c)` after.
    fn shiftedRunes(p: *Pass, set: Sexp, st: *const State) Error!?State {
        if (rig.bindingKindOf(ir.Set.op(set)) != .@"+=") return null;
        const i = p.intLocal(ir.Set.target(set)) orelse return null;
        const c = p.intLiteral(ir.Set.value(set)) orelse return null;
        var out: State = .{};
        for (st.facts.items) |f| if (f.flag == 0 and f.fact == .rune and f.fact.rune.at == .sym) {
            const x = f.fact.rune.at.sym;
            if (x.i == i and x.k >= c) try out.add(p.a, .{ .rune = .{ .at = .{ .sym = .{ .i = i, .k = x.k - c } }, .s = f.fact.rune.s } }, 0);
        };
        return if (out.facts.items.len > 0) out else null;
    }

    /// A slice of text `s[lo..hi]`: the ends known to be rune boundaries,
    /// `lower` the start and `upper` the end, whose run-time tests emit
    /// leaves out (`rig.textSliceProven`).
    fn recordSlice(p: *Pass, node: Sexp, range: Sexp, st: *const State) Error!void {
        const obj = ir.Index.object(node);
        const s = p.textLocal(obj) orelse p.endsText(obj) orelse return;
        const lo = ir.get(range, .left);
        const hi = ir.get(range, .right);
        const lo_ok = lo != .nil and p.runeEnd(lo, s, st);
        const hi_ok = hi != .nil and !rig.isInclusive(range) and p.runeEnd(hi, s, st);
        // Recorded on every visit, what it proves or not, so that a visit
        // proving less ends what another proved (`record`).
        try p.record(node, .{ .lower = lo_ok, .upper = hi_ok }, null);
    }

    /// Whether `e`, an end of a slice of text `s`, is a rune boundary:
    /// as a `Rune` names it, or, of the text field of an `EndsPair` of
    /// object binding `s`, a value read from its ends field.
    fn runeEnd(p: *const Pass, e: Sexp, s: SymbolId, st: *const State) bool {
        if (p.atOf(e, s)) |at| if (isRune(st, at, s)) return true;
        return if (p.endsRead(e)) |x| x == s else false;
    }

    /// `x.text` of an own binding `x` whose type has an `EndsPair` of
    /// that text field: `x`, which the pass's boundaries of it name.
    fn endsText(p: *const Pass, e: Sexp) ?SymbolId {
        if (!e.isKind(.member)) return null;
        const x = ir.Member.object(e);
        const pair = p.endsPairOf(x) orelse return null;
        if (!std.mem.eql(u8, sema.identAt(p.source(), ir.Member.name(e)) orelse "", pair.text)) return null;
        return p.ctx.symbolOf(x);
    }

    /// The `EndsPair` of the type own binding `x` holds or views.
    fn endsPairOf(p: *const Pass, x: Sexp) ?EndsPair {
        if (p.ends.len == 0 or x != .src) return null;
        const sym = p.ctx.symbolOf(x) orelse return null;
        if (!p.ownBinding(sym)) return null;
        const ty = EndsFinder.objType(p.ctx, x) orelse return null;
        for (p.ends) |pair| if (pair.ty == ty) return pair;
        return null;
    }

    /// `Int(x.ends[k])` (or `x.ends[k]` of a `List[Int]`) of the ends
    /// field of an `EndsPair` of own binding `x`: `x`.
    fn endsRead(p: *const Pass, e: Sexp) ?SymbolId {
        if (p.ends.len == 0 or p.ctx.typeOf(e) != p.ctx.types.int_id) return null;
        var ix = e;
        if (e.isKind(.call)) {
            const callee = ir.Call.callee(e);
            if (!conversion(p.ctx, callee, "Int")) return null;
            const args = ir.Call.args(e);
            if (args.len != 1) return null;
            ix = args[0];
            switch (p.ctx.types.get(p.ctx.typeOf(ix) orelse return null)) {
                .int => {},
                else => return null,
            }
        }
        if (!ix.isKind(.index) or ir.Index.index(ix).isKind(.@"..")) return null;
        const field = ir.Index.object(ix);
        if (!field.isKind(.member)) return null;
        const x = ir.Member.object(field);
        const pair = p.endsPairOf(x) orelse return null;
        if (!std.mem.eql(u8, sema.identAt(p.source(), ir.Member.name(field)) orelse "", pair.ends)) return null;
        return p.ctx.symbolOf(x);
    }

    /// A value whose every branch is `0` or an `endsRead` of one binding
    /// `x`: `x`.
    fn endsValue(p: *const Pass, e: Sexp) ?SymbolId {
        if (p.ends.len == 0) return null;
        if (p.endsRead(e)) |x| return x;
        if (!e.isKind(.@"if")) return null;
        const arms = [2]Sexp{ ir.If.then(e), ir.If.@"else"(e) };
        var x: ?SymbolId = null;
        for (arms) |arm| {
            if (arm == .nil) return null;
            if (p.intLiteral(arm)) |c| {
                if (c != 0) return null;
                continue;
            }
            const y = p.endsRead(arm) orelse return null;
            if (x) |prev| if (prev != y) return null;
            x = y;
        }
        return x;
    }

    /// The rune facts at a loop's start (`entry`) that a write in it
    /// ends (`kills`) by moving where they are: assumed at each
    /// iteration's start until the walk finds one false at the step.
    fn runeCandidates(p: *Pass, entry: *const State, kills: *const Kills) Error!std.ArrayList(Fact) {
        var out: std.ArrayList(Fact) = .empty;
        if (kills.all) return out;
        for (entry.facts.items) |f| if (f.flag == 0 and f.fact == .rune and kills.ends(f.fact)) {
            const r = f.fact.rune;
            if (r.s != any_text and kills.effectOn(r.s) != null) continue;
            if (out.items.len == 4) break;
            try out.append(p.a, f.fact);
        };
        return out;
    }

    /// Whether source `text` may hold a slice, `[a..b]`: a `..` between
    /// a `[` and the `]` or line end after it. Read as text, a byte search
    /// far cheaper than a walk of the tree, and it may say yes of a range
    /// in brackets.
    fn slicesBody(p: *const Pass, body: Sexp) bool {
        const span = p.ctx.span(body);
        return slicesText(p.source()[span.start..span.end]);
    }

    fn slicesText(text: []const u8) bool {
        var at: usize = 0;
        while (std.mem.indexOfScalarPos(u8, text, at, '[')) |open| {
            const close = std.mem.indexOfAnyPos(u8, text, open + 1, "]\n") orelse text.len;
            if (std.mem.indexOf(u8, text[open + 1 .. close], "..") != null) return true;
            at = close;
        }
        return false;
    }

    /// Whether a `break` in `body` leaves loop `loop`.
    fn breaksOut(p: *const Pass, loop: Sexp, e: Sexp) bool {
        if (e != .list) return false;
        if (e.isKind(.lambda)) return false;
        if (e.isKind(.@"break")) if (p.ctx.jumpDestOf(e)) |d| if (d.to == .exit and d.target == .list and d.target.list.id == loop.list.id) return true;
        for (e.items()) |c| if (p.breaksOut(loop, c)) return true;
        return false;
    }

    /// A scan `while i < s.len and P(s[i])` (or `while P(s[i])`), whose
    /// condition fails only at the end of `s` or where `P` is false of an
    /// ASCII byte: once it ends, by its condition, `i` and `i + 1` are
    /// rune boundaries of `s`. The bound is `s.len`, or `n` with `eq(n,
    /// s)` (in `head`).
    fn scanExit(p: *Pass, cond: Sexp, head: *const State) Error!?TextByte {
        var parts: [2]Sexp = undefined;
        var n: usize = 0;
        if (cond.isKind(.@"and")) {
            const l = ir.get(cond, .left);
            if (l.isKind(.@"and")) return null;
            parts = .{ l, ir.get(cond, .right) };
            n = 2;
        } else {
            parts[0] = cond;
            n = 1;
        }
        const b = (try p.asciiWhen(parts[n - 1], false, .{ .walk = head }, 3)) orelse return null;
        if (b.at != .sym or b.at.sym.k != 0) return null;
        if (n == 2) {
            const g = parts[0];
            if (!g.isKind(.@"<")) return null;
            if (p.intLocal(ir.get(g, .left)) != b.at.sym.i) return null;
            const bound = ir.get(g, .right);
            const ok = if (p.textLen(bound)) |x| x == b.s else if (p.intLocal(bound)) |m| head.has(.{ .eq = .{ .n = m, .s = .{ .root = b.s } } }) else false;
            if (!ok) return null;
        }
        return b;
    }

    // ------------------------------------------------------------------
    // Writes
    // ------------------------------------------------------------------

    /// What the write at `node` does to the facts about `w.sym`.
    fn effectOf(p: *Pass, node: Sexp, w: sema.WriteSite) Error!Effect {
        return .{
            .sym = w.sym,
            .keeps_nonneg = p.isAdditive(node, w),
            .keeps_len = w.kind == .write_viewed or w.kind == .elem_store,
            .keeps_list_len = w.kind == .elem_store and storesElement(node, w.sym, p.ctx),
            .mask = try p.maskWrite(node, w),
        };
    }

    /// The mask of `i = e & m`, an assignment of `i`: its right operand,
    /// else its left, that is an own `Int` binding other than `i`, or
    /// `s.len - 1` (`maskOperand`). Whether the mask holds is a fact of
    /// where the write runs, which the loop that keeps `i`'s facts asks
    /// (`keepMasked`).
    fn maskWrite(p: *Pass, node: Sexp, w: sema.WriteSite) Error!?Mask {
        if (w.kind != .assign or !node.isKind(.set)) return null;
        if (rig.bindingKindOf(ir.Set.op(node)).operator() != null) return null;
        const target = ir.Set.target(node);
        if (target != .src or p.ctx.symbolOf(target) != w.sym) return null;
        const value = ir.Set.value(node);
        if (!value.isKind(.@"&") or p.ctx.typeOf(value) != p.ctx.types.int_id) return null;
        for ([_]Sexp{ ir.get(value, .right), ir.get(value, .left) }) |op| {
            if (try p.maskOperand(op)) |m| {
                if (m == .sym and m.sym == w.sym) continue;
                return m;
            }
        }
        return null;
    }

    /// An operand that may be a mask: an own `Int` binding, or `s.len -
    /// 1` or `s.len -% 1` of a place (`lenPlace`).
    fn maskOperand(p: *Pass, e: Sexp) Error!?Mask {
        if (p.intLocal(e)) |m| return .{ .sym = m };
        if (!e.isKind(.@"-") and !e.isKind(.@"-%")) return null;
        if ((p.intLiteral(ir.get(e, .right)) orelse return null) != 1) return null;
        const s = (try p.lenOf(ir.get(e, .left))) orelse return null;
        return .{ .len_less_one = s };
    }

    /// The mask of `e & m` (either way round, the right operand first),
    /// of type `Int`, that holds on every path: a binding `m` with `0 <=
    /// m`, or `s.len - 1` under `nonempty(s)`. Then `0 <= e & m <= m`,
    /// whatever `e` is: the sign bit of `m` is clear, and an `&` sets no
    /// bit `m` does not.
    fn maskOf(p: *Pass, e: Sexp, st: *const State) Error!?Mask {
        if (!e.isKind(.@"&") or p.ctx.typeOf(e) != p.ctx.types.int_id) return null;
        for ([_]Sexp{ ir.get(e, .right), ir.get(e, .left) }) |op| {
            const m = (try p.maskOperand(op)) orelse continue;
            if (switch (m) {
                .sym => |sym| st.has(.{ .nonneg = sym }),
                .len_less_one => |s| st.has(.{ .nonempty = s }),
            }) return m;
        }
        return null;
    }

    /// `i += c` or `i = i + c`, `c` a literal `>= 0`.
    fn isAdditive(p: *const Pass, node: Sexp, w: sema.WriteSite) bool {
        if (!node.isKind(.set)) return false;
        const target = ir.Set.target(node);
        if (target != .src or p.ctx.symbolOf(target) != w.sym) return false;
        const value = ir.Set.value(node);
        return switch (w.kind) {
            .compound => rig.bindingKindOf(ir.Set.op(node)) == .@"+=" and
                (if (p.intLiteral(value)) |c| c <= max_k else false),
            .assign => if (p.plusConst(value, false)) |pc| pc.i == w.sym and pc.c <= max_k else false,
            else => false,
        };
    }

    /// Every write under `node`, `node` included.
    fn killsOf(p: *Pass, node: Sexp) Error!Kills {
        const key: ?NodeKey = if (node == .list and node.list.id != 0) node.list.id else null;
        if (key) |k| if (p.kills_memo.get(k)) |hit| return hit;
        var out: Kills = .{};
        try p.collectKills(node, &out);
        if (key) |k| try p.kills_memo.put(p.a, k, out);
        return out;
    }

    fn collectKills(p: *Pass, node: Sexp, out: *Kills) Error!void {
        if (node != .list) return;
        if (node.isKind(.raw_block)) {
            out.all = true;
            return;
        }
        // A statement that is never one (`rig.StmtClass.none`) is opaque,
        // as `raw` is.
        if (node.isKind(.block)) for (ir.Block.stmts(node)) |stmt| {
            if (stmt.kind()) |k| if (rig.stmtClass(k) == .none) {
                out.all = true;
            };
        };
        if (p.ctx.writeSiteOf(node)) |w| try out.add(p.a, try p.effectOf(node, w));
        for (node.items()) |c| try p.collectKills(c, out);
    }

    /// `K(u)`, the writes of unit `root` before it ends: every write in
    /// it but an assignment's own store, which comes after every other
    /// step of the assignment (`lower.eachSetStep`).
    fn unitKills(p: *Pass, root: Sexp) Error!Kills {
        if (!root.isKind(.set)) return p.killsOf(root);
        var out: Kills = .{};
        for (root.items()) |c| try out.merge(p.a, &(try p.killsOf(c)));
        return out;
    }

    /// The writes of a statement `match`'s selection: its subject, its
    /// patterns, and its guards.
    fn selectionKills(p: *Pass, match: Sexp) Error!Kills {
        var out: Kills = .{};
        try out.merge(p.a, &(try p.killsOf(ir.Match.subject(match))));
        for (ir.Match.arms(match)) |arm| {
            try out.merge(p.a, &(try p.killsOf(ir.Arm.pattern(arm))));
            try out.merge(p.a, &(try p.killsOf(ir.Arm.guard(arm))));
        }
        return out;
    }

    fn applyEffect(p: *Pass, st: *State, e: Effect) Error!void {
        var k: Kills = .{};
        try k.add(p.a, e);
        applyKills(st, &k);
    }

    // ------------------------------------------------------------------
    // Uses
    // ------------------------------------------------------------------

    /// Record what `node` proves on every path (`proven`), and what it
    /// proves besides while a flag holds (`cond`). A node reached twice
    /// keeps only what both visits proved, and a test under a flag only
    /// when both proved it under the same flag.
    fn record(p: *Pass, node: Sexp, proven: Proven, cond: ?sema.ProvenIf) Error!void {
        const key: NodeKey = if (node == .list and node.list.id != 0) node.list.id else return;
        const gop = try p.proven.getOrPut(p.a, key);
        if (gop.found_existing) {
            gop.value_ptr.lower = gop.value_ptr.lower and proven.lower;
            gop.value_ptr.upper = gop.value_ptr.upper and proven.upper;
            gop.value_ptr.no_overflow = gop.value_ptr.no_overflow and proven.no_overflow;
            const old = p.proven_if.getPtr(key) orelse return;
            const new = cond orelse return p.dropProvenIf(key);
            if (old.flag != new.flag) return p.dropProvenIf(key);
            old.tests.lower = old.tests.lower and new.tests.lower;
            old.tests.upper = old.tests.upper and new.tests.upper;
            old.tests.no_overflow = old.tests.no_overflow and new.tests.no_overflow;
            if (!old.tests.any()) p.dropProvenIf(key);
        } else {
            gop.value_ptr.* = proven;
            if (cond) |c| try p.proven_if.put(p.a, key, c);
        }
    }

    /// A visit of `node` that proves nothing, recorded where the body is
    /// walked more than once, as a loop that assumes rune boundaries is
    /// (`walkWhile`): there it ends what another visit proved (`record`).
    /// Elsewhere each node is visited once, and nothing need be recorded.
    fn unproven(p: *Pass, node: Sexp) Error!void {
        if (p.runes_on) try p.record(node, .{}, null);
    }

    fn dropProvenIf(p: *Pass, key: NodeKey) void {
        _ = p.proven_if.remove(key);
    }

    /// The tests of `u` that hold on every path (`flag` 0) or while flag
    /// `flag` holds: for a range, `0 <= i + c` under `nonneg(i)` (the add
    /// itself is tested, or proven), and room for `c + width` elements
    /// past `i`; for an add, room for `c` (`addFits`).
    fn proveUse(st: *const State, u: Use, flag: NodeKey) Proven {
        return switch (u) {
            .range => |r| .{
                .lower = st.hasNonneg(r.i, flag),
                .upper = if (st.belowK(r.i, .{ .len = r.s }, flag)) |k| k >= r.c + r.width else false,
            },
            .add => |x| .{ .no_overflow = addFits(st, x.i, x.c, flag) },
        };
    }

    fn complete(u: Use, t: Proven) bool {
        return switch (u) {
            .range => t.lower and t.upper,
            .add => t.no_overflow,
        };
    }

    fn minus(x: Proven, y: Proven) Proven {
        return .{ .lower = x.lower and !y.lower, .upper = x.upper and !y.upper, .no_overflow = x.no_overflow and !y.no_overflow };
    }

    fn count(t: Proven) u8 {
        return @as(u8, @intFromBool(t.lower)) + @intFromBool(t.upper) + @intFromBool(t.no_overflow);
    }

    /// Record the tests of use `u` at `node`: those of every path, and,
    /// with `flags`, the most the flag of any fact held adds to them.
    fn recordProof(p: *Pass, node: Sexp, st: *const State, u: Use, flags: bool) Error!void {
        const base = proveUse(st, u, 0);
        var best: ?sema.ProvenIf = null;
        if (flags and !complete(u, base)) for (st.facts.items, 0..) |e, n| {
            if (e.flag == 0) continue;
            // Each flag once.
            const seen = for (st.facts.items[0..n]) |x| {
                if (x.flag == e.flag) break true;
            } else false;
            if (seen) continue;
            const extra = minus(proveUse(st, u, e.flag), base);
            if (count(extra) > (if (best) |b| count(b.tests) else 0)) best = .{ .tests = extra, .flag = e.flag };
        };
        try p.record(node, base, best);
    }

    /// Whether `i + c` fits: `i + c <= i + k <= b <= Int.max` under
    /// `below(i, k, b)` with `k >= c`, or, for a length bound,
    /// `i + c <= max_len + c <= Int.max` under `fits(s)`; on every path,
    /// or (`flag` not 0) while flag `flag` holds.
    fn addFits(st: *const State, i: SymbolId, c: u64, flag: NodeKey) bool {
        if (c == 0 or c > max_k) return false;
        for (st.facts.items) |e| if ((e.flag == 0 or e.flag == flag) and e.fact == .below and e.fact.below.i == i) {
            const f = e.fact.below;
            if (f.k >= c) return true;
            if (f.b == .len and st.holds(.{ .fits = f.b.len }, flag)) return true;
        };
        return false;
    }

    /// The tests an index `e` into place `s` passes on every path: `i + c`,
    /// or a mirror index (`mirrorOf`).
    fn proveIndex(p: *Pass, st: *const State, e: Sexp, s: Place) Error!Proven {
        if (p.indexOf(e)) |ix| return proveUse(st, .{ .range = .{ .i = ix.i, .c = ix.c, .s = s, .width = 1 } }, 0);
        if (try p.mirrorOf(e)) |m| return proveMirror(st, m, s);
        return .{};
    }

    /// The tests the mirror index `b - c - i` into place `s` passes on
    /// every path: `0 <= b - c - i` under `below(i, c, b)`; and, when `b`
    /// is `s.len` or an `n` with `eq(n, s)`, `b - c - i < len(s)` under
    /// `nonneg(i)`, since `b - c - i <= b - 1`, and the lower test under
    /// `below(i, c, len(s))` as well.
    fn proveMirror(st: *const State, m: Mirror, s: Place) Proven {
        const is_len = switch (m.b) {
            .len => |t| std.meta.eql(t, s),
            .int => |n| st.has(.{ .eq = .{ .n = n, .s = s } }),
        };
        const room = @max(st.belowK(m.i, m.b, 0) orelse 0, if (is_len) st.belowK(m.i, .{ .len = s }, 0) orelse 0 else 0);
        return .{ .lower = room >= m.c, .upper = is_len and st.hasNonneg(m.i, 0) };
    }

    /// `b - c - i` of type `Int`, `(b - c) - i` as written, with a literal
    /// `c >= 1`, an own `Int` binding `i`, and a bound `b` (`s.len`, or an
    /// `Int` binding): an index counted down from the end as `i` counts up.
    fn mirrorOf(p: *Pass, e: Sexp) Error!?Mirror {
        if (!e.isKind(.@"-") or p.ctx.typeOf(e) != p.ctx.types.int_id) return null;
        const i = p.intLocal(ir.get(e, .right)) orelse return null;
        const left = ir.get(e, .left);
        if (!left.isKind(.@"-") or p.ctx.typeOf(left) != p.ctx.types.int_id) return null;
        const c = p.intLiteral(ir.get(left, .right)) orelse return null;
        if (c == 0 or c > max_k) return null;
        const b = (try p.boundOf(ir.get(left, .left))) orelse return null;
        if (b == .int and b.int == i) return null;
        return .{ .i = i, .c = c, .b = b };
    }

    /// `!s.swap(i, j)` of a place `s`: the callee, the two indexes, and
    /// `s`.
    fn swapAccess(p: *Pass, call: Sexp) Error!?struct { callee: Sexp, i: Sexp, j: Sexp, s: Place } {
        const callee = p.ctx.calleeOf(call);
        const ec = p.ctx.elemCallOf(callee) orelse return null;
        if (ec.op != .swap) return null;
        var obj = ir.Member.object(callee);
        if (obj.isKind(.write)) obj = ir.Write.operand(obj);
        const args = ir.Call.args(call);
        if (args.len != 2) return null;
        const s = (try p.lenPlace(obj)) orelse return null;
        return .{ .callee = callee, .i = args[0], .j = args[1], .s = s };
    }

    /// Record what `node` proves, from the facts that hold where it runs.
    fn recordUse(p: *Pass, node: Sexp, st: *const State) Error!void {
        switch (node.kind() orelse return) {
            .index => {
                if (ir.Index.index(node).isKind(.@"..")) return p.recordSlice(node, ir.Index.index(node), st);
                const s = (try p.lenPlace(ir.Index.object(node))) orelse return;
                const index = ir.Index.index(node);
                if (p.indexOf(index)) |ix| return p.recordProof(node, st, .{ .range = .{ .i = ix.i, .c = ix.c, .s = s, .width = 1 } }, true);
                if (try p.mirrorOf(index)) |m| return p.record(node, proveMirror(st, m, s), null);
                // `s[e & m]`: `0 <= e & m <= m`, so the room `m` has. What
                // the facts do not give is unproven (`unproven`).
                switch ((try p.maskOf(index, st)) orelse return p.unproven(node)) {
                    .sym => |m| try p.recordProof(node, st, .{ .range = .{ .i = m, .c = 0, .s = s, .width = 1 } }, true),
                    .len_less_one => |t| try p.record(node, .{ .lower = true, .upper = std.meta.eql(t, s) }, null),
                }
            },
            .call => {
                if (try p.byteAccess(node)) |b| return p.recordProof(b.callee, st, .{ .range = .{ .i = b.i, .c = 0, .s = b.s, .width = b.width } }, false);
                // `!s.swap(i, j)`: the tests both indexes pass, on the
                // callee.
                const sw = (try p.swapAccess(node)) orelse return;
                const x = try p.proveIndex(st, sw.i, sw.s);
                const y = try p.proveIndex(st, sw.j, sw.s);
                try p.record(sw.callee, .{ .lower = x.lower and y.lower, .upper = x.upper and y.upper }, null);
            },
            .@"+" => {
                if (p.plusConst(node, false)) |pc| return p.recordProof(node, st, .{ .add = .{ .i = pc.i, .c = pc.c } }, true);
                // `i + x` with `0 <= x <= hi`: as `i + max(hi, 1)`.
                if (p.ctx.typeOf(node) != p.ctx.types.int_id) return;
                const i = p.intLocal(ir.get(node, .left)) orelse return;
                const hi = p.addendBound(ir.get(node, .right), st) orelse return p.unproven(node);
                try p.recordProof(node, st, .{ .add = .{ .i = i, .c = @max(hi, 1) } }, true);
            },
            // `i += c`, and `i += x` with `0 <= x <= hi`: the add's own test.
            .set => if (rig.bindingKindOf(ir.Set.op(node)) == .@"+=") {
                const i = p.intLocal(ir.Set.target(node)) orelse return;
                const value = ir.Set.value(node);
                const c = p.intLiteral(value) orelse @max(p.addendBound(value, st) orelse return p.unproven(node), 1);
                try p.recordProof(node, st, .{ .add = .{ .i = i, .c = c } }, true);
            },
            else => {},
        }
    }

    // ------------------------------------------------------------------
    // Facts a unit makes, once it is done (gen)
    // ------------------------------------------------------------------

    /// G1: a guard part, on its true edge. `e` is a comparison; either
    /// way round, `i < b`, `i <= b`, `i + k < b`, `i + k <= b`, and
    /// `0 <= i`, `0 < i`; and `0 < s.len`, `c <= s.len` with a literal
    /// `c >= 1`, and `s.len != 0`, which give `nonempty(s)`. A bound
    /// `s.len` was read, so G4 gives `fits(s)`.
    fn genGuard(p: *Pass, e: Sexp, out: *State) Error!void {
        const kind = e.kind() orelse return;
        if (kind == .@"!=") {
            const l = ir.get(e, .left);
            const r = ir.get(e, .right);
            const len = if (p.intLiteral(r) == 0) l else if (p.intLiteral(l) == 0) r else return;
            const s = (try p.lenOf(len)) orelse return;
            try out.add(p.a, .{ .fits = s }, 0);
            return out.add(p.a, .{ .nonempty = s }, 0);
        }
        const strict, const swap = switch (kind) {
            .@"<" => .{ true, false },
            .@"<=" => .{ false, false },
            .@">" => .{ true, true },
            .@">=" => .{ false, true },
            else => return,
        };
        var lo = ir.get(e, .left);
        var hi = ir.get(e, .right);
        if (swap) std.mem.swap(Sexp, &lo, &hi);
        // `0 <= i`, `0 < i`.
        if (p.intLiteral(lo)) |z| if (z == 0) if (p.intLocal(hi)) |i| return out.add(p.a, .{ .nonneg = i }, 0);
        // `0 < s.len`, `c <= s.len` (`c >= 1`).
        if (p.intLiteral(lo)) |z| if (strict or z >= 1) if (try p.lenOf(hi)) |s| {
            try out.add(p.a, .{ .fits = s }, 0);
            return out.add(p.a, .{ .nonempty = s }, 0);
        };
        const b = (try p.boundOf(hi)) orelse return;
        if (b == .len) try out.add(p.a, .{ .fits = b.len }, 0);
        const i: SymbolId, const k: u64 = if (p.intLocal(lo)) |i|
            .{ i, 0 }
        else if (p.plusConst(lo, true)) |pc|
            .{ pc.i, pc.c }
        else
            return;
        if (k > max_k) return;
        try out.add(p.a, .{ .below = .{ .i = i, .k = @min(k + @intFromBool(strict), max_k), .b = b } }, 0);
    }

    /// G2: a check that ran. After `x = s[i]`, `x = s[i + c]`, or `x =
    /// s.read[T, e](i)` (`value`), or the statement `!s.write[T, e](i,
    /// v)`, the test passed (or the program stopped): `i + c + width <=
    /// s.len`, and, with no `c`, `0 <= i`.
    fn genCheck(p: *Pass, value: Sexp, out: *State) Error!void {
        const i: SymbolId, const c: u64, const s: Place, const width: u64 = switch (value.kind() orelse return) {
            .index => blk: {
                const ix = p.indexOf(ir.Index.index(value)) orelse return;
                break :blk .{ ix.i, ix.c, (try p.lenPlace(ir.Index.object(value))) orelse return, 1 };
            },
            .call => blk: {
                const b = (try p.byteAccess(value)) orelse return;
                break :blk .{ b.i, 0, b.s, b.width };
            },
            else => return,
        };
        if (c == 0) try out.add(p.a, .{ .nonneg = i }, 0);
        try out.add(p.a, .{ .below = .{ .i = i, .k = c + width, .b = .{ .len = s } } }, 0);
    }

    /// G3, E1, and E2, after an assignment's store: `i = c` (a literal,
    /// and `zero(i)` for `c = 0`),
    /// `i = j` with `0 <= j` before it, `n = s.len`, which also gives
    /// `eq(n, s)` and, from the length read, `fits(s)`, and `d = g(...)`,
    /// which gives `upto(d, f, hi)` of each field `g` bounds.
    fn genStore(p: *Pass, set: Sexp, before: *const State, out: *State) Error!void {
        const kind = rig.bindingKindOf(ir.Set.op(set));
        if (kind.operator() != null) return;
        if (p.runes_on) try p.genRuneStore(set, before, out);
        // E2: `d = g(...)`, where `g` bounds fields of its result.
        if (p.structLocal(ir.Set.target(set))) |d| {
            const value = ir.Set.value(set);
            if (p.ctx.typeOf(value) != p.ctx.symbols.items[d].ty) return;
            const b = resultBoundOf(p.ctx, value) orelse return;
            for (b.fields) |f| try out.add(p.a, .{ .upto = .{ .d = d, .name = f.name, .hi = f.hi } }, 0);
            return;
        }
        const i = p.intLocal(ir.Set.target(set)) orelse return;
        const value = ir.Set.value(set);
        if (p.intLiteral(value)) |c| {
            try out.add(p.a, .{ .nonneg = i }, 0);
            if (c == 0) try out.add(p.a, .{ .zero = i }, 0);
            return;
        }
        if (p.fromUnsigned(value)) return out.add(p.a, .{ .nonneg = i }, 0);
        if (try p.lenOf(value)) |s| {
            try out.add(p.a, .{ .nonneg = i }, 0);
            try out.add(p.a, .{ .fits = s }, 0);
            return out.add(p.a, .{ .eq = .{ .n = i, .s = s } }, 0);
        }
        // `i = e & m`: `0 <= i <= m`, so `i` has the room `m` has.
        if (try p.maskOf(value, before)) |mk| switch (mk) {
            .sym => |m| if (m != i) {
                try out.add(p.a, .{ .nonneg = i }, 0);
                for (before.facts.items) |f| if (f.fact == .below and f.fact.below.i == m) {
                    const b = f.fact.below.b;
                    if (b == .int and b.int == i) continue;
                    try out.add(p.a, .{ .below = .{ .i = i, .k = f.fact.below.k, .b = b } }, f.flag);
                };
                return;
            },
            .len_less_one => |s| {
                try out.add(p.a, .{ .nonneg = i }, 0);
                try out.add(p.a, .{ .fits = s }, 0);
                return out.add(p.a, .{ .below = .{ .i = i, .k = 1, .b = .{ .len = s } } }, 0);
            },
        };
        // `m = s.len - 1` (or `-% 1`): `m + 1 <= s.len`, an empty `s` too
        // (`-1 + 1 <= 0`), and `0 <= m` under `nonempty(s)`.
        if (!value.isKind(.@"&")) if (try p.maskOperand(value)) |mk| if (mk == .len_less_one) {
            const s = mk.len_less_one;
            if (before.has(.{ .nonempty = s })) try out.add(p.a, .{ .nonneg = i }, 0);
            try out.add(p.a, .{ .fits = s }, 0);
            return out.add(p.a, .{ .below = .{ .i = i, .k = 1, .b = .{ .len = s } } }, 0);
        };
        if (p.intLocal(value)) |j| if (j != i) if (before.nonnegFlag(j)) |flag| try out.add(p.a, .{ .nonneg = i }, flag);
    }

    /// `Int(u)` of an unsigned integer `u`: a value that fits, which the
    /// conversion tests, is not negative.
    fn fromUnsigned(p: *const Pass, e: Sexp) bool {
        if (!e.isKind(.call) or p.ctx.typeOf(e) != p.ctx.types.int_id) return false;
        const callee = ir.Call.callee(e);
        if (callee != .src or p.ctx.symbolOf(callee) != null) return false;
        if (!std.mem.eql(u8, sema.identAt(p.source(), callee) orelse return false, "Int")) return false;
        const args = ir.Call.args(e);
        if (args.len != 1 or args[0].isKind(.kwarg)) return false;
        return switch (p.ctx.types.get(p.ctx.typeOf(args[0]) orelse return false)) {
            .int => |info| !info.signed,
            else => false,
        };
    }

    /// Add to `st` each fact of `made` that no write in `k` ends.
    fn addMade(p: *Pass, st: *State, made: *State, k: *const Kills) Error!void {
        applyKills(made, k);
        for (made.facts.items) |e| try st.add(p.a, e.fact, e.flag);
    }

    // ------------------------------------------------------------------
    // The walk: units, and the regions between them
    // ------------------------------------------------------------------

    fn region(p: *const Pass, r: RegionId) *const lir.Region {
        return &p.f.regions.items[r];
    }

    /// The expression `id` stands for, under the coercions and the var
    /// that hold its value.
    fn peel(p: *const Pass, id: ExprId) lir.Expr {
        var e = p.f.exprs.items[id];
        while (true) e = switch (e) {
            .coerce => |c| p.f.exprs.items[c.value],
            .hold => |h| p.f.exprs.items[h.value],
            else => return e,
        };
    }

    /// The region a block inside a unit's expression was lowered to
    /// (`block_regions`). Every such block is lowered: one
    /// missed would drop the jumps in it, and a loop's step would keep
    /// facts a `continue` ends.
    fn blockRegion(p: *Pass, block: Sexp) Error!RegionId {
        const key = sema.decisionKeyOf(block).?;
        if (p.block_regions.get(key)) |r| return r;
        // Each body's blocks are listed the first time one is asked for:
        // a `catch` handler's region is the `catch`'s.
        if (p.block_scanned != p.f) {
            p.block_scanned = p.f;
            for (p.f.regions.items, 0..) |r, i| {
                if (r.kind != .block) continue;
                const node = if (r.node.isKind(.@"catch")) ir.Catch.handler(r.node) else r.node;
                if (node.isKind(.block)) try p.block_regions.put(p.a, sema.decisionKeyOf(node).?, @intCast(i));
            }
            if (p.block_regions.get(key)) |r| return r;
        }
        const at = diag.lineCol(p.ctx.source, p.ctx.startOf(block));
        std.debug.panic("{s}:{d}:{d}: internal error: proofs: a block lowering made no region for", .{ p.ctx.name, at.line, at.col });
    }

    /// A function's or closure's body, from no facts: its LIR (`lir.Func`),
    /// whose statement regions are the units the walk proves from. A body
    /// lowering skipped proves nothing.
    fn walkBody(p: *Pass, owner: Sexp, body: Sexp) Error!void {
        if (body == .nil) return;
        const lowered = &(p.ctx.lowered orelse return);
        const f = lowered.owners[lowered.roots.get(sema.decisionKeyOf(owner) orelse return) orelse return].func orelse return;
        const saved = .{ p.f, p.body_root, p.defers, p.loops, p.flags_on, p.depth, p.runes_on };
        defer p.f, p.body_root, p.defers, p.loops, p.flags_on, p.depth, p.runes_on = saved;
        p.f = f;
        p.body_root = p.ctx.scopeOf(owner);
        p.defers = .empty;
        p.loops = .empty;
        // A closure's body makes no flags: emit writes its statements
        // inside the closure's own declaration.
        p.flags_on = !owner.isKind(.lambda);
        p.depth = 0;
        // Rune boundaries are found only for a body that may slice text
        // whose ends are tested: not the standard library's, whose slices
        // are its own algorithms' (`Emitter.emitSlice`).
        // A slice of a String field (`EndsPair`) is no `?String`'s, which
        // `slices_text` notes.
        p.runes_on = (if (p.ctx.parser) |pr| pr.slices_text or p.ends.len > 0 else true) and !p.ctx.is_std and slicesBody(p, body);
        var fresh: State = .{};
        if (body.isKind(.block)) return p.walkBlock(f.body, &fresh, true);
        try p.walkStmt(p.shapeOf(f.body, body), &fresh);
    }

    /// A branch: a block's region, or the region of one statement.
    fn walkBranch(p: *Pass, r: RegionId, st: *State) Error!void {
        const node = p.region(r).node;
        if (node.isKind(.block)) return p.walkBlock(r, st, true);
        try p.walkStmt(p.shapeOf(r, node), st);
    }

    /// The statements of block region `r` in order (each a `stmt` region,
    /// the last perhaps its value); at the end, the block's `defer`s run.
    /// A block of statements (`stmts`, not a block inside a unit's
    /// expression) may make a flag before each of its statements
    /// (`proposeFlag`), whose facts end with the block, as its Zig scope
    /// does.
    fn walkBlock(p: *Pass, r: RegionId, st: *State, stmts: bool) Error!void {
        const mark = p.defers.items.len;
        p.depth += 1;
        const depth = p.depth;
        const b = p.region(r);
        for (b.steps.items) |s| if (s == .region and p.region(s.region).kind == .stmt) try p.walkBlockStmt(s.region, st, stmts);
        if (b.value) |v| if (p.peel(v) == .block and p.region(p.peel(v).block).kind == .stmt) try p.walkBlockStmt(p.peel(v).block, st, stmts);
        for (p.defers.items[mark..]) |d| applyKills(st, &(try p.killsOf(d)));
        p.defers.shrinkRetainingCapacity(mark);
        p.dropFlagsFrom(st, depth);
        p.depth -= 1;
    }

    fn walkBlockStmt(p: *Pass, r: RegionId, st: *State, stmts: bool) Error!void {
        // What no path reaches proves nothing.
        if (st.dead) st.* = .{};
        const node = p.region(r).node;
        const shape = p.shapeOf(r, node);
        if (stmts) try p.proposeFlag(node, shape, st);
        try p.walkStmt(shape, st);
    }

    /// Drop the facts under the flags made in the blocks open at `depth`
    /// or deeper.
    fn dropFlagsFrom(p: *Pass, st: *State, depth: u32) void {
        const Keep = struct {
            p: *Pass,
            depth: u32,
            fn keep(k: @This(), flag: NodeKey) bool {
                return (k.p.flag_depth.get(flag) orelse 0) < k.depth;
            }
        };
        st.dropFlags(Keep{ .p = p, .depth = depth }, Keep.keep);
    }

    /// What statement `stmt`, lowered to region `r`, is to the walk: a
    /// unit, or the regions it orders. The regions say it: a statement
    /// that orders others steps into a guard or block region, or yields
    /// one as its value; any other is one unit.
    fn shapeOf(p: *const Pass, r: RegionId, stmt: Sexp) Shape {
        // A statement of a kind that orders nothing lowers to no region
        // that orders others.
        const kind = stmt.kind() orelse return .{ .unit = stmt };
        if (rig.stmtClass(kind) == .unit) return .{ .unit = stmt };
        const x = p.region(r);
        for (x.steps.items) |s| {
            if (s != .region) continue;
            const y = p.region(s.region);
            switch (y.kind) {
                .guard => return p.controlOf(s.region),
                .block => {
                    if (stmt.isKind(.raw_block)) return .{ .raw = stmt };
                    if (stmt.isKind(.@"defer") or stmt.isKind(.@"errdefer")) return .{ .@"defer" = .{ .node = stmt, .body = s.region } };
                    return .{ .block = s.region };
                },
                // The statement a label names, in a region of its own.
                .stmt => {
                    if (!stmt.isKind(.labeled) or !y.node.isKind(.block)) return p.shapeOf(s.region, y.node);
                    for (y.steps.items) |t| if (t == .region) return .{ .labeled = t.region };
                },
                else => {},
            }
        }
        // A statement where a value goes: the region it yields.
        if (x.value) |v| if (p.peel(v) == .block) {
            const yr = p.peel(v).block;
            const y = p.region(yr);
            if (sema.decisionKeyOf(y.node) == sema.decisionKeyOf(stmt)) switch (y.kind) {
                .guard => return p.controlOf(yr),
                .block => return if (stmt.isKind(.raw_block)) .{ .raw = stmt } else .{ .block = yr },
                .stmt, .value => return p.shapeOf(yr, stmt),
                else => {},
            };
        };
        return switch (rig.stmtClass(kind)) {
            .unit => unreachable,
            .raw, .none => .{ .raw = stmt },
            .structured => {
                const at = diag.lineCol(p.ctx.source, p.ctx.startOf(stmt));
                std.debug.panic("{s}:{d}:{d}: internal error: proofs: a `{s}` lowered to no region", .{ p.ctx.name, at.line, at.col, @tagName(kind) });
            },
        };
    }

    /// The construct guard region `g` runs: its last step, or, where a
    /// value goes, its value.
    fn controlOf(p: *const Pass, g: RegionId) Shape {
        const x = p.region(g);
        if (x.steps.items.len > 0) switch (x.steps.items[x.steps.items.len - 1]) {
            .@"if" => |c| return .{ .@"if" = .{ .node = c.node, .then = c.then, .@"else" = c.@"else" } },
            .loop => |c| return .{ .@"while" = .{ .node = c.node, .body = c.body, .step = c.step } },
            .each => |c| return .{ .@"for" = .{ .node = c.node, .body = c.body } },
            .match => |c| return .{ .match = .{ .node = c.node, .arms = c.arms } },
            else => {},
        };
        switch (p.peel(x.value.?)) {
            .branch => |c| return .{ .@"if" = .{ .node = c.node, .then = c.then, .@"else" = c.@"else" } },
            .choice => |c| return .{ .match = .{ .node = c.node, .arms = c.arms } },
            else => unreachable,
        }
    }

    /// A statement, by its shape (`shapeOf`).
    fn walkStmt(p: *Pass, shape: Shape, st: *State) Error!void {
        switch (shape) {
            .unit => |s| try p.walkUnit(s, .stmt, st),
            .raw => |s| try p.walkRaw(s, st),
            .block => |r| try p.walkBlock(r, st, true),
            .labeled => |r| try p.walkLabeledBlock(r, st),
            .@"if" => |x| try p.walkIf(x.node, x.then, x.@"else", st),
            .@"while" => |x| try p.walkWhile(x.node, x.body, x.step, st),
            .@"for" => |x| try p.walkFor(x.node, x.body, st),
            .match => |x| try p.walkMatch(x.node, x.arms, st),
            // A `defer` body runs at its block's exits, from facts this
            // pass does not track: it is walked from none.
            .@"defer" => |x| {
                var fresh: State = .{};
                const body = ir.get(x.node, .body);
                if (body.isKind(.block)) try p.walkBlock(x.body, &fresh, true) else try p.walkStmt(p.shapeOf(x.body, body), &fresh);
                try p.defers.append(p.a, x.node);
            },
        }
    }

    /// A unit: its checks from `E - K(u)`, the facts at its entry less every
    /// write in it; then the facts it made, its store, and what the store
    /// makes.
    fn walkUnit(p: *Pass, root: Sexp, kind: UnitKind, st: *State) Error!void {
        if (root != .list) return;
        // `i += c` moves the rune boundaries `i + k` it passes.
        const shifted = if (p.runes_on and root.isKind(.set)) try p.shiftedRunes(root, st) else null;
        const k = try p.unitKills(root);
        applyKills(st, &k);
        try p.walkParts(root, st);
        // What follows a `return`, `break`, `continue`, or `panic` statement,
        // or a call that never returns, does not run. (A failing `e!` leaves too, but only when it fails.)
        if (kind == .stmt and p.ctx.leaves(root)) {
            st.dead = true;
            return;
        }
        var made: State = .{};
        if (root.isKind(.set)) {
            const kind_op = rig.bindingKindOf(ir.Set.op(root));
            if (kind_op.operator() == null) try p.genCheck(ir.Set.value(root), &made);
        } else if (kind == .stmt and root.isKind(.call)) {
            // G2 of the statement `!s.write[T, e](i, v)`.
            if (p.ctx.elemCallOf(p.ctx.calleeOf(root))) |ec| if (ec.op == .write) try p.genCheck(root, &made);
        }
        const before = try st.clone(p.a);
        try p.addMade(st, &made, &k);
        if (!root.isKind(.set)) return;
        if (p.ctx.writeSiteOf(root)) |w| try p.applyEffect(st, try p.effectOf(root, w));
        if (shifted) |sh| for (sh.facts.items) |e| try st.add(p.a, e.fact, 0);
        var stored: State = .{};
        try p.genStore(root, &before, &stored);
        try p.addMade(st, &stored, &k);
    }

    /// The parts of unit code under `e`, each from `a_state`, `E - K(u)`: the
    /// checks it holds, its jumps, and the units of the blocks and closure
    /// bodies in it, each from `E - K(u)` too.
    fn walkParts(p: *Pass, e: Sexp, a_state: *const State) Error!void {
        if (e != .list) return;
        const kind = e.kind() orelse {
            for (e.items()) |c| try p.walkParts(c, a_state);
            return;
        };
        switch (kind) {
            .block => {
                var b = try a_state.clone(p.a);
                try p.walkBlock(try p.blockRegion(e), &b, false);
                return;
            },
            .lambda => return p.walkBody(e, ir.Lambda.body(e)),
            else => {},
        }
        for (rig.children(e)) |c| try p.walkParts(c, a_state);
        if (rig.isJump(e)) try p.jump(e, a_state);
        try p.recordUse(e, a_state);
    }

    /// A `break` or `continue` carries the facts where it runs, less what
    /// the `defer`s it runs write, to where it goes (`JumpDest`). Only a
    /// loop's step joins what jumps carry; the head starts from what
    /// holds at every iteration, and an exit from the join after the
    /// loop.
    fn jump(p: *Pass, node: Sexp, st: *const State) Error!void {
        const dest = p.ctx.jumpDestOf(node) orelse return;
        if (dest.to != .step) return;
        const target = if (dest.target == .list) dest.target.list.id else return;
        for (p.loops.items) |*frame| if (frame.node == target) {
            var carried = try st.clone(p.a);
            for (p.defers.items) |d| applyKills(&carried, &(try p.killsOf(d)));
            // A flag made inside the loop is out of the step's scope.
            p.dropFlagsFrom(&carried, frame.depth + 1);
            frame.step_in = try State.meet(p.a, &frame.step_in, &carried);
            return;
        };
    }

    /// A block a label names (`$done:`), which `break $done` leaves from
    /// anywhere in it: its statements from the facts before, and after
    /// it those facts less every write in it, as after a `match`.
    fn walkLabeledBlock(p: *Pass, block: RegionId, st: *State) Error!void {
        var b = try st.clone(p.a);
        try p.walkBlock(block, &b, true);
        applyKills(st, &(try p.killsOf(p.region(block).node)));
        st.dead = false;
    }

    /// `raw` is opaque: nothing in it is proven, and no fact outlives it.
    /// A jump out of it carries no fact.
    fn walkRaw(p: *Pass, node: Sexp, st: *State) Error!void {
        try p.rawJumps(node);
        st.* = .{};
    }

    fn rawJumps(p: *Pass, e: Sexp) Error!void {
        if (e != .list) return;
        if (e.isKind(.lambda)) return;
        for (e.items()) |c| try p.rawJumps(c);
        if (rig.isJump(e)) try p.jump(e, &.{});
    }

    /// The guard parts of a condition in order, each from the true edge
    /// of the one before (`rig.eachGuardPart`, `rig.eachGuardOperand`),
    /// leaving `t` as the true edge of the last.
    fn walkCond(p: *Pass, cond: Sexp, t: *State) Error!void {
        const Parts = struct {
            p: *Pass,
            t: *State,
            pub fn part(self: @This(), part_node: Sexp) Error!void {
                if (part_node.isKind(.as_match)) return self.p.walkSelection(rig.asMatchOf(part_node), self.t);
                try rig.eachGuardOperand(part_node, self, @This().operand);
            }
            fn operand(self: @This(), g: Sexp) Error!void {
                try self.p.walkGuard(g, self.t);
            }
        };
        try rig.eachGuardPart(cond, Parts{ .p = p, .t = t });
    }

    /// The selection unit of `match` `node`: its subject, then each arm's
    /// pattern and guard, from `sel`, the facts once the selection's kills
    /// apply. A part `s matches .circle(r)` is the selection of its `match`
    /// (`rig.asMatchOf`), from whose true edge the rest goes on.
    fn walkSelection(p: *Pass, node: Sexp, sel: *State) Error!void {
        applyKills(sel, &(try p.selectionKills(node)));
        const none: State = .{};
        try p.walkParts(ir.Match.subject(node), if (lowering.matchRereads(p.ctx, node)) &none else sel);
        for (ir.Match.arms(node)) |arm| {
            try p.walkParts(ir.Arm.pattern(arm), sel);
            try p.walkParts(ir.Arm.guard(arm), sel);
        }
    }

    /// A guard unit: G1 on its true edge, unless it writes what it names.
    fn walkGuard(p: *Pass, g: Sexp, t: *State) Error!void {
        if (g != .list) return;
        const k = try p.killsOf(g);
        applyKills(t, &k);
        try p.walkParts(g, t);
        // What `as` binds is the value it names, after its writes.
        if (rig.isAsPart(g)) return if (p.runes_on) p.genRuneAs(g, t);
        var made: State = .{};
        try p.genGuard(g, &made);
        if (p.runes_on) try p.genRuneGuard(g, t, &made);
        try p.addMade(t, &made, &k);
    }

    /// `if`: the guard parts, the `then` from the last one's true edge,
    /// the `else` from the facts before less the condition's writes; after
    /// it, the facts before less every write in it.
    fn walkIf(p: *Pass, node: Sexp, then: RegionId, else_b: ?RegionId, st: *State) Error!void {
        const cond = ir.If.cond(node);
        var t = try st.clone(p.a);
        try p.walkCond(cond, &t);
        try p.walkBranch(then, &t);
        if (else_b) |r| {
            var e = try st.clone(p.a);
            applyKills(&e, &(try p.killsOf(cond)));
            try p.walkBranch(r, &e);
        }
        applyKills(st, &(try p.killsOf(node)));
        st.dead = false;
    }

    /// `while cond : step` (docs/internals/INTERNALS.md, "Loops"): each iteration
    /// starts from `L`, the facts before less every write in the loop
    /// (`0 <= i` kept when every write of `i` adds a constant); the step
    /// from the facts at the body's end met with what each `continue` to
    /// it carries.
    fn walkWhile(p: *Pass, node: Sexp, body: RegionId, step: ?RegionId, st: *State) Error!void {
        const kills = try p.killsOf(node);
        // A rune boundary the loop moves may still hold at each
        // iteration's start (`i += 1` past an ASCII byte): assumed, and
        // walked again without each that the walk finds false where the
        // next iteration starts. What a walk proved under a false
        // assumption is dropped, as a node keeps only what every visit
        // proved (`record`).
        var assumed: std.ArrayList(Fact) = if (p.runes_on) try p.runeCandidates(st, &kills) else .empty;
        var head: State = undefined;
        while (true) {
            head = try st.clone(p.a);
            applyKills(&head, &kills);
            try p.keepMasked(st, &kills, &head);
            for (assumed.items) |f| try head.add(p.a, f, 0);
            try p.loops.append(p.a, .{ .node = node.list.id, .depth = p.depth });
            const frame = p.loops.items.len - 1;
            var t = try head.clone(p.a);
            try p.walkCond(ir.While.cond(node), &t);
            try p.walkBranch(body, &t);
            // Where the next iteration starts: met only when it is read.
            if (step == null and assumed.items.len == 0) {
                p.loops.shrinkRetainingCapacity(frame);
                break;
            }
            var back = try State.meet(p.a, &t, &p.loops.items[frame].step_in);
            if (step) |r| try p.walkUnit(p.region(r).node, .step, &back);
            p.loops.shrinkRetainingCapacity(frame);
            if (assumed.items.len == 0 or back.dead) break;
            var n: usize = 0;
            var same = true;
            for (assumed.items) |f| {
                // A boundary of all text (`i = 0`) that the step keeps of
                // one text is assumed of that text.
                const kept: ?Fact = if (isRune(&back, f.rune.at, f.rune.s)) f else if (f.rune.s == any_text) runeOfOne(&back, f.rune.at) else null;
                const g = kept orelse {
                    same = false;
                    continue;
                };
                if (!std.meta.eql(g, f)) same = false;
                assumed.items[n] = g;
                n += 1;
            }
            if (same) break;
            assumed.shrinkRetainingCapacity(n);
        }
        applyKills(st, &kills);
        st.dead = false;
        // Left by its condition, and no `break`, the loop ends where its
        // start's facts hold, and a scan's end is a rune boundary
        // (`scanExit`).
        if (!p.runes_on or p.breaksOut(node, ir.While.body(node))) return;
        const cond_kills = try p.killsOf(ir.While.cond(node));
        for (assumed.items) |f| if (!cond_kills.ends(f)) try st.add(p.a, f, 0);
        if (cond_kills.effects.items.len != 0 or cond_kills.all) return;
        const b = (try p.scanExit(ir.While.cond(node), &head)) orelse return;
        try st.add(p.a, .{ .rune = .{ .at = b.at, .s = b.s } }, 0);
        if (atNext(b.at)) |nx| try st.add(p.a, .{ .rune = .{ .at = nx, .s = b.s } }, 0);
    }

    /// What a loop keeps of a binding `i` every write of which in it is
    /// `i = e & m`, with one mask `m` that holds at every step (in
    /// `head`, `L`): `0 <= i`, and `i + k <= b` with no more room than `m`
    /// has, each if it held as the loop starts (`entry`). Each write makes
    /// them again, and nothing else in the loop writes `i`, `m`, or `b`.
    fn keepMasked(p: *Pass, entry: *const State, kills: *const Kills, head: *State) Error!void {
        if (kills.all) return;
        for (kills.effects.items) |e| {
            const mk = e.mask orelse continue;
            if (!switch (mk) {
                .sym => |m| head.has(.{ .nonneg = m }),
                .len_less_one => |s| head.has(.{ .nonempty = s }),
            }) continue;
            for (entry.facts.items) |f| {
                if (f.flag != 0) continue;
                switch (f.fact) {
                    .nonneg => |j| if (j == e.sym) try head.add(p.a, f.fact, 0),
                    .below => |b| if (b.i == e.sym) {
                        const room: u64 = switch (mk) {
                            .sym => |m| head.belowK(m, b.b, 0) orelse continue,
                            .len_less_one => |s| if (b.b == .len and std.meta.eql(b.b.len, s)) 1 else continue,
                        };
                        try head.add(p.a, .{ .below = .{ .i = e.sym, .k = @min(b.k, room), .b = b.b } }, 0);
                    },
                    else => {},
                }
            }
        }
    }

    /// `for`: its source unit once, then the body each iteration from `L`.
    /// A `for` binding gets no facts.
    fn walkFor(p: *Pass, node: Sexp, body: RegionId, st: *State) Error!void {
        const source_node = ir.For.source(node);
        const kills = try p.killsOf(node);
        var head = try st.clone(p.a);
        try p.walkUnit(source_node, .source, &head);
        const entry = try head.clone(p.a);
        applyKills(&head, &kills);
        try p.keepMasked(&entry, &kills, &head);
        var b = try head.clone(p.a);
        try p.rangeFacts(node, source_node, &head, &kills, &b);
        try p.countFacts(node, source_node, &entry, &kills, &b);
        try p.walkBranch(body, &b);
        applyKills(st, &kills);
        st.dead = false;
    }

    /// What `for k in lo..hi` gives its body, for every iteration: `0 <=
    /// k` when `0 <= lo` (a literal, or a binding known not negative), and
    /// `k + 1 <= hi` when `hi` is a bound (`s.len`, or an `Int` binding)
    /// that nothing in the loop writes (`k <= hi` for `lo..=hi`), and
    /// `k + 1 <= b` for `hi` a quotient `b / c` of one (`quotientBound`). Emit
    /// reads both ends once, before the first iteration, and counts `k`
    /// up from `lo` while it is below `hi` (or, inclusive, up to it).
    fn rangeFacts(p: *Pass, loop: Sexp, source_node: Sexp, head: *const State, kills: *const Kills, body: *State) Error!void {
        if (!source_node.isKind(.@"..")) return;
        const k = p.intLocal(ir.For.@"var"(loop)) orelse return;
        const lo = ir.get(source_node, .left);
        const hi = ir.get(source_node, .right);
        if (p.intLiteral(lo) != null) {
            try body.add(p.a, .{ .nonneg = k }, 0);
        } else if (p.intLocal(lo)) |j| if (head.nonnegFlag(j)) |flag| try body.add(p.a, .{ .nonneg = k }, flag);
        const b = (try p.boundOf(hi)) orelse (try p.quotientBound(hi, lo, source_node)) orelse return;
        const fact: Fact = .{ .below = .{ .i = k, .k = @intFromBool(!rig.isInclusive(source_node)), .b = b } };
        if (kills.ends(fact)) return;
        if (b == .len) try body.add(p.a, .{ .fits = b.len }, 0);
        try body.add(p.a, fact, 0);
    }

    /// What `for x in s` (or `for j, x in s`) gives its body about a
    /// counter `c`, for every iteration: `below(c, 1, len(s))` and
    /// `fits(s)`, when
    ///
    /// - the loop walks `s` in place, viewed or written, and does not
    ///   take it (`for x in <s`, `lower.forConsumes`);
    /// - `s` is a place (`lenPlace`), or a read view of a slice
    ///   (`sliceViewed`), whose length no write in the loop moves
    ///   (`Kills.movesLen`), and nothing in the loop is `raw`;
    /// - `zero(c)` holds as the loop starts, once its source has run;
    /// - the one write of `c` anywhere in the loop (its source, its body,
    ///   the closures and `defer`s in it) is `c += 1` or `c = c + 1`
    ///   (`isIncrement`), a statement of the body reached only through
    ///   blocks, the branches of an `if`, and the arm bodies of a
    ///   `match` (`oncePerTurn`), so it runs at most once an iteration;
    /// - and the loop reads `c` nowhere but in that statement (`usesOf`):
    ///   a pure count. That is what gains from the proof, a loop LLVM may
    ///   vectorize once the add cannot fail; a counter the loop also reads
    ///   gains nothing, and LLVM may turn the branch around its write
    ///   into selects that the reads then wait on (bench/hash/map.rig's
    ///   `str16 remove`, whose `j` picks the next map, ran 20% slower).
    ///
    /// `fits(s)` here comes from no length read: every List, String, and
    /// slice is at most `max_len` long by construction (`rig.heldLen`), and
    /// an array's length is a constant below 2^32; only a slice of
    /// zero-bit elements is unbounded, and no Rig program makes one that
    /// long.
    ///
    /// Emit walks `s` with Zig's `for`, which reads the length once, as
    /// the loop starts, so the body runs at most `s.len` times, and
    /// iteration `t` (from 0) runs only when `t + 1 <= s.len`. It starts
    /// with `c <= t`: `c` was 0 as the loop started, and each iteration
    /// before it added 1 at most, or panicked. So `c + 1 <= s.len`, with
    /// `s.len` unchanged since, as each iteration starts; the write ends
    /// the fact where it runs. A chain's `count` over a List or a slice
    /// (`Parser.lowerConsumer`) is this loop, and so is each `take`,
    /// `skip`, and `enumerate` counter of a chain over one.
    fn countFacts(p: *Pass, loop: Sexp, source_node: Sexp, entry: *const State, kills: *const Kills, body: *State) Error!void {
        if (kills.all or source_node.isKind(.@"..")) return;
        switch (ir.For.mode(loop).tag) {
            .iter, .read, .write => {},
            else => return,
        }
        if (lowering.forConsumes(p.ctx, loop)) return;
        const s = (try p.lenPlace(source_node)) orelse p.sliceViewed(source_node) orelse return;
        if (kills.movesLen(s)) return;
        for (entry.facts.items) |f| {
            if (f.flag != 0 or f.fact != .zero) continue;
            const c = f.fact.zero;
            const set = p.onlyWrite(loop, c) orelse continue;
            if (!p.isIncrement(set, c) or !oncePerTurn(ir.For.body(loop), set)) continue;
            if (p.usesOf(loop, c) != p.usesOf(set, c)) continue;
            try body.add(p.a, .{ .fits = s }, 0);
            try body.add(p.a, .{ .below = .{ .i = c, .k = 1, .b = .{ .len = s } } }, 0);
        }
    }

    /// An own binding that is a read view of a slice (`?[]T`), as a
    /// chain holds its source (`Parser.lowerIterChain`): its length
    /// changes only when the binding is assigned, since the slice it
    /// views cannot be written while the view lives (Core sentences 5
    /// and 6).
    fn sliceViewed(p: *const Pass, e: Sexp) ?Place {
        if (e != .src) return null;
        const sym = p.ctx.symbolOf(e) orelse return null;
        if (!p.ownBinding(sym)) return null;
        return switch (p.ctx.types.get(p.ctx.symbols.items[sym].ty)) {
            .read_view => |inner| if (p.ctx.types.get(inner) == .slice) .{ .root = sym } else null,
            else => null,
        };
    }

    /// The one node under `node` that writes `c` (`SemContext.writeSiteOf`),
    /// or null when there is none or more than one.
    fn onlyWrite(p: *const Pass, node: Sexp, c: SymbolId) ?Sexp {
        var found: ?Sexp = null;
        var many = false;
        p.writesOf(node, c, &found, &many);
        return if (many) null else found;
    }

    fn writesOf(p: *const Pass, node: Sexp, c: SymbolId, found: *?Sexp, many: *bool) void {
        if (node != .list or many.*) return;
        if (p.ctx.writeSiteOf(node)) |w| if (w.sym == c) {
            if (found.* != null) many.* = true;
            found.* = node;
        };
        for (node.items()) |child| p.writesOf(child, c, found, many);
    }

    /// How many leaves under `node` name `c`.
    fn usesOf(p: *const Pass, node: Sexp, c: SymbolId) usize {
        if (node == .src) return @intFromBool(p.ctx.symbolOf(node) == c);
        if (node != .list) return 0;
        var n: usize = 0;
        for (node.items()) |child| n += p.usesOf(child, c);
        return n;
    }

    /// `c += 1` or `c = c + 1`: a statement that adds 1 to the own `Int`
    /// binding `c`.
    fn isIncrement(p: *const Pass, set: Sexp, c: SymbolId) bool {
        if (!set.isKind(.set) or p.intLocal(ir.Set.target(set)) != c) return false;
        const w = p.ctx.writeSiteOf(set) orelse return false;
        if (w.sym != c) return false;
        const value = ir.Set.value(set);
        return switch (w.kind) {
            .compound => rig.bindingKindOf(ir.Set.op(set)) == .@"+=" and p.intLiteral(value) == 1,
            .assign => if (p.plusConst(value, false)) |pc| pc.i == c and pc.c == 1 else false,
            else => false,
        };
    }

    /// The bound `b` of `lo..b / c`, with a literal `c >= 1` and a bound
    /// `b` (`s.len`, or an `Int` binding when `lo` is a literal): `k <
    /// b / c` gives `k + 1 <= b`, since `b / c <= b` for `b >= 0`, and a
    /// body that runs has `0 <= k < b / c`, so `b >= c > 0` (Rig's `/`
    /// rounds toward zero). Not for `lo..=hi`: `k <= -1 / 2` is `k <= 0`.
    fn quotientBound(p: *Pass, hi: Sexp, lo: Sexp, source_node: Sexp) Error!?Bound {
        if (rig.isInclusive(source_node)) return null;
        if (!hi.isKind(.@"/") or p.ctx.typeOf(hi) != p.ctx.types.int_id) return null;
        const c = p.intLiteral(ir.get(hi, .right)) orelse return null;
        if (c == 0) return null;
        const b = (try p.boundOf(ir.get(hi, .left))) orelse return null;
        if (b == .int and p.intLiteral(lo) == null) return null;
        return b;
    }

    // ------------------------------------------------------------------
    // Flags (docs/internals/INTERNALS.md, "Flags")
    // ------------------------------------------------------------------

    /// Make a flag before statement `stmt` of a block when it would prove
    /// tests the facts held do not: its tests are facts of the bindings
    /// and lengths as `stmt` starts, which emit tests once there into a
    /// flag; the walk then holds them under the flag, and a use they prove
    /// makes the tests they prove only when the flag is false, so a
    /// failing test still fails where it is written, with its own
    /// message. Three shapes (a positive list):
    ///
    /// - a statement unit with two or more indexes `s[i + c]` of one place
    ///   and one binding (a record read from consecutive slots): `0 <= i`
    ///   and `i + cmax + 1 <= s.len`;
    /// - a `while` whose guard bounds `i` by an `Int` binding `n` (`i <
    ///   n`, `i + k <= n`) or by `s.len`, with indexes `s[i + c]` in its
    ///   body: `n + j <= s.len`, for room for every `c`, and `0 <= i`;
    /// - a `for k in lo..n` (not `lo..=n`) with indexes `s[k + c]` in its
    ///   body: `n + cmax <= s.len`, and `0 <= lo`.
    ///
    /// Each test is one no write in the statement (or the loop) ends,
    /// and none the facts held already give.
    fn proposeFlag(p: *Pass, stmt: Sexp, shape: Shape, st: *State) Error!void {
        if (!p.flags_on or st.dead or stmt != .list or stmt.list.id == 0 or stmt.isKind(.labeled)) return;
        var tests: std.ArrayList(FlagFact) = .empty;
        switch (shape) {
            .unit => try p.recordReadTests(stmt, st, &tests),
            .@"while" => try p.whileTests(stmt, ir.While.cond(stmt), ir.While.body(stmt), st, &tests),
            .@"for" => try p.rangeTests(stmt, ir.For.source(stmt), ir.For.body(stmt), st, &tests),
            else => {},
        }
        if (tests.items.len == 0) return;
        const id = stmt.list.id;
        try p.flag_tests.put(p.a, id, tests.items);
        try p.flag_depth.put(p.a, id, p.depth);
        for (tests.items) |f| try st.add(p.a, f, id);
    }

    /// The indexes `s[i + c]` under `e` (not in a closure's body), grouped
    /// by place and binding, with the largest `c` of each.
    const IndexGroup = struct { s: Place, i: SymbolId, uses: u32, cmax: u64 };

    fn collectIndexes(p: *Pass, e: Sexp, out: *std.ArrayList(IndexGroup)) Error!void {
        if (e != .list) return;
        if (e.isKind(.lambda)) return;
        if (e.isKind(.index)) if (try p.lenPlace(ir.Index.object(e))) |s| if (p.indexOf(ir.Index.index(e))) |ix| {
            for (out.items) |*g| {
                if (g.i != ix.i or !std.meta.eql(g.s, s)) continue;
                g.uses += 1;
                g.cmax = @max(g.cmax, ix.c);
                break;
            } else try out.append(p.a, .{ .s = s, .i = ix.i, .uses = 1, .cmax = ix.c });
        };
        for (e.items()) |c| try p.collectIndexes(c, out);
    }

    fn addTest(p: *Pass, tests: *std.ArrayList(FlagFact), f: FlagFact) Error!void {
        for (tests.items) |t| if (std.meta.eql(t, f)) return;
        try tests.append(p.a, f);
    }

    /// The tests for a record read: two or more indexes of one place at
    /// one binding in the unit `stmt`.
    fn recordReadTests(p: *Pass, stmt: Sexp, st: *const State, tests: *std.ArrayList(FlagFact)) Error!void {
        var groups: std.ArrayList(IndexGroup) = .empty;
        try p.collectIndexes(stmt, &groups);
        const k = try p.unitKills(stmt);
        for (groups.items) |g| {
            if (g.uses < 2) continue;
            const room = g.cmax + 1;
            const upper: Fact = .{ .below = .{ .i = g.i, .k = room, .b = .{ .len = g.s } } };
            if (k.ends(upper)) continue;
            if ((st.belowK(g.i, .{ .len = g.s }, 0) orelse 0) < room) try p.addTest(tests, upper);
            if (!st.hasNonneg(g.i, 0)) try p.addTest(tests, .{ .nonneg = g.i });
        }
    }

    /// The tests for a `while` loop: room in a length for the indexes of
    /// the binding its guard bounds, and that binding not negative.
    fn whileTests(p: *Pass, loop: Sexp, cond: Sexp, body: Sexp, st: *const State, tests: *std.ArrayList(FlagFact)) Error!void {
        const kills = try p.killsOf(loop);
        // What the guard's operands bound, on their true edges.
        var guard: State = .{};
        const Ops = struct {
            p: *Pass,
            out: *State,
            pub fn part(self: @This(), part_node: Sexp) Error!void {
                if (part_node.isKind(.as_match)) return;
                try rig.eachGuardOperand(part_node, self, @This().operand);
            }
            fn operand(self: @This(), g: Sexp) Error!void {
                try self.p.genGuard(g, self.out);
            }
        };
        try rig.eachGuardPart(cond, Ops{ .p = p, .out = &guard });
        var groups: std.ArrayList(IndexGroup) = .empty;
        try p.collectIndexes(body, &groups);
        for (groups.items) |g| {
            if (kills.movesLen(g.s)) continue;
            const room = g.cmax + 1;
            var bounded = false;
            for (guard.facts.items) |e| if (e.fact == .below and e.fact.below.i == g.i) {
                const gb = e.fact.below;
                switch (gb.b) {
                    .len => |s| if (std.meta.eql(s, g.s) and gb.k >= room) {
                        bounded = true;
                    },
                    .int => |n| {
                        // `i + gk <= n` and `n + j <= s.len`: `i + gk + j <= s.len`.
                        const j = room -| gb.k;
                        const t: Fact = .{ .below = .{ .i = n, .k = j, .b = .{ .len = g.s } } };
                        if (kills.ends(t)) continue;
                        bounded = true;
                        const have = st.belowK(n, .{ .len = g.s }, 0);
                        if (have == null or have.? < j) try p.addTest(tests, t);
                    },
                }
            };
            if (!bounded) continue;
            // `0 <= i` as the loop starts, kept by writes that add.
            if (!st.hasNonneg(g.i, 0) and !kills.ends(.{ .nonneg = g.i })) try p.addTest(tests, .{ .nonneg = g.i });
        }
    }

    /// The tests for `for k in lo..n`: room in a length for the indexes of
    /// `k`, and `lo` not negative.
    fn rangeTests(p: *Pass, loop: Sexp, source_node: Sexp, body: Sexp, st: *const State, tests: *std.ArrayList(FlagFact)) Error!void {
        if (!source_node.isKind(.@"..") or rig.isInclusive(source_node)) return;
        const k = p.intLocal(ir.For.@"var"(loop)) orelse return;
        const kills = try p.killsOf(loop);
        const lo = ir.get(source_node, .left);
        const n = p.intLocal(ir.get(source_node, .right));
        var groups: std.ArrayList(IndexGroup) = .empty;
        try p.collectIndexes(body, &groups);
        for (groups.items) |g| {
            if (g.i != k) continue;
            var any = false;
            // `k + 1 <= n` and `n + cmax <= s.len`.
            if (n) |nn| {
                const t: Fact = .{ .below = .{ .i = nn, .k = g.cmax, .b = .{ .len = g.s } } };
                if (!kills.ends(t) and !kills.ends(.{ .below = .{ .i = k, .k = 1, .b = .{ .int = nn } } })) {
                    any = true;
                    const have = st.belowK(nn, .{ .len = g.s }, 0);
                    if (have == null or have.? < g.cmax) try p.addTest(tests, t);
                }
            } else if (try p.lenOf(ir.get(source_node, .right))) |s| {
                // `k + 1 <= s.len` already: room for `c = 0` only.
                any = std.meta.eql(s, g.s);
            }
            if (!any) continue;
            if (p.intLocal(lo)) |j| if (!st.hasNonneg(j, 0) and !kills.ends(.{ .nonneg = j })) try p.addTest(tests, .{ .nonneg = j });
        }
    }

    /// A statement `match`: the selection unit (its subject, patterns, and
    /// guards), then each arm from the selection's end. A subject the
    /// match reads again after picking an arm (`lower.matchRereads`)
    /// proves nothing.
    fn walkMatch(p: *Pass, node: Sexp, arms: []const RegionId, st: *State) Error!void {
        var sel = try st.clone(p.a);
        try p.walkSelection(node, &sel);
        for (arms) |arm| {
            var a = try sel.clone(p.a);
            // An arm's body: the branch its guard picks, or its region.
            const steps = p.region(arm).steps.items;
            try p.walkBranch(switch (steps[steps.len - 1]) {
                .@"if" => |c| c.then,
                .region => |r| r,
                else => unreachable,
            }, &a);
        }
        applyKills(st, &(try p.killsOf(node)));
        st.dead = false;
    }
};

/// Whether statement `set` is `e`, or a statement of `e` reached only
/// through blocks, the branches of an `if`, and the arm bodies of a
/// `match` (a positive list): each runs at most once each time `e` does.
/// A loop, a closure's body, and a `defer`'s are not on it.
fn oncePerTurn(e: Sexp, set: Sexp) bool {
    if (e != .list or set != .list or set.list.id == 0) return false;
    if (e.list.id == set.list.id) return true;
    switch (e.kind() orelse return false) {
        .block => for (ir.Block.stmts(e)) |s| if (oncePerTurn(s, set)) return true,
        .@"if" => return oncePerTurn(ir.If.then(e), set) or oncePerTurn(ir.If.@"else"(e), set),
        .match => for (ir.Match.arms(e)) |arm| if (oncePerTurn(ir.Arm.body(arm), set)) return true,
        else => {},
    }
    return false;
}

/// Whether the store `set` writes into an element of the binding `sym`
/// (`v[j] = x`, `v[j].f = x`): the step of its target next to the binding
/// is an index, so the store changes no length the binding holds.
fn storesElement(set: Sexp, sym: SymbolId, ctx: *const SemContext) bool {
    if (!set.isKind(.set)) return false;
    var t = ir.Set.target(set);
    var element = false;
    while (true) {
        if (t.isKind(.index)) {
            if (ir.Index.index(t).isKind(.@"..")) return false;
            element = true;
            t = ir.Index.object(t);
        } else if (t.isKind(.member)) {
            element = false;
            t = ir.Member.object(t);
        } else break;
    }
    return element and t == .src and ctx.symbolOf(t) == sym;
}

/// Record what each function of a module the ownership checker accepted
/// bounds of its result (`SemContext.result_bounds`), and the tests each
/// node is known to pass (`SemContext.provenOf`).
pub fn check(ctx: *SemContext, root: Sexp) Error!void {
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();
    var sums: Summaries = .{ .ctx = ctx, .a = arena.allocator() };
    try sums.all(root);
    const ends = try EndsFinder.find(ctx, arena.allocator(), root);
    var p: Pass = .{ .ctx = ctx, .a = arena.allocator(), .fns = &sums.fns, .ends = ends };
    try rig.eachBody(root, &p, Pass.walkBody);
    var it = p.proven.iterator();
    while (it.next()) |e| if (e.value_ptr.any()) try ctx.putIn(.proofs, .proven, e.key_ptr.*, e.value_ptr.*);
    // Each flag a test rests on, with its tests as emit writes them.
    const keep = ctx.arena.allocator();
    var cond = p.proven_if.iterator();
    while (cond.next()) |e| {
        if (!e.value_ptr.tests.any()) continue;
        try ctx.putIn(.proofs, .proven_if, e.key_ptr.*, e.value_ptr.*);
        const flag = e.value_ptr.flag;
        if (ctx.flags.contains(flag)) continue;
        const facts = p.flag_tests.get(flag).?;
        const out = try keep.alloc(sema.FlagTest, facts.len);
        for (facts, out) |f, *t| t.* = switch (f) {
            .nonneg => |i| .{ .nonneg = i },
            .below => |b| .{ .below = .{ .i = b.i, .k = b.k, .s = .{
                .root = b.b.len.root,
                .fields = if (b.b.len.path == 0) &.{} else try keep.dupe([]const u8, p.path_fields.items[b.b.len.path - 1]),
            } } },
            else => unreachable,
        };
        try ctx.putIn(.proofs, .flags, flag, out);
    }
}

// ---------------------------------------------------------------------------
// What a function bounds of its result
// ---------------------------------------------------------------------------

/// An integer literal written in decimal, hex, octal, or binary.
fn literalOf(ctx: *const SemContext, e: Sexp) ?u64 {
    if (e != .src) return null;
    const text = sema.identAt(ctx.source, e) orelse return null;
    if (text.len == 0 or !std.ascii.isDigit(text[0])) return null;
    return std.fmt.parseInt(u64, text, 0) catch null;
}

/// A function a call names: where its name is declared, in the module
/// that declares it.
const Callee = struct { ctx: *const SemContext, pos: u32 };

/// The function `call` calls, when it names one: `f(...)` of a function
/// of this module, or `m.f(...)` of a module `m`; not a closure, a
/// method, an extern, a generic instance, or a proxy of another module's
/// declaration.
fn calledFn(ctx: *const SemContext, call: Sexp) ?Callee {
    if (!call.isKind(.call)) return null;
    const callee = ir.Call.callee(call);
    if (ctx.instanceOf(callee) != null) return null;
    if (callee == .src) {
        const id = ctx.symbolOf(callee) orelse return null;
        const s = ctx.symbols.items[id];
        if (s.kind != .function) return null;
        return .{ .ctx = ctx, .pos = s.decl_pos };
    }
    if (!callee.isKind(.member)) return null;
    const f = ctx.foreignMember(ctx.symbolOf(ir.Member.object(callee)) orelse return null, sema.identAt(ctx.source, ir.Member.name(callee)) orelse return null) orelse return null;
    const s = f.ctx.symbols.items[f.id];
    if (s.kind != .function) return null;
    return .{ .ctx = f.ctx, .pos = s.decl_pos };
}

/// What the function `call` calls bounds of its result, once its module's
/// bounds are found (`Summaries`); null when it bounds nothing.
fn resultBoundOf(ctx: *const SemContext, call: Sexp) ?sema.ResultBound {
    const f = calledFn(ctx, call) orelse return null;
    f.ctx.readLate(.result_bounds);
    return f.ctx.result_bounds.get(f.pos);
}

/// Whether `call` constructs a value of the object type `ty`: `T(...)` or
/// `m.T(...)` of an object that is no generic instance.
fn constructs(ctx: *const SemContext, call: Sexp, ty: sema.TypeId) bool {
    if (!call.isKind(.call) or ctx.typeOf(call) != ty) return false;
    const callee = ir.Call.callee(call);
    if (ctx.instanceOf(callee) != null) return false;
    if (callee == .src) {
        const id = ctx.symbolOf(callee) orelse return false;
        return ctx.symbols.items[id].kind == .nominal_type;
    }
    if (!callee.isKind(.member)) return false;
    const s = lowering.moduleMemberSym(ctx, callee) orelse return false;
    return s.kind == .nominal_type;
}

/// What each function of a module bounds of its result, from its return
/// values (docs/internals/INTERNALS.md, "Proven checks"). Each value a function can
/// return (every `return`'s, and the body's tail unless it is a
/// `return`) is, for an `Int` result, a literal or a call of a function
/// that bounds its result, and for an object result, a constructor that
/// gives the field a literal, or a call of a function that bounds that
/// field. Anything else bounds nothing, and so does a function on a cycle
/// of calls, which reaches itself before its bound is known.
const Summaries = struct {
    ctx: *SemContext,
    a: std.mem.Allocator,
    /// Each function of the module, by where its name is declared.
    fns: std.AutoHashMapUnmanaged(u32, Sexp) = .empty,
    /// The functions whose bound is being found, or was.
    seen: std.AutoHashMapUnmanaged(u32, void) = .empty,

    fn all(s: *Summaries, root: Sexp) Error!void {
        for (ir.Module.decls(root)) |decl| {
            const d = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
            if (!d.isKind(.fun) or rig.isCtFun(d)) continue;
            try s.fns.put(s.a, s.ctx.startOf(ir.get(d, .name)), d);
        }
        var it = s.fns.keyIterator();
        while (it.next()) |pos| try s.visit(pos.*);
    }

    /// A function whose bound `visit` finds once the bounds of the
    /// functions it returns calls of (`callees`, from `next` on) are found.
    const Pending = struct { pos: u32, callees: []const u32, next: usize = 0 };

    /// Finds the bound of the function at `start`, and first those of the
    /// functions of this module it returns calls of, deepest first. The
    /// walk keeps a stack of its own, as long as the program's chain of
    /// calls, rather than recursing once a call. A function is seen when
    /// the walk reaches it, so one reached again on a cycle of calls,
    /// before its bound is found, bounds nothing there.
    fn visit(s: *Summaries, start: u32) Error!void {
        if ((try s.seen.getOrPut(s.a, start)).found_existing) return;
        var stack: std.ArrayList(Pending) = .empty;
        try stack.append(s.a, .{ .pos = start, .callees = try s.callees(start) });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            if (top.next < top.callees.len) {
                const pos = top.callees[top.next];
                top.next += 1;
                if ((try s.seen.getOrPut(s.a, pos)).found_existing) continue;
                try stack.append(s.a, .{ .pos = pos, .callees = try s.callees(pos) });
                continue;
            }
            const pos = top.pos;
            _ = stack.pop();
            const b = (try s.summarize(s.fns.get(pos).?, pos)) orelse continue;
            try s.ctx.putIn(.proofs, .result_bounds, pos, b);
        }
    }

    /// The functions of this module whose calls the function at `pos`
    /// returns, whose bounds its own is found from.
    fn callees(s: *Summaries, pos: u32) Error![]const u32 {
        const values = (try s.valuesOf(s.fns.get(pos).?)) orelse return &.{};
        var out: std.ArrayList(u32) = .empty;
        for (values) |v| {
            const f = calledFn(s.ctx, v) orelse continue;
            if (f.ctx == s.ctx and s.fns.contains(f.pos)) try out.append(s.a, f.pos);
        }
        return out.items;
    }

    /// Each value the function `node` can return: every `return`'s, and
    /// its body's tail unless that is a `return`. Null when one returns
    /// no value.
    fn valuesOf(s: *Summaries, node: Sexp) Error!?[]const Sexp {
        const body = ir.get(node, .body);
        if (body == .nil) return null;
        var values: std.ArrayList(Sexp) = .empty;
        if (!try s.returns(body, &values)) return null;
        const tail = sema.tailOf(body);
        if (tail == .nil) return null;
        if (!tail.isKind(.@"return")) try values.append(s.a, tail);
        return values.items;
    }

    fn summarize(s: *Summaries, node: Sexp, pos: u32) Error!?sema.ResultBound {
        const ctx = s.ctx;
        if (sema.tparamsOf(node) != .nil) return null;
        const name = sema.identAt(ctx.source, ir.get(node, .name)) orelse return null;
        const id = ctx.lookupInScopeOnly(sema.module_scope, name) orelse return null;
        const sym = ctx.symbols.items[id];
        if (sym.kind != .function or sym.decl_pos != pos) return null;
        const fty = switch (ctx.types.get(sym.ty)) {
            .function => |f| f,
            else => return null,
        };
        const ret = fty.returns;
        const values = (try s.valuesOf(node)) orelse return null;
        if (ret == ctx.types.int_id) {
            var hi: u64 = 0;
            for (values) |v| hi = @max(hi, (try s.wholeOf(v)) orelse return null);
            return .{ .whole = hi };
        }
        switch (ctx.types.get(ret)) {
            .nominal => |r| if (!ctx.owns(r)) return null,
            else => return null,
        }
        // The fields some value gives a bound, each kept when every value
        // bounds it.
        var names: std.ArrayList([]const u8) = .empty;
        for (values) |v| {
            if (constructs(ctx, v, ret)) {
                for (ir.Call.args(v)) |arg| if (arg.isKind(.kwarg)) {
                    const n = sema.identAt(ctx.source, ir.Kwarg.name(arg)) orelse continue;
                    if (!contains(names.items, n)) try names.append(s.a, n);
                };
            } else if (resultBoundOf(s.ctx, v)) |b| for (b.fields) |f| {
                if (!contains(names.items, f.name)) try names.append(s.a, f.name);
            };
        }
        var fields: std.ArrayList(sema.FieldBound) = .empty;
        next: for (names.items) |n| {
            var hi: u64 = 0;
            for (values) |v| hi = @max(hi, (try s.fieldOf(v, ret, n)) orelse continue :next);
            try fields.append(s.a, .{ .name = try ctx.arena.allocator().dupe(u8, n), .hi = hi });
        }
        if (fields.items.len == 0) return null;
        return .{ .fields = try ctx.arena.allocator().dupe(sema.FieldBound, fields.items) };
    }

    /// The value of every `return` in `e`, but those of the functions and
    /// closures declared in it; false when one returns no value.
    fn returns(s: *Summaries, e: Sexp, out: *std.ArrayList(Sexp)) Error!bool {
        if (e != .list) return true;
        switch (e.kind() orelse .set) {
            .lambda, .fun, .sub => return true,
            .@"return" => {
                const v = ir.Return.value(e);
                if (v == .nil) return false;
                try out.append(s.a, v);
            },
            else => {},
        }
        for (e.items()) |c| if (!try s.returns(c, out)) return false;
        return true;
    }

    /// The bound of an `Int` value: a literal, or a call of a function
    /// that bounds its result.
    fn wholeOf(s: *Summaries, v: Sexp) Error!?u64 {
        if (literalOf(s.ctx, v)) |c| return if (c <= max_k) c else null;
        const b = resultBoundOf(s.ctx, v) orelse return null;
        return b.whole;
    }

    /// The bound of field `name` of an object value of type `ty`: a
    /// constructor that gives it a literal, or a call of a function that
    /// bounds it.
    fn fieldOf(s: *Summaries, v: Sexp, ty: sema.TypeId, name: []const u8) Error!?u64 {
        if (constructs(s.ctx, v, ty)) {
            for (ir.Call.args(v)) |arg| if (arg.isKind(.kwarg)) {
                const n = sema.identAt(s.ctx.source, ir.Kwarg.name(arg)) orelse continue;
                if (!std.mem.eql(u8, n, name)) continue;
                const c = literalOf(s.ctx, ir.Kwarg.value(arg)) orelse return null;
                return if (c <= max_k) c else null;
            };
            return null;
        }
        if (s.ctx.typeOf(v) != ty) return null;
        const b = resultBoundOf(s.ctx, v) orelse return null;
        return b.field(name);
    }
};

// ---------------------------------------------------------------------------
// Text fields whose ends a List field records (0.7.1 item 17b)
// ---------------------------------------------------------------------------

/// An object type of this module with a `String` field `text` that only
/// ever grows by whole texts, and a `List[U32]` or `List[Int]` field
/// `ends` that only ever gets `U32(x.text.len)` (or `x.text.len`) of the
/// same object pushed: each element is then a rune boundary of `text`,
/// whatever was appended since, and so is a binding read from one, until
/// the object's binding is written (`Rune.s` names that binding).
///
/// It holds of every value of the type when every write of either field,
/// anywhere in the module, is one of a positive list, each read from the
/// type checker's record of every write's path (`Facts.field_writes`,
/// `Checker.requireAccess`):
///
/// - `text`: `!x.text.append(t)` of text `t`, `!x.text.reserve(n)`, and
///   `x.text = String(x.text)`;
/// - `ends`: `!x.ends.push(U32(x.text.len))` (`x.text.len` for a
///   `List[Int]`), `!x.ends.reserve(n)`, `!x.ends.clear()`, `x.ends =
///   +x.ends`, and `x.ends = List()`;
///
/// where `x` is one binding. No constructor names either field, the
/// `ends` field's default is `List()`, and neither is `pub` to write, so
/// no other module writes them or makes a value with them given. A write
/// whose object's type is not known kills every field of its name. Text
/// of bytes that are not UTF-8, made in `raw`, read by std I/O
/// (`file.read`, `os.args`, unchecked until 0.8), or embedded
/// (`$embed`), is outside this, as for every other boundary the pass
/// proves (a debug build asserts it, `rig.rawTextPanic`).
const EndsPair = struct {
    /// The object's type: its symbol in this module.
    ty: SymbolId,
    text: []const u8,
    ends: []const u8,
};

const EndsFinder = struct {
    ctx: *SemContext,
    a: std.mem.Allocator,
    cands: std.ArrayList(Cand) = .empty,

    const Cand = struct {
        ty: SymbolId,
        name: []const u8,
        kind: enum { text, ends },
        /// A `List[Int]` ends field, whose pushes are `x.text.len`.
        int_elems: bool = false,
        /// The text field every push of an ends field reads the length of.
        pushes: ?[]const u8 = null,
        bad: bool = false,
    };

    const Frame = struct { node: Sexp, up: [3]Sexp };

    /// The pairs of module `root` (`EndsPair`).
    fn find(ctx: *SemContext, a: std.mem.Allocator, root: Sexp) Error![]const EndsPair {
        var f: EndsFinder = .{ .ctx = ctx, .a = a };
        // Writes were recorded only where an object may have the shape.
        if (!ctx.ends_fields) return &.{};
        for (ir.Module.decls(root)) |decl| {
            const d = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
            if (!d.isKind(.@"struct") and !d.isKind(.generic_struct)) continue;
            const name = ir.get(d, .name);
            const ty = ctx.symbolOf(name) orelse continue;
            try f.candidates(ty);
        }
        // A type needs a field of each kind; most have none, and then the
        // module is not walked.
        var kept: usize = 0;
        for (f.cands.items) |c| {
            const other = for (f.cands.items) |d| {
                if (d.ty == c.ty and d.kind != c.kind) break true;
            } else false;
            if (!other) continue;
            f.cands.items[kept] = c;
            kept += 1;
        }
        f.cands.shrinkRetainingCapacity(kept);
        if (f.cands.items.len == 0) return &.{};
        try f.walk(root);

        var out: std.ArrayList(EndsPair) = .empty;
        for (f.cands.items) |e| {
            if (e.kind != .ends or e.bad) continue;
            const text = e.pushes orelse continue;
            for (f.cands.items) |t| if (t.kind == .text and !t.bad and t.ty == e.ty and std.mem.eql(u8, t.name, text)) {
                try out.append(a, .{ .ty = e.ty, .text = t.name, .ends = e.name });
            };
        }
        // One text field a type: a boundary fact names the object, not
        // which of its texts.
        var n: usize = 0;
        for (out.items) |x| {
            const one = for (out.items) |y| {
                if (y.ty == x.ty and !std.mem.eql(u8, y.text, x.text)) break false;
            } else true;
            if (!one) continue;
            out.items[n] = x;
            n += 1;
        }
        return out.items[0..n];
    }

    /// The fields of object type `ty` a pair may have: a `String`, and a
    /// `List[U32]` or `List[Int]` whose default is `List()`; neither `pub`
    /// to write.
    fn candidates(f: *EndsFinder, ty: SymbolId) Error!void {
        const fields = f.ctx.symbols.items[ty].fields orelse return;
        for (fields) |fd| {
            if (fd.is_method or fd.is_variant or fd.is_constant or fd.is_drop_method) continue;
            if (fd.is_pub and !fd.read_only) continue;
            switch (f.ctx.types.get(fd.ty)) {
                .string => try f.cands.append(f.a, .{ .ty = ty, .name = fd.name, .kind = .text }),
                .parameterized_nominal => |pn| {
                    if (pn.sym != f.ctx.builtins.list or pn.args.len != 1) continue;
                    const int_elems = pn.args[0] == f.ctx.types.int_id;
                    const u32_elems = switch (f.ctx.types.get(pn.args[0])) {
                        .int => |info| info.width() == 32 and !info.signed,
                        else => false,
                    };
                    if (!int_elems and !u32_elems) continue;
                    const d = fd.default orelse continue;
                    if (!emptyList(f.ctx, d)) continue;
                    try f.cands.append(f.a, .{ .ty = ty, .name = fd.name, .kind = .ends, .int_elems = int_elems });
                },
                else => {},
            }
        }
    }

    /// Every node of the module, with the three above it: each write of a
    /// candidate field, and each call that names one.
    fn walk(f: *EndsFinder, root: Sexp) Error!void {
        var stack: std.ArrayList(Frame) = .empty;
        try stack.append(f.a, .{ .node = root, .up = .{ .nil, .nil, .nil } });
        while (stack.pop()) |fr| {
            const n = fr.node;
            if (n != .list) continue;
            if (n.isKind(.member)) try f.member(n, fr.up);
            if (n.isKind(.call)) try f.callNames(n);
            for (n.list.items()) |c| try stack.append(f.a, .{ .node = c, .up = .{ n, fr.up[0], fr.up[1] } });
        }
    }

    /// The object type a binding or value `x` holds or views, when it is an
    /// object of this module: its symbol.
    fn objType(ctx: *const SemContext, x: Sexp) ?SymbolId {
        var ty = ctx.typeOf(x) orelse return null;
        while (true) switch (ctx.types.get(ty)) {
            .read_view, .write_view => |inner| ty = inner,
            else => break,
        };
        return switch (ctx.types.get(ty)) {
            .nominal => |r| if (r.module_id == ctx.module_id) r.sym else null,
            .parameterized_nominal => |pn| if (pn.sym.module_id == ctx.module_id) pn.sym.sym else null,
            else => null,
        };
    }

    /// A member `x.name` a write reaches through: every candidate it may
    /// be is bad unless the write is one of the positive list.
    fn member(f: *EndsFinder, m: Sexp, up: [3]Sexp) Error!void {
        if (!f.ctx.isFieldWrite(m)) return;
        const name = sema.identAt(f.ctx.source, ir.Member.name(m)) orelse return;
        const ty = objType(f.ctx, ir.Member.object(m));
        for (f.cands.items) |*c| {
            if (!std.mem.eql(u8, c.name, name)) continue;
            if (ty) |t| if (t != c.ty) continue;
            if (ty == null or !try f.allowed(c, m, up)) c.bad = true;
        }
    }

    fn allowed(f: *EndsFinder, c: *Cand, m: Sexp, up: [3]Sexp) Error!bool {
        const ctx = f.ctx;
        const x = ir.Member.object(m);
        if (x != .src) return false;
        const xs = ctx.symbolOf(x) orelse return false;
        // `!x.f.method(args)`.
        if (up[0].isKind(.write) and sameNode(ir.Write.operand(up[0]), m) and up[1].isKind(.member) and sameNode(ir.Member.object(up[1]), up[0]) and up[2].isKind(.call) and sameNode(ir.Call.callee(up[2]), up[1])) {
            const method = sema.identAt(ctx.source, ir.Member.name(up[1])) orelse return false;
            const args = ir.Call.args(up[2]);
            if (std.mem.eql(u8, method, "reserve")) return true;
            switch (c.kind) {
                .text => return std.mem.eql(u8, method, "append") and args.len == 1 and isText(ctx, args[0]),
                .ends => {
                    if (std.mem.eql(u8, method, "clear")) return true;
                    if (!std.mem.eql(u8, method, "push") or args.len != 1) return false;
                    const text = pushedLen(ctx, args[0], xs, c.int_elems) orelse return false;
                    if (c.pushes) |prev| if (!std.mem.eql(u8, prev, text)) return false;
                    c.pushes = text;
                    return true;
                },
            }
        }
        // `x.f = value`.
        if (up[0].isKind(.set) and sameNode(ir.Set.target(up[0]), m) and rig.bindingKindOf(ir.Set.op(up[0])) == .default) {
            const v = ir.Set.value(up[0]);
            switch (c.kind) {
                // `x.text = String(x.text)`
                .text => {
                    if (!v.isKind(.call) or ctx.typeOf(v) != ctx.typeOf(m)) return false;
                    const args = ir.Call.args(v);
                    const callee = ir.Call.callee(v);
                    if (!conversion(ctx, callee, "String")) return false;
                    return args.len == 1 and fieldOfBinding(ctx, args[0], xs, c.name);
                },
                // `x.ends = +x.ends` or `x.ends = List()`
                .ends => {
                    if (v.isKind(.clone)) return fieldOfBinding(ctx, ir.Clone.operand(v), xs, c.name);
                    return emptyList(ctx, v);
                },
            }
        }
        return false;
    }

    /// A call that names a candidate field by keyword: a constructor of
    /// its type makes the candidate bad, as does one of a type not known.
    fn callNames(f: *EndsFinder, call: Sexp) Error!void {
        for (ir.Call.args(call)) |arg| {
            if (!arg.isKind(.kwarg)) continue;
            const name = sema.identAt(f.ctx.source, ir.Kwarg.name(arg)) orelse continue;
            const ty = objType(f.ctx, call);
            for (f.cands.items) |*c| {
                if (!std.mem.eql(u8, c.name, name)) continue;
                if (ty) |t| if (t != c.ty) continue;
                c.bad = true;
            }
        }
    }

    /// `U32(x.text.len)` (`x.text.len` for a `List[Int]`), of binding
    /// `xs`: the text field's name.
    fn pushedLen(ctx: *const SemContext, arg: Sexp, xs: SymbolId, int_elems: bool) ?[]const u8 {
        var len = arg;
        if (!int_elems) {
            if (!arg.isKind(.call)) return null;
            const callee = ir.Call.callee(arg);
            if (!conversion(ctx, callee, "U32")) return null;
            const args = ir.Call.args(arg);
            if (args.len != 1) return null;
            len = args[0];
        }
        if (!len.isKind(.member) or ctx.typeOf(len) != ctx.types.int_id) return null;
        if (!std.mem.eql(u8, sema.identAt(ctx.source, ir.Member.name(len)) orelse "", "len")) return null;
        const field = ir.Member.object(len);
        if (!field.isKind(.member)) return null;
        const obj = ir.Member.object(field);
        if (obj != .src or ctx.symbolOf(obj) != xs) return null;
        if (ctx.types.get(ctx.typeOf(field) orelse return null) != .string) return null;
        return sema.identAt(ctx.source, ir.Member.name(field));
    }
};

/// The same list node.
fn sameNode(x: Sexp, y: Sexp) bool {
    return x == .list and y == .list and x.list.id == y.list.id;
}

/// `x.name` of binding `xs`.
fn fieldOfBinding(ctx: *const SemContext, e: Sexp, xs: SymbolId, name: []const u8) bool {
    if (!e.isKind(.member)) return false;
    const obj = ir.Member.object(e);
    if (obj != .src or ctx.symbolOf(obj) != xs) return false;
    return std.mem.eql(u8, sema.identAt(ctx.source, ir.Member.name(e)) orelse "", name);
}

/// `List()`: an empty List.
fn emptyList(ctx: *const SemContext, e: Sexp) bool {
    if (!e.isKind(.call) or ir.Call.args(e).len != 0) return false;
    return conversion(ctx, ir.Call.callee(e), "List");
}

/// `callee` names the built-in type `name`, as a conversion or a maker
/// calls it: no symbol of the program's (a function may be named `U32`
/// or `Int`).
fn conversion(ctx: *const SemContext, callee: Sexp, name: []const u8) bool {
    if (callee != .src) return false;
    if (ctx.symbolOf(callee)) |id| if (id >= ctx.builtin_end) return false;
    return std.mem.eql(u8, sema.identAt(ctx.source, callee) orelse "", name);
}

/// A text value: a `String`, a `?String`, or a `Static`.
fn isText(ctx: *const SemContext, e: Sexp) bool {
    var ty = ctx.typeOf(e) orelse return false;
    while (true) switch (ctx.types.get(ty)) {
        .read_view, .write_view => |inner| ty = inner,
        else => break,
    };
    return switch (ctx.types.get(ty)) {
        .string, .string_view, .static => true,
        else => false,
    };
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// `rig check --facts=proofs`: each node with a test known to pass, one
/// per line in source order, as `L:C KIND TESTS`: `index`, `read`,
/// `write`, `+`, or `+=`, then which of `lower`, `upper`, and
/// `no_overflow` are proven.
pub fn writeDump(ctx: *const SemContext, a: std.mem.Allocator, root: Sexp, w: *std.Io.Writer) !void {
    const Line = struct {
        start: u32,
        text: []const u8,

        fn lessThan(_: void, x: @This(), y: @This()) bool {
            if (x.start != y.start) return x.start < y.start;
            return std.mem.order(u8, x.text, y.text) == .lt;
        }
    };
    var out: std.ArrayList(Line) = .empty;
    var lines: diag.Lines = .{ .source = ctx.source };
    var stack: std.ArrayList(Sexp) = .empty;
    try stack.append(a, root);
    while (stack.pop()) |n| {
        if (n != .list) continue;
        try stack.appendSlice(a, n.list.items());
        const always = ctx.provenOf(n);
        const cond: ?sema.ProvenIf = ctx.provenIfOf(n);
        if (!always.any() and cond == null) continue;
        // A slice of text: its ends that are rune boundaries.
        const slice = n.isKind(.index) and ir.Index.index(n).isKind(.@"..");
        const kind: []const u8 = switch (n.kind() orelse continue) {
            .index => if (slice) "slice" else "index",
            .@"+" => "+",
            .set => "+=",
            .member => sema.identAt(ctx.source, ir.Member.name(n)) orelse "member",
            else => @tagName(n.kind().?),
        };
        const span = if (ctx.parser) |pr| pr.base.span(n) else rig.leafSpan(ctx.source, n);
        // A directory module's position is in one of its files, named.
        const file: diag.File = .{ .source = ctx.source, .path = "", .parts = ctx.parts };
        const in = file.locate(span.start);
        const lc = if (ctx.parts.len == 0) lines.at(span.start) else diag.lineCol(in.text, span.start - in.start);
        // The tests of every path, then (`ok`) those a flag proves.
        for ([2]?Proven{ if (always.any()) always else null, if (cond) |c| c.tests else null }, [2][]const u8{ "", " ok" }) |tests, how| {
            const p = tests orelse continue;
            var text: std.Io.Writer.Allocating = .init(a);
            const t = &text.writer;
            if (ctx.parts.len != 0) try t.print("{s}:", .{in.path});
            try t.print("{d}:{d}{s} {s}", .{ lc.line, lc.col, how, kind });
            if (p.lower) try t.writeAll(if (slice) " start" else " lower");
            if (p.upper) try t.writeAll(if (slice) " end" else " upper");
            if (p.no_overflow) try t.writeAll(" no_overflow");
            try out.append(a, .{ .start = span.start, .text = text.written() });
        }
    }
    try stable.sort(Line, a, out.items, {}, Line.lessThan);
    for (out.items) |l| try w.print("{s}\n", .{l.text});
}


// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const ownership = @import("ownership.zig");

/// The `--facts=proofs` dump of a one-module program the checkers accept.
fn dumpOf(source: []const u8) ![]u8 {
    const a = std.testing.allocator;
    var p = parser.Parser.init(a, source);
    defer p.deinit();
    const tree = try p.parseProgram();
    var ctx = try sema.check(a, source, tree, .{ .parser = &p, .is_root = true });
    defer ctx.deinit();
    var own = try ownership.Checker.init(a, source, &ctx);
    defer own.deinit();
    try own.check(tree);
    if (ctx.hasErrors() or own.diagnostics.items.len > 0) {
        for (ctx.diagnostics.items) |d| std.debug.print("sema: {s}\n", .{d.message});
        for (own.diagnostics.items) |d| std.debug.print("ownership: {s}\n", .{d.message});
        return error.TestUnexpectedResult;
    }
    try check(&ctx, tree);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try writeDump(&ctx, arena.allocator(), tree, &out.writer);
    return a.dupe(u8, out.written());
}

fn expectDump(source: []const u8, expected: []const u8) !void {
    const got = try dumpOf(source);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

test "G1: each guard shape, either way round, on its true edge" {
    // `i < b` and `b > i`: room for one element.
    try expectDump(
        \\fun f(s: ?String, i: Int) -> U8
        \\  if i < s.len
        \\    return s[i]
        \\  if s.len > i
        \\    return s[i]
        \\  0
        \\
    ,
        \\3:12 index upper
        \\5:12 index upper
        \\
    );
    // `i <= b`: no room, so no element, but `i + 1` fits under a length.
    try expectDump(
        \\fun f(s: ?String, i: Int) -> Int
        \\  if i <= s.len
        \\    print(s[i])
        \\    return i + 1
        \\  0
        \\
    ,
        \\4:12 + no_overflow
        \\
    );
    // `i + k < b`, `k + i <= b`, `b >= i + k`: room for `k + 1`, `k`, `k`.
    try expectDump(
        \\fun f(s: ?String, i: Int) -> U32
        \\  if i + 3 < s.len
        \\    return s.read[U32, .little](i)
        \\  if 4 + i <= s.len
        \\    return s.read[U32, .little](i)
        \\  if s.len >= i + 4
        \\    return s.read[U32, .little](i)
        \\  if i + 3 <= s.len
        \\    return s.read[U32, .little](i)
        \\  0
        \\
    ,
        \\3:12 read upper
        \\5:12 read upper
        \\7:12 read upper
        \\
    );
    // `0 <= i`, `i >= 0`, `0 < i`, `i > 0`: the sign.
    try expectDump(
        \\fun f(s: ?String, i: Int) -> U8
        \\  if 0 <= i
        \\    print(s[i])
        \\  if i >= 0
        \\    print(s[i])
        \\  if 0 < i
        \\    print(s[i])
        \\  if i > 0
        \\    print(s[i])
        \\  0
        \\
    ,
        \\3:11 index lower
        \\5:11 index lower
        \\7:11 index lower
        \\9:11 index lower
        \\
    );
    // An `Int` bound proves an add, not an index.
    try expectDump(
        \\fun f(s: ?String, i: Int, n: Int) -> Int
        \\  if i < n
        \\    print(s[i])
        \\    return i + 1
        \\  0
        \\
    ,
        \\4:12 + no_overflow
        \\
    );
}

test "G1: a near miss proves nothing" {
    try expectDump(
        \\obj C
        \\  i: Int
        \\
        \\fun f(s: ?String, i: Int, u: U64, c: ?C) -> Int
        \\  if i - 1 < s.len
        \\    print(s[i])
        \\  if i < s.len + 0
        \\    print(s[i])
        \\  if i * 1 < s.len
        \\    print(s[i])
        \\  if i +% 1 <= s.len
        \\    print(s[i])
        \\  if not (i >= s.len)
        \\    print(s[i])
        \\  if i < s.len or i < 2
        \\    print(s[i])
        \\  if u < 3
        \\    print(s[u])
        \\  if c.i < s.len
        \\    print(s[c.i])
        \\  g = |+i, ?s| s[i] if i < s.len else 0
        \\  print(g())
        \\  0
        \\
    ,
        \\
    );
}

test "G2 and G3: a check that ran, and a non-negative assignment" {
    // `c = s[i]` shows `0 <= i` and room for one; a read, room for its
    // width; the statement `!s.write`, the same.
    try expectDump(
        \\sub f(s: ![]U8, i: Int)
        \\  c = s[i]
        \\  print(c, s[i], i + 1)
        \\  d = s.read[U32, .little](i)
        \\  print(d, s.read[U16, .little](i), i + 4)
        \\  !s.write[U64, .little](i, 0)
        \\  print(s.read[U64, .little](i))
        \\
    ,
        \\3:12 index lower upper
        \\3:18 + no_overflow
        \\4:7 read lower
        \\5:12 read lower upper
        \\5:37 + no_overflow
        \\6:4 write lower
        \\7:9 read lower upper
        \\
    );
    // `i = c`, `i = s.len`, and `i = j` with `0 <= j`.
    try expectDump(
        \\fun f(s: ?String, at: Int) -> U8
        \\  i = 0
        \\  print(s[i])
        \\  i = s.len
        \\  print(s[i])
        \\  j = at
        \\  i = j
        \\  print(s[i])
        \\  k = i
        \\  print(s[k], s[j])
        \\  0
        \\
    ,
        \\3:9 index lower
        \\5:9 index lower
        \\
    );
    // A check whose value assigns its own index keeps none of its facts;
    // the store makes its own: an `Int` of a byte is not negative.
    try expectDump(
        \\fun f(s: ?String, at: Int) -> U8
        \\  i: Int = at
        \\  i = Int(s[i])
        \\  s[i]
        \\
    ,
        \\4:3 index lower
        \\
    );
}

test "kills: each write site ends what it names" {
    // `i = e`, `i op= e`, `!i`, a write capture, and `raw` end every fact
    // about `i`; `i += c` keeps only `0 <= i`.
    try expectDump(
        \\sub bump(n: !Int)
        \\  n += 1
        \\
        \\fun f(s: ?String) -> Int
        \\  i = 0
        \\  if i < s.len
        \\    i = i + 1
        \\    print(s[i])
        \\  if i < s.len
        \\    i += 1
        \\    print(s[i])
        \\  if i < s.len
        \\    i -= 1
        \\    print(s[i])
        \\  if i < s.len
        \\    bump(!i)
        \\    print(s[i])
        \\  if i < s.len
        \\    g = |!i| i += 1
        \\    g()
        \\    print(s[i])
        \\  if i < s.len
        \\    raw
        \\      print(1)
        \\    print(s[i])
        \\  i
        \\
    ,
        \\7:9 + no_overflow
        \\8:11 index lower
        \\10:5 += no_overflow
        \\11:11 index lower
        \\
    );
    // Re-pointing `s` ends what its length bounded; writing through it
    // does not.
    try expectDump(
        \\sub f(s: ![]U8, t: ?String, i: Int)
        \\  if i < s.len
        \\    s[0] = 1
        \\    !s.write[U8](0, 2)
        \\    print(s[i])
        \\  u = t
        \\  if i < u.len
        \\    u = t[..1]
        \\    print(u[i])
        \\
    ,
        \\5:11 index upper
        \\
    );
}

test "joins: a fact made in a branch ends with it; a loop keeps only what it does not write" {
    try expectDump(
        \\fun f(s: ?String, at: Int, k: Int) -> Int
        \\  i = at
        \\  if k > 0
        \\    i = 0
        \\  print(s[i])
        \\  j = 0
        \\  while j < k
        \\    print(s[j])
        \\    j += 1
        \\  n = 0
        \\  while n < k : n += 1
        \\    print(s[n])
        \\  i + j + n
        \\
    ,
        \\8:11 index lower
        \\8:11 ok index upper
        \\9:5 += no_overflow
        \\11:17 += no_overflow
        \\12:11 index lower
        \\12:11 ok index upper
        \\
    );
}


test "units: a check is proved from the facts at its unit's entry less every write in the unit" {
    // A `continue` in the condition carries what held before the guard
    // after it: the step's `i += 1` is not proven.
    try expectDump(
        \\fun pick(i: Int) -> Int?
        \\  none
        \\
        \\fun run(at: Int, n: Int) -> Int
        \\  i = at
        \\  t = 0
        \\  while (pick(i) ?? continue) > 0 and i < n : i += 1
        \\    t += 1
        \\  t
        \\
    ,
        \\
    );
    // Every guard of a `match` is in its selection: a guard that writes
    // `i` ends what each arm would know of it.
    try expectDump(
        \\fun bump(n: !Int) -> Bool
        \\  n += 1
        \\  false
        \\
        \\fun pick(s: ?String, at: Int, k: Int) -> U8
        \\  i = at
        \\  if i < s.len
        \\    match k
        \\      1 if bump(!i) => print(1)
        \\      _ => return s[i]
        \\  0
        \\
    ,
        \\
    );
    // The value's check proves nothing in its own statement, whichever
    // of the value and the target runs first; a target's root that
    // writes `i`, or an index that does, ends the guard's facts in it.
    try expectDump(
        \\fun pick(t: ![]U8, n: !Int) -> ![]U8 from t
        \\  n += 1
        \\  t
        \\
        \\fun next(n: !Int) -> Int
        \\  n += 1
        \\  n
        \\
        \\sub put(t: ![]U8, s: ?String, at: Int)
        \\  i = at
        \\  t[i] = s[i]
        \\  if i < s.len
        \\    pick(!t, !i)[0] = s[i]
        \\  if i < s.len
        \\    pick(!t, !i)[0] += s[i]
        \\  if i < s.len
        \\    t[next(!i) - 4] = s[i]
        \\
    ,
        \\
    );
    // What a statement shows holds after it: `c = t[i]` proves both
    // accesses of the next statement.
    try expectDump(
        \\sub put(t: ![]U8, src: ?String, at: Int)
        \\  i = at
        \\  c = t[i]
        \\  t[i] = src[i] + c
        \\
    ,
        \\4:3 index lower upper
        \\4:10 index lower
        \\
    );
}

test "units: a guard in a value proves nothing" {
    try expectDump(
        \\fun f(s: ?String, i: Int, n: Int) -> Int
        \\  x = Int(s[i]) if i < s.len else 0
        \\  ok = i < n and s[i] == 32
        \\  y = (i + 1) if i < n else 0
        \\  x + y + (1 if ok else 0)
        \\
    ,
        \\
    );
}

test "E1: after `n = s.len`, a guard on `n` bounds `s`" {
    // A guard on `n` once `n = s.len` holds.
    try expectDump(
        \\fun count(src: ?String) -> Int
        \\  n = src.len
        \\  i = 0
        \\  while i < n and src[i] != 0
        \\    i += 1
        \\  i
        \\
    ,
        \\4:19 index lower upper
        \\5:5 += no_overflow
        \\
    );
    // `n = s.len` after the guard converts what the guard showed of `n`;
    // what it gave stays when `n` changes later.
    try expectDump(
        \\fun f(s: ?String, at: Int, m: Int) -> U8
        \\  n = m
        \\  i = at
        \\  if i < n
        \\    n = s.len
        \\    print(s[i])
        \\  n = s.len
        \\  if i < n
        \\    n -= 2
        \\    return s[i]
        \\  0
        \\
    ,
        \\10:12 index upper
        \\
    );
    // Re-pointing `s` ends the equality and what it gave.
    try expectDump(
        \\fun f(t: ?String, at: Int) -> U8
        \\  s = t
        \\  n = s.len
        \\  i = at
        \\  if i < n
        \\    s = t[..1]
        \\    return s[i]
        \\  n = s.len
        \\  s = t[..1]
        \\  if i < n
        \\    return s[i]
        \\  0
        \\
    ,
        \\
    );
}

test "E2: a bound a function gives its result proves a caller's add" {
    // `dec` returns `one()`'s size 1 or a size 4; `w` returns 1 or 2: so
    // `i + d.size`, `i + dec(s, i).size`, `i + w(...)`, and `i += d.size`
    // fit under `i < s.len`, and `e`'s fact lasts through a loop that
    // does not write `e`.
    try expectDump(
        \\obj D
        \\  rune: Int
        \\  size: Int
        \\
        \\fun one() -> D
        \\  D(rune: 0, size: 1)
        \\
        \\fun dec(s: ?String, i: Int) -> D
        \\  return one() if s[i] < 0x80
        \\  D(rune: 1, size: 4)
        \\
        \\fun w(b: U8) -> Int
        \\  return 1 if b < 0x80
        \\  2
        \\
        \\fun f(s: ?String, at: Int) -> Int
        \\  i = at
        \\  if i < s.len
        \\    d = dec(s, i)
        \\    print(i + d.size, i + dec(s, i).size, i + w(s[i]))
        \\    i += d.size
        \\  e = dec(s, 0)
        \\  while i < s.len
        \\    print(i + e.size)
        \\    i += 1
        \\  i
        \\
    ,
        \\20:11 + no_overflow
        \\20:23 + no_overflow
        \\20:43 + no_overflow
        \\20:49 index upper
        \\21:5 += no_overflow
        \\24:11 + no_overflow
        \\25:5 += no_overflow
        \\
    );
}

test "E2: a near miss bounds nothing" {
    // A size from a parameter, a negative one, a value `if`, one past
    // 2^62, one through a cycle of calls, a store into the field, a
    // reassignment from an unbounded call, a write view, a parameter
    // object, the bound on the left of `+`, a loop that writes the
    // object, and a `raw` block: only the loop's own `j += 1` is proven.
    try expectDump(
        \\obj D
        \\  rune: Int
        \\  size: Int
        \\
        \\sub bump(d: !D)
        \\  d.size += 1
        \\
        \\fun var(n: Int) -> D
        \\  D(rune: 0, size: n)
        \\
        \\fun neg() -> D
        \\  D(rune: 0, size: -1)
        \\
        \\fun cond(k: Int) -> D
        \\  D(rune: 0, size: 1) if k > 0 else D(rune: 0, size: 2)
        \\
        \\fun big() -> D
        \\  D(rune: 0, size: 0x4000000000000001)
        \\
        \\fun rec(k: Int) -> D
        \\  return rec(k - 1) if k > 0
        \\  D(rune: 0, size: 1)
        \\
        \\fun dec() -> D
        \\  D(rune: 0, size: 4)
        \\
        \\fun f(s: ?String, i: Int, p: D) -> Int
        \\  if i < s.len
        \\    a = var(3)
        \\    b = neg()
        \\    c = cond(1)
        \\    e = big()
        \\    w = rec(1)
        \\    h = dec()
        \\    h.size = 9
        \\    k = dec()
        \\    k = var(5)
        \\    m = dec()
        \\    bump(!m)
        \\    n = dec()
        \\    print(i + a.size, i + b.size, i + c.size, i + e.size, i + w.size, i + h.size, i + p.size, i + k.size, i + m.size, n.size + i)
        \\  0
        \\
        \\fun g(s: ?String, i: Int) -> Int
        \\  j = 0
        \\  d = dec()
        \\  while j < s.len
        \\    print(j + d.size)
        \\    d = var(9)
        \\    j += 1
        \\  raw
        \\    d = dec()
        \\  if i < s.len
        \\    print(i + d.size)
        \\  0
        \\
    ,
        \\50:5 += no_overflow
        \\
    );
}

test "Lists: a binding, a field path, a `for` range, and a bound through a bound" {
    try expectDump(
        \\obj Ast
        \\  words: List[Int]
        \\
        \\fun Ast.total(?@) -> Int
        \\  t = 0
        \\  for k in 0..@words.len
        \\    t += @words[k]
        \\  t
        \\
        \\fun total(xs: ?List[Int], n: Int) -> Int
        \\  t = 0
        \\  if n <= xs.len
        \\    for k in 0..n
        \\      t += xs[k]
        \\  t
        \\
        \\sub grow(xs: !List[Int])
        \\  for k in 0..xs.len
        \\    xs[k] = 0
        \\    !xs.push(k)
        \\    xs[k] = 1
        \\
    ,
        \\7:10 index lower upper
        \\14:12 index lower upper
        \\19:5 index lower
        \\21:5 index lower
        \\
    );
}

test "counts: a counter of a `for` over a place has room below its length" {
    // `c` is 0 as each loop starts, its one write adds 1 once an
    // iteration at most, and the loop reads it nowhere else: the hand
    // loop's `+=`, `c = c + 1`, a `match` arm's `+=`, and a chain's
    // `count` over a slice and a List (its `skip` and `take` counters are
    // read by their tests, so they are not pure counts).
    try expectDump(
        \\fun hand(xs: []Int) -> Int
        \\  c = 0
        \\  for x in xs
        \\    if x % 3 == 0
        \\      c += 1
        \\  c
        \\
        \\fun pairs(xs: ?List[Int], s: []U8) -> Int
        \\  c = 0
        \\  for i, x in xs
        \\    if x > i
        \\      c = c + 1
        \\    else if x == 0
        \\      continue
        \\    else
        \\      print(x)
        \\  n = 0
        \\  for b in s
        \\    match b
        \\      32 => n += 1
        \\      _ => print(b)
        \\  c + n
        \\
        \\fun chain(xs: []Int) -> Int
        \\  xs.filter(|x| x % 3 == 0).count()
        \\
        \\fun stages(xs: ?List[Int]) -> Int
        \\  xs.skip(1).take(2).count()
        \\
    ,
        \\5:7 += no_overflow
        \\12:11 + no_overflow
        \\20:13 += no_overflow
        \\25:3 += no_overflow
        \\28:3 += no_overflow
        \\28:3 += no_overflow
        \\
    );
}

test "counts: a near miss proves nothing" {
    // A counter read in the loop beside its count (`read`); one written twice, in a nested loop, in a closure, through a
    // write view, or in a `defer`; one not 0 as the loop starts; one that
    // adds 2; a loop that takes its List; a loop that writes what holds
    // its List; a `while`; and a range: only the `while`'s own `i += 1`
    // is proven, and the counter of a loop whose List grows after it.
    try expectDump(
        \\sub bump(n: !Int)
        \\  n += 1
        \\
        \\obj Bag
        \\  n: Int
        \\  items: List[Int]
        \\
        \\fun twice(xs: []Int) -> Int
        \\  c = 0
        \\  for x in xs
        \\    c += 1
        \\    if x > 0
        \\      c += 1
        \\  c
        \\
        \\fun nested(xs: []Int) -> Int
        \\  c = 0
        \\  for _ in xs
        \\    for _ in xs
        \\      c += 1
        \\  c
        \\
        \\fun closure(xs: []Int) -> Int
        \\  c = 0
        \\  for _ in xs
        \\    g = |!c| c += 1
        \\    g()
        \\  c
        \\
        \\fun viewed(xs: []Int) -> Int
        \\  c = 0
        \\  for _ in xs
        \\    c += 1
        \\    bump(!c)
        \\  c
        \\
        \\fun deferred(xs: []Int) -> Int
        \\  c = 0
        \\  for x in xs
        \\    defer c += 1
        \\    print(x)
        \\  c
        \\
        \\fun from(xs: []Int, at: Int) -> Int
        \\  c = 1
        \\  for _ in xs
        \\    c += 1
        \\  d = at
        \\  for _ in xs
        \\    d += 1
        \\  c + d
        \\
        \\fun by_two(xs: []Int) -> Int
        \\  c = 0
        \\  for _ in xs
        \\    c += 2
        \\  c
        \\
        \\fun taken(xs: List[Int]) -> Int
        \\  c = 0
        \\  for x in <xs
        \\    print(x)
        \\    c += 1
        \\  c
        \\
        \\fun field(b: !Bag) -> Int
        \\  c = 0
        \\  for x in b.items
        \\    b.n = x
        \\    c += 1
        \\  c
        \\
        \\fun grown(xs: !List[Int]) -> Int
        \\  c = 0
        \\  for _ in xs
        \\    c += 1
        \\  !xs.push(c)
        \\  c
        \\
        \\fun read(xs: []Int) -> Int
        \\  c = 0
        \\  for x in xs
        \\    print(xs[c])
        \\    if x > 0
        \\      c += 1
        \\  c
        \\
        \\fun counted(xs: []Int) -> Int
        \\  c = 0
        \\  i = 0
        \\  while i < xs.len
        \\    c += 1
        \\    i += 1
        \\  c
        \\
        \\fun ranged(n: Int) -> Int
        \\  c = 0
        \\  for _ in 0..n
        \\    c += 1
        \\  c
        \\
    ,
        \\76:5 += no_overflow
        \\83:11 index lower
        \\93:5 += no_overflow
        \\
    );
}

test "flags: a record read, and a range a flag bounds" {
    try expectDump(
        \\obj Ast
        \\  words: List[Int]
        \\
        \\fun Ast.pair(?@, d: Int) -> Int
        \\  @words[d] + @words[d + 1]
        \\
        \\fun sum(xs: ?List[Int], n: Int) -> Int
        \\  t = 0
        \\  for k in 0..n
        \\    t += xs[k]
        \\  t
        \\
        \\fun once(xs: ?List[Int], d: Int) -> Int
        \\  xs[d]
        \\
    ,
        \\5:3 ok index lower upper
        \\5:15 ok index lower upper
        \\5:22 ok + no_overflow
        \\10:10 index lower
        \\10:10 ok index upper
        \\
    );
}
