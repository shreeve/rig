//! Where a message may offer to bind a temporary to a name first: the
//! statement the binding goes before, and whether making the value there
//! changes what the program does. Read from the source and what sema
//! knows, so the type checker's messages and the ownership checker's
//! (`ownership/notes.zig`) share one rule.

const std = @import("std");
const parser = @import("parser.zig");
const sema = @import("sema.zig");
const diag = @import("diag.zig");
const Sexp = parser.Sexp;
const ir = parser.ir;
const SemContext = sema.SemContext;
const SymbolId = sema.SymbolId;

/// The fix that binds the temporary `b`, `len` bytes long, to a name
/// first (`diag.boundEach`): each value made inside it that it views is
/// bound before it (`t1 = String("a")`, `t = mk(?t1)`), so no name holds
/// a view of a temporary. "" where it cannot be written so, or where
/// making one of those before the rest of what holds it would change the
/// order (`hoistable`).
pub fn boundFirst(ctx: *const SemContext, a: std.mem.Allocator, stmt: Sexp, b: diag.Bind) ![]const u8 {
    var binds: [4]diag.Bind = undefined;
    binds[0] = b;
    var n: usize = 1;
    var made = madeAt(ctx, stmt, b.pos);
    while (made) |m| : (n += 1) {
        const inner = viewedMade(ctx, m) orelse break;
        const sp = ctx.span(inner);
        if (n == binds.len or !hoistable(ctx, m, sp.start, sp.end, false)) return "";
        binds[n] = .{ .pos = sp.start, .text = diag.textOf(ctx.source, sp) };
        made = inner;
    }
    return diag.boundEach(a, ctx.source, binds[0..n]);
}

/// The innermost call in `node` that starts at `pos`: `mkl()` in
/// `mkl().find(f)`.
pub fn madeAt(ctx: *const SemContext, node: Sexp, pos: u32) ?Sexp {
    if (node != .list) return null;
    for (node.items()) |c| if (madeAt(ctx, c, pos)) |found| return found;
    return if (node.isKind(.call) and ctx.startOf(node) == pos) node else null;
}

/// Whether `node` names one of `names`.
pub fn mentions(ctx: *const SemContext, node: Sexp, names: []const SymbolId) bool {
    return switch (node) {
        .src => if (ctx.symbolOf(node)) |sym| std.mem.findScalar(SymbolId, names, sym) != null else false,
        .list => for (node.items()) |c| {
            if (mentions(ctx, c, names)) break true;
        } else false,
        else => false,
    };
}

/// A statement, the block it is of, and whether its value is taken (as
/// its block's, where that block's value is); `deferred`, with no
/// statement, for deferred code's.
pub const Found = struct { stmt: Sexp = .nil, block: Sexp = .nil, taken: bool = false, deferred: bool = false };

/// The statement a binding of the value made at `pos` goes before: the
/// innermost one in `node` around it that starts a line of a block
/// written on lines of its own (not a postfix `if`'s, nor one after
/// `else`), and its block; `best` for none. `owner` is the start of the
/// line of the statement a block of `node` belongs to; `taken`, whether
/// `node`'s value is (a function body's is when it returns one);
/// `nested`, whether `node` is an item of a block.
pub fn stmtAround(ctx: *const SemContext, node: Sexp, pos: u32, owner: ?usize, taken: bool, nested: bool, best: Found) Found {
    if (node != .list) return best;
    // A block in a block is a lowering's (a `for` over a chain), of the
    // statement it stands for.
    const block = node.isKind(.block) and !nested;
    const items = node.items();
    for (items, 0..) |c, i| {
        // Its source: a statement's keyword (`if`, `match`) and a
        // literal's bracket are no leaves of it.
        const sp = ctx.span(c);
        if (sp.end <= sp.start or pos < sp.start or pos >= sp.end) continue;
        // A name deferred code binds and views is rejected there today
        // (a false rejection): offer no binding in it.
        if (c.isKind(.@"defer") or c.isKind(.@"errdefer")) return .{ .deferred = true };
        const lo = sp.start;
        const line = lineStart(ctx.source, lo);
        // A mark before it (`!w.push(x)`) is of it.
        const starts = block and (owner == null or owner.? < line) and std.mem.trim(u8, ctx.source[line..lo], " \t!?<+*").len == 0;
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
        return stmtAround(ctx, c, pos, if (block) owner else lineStart(ctx.source, ctx.startOf(node)), takes, node.isKind(.block), if (starts) .{ .stmt = c, .block = node, .taken = takes } else best);
    }
    return best;
}

/// Whether `node` is written with keyword `word` (after a `?` or `+`).
pub fn keyword(ctx: *const SemContext, node: Sexp, word: []const u8) bool {
    const at = ctx.startOf(node);
    if (at >= ctx.source.len) return false;
    return std.mem.startsWith(u8, std.mem.trimStart(u8, ctx.source[at..], "?+"), word);
}

