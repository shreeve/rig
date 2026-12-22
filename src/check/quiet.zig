//! What a quiet check (`FlowCheck.beginQuiet`) leaves behind. The facts it
//! records go back through the trail (`SemContext.rollback`); this file is
//! the checker's own state: each field of `Checker` has a `Kind`, which
//! says what the end of a quiet check does with it, and a field with none
//! does not compile.

const std = @import("std");
const parser = @import("../parser.zig");
const sema = @import("../sema.zig");
const facts = @import("../facts.zig");
const typecheck = @import("../typecheck.zig");
const Spread = @import("spread.zig");

const Sexp = parser.Sexp;
const Checker = typecheck.Checker;
const Error = std.mem.Allocator.Error;

const Kind = enum {
    /// A map of what the check found, by a node's or a symbol's id,
    /// written only through `Checker.keep` and `unkeep`: each key gets
    /// back what it had.
    note,
    /// A list the check adds to: cut where it was.
    list,
    /// As it was, by the code that writes it: saved and put back around
    /// what it covers, or never written in a quiet check.
    steady,
    /// Kept. What a rewrite left in the tree, which a quiet check's
    /// rewrite stays in (`SemContext.pauseTrail`): the note describes it.
    form,
    /// Kept. A rewrite found, which `Checker.checkUnderMark` makes and
    /// then checks the statement again, or drops.
    found,
    /// Kept. What the caller asks of the check it ran, read after it.
    answer,
    /// Kept. The same whoever asks first.
    cache,
};

/// Every field of `Checker`.
const kinds = .{
    .note = .{ "write_tasks", "fixed_variants", "chain_views", "read_subjects", "header_names", "hidden_values", "jump_targets", "places", "methods", "expected", "value_tails", "view_of", "copied_from", "loop_pairs", "owned_bindings", "result_hints", "header_subjects", "refused" },
    .list = .{ "rewraps", "byte_loops" },
    .steady = .{ "ctx", "scope", "module_scope", "expect", "tree", "in_group_body", "body", "nominal", "rewrites_open", "untyped_params", "stmt_root", "join_meets", "pretyped", "pretyped_ty", "raw_depth", "else_conds", "tentative", "body_pos", "in_ct_fun", "notes" },
    // `projected`: the `?`s the check wrote, which stay. `bare_parts` and
    // `viewed_unwraps`: where a `?` over a branch went on its parts. The
    // literals and calls rewritten, and the `+J`s that stay whole.
    .form = .{ "projected", "bare_parts", "viewed_unwraps", "owned_done", "maker_nodes", "clone_whole" },
    .found = .{ "bytes", "owned_strings", "chains", "prelude_calls", "maker_calls", "clone_spreads", "group_uses", "spreads", "projections" },
    // `literal_results`: a generic call's argument is typed quietly, and
    // `CallCheck.literalResult` then asks what its literals gave it.
    // `arg_types`, `arg_typed`, `fallbacks`: what nested calls and
    // fallbacks were typed as, so each is typed once.
    // `closure_memo`: the quiet checks of closures, answered again.
    // `inst_own`, `inst_slots`: the last instance made. `chain_root`,
    // `never_gives`, `view_meets`: what the last check of a chain's
    // source, a closure, and a join came to.
    .answer = .{ "literal_results", "arg_types", "arg_typed", "fallbacks", "closure_memo", "inst_own", "inst_slots", "chain_root", "never_gives", "view_meets" },
    .cache = .{"visible_apis"},
};

comptime {
    @setEvalBranchQuota(200000);
    for (@typeInfo(Checker).@"struct".field_names) |f| {
        var n = 0;
        for (std.enums.values(Kind)) |k| {
            for (@field(kinds, @tagName(k))) |name| {
                if (std.mem.eql(u8, name, f)) n += 1;
            }
        }
        if (n != 1) @compileError("`Checker." ++ f ++ "` needs one kind in check/quiet.zig: what the end of a quiet check does with it");
    }
}

