//! A statement as it stood before its `+J`s were written on each leaf
//! (`Checker.spreadClones`), put back when that form is rejected and the
//! statement is checked with its `+J`s whole.
//!
//! The spread writes the statement's tree, and so does every check of it
//! since: a projection wraps a place in a `?`, a chain becomes its loop,
//! whose names and scopes the resolver makes, and a closure the chain held
//! moves into the loop's scope. No trail holds these (`SemContext.pauseTrail`),
//! so the whole of what the tree says is copied first: each node's
//! children, marks, scope, and form (`FormNote`), and what each scope and each symbol named
//! in it holds. What a check records under a mark is the trail's to take
//! back, so a `Spread` is made, and put back, right after a rollback to
//! the same mark.

const std = @import("std");
const parser = @import("../parser.zig");
const rig = @import("../rig.zig");
const sema = @import("../sema.zig");
const facts = @import("../facts.zig");
const typecheck = @import("../typecheck.zig");

const Sexp = parser.Sexp;
const Checker = typecheck.Checker;
const Error = std.mem.Allocator.Error;
const Mark = rig.Parser.Mark;
const all_marks = std.enums.values(Mark);

/// The checker's own notes of the form a node of the tree has, by the id
/// a node keeps when it is written in place: which `?`s it wrote.
const FormNote = enum { projected, bare_parts, viewed_unwraps };

const Spread = @This();

arena: std.heap.ArenaAllocator,
/// The statement's slot, and what it held.
slot: *Sexp,
root: Sexp,
nodes: std.ArrayList(Node) = .empty,
names: std.ArrayList(Name) = .empty,
scopes: std.AutoArrayHashMapUnmanaged(sema.ScopeId, sema.Scope) = .empty,
symbols: std.AutoArrayHashMapUnmanaged(sema.SymbolId, sema.Symbol) = .empty,
/// How many literals and maker calls were rewritten (`Checker.owned_done`,
/// `maker_nodes`): one rewritten since is found again.
owned_done: usize,
maker_nodes: usize,
/// The `+J`s spread, which stay whole once put back.
clones: std.ArrayList(parser.NodeId) = .empty,
/// What `digest` gave before the spread.
before: if (facts.self_check) Digest else void,

const Node = struct { list: parser.List, was: []const Sexp, marks: std.EnumSet(Mark), scope: ?sema.ScopeId, notes: std.EnumSet(FormNote) };
const Name = struct { leaf: Sexp, sym: ?sema.SymbolId };

/// The statement in `slot`, as it stands.
pub noinline fn take(c: *Checker, slot: *Sexp) Error!*Spread {
    @branchHint(.cold);
    const self = try c.ctx.allocator.create(Spread);
    self.* = .{
        .arena = .init(c.ctx.allocator),
        .slot = slot,
        .root = slot.*,
        .owned_done = c.owned_done.count(),
        .maker_nodes = c.maker_nodes.count(),
        .before = if (facts.self_check) .of(c, slot.*, null),
    };
    errdefer self.deinit(c);
    try self.keep(c, slot.*);
    return self;
}

pub fn deinit(self: *Spread, c: *Checker) void {
    self.arena.deinit();
    c.ctx.allocator.destroy(self);
}

fn keep(self: *Spread, c: *Checker, e: Sexp) Error!void {
    const a = self.arena.allocator();
    switch (e) {
        .src => {
            const sym = c.ctx.symbolOf(e);
            try self.names.append(a, .{ .leaf = e, .sym = sym });
            if (sym) |s| if (s != sema.symbol_invalid) try self.symbols.put(a, s, c.ctx.symbols.items[s]);
        },
        .list => |l| {
            var marks: std.EnumSet(Mark) = .empty;
            for (all_marks) |m| marks.setPresent(m, c.ctx.parser.?.marked(m, e));
            const scope = c.ctx.scopeOf(e);
            try self.nodes.append(a, .{ .list = l, .was = try a.dupe(Sexp, l.items()), .marks = marks, .scope = scope, .notes = notesOf(c, l.id) });
            if (scope) |s| try self.keepScope(c, s);
            for (l.items()) |item| try self.keep(c, item);
        },
        .nil, .tag, .str => {},
    }
}

fn notesOf(c: *const Checker, id: parser.NodeId) std.EnumSet(FormNote) {
    var out: std.EnumSet(FormNote) = .empty;
    inline for (comptime std.enums.values(FormNote)) |n| out.setPresent(n, @field(c, @tagName(n)).contains(id));
    return out;
}

fn keepScope(self: *Spread, c: *Checker, id: sema.ScopeId) Error!void {
    const a = self.arena.allocator();
    const s = &c.ctx.scopes.items[id];
    try self.scopes.put(a, id, .{ .parent = s.parent, .symbols = try s.symbols.clone(a), .by_name = try s.by_name.clone(a), .kind = s.kind });
    // A symbol no leaf names (a closure's `_`) stands only here.
    for (s.symbols.items) |sym| try self.symbols.put(a, sym, c.ctx.symbols.items[sym]);
}