/// Whether the value made at `pos` (to `end`) in `node` is made each
/// time `node` runs, once, before anything else may stop it: not in a
/// `while`'s header (made each pass), a loop's or branch's body, a
/// `match`'s arm, the right side of `and`, `or`, `??` or `catch`, or a
/// closure, where a binding before the statement would run it when the
/// statement does not, or once where it runs it again; nor in a value a
/// `break` or `return` gives, which leaves the binding's block. And
/// whether what runs before it in `node` is plain (`plain`), or anything
/// where it is `held` by that, and names no variable it names, so
/// making it first changes no order, or only the one that is wrong.
pub fn hoistable(ctx: *const SemContext, node: Sexp, pos: u32, end: u32, held: bool) bool {
    if (node != .list) return true;
    const items = node.items();
    for (items, 0..) |c, i| {
        const sp = ctx.span(c);
        if (sp.end <= sp.start or pos < sp.start or pos >= sp.end) continue;
        // A chain's walk is lowered to a `while` no source writes: it
        // runs the value it walks once.
        if (node.isKind(.@"while") and keyword(ctx, node, "while") or node.isKind(.loop) and keyword(ctx, node, "loop") or node.isKind(.lambda)) return false;
        // A value a `break` or `return` gives leaves the block.
        if (node.isKind(.@"break") and keyword(ctx, node, "break") or node.isKind(.@"return") and keyword(ctx, node, "return")) return false;
        const first: usize = if (node.isKind(.@"for")) 4 else 1;
        const guards = node.isKind(.@"if") or node.isKind(.match) or node.isKind(.@"for") and keyword(ctx, node, "for") or
            node.isKind(.@"and") or node.isKind(.@"or") or node.isKind(.@"??") or node.isKind(.@"catch");
        if (guards and i != first) return false;
        // What runs before it: an assignment's place (written after its
        // value, so only plain), or the items before it (a call's callee
        // and its earlier arguments, an operator's left side); a `for`'s
        // names run nothing.
        if (node.isKind(.set)) {
            if (i == 4 and !plain(ir.Set.target(node))) return false;
        } else if (!guards) for (items[1..i]) |b| {
            if (!held and !plain(b)) return false;
            if (sharesVar(ctx, b, c)) return false;
        };
        // The temporary itself (`a if c else b`) is bound whole.
        if (sp.start == pos and sp.end <= end) return true;
        return hoistable(ctx, c, pos, end, held);
    }
    return true;
}

/// Whether `b` names a variable `a` names. The name of a function, a type or a
/// module is none: nothing changes it (`tail(tail(mk()))`).
fn sharesVar(ctx: *const SemContext, a: Sexp, b: Sexp) bool {
    return switch (a) {
        .src => if (ctx.symbolOf(a)) |sym| switch (ctx.symbols.items[sym].kind) {
            .function, .type_alias, .generic_type, .generic_param, .nominal_type, .module => false,
            else => mentions(ctx, b, &[_]SymbolId{sym}),
        } else false,
        .list => for (a.items()) |c| {
            if (sharesVar(ctx, c, b)) break true;
        } else false,
        else => false,
    };
}

/// Whether evaluating `node` does nothing and sees nothing a call made
/// after it could change: a name, a literal, a field path of one (`a.b`),
/// or a view of either (`?a.b`, `!a.b`); not a call, nor a `!` or `?`
/// that may return.
fn plain(node: Sexp) bool {
    if (node != .list) return true;
    const items = node.items();
    if (node.isKind(.member) or node.isKind(.read) or node.isKind(.write) or node.isKind(.paren) or node.isKind(.neg)) return items.len > 1 and plain(items[1]);
    if (node.isKind(.kwarg)) return items.len > 2 and plain(items[2]);
    return node.isKind(.enum_lit) and items.len <= 2;
}

/// Where the line holding `pos` starts.
pub fn lineStart(source: []const u8, pos: u32) usize {
    return if (std.mem.findScalarLast(u8, source[0..@min(pos, source.len)], '\n')) |i| i + 1 else 0;
}

/// The value made in its statement that call `call` views through an
/// argument its result carries (`String("a")` in `mk(?String("a"))`).
pub fn viewedMade(ctx: *const SemContext, call: Sexp) ?Sexp {
    if (!call.isKind(.call)) return null;
    const params = ctx.callParamsOf(call) orelse return null;
    for (ir.Call.args(call), 0..) |arg, i| {
        const x = if (arg.isKind(.kwarg)) ir.get(arg, .value) else arg;
        if (!params.resultCarries(i) or !(x.isKind(.read) or x.isKind(.write))) continue;
        if (sema.madeIn(ctx, x)) |m| return m;
    }
    return null;
}