pub const Note = blk: {
    var names: [kinds.note.len][]const u8 = undefined;
    var values: [kinds.note.len]u8 = undefined;
    for (kinds.note, &names, &values, 0..) |n, *name, *v, i| {
        name.* = n;
        v.* = i;
    }
    const final_names = names;
    const final_values = values;
    break :blk @Enum(u8, .exhaustive, &final_names, &final_values);
};

fn Map(comptime n: Note) type {
    return @FieldType(Checker, @tagName(n));
}

pub fn Value(comptime n: Note) type {
    return @FieldType(Map(n).KV, "value");
}

/// The notes written since the outermost quiet check began, each with the
/// value it replaced.
pub const Trail = struct {
    entries: std.ArrayList(Entry) = .empty,
    /// The bytes of those values.
    olds: std.ArrayList(u8) = .empty,

    const Entry = struct { note: Note, key: u32, old: u32 };
    /// The `old` of a key that had no value.
    const absent = std.math.maxInt(u32);

    pub fn deinit(self: *Trail, a: std.mem.Allocator) void {
        self.entries.deinit(a);
        self.olds.deinit(a);
    }
};

/// Log what note `n` holds for `key`, about to be written.
pub fn log(c: *Checker, comptime n: Note, key: u32) Error!void {
    const a = c.ctx.allocator;
    const t = &c.notes;
    const old: u32 = if (@field(c, @tagName(n)).get(key)) |v| blk: {
        const at: u32 = @intCast(t.olds.items.len);
        try t.olds.appendSlice(a, std.mem.asBytes(&v));
        break :blk at;
    } else Trail.absent;
    try t.entries.append(a, .{ .note = n, .key = key, .old = old });
}

/// The fields of the context (`Checker.Expect`) that are not put back by
/// the code that sets them: one a caller sets for the next call to take
/// (`view_call`), or one left set until the next replaces it. Every other
/// is saved and put back where it is set.
const left_names = .{ "view_used", "loop_access", "view_call", "view_recv", "maker_runtime", "ignored_in" };

const Left = struct {
    view_used: @FieldType(Checker.Expect, "view_used"),
    loop_access: @FieldType(Checker.Expect, "loop_access"),
    view_call: @FieldType(Checker.Expect, "view_call"),
    view_recv: @FieldType(Checker.Expect, "view_recv"),
    maker_runtime: @FieldType(Checker.Expect, "maker_runtime"),
    ignored_in: @FieldType(Checker.Expect, "ignored_in"),

    fn of(c: *const Checker) Left {
        var out: Left = undefined;
        inline for (left_names) |n| @field(out, n) = @field(c.expect, n);
        return out;
    }
};

/// Where a quiet check began.
pub const Mark = struct {
    facts: sema.Mark,
    entries: usize,
    olds: usize,
    rewraps: usize,
    byte_loops: usize,
    left: Left,
    before: if (facts.self_check) ?*Shot else void,
    /// The statement as it stood, where its tree is taken back too
    /// (`sema.quiet_tree_undone`).
    tree: Tree,

    /// The statement as it stood, for the caller to `putBack` itself.
    pub fn takeTree(m: *Mark) Tree {
        defer if (can_undo) {
            m.tree = null;
        };
        return m.tree;
    }
};

const Tree = if (can_undo) ?*Spread else void;

/// Take back what the check that made `tree` rewrote, or leave it unless
/// `undo`.
pub fn putBack(c: *Checker, tree: Tree, undo: bool) Error!void {
    if (!can_undo) return;
    const t = tree orelse return;
    defer t.deinit(c);
    if (!undo or !t.rewritten()) return;
    if (sema.quiet_tree_count) std.debug.print("quiet-tree: taken back\n", .{});
    try t.restore(c, false);
}

const can_undo = sema.projection_can_be_off;