/// Put the statement back as it stood. Its `+J`s stay whole from then on,
/// those before a block last.
pub noinline fn restore(self: *Spread, c: *Checker) Error!void {
    @branchHint(.cold);
    const ctx = c.ctx;
    const p = ctx.parser.?;
    self.slot.* = self.root;
    for (self.nodes.items) |n| @memcpy(@constCast(n.list.items()), n.was);
    for (self.nodes.items) |n| for (all_marks) |m| {
        const node: Sexp = .{ .list = n.list };
        if (p.marked(m, node) == n.marks.contains(m)) continue;
        if (n.marks.contains(m)) try p.mark(m, node) else p.unmark(m, node);
    };
    for (self.nodes.items) |n| if (n.list.id != 0) inline for (comptime std.enums.values(FormNote)) |note| {
        const map = &@field(c, @tagName(note));
        if (n.notes.contains(note)) try map.put(ctx.allocator, n.list.id, {}) else _ = map.remove(n.list.id);
    };
    {
        // As what the rewrites wrote there, outside every open mark.
        const open = ctx.pauseTrail();
        defer ctx.resumeTrail(open);
        for (self.nodes.items) |n| {
            if (n.list.id == 0 or ctx.scopeOf(.{ .list = n.list }) == n.scope) continue;
            if (n.scope) |s| try ctx.putIn(.check, .scopes, n.list.id, s) else try ctx.removeIn(.check, .scopes, n.list.id);
        }
        for (self.names.items) |n| {
            if (ctx.symbolOf(n.leaf) == n.sym) continue;
            const key = n.leaf.src.leaf;
            if (n.sym) |s| try ctx.putIn(.check, .names, key, s) else try ctx.removeIn(.check, .names, key);
        }
    }
    for (self.scopes.keys(), self.scopes.values()) |id, *was| {
        const s = &ctx.scopes.items[id];
        s.parent = was.parent;
        s.kind = was.kind;
        s.symbols.clearRetainingCapacity();
        try s.symbols.appendSlice(ctx.allocator, was.symbols.items);
        s.by_name.clearRetainingCapacity();
        var it = was.by_name.iterator();
        while (it.next()) |e| try s.by_name.put(ctx.allocator, e.key_ptr.*, e.value_ptr.*);
    }
    for (self.symbols.keys(), self.symbols.values()) |id, was| ctx.symbols.items[id] = was;
    c.owned_done.shrinkRetainingCapacity(self.owned_done);
    c.maker_nodes.shrinkRetainingCapacity(self.maker_nodes);
    // A `+` before a block stays spread while a `+J` of the statement
    // may be what was rejected: only the others stay whole, and the
    // block's too once it is rejected without them.
    const others = for (self.clones.items) |id| {
        if (!p.markedId(.block_sigil, id)) break true;
    } else false;
    for (self.clones.items) |id| if (!others or !p.markedId(.block_sigil, id)) try c.clone_whole.put(ctx.allocator, id, {});
    if (facts.self_check) self.before.expect(.of(c, self.slot.*, self.before));
}

/// What a statement's tree says and, of the module, every mark, scope,
/// and symbol there was at the first digest: two are the same only where
/// `restore` put back all that was written between them. It reads them
/// where they stand, never what `take` copied.
const Digest = struct {
    tree: u64,
    marks: u64,
    scopes: u64,
    symbols: u64,
    n_nodes: u32,
    n_scopes: usize,
    n_symbols: usize,

    const Hasher = std.hash.Wyhash;

    fn of(c: *Checker, root: Sexp, first: ?Digest) Digest {
        const ctx = c.ctx;
        const p = ctx.parser.?;
        const n_nodes = if (first) |f| f.n_nodes else p.base.nodeCount();
        const n_scopes = if (first) |f| f.n_scopes else ctx.scopes.items.len;
        const n_symbols = if (first) |f| f.n_symbols else ctx.symbols.items.len;
        var tree: Hasher = .init(0);
        hashTree(c, &tree, root);
        var marks: Hasher = .init(0);
        for (all_marks) |m| {
            const bits = p.marks.getPtrConst(m);
            var it = bits.iterator(.{});
            while (it.next()) |id| if (id <= n_nodes) add(&marks, .{ m, id });
        }
        var scopes: Hasher = .init(0);
        for (ctx.scopes.items[0..n_scopes]) |s| {
            add(&scopes, .{ s.parent, s.kind, s.symbols.items.len, s.by_name.count() });
            for (s.symbols.items) |sym| {
                add(&scopes, .{ sym, s.by_name.get(ctx.symbols.items[sym].name) });
            }
        }
        var symbols: Hasher = .init(0);
        for (ctx.symbols.items[0..n_symbols]) |s| add(&symbols, s);
        return .{ .tree = tree.final(), .marks = marks.final(), .scopes = scopes.final(), .symbols = symbols.final(), .n_nodes = n_nodes, .n_scopes = n_scopes, .n_symbols = n_symbols };
    }

    fn hashTree(c: *Checker, h: *Hasher, e: Sexp) void {
        switch (e) {
            .nil => add(h, @as(u8, 0)),
            .tag => |t| add(h, .{ @as(u8, 1), t }),
            .src => |s| add(h, .{ @as(u8, 2), s.pos, s.len, s.id, s.leaf, c.ctx.symbolOf(e) }),
            .str => |s| add(h, .{ @as(u8, 3), s }),
            .list => |l| {
                add(h, .{ @as(u8, 4), l.id, l.len, @intFromPtr(l.ptr), c.ctx.scopeOf(e), notesOf(c, l.id) });
                for (l.items()) |item| hashTree(c, h, item);
            },
        }
    }

    fn add(h: *Hasher, v: anytype) void {
        std.hash.autoHashStrat(h, v, .Shallow);
    }

    fn expect(a: Digest, b: Digest) void {
        inline for (.{ "tree", "marks", "scopes", "symbols" }) |part| {
            if (@field(a, part) != @field(b, part)) std.debug.panic("a statement whose `+` was written on each leaf, then taken back, has other " ++ part ++ " than before", .{});
        }
    }
};