pub fn begin(c: *Checker) Error!Mark {
    const before = if (facts.self_check) (if (sema.quiet_verify) Shot.make(c) else null);
    const tree = if (can_undo) (if (sema.quiet_tree_undone and c.stmt_root != null) try Spread.take(c, c.stmt_root.?) else null);
    c.ctx.quiet += 1;
    return .{
        .facts = c.ctx.mark(),
        .entries = c.notes.entries.items.len,
        .olds = c.notes.olds.items.len,
        .rewraps = c.rewraps.items.len,
        .byte_loops = c.byte_loops.items.len,
        .left = .of(c),
        .before = before,
        .tree = if (can_undo) tree else {},
    };
}

/// How many diagnostics the check made, all taken back with its facts and
/// notes.
pub fn end(c: *Checker, m: Mark) Error!usize {
    c.ctx.quiet -= 1;
    const made = c.ctx.diagnostics.items.len - m.facts.diagnostics;
    try c.ctx.rollback(m.facts);
    if (c.notes.entries.items.len > m.entries) try takeBack(c, m);
    c.rewraps.shrinkRetainingCapacity(m.rewraps);
    c.byte_loops.shrinkRetainingCapacity(m.byte_loops);
    inline for (left_names) |n| @field(c.expect, n) = @field(m.left, n);
    try putBack(c, m.tree, true);
    if (facts.self_check) if (m.before) |s| s.expect(c);
    return made;
}

fn takeBack(c: *Checker, m: Mark) Error!void {
    const t = &c.notes;
    var i = t.entries.items.len;
    while (i > m.entries) {
        i -= 1;
        const e = t.entries.items[i];
        switch (e.note) {
            inline else => |n| {
                const map = &@field(c, @tagName(n));
                if (e.old == Trail.absent) {
                    _ = map.remove(e.key);
                } else {
                    const V = Value(n);
                    try map.put(c.ctx.allocator, e.key, std.mem.bytesToValue(V, t.olds.items[e.old..][0..@sizeOf(V)]));
                }
            },
        }
    }
    t.entries.shrinkRetainingCapacity(m.entries);
    t.olds.shrinkRetainingCapacity(m.olds);
}

/// The fields of `SemContext` a quiet check may leave changed, or that
/// are not state a check decides; every other, and every column of
/// `Facts` but `names`, is as it was.
const ctx_kept = .{
    // The allocators, and the trail itself.
    "allocator",     "arena",         "trail",
    // Compared one by one, or not the module's to change.
    "facts",         "parser",        "program",
    "foreign_semas", "builtins",      "sealed",
    // Interned types, and what is computed of a type or a value once.
    "types",         "program_types", "interned",
    "interned_set",  "type_memo",     "byte_sizes",
    "ct",            "bare_views",    "reach",
    "generic_index", "member_index",  "select_types",
    // Names and scopes made with a rewrite, which stays, and the symbols
    // made since, which keep what was written to them (`rollback`).
    "scopes",        "symbols",       "write_sites",
    // Where a report was made last, checked against the diagnostics.
    "reported",
    // What the module's code starts, found by any check.
    "makes_tasks",   "makes_actors",
};

/// The state a quiet check leaves as it was, digested before it
/// (`RIG_QUIET_VERIFY=1`, a self-checking build).
const Shot = struct {
    ctx: [ctx_names.len]u64 = @splat(0),
    facts: [fact_names.len]u64 = @splat(0),
    own: [own_names.len]u64 = @splat(0),

    const ctx_names = @typeInfo(sema.SemContext).@"struct".field_names;
    const fact_names = @typeInfo(sema.Facts).@"struct".field_names;
    const own_names = @typeInfo(Checker).@"struct".field_names;

    fn make(c: *Checker) *Shot {
        const s = c.ctx.allocator.create(Shot) catch @panic("out of memory");
        s.* = of(c);
        return s;
    }

    fn of(c: *Checker) Shot {
        @setEvalBranchQuota(2000000);
        var s: Shot = .{};
        inline for (ctx_names, 0..) |n, i| if (comptime !isOne(n, ctx_kept)) {
            s.ctx[i] = digest(@field(c.ctx, n), 6);
        };
        inline for (fact_names, 0..) |n, i| if (comptime !std.mem.eql(u8, n, "names") and !std.mem.eql(u8, n, "scopes")) {
            s.facts[i] = digest(@field(c.ctx.facts, n), 6);
        };
        inline for (own_names, 0..) |n, i| if (comptime !std.mem.eql(u8, n, "ctx") and (isOne(n, kinds.note) or isOne(n, kinds.list) or isOne(n, kinds.steady))) {
            s.own[i] = digest(@field(c, n), 6);
        };
        return s;
    }

    fn expect(was: *Shot, c: *Checker) void {
        const now = of(c);
        inline for (.{ "ctx", "facts", "own" }, .{ ctx_names, fact_names, own_names }) |part, names| {
            for (names, @field(was, part), @field(now, part)) |n, a, b| {
                if (a != b) std.debug.panic("a quiet check left `{s}` changed", .{n});
            }
        }
        c.ctx.allocator.destroy(was);
    }
};

fn isOne(comptime n: []const u8, comptime names: anytype) bool {
    for (names) |x| if (std.mem.eql(u8, x, n)) return true;
    return false;
}

fn mix(h: u64, v: u64) u64 {
    const x = (h ^ v) *% 0x9E3779B97F4A7C15;
    return x ^ (x >> 29);
}

/// A digest of `v`, `depth` levels in: a map's entries in any order, a
/// list's items, and a pointer or a slice as where it points.
fn digest(v: anytype, depth: u32) u64 {
    const T = @TypeOf(v);
    if (depth == 0) return 0;
    if (T == Sexp) return switch (v) {
        .nil => 1,
        .tag => |t| mix(2, @backingInt(t)),
        .src => |s| mix(mix(3, s.pos), s.leaf),
        .str => |s| mix(4, @intFromPtr(s.ptr)),
        .list => |l| mix(mix(5, l.id), @intFromPtr(l.ptr)),
    };
    switch (@typeInfo(T)) {
        .int => |n| {
            const u: @Int(.unsigned, n.bits) = @bitCast(v);
            return if (n.bits <= 64) mix(7, u) else mix(mix(7, @truncate(u)), @truncate(u >> 64));
        },
        .float => return mix(8, @bitCast(@as(f64, @floatCast(v)))),
        .bool => return if (v) 11 else 12,
        .@"enum" => return mix(13, @intCast(@backingInt(v))),
        .void => return 14,
        .optional => return if (v) |x| mix(15, digest(x, depth - 1)) else 16,
        .pointer => |p| return if (p.size == .slice) mix(@intFromPtr(v.ptr), v.len) else if (@typeInfo(p.child) == .@"fn") 17 else @intFromPtr(v),
        .array => {
            var h: u64 = 18;
            for (v) |x| h = mix(h, digest(x, depth - 1));
            return h;
        },
        .@"union" => |u| {
            if (u.tag_type == null) return 19;
            return switch (v) {
                inline else => |x, t| mix(mix(20, @backingInt(t)), digest(x, depth - 1)),
            };
        },
        .@"struct" => {
            if (@hasField(T, "items") and @hasField(T, "capacity")) {
                var h: u64 = mix(21, v.items.len);
                for (v.items) |x| h = mix(h, digest(x, depth - 1));
                return h;
            }
            if (@hasDecl(T, "iterator") and @hasDecl(T, "get")) {
                var h: u64 = 22;
                var it = v.iterator();
                while (it.next()) |e| {
                    const k = if (@typeInfo(@TypeOf(e.key_ptr)) == .pointer) digest(e.key_ptr.*, depth - 1) else 0;
                    h +%= mix(k, digest(e.value_ptr.*, depth - 1));
                }
                return h;
            }
            var h: u64 = 23;
            inline for (@typeInfo(T).@"struct".field_names) |n| {
                if (@typeInfo(@FieldType(T, n)) == .@"fn") continue;
                h = mix(h, digest(@field(v, n), depth - 1));
            }
            return h;
        },
        else => return 24,
    }
}
