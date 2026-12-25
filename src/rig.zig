//! Rig language module for the Nexus-generated parser (src/parser.zig).
//!
//! The generated parser has two stages, each wrapped here and auto-wired
//! in by Nexus through `@hasDecl`:
//!
//!   stage   generated (parser.zig)   wrapper (this file)
//!   lex     BaseLexer                Lexer   — layout, keywords, position
//!   parse   BaseParser               Parser  — post-parse IR rewrites,
//!                                              diagnostics
//!
//! so `parser.Parser.init(allocator, source).parseProgram()` returns the
//! semantic IR described in docs/internals/INTERNALS.md.
//!
//! Also here: `Tag` (re-exported from the generated parser), IR helpers
//! over the generated accessors, `BindingKind`, and the identifier
//! escaping that emit needs (`writeZigIdent`).

const std = @import("std");
const char_rules = @import("rig_char");
const stable = @import("stable.zig");
const parser = @import("parser.zig");
const diag = @import("diag.zig");
const hidden_tables = @import("hidden_tables.zig");
const ir = parser.ir;
const BaseLexer = parser.BaseLexer;
const BaseParser = parser.BaseParser;
const Token = parser.Token;
const TokenCat = parser.TokenCat;
const Sexp = parser.Sexp;

// =============================================================================
// Tag and IR helpers
// =============================================================================

/// Every node kind and marker tag of the IR, generated from the `@schema`
/// in rig.grammar (which also gives each kind's roles).
pub const Tag = parser.Tag;

/// The declared return type of a `fun`; `_` for a `sub`, which has none.
pub fn returnType(fun_or_sub: Sexp) Sexp {
    return if (fun_or_sub.isKind(.fun)) ir.Fun.returns(fun_or_sub) else .nil;
}

/// A compile-time function: a `fun` with compile-time parameters and no
/// run-time parameter list, `fun cap[n: Int] -> Int`, which the checker
/// runs and the program never does. The Parser wrapper lets this form
/// stand only at module level (`ctFunShape`), so the IR decides it: the
/// one classifier every pass reads.
pub fn isCtFun(decl: Sexp) bool {
    const def = unpub(decl);
    return def.isKind(.fun) and ir.Fun.params(def) == .nil and ir.Fun.tparams(def) != .nil;
}

/// A declaration without its `pub`.
pub fn unpub(decl: Sexp) Sexp {
    return if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
}

/// Whether the function body `body` ends in a panic on every path: its
/// last statement panics, or is an `if` with an `else` or a `match`
/// each of whose branches does, and nothing in it returns or passes a
/// failure or a `none` on first.
pub fn alwaysPanics(body: Sexp) bool {
    if (holdsExit(body)) return false;
    return endsInPanic(body);
}

fn endsInPanic(s: Sexp) bool {
    const h = s.kind() orelse return false;
    return switch (h) {
        .panic => true,
        .block => blk: {
            const items = ir.Block.stmts(s);
            break :blk items.len > 0 and endsInPanic(items[items.len - 1]);
        },
        .@"if" => ir.If.@"else"(s) != .nil and endsInPanic(ir.If.then(s)) and endsInPanic(ir.If.@"else"(s)),
        .match => for (ir.Match.arms(s)) |arm| {
            if (!endsInPanic(ir.Arm.body(arm))) break false;
        } else ir.Match.arms(s).len > 0,
        else => false,
    };
}

/// Whether `e` holds a `return`, or a `!` or `?` that passes a failure
/// or a `none` on, outside the closures in it (`alwaysPanics`,
/// `returns.decide`).
pub fn holdsExit(e: Sexp) bool {
    if (e != .list) return false;
    if (e.kind()) |h| switch (h) {
        .lambda => return false,
        .@"return", .propagate, .propagate_none => return true,
        else => {},
    };
    for (e.items()) |c| if (holdsExit(c)) return true;
    return false;
}

/// A fallible `sub`: `sub save(p: Page)!`.
/// The error set a `sub`'s or a `sub` type's `!` names (`sub f()!E`),
/// or nil for a bare `!`, which fails with any error.
pub fn failSet(fails: Sexp) Sexp {
    return if (fails == .tag) .nil else fails;
}

pub fn subFails(fun_or_sub: Sexp) bool {
    return fun_or_sub.isKind(.sub) and ir.Sub.fails(fun_or_sub) != .nil;
}

/// A function's marker, which asks for a speed and never changes what
/// the program means: `inline fun` (inline it at every call), `called
/// fun` (every call stays a call), a body whose first line is `rarely`
/// (it is rarely called), or none (`inlining.decide` decides). The header
/// says how calls compile and wins over the body's `rarely`.
pub const Marker = enum { none, @"inline", called, rarely };

pub fn markerOf(fun_or_sub: Sexp) Marker {
    const m = ir.get(fun_or_sub, .mark);
    if (m == .nil) return if (startsRarely(ir.get(fun_or_sub, .body))) .rarely else .none;
    return switch (m.kind().?) {
        .@"inline" => .@"inline",
        .called => .called,
        else => unreachable,
    };
}

/// Where the marker of a `fun` or `sub` is written: its header's word,
/// or the `rarely` that starts its body.
pub fn markNode(fun_or_sub: Sexp) Sexp {
    const m = ir.get(fun_or_sub, .mark);
    if (m != .nil) return m;
    const body = ir.get(fun_or_sub, .body);
    return if (startsRarely(body)) ir.Block.stmts(body)[0] else fun_or_sub;
}

/// The `rarely` that starts the body of the `fun` or `sub`, or nil. It
/// makes the function cold, whatever its header's marker; a `rarely`
/// that starts a branch, a `catch` handler, or a loop's body makes it
/// unlikely.
pub fn funRarely(fun_or_sub: Sexp) Sexp {
    const body = ir.get(fun_or_sub, .body);
    return if (startsRarely(body)) ir.Block.stmts(body)[0] else .nil;
}

/// Whether `body`, a block, starts with `rarely`: it rarely runs.
pub fn startsRarely(body: Sexp) bool {
    if (!body.isKind(.block)) return false;
    const stmts = ir.Block.stmts(body);
    return stmts.len > 0 and stmts[0].isKind(.rarely);
}

/// A module-level constant (`name = value`, or a `pub` one). Passes take
/// them before the other declarations, so functions anywhere in the
/// module see them.
pub fn isModuleConst(decl: Sexp) bool {
    return (if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl).isKind(.set);
}

/// An `if` or `while` condition that binds: `a as x`, or parts joined by
/// `and`, one of them `a as x`. `as` binds tighter than `and`, so
/// `a as x and x > 0 and b as y` is
/// `(and (and (as a x) (> x 0)) (as b y))`: its parts are the leaves of
/// the left spine, checked in order, each binding visible to the parts
/// after it and to the body.
pub fn bindsInCondition(cond: Sexp) bool {
    if (isAsPart(cond)) return true;
    if (!cond.isKind(.@"and")) return false;
    return isAsPart(ir.get(cond, .right)) or bindsInCondition(ir.get(cond, .left));
}

/// A part of a condition that binds: `a as x`, `f() as a, b`, which
/// binds a call's several results (`as_results`), or `s matches .circle(r)`,
/// which binds a variant's fields (`as_match`).
pub fn isAsPart(e: Sexp) bool {
    return e.isKind(.as) or e.isKind(.as_results) or e.isKind(.as_match);
}

/// The one-arm `match` an `as_match` part is (`Parser.asMatch`).
pub fn asMatchOf(part: Sexp) Sexp {
    return part.items()[1];
}

/// The one arm of the `match` an `as_match` part is: its pattern binds,
/// and the rest of the condition and the body go on in it.
pub fn asMatchArm(part: Sexp) Sexp {
    return ir.Match.arms(asMatchOf(part))[0];
}

/// Whether `match` is a `matches` the wrapper lowered (`Parser.boolMatch`,
/// `Parser.asMatch`): two arms, the pattern's and the hidden `_` every
/// other value takes.
pub fn isMatchesTest(match: Sexp) bool {
    const arms = ir.Match.arms(match);
    return arms.len == 2 and isHiddenLeaf(ir.Arm.pattern(arms[1]));
}

/// Whether `cond` joins two parts of a binding condition: an `and` on
/// its left spine.
pub fn isConditionJoin(cond: Sexp) bool {
    return cond.isKind(.@"and") and bindsInCondition(cond);
}

/// Call `visitor.part(p)` for each guard part of an `if` or `while`
/// condition, in the order they run: each part a binding condition joins
/// (`isConditionJoin`), which is a header of its own, or else the whole
/// condition, which is one. The one list of a condition's parts: emit
/// writes one `if` per part, and lowering, the type checker, the
/// symbol resolver, and the ownership checker walk the same parts. A
/// visitor with a `join` method is also given each `and` that joins
/// parts, after the parts it joins.
pub fn eachGuardPart(cond: Sexp, visitor: anytype) !void {
    if (isConditionJoin(cond)) {
        try eachGuardPart(ir.get(cond, .left), visitor);
        try eachGuardPart(ir.get(cond, .right), visitor);
        const V = @TypeOf(visitor);
        const T = if (@typeInfo(V) == .pointer) @typeInfo(V).pointer.child else V;
        if (@hasDecl(T, "join")) try visitor.join(cond);
        return;
    }
    try visitor.part(cond);
}

/// The nodes that leave the function or closure body holding them, on
/// the edge where they fail or always: `return`, `e!`, `e?`. A jump
/// (`jump_kinds`) goes to its `JumpDest` in the body instead.
pub const body_exit_kinds = [_]Tag{ .@"return", .propagate, .propagate_none };

/// The jumps, `break` and `continue`, each to the construct its
/// `JumpDest` names.
pub const jump_kinds = [_]Tag{ .@"break", .@"continue" };

/// Whether `e` leaves the body that holds it (`body_exit_kinds`): the
/// positive list of a body's exits.
pub fn leavesBody(e: Sexp) bool {
    const k = e.kind() orelse return false;
    return std.mem.findScalar(Tag, &body_exit_kinds, k) != null;
}

/// Whether `e` ends the code that follows it in its block: a `return`,
/// a jump (`isJump`), or a `panic`, which ends the program.
pub fn leaves(e: Sexp) bool {
    const k = e.kind() orelse return false;
    return k == .@"return" or k == .panic or std.mem.findScalar(Tag, &jump_kinds, k) != null;
}

/// Whether `e` is a jump (`jump_kinds`).
pub fn isJump(e: Sexp) bool {
    const k = e.kind() orelse return false;
    return std.mem.findScalar(Tag, &jump_kinds, k) != null;
}

/// Call `f(ctx, owner, body)` for the body of each function, `sub`,
/// `test`, and `drop` declared in module `root`, members of types
/// included.
pub fn eachBody(root: Sexp, ctx: anytype, comptime f: anytype) !void {
    if (root.kind() != .module) return;
    for (ir.Module.decls(root)) |d| try bodiesOfDecl(d, ctx, f);
}

fn bodiesOfDecl(decl: Sexp, ctx: anytype, comptime f: anytype) !void {
    switch (declClass(decl.kind() orelse return)) {
        .public => try bodiesOfDecl(ir.Pub.decl(decl), ctx, f),
        .code => if (ir.get(decl, .body) != .nil) try f(ctx, decl, ir.get(decl, .body)),
        .type, .api => for (ir.rest(decl, .members)) |m| try bodiesOfDecl(m, ctx, f),
        .value, .bodiless => {},
        .module, .none => notDeclared(decl),
    }
}

/// What a module's declaration, or a member of one, holds that a pass
/// looking for the module's code must see. Every IR tag is listed, and
/// each pass that walks declarations switches on this with no `else`, so
/// a new kind of declaration fails to compile until every pass places it.
/// (`walkDecl` once left out a generic enum, whose methods then went
/// unchecked.)
pub const DeclClass = enum {
    module,
    /// `pub` of a declaration, which is what it holds.
    public,
    /// A body: a function's, a method's, a `drop`'s, or a test's.
    code,
    /// A type, whose members may be bodies and values.
    type,
    /// An API or an addition, whose methods may have bodies.
    api,
    /// A value made where it is declared: a constant's, a field's
    /// default, an enum's number.
    value,
    /// No code: a name, a type, or what Zig or C gives.
    bodiless,
    /// Never a declaration, nor a member of one.
    none,
};

pub fn declClass(tag: Tag) DeclClass {
    return switch (tag) {
        .module => .module,
        .@"pub" => .public,
        .fun, .sub, .drop_decl, .@"test" => .code,
        .@"struct", .@"enum", .errors, .generic_struct, .generic_enum => .type,
        .api, .api_add => .api,
        .set, .default, .valued, .none_value => .value,
        .use, .type, .@"extern", .extern_fun, .extern_sub, .zig_extern, .zig_const, .error_join, .api_type, .variant, .@":" => .bodiless,
        .lambda, .@"inline", .called, .rarely, .labeled, .bound, .assoc_bound, .once, .group_param, .field_of, .drop, .destructure, .result_part, .item_type, .item_value, .results, .pass, .gives_up, .@"if", .as, .as_results, .as_pattern, .matches, .as_match, .@"while", .@"for", .loop, .match, .arm, .alt_pattern, .paren_alts, .range_pattern, .set_pattern, .variant_pattern, .some_pattern, .none_pattern, .value_pattern, .slice_pattern, .rest_pattern, .enum_lit, .symbol, .@"return", .@"break", .@"continue", .panic, .template, .show, .spec, .@"defer", .@"errdefer", .raw_block, .propagate, .propagate_none, .@"catch", .block, .captures, .cap_clone, .cap_move, .cap_weak, .cap_read, .cap_write, .call, .dot_type, .builtin, .member, .paren, .wait, .index, .inst, .ct_call, .array, .array_fill, .tuple, .kwarg, .spread, .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>", .@"??", .@"and", .@"or", .@"..", .neg, .not, .move, .read, .write, .clone, .share, .weak, .box, .optional, .read_view, .write_view, .shared, .boxed, .slice, .error_union, .generic_inst, .array_type, .fun_type, .results_type, .api_object, .outside, .unique, .exact, .open, .fixed, .shadow, .@"+=", .@"-=", .@"*=", .@"/=", .@"%=", .@"+%=", .@"-%=", .@"*%=", .@"+|=", .@"-|=", .@"&=", .@"|=", .@"^=", .@"<<=", .@"<<%=", .@">>=", .iter, .inclusive, .task, .fails => .none,
    };
}

/// Stop the compiler at `node`, which a pass met among a module's
/// declarations and is none (`DeclClass.none`).
pub fn notDeclared(node: Sexp) noreturn {
    std.debug.panic("internal error: a `{s}` among a module's declarations", .{@tagName(node.kind().?)});
}

/// What a statement of a block is to the units of a body (the proof
/// pass's `Shape`). Every IR tag is listed, so a new one fails to compile
/// until it is placed.
pub const StmtClass = enum {
    /// It orders the units it holds, and is no unit itself.
    structured,
    /// One unit: it orders nothing inside it.
    unit,
    /// A `raw` block: one opaque unit.
    raw,
    /// Never a statement (a declaration, a pattern, a type, a part of
    /// another node): met as one, it is an opaque unit.
    none,
};

pub fn stmtClass(tag: Tag) StmtClass {
    return switch (tag) {
        .block, .@"if", .@"while", .@"for", .match, .labeled, .@"defer", .@"errdefer" => .structured,
        .raw_block => .raw,
        // Assignments, drops, `pass`, the exits and jumps, and expressions.
        .set, .destructure, .tuple, .drop, .gives_up, .pass, .rarely, .@"return", .@"break", .@"continue", .panic, .propagate, .propagate_none, .@"catch", .call, .builtin, .member, .index, .inst, .ct_call, .array, .array_fill, .lambda, .@"+", .@"-", .@"*", .@"/", .@"%", .@"+%", .@"-%", .@"*%", .@"+|", .@"-|", .@"==", .@"!=", .@"<", .@">", .@"<=", .@">=", .@"&", .@"|", .@"^", .@"<<", .@"<<%", .@">>", .@"??", .@"and", .@"or", .@"..", .neg, .not, .move, .read, .write, .clone, .share, .weak, .box, .template => .unit,
        .module, .use, .fun, .sub, .@"struct", .@"enum", .errors, .error_join, .generic_struct, .generic_enum, .api, .api_type, .api_add, .type, .@"test", .@"pub", .@"extern", .extern_fun, .extern_sub, .zig_extern, .zig_const, .drop_decl, .@"inline", .called, .@":", .bound, .assoc_bound, .default, .group_param, .field_of, .valued, .none_value, .variant, .as, .as_results, .as_pattern, .as_match, .matches, .item_type, .item_value, .results, .result_part, .results_type, .arm, .alt_pattern, .paren_alts, .range_pattern, .set_pattern, .variant_pattern, .some_pattern, .none_pattern, .value_pattern, .slice_pattern, .rest_pattern, .enum_lit, .symbol, .captures, .cap_clone, .cap_move, .cap_weak, .cap_read, .cap_write, .kwarg, .spread, .optional, .error_union, .read_view, .write_view, .shared, .boxed, .slice, .generic_inst, .array_type, .fun_type, .api_object, .fails, .unique, .exact, .open, .fixed, .task, .shadow, .@"+=", .@"-=", .@"*=", .@"/=", .@"%=", .@"+%=", .@"-%=", .@"*%=", .@"+|=", .@"-|=", .@"&=", .@"|=", .@"^=", .@"<<=", .@"<<%=", .@">>=", .iter, .inclusive, .show, .spec, .dot_type => .none,
        // `>t`, rewritten to a call; `f: once T`, rewritten to a
        // parameter; and `(e)`, whose `paren` is dropped; `loop`,
        // rewritten to a `while`: each before any pass reads a statement.
        .wait, .once, .paren, .loop => .none,
        // A function's marker, never a statement.
        .outside => .none,
    };
}

/// Call `f(ctx, e)` for each operand of guard part `part`'s top `and`
/// chain, left to right, or for the part itself: an `as` part, or one
/// that is no `and`. Zig's `and` runs each only when those before it
/// held, as Rig's does.
pub fn eachGuardOperand(part: Sexp, ctx: anytype, comptime f: anytype) !void {
    if (part.isKind(.@"and")) {
        try eachGuardOperand(ir.get(part, .left), ctx, f);
        return eachGuardOperand(ir.get(part, .right), ctx, f);
    }
    try f(ctx, part);
}

/// `x[...]`: an index, or compile-time arguments (sema tells which).
pub fn isBracketList(e: Sexp) bool {
    return e.isKind(.index) or e.isKind(.inst);
}

/// Whether a call of `callee` is a method call: a member, or a member
/// followed by a bracket list (`v.put[2](x)`).
pub fn isMethodCallee(callee: Sexp) bool {
    if (callee.isKind(.member)) return true;
    return isBracketList(callee) and ir.get(callee, .object).isKind(.member);
}

/// The member a method call's `callee` (`isMethodCallee`) names.
pub fn calleeMember(callee: Sexp) Sexp {
    return if (callee.isKind(.member)) callee else ir.get(callee, .object);
}

/// The member a variant pattern names, `.name(...)` or `E.name(...)`:
/// its name's leaf.
pub fn variantPatternName(p: Sexp) Sexp {
    const n = ir.VariantPattern.name(p);
    return if (n.isKind(.member)) ir.Member.name(n) else n;
}

/// Whether `t` is an array type of length `_`, `[_]T`, which takes its
/// length from the value a binding is given.
pub fn inferredLength(source: []const u8, t: Sexp) bool {
    if (!t.isKind(.array_type)) return false;
    const size = ir.ArrayType.size(t);
    return size == .src and std.mem.eql(u8, leafText(source, size.src), "_");
}

/// Whether `t` spells `[_]` anywhere, `[2][_]Int` too.
pub fn hasInferredLength(source: []const u8, t: Sexp) bool {
    if (inferredLength(source, t)) return true;
    return t.isKind(.array_type) and hasInferredLength(source, ir.ArrayType.type(t));
}

/// The first `[_]T` spelled inside type `t` but not as its own array
/// chain (`([_]Int)?`, `List[[_]Int]`), which no value gives a length.
pub fn innerInferredLength(source: []const u8, t: Sexp) ?Sexp {
    if (hasInferredLength(source, t)) return null;
    return findInferredLength(source, t);
}

fn findInferredLength(source: []const u8, t: Sexp) ?Sexp {
    if (inferredLength(source, t)) return t;
    if (t != .list) return null;
    for (t.items()) |c| if (findInferredLength(source, c)) |f| return f;
    return null;
}

/// Whether range `r`, a `..` or a range pattern, includes its end:
/// `a..=b`.
pub fn isInclusive(r: Sexp) bool {
    return ir.get(r, .inclusive) != .nil;
}

/// A slice, `xs[a..b]`: an index node whose index is a range.
pub fn isRangeIndex(e: Sexp) bool {
    return e.isKind(.index) and ir.Index.index(e).isKind(.@"..");
}

/// Every child of a node, in slot order (absent optional slots are `_`),
/// for passes that visit all of them; empty for a leaf. Passes that need
/// a particular child read it by role (`parser.ir`).
pub fn children(node: Sexp) []const Sexp {
    if (node.kind() == null) return &.{};
    return node.items()[1..];
}

// =============================================================================
// Templates
// =============================================================================

/// A template, `(template text slot text ... text)`: its text pieces and
/// its slots alternate, first and last a piece (SPEC "Templates").
pub const Template = struct {
    /// How many slots `t` has.
    pub fn slotCount(t: Sexp) usize {
        return ir.Template.parts(t).len / 2;
    }

    /// Slot `i` of `t`: an expression, a show slot `(show eq value)`, or
    /// either with its format spec, `(spec value text parts...)`.
    pub fn slot(t: Sexp, i: usize) Sexp {
        return ir.Template.parts(t)[2 * i + 1];
    }

    /// Text piece `i` of `t`, of `slotCount(t) + 1`: the token, its
    /// delimiters included (`templateText` gives what it holds).
    pub fn piece(t: Sexp, i: usize) Sexp {
        return ir.Template.parts(t)[2 * i];
    }

    /// The value slot `i` writes: its expression, or a show slot's.
    pub fn value(t: Sexp, i: usize) Sexp {
        return slotValue(slot(t, i));
    }
};

/// The expression a slot writes: itself, or a show slot's value, under
/// its format spec.
pub fn slotValue(s: Sexp) Sexp {
    const shown = slotShown(s);
    return if (shown.isKind(.show)) ir.Show.value(shown) else shown;
}

/// What a slot writes, under its format spec: its expression, or its
/// show form `(show eq value)`.
pub fn slotShown(s: Sexp) Sexp {
    return if (s.isKind(.spec)) ir.Spec.value(s) else s;
}

/// The format spec of slot `i` of template `t`, as written: from its
/// `:` to the slot's `}`, its run-time parts' text with it (`{x:>{w}}`
/// gives `:>{w}`). Null when the slot has none.
pub fn specText(source: []const u8, t: Sexp, i: usize) ?[]const u8 {
    const s = Template.slot(t, i);
    if (!s.isKind(.spec)) return null;
    const colon = ir.Spec.text(s).src.pos;
    return source[colon..Template.piece(t, i + 1).src.pos];
}

/// A slot's format spec, `{x:SPEC}` (SPEC "Format specs"), read from its
/// text: `[[fill]align][+][0][width][.precision][type]`. A width or a
/// precision is digits, or a run-time part, `{e}`, an `Int` the program
/// gives: the spec node's parts, in the order the text writes them.
pub const FormatSpec = struct {
    /// The fill's bytes: one character, a space unless written.
    fill: []const u8 = " ",
    alignment: Align = .none,
    /// `+`: a sign on a number that is not negative too.
    plus: bool = false,
    /// `0`: a number padded with zeros after its sign.
    zero: bool = false,
    width: Size = .none,
    precision: Size = .none,
    kind: Kind = .none,

    pub const Align = enum { none, left, right, center };
    /// A width or a precision: none, digits, or a run-time part.
    pub const Size = union(enum) { none, fixed: u32, part };
    /// The type letter: an integer's base (`x X o b`), or a Float's
    /// exponent (`e`).
    pub const Kind = enum { none, hex, upper_hex, octal, binary, exp };

    /// Where reading the spec failed, from the start of its text.
    pub const Bad = struct { at: u32, why: Why };
    pub const Why = enum {
        /// Nothing after the `:`.
        empty,
        /// A character the grammar has no place for.
        unexpected,
        /// `.` with no precision after it.
        no_precision,
        /// A width or precision of digits too large, or a width with a
        /// leading zero (`{n:008}`).
        bad_number,
        /// A width of 0 (`{n:0}`), which pads nothing.
        zero_width,
    };

    pub const Read = union(enum) { spec: FormatSpec, bad: Bad };

    /// The run-time parts the spec takes, in order.
    pub fn parts(self: FormatSpec) usize {
        return @as(usize, @intFromBool(self.width == .part)) + @intFromBool(self.precision == .part);
    }

    /// Read `text`, a spec from its `:` (`specText`).
    pub fn read(text: []const u8) Read {
        var f: FormatSpec = .{};
        var p: u32 = 1;
        const n: u32 = @intCast(text.len);
        if (p >= n) return .{ .bad = .{ .at = 0, .why = .empty } };
        // A fill is the character, a grapheme, before an align.
        const first: u32 = @intCast(char_rules.char_end(text, p) - p);
        if (p + first < n and alignOf(text[p + first]) != null) {
            f.fill = text[p .. p + first];
            f.alignment = alignOf(text[p + first]).?;
            p += first + 1;
        } else if (alignOf(text[p])) |a| {
            f.alignment = a;
            p += 1;
        }
        if (p < n and text[p] == '+') {
            f.plus = true;
            p += 1;
        }
        if (p + 1 < n and text[p] == '0' and (std.ascii.isDigit(text[p + 1]) or text[p + 1] == '{')) {
            f.zero = true;
            p += 1;
        }
        switch (size(text, &p, true)) {
            .ok => |w| f.width = w,
            .bad => |b| return .{ .bad = b },
        }
        if (p < n and text[p] == '.') {
            p += 1;
            switch (size(text, &p, false)) {
                .ok => |w| f.precision = w,
                .bad => |b| return .{ .bad = b },
            }
            if (f.precision == .none) return .{ .bad = .{ .at = p, .why = .no_precision } };
        }
        if (p < n) {
            f.kind = switch (text[p]) {
                'x' => .hex,
                'X' => .upper_hex,
                'o' => .octal,
                'b' => .binary,
                'e' => .exp,
                else => return .{ .bad = .{ .at = p, .why = .unexpected } },
            };
            p += 1;
        }
        if (p < n) return .{ .bad = .{ .at = p, .why = .unexpected } };
        return .{ .spec = f };
    }

    fn alignOf(c: u8) ?Align {
        return switch (c) {
            '<' => .left,
            '>' => .right,
            '^' => .center,
            else => null,
        };
    }

    const SizeRead = union(enum) { ok: Size, bad: Bad };

    /// A width (`leading` rejects a leading zero) or a precision at
    /// `p.*`: digits, a run-time part through its `}`, or none.
    fn size(text: []const u8, p: *u32, leading: bool) SizeRead {
        const start = p.*;
        if (p.* < text.len and text[p.*] == '{') {
            p.* = partEnd(text, p.*);
            return .{ .ok = .part };
        }
        var v: u64 = 0;
        while (p.* < text.len and std.ascii.isDigit(text[p.*])) : (p.* += 1) {
            v = v * 10 + (text[p.*] - '0');
            if (v > max_size) return .{ .bad = .{ .at = start, .why = .bad_number } };
        }
        if (p.* == start) return .{ .ok = .none };
        if (leading and v == 0) return .{ .bad = .{ .at = start, .why = .zero_width } };
        if (leading and text[start] == '0') return .{ .bad = .{ .at = start, .why = .bad_number } };
        return .{ .ok = .{ .fixed = @intCast(v) } };
    }

    /// The largest width or precision, written as digits or given as
    /// the program runs (past it a run-time one panics).
    pub const max_size = 1 << 20;

    /// Past the `}` that closes the run-time part whose `{` is at
    /// `open`: its brackets and strings are code's.
    fn partEnd(text: []const u8, open: u32) u32 {
        var depth: u32 = 0;
        var p = open;
        while (p < text.len) : (p += 1) {
            switch (text[p]) {
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if (depth == 0) return p + 1;
                },
                '"', '\'' => {
                    const q = text[p];
                    p += 1;
                    while (p < text.len and text[p] != q) : (p += 1) {
                        if (q == '"' and text[p] == '\\') p += 1;
                    }
                },
                else => {},
            }
        }
        return @intCast(text.len);
    }
};

/// Whether source leaf `leaf` is a string literal's, as `isStringText`
/// tells from its text, read from its first byte.
fn isStringLeaf(source: []const u8, leaf: parser.Src) bool {
    if (leaf.pos >= source.len or leaf.id >= byte_id_base) return false;
    return switch (source[leaf.pos]) {
        '"', '\'' => true,
        '`', '}' => leaf.len >= 2,
        else => false,
    };
}

/// Whether `text` is a string literal's: quoted, or a template's piece.
pub fn isStringText(text: []const u8) bool {
    return text.len > 0 and (text[0] == '"' or text[0] == '\'' or isTemplateText(text));
}

/// Whether `text` is a template's text piece: a token from a backtick or
/// a slot's `}` to a slot's `{` or the closing backtick.
pub fn isTemplateText(text: []const u8) bool {
    return text.len >= 2 and (text[0] == '`' or text[0] == '}');
}

/// What a template piece's token holds between its delimiters, escapes
/// as written.
pub fn templateText(text: []const u8) []const u8 {
    return text[1 .. text.len - 1];
}

/// The label a show slot `{=e}` of template `t` writes: `e` as written,
/// its outer spaces trimmed, from the `=` to the slot's `}` (the next
/// piece's start).
pub fn showLabel(source: []const u8, t: Sexp, i: usize) []const u8 {
    const s = Template.slot(t, i);
    const eq = ir.Show.eq(slotShown(s));
    const end = if (s.isKind(.spec)) ir.Spec.text(s).src.pos else Template.piece(t, i + 1).src.pos;
    return std.mem.trim(u8, diag.textBetween(source, eq.src.pos + 1, end), " ");
}

/// The block of template `t` when it is over several lines: its head
/// is a backtick ending its line.
pub fn templateBlock(source: []const u8, t: Sexp) ?Block {
    const head = Template.piece(t, 0).src;
    if (!endsLineAt(source, head.pos + 1)) return null;
    const tail = Template.piece(t, Template.slotCount(t)).src;
    return Block.of(source, head.pos + 1, leafEnd(source, tail) - 1);
}

/// The text template `t`'s piece `i` holds between its delimiters, its
/// layout read by the block's rules when `t` is over several lines
/// (`Block.write`), escapes as written.
pub fn writeTemplatePiece(w: anytype, source: []const u8, t: Sexp, block: ?Block, i: usize) !void {
    const piece = Template.piece(t, i).src;
    const end = leafEnd(source, piece) - 1;
    const b = block orelse return w.writeAll(source[piece.pos + 1 .. end]);
    const start = if (i == 0) b.body else piece.pos + 1;
    const stop = if (i == Template.slotCount(t)) @max(start, @min(end, b.textEnd(source))) else end;
    try b.write(w, source, start, stop, i == 0);
}

fn endsLineAt(src: []const u8, p: usize) bool {
    return p < src.len and (src[p] == '\n' or (src[p] == '\r' and p + 1 < src.len and src[p + 1] == '\n'));
}

/// Whether `text` is a string literal over several lines: `"""` or `'''`
/// ending its line, to its closer.
pub fn isBlockText(text: []const u8) bool {
    return text.len >= 7 and (std.mem.startsWith(u8, text, "\"\"\"") or std.mem.startsWith(u8, text, "'''")) and endsLineAt(text, 3);
}

/// String literal `text`, in either quotes or over several lines, as a
/// Zig string literal of the same bytes: a double-quoted one as it is
/// (its escapes are Zig's), a single-quoted one's bytes as
/// `sema.SingleQuoted` reads them, and text over several lines laid out
/// by its margin (`Block.write`), its escapes read as its quotes say.
pub fn zigLiteral(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    if (text[0] == '"' and !isBlockText(text)) return text;
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.writeByte('"');
    if (isBlockText(text)) {
        const b = Block.of(text, 3, @intCast(text.len - 3));
        var raw: std.Io.Writer.Allocating = .init(a);
        try b.write(&raw.writer, text, b.body, b.textEnd(text), true);
        const bytes = raw.written();
        var i: usize = 0;
        while (i < bytes.len) : (i += 1) {
            const c = bytes[i];
            if (text[0] != '"') {
                try writeZigByte(w, c);
                continue;
            }
            switch (c) {
                // An escape is Zig's own: it and the byte it escapes go
                // through as written (`\"` stays `\"`).
                '\\' => if (i + 1 < bytes.len) {
                    try w.writeAll(bytes[i .. i + 2]);
                    i += 1;
                } else try w.writeByte(c),
                '"' => try w.writeAll("\\\""),
                '\n' => try w.writeAll("\\n"),
                else => try w.writeByte(c),
            }
        }
    } else {
        var i: usize = 1;
        while (i + 1 < text.len) : (i += 1) {
            const c = text[i];
            if (c == '\'' and i + 2 < text.len and text[i + 1] == '\'') i += 1;
            try writeZigByte(w, c);
        }
    }
    try w.writeByte('"');
    return out.written();
}

/// The bytes string literal `text` holds (`zigLiteral`); null for an
/// escape the checker rejects.
pub fn literalBytes(a: std.mem.Allocator, text: []const u8) ?[]const u8 {
    const lit = zigLiteral(a, text) catch return null;
    return std.zig.string_literal.parseAlloc(a, lit) catch null;
}

fn writeZigByte(w: *std.Io.Writer, c: u8) !void {
    switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        else => if (c < 0x20 or c == 0x7f) try w.print("\\x{x:0>2}", .{c}) else try w.writeByte(c),
    }
}

// =============================================================================
// Text over several lines
// =============================================================================

/// Text over several lines: `"""`, `'''`, or a backtick, each ending
/// its line, to its closer (SPEC "Text over several lines"). Its text
/// starts on the line after the opener (`body`); the closer starts at
/// `close`.
pub const Block = struct {
    body: u32,
    close: u32,
    /// Spaces every content line starts with that are not its text: the
    /// closer's column when it stands alone on its line, else the
    /// shallowest content line's indentation.
    margin: u32,
    /// The closer stands alone on its line, so the line break and the
    /// spaces before it are not text.
    alone: bool,

    /// The block whose opener ends at `open_end` (before its line break)
    /// and whose closer starts at `close`.
    pub fn of(src: []const u8, open_end: u32, close: u32) Block {
        const body = open_end + @as(u32, if (src[open_end] == '\r') 2 else 1);
        var start = close;
        while (start > body and src[start - 1] != '\n') start -= 1;
        var alone = true;
        for (src[start..close]) |c| if (c != ' ') {
            alone = false;
        };
        if (alone) return .{ .body = body, .close = close, .margin = close - start, .alone = true };
        var margin: u32 = std.math.maxInt(u32);
        var line = body;
        while (line < close) {
            var p = line;
            while (p < close and src[p] == ' ') p += 1;
            if (p < close and src[p] != '\n' and src[p] != '\r') margin = @min(margin, p - line);
            while (p < close and src[p] != '\n') p += 1;
            line = p + 1;
        }
        return .{ .body = body, .close = close, .margin = if (margin == std.math.maxInt(u32)) 0 else margin, .alone = false };
    }

    /// Where the block's text ends: the closer, or, when it stands alone,
    /// the line break before its line (none when the text is empty).
    pub fn textEnd(b: Block, src: []const u8) u32 {
        if (!b.alone) return b.close;
        var p = b.close;
        while (p > b.body and src[p - 1] != '\n') p -= 1;
        if (p == b.body) return b.body;
        p -= 1;
        if (p > b.body and src[p - 1] == '\r') p -= 1;
        return p;
    }

    /// Whether the line starting at `line` holds only spaces.
    fn blankLine(src: []const u8, line: u32, close: u32) bool {
        var p = line;
        while (p < close and (src[p] == ' ' or src[p] == '\t')) p += 1;
        return p >= close or src[p] == '\n' or src[p] == '\r';
    }

    /// The text of the block's source from `start` to `end`, as written
    /// but for its layout: each line past the margin, a line of only
    /// spaces empty, the spaces ending a line dropped, CRLF as LF.
    /// `line_start` says `start` begins a line. Escapes are left as
    /// written, for the caller to read.
    pub fn write(b: Block, w: anytype, src: []const u8, start: u32, end: u32, line_start: bool) !void {
        var p = start;
        var at_line = line_start;
        while (p < end) {
            if (at_line) {
                at_line = false;
                if (blankLine(src, p, b.close)) {
                    while (p < end and src[p] != '\n' and src[p] != '\r') p += 1;
                    continue;
                }
                var skip: u32 = 0;
                while (skip < b.margin and p < end and src[p] == ' ') : (skip += 1) p += 1;
            }
            // A line's text, up to its break or `end`, without the spaces
            // ending it when the line ends here.
            var e = p;
            while (e < end and src[e] != '\n' and src[e] != '\r') e += 1;
            var t = e;
            const breaks = e < end or e == b.textEnd(src) or e == b.close;
            if (breaks) while (t > p and (src[t - 1] == ' ' or src[t - 1] == '\t')) {
                t -= 1;
            };
            try w.writeAll(src[p..t]);
            p = e;
            if (p < end) {
                p += if (src[p] == '\r') 2 else 1;
                try w.writeByte('\n');
                at_line = true;
            }
        }
    }
};

// =============================================================================
// BindingKind — the op slot of (set <op> ...)
// =============================================================================

/// Exhaustive view of the op slot, so dispatch sites must handle every
/// kind: `_` → default, `fixed` (a module-level constant, and the
/// bindings the Parser wrapper makes that never change), `shadow`
/// (`new x =`), and the compound assignments (`x op= e`, one per binary
/// arithmetic, wrapping, bitwise, and shift operator). Every kind but
/// `default` is named after its tag in the schema's `op:tag(...)` for
/// `set`.
pub const BindingKind = enum {
    default,
    fixed,
    shadow,
    @"+=",
    @"-=",
    @"*=",
    @"/=",
    @"%=",
    @"+%=",
    @"-%=",
    @"*%=",
    @"+|=",
    @"-|=",
    @"&=",
    @"|=",
    @"^=",
    @"<<=",
    @"<<%=",
    @">>=",

    comptime {
        for (@typeInfo(BindingKind).@"enum".field_names[1..]) |f| {
            if (!@hasField(Tag, f)) @compileError("BindingKind." ++ f ++ " is not a tag of the IR");
        }
    }

    /// The binary operator a compound assignment applies (`+=` applies
    /// `+`), or null for a plain binding or assignment.
    pub fn operator(k: BindingKind) ?Tag {
        return switch (k) {
            .default, .fixed, .shadow => null,
            inline else => |c| @field(Tag, @tagName(c)[0 .. @tagName(c).len - 1]),
        };
    }
};

/// Decode the op slot of `(set <op> ...)`. Nexus builds it from the
/// schema's `op:tag(...)`, so any other value is unreachable.
pub fn bindingKindOf(op: Sexp) BindingKind {
    return switch (op) {
        .nil => .default,
        .tag => |t| switch (t) {
            inline else => |c| if (@hasField(BindingKind, @tagName(c))) @field(BindingKind, @tagName(c)) else unreachable,
        },
        else => unreachable,
    };
}

/// Whether the op slot of `(set <op> ...)` binds a new name even where
/// one is already visible: `new x = e`.
pub fn shadows(op: Sexp) bool {
    return op == .tag and op.tag == .shadow;
}

// =============================================================================
// Keywords
// =============================================================================

/// The categories from `true` to `yield` in rig.grammar's `tokens`
/// block are Rig's keywords. Every keyword is reserved and is a lexer
/// rule, so the base lexer gives it its own category, except the
/// contextual ones, `new`, `obj`, `api`, `add`, `inline`, `called`,
/// `rarely`, `pass`, `raw`, `test`, and `zig`, which lex as names and are
/// keywords only where the rewriter classifies them (`classifyWord`):
/// `new` at the start of a statement followed by a name (`new x = ...`),
/// so `fun new(...)` and `Point.new(...)` stay ordinary names.
pub fn isKeyword(cat: TokenCat) bool {
    return @intFromEnum(cat) >= @intFromEnum(TokenCat.true) and @intFromEnum(cat) <= @intFromEnum(TokenCat.yield);
}

/// A word the base lexer reads: a name or a reserved word.
fn isWord(cat: TokenCat) bool {
    return cat == .ident or isKeyword(cat);
}

/// The token category of a keyword, or null for a plain name.
pub fn keyword(word: []const u8) ?TokenCat {
    if (std.mem.eql(u8, word, "new")) return .new;
    var base = BaseLexer.init(word);
    const tok = base.next();
    return if (endOf(&base, tok) == word.len and isKeyword(tok.cat)) tok.cat else null;
}

/// Where a token the lexer `base` scanned or built ends: `pos + len`, and
/// for a token over 65534 bytes (its `len` is 65535, `@longtokens`) the
/// end `base` recorded. Every end of a token on the lexer's side is read
/// here; the parser's side reads `BaseParser.tokenEnd`.
pub fn endOf(base: *const BaseLexer, tok: Token) u32 {
    if (tok.len < std.math.maxInt(u16)) return tok.pos + tok.len;
    return base.longEnds.find(tok.pos).?;
}

// =============================================================================
// Zig identifiers for emitted code
// =============================================================================

const zig_keywords = std.StaticStringMap(void).initComptime(.{
    .{"addrspace"},   .{"align"},   .{"allowzero"},   .{"and"},
    .{"anyframe"},    .{"anytype"}, .{"asm"},         .{"break"},
    .{"callconv"},    .{"catch"},   .{"comptime"},    .{"const"},
    .{"continue"},    .{"defer"},   .{"else"},        .{"enum"},
    .{"errdefer"},    .{"error"},   .{"export"},      .{"extern"},
    .{"fn"},          .{"for"},     .{"if"},          .{"inline"},
    .{"linksection"}, .{"noalias"}, .{"noinline"},    .{"nosuspend"},
    .{"opaque"},      .{"or"},      .{"orelse"},      .{"packed"},
    .{"pub"},         .{"resume"},  .{"return"},      .{"struct"},
    .{"suspend"},     .{"switch"},  .{"test"},        .{"threadlocal"},
    .{"try"},         .{"union"},   .{"unreachable"}, .{"var"},
    .{"volatile"},    .{"while"},
});

const zig_primitives = std.StaticStringMap(void).initComptime(.{
    .{"anyerror"}, .{"anyopaque"},      .{"bool"},         .{"c_char"},
    .{"c_int"},    .{"c_long"},         .{"c_longdouble"}, .{"c_longlong"},
    .{"c_short"},  .{"c_uint"},         .{"c_ulong"},      .{"c_ulonglong"},
    .{"c_ushort"}, .{"comptime_float"}, .{"comptime_int"}, .{"f128"},
    .{"f16"},      .{"f32"},            .{"f64"},          .{"f80"},
    .{"false"},    .{"isize"},          .{"noreturn"},     .{"null"},
    .{"true"},     .{"type"},           .{"undefined"},    .{"usize"},
    .{"void"},
});

/// Names a Rig name may not keep in the emitted Zig: the ones the emitted
/// prelude declares (`std`, `rig`, and `panic`, the root module's panic
/// handler), and the ones Zig's standard library looks up in the root
/// module with `@hasDecl(root, ...)` and uses as hooks (`debug`, `os`,
/// `std_options`, the entry points of each target), and `self`, which
/// `@` is written as. Every one is renamed wherever it
/// stands, so no hook depends on which module or scope declares it.
const emitter_names = std.StaticStringMap(void).initComptime(.{
    .{"std"},       .{"rig"},                .{"panic"},
    .{"debug"},     .{"os"},                 .{"tracy"},
    .{"_start"},    .{"__start"},            .{"main"},
    .{"WinMain"},   .{"wWinMain"},           .{"WinMainCRTStartup"},
    .{"DllMain"},   .{"wWinMainCRTStartup"}, .{"DllMainCRTStartup"},
    .{"EfiMain"},   .{"_DllMainCRTStartup"}, .{"self"},
});
/// The prefixes of the names emitter temporaries take (`__rig_tmp_3`),
/// and of the `std_options_*` hooks.
const emitter_prefixes = [_][]const u8{ "__rig", "std_options" };

pub fn isPlainName(name: []const u8) bool {
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return true;
}

fn isZigIntType(name: []const u8) bool {
    if (name.len < 2 or (name[0] != 'i' and name[0] != 'u')) return false;
    for (name[1..]) |c| if (c < '0' or c > '9') return false;
    return true;
}

/// Whether the Zig spelling of the Rig name `name` is another name: the
/// name `writeZigIdent` gives it a `'` suffix.
pub fn zigRenames(name: []const u8) bool {
    if (!isPlainName(name)) return false;
    if (emitter_names.has(name)) return true;
    for (emitter_prefixes) |p| if (std.mem.startsWith(u8, name, p)) return true;
    return false;
}

/// How a name is written: a Rig name of the program (`.rig`), or a name
/// that must be spelled exactly, as the Zig or C it denotes declares it
/// (`.exact`: a function of a standard library Zig file).
pub const ZigSpelling = enum { rig, exact };

/// Write `name` as a Zig identifier that denotes the Rig name and nothing
/// else. This is the one place a Rig name becomes a Zig name: every
/// declaration and every use of a local, parameter, capture, field,
/// method, variant, type, generic parameter, constant, function,
/// label, or module the program names is written here, so a use is
/// always spelled as its declaration.
///   * self, `@`, is `self`;
///   * a name the emitter or Zig's standard library uses
///     (`zigRenames`: `std`, `rig`, `debug`, `self`, `__rig*`) gets a `'`
///     suffix, which no Rig identifier can contain: `@"rig'"`; an
///     `.exact` name never does;
///   * a Zig keyword or primitive (`var`, `fn`, `u8`, `type`), and `_`,
///     which alone is Zig's discard, are quoted: `@"var"`, `@"_"`;
///   * anything else is written as is.
/// The mapping is one to one, so two Rig names never meet in one Zig
/// name, and the runtime strips the suffix where a name is printed
/// (`rig.rigName`).
pub fn writeZigIdent(w: *std.Io.Writer, name: []const u8, spelling: ZigSpelling) std.Io.Writer.Error!void {
    if (std.mem.eql(u8, name, "@")) {
        try w.writeAll("self");
    } else if (!isPlainName(name)) {
        // A name no program writes (`hiddenLeaf`).
        try w.print("@\"{s}\"", .{name});
    } else if (spelling == .rig and zigRenames(name)) {
        try w.print("@\"{s}'\"", .{name});
    } else if (zig_keywords.has(name) or zig_primitives.has(name) or isZigIntType(name) or std.mem.eql(u8, name, "_")) {
        try w.print("@\"{s}\"", .{name});
    } else {
        try w.writeAll(name);
    }
}

// =============================================================================
// Lexer — layout and token classification over the generated BaseLexer
// =============================================================================
//
// Layout
//   Leading spaces set a line's indentation; deeper lines open a block
//   (INDENT), shallower ones close blocks (OUTDENT) and must land on an
//   enclosing level. Blank and comment-only lines are ignored. Inside
//   ( ) and [ ] newlines are whitespace, so an expression may span lines.
//   A trailing `\` also joins the next line. Tabs are rejected in
//   indentation.
//
//   Closure bodies inside brackets: a closure's bar list that ends its
//   line inside ( ) or [ ] opens a layout island, so the body below is
//   laid out in blocks like anywhere else:
//
//       sig.subscribe(*|~sig|
//         if sig.upgrade() as s
//           print(s.get())
//       )
//
//   The island closes when a line comes back to the indentation of the
//   line the closure started on, or when the bracket around it closes;
//   its open blocks end there. The line that closes it starts with that
//   bracket, at the indentation of the line that opened the bracket; a
//   bracket that closes it anywhere else is recorded (`layouts`), and
//   reported once the source parses.
//
// Position
//   Whitespace inside an expression never picks a form. A character that
//   both starts and continues an operand (`<x` and `a < b`, `f(x)` and
//   `(x)`, `?T` and `T?`, `.red` and `a.b`) is one token, and the parser
//   tells the forms apart by where it stands. The lexer still reads
//   position where the parser cannot: after a value (a name, the type
//   `error`, a literal, `)`, `]`, or a `?` / `!` suffix) a character
//   continues it; anywhere else it starts an operand, as a prefix:
//
//     `|x| ...` starts a closure's bar list; after a value `|` is
//     bitwise or.
//
//     A prefix sigil touches its operand: `- b` and `< x` are errors,
//     so `a <- b` is not quietly `a < -b`. After a type's `]` the
//     parser decides (`[2]?T`), and the Parser wrapper checks the touch.
//
//     Spacing never picks a form, but spacing that reads as another
//     form is wrong: an infix operator has the same spacing on both
//     sides (`a < b`, `a<b`, never `a <b`), a postfix `?` or `!` touches
//     what it follows, a member `.` touches both sides (a chain may go
//     on at the start of the next line inside brackets), an enum
//     literal's `.` touches its name, and a range's `..` with one bound
//     touches it. The lexer records each such operator (`spacings`);
//     the Parser wrapper reports them once the source parses, so that a
//     parse error is the one reported.
//
//   Token boundaries still matter, as in `!=` and `==`: `=!`, 0.6's
//   fixed binding, is still one token, so that it is rejected rather
//   than read as `= !`: `x =! e` where a binding starts is read as
//   `x = e` (its fix); `x =!y`, which may mean `x = !y`, and any other
//   `=!` (`if x =! y`, which may mean `!=`) are errors.
//
// `if`
//   After `return`/`break`/`continue` or a value, `if` is a postfix guard
//   (`return x if done`), or the inline ternary when an `else` follows on
//   the same logical line (`a if c else b`). Elsewhere it opens a block.
//
// `of`
//   After a value directly inside [ ], `of` separates a fill literal's
//   count from its element (`[n of x]`). Elsewhere it is a name.
//
// `obj`
//   At the start of a statement (after any `pub`), when a name follows
//   it, `obj` starts a type declaration (`obj Point`). Elsewhere it is a
//   name (`obj = 5`, `obj.x`, `f(obj: 1)`), and so is `struct`.
//
// A leading `.`
//   A line that starts with `.` and a name, indented deeper than its
//   statement, continues that statement (`continuesChain`). The
//   statement must be complete and open no block, so `match` arms and
//   the members of a type are unchanged.
//
// `unique`, `from`, `static`
//   Names to the lexer: the parser reads each as a keyword where its
//   state takes it (rig.grammar, `@keywords`).
//
// `..`
//   Before `]` (past any line break, which is whitespace inside
//   brackets), `..` ends an open range (`xs[a..]`, `xs[..]`):
//   DOTDOT_OPEN, so the expression before it ends there.

pub const Lexer = struct {
    base: BaseLexer,

    // Indentation: `levels[0..depth]` are the enclosing block columns.
    levels: [max_indent_depth]u32 = undefined,
    depth: u32 = 0,
    /// Per depth: the current line there opened a block that `else` may
    /// continue (it has a block `if`, `while`, or `for`). An `else` after
    /// any other block (a match arm) is a new line.
    takes_else: [max_indent_depth + 1]bool = @splat(false),
    /// Per depth: the block is the member list of an object, enum, or
    /// error set, where a keyword may name a field or method.
    in_members: [max_indent_depth + 1]bool = @splat(false),
    /// Per depth: the block is the arm list of a `match`, where each line
    /// is an arm and a deeper line is its body.
    in_arms: [max_indent_depth + 1]bool = @splat(false),
    /// The first token of the current statement, after any `pub`, and
    /// where it starts.
    line_head: TokenCat = .eof,
    /// The logical line has a token that opens a block (`fun`, `if`,
    /// `match`, `obj`, ...), wherever it stands: `x = match c` opens one
    /// as `match c` does.
    line_opens: bool = false,
    /// The line has a `match`, so the block it opens holds arms.
    line_match: bool = false,
    head_pos: u32 = 0,
    /// The position of the last postfix `if` guard, which ends its
    /// statement: a deeper line after it is reported at it.
    guard_pos: ?u32 = null,
    column: u32 = 0,
    pending_outdents: u32 = 0,
    pending_newline: bool = false,
    pending_pos: u32 = 0,

    // Positions of the open ( and [; newlines inside them are whitespace.
    brackets: [max_nesting]u32 = undefined,
    nesting: u32 = 0,

    /// Category of the last token returned.
    last_cat: TokenCat = .eof,
    /// Where the last token starts.
    last_pos: u32 = 0,
    /// The last token ends an operand (`isValue`, or a `?` / `!` suffix
    /// after one), so a character after it continues the operand.
    after_value: bool = false,
    /// The last token is a `$` that declares a statement's label; the
    /// name after it is the label.
    label_sigil: bool = false,
    /// The last token is the name of a label being declared: its `:`
    /// is next, and it ends no operand.
    label_name: bool = false,
    /// The last token is a label's `:` (`$outer:`): a statement starts
    /// after it.
    after_label: bool = false,
    /// The last token is the label of a jump (`break $outer`): what
    /// follows it starts the jump's value, and ends no operand.
    after_jump_label: bool = false,
    /// The category of the token before the last one.
    last2_cat: TokenCat = .eof,
    /// The last token is a symbol's `:`: the word after it is the
    /// symbol's name, a keyword too (`:if`).
    symbol_name: bool = false,
    /// The operators whose spacing breaks the rule (an infix operator
    /// has the same spacing on both sides; a postfix, a member `.`, and a
    /// range's open end touch what they join), and the closure bodies
    /// laid out below their bar lists that end anywhere but on a line of
    /// their own: the first `max_layouts` of them, reported once the
    /// source parses (`Parser.layoutMessage`).
    layouts: [max_layouts]Layout = undefined,
    layout_count: u32 = 0,
    /// Where set, another language's operator that Rig spells as a word
    /// is read as that word, and the parse goes on (`&&` as `and`, `||`
    /// after a value as `or`), each recorded here; null, each is an error
    /// that ends the parse. The module graph sets it, and reports each
    /// recorded token as an error that carries its fix, which the check
    /// resolved (`sema.check`, src/fixits.zig). Kept outside the lexer,
    /// which the parser copies.
    fixes: ?*Fixes = null,
    /// No character of `clean_from..clean_to` is one a source may hold
    /// only as an escape, whatever text or comment it is in: each is
    /// ASCII, visible, or a blank (`nextMark`). A text or comment inside
    /// the range holds no hidden character, so only one that reaches
    /// past it is scanned (`mayHide`, `hidden`), and the first scan of
    /// an ASCII source runs to its end once. Found as the lexer reads,
    /// never at `init`, so a lexer made to read a few tokens again scans
    /// nothing. Of the source, not of the lexer's place, so a copy the
    /// parser rewinds to keeps it true.
    clean_from: u32 = 0,
    clean_to: u32 = 0,
    /// The bracket nesting of the `while` header being lexed, whose first
    /// `:` there starts the step; null outside one.
    while_header: ?u32 = null,
    /// Start and end of the last real (non-layout) token; an unexpected
    /// end of block or file is reported at its end.
    prev_pos: u32 = 0,
    prev_end: u32 = 0,
    prev_cat: TokenCat = .eof,
    /// The real token before that one, which a parse error's hint reads.
    before_cat: TokenCat = .eof,
    before_pos: u32 = 0,
    /// Position of the `|` that closes the bar list being lexed.
    capture_close: ?u32 = null,
    /// The last token closed a closure's bar list.
    closed_bars: bool = false,
    /// Layout islands: closure bodies laid out inside brackets, innermost
    /// last.
    islands: [max_islands]Island = undefined,
    island_count: u32 = 0,
    /// A token held back until pending OUTDENTs are returned.
    pending_token: ?Token = null,
    /// Where the name after an `@` touching it starts (`@hits`): the
    /// next token is a `.` there, which makes `@hits` the member access
    /// `@ . hits`.
    member_dot: ?u32 = null,
    /// A module of several files, joined: where each file but the last
    /// ends in the source, ascending. Each file closes its own blocks and
    /// brackets: no token is read across an end while a bracket is open,
    /// and a file's first line is not indented.
    ends: []const u32 = &.{},
    /// The index in `ends` of the end of the file being read.
    file: u32 = 0,

    /// The slot of a template being lexed (`` `a{x}b` ``): the bracket
    /// nesting outside it, where its `}` closes it and the template's
    /// text goes on. Templates do not nest, so one is open at most.
    slot: ?Slot = null,
    /// A run-time part of the slot's format spec being lexed (`{w}` of
    /// `{x:>{w}}`): the nesting where its `}` closes it and the spec
    /// goes on.
    spec_part: ?u32 = null,
    /// The template over several lines being lexed, whose text may span
    /// lines (`Block`).
    block: ?Block = null,

    /// Why the last `.err` token was produced.
    err: LexError = .none,

    pub const max_indent_depth = 64;
    pub const max_nesting = 512;
    pub const max_islands = 32;
    pub const max_layouts = 32;
    pub const max_fixes = 64;

    /// A token read as its new spelling (`fixes`): where it is, and the
    /// error it would otherwise be.
    pub const Fix = struct { pos: u32, len: u32, err: LexError };

    /// The tokens read as their new spelling, the first `max_fixes`; one
    /// past them ends the parse as the error it is.
    pub const Fixes = struct {
        list: [max_fixes]Fix = undefined,
        len: u32 = 0,

        pub fn items(self: *const Fixes) []const Fix {
            return self.list[0..self.len];
        }
    };

    /// A closure body laid out inside brackets. Its blocks sit on the
    /// layout stack above `depth`; `column` is the indentation of the
    /// line the closure starts on, and the layout state to restore is
    /// `depth` / `outer_column`.
    const Island = struct { nesting: u32, depth: u32, column: u32, outer_column: u32 };

    /// An open slot: `open` is its `{`, `nesting` the bracket nesting
    /// around it.
    const Slot = struct { open: u32, nesting: u32 };

    /// An operator whose spacing, or a closure body whose layout, breaks
    /// the rule, at `pos`.
    pub const Layout = struct {
        pos: u32,
        len: u32,
        kind: Kind,
        /// For a closure body: the indentation of the line that opened
        /// the bracket around it, where its closing bracket goes.
        column: u32 = 0,

        pub const Kind = enum {
            /// An infix operator with whitespace before it only (`a <b`).
            infix_before,
            /// An infix operator with whitespace after it only (`a< b`).
            infix_after,
            /// A postfix `?` or `!` apart from what it follows (`f() !`).
            postfix,
            /// A member `.` with whitespace beside it (`w . get()`).
            member,
            /// An enum literal's `.` apart from its name (`. red`).
            enum_dot,
            /// A range's `..` apart from its only bound (`.. b`, `a ..]`).
            range_end,
            /// A call's or index's bracket apart from what it follows
            /// (`f (x)`, `xs [0]`).
            call_bracket,
            /// The bracket around a closure body laid out below its bar
            /// list closes on the body's last line (`print(x))`).
            closure_hanging,
            /// The line that ends such a body starts with something other
            /// than that bracket (`, 1)`).
            closure_close,
            /// It starts with the bracket, at another indentation than
            /// the line that opened the bracket.
            closure_indent,
        };
    };

    pub const LexError = enum {
        none,
        bad_char,
        unterminated_string,
        tab_indent,
        bad_dedent,
        first_line_indented,
        indent_too_deep,
        nesting_too_deep,
        islands_too_deep,
        and_operator,
        or_operator,
        or_fallback,
        power_operator,
        increment,
        decrement,
        slash_comment,
        self_dot,
        dollar_detached,
        dollar_stray,
        label_sigil,
        label_keyword,
        label_decl,
        label_touch,
        symbol_detached,
        symbol_name,
        symbol_long,
        control_in_string,
        lone_cr,
        leading_zero,
        radix_case,
        bad_number,
        fixed_touch,
        fixed_bind,
        fixed_other,
        detached_prefix,
        semicolon,
        brace,
        two_markers,
        repeated_marker,
        marker_before_pub,
        matches_paren,
        matches_list,
        template_no_slot,
        template_unclosed,
        template_empty,
        template_ticks,
        template_tagged,
        template_brace,
        template_control,
        template_join,
        slot_empty,
        slot_line,
        slot_colon,
        brace_fill,
        slot_comment,
        slot_template,
        slot_show_space,
        slot_show_after,
        template_long,
        block_shallow,
        block_tab,
        block_unclosed,
        block_long,
        hidden_text,
        hidden_raw,
        hidden_comment,
        hidden_code,
        blank_code,

        /// A character that shows nothing or reorders the text around
        /// it, in a place (`hiddenIn`), or a space past ASCII in code:
        /// its message names it (`sema.lexErrorMessage`).
        pub fn isHidden(e: LexError) bool {
            return switch (e) {
                .hidden_text, .hidden_raw, .hidden_comment, .hidden_code, .blank_code => true,
                else => false,
            };
        }

        pub fn message(e: LexError) []const u8 {
            return switch (e) {
                .none => "invalid token",
                .bad_char => "invalid character",
                .unterminated_string => "unterminated string",
                .control_in_string => "control character in a string; write it as an escape (`\\t`, `\\n`) in a double-quoted string",
                .lone_cr => "carriage return without a line feed; end lines with `\\n` or `\\r\\n`",
                .leading_zero => "a decimal number has no leading zero",
                .radix_case => "radix prefixes are lowercase: `0x`, `0b`, `0o`",
                .bad_number => "malformed number; `_` may separate digits, and a space or an operator ends a number",
                .fixed_touch => "Rig has no `=!`; write `x = !y` to make a write view of `y`",
                .fixed_bind => "Rig has no `=!`; a binding is `x = e`",
                .fixed_other => "Rig has no `=!`; a binding is `x = e`, and not equal is `!=`",
                .detached_prefix => "a prefix sigil touches its operand",
                .semicolon => "unexpected `;`",
                .brace => "Rig has no braces: a block is the lines indented under its header",
                .tab_indent => "tab in indentation; indent with spaces",
                .bad_dedent => "indentation does not match any enclosing block",
                .first_line_indented => "unexpected indentation",
                .indent_too_deep => "indentation is nested too deeply",
                .nesting_too_deep => "brackets are nested too deeply",
                .islands_too_deep => "closures laid out inside brackets are nested too deeply",
                .and_operator => "`&&` is not a Rig operator; use `and`",
                .or_operator => "`||` is not a Rig operator; use `or`, or `??` for an optional's fallback",
                .or_fallback => "`||` is not a Rig operator; a fallback value for an optional is written with `??`: `x ?? 0`",
                .power_operator => "`**` is not a Rig operator; an integer's exact power is `n.pow(k)`, and a Float's `math.pow(x, y)`",
                .increment => "Rig has no `++`; write `x += 1`",
                .decrement => "Rig has no `--`; write `x -= 1`",
                .slash_comment => "comments start with `#`; Rig has no `//` or `/* */` comments",
                .self_dot => "a member of self is written `@name`, the name touching the `@`",
                .dollar_detached => "`$` touches the name after it: a builtin call is written `$size(T)`, a label `$outer:` (`break $outer`)",
                .label_sigil => "a labeled `loop` takes a sigil only after `=` or `return`: as a function's last value, put `return` before the sigil, or leave the sigil out and put it on each value a `break` gives",
                .dollar_stray => "`$name` is a builtin call, `$size(T)`, with the name touching its `(`, or a label: `$outer:` where a statement starts, and `break $outer` or `continue $outer`",
                .label_keyword => "a keyword is not a label name",
                .label_decl => "a label is declared with a `:` touching its name: `$outer: for ...`, or `$outer:` on a line of its own over the block it names",
                .label_touch => "a jump's label ends at its name: put a space before the value, `break $outer -1`",
                .symbol_detached => "a prefix `:` touches its operand: a symbol is written `:width`",
                .symbol_name => "a symbol is `:` and a name: `:width`, `:content-type`",
                .symbol_long => "a symbol's name is too long",
                .marker_before_pub => "`pub` comes before a function's marker: write `pub inline fun` or `pub called fun`",
                .repeated_marker => "a function's marker is written once",
                .two_markers => "a function takes one marker: `inline` (inline it at every call) or `called` (keep every call a call), which contradict each other",
                .matches_paren => "write `matches (`: alternatives follow `matches` after a space",
                .matches_list => "put alternatives in parentheses: `matches (.a, .b)`",
                .template_no_slot => "a template has a slot; fixed text is written in double quotes, `\"…\"`",
                .template_unclosed => "unterminated template: it ends with a backtick on its line",
                .template_empty => "an empty template ``` `` ``` is reserved; empty text is `\"\"`",
                .template_ticks => "two backticks together are reserved; a backtick in a template is written `\\``",
                .template_tagged => "a name touching a backtick is reserved for tagged templates; put a space or a bracket between them",
                .template_brace => "a lone `}` in a template; write a brace as `\\}`",
                .template_control => "control character in a template; write it as an escape (`\\t`, `\\n`)",
                .template_join => "a `\\` at the end of a line of text is reserved for joining lines",
                .slot_empty => "an empty slot; a slot holds an expression, `{x}`, or `{=x}` to show it",
                .slot_line => "a slot ends on its template's line: close it with `}`",
                .slot_colon => "a run-time part of a format spec, `{w}` in `{x:>{w}}`, is a width or a precision; put an expression with a `:` in parentheses",
                .brace_fill => "a brace is no fill: a format spec's braces are its slot's end and its run-time parts, and a spec takes no escapes",
                .slot_comment => "a slot holds no `#`; a template's text ends with its backtick",
                .slot_template => "a template inside a slot is reserved; build the inner text first",
                .slot_show_space => "the show form is written `{=x}`, the `=` touching the `{`",
                .slot_show_after => "a slot shows its expression as `{=x}`, with the `=` first",
                .template_long => "a template's text between two slots is longer than 65534 bytes",
                .block_shallow => "this line is less indented than the text's closer, whose column is the margin",
                .block_tab => "a tab in the margin of text over several lines; indent with spaces",
                .block_unclosed => "unterminated text: text over several lines ends with its opener, `\"\"\"` or `'''`",
                .block_long => "text over several lines is longer than 65534 bytes",
                .hidden_text => "a hidden character in text; write it as an escape",
                .hidden_raw => "a hidden character in single-quoted text, which takes no escape; write the text in double quotes, with the character's escape",
                .hidden_comment => "a hidden character in a comment; delete it",
                .hidden_code => "a hidden character; delete it",
                .blank_code => "a space past ASCII in code; write a plain space",
            };
        }
    };

    pub fn init(source: []const u8) Lexer {
        var lexer: Lexer = .{ .base = BaseLexer.init(source) };
        if (std.mem.startsWith(u8, source, "\xEF\xBB\xBF")) lexer.base.pos = 3; // a UTF-8 byte order mark
        return lexer;
    }

    pub fn next(self: *Lexer) Token {
        const tok = self.produce();
        self.after_label = tok.cat == .label_colon;
        self.label_name = self.label_sigil and tok.cat == .ident;
        self.label_sigil = tok.cat == .label and !isLabelJump(self.last_cat);
        self.after_jump_label = tok.cat == .ident and self.last_cat == .label and isLabelJump(self.last2_cat);
        self.after_value = !self.label_name and !self.after_jump_label and (isValue(tok.cat) or (self.after_value and (tok.cat == .question or tok.cat == .not_sym)));
        self.last2_cat = self.last_cat;
        self.last_cat = tok.cat;
        self.last_pos = tok.pos;
        switch (tok.cat) {
            .newline, .indent, .outdent => {
                self.line_opens = false;
                self.line_match = false;
            },
            else => {},
        }
        switch (tok.cat) {
            .@"while" => self.while_header = self.nesting,
            .newline, .indent, .outdent, .eof, .step_colon => self.while_header = null,
            else => {},
        }
        if (tok.len > 0 and tok.cat != .err) { // a real token, not layout
            self.before_cat = self.prev_cat;
            self.before_pos = self.prev_pos;
            self.prev_cat = tok.cat;
            self.prev_pos = tok.pos;
            self.prev_end = endOf(&self.base, tok);
        }
        if (self.closed_bars) {
            self.closed_bars = false;
            if (self.nesting > 0 and !self.inIsland() and self.lineEndsAfter()) {
                if (self.island_count == max_islands) return self.fail(.islands_too_deep, tok.pos);
                const column = self.lineIndent(tok.pos);
                self.islands[self.island_count] = .{ .nesting = self.nesting, .depth = self.depth, .column = column, .outer_column = self.column };
                self.island_count += 1;
                self.column = column;
            }
        }
        return tok;
    }

    /// Newlines at the current bracket depth are layout: the innermost
    /// island is open at this depth.
    fn inIsland(self: *const Lexer) bool {
        return self.island_count > 0 and self.islands[self.island_count - 1].nesting == self.nesting;
    }

    /// Nothing but a comment follows on the current line.
    fn lineEndsAfter(self: *const Lexer) bool {
        var probe = self.base;
        var t = probe.next();
        if (t.cat == .comment) t = probe.next();
        return t.cat == .newline or t.cat == .eof;
    }

    /// Indentation of the line containing `pos`.
    fn lineIndent(self: *const Lexer, pos: u32) u32 {
        var start = pos;
        while (start > 0 and self.base.source[start - 1] != '\n') start -= 1;
        var p = start;
        while (p < self.base.source.len and self.base.source[p] == ' ') p += 1;
        return p - start;
    }

    /// Close the innermost island: its open blocks end here. Returns the
    /// first OUTDENT, with the rest pending and `after` held back, or
    /// null when no block was open.
    fn closeIsland(self: *Lexer, pos: u32, after: ?Token) ?Token {
        self.island_count -= 1;
        const island = self.islands[self.island_count];
        const open = self.depth - island.depth;
        self.depth = island.depth;
        self.column = island.outer_column;
        if (open == 0) return null;
        self.pending_outdents = open - 1;
        self.pending_pos = pos;
        self.pending_newline = false;
        self.pending_token = after;
        return synthetic(.outdent, pos);
    }

    fn produce(self: *Lexer) Token {
        if (self.pending_outdents > 0) {
            self.pending_outdents -= 1;
            return synthetic(.outdent, self.pending_pos);
        }
        if (self.pending_newline) {
            self.pending_newline = false;
            return synthetic(.newline, self.pending_pos);
        }
        if (self.pending_token) |t| {
            self.pending_token = null;
            return self.classify(t);
        }
        if (self.member_dot) |pos| {
            self.member_dot = null;
            return synthetic(.dot, pos);
        }

        while (true) {
            const tok = self.base.next();
            if (self.slot != null) switch (tok.cat) {
                .comment => return self.fail(.slot_comment, tok.pos),
                .skip, .newline, .eof => return self.fail(.slot_line, self.slot.?.open),
                else => {},
            };
            switch (tok.cat) {
                // A comment past the clean range is read out of line
                // (`afterComment`), which keeps this loop small.
                .comment => if (self.mayHide(tok.pos, tok.pos +% tok.len)) return self.afterComment(tok) else continue,
                .skip => continue, // `\` line continuation
                .newline => {
                    if (!self.inIsland() and (self.nesting > 0 or self.last_cat == .eof)) continue;
                    return self.lineBreak(tok);
                },
                .eof => return self.endOfInput(tok),
                else => {},
            }
            if (self.last_cat == .eof and tok.pre > 0) return self.firstLineIndented(tok);
            if (self.crossesFile(tok.pos)) {
                if (self.nesting > 0) return self.endOfFile();
                if (self.last_cat != .eof) {
                    // The file ended with no line break (a `\` before its
                    // end): its last line ends there.
                    return self.lineBreak(synthetic(.newline, self.ends[self.file]));
                }
                // The files before this token hold none.
                while (self.crossesFile(tok.pos)) self.file += 1;
            }
            return self.classify(tok);
        }
    }

    fn synthetic(cat: TokenCat, pos: u32) Token {
        return .{ .cat = cat, .pre = 0, .pos = pos, .len = 0 };
    }

    /// Whether `tok`, which is the error `e`, is read as its new
    /// spelling (`fixes`), and recorded.
    /// Which error 0.6's `=!` at `tok` is: `fixed_bind` where it binds
    /// (`x =! e`, `x: T =! e`, `new x =! e`, `q, r =! f()`, a blank on
    /// each side, the statement's head a name), `fixed_touch` where a
    /// name or `(` touches it (`x =!y`, `x = !y`?), else `fixed_other`.
    fn fixedAssign(self: *const Lexer, tok: Token) LexError {
        const after = self.charAfter(tok);
        if (!isBlank(after)) return if (isIdentStart(after) or after == '(' or after == '@') .fixed_touch else .fixed_other;
        const blank_before = tok.pos > 0 and isBlank(self.base.source[tok.pos - 1]);
        const binds = blank_before and self.nesting == 0 and (self.line_head == .ident or self.line_head == .new);
        return if (binds) .fixed_bind else .fixed_other;
    }

    fn readFix(self: *Lexer, e: LexError, tok: Token) bool {
        const fixes = self.fixes orelse return false;
        if (fixes.len == max_fixes) return false;
        fixes.list[fixes.len] = .{ .pos = tok.pos, .len = tok.len, .err = e };
        fixes.len += 1;
        return true;
    }

    /// Each character of `start..end`, text or a comment, that a source
    /// holds only as an escape (`hiddenIn`), the error `e`: read as
    /// written and recorded (`readFix`), since it changes nothing the
    /// lexer reads, or, past the first `max_fixes` or with no `fixes`,
    /// the error that ends the parse. Never inlined: the lexer's hot loops
    /// that call it stay small.
    noinline fn hidden(self: *Lexer, start: u32, end: u32, e: LexError) ?Token {
        const src = self.base.source;
        if (!self.mayHide(start, end)) return null;
        // The characters from `start` to the next that may be hidden are
        // clean, for every text or comment after this one up to it too.
        const mark = nextMark(src, start);
        self.clean_from = start;
        self.clean_to = mark;
        if (end <= mark) return null;
        var p = mark;
        while (hiddenIn(src, p, start, end)) |at| {
            if (!self.readFix(e, .{ .cat = .err, .pre = 0, .pos = at.pos, .len = @intCast(at.len) })) return self.fail(e, at.pos);
            p = at.pos + at.len;
        }
        return null;
    }

    /// The token after comment `tok`, past the clean range: the error of
    /// a character in it that the source holds only as an escape, or
    /// the next token.
    noinline fn afterComment(self: *Lexer, tok: Token) Token {
        @branchHint(.cold);
        if (self.hidden(tok.pos + 1, tok.pos + @as(u32, @intCast(self.base.text(tok).len)), .hidden_comment)) |bad| return bad;
        return self.produce();
    }

    /// Whether `start..end` may hold a hidden character: it reaches out
    /// of the range known clean. A token of
    /// 65535 bytes or more (`len` 65535) wraps `end` around, or passes
    /// `clean_to`, so it is scanned.
    inline fn mayHide(self: *const Lexer, start: u32, end: u32) bool {
        return start < self.clean_from or end > self.clean_to or end < start or end -% start >= 0xFFFF;
    }

    /// `hidden` in the text of string token `t`, inside its quotes, one
    /// or three on each side: double quotes take escapes, single do not.
    noinline fn hiddenInText(self: *Lexer, t: Token, quotes: u32) ?Token {
        const end = t.pos + @as(u32, @intCast(self.base.text(t).len));
        return self.hidden(t.pos + quotes, end - quotes, if (t.cat == .string_dq) .hidden_text else .hidden_raw);
    }

    fn fail(self: *Lexer, e: LexError, pos: u32) Token {
        self.err = e;
        // A template the error is in ends there, so a tolerant reader
        // (the language server) goes on lexing code.
        self.slot = null;
        self.spec_part = null;
        self.block = null;
        return .{ .cat = .err, .pre = 0, .pos = pos, .len = 0 };
    }

    /// The first token of the file is indented: with a tab, or spaces.
    fn firstLineIndented(self: *Lexer, tok: Token) Token {
        const src = self.base.source;
        var start = tok.pos;
        while (start > 0 and (src[start - 1] == ' ' or src[start - 1] == '\t')) start -= 1;
        if (std.mem.findScalar(u8, src[start..tok.pos], '\t')) |tab| return self.fail(.tab_indent, start + @as(u32, @intCast(tab)));
        return self.fail(.first_line_indented, tok.pos);
    }

    // -------------------------------------------------------------------------
    // Layout
    // -------------------------------------------------------------------------

    /// A newline outside brackets: find the next line with content and
    /// turn its indentation into NEWLINE, INDENT, or OUTDENTs.
    fn lineBreak(self: *Lexer, nl: Token) Token {
        const src = self.base.source;
        var line: u32 = endOf(&self.base, nl);
        while (true) {
            var p = line;
            var tab: ?u32 = null;
            while (p < src.len and (src[p] == ' ' or src[p] == '\t')) : (p += 1) {
                if (src[p] == '\t' and tab == null) tab = p;
            }
            if (p >= src.len) {
                self.base.pos = @intCast(src.len);
                return self.endOfInput(synthetic(.eof, @intCast(src.len)));
            }
            switch (src[p]) {
                '\n' => {
                    line = p + 1;
                    continue;
                },
                '\r' => if (p + 1 < src.len and src[p + 1] == '\n') {
                    line = p + 2;
                    continue;
                },
                '#' => {
                    const hash = p;
                    p = lineEnd(src, p);
                    if (self.mayHide(hash + 1, p)) {
                        @branchHint(.unlikely);
                        if (self.hidden(hash + 1, p, .hidden_comment)) |bad| return bad;
                    }
                    line = p;
                    continue;
                },
                else => {},
            }
            if (tab) |t| return self.fail(.tab_indent, t);
            if (self.crossesFile(p)) {
                if (self.nesting > 0) return self.endOfFile();
                self.file += 1;
                while (self.crossesFile(p)) self.file += 1;
                if (p > line) return self.fail(.first_line_indented, @intCast(p));
                // A block of the file before closes; no `else` continues it.
                self.takes_else = @splat(false);
            }
            self.base.pos = line;
            // Back at the closure's own line: the island ends and the
            // bracketed expression continues.
            if (self.inIsland() and p - line <= self.islands[self.island_count - 1].column) {
                self.checkIslandClose(p, p - line);
                return self.closeIsland(p, null) orelse self.produce();
            }
            if (p - line > self.column and self.continuesChain(src, p)) {
                self.base.pos = @intCast(p);
                return self.produce();
            }
            return self.indentTo(p - line, p, nl);
        }
    }

    /// The line at `p`, indented deeper than its statement, starts with
    /// a member access (`.name`) and continues the expression statement
    /// above it. That statement is complete (its last token ends an
    /// operand) and its line opens no block (it has none of the tokens
    /// that open one), and it is not an arm or a member, whose deeper
    /// `.variant` line is the body. Blank and comment lines between two chain lines are skipped
    /// before this is asked, so they do not end the chain.
    fn continuesChain(self: *const Lexer, src: []const u8, p: usize) bool {
        if (src[p] != '.' or p + 1 >= src.len or !isIdentStart(src[p + 1])) return false;
        if (!self.after_value or self.nesting > 0 or self.line_opens) return false;
        return !self.in_members[self.depth] and !self.in_arms[self.depth];
    }

    fn indentTo(self: *Lexer, width: u32, pos: u32, nl: Token) Token {
        if (width > self.column) {
            if (self.depth == max_indent_depth) return self.fail(.indent_too_deep, pos);
            self.levels[self.depth] = self.column;
            self.depth += 1;
            self.column = width;
            self.takes_else[self.depth] = false;
            self.in_arms[self.depth] = self.line_match;
            self.in_members[self.depth] = switch (self.line_head) {
                .obj, .api, .add => true,
                else => false,
            } or switch (self.line_head) {
                .@"enum", .@"error" => true,
                else => false,
            };
            return synthetic(.indent, pos);
        }
        if (width == self.column) {
            self.takes_else[self.depth] = false;
            return nl;
        }

        var closed: u32 = 0;
        while (self.column > width) {
            if (self.depth == 0) return self.fail(.bad_dedent, pos);
            self.depth -= 1;
            self.column = self.levels[self.depth];
            closed += 1;
        }
        if (self.column != width) return self.fail(.bad_dedent, pos);

        self.pending_outdents = closed - 1;
        self.pending_pos = pos;
        if (self.takes_else[self.depth] and self.startsWithElse(pos)) {
            self.pending_newline = false;
        } else {
            self.pending_newline = true;
            self.takes_else[self.depth] = false;
        }
        return synthetic(.outdent, pos);
    }

    /// The line at `pos` starts with `else`, which continues the block
    /// that just closed, so no NEWLINE separates them.
    fn startsWithElse(self: *const Lexer, pos: u32) bool {
        var probe = self.base;
        probe.pos = pos;
        const tok = probe.next();
        return tok.cat == .@"else";
    }

    /// Whether `pos` is past the end of the file being read.
    fn crossesFile(self: *const Lexer, pos: usize) bool {
        return self.file < self.ends.len and pos >= self.ends[self.file];
    }

    /// The file being read ends inside a bracket: the input ends there,
    /// and no token of the next file is read.
    fn endOfFile(self: *Lexer) Token {
        const end = self.ends[self.file];
        self.base.pos = @intCast(self.base.source.len);
        return self.endOfInput(synthetic(.eof, end));
    }

    fn endOfInput(self: *Lexer, eof: Token) Token {
        if (self.depth > 0) {
            self.pending_outdents = self.depth - 1;
            self.pending_pos = eof.pos;
            self.depth = 0;
            self.column = 0;
            return synthetic(.outdent, eof.pos);
        }
        return eof;
    }

    // -------------------------------------------------------------------------
    // Classification
    // -------------------------------------------------------------------------

    fn classify(self: *Lexer, tok: Token) Token {
        if (self.symbol_name) {
            self.symbol_name = false;
            return self.symbolName(tok);
        }
        // The bracket around an island closes on the body's last line:
        // so do the island's blocks. The bracket belongs on a line of its
        // own.
        if ((tok.cat == .rparen or tok.cat == .rbracket) and self.inIsland()) {
            const kind: Layout.Kind = if (self.startsLine(tok)) .closure_indent else .closure_hanging;
            self.recordLayout(.{ .pos = tok.pos, .len = 1, .kind = kind, .column = self.lineIndent(self.brackets[self.nesting - 1]) });
            if (self.closeIsland(tok.pos, tok)) |outdent| return outdent;
        }
        if (tok.cat == .backtick) return self.templateHead(tok);
        if (tok.cat == .string_dq or tok.cat == .string_sq) {
            if (self.textBlock(tok)) |t| {
                if (t.cat != .err and self.mayHide(t.pos, t.pos +% t.len)) {
                    @branchHint(.unlikely);
                    if (self.hiddenInText(t, 3)) |bad| return bad;
                }
                return t;
            }
            if (self.mayHide(tok.pos, tok.pos +% tok.len)) {
                @branchHint(.unlikely);
                if (self.hiddenInText(tok, 1)) |bad| return bad;
            }
        }
        if (self.spec_part) |part| if (self.nesting == part) {
            if (tok.cat == .rbrace) return self.specPiece(tok.pos, .tpl_spec_mid);
            if (tok.cat == .colon and !self.symbolColonAt(tok)) return self.fail(.slot_colon, tok.pos);
        };
        if (tok.cat == .rbrace) if (self.slot) |slot| if (self.nesting == slot.nesting) return self.templateText(tok.pos);
        if (self.slot) |slot| if (self.nesting == slot.nesting) {
            if (tok.cat == .colon and !self.symbolColonAt(tok)) return self.specPiece(tok.pos, .tpl_spec);
            if (self.slotError(tok)) |e| return self.fail(e, tok.pos);
        };
        const after_value = self.after_value;
        var out = tok;
        if (tok.cat == .assign and self.slot != null and (self.last_cat == .tpl_head or self.last_cat == .tpl_mid) and tok.pos == self.prev_end) {
            out.cat = .tpl_show;
            return out;
        }
        out.cat = switch (tok.cat) {
            .ident => if (self.misplacedMarker(tok)) |bad| return self.fail(bad.err, bad.pos) else if (self.isMatches(tok)) blk: {
                if (self.misplacedMatches(tok)) |bad| return self.fail(bad.err, bad.pos);
                break :blk .matches;
            } else self.classifyWord(tok),
            // An API object's braces join lines as brackets do.
            .lparen, .lbracket, .lbrace => blk: {
                if (self.nesting == max_nesting) return self.fail(.nesting_too_deep, tok.pos);
                self.brackets[self.nesting] = tok.pos;
                self.nesting += 1;
                break :blk tok.cat;
            },
            .rparen, .rbracket, .rbrace => blk: {
                if (self.nesting > 0) self.nesting -= 1;
                break :blk tok.cat;
            },
            .at => if (self.selfMember(tok)) |err| return self.fail(err, tok.pos) else .ident,
            .dollar => switch (self.classifyDollar(tok)) {
                .cat => |cat| cat,
                .err => |err| return self.fail(err, tok.pos),
            },
            .bar => if (self.isCaptureBar(tok, after_value)) .bar_capture else .bar,
            .and_sym => if (self.readFix(.and_operator, tok)) .@"and" else return self.fail(.and_operator, tok.pos),
            // `||` where an operand starts is an empty closure bar list.
            .or_sym => if (!after_value) blk: {
                self.closed_bars = true;
                break :blk .bar_empty;
            } else if (self.literalFollows())
                return self.fail(.or_fallback, tok.pos)
            else if (self.readFix(.or_operator, tok)) .@"or" else return self.fail(.or_operator, tok.pos),
            .slash => if (self.charAfter(tok) == '/' or self.charAfter(tok) == '*') return self.fail(.slash_comment, tok.pos) else .slash,
            .power => return self.fail(.power_operator, tok.pos),
            // 0.6's fixed binding, `x =! e`, is `x = e`; `x =!y` may be
            // `x = !y`, a write view; any other `=!` (`if x =! y`) may
            // be `!=`.
            .fixed_assign => switch (self.fixedAssign(tok)) {
                .fixed_bind => if (self.readFix(.fixed_bind, tok)) .assign else return self.fail(.fixed_bind, tok.pos),
                else => |e| return self.fail(e, tok.pos),
            },
            // `xs[a..]`: an open range ends at the `]`.
            .dotdot => if (self.nextJoined().cat == .rbracket) .dotdot_open else .dotdot,
            .colon => if (self.label_name) .label_colon else switch (self.classifyColon(tok, after_value)) {
                .cat => |cat| cat,
                .err => |err| return self.fail(err.err, err.pos),
            },
            // `get(k) ?? return none`: a jump as the fallback.
            .nullish => if (self.nextIsJump()) .nullish_jump else .nullish,
            .ampersand => if (self.isTaskAmp(tok)) .task_amp else .ampersand,
            // `if f() as a, b`: a `,` after `as name` outside brackets
            // joins the names `as` binds. Inside brackets a `,` after
            // `x as a` separates arguments or elements, unless names and
            // a ternary's `else` follow (`f(a + b if g() as a, b else 0)`).
            .comma => if (self.last_cat == .ident and (self.last2_cat == .as or self.last2_cat == .as_comma) and (self.nesting == 0 or namesThenElse(self.base))) .as_comma else .comma,
            .err => return self.lexError(tok),
            else => if (isKeyword(tok.cat)) self.classifyKeyword(tok) else tok.cat,
        };
        // A jump's label ends at its name: a value after it stands apart
        // (`break $outer -1`, not `break $outer-1`).
        if (self.after_jump_label and tok.pos == self.prev_end and startsOperand(tok.cat)) return self.fail(.label_touch, tok.pos);
        // A prefix sigil touches its operand (`-b`, `<x`, `*T`); `i++`
        // is no increment.
        if (!after_value and isSigil(tok.cat) and isSpace(self.charAfter(tok))) {
            const twice = tok.pos > 0 and self.base.source[tok.pos - 1] == self.base.source[tok.pos];
            if (twice and tok.cat == .plus) return self.fail(.increment, tok.pos - 1);
            if (twice and tok.cat == .minus) return self.fail(.decrement, tok.pos - 1);
            return self.fail(.detached_prefix, tok.pos);
        }
        if (self.layout_count < max_layouts) self.checkSpacing(tok, out.cat, after_value);
        switch (out.cat) {
            .@"if", .@"while", .@"for" => self.takes_else[self.depth] = true,
            else => {},
        }
        switch (out.cat) {
            .fun, .sub, .@"enum", .@"error", .@"if", .@"else", .@"while", .loop, .@"for", .match, .@"test", .raw, .@"extern", .drop, .obj, .api, .add => self.line_opens = true,
            else => {},
        }
        if (out.cat == .match) self.line_match = true;
        if (self.stmtStart() or self.last_cat == .@"pub") {
            self.line_head = out.cat;
            self.head_pos = tok.pos;
        }
        if (out.cat == .post_if) self.guard_pos = tok.pos;
        return out;
    }

    /// Record the first operator whose spacing breaks the rule:
    /// `after_value` says the token follows an operand, so it continues
    /// it (an infix operator, a postfix, a member `.`).
    fn checkSpacing(self: *Lexer, tok: Token, cat: TokenCat, after_value: bool) void {
        const src = self.base.source;
        const before = tok.pos > 0 and isSpaceBefore(src[tok.pos - 1]);
        const after = isSpace(self.charAfter(tok));
        const kind: ?Layout.Kind = switch (cat) {
            .question, .not_sym => if (after_value and before) .postfix else null,
            // A member may start a line inside brackets, continuing a
            // chain from the line before.
            .dot => if (after_value) (if ((before and !self.startsLine(tok)) or after) .member else null) else if (after) .enum_dot else null,
            .dotdot, .dotdot_eq => if (!after_value) (if (after) .range_end else null) else if (before != after) (if (before) .infix_before else .infix_after) else null,
            .dotdot_open => if (after_value and before) .range_end else null,
            .lparen, .lbracket => if (after_value and before and !self.startsLine(tok)) .call_bracket else null,
            else => if (after_value and isInfix(cat) and before != after) (if (before) .infix_before else .infix_after) else null,
        };
        if (kind) |k| self.recordLayout(.{ .pos = tok.pos, .len = endOf(&self.base, tok) - tok.pos, .kind = k });
    }

    fn recordLayout(self: *Lexer, layout: Layout) void {
        if (self.layout_count == max_layouts) return;
        self.layouts[self.layout_count] = layout;
        self.layout_count += 1;
    }

    /// The line at `pos`, `width` deep, ends a closure body laid out in
    /// the innermost island: it starts with the bracket around the body,
    /// at the indentation of the line that opened that bracket.
    fn checkIslandClose(self: *Lexer, pos: u32, width: u32) void {
        const open = self.brackets[self.nesting - 1];
        const closer: u8 = if (self.base.source[open] == '(') ')' else ']';
        const want = self.lineIndent(open);
        if (self.base.source[pos] != closer) {
            self.recordLayout(.{ .pos = pos, .len = 1, .kind = .closure_close, .column = want });
        } else if (width != want) {
            self.recordLayout(.{ .pos = pos, .len = 1, .kind = .closure_indent, .column = want });
        }
    }

    /// Only whitespace stands before `tok` on its line.
    fn startsLine(self: *const Lexer, tok: Token) bool {
        var p = tok.pos;
        while (p > 0) : (p -= 1) switch (self.base.source[p - 1]) {
            ' ', '\t', '\r' => {},
            '\n' => return true,
            else => return false,
        };
        return true;
    }

    /// `catch` before a jump, after any `|e|` (`f() catch return -1`),
    /// is CATCH_JUMP, whose handler takes the rest of the expression;
    /// before `|e|` and the end of the line, CATCH_BLOCK, whose handler
    /// is the block below; any other is CATCH, an operator on `??`'s
    /// level.
    fn catchCat(self: *const Lexer) TokenCat {
        var probe = self.base;
        var t = probe.next();
        var bars = false;
        if (t.cat == .bar) {
            _ = probe.next();
            if (probe.next().cat != .bar) return .@"catch";
            t = probe.next();
            bars = true;
        }
        return switch (t.cat) {
            .@"return", .@"break", .@"continue" => .catch_jump,
            .newline, .comment, .eof => if (bars) .catch_block else .@"catch",
            else => .@"catch",
        };
    }

    fn classifyKeyword(self: *const Lexer, tok: Token) TokenCat {
        const kw = tok.cat;
        if (kw != .@"if") return self.memberName(tok) orelse if (kw == .@"catch") self.catchCat() else kw;
        switch (self.last_cat) {
            .@"return", .@"break", .@"continue", .pass => return .post_if,
            else => {},
        }
        if (self.after_jump_label) return .post_if;
        if (!self.after_value) return .@"if";
        return if (self.elseFollows()) .ternary_if else .post_if;
    }

    fn classifyWord(self: *const Lexer, tok: Token) TokenCat {
        const word = self.base.text(tok);
        // A name before `:` inside ( ) names a keyword argument or a
        // payload field, `new` too (`O(new: 1)`, `.pp(new: x)`).
        if (self.argNameNext(tok)) return .kwarg_name;
        if (!mayClassify(word)) return .ident;
        if (std.mem.eql(u8, word, "new")) return if (self.stmtStart() and self.nextIsName()) .new else .ident;
        if (std.mem.eql(u8, word, "of") and self.isFillOf()) return .of;
        if (std.mem.eql(u8, word, "obj")) return if ((self.stmtStart() or self.last_cat == .@"pub") and self.nextIsName()) .obj else .ident;
        // `api` and `add` start a module-level declaration, and are
        // names everywhere else: `user.api`, `!set.add(x)`, `add = 2`.
        if (std.mem.eql(u8, word, "api")) return if (self.moduleDeclStart(true) and self.nextIsName()) .api else .ident;
        if (std.mem.eql(u8, word, "add")) return if (self.moduleDeclStart(true) and self.nextStartsType()) .add else .ident;
        // `open` before the `error` of a module-level declaration.
        if (std.mem.eql(u8, word, "open")) return if (self.moduleDeclStart(true) and self.nextIsError()) .open else .ident;
        if (isMarker(word)) {
            if (!(self.stmtStart() or self.last_cat == .@"pub") or !self.nextIsFunOrSub()) return .ident;
            return if (word[0] == 'i') .@"inline" else .called;
        }
        // `rarely` alone on its line starts the block it marks, a statement
        // following it there; `raw` alone on its line opens the block
        // indented below it; `pass` is a statement, which a guard may
        // follow (`pass if c`). Anywhere else each is a value: a body's
        // last line, an arm's value, a chain's head, a ternary's value.
        if (std.mem.eql(u8, word, "rarely")) return if (self.stmtStart() and self.last_cat != .fat_arrow and self.nextEndsLine() and self.nextLine(tok) == .same) .rarely else .ident;
        if (std.mem.eql(u8, word, "raw")) return if (self.stmtStart() and self.last_cat != .fat_arrow and self.nextEndsLine() and self.nextLine(tok) == .deeper) .raw else .ident;
        if (std.mem.eql(u8, word, "pass")) return if (self.stmtStart() and (self.nextEndsLine() or (self.nextCat() == .@"if" and !self.elseFollows()))) .pass else .ident;
        // `test "name"` declares a test; `extern zig "file.zig"` names Zig,
        // and `zig "..."` at a statement's start is the reserved inline form.
        if (std.mem.eql(u8, word, "test")) return if (self.moduleDeclStart(false) and self.nextIsString()) .@"test" else .ident;
        if (std.mem.eql(u8, word, "zig")) return if (self.last_cat == .@"extern" or (self.stmtStart() and self.nextIsString())) .zig else .ident;
        return .ident;
    }

    /// Where the next line that holds code starts, against the line of
    /// `tok`: deeper (a block below it, not a chain's `.` line), at the
    /// same depth (another statement of its block), or neither.
    fn nextLine(self: *const Lexer, tok: Token) enum { deeper, same, other } {
        const src = self.base.source;
        var start = tok.pos;
        while (start > 0 and src[start - 1] != '\n') start -= 1;
        var depth: usize = 0;
        while (start + depth < src.len and (src[start + depth] == ' ' or src[start + depth] == '\t')) depth += 1;
        var p = std.mem.findScalarPos(u8, src, tok.pos, '\n') orelse return .other;
        while (p < src.len) {
            p += 1;
            var q = p;
            while (q < src.len and (src[q] == ' ' or src[q] == '\t' or src[q] == '\r')) q += 1;
            if (q == src.len) return .other;
            if (src[q] == '\n' or src[q] == '#') {
                p = std.mem.findScalarPos(u8, src, q, '\n') orelse return .other;
                continue;
            }
            const d = q - p;
            if (d > depth) return if (src[q] == '.') .other else .deeper;
            return if (d == depth) .same else .other;
        }
        return .other;
    }

    /// The words `classifyWord` decides, each a keyword only in its place.
    const classified_words = [_][]const u8{ "new", "of", "obj", "api", "add", "inline", "called", "rarely", "raw", "pass", "test", "zig" };

    /// Whether `word` may be one of `classified_words`: each is two to six
    /// letters and starts with one of these, so most names leave at once.
    fn mayClassify(word: []const u8) bool {
        if (word.len < 2 or word.len > 6) return false;
        return switch (word[0]) {
            'a', 'c', 'i', 'n', 'o', 'p', 'r', 't', 'z' => true,
            else => false,
        };
    }

    comptime {
        for (classified_words) |w| if (!mayClassify(w)) @compileError("`mayClassify` turns away the contextual word " ++ w);
    }

    /// The next token is a string: a test's name, or a Zig file's.
    fn nextIsString(self: *const Lexer) bool {
        var probe = self.base;
        const t = probe.next();
        return t.cat == .string_dq or t.cat == .string_sq;
    }

    /// The next token ends the line: a newline, a comment, or the end.
    fn nextEndsLine(self: *const Lexer) bool {
        var probe = self.base;
        return switch (probe.next().cat) {
            .newline, .comment, .eof => true,
            else => false,
        };
    }

    /// The next token is `fun` or `sub`: a function's marker (`inline`,
    /// `called`) stands right before it.
    fn nextIsFunOrSub(self: *const Lexer) bool {
        var probe = self.base;
        const t = probe.next();
        return t.cat == .fun or t.cat == .sub;
    }

    /// A marker `tok` puts where a declaration cannot take it: a second
    /// one (`inline called fun f()`), since a function takes one, the same
    /// one again (`inline inline fun f()`), or one before `pub`
    /// (`inline pub fun f()`), which comes first.
    fn misplacedMarker(self: *const Lexer, tok: Token) ?struct { err: LexError, pos: u32 } {
        if (!isMarker(self.base.text(tok)) or !(self.stmtStart() or self.last_cat == .@"pub")) return null;
        var probe = self.base;
        const second = probe.next();
        const second_marks = second.cat == .ident and isMarker(probe.text(second));
        const t = if (second.cat == .@"pub" or second_marks) probe.next() else second;
        if (t.cat != .fun and t.cat != .sub) return null;
        if (second.cat == .@"pub") return .{ .err = .marker_before_pub, .pos = tok.pos };
        if (!second_marks) return null;
        const same = std.mem.eql(u8, probe.text(second), self.base.text(tok));
        return .{ .err = if (same) .repeated_marker else .two_markers, .pos = second.pos };
    }

    fn isMarker(word: []const u8) bool {
        return std.mem.eql(u8, word, "inline") or std.mem.eql(u8, word, "called");
    }

    /// `matches` after a value tests it against a pattern (`x matches
    /// .ready(r)`); anywhere else it is a name. After `from` and `keeps`,
    /// which the parser reads as words, a name stands.
    fn isMatches(self: *const Lexer, tok: Token) bool {
        if (!self.after_value or !std.mem.eql(u8, self.base.text(tok), "matches")) return false;
        if (self.last_cat != .ident) return true;
        const src = self.base.source;
        var end = self.last_pos;
        while (end < src.len and (std.ascii.isAlphanumeric(src[end]) or src[end] == '_')) end += 1;
        const last = src[self.last_pos..end];
        for ([_][]const u8{ "from", "keeps", "static", "once", "unique", "exact" }) |w| if (std.mem.eql(u8, last, w)) return false;
        return true;
    }

    /// Alternatives after `matches` are a list in parentheses after a
    /// space: `matches(` is never a call, and a pattern followed by `,`
    /// outside brackets, or by `, .name` inside them, is a list missing
    /// its parentheses (`x matches .a, .b`).
    fn misplacedMatches(self: *const Lexer, tok: Token) ?struct { err: LexError, pos: u32 } {
        var probe = self.base;
        var t = probe.next();
        if (t.cat == .lparen) return if (t.pos == endOf(&self.base, tok)) .{ .err = .matches_paren, .pos = tok.pos } else null;
        var depth: u32 = 0;
        while (t.cat != .eof) : (t = probe.next()) switch (t.cat) {
            .lparen => depth += 1,
            .rparen => {
                if (depth == 0) return null;
                depth -= 1;
            },
            .comma => {
                if (depth > 0) continue;
                if (self.nesting == 0 or probe.next().cat == .dot) return .{ .err = .matches_list, .pos = t.pos };
                return null;
            },
            .dot, .ident, .integer, .string_sq, .string_dq, .minus, .dotdot, .dotdot_eq, .question, .true, .false, .colon => {},
            else => if (depth == 0) return null,
        };
        return null;
    }

    /// `of` after a value directly inside [ ] separates a fill literal's
    /// count from its element (`[n of x]`); anywhere else it is a name.
    fn isFillOf(self: *const Lexer) bool {
        return self.after_value and self.nesting > 0 and !self.inIsland() and
            self.base.source[self.brackets[self.nesting - 1]] == '[';
    }

    /// A keyword names a member where nothing else can stand: after
    /// `.`, before `:` inside ( ) (a keyword argument or payload field),
    /// and in a member list before `:` (a field) or after `fun` / `sub`
    /// (a method). After `$` it names a builtin (`$type(x)`).
    fn memberName(self: *const Lexer, tok: Token) ?TokenCat {
        switch (self.last_cat) {
            .dot, .dollar => return .ident,
            .fun, .sub => return if (self.in_members[self.depth]) .ident else null,
            else => {},
        }
        if (self.nextCat() != .colon) return null;
        if (self.inParens()) return if (self.argNameNext(tok)) .kwarg_name else null;
        return if (self.in_members[self.depth] and (self.stmtStart() or self.last_cat == .@"pub")) .ident else null;
    }

    /// `word` names a keyword argument, a payload field, or a parameter:
    /// it stands directly inside ( ) where an argument starts, right
    /// after `(`, `,`, or a closure's opening bar, and a `:` follows it
    /// (`f(a: 1)`, `O(new: 1)`, `K(break : 3)`). A `:` with a space before
    /// it and a name touching it starts a symbol instead (`f(not :a)`).
    fn argNameNext(self: *const Lexer, word: Token) bool {
        if (!self.inParens()) return false;
        switch (self.last_cat) {
            .lparen, .comma, .bar_capture => {},
            else => return false,
        }
        var probe = self.base;
        const colon = probe.next();
        if (colon.cat != .colon) return false;
        if (colon.pos == endOf(&self.base, word)) return true;
        const after = endOf(&probe, colon);
        return after >= self.base.source.len or !isIdentStart(self.base.source[after]);
    }

    /// What a `:` is, decided once, by where it stands:
    ///
    ///   * the step of a `while` header, at the header's bracket depth,
    ///     after a value or a jump (`while i < n : i += 1`,
    ///     `while a ?? break : i += 1`);
    ///   * the `:` of a type, a field, or a keyword argument after a
    ///     value anywhere else (`x: Int`, `f(a: 1)`);
    ///   * a symbol's `:` where an operand starts, touching its name
    ///     (`x = :width`, `:a =>`).
    fn classifyColon(self: *Lexer, tok: Token, after_value: bool) union(enum) { cat: TokenCat, err: struct { err: LexError, pos: u32 } } {
        const jump_end = self.after_jump_label or switch (self.last_cat) {
            .@"return", .@"break", .@"continue" => true,
            else => false,
        };
        if (self.while_header == self.nesting and (after_value or jump_end)) return .{ .cat = .step_colon };
        if (after_value or self.last_cat == .kwarg_name) return .{ .cat = .colon };
        const end = endOf(&self.base, tok);
        const src = self.base.source;
        const touches = end < src.len and isIdentStart(src[end]);
        if (!touches) return .{ .err = .{ .err = if (end >= src.len or isBlank(src[end])) .symbol_detached else .symbol_name, .pos = tok.pos } };
        self.symbol_name = true;
        return .{ .cat = .symbol_colon };
    }

    /// The name after a symbol's `:`, a keyword too (`:if`): a word,
    /// then runs of `-` or `.` each followed by a letter, digit, or `_`
    /// (`:content-type`, `:utf-8`, `:a.b`). It stops at `..`, at a `-`
    /// or `.` with no name character after it, and at a space.
    fn symbolName(self: *Lexer, tok: Token) Token {
        const src = self.base.source;
        var end: usize = endOf(&self.base, tok);
        while (end + 1 < src.len and (src[end] == '-' or src[end] == '.') and isIdentCont(src[end + 1])) {
            end += 2;
            while (end < src.len and isIdentCont(src[end])) end += 1;
        }
        if (end - tok.pos >= std.math.maxInt(u16)) return self.fail(.symbol_long, tok.pos);
        self.base.pos = @intCast(end);
        var out = tok;
        out.cat = .ident;
        out.len = @intCast(end - tok.pos);
        return out;
    }

    /// `@` is self, a name, and `@name` its member `name`: an
    /// `@` touching a name is followed by a `.` before it, which the
    /// next call returns (`member_dot`). Self's member is never written
    /// `@.name`.
    fn selfMember(self: *Lexer, at: Token) ?LexError {
        var probe = self.base;
        const after = probe.next();
        if (after.pos != endOf(&self.base, at)) return null;
        if (after.cat == .dot) return .self_dot;
        if (isWord(after.cat)) self.member_dot = after.pos;
        return null;
    }

    /// `$name(...)` is a builtin call, anywhere: the `$` touches the
    /// name, and the name the `(`. Any other `$name` is a label: declared
    /// where a statement that takes one starts, its `:` touching the name
    /// (`$outer: for`, or `$outer:` on a line of its own over the block
    /// it names), and named after `break` or `continue` (`break $outer`,
    /// `break $outer (x)`, which leaves `outer` with the value `(x)`).
    fn classifyDollar(self: *const Lexer, dollar: Token) union(enum) { cat: TokenCat, err: LexError } {
        var probe = self.base;
        const name = probe.next();
        const after = probe.next();
        if (!isWord(name.cat) or name.pos != endOf(&self.base, dollar)) return .{ .err = .dollar_detached };
        const touches = after.pos == endOf(&probe, name);
        if (after.cat == .lparen and touches) return .{ .cat = .dollar };
        const jump = isLabelJump(self.last_cat);
        // A `loop` a binding or `return` takes may be labeled:
        // `r = $found: loop`.
        const loop = after.cat == .colon and touches and probe.next().cat == .loop;
        const value_loop = switch (self.last_cat) {
            .assign, .@"return" => loop,
            // After a sigil: `k = ?$out: loop`, `k = +$out: loop`
            // (`<` and `!` are rejected, `Parser.sigilLabeled`).
            .question, .plus, .lt, .not_sym => if (!loop) false else if (self.last2_cat == .assign or self.last2_cat == .@"return") true else return .{ .err = .label_sigil },
            else => false,
        };
        if (!jump and !value_loop and !self.labelStart()) return .{ .err = .dollar_stray };
        if (name.cat != .ident) return .{ .err = .label_keyword };
        if (!jump and (after.cat != .colon or !touches)) return .{ .err = .label_decl };
        return .{ .cat = .label };
    }

    /// The character right after `tok`, or 0 at the end of the source.
    fn charAfter(self: *const Lexer, tok: Token) u8 {
        const end = endOf(&self.base, tok);
        return if (end < self.base.source.len) self.base.source[end] else 0;
    }

    /// A `|` that starts an operand opens a closure's bar list:
    /// `entry (, entry)* [,]` and a closing bar. An entry is a sigiled
    /// capture (`+x`, `<x`, `~x`, `?x`, `!x`) or a parameter name with
    /// an optional type (`a`, `a: Int`, `f: *fun(Int) -> Int`). The
    /// closing bar is the one this probe finds.
    fn isCaptureBar(self: *Lexer, tok: Token, after_value: bool) bool {
        if (self.capture_close) |close| if (close == tok.pos) {
            self.capture_close = null;
            self.closed_bars = true;
            return true;
        };
        if (after_value) return false;
        var probe = self.base;
        while (true) {
            var t = probe.next();
            if (t.cat == .plus or t.cat == .lt or t.cat == .tilde or t.cat == .question or t.cat == .not_sym) t = probe.next();
            // A keyword entry still makes a bar list, so that the parser
            // reports the keyword (`|when: Int|`). Self, `@`, is a
            // name (`|?@|`).
            if (!isWord(t.cat) and t.cat != .at) return true;
            var sep = probe.next();
            // A capture's place: `@name`, then `.name` steps, and an
            // index or call the Parser wrapper rejects (`|?xs[0]|`).
            if (t.cat == .at and isWord(sep.cat) and sep.pos == t.pos + t.len) sep = probe.next();
            while (true) switch (sep.cat) {
                .dot => {
                    if (!isWord(probe.next().cat)) return true;
                    sep = probe.next();
                },
                .lbracket, .lparen => {
                    var depth: u32 = 1;
                    while (depth > 0) {
                        const b = probe.next();
                        switch (b.cat) {
                            .lbracket, .lparen => depth += 1,
                            .rbracket, .rparen => depth -= 1,
                            .eof, .newline => return true,
                            else => {},
                        }
                    }
                    sep = probe.next();
                },
                else => break,
            };
            if (sep.cat == .colon) sep = skipType(&probe) orelse return true;
            switch (sep.cat) {
                .bar => {
                    self.capture_close = sep.pos;
                    return true;
                },
                .comma => {
                    var after = probe;
                    const close = after.next();
                    if (close.cat == .bar) {
                        self.capture_close = close.pos;
                        return true;
                    }
                },
                else => return true,
            }
        }
    }

    /// Skip a parameter type in a bar list; returns the token after it
    /// (a `,` or `|` outside brackets), or null if the tokens cannot be a
    /// type.
    fn skipType(probe: *BaseLexer) ?Token {
        var depth: u32 = 0;
        while (true) {
            const t = probe.next();
            switch (t.cat) {
                // An API object's braces, `?{Shape + Print}`, nest as
                // brackets do.
                .lparen, .lbracket, .lbrace => depth += 1,
                .rparen, .rbracket, .rbrace => {
                    if (depth == 0) return null;
                    depth -= 1;
                },
                .comma, .bar => if (depth == 0) return t,
                .ident, .integer, .dot, .question, .not_sym, .star, .tilde, .caret, .arrow => {},
                // Arithmetic in an array size: `[N + 1]Int`.
                .plus, .minus, .slash, .percent => if (depth == 0) return null,
                else => if (!isKeyword(t.cat)) return null,
            }
        }
    }

    /// Scan ahead on the current logical line for an `else` at this
    /// nesting level (the ternary form `a if c else b`). A `,` between
    /// the names `as` binds (`if f() as a, b else 0`) goes on.
    fn elseFollows(self: *const Lexer) bool {
        var probe = self.base;
        var depth: u32 = 0;
        var prev: TokenCat = .eof;
        var names = false;
        while (true) {
            const t = probe.next();
            switch (t.cat) {
                .eof => return false,
                .newline => if (depth == 0 and (self.nesting == 0 or self.inIsland())) return false,
                .lparen, .lbracket => depth += 1,
                .rparen, .rbracket => {
                    if (depth == 0) return false;
                    depth -= 1;
                },
                .comma => if (depth == 0 and !(names and prev == .ident and namesThenElse(probe))) return false,
                .@"else" => if (depth == 0) return true,
                else => {},
            }
            names = switch (t.cat) {
                .ident => prev == .as or (names and prev == .comma),
                .comma => names,
                else => false,
            };
            prev = t.cat;
        }
    }

    /// Whether the rest of the names `as` binds and then a ternary's
    /// `else` follow the `,` `from` stands after: `b else` or `b, c else`.
    fn namesThenElse(from: BaseLexer) bool {
        var probe = from;
        while (true) {
            var t = probe.next();
            while (t.cat == .newline) t = probe.next();
            if (t.cat != .ident) return false;
            t = probe.next();
            while (t.cat == .newline) t = probe.next();
            switch (t.cat) {
                .comma => {},
                .@"else" => return true,
                else => return false,
            }
        }
    }

    /// A statement starts here: at the start of a line, after `=>`,
    /// `defer`, or `errdefer`, or after a statement's label (`$outer:`).
    fn stmtStart(self: *const Lexer) bool {
        return self.after_label or switch (self.last_cat) {
            .newline, .indent, .outdent, .eof, .fat_arrow, .@"defer", .@"errdefer" => true,
            else => false,
        };
    }

    /// A statement that may take a label starts here: at the start of a
    /// line, or after another label. The statement after `=>`, `defer`,
    /// or `errdefer` takes none.
    fn labelStart(self: *const Lexer) bool {
        return self.after_label or switch (self.last_cat) {
            .newline, .indent, .outdent, .eof => true,
            else => false,
        };
    }

    /// Directly inside ( ), not in a closure body laid out there.
    fn inParens(self: *const Lexer) bool {
        return self.nesting > 0 and !self.inIsland() and self.base.source[self.brackets[self.nesting - 1]] == '(';
    }

    fn nextCat(self: *const Lexer) TokenCat {
        var probe = self.base;
        return probe.next().cat;
    }

    /// The next token, past comments, `\` line joins, and line breaks
    /// where they are whitespace (inside brackets).
    fn nextJoined(self: *const Lexer) Token {
        var probe = self.base;
        const joins = self.nesting > 0 and !self.inIsland();
        while (true) {
            const t = probe.next();
            switch (t.cat) {
                .comment, .skip => continue,
                .newline => if (!joins) return t,
                else => return t,
            }
        }
    }

    /// `f(x)&`: a `&` that touches the `)` before it, with no operand
    /// touching it on the right, makes the call a task. Any other `&` is
    /// bitwise and, whose spacing is the same on both sides (`a & b`,
    /// `f()&b`).
    fn isTaskAmp(self: *const Lexer, tok: Token) bool {
        if (self.last_cat != .rparen or tok.pos != self.prev_end) return false;
        const c = self.charAfter(tok);
        return c == 0 or isSpaceBefore(c) or c == ')' or c == ']' or c == ',' or c == '#';
    }

    /// The next token is `return`, `break`, or `continue`.
    fn nextIsJump(self: *const Lexer) bool {
        return switch (self.nextJoined().cat) {
            .@"return", .@"break", .@"continue" => true,
            else => false,
        };
    }

    /// A literal comes next: a number, a string, or an array.
    fn literalFollows(self: *const Lexer) bool {
        return switch (self.nextJoined().cat) {
            .integer, .real, .string_sq, .string_dq, .lbracket => true,
            else => false,
        };
    }

    /// A declaration at the module's margin starts here: at the start of a
    /// line outside any block or bracket, or after its `pub` when
    /// `after_pub`.
    fn moduleDeclStart(self: *const Lexer, after_pub: bool) bool {
        if (self.depth != 0 or self.nesting != 0) return false;
        return (self.stmtStart() and !self.after_label) or (after_pub and self.last_cat == .@"pub");
    }

    /// A type starts next: a name, or a sigil or bracket a type may start
    /// with (`add ?Square: Shape` parses, to be rejected).
    fn nextStartsType(self: *const Lexer) bool {
        var probe = self.base;
        const t = probe.next();
        return switch (t.cat) {
            .ident => !std.mem.eql(u8, probe.text(t), "new"),
            .question, .not_sym, .star, .caret, .tilde, .lbracket, .lparen => true,
            else => false,
        };
    }

    fn nextIsError(self: *const Lexer) bool {
        var probe = self.base;
        return probe.next().cat == .@"error";
    }

    fn nextIsName(self: *const Lexer) bool {
        var probe = self.base;
        const t = probe.next();
        return t.cat == .ident and !std.mem.eql(u8, probe.text(t), "new");
    }

    // -------------------------------------------------------------------------
    // Templates
    // -------------------------------------------------------------------------

    /// What may not stand at the top of a slot, outside its own
    /// brackets: a `=` apart from the `{` (`{ =x}`) or last (`{x=}`).
    fn slotError(self: *const Lexer, tok: Token) ?LexError {
        return switch (tok.cat) {
            .assign => if (self.last_cat == .tpl_head or self.last_cat == .tpl_mid) (if (tok.pos == self.prev_end) null else .slot_show_space) else if (self.closesSlot(tok)) .slot_show_after else null,
            else => null,
        };
    }

    /// A piece of a slot's format spec, from `start`, a `:` at the top
    /// of the slot (`kind` `.tpl_spec`) or a run-time part's `}`
    /// (`.tpl_spec_mid`): to the slot's `}`, which the template's text
    /// takes (`tpl_spec`, or `tpl_spec_close` after a part), or through
    /// the `{` that opens a run-time part (`tpl_spec_open`, or
    /// `tpl_spec_mid` between two), whose expression is lexed as code.
    /// The checker reads what the spec says (`FormatSpec`); here it must
    /// end on its line.
    fn specPiece(self: *Lexer, start: u32, kind: TokenCat) Token {
        const src = self.base.source;
        var p: u32 = start + 1;
        // A brace before an align would be a fill, but a spec's braces
        // are its slot's end and its run-time parts, and it takes no
        // escapes.
        if (kind == .tpl_spec and p + 1 < src.len and (src[p] == '{' or src[p] == '}') and std.mem.findScalar(u8, "<>^", src[p + 1]) != null)
            return self.fail(.brace_fill, p);
        while (p < src.len) : (p += 1) {
            const c = src[p];
            switch (c) {
                '}' => {
                    self.base.pos = p;
                    self.spec_part = null;
                    return .{ .cat = if (kind == .tpl_spec) .tpl_spec else .tpl_spec_close, .pre = 0, .pos = start, .len = @intCast(p - start) };
                },
                '{' => {
                    self.base.pos = p + 1;
                    self.spec_part = self.nesting;
                    return .{ .cat = if (kind == .tpl_spec) .tpl_spec_open else .tpl_spec_mid, .pre = 0, .pos = start, .len = @intCast(p + 1 - start) };
                },
                '\n', '\r', '`' => break,
                else => if (c < 0x20 or c == 0x7f) return self.fail(.template_control, p),
            }
        }
        return self.fail(.slot_line, self.slot.?.open);
    }

    /// A `:` touching a name where an operand starts: a symbol's
    /// (`{x ?? :a}`), not a format's.
    fn symbolColonAt(self: *const Lexer, tok: Token) bool {
        if (self.after_value) return false;
        const end = tok.pos + 1;
        const src = self.base.source;
        return end < src.len and isIdentStart(src[end]);
    }

    /// Only spaces stand between `tok` and a `}`.
    fn closesSlot(self: *const Lexer, tok: Token) bool {
        const src = self.base.source;
        var p = endOf(&self.base, tok);
        while (p < src.len and src[p] == ' ') p += 1;
        return p < src.len and src[p] == '}';
    }

    /// A backtick opens a template: its text up to the first slot's `{`
    /// is the head (`` `a{ ``).
    fn templateHead(self: *Lexer, tok: Token) Token {
        const src = self.base.source;
        if (self.slot != null) return self.fail(.slot_template, tok.pos);
        if (tok.pos > 0 and src[tok.pos - 1] == '`') return self.fail(.template_ticks, tok.pos - 1);
        if (tok.pos + 1 < src.len and src[tok.pos + 1] == '`') {
            const run = tok.pos + 2 < src.len and src[tok.pos + 2] == '`';
            return self.fail(if (run) .template_ticks else .template_empty, tok.pos);
        }
        if (tok.pos > 0 and isIdentCont(src[tok.pos - 1])) return self.fail(.template_tagged, tok.pos);
        // A backtick that ends its line opens a template over several
        // lines, whose closer sets its margin.
        if (endsLine(src, tok.pos + 1)) {
            const close = switch (templateCloser(src, tok.pos)) {
                .at => |p| p,
                .err => |e| return self.fail(e.err, e.pos),
            };
            const block = Block.of(src, tok.pos + 1, close);
            if (checkBlockLines(src, block)) |e| return self.fail(e.err, e.pos);
            self.block = block;
        }
        return self.templatePiece(tok.pos, .tpl_head);
    }

    /// A lexer error and where it is.
    const At = struct { err: LexError, pos: u32 };
    const Found = union(enum) { at: u32, err: At };

    /// The closing backtick of the template over several lines opened at
    /// `open`: the first past its text, its escapes, and its slots, each
    /// on its line, whose strings may hold a backtick.
    fn templateCloser(src: []const u8, open: u32) Found {
        var p = open + 1;
        while (p < src.len) {
            switch (src[p]) {
                '\\' => {
                    if (p + 1 >= src.len or src[p + 1] == '\n' or src[p + 1] == '\r') return .{ .err = .{ .err = .template_join, .pos = p } };
                    p += 2;
                },
                '{' => p = slotEnd(src, p) orelse return .{ .err = .{ .err = .slot_line, .pos = p } },
                '`' => return .{ .at = p },
                else => p += 1,
            }
        }
        return .{ .err = .{ .err = .template_unclosed, .pos = open } };
    }

    /// Past the `}` that closes the slot whose `{` is at `open`, on its
    /// line: its strings and brackets are code's. Null when the line
    /// ends first.
    fn slotEnd(src: []const u8, open: u32) ?u32 {
        var depth: u32 = 0;
        var p = open;
        while (p < src.len and src[p] != '\n') : (p += 1) {
            switch (src[p]) {
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if (depth == 0) return p + 1;
                },
                '"', '\'' => {
                    const q = src[p];
                    p += 1;
                    while (p < src.len and src[p] != '\n') : (p += 1) {
                        if (q == '"' and src[p] == '\\') {
                            p += 1;
                        } else if (src[p] == q) {
                            if (q == '\'' and p + 1 < src.len and src[p + 1] == '\'') {
                                p += 1;
                                continue;
                            }
                            break;
                        }
                    }
                    if (p >= src.len or src[p] == '\n') return null;
                },
                else => {},
            }
        }
        return null;
    }

    /// `"\"\"\"` or `'''` ending its line (`tok` is the `""` or `''` the
    /// base lexer read): fixed text over several lines, to the closer,
    /// one string token. Elsewhere `'''abc'''` is a raw string holding
    /// `'abc'`, as it always was.
    fn textBlock(self: *Lexer, tok: Token) ?Token {
        const src = self.base.source;
        const q = src[tok.pos];
        if (tok.len != 2 or tok.pos + 3 > src.len or src[tok.pos + 2] != q or !endsLine(src, tok.pos + 3)) return null;
        // A slot stays on its template's line, a string in it too.
        if (self.slot) |slot| return self.fail(.slot_line, slot.open);
        var p = tok.pos + 3;
        const close: u32 = while (p + 2 < src.len) {
            if (src[p] == q and src[p + 1] == q and src[p + 2] == q) break p;
            if (q == '"' and src[p] == '\\') {
                if (src[p + 1] == '\n' or src[p + 1] == '\r') return self.fail(.template_join, p);
                p += 2;
                continue;
            }
            p += 1;
        } else return self.fail(.block_unclosed, tok.pos);
        const block = Block.of(src, tok.pos + 3, close);
        if (checkBlockLines(src, block)) |e| return self.fail(e.err, e.pos);
        const end = close + 3;
        if (end - tok.pos >= std.math.maxInt(u16)) return self.fail(.block_long, tok.pos);
        self.base.pos = end;
        return .{ .cat = tok.cat, .pre = tok.pre, .pos = tok.pos, .len = @intCast(end - tok.pos) };
    }

    /// What breaks the layout rules of `block`'s lines: a tab in a line's
    /// margin, a line with text less indented than a closer alone on its
    /// line, a carriage return without a line feed, a control character.
    fn checkBlockLines(src: []const u8, block: Block) ?At {
        var line = block.body;
        while (line < block.close) {
            var p = line;
            while (p < block.close and src[p] == ' ') p += 1;
            const blank = p >= block.close or src[p] == '\n' or src[p] == '\r';
            // A tab past the margin is a raw control character, as in any
            // string.
            if (p < block.close and src[p] == '\t') return .{ .err = if (p - line < block.margin) .block_tab else .control_in_string, .pos = p };
            if (!blank and block.alone and p - line < block.margin) return .{ .err = .block_shallow, .pos = p };
            while (p < block.close and src[p] != '\n') : (p += 1) {
                const c = src[p];
                if (c == '\r') {
                    if (p + 1 >= src.len or src[p + 1] != '\n') return .{ .err = .lone_cr, .pos = p };
                    continue;
                }
                if (c < 0x20 or c == 0x7f) return .{ .err = .control_in_string, .pos = p };
            }
            line = p + 1;
        }
        return null;
    }

    /// A slot's `}` at `pos`: the template's text goes on to the next
    /// slot's `{` (`}b{`) or to its closing backtick (`` }c` ``).
    fn templateText(self: *Lexer, pos: u32) Token {
        return self.templatePiece(pos, .tpl_mid);
    }

    /// The piece of text starting at `start` (a backtick or a slot's
    /// `}`), through the `{` that opens the next slot or the closing
    /// backtick. Escapes are checked with a string's (typecheck); here
    /// the piece must end on its line and hold no raw control.
    fn templatePiece(self: *Lexer, start: u32, kind: TokenCat) Token {
        const src = self.base.source;
        var p: u32 = start + 1;
        while (p < src.len) {
            const c = src[p];
            switch (c) {
                '\\' => {
                    if (p + 1 >= src.len or src[p + 1] == '\n' or src[p + 1] == '\r') return self.fail(.template_join, p);
                    if (src[p + 1] < 0x20 or src[p + 1] == 0x7f) return self.fail(.template_control, p + 1);
                    // `\u{e9}`: its braces are the escape's, not a slot's.
                    if (src[p + 1] == 'u' and p + 2 < src.len and src[p + 2] == '{') {
                        var q = p + 3;
                        while (q < src.len and std.ascii.isHex(src[q])) q += 1;
                        if (q < src.len and src[q] == '}') {
                            p = q + 1;
                            continue;
                        }
                    }
                    p += 2;
                    continue;
                },
                '{' => {
                    if (p + 1 - start >= std.math.maxInt(u16)) return self.fail(.template_long, start);
                    if (self.mayHide(start + 1, p)) if (self.hidden(start + 1, p, .hidden_text)) |bad| return bad;
                    self.base.pos = p + 1;
                    if (p + 1 < src.len and src[p + 1] == '}') return self.fail(.slot_empty, p);
                    if (p + 2 < src.len and src[p + 1] == '=' and src[p + 2] == '}') return self.fail(.slot_empty, p);
                    self.slot = .{ .open = p, .nesting = self.nesting };
                    return .{ .cat = kind, .pre = 0, .pos = start, .len = @intCast(p + 1 - start) };
                },
                '`' => {
                    if (kind == .tpl_head) return self.fail(.template_no_slot, start);
                    if (p + 1 - start >= std.math.maxInt(u16)) return self.fail(.template_long, start);
                    if (self.mayHide(start + 1, p)) if (self.hidden(start + 1, p, .hidden_text)) |bad| return bad;
                    self.base.pos = p + 1;
                    self.slot = null;
                    self.block = null;
                    return .{ .cat = .tpl_tail, .pre = 0, .pos = start, .len = @intCast(p + 1 - start) };
                },
                '}' => return self.fail(.template_brace, p),
                '\n', '\r' => {
                    if (self.block == null) return self.fail(.template_unclosed, if (kind == .tpl_head) start else self.templateStart(start));
                    p += 1;
                    continue;
                },
                else => if (c < 0x20 or c == 0x7f) return self.fail(.template_control, p),
            }
            p += 1;
        }
        return self.fail(.template_unclosed, if (kind == .tpl_head) start else self.templateStart(start));
    }

    /// The opening backtick of the template whose text goes on at `pos`:
    /// the last one before it on its line.
    fn templateStart(self: *const Lexer, pos: u32) u32 {
        const src = self.base.source;
        var p = pos;
        while (p > 0 and src[p - 1] != '\n') : (p -= 1) {
            if (src[p - 1] == '`') return p - 1;
        }
        return pos;
    }

    /// Why the grammar produced an `err` token.
    fn lexError(self: *Lexer, tok: Token) Token {
        const t = self.base.text(tok);
        return switch (t[0]) {
            '"', '\'' => self.stringError(tok.pos),
            '0'...'9' => self.fail(if (t.len > 1 and t[0] == '0' and std.mem.findScalar(u8, "XBO", t[1]) != null)
                .radix_case
            else if (t.len > 1 and t[0] == '0' and (std.ascii.isDigit(t[1]) or t[1] == '_'))
                .leading_zero
            else
                .bad_number, tok.pos),
            '\r' => self.fail(.lone_cr, tok.pos),
            ';' => self.fail(.semicolon, tok.pos),
            else => self.fail(if (hiddenChar(self.base.source, tok.pos) != null) .hidden_code else if (blankChar(self.base.source, tok.pos) != null) .blank_code else .bad_char, tok.pos),
        };
    }

    /// A string starting at `open` that does not lex: a control character
    /// inside it, or no closing quote on its line.
    fn stringError(self: *Lexer, open: u32) Token {
        const src = self.base.source;
        const quote = src[open];
        var p = open + 1;
        while (p < src.len and src[p] != '\n') : (p += 1) {
            if (quote == '"' and src[p] == '\\' and p + 1 < src.len and src[p + 1] != '\n') {
                p += 1; // the escaped character
            } else if (src[p] == quote) {
                if (quote == '"' or p + 1 == src.len or src[p + 1] != quote) break;
                p += 1; // `''` in a single-quoted string
                continue;
            }
            const at_line_end = src[p] == '\r' and p + 1 < src.len and src[p + 1] == '\n';
            if ((src[p] < 0x20 or src[p] == 0x7f) and !at_line_end) return self.fail(.control_in_string, p);
        }
        return self.fail(.unterminated_string, open);
    }
};

/// Token categories that end an operand: a `(` / `[` / `?` / `!` or
/// another shared character after one of these continues it, as a
/// call, an index, a suffix, or an infix operator. The keyword `error`
/// ends one as the type of any error, so `error?` is its optional.
fn isValue(cat: TokenCat) bool {
    return switch (cat) {
        .ident,
        .@"error",
        .integer,
        .real,
        .string_sq,
        .string_dq,
        .true,
        .false,
        .rparen,
        .rbracket,
        .rbrace,
        .task_amp,
        .tpl_tail,
        => true,
        else => false,
    };
}

/// The characters that start an operand as a prefix sigil.
/// A token that starts an operand and does not continue a name: what may
/// not touch a jump's label (`break $outer-1`, `break $outer.red`).
fn startsOperand(cat: TokenCat) bool {
    return isSigil(cat) or switch (cat) {
        .lparen, .lbracket, .dot, .dotdot, .dotdot_eq, .bar, .or_sym, .at, .dollar, .string_sq, .string_dq, .tpl_head => true,
        else => false,
    };
}

/// `break` or `continue`: the jumps that name a label.
fn isLabelJump(cat: TokenCat) bool {
    return cat == .@"break" or cat == .@"continue";
}

fn isSigil(cat: TokenCat) bool {
    return switch (cat) {
        .minus, .lt, .gt, .plus, .star, .question, .not_sym, .tilde, .caret => true,
        else => false,
    };
}

/// The infix operators, whose spacing is the same on both sides.
fn isInfix(cat: TokenCat) bool {
    return switch (cat) {
        .plus, .minus, .star, .slash, .percent, .plus_wrap, .minus_wrap, .star_wrap, .plus_sat, .minus_sat => true,
        .eq, .ne, .lt, .gt, .le, .ge, .nullish, .nullish_jump => true,
        .bar, .ampersand, .caret, .lshift, .lshift_wrap, .rshift => true,
        .assign, .plus_assign, .minus_assign, .star_assign, .slash_assign, .percent_assign => true,
        .amp_assign, .bar_assign, .caret_assign, .lshift_assign, .lshift_wrap_assign, .rshift_assign => true,
        .plus_wrap_assign, .minus_wrap_assign, .star_wrap_assign, .plus_sat_assign, .minus_sat_assign => true,
        else => false,
    };
}

/// Whitespace before a token.
fn isSpaceBefore(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\r', '\n' => true,
        else => false,
    };
}

/// A space or a tab: what follows the `=!` of 0.6's `x =! e`.
fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Whitespace, or the end of the line or source, after a token.
fn isSpace(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\r', '\n', '\\', '#', 0 => true,
        else => false,
    };
}

/// Only a line break, LF or CRLF, follows `p` on its line.
fn endsLine(src: []const u8, p: usize) bool {
    return p < src.len and (src[p] == '\n' or (src[p] == '\r' and p + 1 < src.len and src[p + 1] == '\n'));
}

/// A character a source holds only as an escape, at `at`, `len` bytes.
pub const Hidden = struct { pos: u32, len: u32 };

/// The first character of `src[from..end]`, inside the text or comment
/// `start..end`, that a source holds only as an escape: a bidirectional
/// control, which can make code read otherwise than it runs, or a
/// character that shows nothing (src/hidden_tables.zig). Three kinds are
/// allowed where they join visible code points, so an emoji sequence or
/// Persian text stays as written: a ZWJ or ZWNJ between two visible code
/// points (a variation selector may end the first); one variation
/// selector right after a visible code point; and tag characters only in
/// an emoji tag sequence: U+1F3F4, a subdivision code of one to six tag
/// letters (a-z) and digits, and the cancel tag, U+E007F. Anywhere else
/// each is hidden.
pub fn hiddenIn(src: []const u8, from: u32, start: u32, end: u32) ?Hidden {
    var p = from;
    while (p < end) {
        p += @intCast(firstHigh(src[p..end]) orelse return null);
        const n: u32 = std.unicode.utf8ByteSequenceLength(src[p]) catch 1;
        const c = if (p + n <= end) std.unicode.utf8Decode(src[p..][0..n]) catch null else null;
        if (c) |cp| switch (hidden_tables.kind(cp)) {
            .visible, .blank => {},
            .bidi, .hidden => return .{ .pos = p, .len = n },
            .zwj => {
                const before = runeBefore(src, start, p);
                if (!(visible(before) or isSelector(before)) or !visible(runeAt(src, p + n, end))) return .{ .pos = p, .len = n };
            },
            .selector => if (!visible(runeBefore(src, start, p))) return .{ .pos = p, .len = n },
            .tag => {
                if (runeBefore(src, start, p) != 0x1F3F4) return .{ .pos = p, .len = n };
                // The run: a subdivision code, one to six tag letters
                // (a-z) and digits, then the cancel tag.
                var q = p;
                var count: u32 = 0;
                while (runeAt(src, q, end)) |t| : (q += 4) {
                    if (!((t >= 0xE0061 and t <= 0xE007A) or (t >= 0xE0030 and t <= 0xE0039))) break;
                    count += 1;
                }
                if (count < 1 or count > 6 or runeAt(src, q, end) != 0xE007F) return .{ .pos = p, .len = n };
                p = q + 4;
                continue;
            },
        };
        p += n;
    }
    return null;
}

/// The position of the first character at or after `from` that is hidden
/// in some text or comment (`hiddenIn`): one past ASCII neither visible
/// nor a blank, a joiner among them; the source's end when there is
/// none. A source whose characters past ASCII all show is decoded once.
fn nextMark(src: []const u8, from: u32) u32 {
    var p = from;
    while (p < src.len) {
        p += @intCast(firstHigh(src[p..]) orelse return @intCast(src.len));
        const n: u32 = std.unicode.utf8ByteSequenceLength(src[p]) catch 1;
        if (p + n <= src.len) if (std.unicode.utf8Decode(src[p..][0..n])) |cp| switch (hidden_tables.kind(cp)) {
            .visible, .blank => {},
            else => return p,
        } else |_| {};
        p += n;
    }
    return @intCast(src.len);
}

/// The code point at `p`, when it is a character a source holds only as
/// an escape: a bidirectional control, a hidden character, or a joiner,
/// which outside text and comments joins nothing; null otherwise.
pub fn hiddenChar(src: []const u8, p: u32) ?u21 {
    if (p >= src.len or src[p] < 0x80) return null;
    const n = std.unicode.utf8ByteSequenceLength(src[p]) catch return null;
    if (p + n > src.len) return null;
    const c = std.unicode.utf8Decode(src[p..][0..n]) catch return null;
    return switch (hidden_tables.kind(c)) {
        .bidi, .hidden, .zwj, .selector, .tag => c,
        .visible, .blank => null,
    };
}

/// The code point at `p`, when it is a space past ASCII (U+00A0, U+3000,
/// ...), which shows as a blank; null otherwise.
pub fn blankChar(src: []const u8, p: u32) ?u21 {
    if (p >= src.len or src[p] < 0x80) return null;
    const n = std.unicode.utf8ByteSequenceLength(src[p]) catch return null;
    if (p + n > src.len) return null;
    const c = std.unicode.utf8Decode(src[p..][0..n]) catch return null;
    return if (hidden_tables.kind(c) == .blank) c else null;
}

/// Whether code point `c` is a bidirectional control.
pub fn isBidi(c: u21) bool {
    return hidden_tables.kind(c) == .bidi;
}

/// The index of the line break that ends the line `p` is on, or the
/// source's end: 16 bytes a step.
fn lineEnd(src: []const u8, p: u32) u32 {
    const V = @Vector(16, u8);
    var i: usize = p;
    while (i + 16 <= src.len) : (i += 16) {
        const v: V = src[i..][0..16].*;
        const nl: u16 = @bitCast(v == @as(V, @splat('\n')));
        if (nl != 0) return @intCast(i + @ctz(nl));
    }
    while (i < src.len and src[i] != '\n') i += 1;
    return @intCast(i);
}

/// The index of the first byte of `s` past ASCII.
fn firstHigh(s: []const u8) ?usize {
    const V = @Vector(16, u8);
    var i: usize = 0;
    // 64 bytes a step while none is past ASCII: their bits ORed.
    while (i + 64 <= s.len) : (i += 64) {
        const a: V = s[i..][0..16].*;
        const b: V = s[i + 16 ..][0..16].*;
        const c: V = s[i + 32 ..][0..16].*;
        const d: V = s[i + 48 ..][0..16].*;
        if (@reduce(.Max, a | b | c | d) >= 0x80) break;
    }
    while (i + 16 <= s.len) : (i += 16) {
        const v: V = s[i..][0..16].*;
        const high: u16 = @bitCast(v >= @as(V, @splat(0x80)));
        if (high != 0) return i + @ctz(high);
    }
    while (i < s.len) : (i += 1) if (s[i] >= 0x80) return i;
    return null;
}

/// The code point before `p` in `src[start..]`; null at `start`, or
/// where the bytes are not UTF-8.
fn runeBefore(src: []const u8, start: u32, p: u32) ?u21 {
    if (p <= start) return null;
    var q = p - 1;
    while (q > start and src[q] & 0xC0 == 0x80) q -= 1;
    return std.unicode.utf8Decode(src[q..p]) catch null;
}

/// The code point at `p` in `src[..end]`; null at `end`.
fn runeAt(src: []const u8, p: u32, end: u32) ?u21 {
    if (p >= end) return null;
    const n = std.unicode.utf8ByteSequenceLength(src[p]) catch return null;
    if (p + n > end) return null;
    return std.unicode.utf8Decode(src[p..][0..n]) catch null;
}

/// Whether `c` is a code point that shows: no space or control, no
/// hidden character, and none of the kinds that join the code points
/// around them (`hiddenIn`).
fn visible(c: ?u21) bool {
    const cp = c orelse return false;
    if (cp < 0x80) return cp > 0x20 and cp != 0x7F;
    return hidden_tables.kind(cp) == .visible;
}

/// Whether `c` is a variation selector, which `hiddenIn` passed only
/// right after a visible code point.
fn isSelector(c: ?u21) bool {
    const cp = c orelse return false;
    return cp >= 0x80 and hidden_tables.kind(cp) == .selector;
}

pub fn isIdentStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}

/// The name that starts at `at`.
fn identAt(src: []const u8, at: usize) []const u8 {
    var e = at;
    while (e < src.len and isIdentCont(src[e])) e += 1;
    return src[at..e];
}

pub fn isIdentCont(c: u8) bool {
    return isIdentStart(c) or (c >= '0' and c <= '9');
}

// =============================================================================
// Parser — post-parse rewrites and diagnostics over the generated BaseParser
// =============================================================================

/// The names of the leaves a rewrite builds that no source text holds.
const HiddenName = enum(u16) {
    /// The method every iterator declares.
    next = 0,
    /// The binding that holds a loop's source. It has a space, so no
    /// program can write it, and a message that names it says what it is.
    iterator = 1,
    /// The variable of a bare `for`, which binds nothing: `for 0..8` is
    /// `for _ in 0..8`.
    discard = 2,
    /// The type of each byte of a byte string, `[U8(65), U8(66)]`.
    u8 = 3,
    /// The method a wait calls: `>t` is `<t.wait()`, on a task or a set
    /// of tasks (`isWaitCall`).
    wait = 4,
    /// The module of the built-in types written in Rig (`Map`, `Set`),
    /// which a module that names one uses (`Parser.preludeUse`).
    builtin_module = 5,
    /// The values of a `matches` that holds in a Bool position: the arms
    /// of the `match` it is (`Parser.boolMatch`).
    true_value = 6,
    false_value = 7,
    /// The hidden bindings of a chain's loop (`Parser.elaborateChains`), each
    /// with a space, so no program writes one.
    chain_source = 8,
    chain_item = 9,
    chain_value = 10,
    chain_best = 11,
    chain_key = 12,
    chain_first = 13,
    chain_next = 14,
    zero_value = 15,
    one_value = 16,
    none_value = 17,
    list_type = 18,
    push_name = 19,
    chain_index = 20,
    int_type = 21,
    len_name = 22,
    range_from = 23,
    range_to = 24,
    /// The index of the first item a `min` over a List's made values
    /// took, so the loop over the rest starts after it.
    chain_at = 25,
    /// An inclusive range's cursor has taken its end, which may be its
    /// type's largest value, past which it cannot step.
    chain_done = 26,
    /// The method a `for` over a Map or a Set walks it by
    /// (`Parser.tableLoop`), and an entry's two fields (`lowerForChain`).
    items_name = 27,
    key_name = 28,
    value_name = 29,
    /// The hidden bindings of a chain's stages, three a stage
    /// (`Parser.stageName`), `max_chain_stages` of them: the names past
    /// the last one above.
    _,

    fn text(self: HiddenName) []const u8 {
        return switch (self) {
            .next => "next",
            .iterator => "for iterator",
            .discard => "_",
            .u8 => "U8",
            .wait => "wait",
            .builtin_module => builtin_binding_name,
            .true_value => "true",
            .false_value => "false",
            .chain_source => "chain source",
            .chain_item => "chain item",
            .chain_value => "chain value",
            .chain_best => "chain best",
            .chain_key => "chain key",
            .chain_first => "chain first",
            .chain_next => "chain next",
            .zero_value => "0",
            .one_value => "1",
            .none_value => "none",
            .list_type => "List",
            .push_name => "push",
            .chain_index => "chain index",
            .int_type => "Int",
            .len_name => "len",
            .range_from => "chain from",
            .range_to => "chain to",
            .chain_at => "chain at",
            .chain_done => "chain done",
            .items_name => "items",
            .key_name => "key",
            .value_name => "value",
            _ => stage_texts[@intFromEnum(self) - first_stage],
        };
    }

    /// The first stage's names follow the last named one.
    const first_stage = @intFromEnum(HiddenName.value_name) + 1;

    /// `chain stage n`, `chain count n`, and `chain limit n` of each stage.
    const stage_texts = blk: {
        @setEvalBranchQuota(100_000);
        var texts: [3 * max_chain_stages][]const u8 = undefined;
        for (0..max_chain_stages) |i| for ([_][]const u8{ "stage", "count", "limit" }, 0..) |w, j| {
            texts[3 * i + j] = std.fmt.comptimePrint("chain {s} {d}", .{ w, i + 1 });
        };
        break :blk texts;
    };

    comptime {
        std.debug.assert(first_stage + stage_texts.len <= 0x100);
    }
};

/// The stages a chain may have: each binds three hidden names, and
/// hidden names have 256 ids in all (`hidden_id_base`).
pub const max_chain_stages = 64;

/// Whether a pattern tests a payload field, `r?`, `none`, or a value
/// (`.bad(at: 2)`), in any alternative: its arm may not run for the
/// values of its variant, as a guarded arm may not.
pub fn patternTests(pattern: Sexp) bool {
    if (pattern.isKind(.alt_pattern)) {
        for (ir.AltPattern.alts(pattern)) |alt| if (patternTests(alt)) return true;
        return false;
    }
    if (!pattern.isKind(.variant_pattern)) return false;
    for (ir.VariantPattern.bindings(pattern)) |b| {
        const v = if (b.isKind(.kwarg)) ir.Kwarg.value(b) else b;
        if (v.isKind(.some_pattern) or v.isKind(.none_pattern) or v.isKind(.value_pattern)) return true;
    }
    return false;
}

/// The name leaf element `e` of a slice pattern binds, `_` among them:
/// the element's own leaf, or a rest's name (`..rest`); `.nil` for `..`.
pub fn sliceBinding(e: Sexp) Sexp {
    if (e.isKind(.rest_pattern)) return ir.RestPattern.name(e);
    return if (e == .src) e else .nil;
}

/// The rest of slice pattern `pattern`, `..rest` or `..`, and where it
/// stands among the elements; null when it has none.
pub fn sliceRest(pattern: Sexp) ?usize {
    for (ir.SlicePattern.elems(pattern), 0..) |e, i| if (e.isKind(.rest_pattern)) return i;
    return null;
}

/// Whether a pattern after `matches` binds a name: a payload field it
/// names (`.ready(r)`, `.ready(r?)`), in any alternative, but a payload
/// leaf that names one of `consts`, the module's constants as the
/// wrapper knows them (`eachPatternBinding`). The checkers ask
/// `sema.matchesBinds`, which knows every constant.
pub fn matchesBinds(source: []const u8, pattern: Sexp, consts: *const std.StringHashMapUnmanaged(void)) bool {
    var count: CountBinds = .{};
    eachPatternBinding(source, pattern, consts, &count);
    return count.n > 0;
}

/// No names: `consts` for a walk that takes every payload leaf for a
/// binding.
pub const no_consts: std.StringHashMapUnmanaged(void) = .empty;

const CountBinds = struct {
    n: usize = 0,
    fn bind(self: *CountBinds, _: Sexp) void {
        self.n += 1;
    }
};

/// Call `v.bind(leaf)` for each name leaf a pattern binds, `_` aside:
/// its payload fields', in every alternative. A payload leaf that names
/// one of `consts` (`payloadLeaf`) tests its field, and binds nothing.
pub fn eachPatternBinding(source: []const u8, pattern: Sexp, consts: *const std.StringHashMapUnmanaged(void), v: anytype) void {
    if (pattern.isKind(.alt_pattern)) {
        for (ir.AltPattern.alts(pattern)) |alt| eachPatternBinding(source, alt, consts, v);
        return;
    }
    if (pattern.isKind(.slice_pattern)) {
        for (ir.SlicePattern.elems(pattern)) |e| {
            const leaf = sliceBinding(e);
            if (leaf == .src and !std.mem.eql(u8, leafText(source, leaf.src), "_")) v.bind(leaf);
        }
        return;
    }
    if (!pattern.isKind(.variant_pattern)) return;
    for (ir.VariantPattern.bindings(pattern)) |b| {
        if (namesConst(source, b, consts)) continue;
        var leaf = if (b.isKind(.kwarg)) ir.Kwarg.value(b) else b;
        if (leaf.isKind(.some_pattern)) leaf = ir.SomePattern.name(leaf);
        if (leaf != .src) continue;
        if (std.mem.eql(u8, leafText(source, leaf.src), "_")) continue;
        v.bind(leaf);
    }
}

/// Whether payload binding `b` names one of `consts`: its leaf
/// (`payloadLeaf`) is a constant's name.
fn namesConst(source: []const u8, b: Sexp, consts: *const std.StringHashMapUnmanaged(void)) bool {
    const leaf = payloadLeaf(b);
    return leaf == .src and consts.contains(leafText(source, leaf.src));
}

/// The leaf of a variant pattern's binding `b` that may name a module
/// constant, which then tests the field (`.circle(K)`, `.circle(r: K)`):
/// the binding itself, or a named field's value. `.nil` for the `:r`
/// shorthand, one leaf in both slots, which always names a field and
/// binds it.
pub fn payloadLeaf(b: Sexp) Sexp {
    if (!b.isKind(.kwarg)) return b;
    const key = ir.Kwarg.name(b);
    const value = ir.Kwarg.value(b);
    return if (value == .src and key == .src and value.src.pos != key.src.pos) value else .nil;
}

fn bindingLeaves(source: []const u8, pattern: Sexp, consts: *const std.StringHashMapUnmanaged(void), out: *std.ArrayList(Sexp), a: std.mem.Allocator) !void {
    const Collect = struct {
        out: *std.ArrayList(Sexp),
        a: std.mem.Allocator,
        failed: bool = false,
        fn bind(self: *@This(), leaf: Sexp) void {
            self.out.append(self.a, leaf) catch {
                self.failed = true;
            };
        }
    };
    var c: Collect = .{ .out = out, .a = a };
    eachPatternBinding(source, pattern, consts, &c);
    if (c.failed) return error.OutOfMemory;
}

/// Whether `node` is a wait, `>t`: the call the wrapper builds for it,
/// whose method is the hidden `wait` (`Parser.waitCall`).
pub fn isWaitCall(node: Sexp) bool {
    return node.isKind(.call) and isWaitMember(ir.Call.callee(node));
}

/// Whether `member` is the callee of a wait, `>t`: its name is the
/// hidden `wait`.
pub fn isWaitMember(member: Sexp) bool {
    if (!member.isKind(.member)) return false;
    const name = ir.Member.name(member);
    return name == .src and name.src.id == hidden_id_base + @intFromEnum(HiddenName.wait);
}

/// The name of the module of the built-in types written in Rig, the
/// prelude: every program has it, so none imports it (`use std.prelude`
/// is rejected).
pub const builtin_module_name = "prelude";

/// The name every program's hidden import of the prelude binds, which
/// no program can write: names starting `__rig` are the compiler's, so
/// a program's own `prelude` never meets it.
pub const builtin_binding_name = "__rig_prelude";

/// The built-in types written in Rig, in `std/prelude.rig`, and its
/// error set `ParseError`: a program names them with no import, and its own declaration of one
/// hides it.
/// Each has a bit of `Parser.prelude_names`.
const builtin_type_names = std.StaticStringMap(u16).initComptime(.{
    .{ "Map", 1 << 0 },        .{ "Set", 1 << 1 },        .{ "Item", 1 << 2 },        .{ "Items", 1 << 3 },
    .{ "Keys", 1 << 4 },       .{ "Values", 1 << 5 },     .{ "Members", 1 << 6 },     .{ "HashMap", 1 << 7 },
    .{ "HashSet", 1 << 8 },    .{ "HashItems", 1 << 9 },  .{ "HashKeys", 1 << 10 },   .{ "HashValues", 1 << 11 },
    .{ "HashMembers", 1 << 12 }, .{ "Lanes", 1 << 13 },     .{ "ParseError", 1 << 14 },
});

/// The bit of `Parser.prelude_names` that says a module names the
/// built-in type `name`, or 0 when `name` is none.
pub fn builtinTypeBit(name: []const u8) u16 {
    return builtin_type_names.get(name) orelse 0;
}

/// The built-in types whose methods std's prelude may declare in Rig,
/// beside those the compiler implements: `pub fun String.trim(?@) ->
/// ?String`, `pub sub List[T: Ord].sort(!@)` (docs/internals/INTERNALS.md,
/// "Methods of built-in types written in std"). The prelude holds a
/// type's methods in a hidden object, `__rig_String`, and a call
/// `s.trim()` is checked again as `__rig_prelude.__rig_String.trim(s)`
/// (`Parser.preludeCalls`).
pub const BuiltinOwner = enum {
    string,
    u8,
    int,
    float,
    list,
    bool,

    const names = std.StaticStringMap(BuiltinOwner).initComptime(.{
        .{ "String", .string }, .{ "U8", .u8 }, .{ "Int", .int }, .{ "Float", .float }, .{ "List", .list }, .{ "Bool", .bool },
    });
    const hidden = std.StaticStringMap(BuiltinOwner).initComptime(.{
        .{ "__rig_String", .string }, .{ "__rig_U8", .u8 }, .{ "__rig_Int", .int }, .{ "__rig_Float", .float }, .{ "__rig_List", .list }, .{ "__rig_Bool", .bool },
    });

    /// The owner a declaration names, `String` in `fun String.trim`.
    pub fn named(text: []const u8) ?BuiltinOwner {
        return names.get(text);
    }

    /// The owner whose methods the prelude's hidden object `name` holds.
    pub fn ofHidden(name: []const u8) ?BuiltinOwner {
        return hidden.get(name);
    }

    /// The type as a program writes it.
    pub fn shown(o: BuiltinOwner) []const u8 {
        return switch (o) {
            .string => "String",
            .u8 => "U8",
            .int => "Int",
            .float => "Float",
            .list => "List",
            .bool => "Bool",
        };
    }

    /// The name of the prelude's hidden object that holds its methods.
    pub fn hiddenName(o: BuiltinOwner) []const u8 {
        return switch (o) {
            .string => "__rig_String",
            .u8 => "__rig_U8",
            .int => "__rig_Int",
            .float => "__rig_Float",
            .list => "__rig_List",
            .bool => "__rig_Bool",
        };
    }
};

/// A call of a method std's prelude declares on a built-in type, which
/// typecheck found (`Checker.preludeMethod`) and the statement holding
/// it is checked again as a call through the prelude's hidden object
/// (`Parser.preludeCalls`); `local` in the prelude itself, which names
/// the object without its module.
/// A call of a method the prelude declares on a built-in type
/// (`Parser.preludeCalls`): `read_self` when it reads its self, `?@`,
/// through a write view no place holds (a call's `!String`), which the
/// call it becomes takes as `?f()`, as a method of an object reads one.
/// A call std writes through a function of the type (`Checker.makerCall`):
/// a type call, `Map[K, V](capacity: n)`, is `Map[K, V].new(capacity: n)`,
/// and `BigInt(n)` is `BigInt.from_int(n)`; a conversion, `Float(a)` of a
/// BigInt, is `a.to_float()`.
/// `unshare`: the call stands under the `*` that makes its handle,
/// `*shared.Map[K, V]()`, which the function makes itself, so the `*`
/// goes.
pub const MakerCall = struct { node: parser.NodeId, name: []const u8, conversion: bool = false, unshare: bool = false };

pub const PreludeCall = struct { node: parser.NodeId, owner: BuiltinOwner, local: bool, read_self: bool = false, static: bool = false };

/// The names of the methods `source`, std's prelude, declares on the
/// built-in types (`BuiltinOwner`): a declaration at the left margin,
/// `[pub] [inline|called] fun|sub Owner[...].name`. A module that calls
/// a method of one of these names uses the prelude
/// (`Parser.preludeUse`), and its statement that does is checked under
/// a mark (`Parser.Mark.rewrite`). A function of the type, which takes no
/// self (`pub fun Int.parse(s: ?String)`), is entered as the type names
/// it, `Int.parse`, so that only a call so written uses the prelude, and
/// not every `parse` of another module.
pub fn preludeMethodNames(gpa: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!std.StringHashMapUnmanaged(void) {
    var out: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        var rest = line;
        inline for (.{ "pub ", "inline ", "called " }) |word| {
            if (std.mem.startsWith(u8, rest, word)) rest = rest[word.len..];
        }
        if (!std.mem.startsWith(u8, rest, "fun ") and !std.mem.startsWith(u8, rest, "sub ")) continue;
        rest = rest[4..];
        const owner = identAt(rest, 0);
        if (BuiltinOwner.named(owner) == null) continue;
        rest = rest[owner.len..];
        if (std.mem.startsWith(u8, rest, "[")) rest = rest[(std.mem.indexOfScalar(u8, rest, ']') orelse continue) + 1 ..];
        if (!std.mem.startsWith(u8, rest, ".")) continue;
        const name = identAt(rest, 1);
        if (name.len == 0) continue;
        // Past the function's own compile-time parameters, `sort_by[K: Ord]`.
        var after = rest[1 + name.len ..];
        if (std.mem.startsWith(u8, after, "[")) after = after[(std.mem.indexOfScalar(u8, after, ']') orelse continue) + 1 ..];
        const params = std.mem.trimStart(u8, after, "(");
        const static = !std.mem.startsWith(u8, std.mem.trimStart(u8, params, "?!<"), "@");
        try out.put(gpa, if (static) try std.mem.concat(gpa, u8, &.{ owner, ".", name }) else name, {});
    }
    return out;
}

/// Whether `leaf` is the hidden name of the module of the built-in types
/// written in Rig (`Parser.preludeUse`).
pub fn isBuiltinModuleLeaf(leaf: Sexp) bool {
    return leaf == .src and leaf.src.id == hidden_id_base + @intFromEnum(HiddenName.builtin_module);
}

/// The name of the binding that holds a `for` loop's source.
pub fn hiddenIteratorName() []const u8 {
    return HiddenName.iterator.text();
}

/// The name of the binding that holds a chain's source.
pub fn hiddenChainName() []const u8 {
    return HiddenName.chain_source.text();
}

/// The last position a hidden leaf takes (`Parser.hiddenPos`): the two
/// above it are sema's sentinels (`sema.imported_decl_pos`), and a leaf
/// there ends with no overflow.
pub const last_hidden_pos: u32 = std.math.maxInt(u32) - 2;

/// Leaf ids from here to `hidden_id_base` are bytes (`byteLeaf`).
const byte_id_base: u16 = 0xFE00;

/// The id of the name of a capture of a field path (`|?p.a|`), whose leaf
/// spans the path from its sigil, so that it holds a position no other
/// leaf does (the path's root holds its own), and reads as the path.
const path_capture_id: u16 = byte_id_base - 1;

/// Leaf ids from here to `path_capture_id` are names a rewrite wrote
/// whose text no source of the module need hold (`Parser.namedLeaf`): a
/// group's field, declared in any module, where a group or a spread
/// becomes the parameters and keyword arguments it means. Each id is one
/// text, the same in every module (`named_texts`).
const named_id_base: u16 = 0xC000;

/// The texts of the named leaves, by id from `named_id_base`, and the id
/// of each: kept for the process, since a tree of any module may hold
/// them, and one text has one id. The compiler checks modules on one
/// thread.
var named_texts: std.ArrayList([]const u8) = .empty;
var named_ids: std.StringHashMapUnmanaged(u16) = .empty;

/// The id of a named leaf of `text` (`named_texts`); out of memory past
/// the ids there are.
fn namedId(text: []const u8) std.mem.Allocator.Error!u16 {
    if (named_ids.get(text)) |id| return id;
    if (named_texts.items.len >= path_capture_id - named_id_base) return error.OutOfMemory;
    const a = std.heap.page_allocator;
    const copy = try a.dupe(u8, text);
    const id: u16 = @intCast(named_id_base + named_texts.items.len);
    try named_texts.append(a, copy);
    try named_ids.put(a, copy, id);
    return id;
}

/// Whether `leaf` is a named leaf a rewrite wrote (`Parser.namedLeaf`),
/// which stands where its home is: a name in it is looked up there.
pub fn isNamedLeaf(leaf: Sexp) bool {
    return leaf == .src and leaf.src.id >= named_id_base and leaf.src.id < path_capture_id;
}

/// Whether `leaf` names a capture of a field path, `|?@template|`: the
/// capture's value is then what its sigil makes (`Parser.capturePlace`).
pub fn isPathCapture(leaf: Sexp) bool {
    return leaf == .src and leaf.src.id == path_capture_id;
}

/// Each byte's value in decimal, the text of its leaf.
const byte_texts = blk: {
    @setEvalBranchQuota(100_000);
    var texts: [256][]const u8 = undefined;
    for (&texts, 0..) |*t, i| t.* = std.fmt.comptimePrint("{d}", .{i});
    break :blk texts;
};

/// Whether `leaf` is a name a rewrite built (`hiddenLeaf`), such as the
/// `next` a `for` over an iterator calls.
pub fn isHiddenLeaf(leaf: Sexp) bool {
    return leaf == .src and leaf.src.id >= hidden_id_base;
}

/// Leaf ids from here are hidden names; the lexer's are keyword ordinals.
const hidden_id_base: u16 = 0xFF00;

/// The built-in APIs a bound or a type's header names (docs/design/apis.md,
/// Stage 2). The first five are facts the compiler derives from a type's
/// parts; `Eq`, `Hash`, `Ord`, and `Print` a type may give a meaning of
/// its own by naming them on its header; the number APIs only the
/// built-in numbers provide.
pub const Api = enum {
    Copy,
    Clone,
    Owned,
    Sends,
    Syncs,
    Eq,
    Hash,
    Ord,
    Print,
    Num,
    Integer,
    Signed,
    /// What a `for` loop walks: a type that declares `next(!@) -> T?`,
    /// whose `Item` is `T` (`sema.iterItem`); derived, never named on a
    /// header.
    Iter,

    /// The API a name spells, or null.
    pub fn named(text: []const u8) ?Api {
        return std.meta.stringToEnum(Api, text);
    }
};

/// The text of a leaf: the source it spans, or its name when the rewrite
/// built it (`hiddenLeaf`, `Parser.namedLeaf`). Every pass reads a name
/// through this.
pub fn leafText(source: []const u8, leaf: parser.Src) []const u8 {
    if (leaf.id >= hidden_id_base) return @as(HiddenName, @enumFromInt(leaf.id - hidden_id_base)).text();
    if (leaf.id >= byte_id_base) return byte_texts[leaf.id - byte_id_base];
    if (leaf.id >= named_id_base and leaf.id < path_capture_id) return named_texts.items[leaf.id - named_id_base];
    if (leaf.id == path_capture_id) return diag.textBetween(source, leaf.pos + 1, leafEnd(source, leaf));
    return diag.textBetween(source, leaf.pos, leafEnd(source, leaf));
}

/// Where a leaf's text ends: `pos + len`, and for a leaf of a token over
/// 65534 bytes (its `len` is 65535, `@longtokens`) the end of the token
/// the generated lexer scans from its start. That lexer keeps no state
/// between tokens, and the wrapper builds no long token, so this is the
/// end the parser kept for the token (`Parser.parseTree` checks it).
/// Every end of a leaf is read here.
pub fn leafEnd(source: []const u8, leaf: parser.Src) u32 {
    if (leaf.len < std.math.maxInt(u16) or leaf.pos >= source.len) return leaf.pos + leaf.len;
    var lx = BaseLexer.init(source);
    lx.pos = leaf.pos;
    return endOf(&lx, lx.next());
}

/// `sexp`'s span as far as its leaves tell. Keywords and punctuation are
/// not leaves, so this is a fallback for trees without the parser's
/// spans; it is empty at 0 for a node without leaves.
pub fn leafSpan(source: []const u8, sexp: Sexp) diag.Span {
    switch (sexp) {
        .src => |s| return .{ .start = s.pos, .end = leafEnd(source, s) },
        .list => {
            var out: ?diag.Span = null;
            for (sexp.items()) |c| {
                const cs = leafSpan(source, c);
                if (cs.end == 0) continue;
                out = if (out) |o| .{ .start = @min(o.start, cs.start), .end = @max(o.end, cs.end) } else cs;
            }
            return out orelse .empty;
        },
        else => return .empty,
    }
}

/// Print `tree` on one line as `Sexp.write` does, with the whole text of
/// a leaf of a token over 65534 bytes (`leafText`), which `Sexp.write`
/// does not hold.
pub fn writeTree(tree: Sexp, source: []const u8, w: *std.Io.Writer) std.Io.Writer.Error!void {
    var stack: std.ArrayList([]const Sexp) = .empty;
    defer stack.deinit(std.heap.page_allocator);
    var s = tree;
    while (true) {
        // Whether the next item of the innermost list follows another.
        var sep = true;
        switch (s) {
            .nil => try w.writeAll("_"),
            .tag => |t| try w.writeAll(std.enums.tagName(parser.Tag, t) orelse "?"),
            .src => |x| if (x.id == path_capture_id) try w.writeAll(leafText(source, x)) else {
                try w.writeAll(diag.textBetween(source, x.pos, leafEnd(source, x)));
                if (x.id != 0) try w.print("#{d}", .{x.id});
            },
            .str => |x| try w.print("\"{s}\"", .{x}),
            .list => |l| {
                try w.writeByte('(');
                stack.append(std.heap.page_allocator, l.items()) catch return error.WriteFailed;
                sep = false;
            },
        }
        while (true) {
            if (stack.items.len == 0) return;
            const rest = &stack.items[stack.items.len - 1];
            if (rest.len > 0) {
                if (sep) try w.writeByte(' ');
                s = rest.*[0];
                rest.* = rest.*[1..];
                break;
            }
            _ = stack.pop();
            try w.writeByte(')');
            sep = true;
        }
    }
}

/// How a `for` over an iterator walks its source, which decides the
/// `while` it is rewritten into (docs/internals/INTERNALS.md, "Loops over an
/// iterator").
pub const IterSource = enum {
    /// A place the loop advances where it stands: `for x in it` and
    /// `for x in !it` are `while (!it).next() as x`.
    place,
    /// A value made here, held in a hidden binding for the whole loop:
    /// `for x in mk()`, or `for x in ?b.each()`, whose `?` views the
    /// call's self as before any call.
    made,
    /// A place the loop takes (`for x in <it`), moved into the hidden
    /// binding it holds for the whole loop.
    moved,
};

/// What a chain walks (`Chain`): an iterator, which the loop advances in
/// place; a List, array, or slice, read by element; or a range.
pub const ChainSource = enum { iterator, elements, range };

/// A chain typecheck found (`Parser.elaborateChains`): the call of its
/// consumer, or the `for` whose source it is, and what it walks.
/// `copies`: an element of a List, array, or slice source is plain data,
/// which a loop's item copies; else the loop views it, and a consumer
/// that keeps one keeps its index (`Parser.lowerPeel`).
/// `zip` and `zip_copies` say the same of a `zip`'s second source.
/// `scope`: the scope it stands in, where its loop's names are declared.
/// `entries`: a `for k, v` over a Map's entries, whose two names are each
/// entry's key and value rather than a count and the item.
pub const Chain = struct { node: parser.NodeId, source: ChainSource, stages: usize, copies: bool = true, zip: ChainSource = .elements, zip_copies: bool = true, scope: u32 = 0, entries: bool = false };

/// A group typecheck found (`Parser.flattenGroups`), `..net: Net` in a
/// function's parameters, whose fields become the function's name-only
/// parameters: its `(group_param ...)` node, its type's fields in the
/// order declared, and, for a type declared in this module, each field's
/// type as written there, copied into its parameter's `field_of`.
pub const GroupSite = struct {
    node: parser.NodeId,
    /// The position of the group's name.
    name: u32 = 0,
    fields: []const []const u8,
    field_types: []const Sexp = &.{},
    /// Which fields move (Core §1: an owner, a handle), in the order of
    /// `fields`: the binding of a group used whole takes each with `<`,
    /// and its field reads then read the binding.
    moves: []const bool = &.{},
};

/// A name in a function's body that names its group (`GroupSite`), by
/// the position of the group's name: `member` is the node of a field
/// read, `net.timeout`, which reads the field's parameter, or 0 where the
/// body uses the group whole, at the leaf at `pos`, which then binds the
/// group's value at the body's start.
pub const GroupUse = struct { group: u32, pos: u32, member: parser.NodeId = 0 };

/// A spread typecheck found (`Parser.expandSpreads`), `..cfg.net` in a
/// call or a constructor: its node, the fields it gives, those no
/// keyword of the call names, in the order declared, and, where its
/// operand is a group the function received, the position of the
/// group's name, whose fields are its parameters.
pub const SpreadSite = struct {
    node: parser.NodeId,
    fields: []const []const u8,
    group: ?u32 = null,
    /// The sigil the spread is written with, `..<v` or `..+v`, which each
    /// field it gives that moves takes (`moves`, in the order of
    /// `fields`); a field that copies is copied.
    sigil: SpreadSigil = .none,
    moves: []const bool = &.{},
};

/// The sigil of a spread: none (`..v`), `<` (`..<v`), or `+` (`..+v`).
pub const SpreadSigil = enum { none, move, clone };

/// The stages a chain may take, in a call on a `for` source whose type
/// declares no method of the name. `enumerate` is found only to be
/// rejected (`StdFormCheck.noEnumerate`): a `for` with two names counts
/// its items, as a hidden `enumerate` at the chain's end
/// (`Parser.lowerIterChain`). `reverse` is a chain's first stage alone,
/// over a source with two ends (`StdFormCheck.reverseStage`).
pub const chain_stages = [_][]const u8{ "map", "filter", "take", "skip", "enumerate", "zip", "reverse" };

/// The consumers that end a chain.
pub const chain_consumers = [_][]const u8{ "sum", "count", "reduce", "collect", "any", "all", "find", "min", "max", "min_by", "max_by" };

pub fn isChainStage(name: []const u8) bool {
    for (chain_stages) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

pub fn isChainConsumer(name: []const u8) bool {
    for (chain_consumers) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

/// Whether `node` is a call of a method named as a chain's stage or
/// consumer, which typecheck may find is a chain (`Checker.chainCall`).
fn mayBeChain(source: []const u8, node: Sexp) bool {
    if (!node.isKind(.call) or !ir.Call.callee(node).isKind(.member)) return false;
    const name = ir.Member.name(ir.Call.callee(node));
    if (name != .src) return false;
    return chain_names.has(leafText(source, name.src));
}

/// The built-in types no type call is a maker's call of
/// (`Parser.mayBeMakerCall`): each constructs or converts.
const no_maker_types = std.StaticStringMap(void).initComptime(.{
    .{"List"}, .{"String"}, .{"Int"}, .{"Bool"}, .{"U8"}, .{"U16"}, .{"U32"}, .{"U64"}, .{"I8"}, .{"I16"}, .{"I32"}, .{"I64"},
    .{"F32"}, .{"Cell"}, .{"Signal"}, .{"Tasks"}, .{"Simd"}, .{"Table"}, .{"Slot"}, .{"Chan"}, .{"Actor"}, .{"Frozen"},
});

/// The names a chain's stages and consumers have (`mayBeChain`).
const chain_names = std.StaticStringMap(void).initComptime(blk: {
    var kvs: [chain_stages.len + chain_consumers.len]struct { []const u8 } = undefined;
    for (chain_stages ++ chain_consumers, 0..) |n, i| kvs[i] = .{n};
    break :blk kvs;
});

/// A string literal typecheck found where a `U8` or a `[N]U8` goes
/// (`Parser.byteLiterals`): the position of its leaf and its bytes.
pub const ByteLiteral = struct { pos: u32, bytes: []const u8, array: bool };

/// Another language's form a parse error names, whose fix the fix-it
/// table holds (`sema.habitRow`): the error's message ends with `says`,
/// the row's own text.
pub const Habit = enum {
    /// `pair.0`.
    tuple_index,

    pub fn says(h: Habit) []const u8 {
        return switch (h) {
            .tuple_index => "; Rig has no tuples: name the parts in an `obj`, and read each by its name",
        };
    }
};

pub const Parser = struct {
    base: BaseParser,
    /// Whether the module slices text, `s[a..b]` of a `?String` or a
    /// `Static` (`CallCheck.synthSlice`): the proofs pass looks for rune
    /// boundaries only then.
    slices_text: bool = false,
    /// Set when parsing succeeded but the tree was rejected.
    failure: ?diag.Diagnostic = null,
    /// The definitions after the first rejected one that also leave
    /// out their parameter list, each reported, so that one run shows
    /// every header to fix.
    more_failures: std.ArrayList(diag.Diagnostic) = .empty,
    /// Another language's form the parse error names (`diagnostic`),
    /// which the fix-it table has a row for.
    habit: ?Habit = null,
    /// How many hidden leaves `hiddenPos` has placed; each takes the
    /// next position past the end of the source, which no leaf of the
    /// source holds, so facts keyed by position stay apart.
    padded: u32 = 0,
    /// Where each hidden leaf `hiddenPos` placed belongs (the start of a
    /// padded closure, or the name a chain's names stand for), so a
    /// diagnostic about it points into the source.
    pad_homes: std.ArrayList(u32) = .empty,
    /// What the wrapper learns of a node that the tree does not hold: a
    /// bit per node id for each `Mark` (`mark`, `marked`).
    marks: std.EnumArray(Mark, std.DynamicBitSetUnmanaged) = .initFill(.{}),
    /// The leaves a group's rewrite wrote that read one of its fields'
    /// parameters (`net.timeout` as `timeout`, and the fields a spread of
    /// the group gives), by position, with the name leaf of the parameter
    /// each names: each is that parameter, whatever the body declares of
    /// its name (`Parser.elaborateOptions`).
    group_targets: std.AutoHashMapUnmanaged(u32, Sexp) = .empty,
    /// The names of the objects and enums the module declares, whose
    /// type calls construct them (`mayBeMakerCall`): any other type
    /// named with a capital, an alias or another module's, may be one
    /// std writes through a function of the type.
    local_types: std.StringHashMapUnmanaged(void) = .empty,
    /// The names of the module's constants (`isModuleConst`): one that a
    /// payload pattern names tests the field, and binds nothing
    /// (`payloadLeaf`), unless a local hides it, which the resolver
    /// decides; the wrapper's `matches` rules read these.
    module_consts: std.StringHashMapUnmanaged(void) = .empty,
    /// How many string literals and calls that may be chains the walk has
    /// met (`rewrite`).
    rewritable: u32 = 0,
    /// How many groups and spreads the walk has met, which flag the
    /// module's declaration that holds each, inside its blocks too.
    options: u32 = 0,
    /// The block the last loop a chain's rewrite made runs its body in
    /// (`ChainLowering.loop`).
    chain_body: Sexp = .nil,
    /// The methods declared outside a body that name no type of this
    /// module as it declares it (`fun Nope.m()`, `fun geo.Point.m()`),
    /// each as written, `pub` included; the checker says why.
    detached: std.ArrayList(Sexp) = .empty,

    /// How many `obj` or `enum` bodies the node being rewritten is in: a
    /// function there is a method.
    type_depth: u32 = 0,
    /// The module is the prelude, which declares the built-in types it
    /// names (`preludeUse`).
    prelude: bool = false,
    /// The built-in types written in Rig the module names, a bit each
    /// (`builtinTypeBit`), which resolve declares for it
    /// (`resolve.registerPrelude`).
    prelude_names: u16 = 0,
    /// The names of the methods the prelude declares on built-in types
    /// (`preludeMethodNames`), which the module graph gives each module
    /// it parses; a call of one may be one of them.
    prelude_methods: ?*const std.StringHashMapUnmanaged(void) = null,

    /// Every pass walks the tree recursively; deeper trees are rejected
    /// here instead of exhausting the stack later.
    pub const max_tree_depth = 1000;

    /// A fact of a node the wrapper learns and the tree does not hold.
    pub const Mark = enum {
        /// A statement of a block, or a declaration of the module, that
        /// holds, outside any block of its own, a string literal, which
        /// typecheck may find is a byte or bytes, or a call of a method
        /// named as a chain's stage or consumer, which may be a chain: the
        /// statement is then checked again in the form it is rewritten
        /// into (`Checker.checkRewritten`).
        rewrite,
        /// A `(read place)`, `(write place)`, or `(move place)` self
        /// written in front of the call (`!v.push(x)`), not in
        /// parentheses.
        self_sigil,
        /// A `(share x)` or `(weak x)` whose operand has a `?` suffix
        /// inside parentheses that open right after the sigil (`*(T?)`).
        paren_suffix,
        /// A binding by which the loop of a `for` over a chain binds one
        /// of the `for`'s names in its body (`lowerForChain`): a loop
        /// binding, as immutable as any `for`'s.
        loop_name,
        /// A `for` over a Map or a Set, whose source the checker wrote
        /// again as the `items()` it walks (`tableLoop`).
        table_loop,
        /// A `table_loop` over a Map, whose two names are each entry's
        /// key and value (`Chain.entries`).
        entries_loop,
        /// A `(read place)` the read-view projection made of a place
        /// written bare (`check/projection.zig`, `project` and
        /// `chainRoot`): where the
        /// place is read in place (a clone, a comparison, a hash), emit
        /// writes the bare place's code (`isProjected`).
        projected,
        /// A sigil before a block `if`, `match`, or `loop` (rig.grammar's
        /// `bform`), not over a join in parentheses: `?` and `+` go on
        /// each of its leaves (`Checker.dropBlockSigils`,
        /// `Checker.spreadClones`), and `<` and `!` are rejected.
        block_sigil,
        /// A block form that had a `?` before it, now on each leaf
        /// (`Checker.dropBlockSigils`): a message says it was written.
        block_viewed,
        /// A `(read leaf)` the `?` before a block form put on one of its
        /// leaves (`Projection.synthBlockView`): it counts as written
        /// there (`Checker.writtenRead`), so a leaf that copies is kept
        /// as a view too.
        leaf_viewed,
        /// A call written through its self's type, `List.sum(xs)`, and
        /// rewritten as the method call it means, `xs.sum()`
        /// (`ownCalls`): it is the type's own, whatever an API adds.
        own_call,
    };

    pub fn mark(self: *Parser, m: Mark, node: Sexp) std.mem.Allocator.Error!void {
        const bits = self.marks.getPtr(m);
        const id = node.list.id;
        if (id >= bits.bit_length) try bits.resize(self.allocator(), @max(id + 1, 2 * bits.bit_length), false);
        bits.set(id);
    }

    /// Take mark `m` from `node`.
    pub fn unmark(self: *Parser, m: Mark, node: Sexp) void {
        if (self.marked(m, node)) self.marks.getPtr(m).unset(node.list.id);
    }

    /// Whether `node` has mark `m`.
    pub fn marked(self: *const Parser, m: Mark, node: Sexp) bool {
        return node == .list and self.markedId(m, node.list.id);
    }

    /// `marked`, of the node whose id is `id`.
    pub fn markedId(self: *const Parser, m: Mark, id: parser.NodeId) bool {
        const bits = self.marks.getPtrConst(m);
        return id < bits.bit_length and bits.isSet(id);
    }

    pub fn init(alloc: std.mem.Allocator, source: []const u8) Parser {
        return .{ .base = BaseParser.init(alloc, source) };
    }

    /// Start over on `source` as `init` would, keeping the memory of
    /// earlier parses for the next (`BaseParser.reset`). Every tree and
    /// everything the wrapper recorded about one is gone, so nothing from
    /// an earlier parse may be held across it.
    pub fn reset(self: *Parser, source: []const u8) void {
        // What the wrapper holds lives in the base's arena, which the
        // base's reset frees: its own fields only go back to their
        // defaults.
        self.base.reset(source);
        self.* = .{ .base = self.base };
    }

    /// A parser over a directory module's files joined, each but the
    /// last ending at the matching `ends` position (`Lexer.ends`).
    pub fn initFiles(alloc: std.mem.Allocator, source: []const u8, ends: []const u32) Parser {
        var p = init(alloc, source);
        const lexer = &p.base.lexer;
        lexer.ends = ends;
        // The parser read its first token as it started: the files before
        // it hold none.
        while (lexer.crossesFile(lexer.prev_pos)) lexer.file += 1;
        return p;
    }

    pub fn deinit(self: *Parser) void {
        self.base.deinit();
    }

    /// Parse and rewrite into the semantic IR. On `error.ParseError`,
    /// `diagnostic()` describes the failure.
    pub fn parseProgram(self: *Parser) !Sexp {
        return self.parseOnce() catch |err| {
            const lexer = &self.base.lexer;
            const fixes = lexer.fixes orelse return err;
            if (err != error.ParseError or fixes.len == 0) return err;
            // A token read as its new spelling (`Lexer.fixes`) did not make
            // the source parse: it is parsed again as written, so the error
            // is the one the source has.
            fixes.len = 0;
            const ends = lexer.ends;
            const prelude = self.prelude;
            const prelude_methods = self.prelude_methods;
            self.reset(self.base.source);
            self.prelude = prelude;
            self.prelude_methods = prelude_methods;
            const again = &self.base.lexer;
            again.ends = ends;
            while (again.crossesFile(again.prev_pos)) again.file += 1;
            return self.parseOnce();
        };
    }

    /// The tokens the lexer read as their new spelling
    /// (`Lexer.fixes`) in a source that parsed.
    pub fn tokenFixes(self: *const Parser) []const Lexer.Fix {
        const fixes = self.base.lexer.fixes orelse return &.{};
        return fixes.items();
    }

    /// The lexer's error that ended a parse that failed at one, as
    /// `diagnostic` reports it; null when the parse failed otherwise.
    pub fn lexError(self: *Parser) ?Lexer.LexError {
        if (self.failure != null) return null;
        const failure = self.base.lastError() orelse return null;
        return if (failure.cat == .err) self.base.lexer.err else null;
    }

    fn parseOnce(self: *Parser) !Sexp {
        const tree = try self.rewrite(try self.parseTree());
        // Spacing is checked once the source parses, so that an error in
        // the parse is the one reported.
        if (self.failure == null) {
            const lexer = &self.base.lexer;
            for (lexer.layouts[0..lexer.layout_count]) |sp| {
                if (self.afterOnce(sp)) continue;
                const d: diag.Diagnostic = .{ .severity = .@"error", .pos = sp.pos, .end = sp.pos + sp.len, .message = self.layoutMessage(sp) };
                if (self.failure == null) self.failure = d else try self.more_failures.append(self.allocator(), d);
            }
        }
        if (self.failure != null) return error.ParseError;
        return tree;
    }

    /// Whether spacing record `sp` is the sigil that starts the type after
    /// `once` in a parameter (`f: once ?fun() -> T`), where `once` is a
    /// keyword, not a value the sigil would follow.
    fn afterOnce(self: *Parser, sp: Lexer.Layout) bool {
        const src = self.base.source;
        var i = sp.pos;
        while (i > 0 and isSpace(src[i - 1])) i -= 1;
        if (i < 4 or !std.mem.eql(u8, src[i - 4 .. i], "once")) return false;
        var j = i - 4;
        if (j > 0 and (std.ascii.isAlphanumeric(src[j - 1]) or src[j - 1] == '_')) return false;
        while (j > 0 and isSpace(src[j - 1])) j -= 1;
        return j > 0 and src[j - 1] == ':';
    }

    /// Why an operator's spacing is wrong, with the text to write.
    fn layoutMessage(self: *Parser, sp: Lexer.Layout) []const u8 {
        const src = self.base.source;
        const op = src[sp.pos .. sp.pos + sp.len];
        const left = operandBefore(src, sp.pos) orelse "a";
        const right = operandAfter(src, sp.pos + sp.len) orelse "b";
        // `print -1`: a call without its parentheses.
        if (sp.kind == .infix_before and isOutputCall(left)) return self.format("`{s}` is called with parentheses: `{s}({s}{s})`", .{ left, left, op, right });
        return switch (sp.kind) {
            .infix_before => if (prefixMeaning(op)) |m|
                self.format("`{s} {s}{s}`: an operator has the same spacing on both sides; write `{s} {s} {s}` to {s}, or `{s}, {s}{s}` to {s} `{s}` as a value of its own", .{ left, op, right, left, op, right, m.infix, left, op, right, m.prefix, right })
            else if (std.mem.eql(u8, op, "..") or std.mem.eql(u8, op, "..="))
                self.format("`{s} {s}{s}`: an operator has the same spacing on both sides; write `{s}{s}{s}` or `{s} {s} {s}`", .{ left, op, right, left, op, right, left, op, right })
            else
                self.format("`{s} {s}{s}`: an operator has the same spacing on both sides; write `{s} {s} {s}`", .{ left, op, right, left, op, right }),
            .infix_after => if (std.mem.eql(u8, op, "..") or std.mem.eql(u8, op, "..="))
                self.format("`{s}{s} {s}`: an operator has the same spacing on both sides; write `{s}{s}{s}` or `{s} {s} {s}`", .{ left, op, right, left, op, right, left, op, right })
            else
                self.format("`{s}{s} {s}`: an operator has the same spacing on both sides; write `{s} {s} {s}`", .{ left, op, right, left, op, right }),
            .postfix => if (sp.pos + sp.len < src.len and !isSpace(src[sp.pos + sp.len]))
                self.format("`{s} {s}{s}`: a `{s}` after a value touches it; write `{s}{s}{s}`", .{ left, op, right, op, left, op, right })
            else
                self.format("`{s} {s}`: a postfix `{s}` touches what it follows; write `{s}{s}`", .{ left, op, op, left, op }),
            .member => self.format("a member `.` touches both sides; write `{s}.{s}`", .{ left, right }),
            .enum_dot => self.format("`.` touches the name after it; write `.{s}`", .{right}),
            .call_bracket => if (bracketAfter(src, sp.pos)) |args|
                self.format("`{s} {s}`: a call's or index's bracket touches what it follows; write `{s}{s}`", .{ left, args, left, args })
            else
                self.format("`{s} {s}`: a call's or index's bracket touches what it follows; write `{s}{s}`", .{ left, op, left, op }),
            .range_end => if (sp.pos + sp.len < src.len and src[sp.pos + sp.len] == ']')
                self.format("a range's `..` touches its only bound; write `{s}..`", .{left})
            else
                self.format("a range's `{s}` touches its only bound; write `{s}{s}`", .{ op, op, right }),
            .closure_hanging => self.format("a closure body below its bar list ends with `{s}` on a line of its own: end this line before the `{s}`, and write `{s}` on the next line at the indentation of the line that opened it (column {d}); a one-line body may instead follow the bar list on its line", .{ op, op, op, sp.column + 1 }),
            .closure_close => self.format("a closure body below its bar list ends where the `{c}` around it stands alone at the start of a line, at the indentation of the line that opened it (column {d})", .{ closerOf(src, sp), sp.column + 1 }),
            .closure_indent => self.format("write this `{s}`, which ends a closure body below its bar list, at the indentation of the line that opened it (column {d})", .{ op, sp.column + 1 }),
        };
    }

    /// The bracket that closes the island a `closure_close` ends.
    fn closerOf(src: []const u8, sp: Lexer.Layout) u8 {
        // The opening bracket is on the line at `column`'s indentation
        // above; the island's bracket is the innermost one open there.
        var depth: i32 = 0;
        var p = sp.pos;
        while (p > 0) {
            p -= 1;
            switch (src[p]) {
                ')', ']' => depth += 1,
                '(', '[' => {
                    if (depth == 0) return if (src[p] == '(') ')' else ']';
                    depth -= 1;
                },
                else => {},
            }
        }
        return ')';
    }

    const Meaning = struct { infix: []const u8, prefix: []const u8 };

    /// What an operator that is also a prefix sigil does in each place.
    fn prefixMeaning(op: []const u8) ?Meaning {
        if (op.len != 1) return null;
        return switch (op[0]) {
            '<' => .{ .infix = "compare", .prefix = "move" },
            '>' => .{ .infix = "compare", .prefix = "wait for" },
            '-' => .{ .infix = "subtract", .prefix = "negate" },
            '+' => .{ .infix = "add", .prefix = "clone" },
            '*' => .{ .infix = "multiply", .prefix = "share" },
            else => null,
        };
    }

    /// The operand that ends at `end` (past whitespace, line breaks
    /// included, and a comment that ends a line), as written, when it is
    /// short: a name, a literal, or a call or index on one (`f(x)`,
    /// `a.b[i]`).
    fn operandBefore(src: []const u8, end: u32) ?[]const u8 {
        var e: usize = end;
        while (true) {
            while (e > 0 and (src[e - 1] == ' ' or src[e - 1] == '\t' or src[e - 1] == '\r')) e -= 1;
            if (e == 0 or src[e - 1] != '\n') break;
            // The line before may end in a comment, which is no operand.
            e -= 1;
            const line = if (std.mem.lastIndexOfScalar(u8, src[0..e], '\n')) |nl| nl + 1 else 0;
            if (commentStart(src[line..e])) |c| e = line + c;
        }
        var s = e;
        while (s > 0) {
            const c = src[s - 1];
            if (c == ')' or c == ']') {
                const open: u8 = if (c == ')') '(' else '[';
                var depth: u32 = 0;
                while (s > 0) {
                    s -= 1;
                    if (src[s] == '\n') return null;
                    if (src[s] == c) depth += 1;
                    if (src[s] == open) {
                        depth -= 1;
                        if (depth == 0) break;
                    }
                }
            } else if (c == '"' or c == '\'') {
                s -= 1;
                while (s > 0 and src[s - 1] != c) : (s -= 1) if (src[s - 1] == '\n') return null;
                if (s == 0) return null;
                s -= 1;
            } else if (isIdentCont(c) or c == '.' or c == '?' or c == '!') {
                s -= 1;
            } else break;
        }
        while (s < e and (src[s] == '.' or src[s] == '?' or src[s] == '!')) s += 1;
        if (s == e or e - s > 24) return null;
        return src[s..e];
    }

    /// The bracketed text that starts at `open`, `(x)` or `[0]`, when it
    /// closes on its line and is short.
    fn bracketAfter(src: []const u8, open: u32) ?[]const u8 {
        const want: u8 = if (src[open] == '(') ')' else ']';
        var depth: u32 = 0;
        var e: usize = open;
        while (e < src.len and e - open <= 24) : (e += 1) {
            switch (src[e]) {
                '(', '[' => depth += 1,
                ')', ']' => {
                    depth -= 1;
                    if (depth == 0) return if (src[e] == want) src[open .. e + 1] else null;
                },
                '\n' => return null,
                else => {},
            }
        }
        return null;
    }

    /// Where a comment starts on `line`: its first `#` outside a string.
    fn commentStart(line: []const u8) ?usize {
        var i: usize = 0;
        while (i < line.len) : (i += 1) switch (line[i]) {
            '#' => return i,
            '"', '\'' => {
                const q = line[i];
                i += 1;
                while (i < line.len and line[i] != q) : (i += 1) {
                    if (q == '"' and line[i] == '\\') i += 1;
                }
            },
            else => {},
        };
        return null;
    }

    /// The operand that starts at `start` (past whitespace on its line),
    /// as written, when it is short.
    fn operandAfter(src: []const u8, start: u32) ?[]const u8 {
        var s: usize = start;
        while (s < src.len and (src[s] == ' ' or src[s] == '\t')) s += 1;
        var e = s;
        while (e < src.len and std.mem.findScalar(u8, "<?!+-*~.", src[e]) != null) e += 1;
        if (e < src.len and (src[e] == '"' or src[e] == '\'')) {
            const q = src[e];
            e += 1;
            while (e < src.len and src[e] != q and src[e] != '\n') e += 1;
            if (e == src.len or src[e] != q) return null;
            e += 1;
        }
        while (e < src.len) {
            const c = src[e];
            if (isIdentCont(c) or c == '.') {
                e += 1;
            } else if (c == '(' or c == '[') {
                const close: u8 = if (c == '(') ')' else ']';
                var depth: u32 = 0;
                while (e < src.len) : (e += 1) {
                    if (src[e] == '\n') return null;
                    if (src[e] == c) depth += 1;
                    if (src[e] == close) {
                        depth -= 1;
                        if (depth == 0) break;
                    }
                }
                if (e == src.len) return null;
                e += 1;
            } else break;
        }
        while (e > s and src[e - 1] == '.') e -= 1;
        if (e == s or e - s > 24) return null;
        return src[s..e];
    }

    /// Parse without the IR rewrites: the grammar's own output.
    pub fn parseTree(self: *Parser) !Sexp {
        const tree = try self.base.parseProgram();
        // `leafEnd` finds a long token's end by scanning it again.
        for (self.base.longTokenEnds.items) |kept| {
            const leaf: parser.Src = .{ .pos = kept.pos, .len = std.math.maxInt(u16), .id = 0 };
            if (leafEnd(self.base.source, leaf) != kept.end) @panic("a token over 65534 bytes scans to another end than the parser kept");
        }
        if (tooDeep(tree, 0)) |deep| {
            self.reject(deep, "expression is nested too deeply or too long; split it with named intermediate values");
            return error.ParseError;
        }
        return tree;
    }

    /// Reject the tree at `node`, unless it is already rejected.
    fn reject(self: *Parser, node: Sexp, message: []const u8) void {
        if (self.failure != null) return;
        const at = self.span(node);
        self.failure = .{ .severity = .@"error", .pos = at.start, .end = at.end, .message = message };
    }

    /// The source span of a node (see `BaseParser.span`).
    /// A hidden parameter of a padded closure spans the start of its
    /// closure, not the positions past the source's end its leaf holds.
    pub fn span(self: *const Parser, sexp: Sexp) parser.Span {
        if (sexp == .src and sexp.src.pos >= self.base.source.len) {
            const k = sexp.src.pos - self.base.source.len;
            if (k >= 1 and k <= self.pad_homes.items.len) {
                const home = self.pad_homes.items[k - 1];
                return .{ .start = home, .end = home };
            }
        }
        return self.base.span(sexp);
    }

    /// The first subtree nested `max_tree_depth` deep, or null.
    fn tooDeep(sexp: Sexp, depth: u32) ?Sexp {
        if (sexp != .list) return null;
        if (depth == max_tree_depth) return sexp;
        for (sexp.items()) |item| if (tooDeep(item, depth + 1)) |deep| return deep;
        return null;
    }

    /// Why parsing failed: at the token where the parser stopped, or the
    /// rejected tree. A token the parser did not expect is followed by
    /// what it expected there, when that is a short list.
    pub fn diagnostic(self: *Parser) diag.Diagnostic {
        if (self.failure) |f| return f;
        const failure = self.base.lastError().?;
        const lexer = &self.base.lexer;
        const tok = lexer.base.token(failure.cat, 0, failure.span.start, failure.span.end);
        const src = self.base.source;
        var pos = tok.pos;
        var end = failure.span.end;
        if (self.openRange(tok)) |d| return d;
        if (self.emptyArrow(tok)) |d| return d;
        if (self.keywordParam(tok)) |d| return d;
        if (self.foreignForm(tok)) |d| return d;
        if (self.foreignWord(tok)) |d| return d;
        if (self.headerColon(tok)) |d| return d;
        if (self.bareResults(tok)) |d| return d;
        if (self.bareArm(tok, failure.state)) |d| return d;
        if (self.keywordMember(tok)) |d| return d;
        if (self.typeColon(tok)) |d| return d;
        if (self.guardBlock(tok)) |d| return d;
        if (self.subNever(tok)) |d| return d;
        const message: []const u8 = switch (tok.cat) {
            .err => return .{ .severity = .@"error", .pos = pos, .end = end, .message = switch (lexer.err) {
                .semicolon => self.semicolonMessage(tok),
                .detached_prefix => self.detachedPrefix(tok),
                .brace => self.format("unexpected `{c}`; {s}", .{ src[pos], lexer.err.message() }),
                else => lexer.err.message(),
            } },
            // A brace stands only in a type (`?{Shape}`), so one the
            // parser did not expect is one outside a type: in an
            // expression's brackets or after a holding sigil, a type
            // with no expression spelling; inside braces, after `{` or
            // `+`, a name left out; anywhere else, a brace Rig does not
            // have.
            .lbrace => return .{ .severity = .@"error", .pos = pos, .end = end, .message = if (self.braceInExpression(tok)) "unexpected `{`; an API object's type has no expression spelling: as a type argument in an expression, name it with a `type` alias, or annotate the binding instead" else self.format("unexpected `{{`; {s}", .{Lexer.LexError.brace.message()}) },
            .rbrace => if (lexer.before_cat == .lbrace or lexer.before_cat == .plus) "unexpected `}`" else return .{ .severity = .@"error", .pos = pos, .end = end, .message = self.format("unexpected `}}`; {s}", .{Lexer.LexError.brace.message()}) },
            .eof, .outdent => blk: {
                pos = lexer.prev_end;
                end = pos;
                break :blk if (tok.cat == .eof) "unexpected end of file" else "unexpected end of block";
            },
            .newline => "unexpected end of line",
            .indent => "unexpected indentation",
            // After `s matches .circle(r)`: no guard in the pattern, and
            // alternatives in parentheses (docs/design/matches.md, "Rules").
            .post_if => if (afterMatchesPattern(src, pos)) "a pattern after `matches` takes no `if` guard: join the condition with `and`, `if s matches .circle(r) and r > 10`" else "a postfix `if` guard must end a statement; write `a if c else b` for a value",
            .comma => if (afterMatchesPattern(src, pos)) "put alternatives in parentheses: `matches (.a, .b)`" else self.format("unexpected `{s}`", .{src[pos..end]}),
            .ident => self.format("unexpected name `{s}`", .{src[pos..end]}),
            else => if (keyword(src[pos..end]) != null)
                self.format("unexpected keyword `{s}`", .{src[pos..end]})
            else
                self.format("unexpected `{s}`", .{src[pos..end]}),
        };
        const expected = self.expectedHint(failure.state);
        const with_expected = if (expected) |hint| self.format("{s}; expected {s}", .{ message, hint }) else message;
        const hint = self.printHint(tok) orelse self.bracketHint(tok) orelse self.typeSuffixHint(tok) orelse tokenHint(tok) orelse self.waitHint(src, tok) orelse chainedComparison(src, tok) orelse reservedHint(src, tok, expected orelse "");
        const full = if (hint) |h| self.format("{s}; {s}", .{ with_expected, h }) else with_expected;
        return .{ .severity = .@"error", .pos = pos, .end = end, .message = full };
    }

    /// `sub fail() -> Never`: a `sub` gives no result to declare, and
    /// one that can fail does return.
    fn subNever(self: *Parser, tok: Token) ?diag.Diagnostic {
        const src = self.base.source;
        if (tok.cat != .arrow) return null;
        const rest = std.mem.trimStart(u8, src[tok.pos + 2 ..], " ");
        if (!std.mem.startsWith(u8, rest, "Never") or (rest.len > 5 and isIdentCont(rest[5]))) return null;
        const line = src[lineStart(src, tok.pos)..tok.pos];
        const at = if (std.mem.startsWith(u8, line, "sub ")) 0 else 1 + (std.mem.find(u8, line, " sub ") orelse return null);
        const header = std.mem.trim(u8, line[at + 4 ..], " ");
        // What follows its parameters: `!`, `!E`, `keeps s`, or nothing.
        const end = if (std.mem.findScalarLast(u8, header, ')') orelse std.mem.findScalarLast(u8, header, ']')) |i| i + 1 else 0;
        if (std.mem.findScalar(u8, header[end..], '!') != null) return .{ .severity = .@"error", .pos = tok.pos, .end = tok.pos + 2, .message = self.format("a `sub` that can fail does return, with its error, so it is not `Never`: write `sub {s}`", .{header}) };
        if (std.mem.find(u8, header[end..], " keeps ")) |k| return .{ .severity = .@"error", .pos = tok.pos, .end = tok.pos + 2, .message = self.format("a `sub` returns, and one that never does is a `fun`: write `fun {s} -> Never{s}`", .{ header[0 .. end + k], header[end + k ..] }) };
        return .{ .severity = .@"error", .pos = tok.pos, .end = tok.pos + 2, .message = self.format("a `sub` returns, and one that never does is a `fun`: write `fun {s} -> Never`", .{header}) };
    }

    /// Whether `{`, which the parser did not expect, stands where an
    /// expression spells a type: touching a holding sigil, `?{Shape}`,
    /// or first in an expression's brackets, `List[{Shape}]`.
    fn braceInExpression(self: *Parser, tok: Token) bool {
        const lexer = &self.base.lexer;
        const src = self.base.source;
        if (tok.pos > 0 and std.mem.findScalar(u8, "?!^*~", src[tok.pos - 1]) != null) return true;
        const in_brackets = lexer.nesting > 0 and src[lexer.brackets[lexer.nesting - 1]] == '[';
        return in_brackets and (lexer.before_cat == .lbracket or lexer.before_cat == .comma);
    }

    /// An arm's `=>` with nothing after it: the line ends after it, and
    /// the next line is no deeper. Reported at the `=>`. The source is
    /// lexed again up to the failing token, since the parser's lexer may
    /// have read past the line's end.
    fn emptyArrow(self: *Parser, tok: Token) ?diag.Diagnostic {
        switch (tok.cat) {
            .newline, .outdent, .eof => {},
            else => return null,
        }
        var lexer = Lexer.init(self.base.source);
        var last: ?Token = null;
        while (true) {
            const t = lexer.next();
            if (t.cat == .eof or t.cat == .err or t.pos >= tok.pos) break;
            if (t.len > 0) last = t;
        }
        const arrow = last orelse return null;
        if (arrow.cat != .fat_arrow) return null;
        return .{ .severity = .@"error", .pos = arrow.pos, .end = arrow.pos + 2, .message = "an arm's `=>` needs a statement after it, or a block indented below it" };
    }

    /// An arm with its block below it and no `=>` after its pattern,
    /// `.plus` alone on its line: every arm takes `=>`. Reported at the
    /// pattern, or where it ends when it starts on an earlier line.
    fn bareArm(self: *Parser, tok: Token, state: u16) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        if (tok.cat != .indent or lexer.prev_end == 0) return null;
        var buf: [parser.maxExpected][]const u8 = undefined;
        for (BaseParser.expectedNames(state, &buf)) |name| {
            if (std.mem.eql(u8, name, "`=>`")) break;
        } else return null;
        const src = self.base.source;
        const end = lexer.prev_end;
        const line = lineStart(src, lexer.prev_pos);
        const start = textStart(src, line);
        const pattern = src[start..end];
        const fix = "an arm takes `=>` after its pattern";
        // A pattern that starts on an earlier line is not quoted.
        if (pattern.len == 0 or continuesLine(src, line, pattern)) return .{ .severity = .@"error", .pos = end, .end = end, .message = fix };
        return .{ .severity = .@"error", .pos = start, .end = end, .message = self.format("{s}: write `{s} =>`", .{ fix, pattern }) };
    }

    /// Whether `text`, the start of the line at `line`, continues the
    /// line above: it closes a bracket it did not open, or the line
    /// above ends in `,` or an open bracket.
    fn continuesLine(src: []const u8, line: u32, text: []const u8) bool {
        var depth: i32 = 0;
        for (text) |c| switch (c) {
            '(', '[' => depth += 1,
            ')', ']' => {
                depth -= 1;
                if (depth < 0) return true;
            },
            else => {},
        };
        if (line == 0) return false;
        const above = std.mem.trimEnd(u8, src[lineStart(src, line - 1) .. line - 1], " \t\r");
        return above.len > 0 and std.mem.findScalar(u8, ",([", above[above.len - 1]) != null;
    }

    /// A keyword that names a parameter, `fun f(type: Int)`, read as a
    /// name there (`Lexer.memberName`) and as the keyword in the body,
    /// where the parse failed at it or right after it (`type + 1`).
    /// Reported at the parameter, as `resolve` reports one no body uses.
    fn keywordParam(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        const src = self.base.source;
        const prev = wordAt(src, if (tok.len > 0) lexer.before_pos else lexer.prev_pos);
        for ([_][]const u8{ if (tok.len > 0) wordAt(src, tok.pos) else "", prev }) |word| {
            const kw = keyword(word) orelse continue;
            if (kw == .new) continue;
            // The headers of the blocks the failure is in, out to its
            // function's.
            var line = lineStart(src, @min(self.failedAt(tok), @as(u32, @intCast(src.len))));
            while (true) {
                var header = enclosingHeader(src, line);
                // The `)` that ends a header of several lines stands under
                // its first.
                if (header.len > 0 and header[0] == ')') {
                    const close: u32 = @intCast(header.ptr - src.ptr);
                    line = lineStart(src, close);
                    header = headerAbove(src, line, close - line + 1);
                }
                if (header.len == 0) break;
                const at: u32 = @intCast(header.ptr - src.ptr);
                line = lineStart(src, at);
                if (!std.mem.startsWith(u8, header, "fun ") and !std.mem.startsWith(u8, header, "sub ")) continue;
                const pos = paramNamed(src, at, word) orelse break;
                return .{ .severity = .@"error", .pos = pos, .end = pos + @as(u32, @intCast(word.len)), .message = self.format("`{s}` is a keyword and cannot name a parameter", .{word}) };
            }
        }
        return null;
    }

    /// Where the function whose header starts at `at` declares parameter
    /// `word`: `word:` right inside the header's parentheses.
    fn paramNamed(src: []const u8, at: u32, word: []const u8) ?u32 {
        var depth: u32 = 0;
        var i = at;
        while (i < src.len) : (i += 1) switch (src[i]) {
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => {
                depth -|= 1;
                if (depth == 0 and src[i] == ')') return null;
            },
            '\n' => if (depth == 0) return null,
            '#' => while (i + 1 < src.len and src[i + 1] != '\n') : (i += 1) {},
            else => if (depth == 1 and isIdentStart(src[i]) and !isIdentCont(src[i - 1])) {
                const name = wordAt(src, i);
                const end = i + @as(u32, @intCast(name.len));
                if (std.mem.eql(u8, name, word) and end < src.len and src[end] == ':') return i;
                i = end - 1;
            },
        };
        return null;
    }

    /// A keyword written as a variant's name, `sub` in `enum Op`, or an
    /// error's, `drop` in `error E`, where the parse failed. Reported at
    /// the keyword.
    fn keywordMember(self: *Parser, tok: Token) ?diag.Diagnostic {
        const src = self.base.source;
        const at = self.failedAt(tok);
        const line = lineStart(src, at);
        const start = textStart(src, line);
        const word = wordAt(src, start);
        if (word.len == 0 or keyword(word) == null) return null;
        var after = start + @as(u32, @intCast(word.len));
        while (after < src.len and (src[after] == ' ' or src[after] == '\t')) after += 1;
        const next: u8 = if (after < src.len) src[after] else '\n';
        // The parse failed at the keyword or right after it.
        if (at < start or at > after) return null;
        const header = enclosingHeader(src, line);
        const what = if (std.mem.startsWith(u8, header, "enum ")) "a variant" else if (std.mem.startsWith(u8, header, "error ")) "an error" else return null;
        if (std.mem.findScalar(u8, "\r\n#(=", next) == null) return null;
        return .{ .severity = .@"error", .pos = start, .end = start + @as(u32, @intCast(word.len)), .message = self.format("`{s}` is a keyword, so it cannot name {s}; choose another name", .{ word, what }) };
    }

    /// A name and its type with no `:` between them, `x Int` in an
    /// object, a parameter list, or a binding, where the parse failed
    /// on the type or at the end of its line. Reported at the name and
    /// the type, with the `:` put in.
    fn typeColon(self: *Parser, tok: Token) ?diag.Diagnostic {
        const src = self.base.source;
        const at = self.failedAt(tok);
        var i = lineStart(src, at);
        while (i < at) {
            // A name first on its line, or after `(` or `,`.
            const begins = blk: {
                var b = i;
                while (b > 0 and (src[b - 1] == ' ' or src[b - 1] == '\t')) b -= 1;
                break :blk b == 0 or src[b - 1] == '\n' or src[b - 1] == '(' or src[b - 1] == ',';
            };
            if (!begins or !(std.ascii.isLower(src[i]) or src[i] == '_') or (i > 0 and isIdentCont(src[i - 1]))) {
                i += 1;
                continue;
            }
            const name = wordAt(src, i);
            var t = i + @as(u32, @intCast(name.len));
            // A declaration's word is no name: `obj Wrap(T)`.
            const declares = for ([_][]const u8{ "obj", "enum", "api", "add", "type", "use" }) |w| {
                if (std.mem.eql(u8, name, w)) break true;
            } else false;
            if (keyword(name) != null or declares or t >= src.len or src[t] != ' ') {
                i = t;
                continue;
            }
            while (t < src.len and src[t] == ' ') t += 1;
            const ty = typeTextAt(src, t);
            if (ty.len > 0 and t <= at and at <= t + ty.len) {
                return .{ .severity = .@"error", .pos = i, .end = t + @as(u32, @intCast(ty.len)), .message = self.format("missing `:` between `{s}` and its type: write `{s}: {s}`", .{ name, name, ty }) };
            }
            i = t;
        }
        return null;
    }

    /// Where the parse failed: at the token (a newline's is the end of
    /// its line), or, at the end of a block or file, at the end of the
    /// last real token.
    fn failedAt(self: *Parser, tok: Token) u32 {
        return switch (tok.cat) {
            .outdent, .eof, .indent => self.base.lexer.prev_end,
            else => tok.pos,
        };
    }

    /// The start of the line that holds `at`.
    fn lineStart(src: []const u8, at: u32) u32 {
        return if (std.mem.findScalarLast(u8, src[0..@min(at, src.len)], '\n')) |nl| @intCast(nl + 1) else 0;
    }

    /// The first character after the spaces at `at`.
    fn textStart(src: []const u8, at: u32) u32 {
        var p = at;
        while (p < src.len and (src[p] == ' ' or src[p] == '\t')) p += 1;
        return p;
    }

    /// The header of the block that holds the line starting at `line`
    /// (its text from its first character): the nearest line above it
    /// that starts left of it, past any `pub`. Empty when there is none.
    fn enclosingHeader(src: []const u8, line: u32) []const u8 {
        return headerAbove(src, line, textStart(src, line) - line);
    }

    /// The nearest line above the one at `line` that starts left of
    /// column `col`, past any `pub`, or "".
    fn headerAbove(src: []const u8, line: u32, col: u32) []const u8 {
        var end = line;
        while (end > 0) {
            const start = lineStart(src, end - 1);
            const first = textStart(src, start);
            end = start;
            if (first >= src.len or src[first] == '\n' or src[first] == '\r' or src[first] == '#') continue;
            if (first - start >= col) continue;
            var text = src[first..];
            if (std.mem.startsWith(u8, text, "pub ")) text = src[textStart(src, first + 4)..];
            return text;
        }
        return "";
    }

    /// The type spelled at `at`, as a name's type is (`Int`, `?String`,
    /// `List[Int]`, `[]U8`, `*Node?`), or "" when no type starts there:
    /// one starts with a capital or a type's sigil.
    fn typeTextAt(src: []const u8, at: u32) []const u8 {
        var e = at;
        while (e < src.len and std.mem.findScalar(u8, "?!*~^", src[e]) != null) e += 1;
        if (e >= src.len or !(std.ascii.isUpper(src[e]) or src[e] == '[')) return "";
        var depth: u32 = 0;
        while (e < src.len) : (e += 1) {
            const c = src[e];
            if (c == '[') {
                depth += 1;
            } else if (c == ']') {
                if (depth == 0) break;
                depth -= 1;
            } else if (depth == 0 and !(isIdentCont(c) or c == '.' or c == '?' or c == '!')) break;
            if (c == '\n') return "";
        }
        if (depth > 0) return "";
        return src[at..e];
    }

    /// A deeper line after a statement that ends in a guard,
    /// `return if c` with branches below: a guard takes no block.
    /// Reported at the guard's `if`.
    fn guardBlock(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        if (tok.cat != .indent) return null;
        const at = lexer.guard_pos orelse return null;
        if (at < lexer.head_pos) return null;
        const fix = switch (lexer.line_head) {
            .@"return" => "put `return` in each branch, or leave it out where the `if` is the function's last expression",
            .@"break" => "put `break` in each branch",
            else => "write the `if` first, with the statement in its block",
        };
        return .{ .severity = .@"error", .pos = at, .end = at + 2, .message = self.format("a guard `if` ends its statement and takes no block; {s}", .{fix}) };
    }

    /// A range with a side left out where only a slice may leave one
    /// out: `for i in 0..`, `1.. =>`, `[..3]`. Reported at the `..`.
    fn openRange(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        const at: Token, const side: []const u8 = switch (tok.cat) {
            .dotdot, .dotdot_eq => .{ tok, "a start" },
            .dotdot_open => .{ tok, if (lexer.before_cat == .lbracket) "both ends" else "an end" },
            else => blk: {
                // The real token before this one; a layout token is not
                // one, so the last real token is.
                const cat, const pos = if (tok.len > 0) .{ lexer.before_cat, lexer.before_pos } else .{ lexer.prev_cat, lexer.prev_pos };
                if ((cat != .dotdot and cat != .dotdot_eq) or tok.cat == .err) return null;
                if (cat == .dotdot_eq) {
                    // The `..=` ends where the space before this token
                    // starts.
                    var end = if (tok.len > 0) tok.pos else pos + 3;
                    while (end > 3 and isSpaceBefore(self.base.source[end - 1])) end -= 1;
                    return .{ .severity = .@"error", .pos = end - 3, .end = end, .message = "`a..=` needs the end it includes; only `..` leaves a slice's end open: `xs[a..]`" };
                }
                break :blk .{ .{ .cat = .dotdot, .pre = 0, .pos = pos, .len = 2 }, "an end" };
            },
        };
        return .{ .severity = .@"error", .pos = at.pos, .end = self.base.tokenEnd(at), .message = self.format("a range needs {s}; only a slice leaves a side open: `xs[a..]`, `xs[..b]`, `xs[..]`", .{side}) };
    }

    /// A word other languages use where Rig has its own form, at the
    /// start of a statement (`def f()`, `let x = 5`, `loop` before its
    /// block) or where it fails itself (`if x then`): reported at the
    /// word, with Rig's spelling.
    fn foreignWord(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        const src = self.base.source;
        const start: u32, const end: u32 = blk: {
            // The word the parser failed on, written where no Rig form
            // takes a name (`if x then`, `const x = 5`).
            if (tok.len > 0 and (tok.cat == .ident or keyword(self.base.tokenText(tok)) != null)) {
                if (foreign_words.get(self.base.tokenText(tok))) |f| if (f.alone and (!f.before_word or wordFollows(src, self.base.tokenEnd(tok)))) break :blk .{ tok.pos, self.base.tokenEnd(tok) };
            }
            // The statement's first word, right before the failure, or a
            // word named alone that a name follows (`x = await t`,
            // `new const x = 1`).
            const cat, const pos = if (tok.len > 0) .{ lexer.before_cat, lexer.before_pos } else .{ lexer.prev_cat, lexer.prev_pos };
            if (cat != .ident) return null;
            var end = pos;
            while (end < src.len and isIdentCont(src[end])) end += 1;
            if (pos != lexer.head_pos) {
                const f = foreign_words.get(src[pos..end]) orelse return null;
                if (!f.alone or tok.cat != .ident) return null;
            }
            break :blk .{ pos, end };
        };
        const word = src[start..end];
        const f = foreign_words.get(word) orelse return null;
        return .{ .severity = .@"error", .pos = start, .end = end, .message = self.format("Rig has no `{s}`; {s}", .{ word, f.fix }) };
    }

    /// A form other languages write where Rig has its own: a block after
    /// `??`, a list comprehension, an arrow function or a `lambda`, and
    /// `if let`. Reported where it starts, with Rig's spelling.
    fn foreignForm(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        const src = self.base.source;
        const prev = if (tok.len > 0) lexer.before_cat else lexer.prev_cat;
        const prev_pos = if (tok.len > 0) lexer.before_pos else lexer.prev_pos;
        const prev_text = wordAt(src, prev_pos);
        // A keyword written as a name: `loop = 3`, `print(match)`. A
        // keyword that ends an operand or a jump is no name.
        if (prev_pos < src.len and keyword(prev_text) != null and prev_text.len > 0 and !std.mem.eql(u8, prev_text, "new")) {
            const ends_operand = for ([_][]const u8{ "true", "false", "break", "continue", "return", "pass", "panic" }) |w| {
                if (std.mem.eql(u8, prev_text, w)) break true;
            } else false;
            const names_it = switch (tok.cat) {
                // `panic = 10`: no jump or operand goes on with a `=`.
                .assign, .plus_assign, .minus_assign, .star_assign, .slash_assign, .percent_assign => lexer.head_pos == prev_pos,
                .rparen, .comma => !ends_operand,
                else => false,
            };
            if (names_it) {
                return .{ .severity = .@"error", .pos = prev_pos, .end = prev_pos + @as(u32, @intCast(prev_text.len)), .message = self.format("`{s}` is a keyword; choose another name", .{prev_text}) };
            }
        }
        // `x = o ??` with a block below, or nothing after it.
        if ((tok.cat == .indent or tok.cat == .newline) and prev == .nullish) {
            return .{ .severity = .@"error", .pos = prev_pos, .end = prev_pos + 2, .message = "after `??` comes one value or a jump (`?? 0`, `?? return`); for several lines write `if o as x ... else ...`" };
        }
        // `loop` and its block, then `else`: the header at the `else`'s
        // column above it opens a `loop`.
        if (tok.cat == .@"else" and loopAbove(src, tok.pos)) {
            return .{ .severity = .@"error", .pos = tok.pos, .end = tok.pos + 4, .message = "a loop has no `else`; to act when nothing matched, test first, as in `if not xs.any(f)` or `xs.find(f) ?? d`" };
        }
        // `[x * 2 for x in xs]`.
        if (tok.cat == .@"for" and lexer.nesting > 0 and src[lexer.brackets[lexer.nesting - 1]] == '[') {
            return .{ .severity = .@"error", .pos = tok.pos, .end = self.base.tokenEnd(tok), .message = "Rig has no list comprehension; write a chain, `xs.map(|x| x * 2).collect()`, or a `for` loop that pushes to a List" };
        }
        // `x => x * 2`, `(a, b) => a + b`.
        // A `=>` that touches the name before it is a wait, `x=>t`
        // (`waitHint`).
        if (tok.cat == .fat_arrow and (prev == .ident or prev == .rparen) and tok.pos > 0 and src[tok.pos - 1] == ' ') {
            return .{ .severity = .@"error", .pos = tok.pos, .end = self.base.tokenEnd(tok), .message = "a closure is `|x| ...`: write `|x| x * 2`" };
        }
        // `pair.0`: a part of a tuple, which Rig has none of.
        if (tok.cat == .real and tok.pos > 0 and src[tok.pos] == '.' and (prev == .ident or prev == .rparen or prev == .rbracket) and !isSpaceBefore(src[tok.pos - 1])) {
            self.habit = .tuple_index;
            const end = self.base.tokenEnd(tok);
            return .{ .severity = .@"error", .pos = tok.pos, .end = end, .message = self.format("unexpected `{s}`{s}", .{ src[tok.pos..end], Habit.tuple_index.says() }) };
        }
        // `lambda x: x * 2`.
        if (prev == .ident and std.mem.eql(u8, prev_text, "lambda")) {
            return .{ .severity = .@"error", .pos = prev_pos, .end = prev_pos + 6, .message = "Rig has no `lambda`; a closure is `|x| ...`: write `|x| x * 2`" };
        }
        // `if let x = o`, `while let x = o`.
        if (prev == .ident and std.mem.eql(u8, prev_text, "let") and (lexer.line_head == .@"if" or lexer.line_head == .@"while")) {
            const kw = if (lexer.line_head == .@"if") "if" else "while";
            const name = wordAt(src, tok.pos);
            // The value after the `=`, to the end of the line.
            var value: []const u8 = "o";
            if (std.mem.findScalarPos(u8, src, tok.pos, '=')) |eq_at| {
                var e = eq_at + 1;
                while (e < src.len and src[e] != '\n' and src[e] != '#') e += 1;
                const v = std.mem.trim(u8, src[eq_at + 1 .. e], " \t\r");
                if (v.len > 0 and std.mem.findScalar(u8, src[tok.pos..eq_at], '\n') == null) value = v;
            }
            return .{ .severity = .@"error", .pos = prev_pos, .end = prev_pos + 3, .message = self.format("Rig has no `{s} let`; write `{s} {s} as {s}`", .{ kw, kw, value, if (name.len > 0) name else "x" }) };
        }
        return null;
    }

    /// Whether the nearest line above the one at `at` that starts at its
    /// column opens a `loop`: `loop`, `$l: loop`, or `x = loop`.
    fn loopAbove(src: []const u8, at: u32) bool {
        const line = if (std.mem.findScalarLast(u8, src[0..at], '\n')) |nl| nl + 1 else 0;
        const col = at - line;
        var end = line;
        while (end > 0) {
            const start = if (std.mem.findScalarLast(u8, src[0 .. end - 1], '\n')) |nl| nl + 1 else 0;
            const text = src[start .. end - 1];
            end = start;
            var c: usize = 0;
            while (c < text.len and text[c] == ' ') c += 1;
            if (c == text.len or text[c] == '#' or c > col) continue;
            if (c < col) return false;
            var rest = std.mem.trimEnd(u8, text[c..], " \t\r");
            if (std.mem.findScalar(u8, rest, '#')) |h| rest = std.mem.trimEnd(u8, rest[0..h], " \t");
            return std.mem.endsWith(u8, rest, "loop") and (rest.len == 4 or !isIdentCont(rest[rest.len - 5]));
        }
        return false;
    }

    /// The name that starts at `at`, or "".
    fn wordAt(src: []const u8, at: u32) []const u8 {
        var end = at;
        while (end < src.len and isIdentCont(src[end])) end += 1;
        return src[at..end];
    }

    const Foreign = struct {
        fix: []const u8,
        /// Named even where the parse fails on the word itself, not only
        /// when it starts a statement: a keyword of Rig's, or a word that
        /// ends a header.
        alone: bool = false,
        /// Named alone only where a word follows on its line (`async
        /// fun f()`, `await t`), not where it stands as a name.
        before_word: bool = false,
    };

    /// A word starts after the spaces at `at`, on the same line.
    fn wordFollows(src: []const u8, at: u32) bool {
        var p = at;
        while (p < src.len and (src[p] == ' ' or src[p] == '\t')) p += 1;
        return p > at and p < src.len and (std.ascii.isAlphabetic(src[p]) or src[p] == '_');
    }

    /// Other languages' words for forms Rig spells differently.
    const foreign_words = std.StaticStringMap(Foreign).initComptime(.{
        .{ "def", Foreign{ .fix = "declare a function with `fun` (it returns a value) or `sub`" } },
        .{ "fn", Foreign{ .fix = "declare a function with `fun` (it returns a value) or `sub`" } },
        .{ "func", Foreign{ .fix = "declare a function with `fun` (it returns a value) or `sub`" } },
        .{ "function", Foreign{ .fix = "declare a function with `fun` (it returns a value) or `sub`" } },
        .{ "let", Foreign{ .fix = "bind a name with `x = 5`" } },
        .{ "var", Foreign{ .fix = "bind a name with `x = 5`" } },
        .{ "const", Foreign{ .fix = "bind a name with `x = e`; one at module level is a constant", .alone = true } },
        .{ "class", Foreign{ .fix = "declare a type with `obj`" } },
        .{ "struct", Foreign{ .fix = "write `obj Name`: `struct` is spelled `obj`" } },
        .{ "impl", Foreign{ .fix = "write `add`: `add Int: Shape` adds an API to a type, and `obj Square: Shape` names one on its header", .alone = true } },
        .{ "trait", Foreign{ .fix = "write `api`: `api Shape` declares the methods a type provides", .alone = true } },
        .{ "when", Foreign{ .fix = "test a value against patterns with `match`, or a condition with `if`", .alone = true, .before_word = true } },
        .{ "where", Foreign{ .fix = "a type parameter's bounds go in its brackets: `fun f[T: Eq](x: T)`", .alone = true, .before_word = true } },
        .{ "async", Foreign{ .fix = "any function runs as a task with `&`: `t = f(x)&` starts one, and `>t` waits for its result", .alone = true, .before_word = true } },
        .{ "await", Foreign{ .fix = "a task started with `&` is waited for with `>t`: `t = f(x)&`, then `>t`", .alone = true, .before_word = true } },
        .{ "switch", Foreign{ .fix = "write `match`" } },
        .{ "case", Foreign{ .fix = "a match arm is `pattern => ...`" } },
        .{ "elif", Foreign{ .fix = "write `else if`" } },
        .{ "elsif", Foreign{ .fix = "write `else if`" } },
        .{ "elseif", Foreign{ .fix = "write `else if`" } },
        .{ "unless", Foreign{ .fix = "write `if not`" } },
        .{ "until", Foreign{ .fix = "write `while not`" } },
        .{ "import", Foreign{ .fix = "use a module with `use name`" } },
        .{ "require", Foreign{ .fix = "use a module with `use name`" } },
        .{ "include", Foreign{ .fix = "use a module with `use name`" } },
        .{ "forever", Foreign{ .fix = "write `loop`" } },
        .{ "do", Foreign{ .fix = "a block is the indented lines below the line that opens it", .alone = true } },
        .{ "begin", Foreign{ .fix = "a block is the indented lines below the line that opens it", .alone = true } },
        .{ "then", Foreign{ .fix = "a block is the indented lines below the line that opens it", .alone = true } },
    });

    /// `if x:`, `while x:`, `obj S:`: a `:` ending a block's header,
    /// as in Python. Reported at the `:`.
    fn headerColon(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        const src = self.base.source;
        const pos = switch (tok.cat) {
            // `while x:` reads the `:` as the start of a step.
            .indent, .newline => if (lexer.prev_cat == .step_colon) lexer.prev_pos else return null,
            .colon, .step_colon => blk: {
                var p = tok.pos + 1;
                while (p < src.len and (src[p] == ' ' or src[p] == '\r')) p += 1;
                if (p < src.len and src[p] != '\n' and src[p] != '#') return null;
                break :blk tok.pos;
            },
            else => return null,
        };
        return .{ .severity = .@"error", .pos = pos, .end = pos + 1, .message = "unexpected `:`; a block's header ends without one: remove the `:`, and indent the block below" };
    }

    /// `a / b, a % b` as a statement: a function's several results are
    /// given by `return`, never by a bare list, which no statement is.
    /// Reported at the line, where the parse fails on its `,` or its end.
    fn bareResults(self: *Parser, tok: Token) ?diag.Diagnostic {
        const lexer = &self.base.lexer;
        const src = self.base.source;
        if (lexer.nesting > 0) return null;
        const at: u32 = switch (tok.cat) {
            .comma => tok.pos,
            .newline, .outdent, .eof => lexer.prev_pos,
            else => return null,
        };
        const start: u32 = if (std.mem.findScalarLast(u8, src[0..at], '\n')) |nl| @intCast(nl + 1) else 0;
        var end: u32 = at;
        while (end < src.len and src[end] != '\n' and src[end] != '#') end += 1;
        const line = std.mem.trim(u8, src[start..end], " \t\r");
        if (line.len == 0) return null;
        // A statement that starts with a keyword is no bare list.
        var w: usize = 0;
        while (w < line.len and isIdentCont(line[w])) w += 1;
        if (w > 0 and keyword(line[0..w]) != null) return null;
        // A comma outside brackets, and no `=` of a binding.
        var depth: i32 = 0;
        var comma = false;
        for (line, 0..) |c, i| switch (c) {
            '(', '[' => depth += 1,
            ')', ']' => depth -= 1,
            '"', '\'' => return null,
            ',' => if (depth == 0) {
                comma = true;
            },
            '=' => if (depth == 0) {
                const before = if (i > 0) line[i - 1] else ' ';
                const after = if (i + 1 < line.len) line[i + 1] else ' ';
                if (after != '=' and after != '>' and std.mem.findScalar(u8, "=!<>+-*/%&|^", before) == null) return null;
            },
            else => {},
        };
        if (!comma) return null;
        const first = start + @as(u32, @intCast(std.mem.find(u8, src[start..end], line).?));
        return .{ .severity = .@"error", .pos = first, .end = first + @as(u32, @intCast(line.len)), .message = self.format("results are written `return {s}`", .{line}) };
    }

    /// A note for a parse error inside a bracket opened on an earlier
    /// line that nothing after the error closes: the innermost such
    /// bracket, which is likely the one left open.
    pub fn unclosedBracket(self: *Parser) ?diag.Diagnostic {
        if (self.failure != null) return null;
        const lexer = &self.base.lexer;
        const src = self.base.source;
        // How many of the open brackets the rest of the source closes.
        const at = self.base.lastError().?.span.start;
        // An error in a template stands at its slot, whose own brackets the
        // lexer has opened after it: those open before the error count.
        var opened: u32 = lexer.nesting;
        while (opened > 0 and lexer.brackets[opened - 1] > at) opened -= 1;
        var probe = BaseLexer.init(src);
        probe.pos = at;
        // The rest of the file `at` is in.
        const end = for (lexer.ends) |e| {
            if (at <= e) break e;
        } else src.len;
        var depth: u32 = 0;
        var closed: u32 = 0;
        while (closed < opened) {
            const tok = probe.next();
            if (tok.pos >= end) break;
            switch (tok.cat) {
                .lparen, .lbracket => depth += 1,
                .rparen, .rbracket => if (depth > 0) {
                    depth -= 1;
                } else {
                    closed += 1;
                },
                .eof => break,
                else => {},
            }
        } else return null;
        const open = lexer.brackets[opened - 1 - closed];
        if (std.mem.findScalar(u8, src[open..at], '\n') == null) return null;
        return .{ .severity = .note, .pos = open, .end = open + 1, .message = self.format("the `{c}` opened here is not closed", .{src[open]}) };
    }

    /// Why an unexpected token is not Rig: it starts a reserved form, or
    /// Rig spells what it starts differently.
    fn reservedHint(src: []const u8, tok: Token, expected: []const u8) ?[]const u8 {
        const in_pattern = std.mem.find(u8, expected, "a match arm") != null or std.mem.find(u8, expected, "a pattern") != null;
        // Only a function type's result must follow here.
        if (std.mem.eql(u8, expected, "`->`")) return "a function type writes its result after `->`: `fun(Int) -> Int`";
        return switch (tok.cat) {
            .real, .string_sq, .string_dq => if (in_pattern) "a pattern is a name, an integer, a string, `true`, `false`, or an enum variant" else null,
            .@"else" => if (in_pattern) "the catch-all arm is `_`, or a name that binds the value" else null,
            .@"try" => "`try` blocks are reserved: propagate with `e!` or handle with `e catch ...`",
            .zig => "inline Zig is reserved: use `raw` blocks and `extern` declarations",
            .star => if (precededBy(src, tok.pos, "for")) reserved_for_star else null,
            .in => if (forStar(src, tok.pos)) reserved_for_star else null,
            .ident, .not_sym, .question => if (precededBy(src, tok.pos, "drop")) "a drop body takes self in parentheses: `drop(!@)`" else null,
            else => null,
        };
    }

    /// Whether the source just before `pos`, on its line, is a pattern
    /// after `matches`: `matches .name` or `matches .name(...)`.
    fn afterMatchesPattern(src: []const u8, pos: u32) bool {
        var at: usize = pos;
        while (at > 0 and src[at - 1] == ' ') at -= 1;
        if (at > 0 and src[at - 1] == ')') {
            var depth: usize = 0;
            while (at > 0) : (at -= 1) {
                const c = src[at - 1];
                if (c == '\n') return false;
                if (c == ')') depth += 1;
                if (c == '(') {
                    depth -= 1;
                    if (depth == 0) {
                        at -= 1;
                        break;
                    }
                }
            }
        }
        const name_end = at;
        while (at > 0 and isIdentCont(src[at - 1])) at -= 1;
        if (at == name_end or at == 0 or src[at - 1] != '.') return false;
        at -= 1;
        return precededBy(src, @intCast(at), "matches");
    }

    /// Compile-time parameters and arguments written where Rig does not
    /// take them: in parentheses (`obj Wrap(T)`, `List(Int)` in a type,
    /// `pre n: Int`), on a type alias, or as a type an expression cannot
    /// spell (`List[[]Int]()`). Also an object declared with `type`.
    fn bracketHint(self: *Parser, tok: Token) ?[]const u8 {
        const src = self.base.source;
        const before = std.mem.trimEnd(u8, src[0..tok.pos], if (tok.cat == .indent) " \r\n" else " ");
        var start = before.len;
        while (start > 0 and isIdentCont(before[start - 1])) start -= 1;
        const word = before[start..];
        const declared = std.mem.trimEnd(u8, before[0..start], " ");
        // `type` declares only an alias: `type Name = T`.
        if (word.len > 0 and endsWithWord(declared, "type")) switch (tok.cat) {
            .indent => return self.format("an object is declared with `obj`: `obj {s}`", .{word}),
            .lbracket, .lparen => {
                const eol = std.mem.findScalarPos(u8, src, tok.pos, '\n') orelse src.len;
                if (std.mem.findScalar(u8, src[tok.pos..eol], '=') != null) return "a type alias takes no type parameters; generic aliases are not supported";
                return self.format("an object is declared with `obj`: `obj {s}[T]`", .{word});
            },
            else => {},
        };
        const decl_kw: ?[]const u8 = for ([_][]const u8{ "obj", "enum", "fun", "sub" }) |kw| {
            if (endsWithWord(declared, kw)) break kw;
        } else null;
        switch (tok.cat) {
            .lparen => {
                if (word.len == 0) return null;
                if (decl_kw) |kw| if (!std.mem.eql(u8, kw, "fun") and !std.mem.eql(u8, kw, "sub")) return self.format("type parameters go in brackets: `{s} {s}[T]`", .{ kw, word });
                if (std.ascii.isUpper(word[0])) return self.format("type arguments go in brackets: `{s}[...]`", .{word});
                return null;
            },
            .lbracket => if (word.len > 0 and endsWithWord(declared, "error")) {
                return "an error set takes no type parameters";
            },
            .rbracket => if (before.len > 0 and before[before.len - 1] == '[') {
                return "empty brackets: give the compile-time arguments, as in `List[Int]()`";
            },
            .fun, .sub => if (self.base.lexer.nesting > 0 and src[self.base.lexer.brackets[self.base.lexer.nesting - 1]] == '[') {
                return "a function type has no expression spelling: as a type argument in an expression, name it with a `type` alias, or annotate the binding instead";
            },
            else => {},
        }
        if (std.mem.eql(u8, word, "pre") and self.base.lexer.inParens()) {
            return "compile-time parameters go in brackets after the name, before the run-time ones: `fun f[n: Int](x: Int)`";
        }
        if (tok.cat == .ident and tok.pos > 0 and src[tok.pos - 1] == ']') {
            return "a slice or array type has no expression spelling: as a type argument in an expression, name it with a `type` alias, or annotate the binding instead";
        }
        return null;
    }

    /// Whether `name` is `print` or `warn`, which are called with parentheses.
    fn isOutputCall(name: []const u8) bool {
        return std.mem.eql(u8, name, "print") or std.mem.eql(u8, name, "warn");
    }

    /// `print "hi"`: `print` or `warn` named without its call's parentheses.
    fn printHint(self: *Parser, tok: Token) ?[]const u8 {
        const lex = &self.base.lexer;
        if (tok.len == 0 or lex.before_cat != .ident) return null;
        const src = self.base.source;
        var end = lex.before_pos;
        while (end < src.len and isIdentCont(src[end])) end += 1;
        const name = src[lex.before_pos..end];
        if (!isOutputCall(name)) return null;
        return self.format("`{s}` is called with parentheses: `{s}(...)`", .{ name, name });
    }

    /// A prefix sigil with whitespace after it (`- b`): named with the
    /// operand it should touch.
    fn detachedPrefix(self: *Parser, tok: Token) []const u8 {
        const src = self.base.source;
        var probe = BaseLexer.init(src);
        probe.pos = tok.pos + 1;
        const next = while (true) {
            const t = probe.next();
            if (t.cat != .skip and t.cat != .comment) break t;
        };
        const operand = switch (next.cat) {
            .ident, .integer, .real, .string_sq, .string_dq => probe.text(next),
            else => if (isKeyword(next.cat)) probe.text(next) else "x",
        };
        return self.format("a prefix `{c}` touches its operand: write `{c}{s}`", .{ src[tok.pos], src[tok.pos], operand });
    }

    /// A `;`, which Rig does not take: one ending a statement, Rust's
    /// fill literal `[x; n]`, or Rust's array type `[T; n]`.
    fn semicolonMessage(self: *Parser, tok: Token) []const u8 {
        const src = self.base.source;
        const lex = &self.base.lexer;
        if (lex.nesting == 0) {
            // `a = 1; b = 2`: another statement follows on the line.
            const eol = std.mem.findScalarPos(u8, src, tok.pos, '\n') orelse src.len;
            const rest = std.mem.trim(u8, src[tok.pos + 1 .. eol], " \r");
            if (rest.len > 0 and rest[0] != '#') return "unexpected `;`; Rig ends a statement at the end of its line; put each statement on its own line";
            return "unexpected `;`; Rig ends a statement at the end of its line; remove the `;`";
        }
        const open = lex.brackets[lex.nesting - 1];
        if (src[open] != '[') return "unexpected `;`";
        const either = "unexpected `;`; `[x; n]` is written `[n of x]`, and `[Int; 3]` is written `[3]Int`";
        const eol = std.mem.findScalarPos(u8, src, tok.pos, '\n') orelse src.len;
        const close = std.mem.findScalarPos(u8, src[0..eol], tok.pos, ']') orelse return either;
        const elem = std.mem.trim(u8, src[open + 1 .. tok.pos], " ");
        const len = std.mem.trim(u8, src[tok.pos + 1 .. close], " ");
        if (elem.len == 0 or len.len == 0 or std.mem.findAny(u8, elem, ",;") != null or std.mem.findAny(u8, len, ",;([") != null) return either;
        // `[Int; 3]`: the brackets stand where a type goes (after `:` or
        // `->`), or the element reads as a type: `Int`, `U8`, `T`, not a
        // constant such as `LIMIT`, nor a constructor call.
        const before = std.mem.trimEnd(u8, src[0..open], " ");
        const in_type = std.mem.endsWith(u8, before, ":") or std.mem.endsWith(u8, before, "->");
        const rest = elem[1..];
        const typelike = in_type or (std.ascii.isUpper(elem[0]) and std.mem.findScalar(u8, elem, '(') == null and
            (rest.len == 0 or std.mem.findAny(u8, rest, "abcdefghijklmnopqrstuvwxyz") != null or
                std.mem.findNone(u8, rest, "0123456789") == null));
        if (typelike) return self.format("unexpected `;`; an array type puts its length first: `[{s}]{s}`", .{ len, elem });
        return self.format("unexpected `;`; a fill literal puts its count first: `[{s} of {s}]`", .{ len, elem });
    }

    /// `sub()?`, `*fun(Int) -> Int` then `!`: a function type takes no
    /// suffix, so an optional one is written in parentheses.
    fn typeSuffixHint(self: *Parser, tok: Token) ?[]const u8 {
        if (tok.cat != .question and tok.cat != .not_sym) return null;
        const src = self.base.source;
        if (tok.pos == 0 or src[tok.pos - 1] != ')') return null;
        // The `(` that the `)` before the suffix closes.
        var depth: u32 = 0;
        var p = tok.pos;
        const open = while (p > 0) {
            p -= 1;
            switch (src[p]) {
                ')' => depth += 1,
                '(' => {
                    depth -= 1;
                    if (depth == 0) break p;
                },
                '\n' => return null,
                else => {},
            }
        } else return null;
        if (!endsWithWord(src[0..open], "sub") and !endsWithWord(src[0..open], "fun")) return null;
        var start = open - 3;
        while (start > 0 and (src[start - 1] == '*' or src[start - 1] == '~' or src[start - 1] == '^')) start -= 1;
        return self.format("a function type takes no suffix; write `({s}){c}`", .{ src[start..tok.pos], src[tok.pos] });
    }

    /// `[a, 2 of 3]`: a fill literal is the whole bracket. `Int??`: `??`
    /// is an operator, and where the parser does not take one, it was
    /// meant as two suffixes.
    fn tokenHint(tok: Token) ?[]const u8 {
        return switch (tok.cat) {
            .of => "a fill literal `[n of x]` holds one count and one element; it cannot share brackets with a list",
            .nullish => "`??` is the fallback operator; an optional of an optional is written `(T?)?`",
            // Where no operator could come: C and Rust's address-of.
            .ampersand => "Rig makes views with `?x` (to read) or `!x` (to write)",
            else => null,
        };
    }

    /// A wait whose `>` the token before it took: `x=>t` is the match
    /// arm's `=>`, and `->t` a function's `->`.
    fn waitHint(self: *Parser, src: []const u8, tok: Token) ?[]const u8 {
        const end = tok.pos + tok.len;
        if (end >= src.len or !isIdentStart(src[end])) return null;
        const name = identAt(src, end);
        return switch (tok.cat) {
            .fat_arrow => self.format("`=>` ends a match arm's pattern; to wait for the task `{s}`, write `= >{s}`", .{ name, name }),
            .arrow => self.format("`->` gives a function's result type; to negate what the task `{s}` gives, write `-(>{s})`", .{ name, name }),
            else => null,
        };
    }

    /// A comparison operator after a value, where the parser takes none:
    /// a second comparison in a chain (`a == b | c == d` reads as
    /// `a == (b | c) == d`, since `|`, `&`, and `^` bind tighter).
    fn chainedComparison(src: []const u8, tok: Token) ?[]const u8 {
        switch (tok.cat) {
            .eq, .ne, .le, .ge, .lt, .gt => {},
            else => return null,
        }
        const before = std.mem.trimEnd(u8, src[0..tok.pos], " ");
        if (before.len == 0) return null;
        const c = before[before.len - 1];
        if (!isIdentCont(c) and c != ')' and c != ']' and c != '"' and c != '\'') return null;
        return "comparisons do not chain, and `|`, `&`, and `^` bind tighter than a comparison: put each comparison in parentheses, `(a == b) | (c == d)`";
    }

    fn endsWithWord(text: []const u8, word: []const u8) bool {
        return std.mem.endsWith(u8, text, word) and (text.len == word.len or !isIdentCont(text[text.len - word.len - 1]));
    }

    const reserved_for_star = "`for *x in` is reserved: iterate with `for x in xs`, `?xs`, or `!xs`";

    /// Whether the `in` at `pos` closes a `for *x` header, which reads as
    /// a bare `for` over `*x` until the `in`.
    fn forStar(src: []const u8, pos: u32) bool {
        const start = if (std.mem.findScalarLast(u8, src[0..pos], '\n')) |nl| nl + 1 else 0;
        const line = std.mem.trimStart(u8, src[start..pos], " \t");
        return std.mem.startsWith(u8, line, "for *");
    }

    /// The word before `pos` is `word`.
    fn precededBy(src: []const u8, pos: u32, word: []const u8) bool {
        return endsWithWord(std.mem.trimEnd(u8, src[0..pos], " "), word);
    }

    /// The generated parser's expected set where it stopped (its
    /// `@display` and `@errors` names, distinct), or null when it names
    /// more than a few things.
    fn expectedHint(self: *Parser, state: u16) ?[]const u8 {
        var buf: [parser.maxExpected][]const u8 = undefined;
        const names = BaseParser.expectedNames(state, &buf);
        if (names.len == 0 or names.len > max_expected) return null;
        var out: std.Io.Writer.Allocating = .init(self.allocator());
        for (names, 0..) |n, i| {
            out.writer.writeAll(if (i == 0) "" else if (i + 1 == names.len) " or " else ", ") catch return null;
            out.writer.writeAll(n) catch return null;
        }
        return out.written();
    }

    /// The longest expected set a parse error lists.
    const max_expected = 3;

    fn format(self: *Parser, comptime fmt: []const u8, args: anytype) []const u8 {
        return self.allocator().print(fmt, args) catch "unexpected token";
    }

    fn allocator(self: *Parser) std.mem.Allocator {
        return self.base.allocator();
    }

    // -------------------------------------------------------------------------
    // Rewrites that need to inspect the tree:
    //
    //   * a closure's bar list (the grammar's `params`) splits into its
    //     captures and parameters:
    //       (lambda _ ((cap_clone v) a) _ body)  →  (lambda (captures (cap_clone v)) (a) _ body)
    //   * a `for` source sigil the self rewrite (below) leaves in place
    //     moves into the mode slot:
    //       (for iter x _ (read xs) body _)  →  (for read x _ xs body _)
    //   * a statement `<e` whose value is not used drops now: a block's
    //     statement, a `defer` or `errdefer` body, an arm's body, or a
    //     labeled statement becomes (drop x) for a name, and
    //     (drop (move e)) for anything else; the last statement of a
    //     `fun` body, a closure body, a `break` or `return` value, a
    //     binding's value, or a branch, arm, `catch` handler, or loop
    //     `else` block whose value is used keeps its (move e):
    //       (block (move x))  →  (block (drop x))
    //   * a jump fallback belongs to the nearest `??` (the grammar reads
    //     it at the level of `catch`, after the chain before it):
    //       (?? (?? a b) (return v))  →  (?? a (?? b (return v)))
    //   * `?`, `!`, or `<` before a place followed by a method call is the
    //     self's mode:
    //       (write (call (member (member x v) push) 1))  →  (call (member (write (member x v)) push) 1)
    //
    // Every rewritten node keeps its node id, and so its span; the new
    // `captures` node and self sigil get their own (`newNode`).
    // -------------------------------------------------------------------------

    pub fn rewrite(self: *Parser, sexp: Sexp) std.mem.Allocator.Error!Sexp {
        if (sexp != .list) {
            if (sexp == .src and isStringLeaf(self.base.source, sexp.src)) self.rewritable += 1;
            return sexp;
        }
        var items = sexp.items();
        if (sexp.kind() == .@"for") {
            const copy = try self.allocator().dupe(Sexp, items);
            self.bareFor(sexp, copy);
            items = copy;
        }
        const walked = try self.allocator().alloc(Sexp, items.len);
        const in_type = switch (sexp.kind() orelse .module) {
            .@"struct", .@"enum", .errors, .generic_struct, .generic_enum, .api, .api_add => true,
            else => false,
        };
        if (in_type) self.type_depth += 1;
        const holds_stmts = sexp.kind() == .block or sexp.kind() == .module;
        const rewritable = self.rewritable;
        const is_module = sexp.kind() == .module;
        if (is_module) {
            try self.noteLocalTypes(items);
            try self.noteModuleConsts(items);
        }
        for (items, 0..) |child, i| {
            const before = self.rewritable;
            const options = self.options;
            walked[i] = try self.rewrite(child);
            const flags = self.rewritable > before or (is_module and self.options > options);
            if (holds_stmts and flags and walked[i] == .list) try self.mark(.rewrite, walked[i]);
        }
        if (holds_stmts) self.rewritable = rewritable;
        // The kind is read once for every flag below.
        if (sexp.kind()) |k| switch (k) {
            // Each asks for a call.
            .call => if (mayBeChain(self.base.source, sexp) or self.mayBePreludeCall(sexp) or self.mayBeMakerCall(sexp) or self.mayBeOwnCall(sexp)) {
                self.rewritable += 1;
            },
            // `+` over a join, or over a path from an `if` or a `match`, is
            // written with a `+` on each leaf once the leaves' types are
            // known (`Checker.spreadClones`).
            .clone => {
                if (blockForm(walked[1]) and !sexp.items()[1].isKind(.paren)) try self.mark(.block_sigil, sexp);
                if (joinForm(unparen(walked[ir.slot(.clone, .operand)])) or pathFromBranches(walked[ir.slot(.clone, .operand)])) {
                    self.rewritable += 1;
                }
            },
            // `?` before a block form is written on each leaf, and goes.
            .read => if (blockForm(walked[1]) and !sexp.items()[1].isKind(.paren)) {
                self.rewritable += 1;
                try self.mark(.block_sigil, sexp);
            },
            .move, .write => if (blockForm(walked[1]) and !sexp.items()[1].isKind(.paren)) try self.mark(.block_sigil, sexp),
            // A `for` with two names over an iterator, a chain, or a Map is
            // the loop of a chain (`Checker.countedLoop`).
            .@"for" => if (ir.For.index(sexp) != .nil) {
                self.rewritable += 1;
            },
            .spread, .group_param => self.options += 1,
            else => {},
        };
        if (in_type) self.type_depth -= 1;
        // A `for` source sigil the self rewrite left in place is the
        // loop's mode; one before a method call went to its self.
        if (sexp.kind() == .@"for") normFor(walked);
        dropParens(sexp.kind(), walked);
        const out: Sexp = .{ .list = parser.List.withId(walked, sexp.list.id) };
        try self.lowerMatches(out.kind(), walked);
        self.strayGroups(out);
        if (out.isKind(.kwarg)) self.shorthandLine(out);
        switch (out.kind() orelse return out) {
            .module => {
                stripParens(out);
                self.strayRarely(out, false, false);
                moduleConsts(out);
                return self.preludeUse(try self.attachMethods(out));
            },
            .@"struct", .@"enum", .errors, .api, .api_add => try self.pubMembers(out),
            .generic_struct => {
                try self.tparamBounds(walked, ir.slot(.generic_struct, .tparams), ir.slot(.generic_struct, .bounds), false);
                try self.pubMembers(out);
            },
            .generic_enum => {
                try self.tparamBounds(walked, ir.slot(.generic_enum, .tparams), ir.slot(.generic_enum, .bounds), false);
                try self.pubMembers(out);
            },
            .lambda => {
                try self.splitBars(out, walked);
                // A closure's value is its body's last line.
                try self.valueTail(&walked[ir.slot(.lambda, .body)]);
            },
            .block => for (walked[1..]) |*stmt| try self.dropStatement(stmt),
            .@"errdefer" => {
                const body = walked[ir.slot(.@"errdefer", .body)];
                // `errdefer <u` moves nothing: it names the drop that comes.
                // It is written so and in no other way, `(<u)` among them.
                if (body.isKind(.move)) {
                    const name = ir.Move.operand(body);
                    const bare = name == .src and std.mem.endsWith(u8, std.mem.trimEnd(u8, self.base.source[0..name.src.pos -| 1], " "), "errdefer");
                    if (bare and isBindingName(self.base.source, name) and !std.mem.eql(u8, leafText(self.base.source, name.src), "@"))
                        return self.base.newNode(.gives_up, &.{name}, self.span(out));
                }
                try self.dropStatement(&walked[ir.slot(.@"errdefer", .body)]);
            },
            .@"defer" => try self.dropStatement(&walked[ir.slot(.@"defer", .body)]),
            .labeled => try self.dropStatement(&walked[ir.slot(.labeled, .stmt)]),
            .@"??" => return self.nearestFallback(try self.rightNested(out)),
            .destructure => try self.destructureTargets(walked),
            .as_results => try self.resultNames(walked),
            .as_pattern => {
                const src = self.base.source;
                const value = self.span(ir.AsPattern.value(out));
                const pattern = self.span(ir.AsPattern.pattern(out));
                self.reject(out, self.format("write `{s} matches {s}`: `as` names a value, and `matches` tests a pattern", .{ src[value.start..value.end], src[pattern.start..pattern.end] }));
                return out;
            },
            .matches => self.checkMatches(out),
            .variant_pattern => try self.pbindNone(walked),
            .slice_pattern => self.slicePattern(out),
            .arm => {
                self.restOutside(ir.Arm.pattern(out));
                if (ir.Arm.pattern(out).isKind(.paren_alts)) {
                    const alts = ir.rest(ir.Arm.pattern(out), .alts);
                    const first = self.span(alts[0]);
                    const last = self.span(alts[alts.len - 1]);
                    self.reject(ir.Arm.pattern(out), self.format("write `{s} =>`: an arm lists its alternatives without parentheses", .{self.base.source[first.start..last.end]}));
                }
                try self.dropStatement(&walked[ir.slot(.arm, .body)]);
            },
            .read, .write, .move => {
                self.sigilLabeled(out);
                return self.selfSigil(out);
            },
            .wait => {
                self.touchesOperand(out);
                return self.waitCall(out);
            },
            // A function records which (`onceParams`).
            .once => return self.base.newNode(.@":", &.{ ir.get(out, .name), ir.get(out, .type) }, self.span(out)),
            .member, .index, .inst => self.waitTakesName(out, ir.get(out, .object)),
            .call => self.waitTakesName(out, ir.Call.callee(out)),
            .share, .box => try self.noteParenSuffix(out),
            .weak => {
                self.touchesOperand(out);
                try self.noteParenSuffix(out);
            },
            .read_view, .write_view, .shared, .boxed => self.touchesOperand(out),
            // The body's value is returned.
            .fun => {
                try self.tparamBounds(walked, ir.slot(.fun, .tparams), ir.slot(.fun, .bounds), false);
                try self.tparamBounds(walked, ir.slot(.fun, .owner_params), ir.slot(.fun, .owner_bounds), true);
                try self.onceParams(items[ir.slot(.fun, .params)], walked, ir.slot(.fun, .params), ir.slot(.fun, .once));
                try self.paramList(out);
                if (ir.Fun.returns(out) != .nil) try self.valueTail(&walked[ir.slot(.fun, .body)]);
            },
            .sub => {
                try self.tparamBounds(walked, ir.slot(.sub, .tparams), ir.slot(.sub, .bounds), false);
                try self.tparamBounds(walked, ir.slot(.sub, .owner_params), ir.slot(.sub, .owner_bounds), true);
                try self.onceParams(items[ir.slot(.sub, .params)], walked, ir.slot(.sub, .params), ir.slot(.sub, .once));
                try self.paramList(out);
            },
            .extern_fun => {
                try self.onceParams(items[ir.slot(.extern_fun, .params)], walked, ir.slot(.extern_fun, .params), ir.slot(.extern_fun, .once));
                try self.paramList(out);
            },
            .extern_sub => {
                try self.onceParams(items[ir.slot(.extern_sub, .params)], walked, ir.slot(.extern_sub, .params), ir.slot(.extern_sub, .once));
                try self.paramList(out);
            },
            // The expression's value is bound or returned.
            .set => try self.valueTail(&walked[ir.slot(.set, .value)]),
            .@"return" => try self.valueTail(&walked[ir.slot(.@"return", .value)]),
            // A loop's value is always used.
            .@"break" => try self.valueTail(&walked[ir.slot(.@"break", .value)]),
            .@"while" => {
                self.whileTrue(out);
                self.loopElse(out);
            },
            .@"for" => self.loopElse(out),
            .loop => return self.loopBlock(out),
            else => {},
        }
        return out;
    }

    /// `while true` in the source: the loop that runs until a `break` is
    /// `loop`, and a `while` takes a condition that can end it. Only the
    /// literal `true`; a `loop` is a `while` whose `true` is hidden
    /// (`loopBlock`).
    /// A group, `..net: Net`, anywhere but among a `fun`'s or a `sub`'s
    /// parameters: a member of a type, or a parameter of an `extern`
    /// function, a variant, or a `drop`, none of which has options.
    fn strayGroups(self: *Parser, node: Sexp) void {
        const items: []const Sexp = switch (node.kind() orelse return) {
            .@"struct", .@"enum", .errors, .generic_struct, .generic_enum, .api, .api_add => node.items(),
            .extern_fun, .extern_sub, .variant, .drop_decl => if (ir.get(node, .params) == .list) ir.get(node, .params).items() else return,
            else => return,
        };
        for (items) |m| if (m.isKind(.group_param)) {
            const at = self.span(m);
            self.reject(m, self.format("a group, `{s}`, is a parameter of a `fun` or `sub`, whose options its fields become", .{self.base.source[at.start..at.end]}));
        };
    }

    /// `name:` alone is `name: name` only when `,` or `)` follows it on
    /// its line (docs/design/options.md, "The shorthand"): at the end of a
    /// line, `name:` takes the next line as its value.
    fn shorthandLine(self: *Parser, kw: Sexp) void {
        const name = ir.Kwarg.name(kw);
        const value = ir.Kwarg.value(kw);
        if (name != .src or value != .src or name.src.pos != value.src.pos) return;
        const src = self.base.source;
        var i = leafEnd(src, name.src);
        if (i >= src.len or src[i] != ':') return;
        i += 1;
        while (i < src.len and (src[i] == ' ' or src[i] == '\t')) i += 1;
        if (i < src.len and (src[i] == ',' or src[i] == ')')) return;
        const text = leafText(src, name.src);
        self.reject(kw, self.format("`{s}:` at the end of a line takes the next line as its value; `{s}:` alone, meaning `{s}: {s}`, is followed by `,` or `)` on its line", .{ text, text, text, text }));
    }

    fn whileTrue(self: *Parser, node: Sexp) void {
        const cond = ir.While.cond(node);
        if (self.failure != null or cond != .src or isHiddenLeaf(cond)) return;
        if (!std.mem.eql(u8, leafText(self.base.source, cond.src), "true")) return;
        self.failure = .{ .severity = .@"error", .pos = self.span(node).start, .end = self.span(cond).end, .message = "write `loop`: `while` takes a condition that can end it" };
    }

    /// A loop's `else`, which no loop has: reported at the `else`.
    fn loopElse(self: *Parser, node: Sexp) void {
        const else_ = ir.get(node, .@"else");
        if (self.failure != null or else_ == .nil) return;
        const start = self.span(else_).start;
        const kw: u32 = if (std.mem.findLast(u8, self.base.source[0..start], "else")) |k| @intCast(k) else start;
        self.failure = .{ .severity = .@"error", .pos = kw, .end = kw + 4, .message = "a loop has no `else`; to act when nothing matched, test first, as in `if not xs.any(f)` or `xs.find(f) ?? d`" };
    }

    /// `loop` and its block: a `while` whose condition is a `true` no
    /// source holds, at the keyword. Every pass reads it as the one loop
    /// that ends only by a jump, and the one that gives a value.
    fn loopBlock(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        const at = self.span(node);
        return self.base.newNode(.@"while", &.{ self.hiddenLeaf(at.start, .true_value), .nil, ir.Loop.body(node), .nil }, at);
    }

    /// The slot of a node of `kind` whose parentheses, a `paren` the
    /// grammar keeps, the wrapper still reads once the node is walked:
    /// a link of a chain, where the self-sigil rule stops at a
    /// parenthesized part (`selfSigil`), a handle's operand, where a
    /// suffix may sit inside them (`noteParenSuffix`). Null for every
    /// other node, whose children lose their parentheses as soon as it is
    /// walked, but a fallback, `??`, which keeps both sides' for its
    /// grouping (`rightNested`).
    fn parenSlot(kind: parser.Tag) ?usize {
        return switch (kind) {
            .member => ir.slot(.member, .object),
            .index => ir.slot(.index, .object),
            .inst => ir.slot(.inst, .object),
            .call => ir.slot(.call, .callee),
            .propagate => ir.slot(.propagate, .value),
            .propagate_none => ir.slot(.propagate_none, .value),
            .read => ir.slot(.read, .operand),
            .write => ir.slot(.write, .operand),
            .move => ir.slot(.move, .operand),
            .share => ir.slot(.share, .operand),
            .weak => ir.slot(.weak, .operand),
            .box => ir.slot(.box, .operand),
            else => null,
        };
    }

    /// The node inside any parentheses around `e`.
    fn unparen(e: Sexp) Sexp {
        var x = e;
        while (x.isKind(.paren)) x = ir.Paren.value(x);
        return x;
    }

    /// Whether `e` is a form whose value is one of its parts, a join a `+`
    /// over it goes on to (`sema.yieldsPart`): an `if`, a `match`, `??`,
    /// `catch`, `e!`, `e?`, a block, or a loop.
    fn joinForm(e: Sexp) bool {
        return switch (e.kind() orelse return false) {
            .@"if", .match, .@"??", .@"catch", .propagate, .propagate_none, .block, .@"while", .@"for", .labeled => true,
            else => false,
        };
    }

    /// Whether `e` is a path (a field, an element, a method call) from an
    /// `if` or a `match`: `(a if c else b).name`.
    fn pathFromBranches(e: Sexp) bool {
        var x = unparen(e);
        var steps: u32 = 0;
        while (true) : (steps += 1) {
            if (x.isKind(.member) or x.isKind(.index)) {
                x = unparen(x.items()[1]);
            } else if (x.isKind(.call) and ir.Call.callee(x).isKind(.member)) {
                x = unparen(ir.Member.object(ir.Call.callee(x)));
            } else break;
        }
        return steps > 0 and (x.isKind(.@"if") or x.isKind(.match));
    }

    /// Drops the parentheses around each child of a node of `kind` just
    /// walked, `walked`, but the one its `parenSlot` keeps.
    fn dropParens(kind: ?parser.Tag, walked: []Sexp) void {
        if (kind == .@"??") return;
        const keep = if (kind) |k| parenSlot(k) else null;
        for (walked, 0..) |*c, i| {
            if (keep != null and keep.? == i) continue;
            c.* = unparen(c.*);
        }
    }

    /// Drops every `paren` left in the tree under `e`, in place, so no
    /// pass after the wrapper sees one.
    fn stripParens(e: Sexp) void {
        if (e != .list) return;
        for (@constCast(e.items())) |*c| {
            c.* = unparen(c.*);
            stripParens(c.*);
        }
    }

    /// Whether `node` is written as a call of a method through its self's
    /// type, `List.sum(xs)`, `Int.abs(n)`, or `lib.It.count(!it)`, which
    /// typecheck may find it is (`StdFormCheck.ownCall`).
    pub fn mayBeOwnCall(self: *const Parser, node: Sexp) bool {
        const callee = ir.Call.callee(node);
        if (!isMethodCallee(callee)) return false;
        const member = calleeMember(callee);
        if (!self.mayNameType(ir.Member.object(member)) or ir.Call.args(node).len == 0) return false;
        const name = ir.Member.name(member);
        return name == .src and !isHiddenLeaf(name);
    }

    /// Whether `node`, a method call's object, may name a type:
    /// `List`, `Map[K, V]`, `lib.It`. Asked of every method call, and
    /// most are a value's, `xs.len()`: a source leaf that starts with no
    /// capital is told by its first byte.
    pub fn mayNameType(self: *const Parser, node: Sexp) bool {
        var owner = node;
        if (owner != .src) {
            while (owner.isKind(.index) or owner.isKind(.inst)) owner = owner.items()[1];
            if (owner.isKind(.member)) owner = ir.Member.name(owner);
            if (owner != .src) return false;
        }
        if (self.startsLower(owner.src) or isHiddenLeaf(owner)) return false;
        const type_name = leafText(self.base.source, owner.src);
        return type_name.len > 0 and std.ascii.isUpper(type_name[0]);
    }

    /// Whether `leaf` is a source leaf that starts with no capital, and so
    /// names no type.
    fn startsLower(self: *const Parser, leaf: parser.Src) bool {
        return leaf.id < named_id_base and leaf.pos < self.base.source.len and !std.ascii.isUpper(self.base.source[leaf.pos]);
    }

    /// Whether `name`, a member's name leaf, is the name of a method the
    /// prelude declares on a built-in type (`prelude_methods`).
    fn isPreludeMethodName(self: *const Parser, name: Sexp) bool {
        const names = self.prelude_methods orelse return false;
        return name == .src and names.count() > 0 and !isHiddenLeaf(name) and names.contains(leafText(self.base.source, name.src));
    }

    /// Whether `member` names a function the prelude declares on a
    /// built-in type as the type names it, `Int.parse`.
    fn isPreludeFunction(self: *const Parser, member: Sexp) bool {
        const names = self.prelude_methods orelse return false;
        const obj = ir.Member.object(member);
        const name = ir.Member.name(member);
        if (obj != .src or name != .src or isHiddenLeaf(obj) or isHiddenLeaf(name)) return false;
        const owner = leafText(self.base.source, obj.src);
        if (BuiltinOwner.named(owner) == null) return false;
        var buf: [96]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}.{s}", .{ owner, leafText(self.base.source, name.src) }) catch return false;
        return names.contains(key);
    }

    /// Whether `node` is a call of a method named as one the prelude
    /// declares on a built-in type, which typecheck may find is one
    /// (`Checker.preludeMethod`).
    /// Whether `node` may be a type call std writes through a function
    /// of the type, `Map[K, V](capacity: n)`, `shared.Map[K, V]()`,
    /// `BigInt(n)`, or a conversion it writes through a method,
    /// `Float(a)` (`rig.MakerCall`): typecheck knows which.
    fn mayBeMakerCall(self: *const Parser, node: Sexp) bool {
        if (self.prelude) return false;
        var callee = ir.Call.callee(node);
        while (callee.isKind(.index) or callee.isKind(.inst)) callee = callee.items()[1];
        const qualified = callee.isKind(.member);
        if (qualified) callee = ir.Member.name(callee);
        if (callee != .src or isHiddenLeaf(callee)) return false;
        // Most calls are a method's or a function's, lower case.
        const leaf = callee.src;
        if (self.startsLower(leaf)) return false;
        const name = leafText(self.base.source, leaf);
        if (name.len == 0 or !std.ascii.isUpper(name[0])) return false;
        const args = ir.Call.args(node);
        if (std.mem.eql(u8, name, "Float")) return args.len == 1 and !(args[0] == .src and std.ascii.isDigit(leafText(self.base.source, args[0].src)[0]));
        // Another module's type, `shared.Map[K, V]()`, or an alias of
        // one, `lib.M(capacity: 4)`.
        if (qualified) return true;
        if (std.mem.eql(u8, name, "Map") or std.mem.eql(u8, name, "Set") or std.mem.eql(u8, name, "BigInt")) return true;
        // A type the module declares, or a built-in one with no maker,
        // is constructed or converted to: an alias, `type M = Map[K, V]`,
        // may name a maker's type.
        return !no_maker_types.has(name) and !self.local_types.contains(name);
    }

    /// The module's objects and enums (`local_types`), from its
    /// declarations `decls`.
    fn noteLocalTypes(self: *Parser, decls: []const Sexp) std.mem.Allocator.Error!void {
        for (decls) |d| {
            const t = unpub(d);
            switch (t.kind() orelse continue) {
                .@"struct", .@"enum", .generic_struct, .generic_enum => {},
                else => continue,
            }
            const n = ir.get(t, .name);
            if (n == .src and !isHiddenLeaf(n)) try self.local_types.put(self.allocator(), leafText(self.base.source, n.src), {});
        }
    }

    /// The module's constants (`module_consts`), from its declarations
    /// `decls`.
    fn noteModuleConsts(self: *Parser, decls: []const Sexp) std.mem.Allocator.Error!void {
        for (decls) |d| {
            if (!isModuleConst(d)) continue;
            const n = ir.Set.target(unpub(d));
            if (n == .src and !isHiddenLeaf(n)) try self.module_consts.put(self.allocator(), leafText(self.base.source, n.src), {});
        }
    }

    fn mayBePreludeCall(self: *const Parser, node: Sexp) bool {
        if (!node.isKind(.call) or !ir.Call.callee(node).isKind(.member)) return false;
        const callee = ir.Call.callee(node);
        return self.isPreludeMethodName(ir.Member.name(callee)) or self.isPreludeFunction(callee);
    }

    /// A module that names a built-in type written in Rig
    /// (`builtin_type_names`), calls a method the prelude declares on a
    /// built-in type (`prelude_methods`), or a `lanes` method, whose mask
    /// iterator is one, uses the hidden module that declares them, the
    /// prelude, at the first such name of each of its files, since a
    /// `use` is its file's. Resolve puts the types it names in a scope
    /// around the module's (`resolve.registerPrelude`), where a name means
    /// a built-in type only when no declaration or narrower scope takes it.
    fn preludeUse(self: *Parser, module: Sexp) std.mem.Allocator.Error!Sexp {
        if (self.prelude) return module;
        const ends = self.base.lexer.ends;
        const firsts: FirstNames = .{ .ends = ends, .pos = try self.allocator().alloc(?u32, ends.len + 1) };
        @memset(firsts.pos, null);
        self.builtinNames(module, firsts);
        var uses: std.ArrayList(Sexp) = .empty;
        for (firsts.pos) |first| {
            const pos = first orelse continue;
            // The leaf holds a position past the source's end, as a chain's
            // names do, so the name at `pos` keeps its own.
            try uses.append(self.allocator(), try self.base.newNode(.use, &.{ try self.synthLeaf(pos, .builtin_module), .nil }, .{ .start = pos, .end = pos + 1 }));
        }
        if (uses.items.len == 0) return module;
        const items = module.items();
        const all = try std.mem.concat(self.allocator(), Sexp, &.{ items[0..1], uses.items, items[1..] });
        return .{ .list = parser.List.withId(all, module.list.id) };
    }

    /// The first name of each file of a module that needs the prelude
    /// (`preludeUse`), by the files' `ends`.
    const FirstNames = struct {
        ends: []const u32,
        pos: []?u32,

        fn mark(f: FirstNames, at: u32) void {
            var i: usize = 0;
            while (i < f.ends.len and at >= f.ends[i]) i += 1;
            if (f.pos[i] == null) f.pos[i] = at;
        }
    };

    /// Each leaf of `node` spelled as a built-in type written in Rig, in
    /// `prelude_names`, and the position of the first in each file, or of
    /// a member `lanes` or a name the prelude declares a method by, in
    /// `first` (`preludeUse`). A member's name, `lib.Set`, is another module's.
    /// A leaf that names the hidden `use` itself is rejected.
    fn builtinNames(self: *Parser, node: Sexp, first: FirstNames) void {
        switch (node) {
            .src => |leaf| {
                if (isHiddenLeaf(node)) return;
                const text = leafText(self.base.source, leaf);
                // The hidden `use` is the wrapper's alone, and what it
                // reaches is the compiler's: its objects of built-in
                // types' methods, and its types by their own names.
                if (text.len == builtin_binding_name.len and std.mem.eql(u8, text, builtin_binding_name)) {
                    self.reject(node, "`" ++ builtin_binding_name ++ "` is the compiler's own name for std's prelude, which no program names; its types are named directly, `Map[K, V]`, and its methods are called on their values");
                    return;
                }
                const bit = builtinTypeBit(text);
                if (bit == 0) return;
                self.prelude_names |= bit;
                first.mark(leaf.pos);
            },
            .list => if (node.isKind(.member)) {
                self.builtinNames(ir.Member.object(node), first);
                const name = ir.Member.name(node);
                if (name == .src and (std.mem.eql(u8, leafText(self.base.source, name.src), "lanes") or self.isPreludeMethodName(name) or self.isPreludeFunction(node))) first.mark(name.src.pos);
            } else {
                // A function by a name the prelude declares a method by
                // (an addition's, `add String: Api`), which the prelude's
                // method of the type must not meet unseen
                // (`apis.builtinMember`).
                if (node.isKind(.fun) or node.isKind(.sub)) {
                    const name = ir.get(node, .name);
                    if (name == .src and self.isPreludeMethodName(name)) first.mark(name.src.pos);
                }
                for (node.items()) |c| self.builtinNames(c, first);
            },
            else => {},
        }
    }

    /// The type parameters among `walked[slot]`, a declaration's
    /// compile-time parameters, written with bounds: `[T: Ord]`, whose
    /// name after the colon is a built-in API (`Api`), `[T: Shape]`, a
    /// type parameter (a capital letter) named after the colon, and `[K:
    /// Hash + Print]`. Each becomes a bare name, as `[T]`, and the node
    /// that bounds it moves to the group at `walked[into]`, which
    /// `boundsIn` reads by the name's leaf; resolve tells an API from a
    /// type. `[S: Source, S.Item: Ord]` bounds an associated type, and
    /// its `assoc_bound` moves there too. `[n: Int]` names a type and
    /// stays a compile-time value. With `whole`, the group holds every
    /// parameter as written, bare or bound, in order: the type's
    /// parameters as a method declared outside its body names them
    /// (`owner_bounds`), whose list the wrapper drops (`attachMethods`).
    fn tparamBounds(self: *Parser, walked: []Sexp, slot: usize, into: usize, whole: bool) std.mem.Allocator.Error!void {
        const group = walked[slot];
        if (group != .list) return;
        const items = try self.allocator().dupe(Sexp, group.items());
        var moved: std.ArrayList(Sexp) = .empty;
        var changed = false;
        for (items) |*p| {
            const name: Sexp = switch (p.kind() orelse {
                if (whole) try moved.append(self.allocator(), p.*);
                continue;
            }) {
                .@":" => blk: {
                    const ty = ir.get(p.*, .type);
                    const pname = ir.get(p.*, .name);
                    const builtin = ty == .src and Api.named(leafText(self.base.source, ty.src)) != null;
                    const capital = pname == .src and std.ascii.isUpper(leafText(self.base.source, pname.src)[0]);
                    const named = (ty == .src and std.ascii.isUpper(leafText(self.base.source, ty.src)[0])) or ty.isKind(.member);
                    if (!builtin and !(capital and named)) {
                        // `[n: Int]`: a value, whose name stands for it in a
                        // whole group, so a `:` there is always a bound.
                        if (whole) try moved.append(self.allocator(), pname);
                        continue;
                    }
                    break :blk pname;
                },
                .bound => ir.get(p.*, .name),
                else => continue,
            };
            if (name != .src) continue;
            try moved.append(self.allocator(), p.*);
            p.* = name;
            changed = true;
        }
        // `S.Item: Ord`: bounds on an associated type of a parameter the
        // same brackets name, and no parameter of its own.
        var kept: std.ArrayList(Sexp) = .empty;
        for (items) |p| {
            if (!p.isKind(.assoc_bound)) {
                try kept.append(self.allocator(), p);
                continue;
            }
            changed = true;
            const owner = ir.get(p, .owner);
            const named = for (items) |q| {
                const qn = if (q == .src) q else if (q.isKind(.@":") or q.isKind(.bound)) ir.get(q, .name) else Sexp.nil;
                if (qn == .src and owner == .src and std.mem.eql(u8, leafText(self.base.source, qn.src), leafText(self.base.source, owner.src))) break true;
            } else false;
            if (!named) {
                self.reject(p, "an associated type's bound names a parameter of the same brackets: `[S: Source, S.Item: Ord]`");
                continue;
            }
            try moved.append(self.allocator(), p);
        }
        if (!changed) return;
        walked[slot] = .{ .list = parser.List.withId(kept.items, group.list.id) };
        walked[into] = try self.base.newList(moved.items, self.span(group));
    }

    /// The parameters of a function written `f: once ?fun() -> T`, each
    /// a `(once f type)` among `written`, its parameters as parsed, and a
    /// `(: f type)` among `walked[slot]`, as rewritten: their names, in
    /// the group at `walked[into]`, which resolve reads (`inNames`).
    fn onceParams(self: *Parser, written: Sexp, walked: []Sexp, slot: usize, into: usize) std.mem.Allocator.Error!void {
        if (written != .list) return;
        var names: std.ArrayList(Sexp) = .empty;
        for (written.items(), walked[slot].items()) |w, p| {
            if (w.isKind(.once)) try names.append(self.allocator(), ir.get(p, .name));
        }
        if (names.items.len > 0) walked[into] = try self.base.newList(names.items, self.span(walked[slot]));
    }

    /// Whether `group`, a declaration's `once`, `pubs`, or `read_only`
    /// group of name leaves, holds the name `name` is: the same leaf.
    pub fn inNames(group: Sexp, name: Sexp) bool {
        if (group != .list or name != .src) return false;
        for (group.items()) |n| {
            if (n == .src and n.src.pos == name.src.pos) return true;
        }
        return false;
    }

    /// The name of a member of a type's body: a field's, a method's, or a
    /// variant's.
    pub fn memberName(m: Sexp) Sexp {
        return switch (m.kind() orelse return m) {
            .@":", .default, .fun, .sub, .variant, .valued => ir.get(m, .name),
            else => .nil,
        };
    }

    /// The APIs a bound in a `bounds` or `owner_bounds` group names: a
    /// `(: T Ord)`'s one, or a `(bound K (Hash Print))`'s; empty for
    /// anything else.
    pub fn boundApis(entry: Sexp) []const Sexp {
        return switch (entry.kind() orelse return &.{}) {
            .@":" => entry.items()[ir.slot(.@":", .type)..][0..1],
            .bound => ir.get(entry, .apis).items(),
            else => &.{},
        };
    }

    /// The APIs written on the type parameter `name`, a bare name of a
    /// declaration's `tparams`, from the declaration's `bounds` group
    /// (`tparamBounds`): its bound's name is that same leaf. Empty for one
    /// written bare.
    pub fn boundsIn(group: Sexp, name: Sexp) []const Sexp {
        if (group != .list or name != .src) return &.{};
        for (group.items()) |e| {
            if (!e.isKind(.@":") and !e.isKind(.bound)) continue;
            const n = ir.get(e, .name);
            if (n == .src and n.src.pos == name.src.pos) return boundApis(e);
        }
        return &.{};
    }

    /// The blocks a `rarely` may mark, as their first line: the body of a
    /// function, a branch of `if` or `match`, a `catch` handler, or a
    /// loop. The block then rarely runs: emit starts a function with
    /// Zig's cold hint, and any other block with its unlikely hint
    /// (`funRarely`).
    fn markableBodies(node: Sexp) [2]Sexp {
        return switch (node.kind() orelse return .{ .nil, .nil }) {
            .fun, .sub => .{ ir.get(node, .body), .nil },
            .@"if" => .{ ir.If.then(node), ir.If.@"else"(node) },
            .arm => .{ ir.Arm.body(node), .nil },
            .@"while" => .{ ir.While.body(node), .nil },
            .@"for" => .{ ir.For.body(node), .nil },
            .@"catch" => .{ ir.Catch.handler(node), .nil },
            else => .{ .nil, .nil },
        };
    }

    /// A `rarely` anywhere but the first line of a block it may mark
    /// (`markableBodies`) is rejected: `first` says it is a block's first
    /// line, and `marks` that the block is one it may mark.
    fn strayRarely(self: *Parser, node: Sexp, first: bool, marks: bool) void {
        if (node != .list) return;
        if (node.isKind(.rarely) and !(first and marks)) return self.reject(node, if (first)
            "`rarely` marks the body of a function, a branch of `if` or `match`, a `catch` handler, or a loop"
        else
            "`rarely` is the first line of the block it marks");
        const block = node.isKind(.block);
        const bodies = markableBodies(node);
        // A group (a parameter list) has no kind in front.
        const kids = if (node.kind() != null) node.items()[1..] else node.items();
        for (kids, 0..) |child, i| {
            const body = child == .list and for (bodies) |b| {
                if (b == .list and b.list.id == child.list.id) break true;
            } else false;
            self.strayRarely(child, block and i == 0, if (block) marks and i == 0 else body);
        }
    }

    /// `q, r = f()`: each target but `_` takes the result in its position,
    /// as the binding `(set op q _ (result_part))`, which every pass
    /// reads as the `x = e` it is (docs/internals/INTERNALS.md, "Several
    /// results"). A `_` stays a leaf: its result is left in the
    /// statement's temporary, which drops it at the statement's end.
    fn destructureTargets(self: *Parser, walked: []Sexp) std.mem.Allocator.Error!void {
        const slot = ir.slot(.destructure, .targets);
        const group = walked[slot];
        const op = walked[ir.slot(.destructure, .op)];
        const targets = group.items();
        const out = try self.allocator().alloc(Sexp, targets.len);
        for (targets, out) |t, *o| {
            if (t == .src and std.mem.eql(u8, leafText(self.base.source, t.src), "_")) {
                o.* = t;
                continue;
            }
            const at = self.span(t);
            const part = try self.base.newNode(.result_part, &.{}, at);
            o.* = try self.base.newNode(.set, &.{ op, t, .nil, part }, at);
        }
        walked[slot] = .{ .list = parser.List.withId(out, group.list.id) };
    }

    /// `s matches .circle(r)` in a condition: the `match` it is, `(as_match (match s (arm
    /// .circle(r) _ pass) (arm _ _ pass)))`. Its first arm goes on with
    /// the rest of the condition and the body; any other value takes the
    /// second, which falls to the `else` (docs/design/matches.md). Every pass
    /// reads its subject and its pattern as a `match`'s, and emit writes
    /// the `match`, which drops a value `<s` took when no arm keeps it.
    fn asMatch(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        const at = self.span(node);
        const pattern = ir.get(node, .pattern);
        const pat_at = self.span(pattern);
        const pass = try self.base.newNode(.pass, &.{}, pat_at);
        const arm = try self.base.newNode(.arm, &.{ pattern, .nil, pass }, pat_at);
        const other = try self.base.newNode(.arm, &.{ self.hiddenLeaf(pat_at.start, .discard), .nil, try self.base.newNode(.pass, &.{}, pat_at) }, pat_at);
        const match = try self.base.newNode(.match, &.{ ir.get(node, .value), arm, other }, at);
        return self.base.newNode(.as_match, &.{match}, at);
    }

    /// Lowers each `matches` among the children `walked` of a node of
    /// `kind` just walked: in the condition of an `if` or `while`, a
    /// `matches` that binds is the one-arm `match` `as_match` is, whose
    /// names the rest of the condition and the body see
    /// (`lowerCondition`); anywhere else it is a `Bool`, and names it
    /// binds flow right through `and` (`lowerValue`). An `and` or a
    /// parenthesis leaves its `matches` to the node around it, which
    /// knows where it stands.
    fn lowerMatches(self: *Parser, kind: ?parser.Tag, walked: []Sexp) std.mem.Allocator.Error!void {
        if (kind == .@"and" or kind == .paren) return;
        for (walked, 0..) |*child, i| {
            if (!pendingMatches(child.*)) continue;
            const cond = (kind == .@"if" and i == ir.slot(.@"if", .cond)) or (kind == .@"while" and i == ir.slot(.@"while", .cond));
            child.* = if (cond) try self.lowerCondition(child.*) else try self.lowerValue(child.*);
        }
    }

    /// Whether `e` is a `matches` not yet lowered, or an `and` or a
    /// parenthesis with one on its spine.
    fn pendingMatches(e: Sexp) bool {
        if (e.isKind(.matches)) return true;
        if (e.isKind(.paren)) return pendingMatches(ir.Paren.value(e));
        if (e.isKind(.@"and")) return pendingMatches(ir.get(e, .left)) or pendingMatches(ir.get(e, .right));
        return false;
    }

    /// A condition's `matches`, each part its `and`s join: one that binds
    /// or takes its subject (`<s`) is `as_match`, and any other a `Bool`.
    fn lowerCondition(self: *Parser, e: Sexp) std.mem.Allocator.Error!Sexp {
        if (e.isKind(.@"and")) {
            const items = @constCast(e.items());
            items[ir.slot(.@"and", .left)] = try self.lowerCondition(items[ir.slot(.@"and", .left)]);
            items[ir.slot(.@"and", .right)] = try self.lowerCondition(items[ir.slot(.@"and", .right)]);
            return e;
        }
        // So is one that takes its subject, whose fields the pattern
        // leaves out drop at the end of the block.
        if (e.isKind(.matches) and (self.bindsNames(ir.get(e, .pattern)) or ir.get(e, .value).isKind(.move))) return self.asMatch(e);
        return self.lowerValue(e);
    }

    /// A `matches` where a `Bool` goes: `x matches P` is `match x` with
    /// `P => true` and `_ => false`. A chain of `and` whose part binds
    /// names is that match with the rest of the chain for `P`'s value,
    /// so the names flow right: `x matches .ready(s) and s > 0`.
    fn lowerValue(self: *Parser, e: Sexp) std.mem.Allocator.Error!Sexp {
        if (e.isKind(.paren)) {
            const items = @constCast(e.items());
            items[ir.slot(.paren, .value)] = try self.lowerValue(items[ir.slot(.paren, .value)]);
            return e;
        }
        if (!e.isKind(.@"and")) {
            if (!e.isKind(.matches)) return e;
            if (self.bindsNames(ir.get(e, .pattern))) self.unreadBinding(e);
            return self.boolMatch(e, null);
        }
        var parts: std.ArrayList(Sexp) = .empty;
        try self.andParts(e, &parts);
        return self.lowerChain(parts.items);
    }

    /// The parts of the chain of `and` `e`, left to right.
    fn andParts(self: *Parser, e: Sexp, out: *std.ArrayList(Sexp)) std.mem.Allocator.Error!void {
        if (e.isKind(.@"and")) {
            try self.andParts(ir.get(e, .left), out);
            try self.andParts(ir.get(e, .right), out);
            return;
        }
        try out.append(self.allocator(), e);
    }

    fn lowerChain(self: *Parser, parts: []const Sexp) std.mem.Allocator.Error!Sexp {
        var i: usize = 0;
        var left: Sexp = .nil;
        while (i < parts.len) : (i += 1) {
            const p = parts[i];
            const part = if (p.isKind(.matches) and self.bindsNames(ir.get(p, .pattern))) blk: {
                if (i + 1 == parts.len) self.unreadBinding(p);
                const rest = if (i + 1 == parts.len) null else try self.lowerChain(parts[i + 1 ..]);
                i = parts.len;
                break :blk try self.boolMatch(p, rest);
            } else try self.lowerValue(p);
            left = if (left == .nil) part else try self.base.newNode(.@"and", &.{ left, part }, .{ .start = self.span(left).start, .end = self.span(part).end });
        }
        return left;
    }

    /// `x matches P` as `match x` with `P => then` (`true` when null) and
    /// `_ => false`; the hidden leaves stand inside the `matches` keyword,
    /// where no other leaf does.
    fn boolMatch(self: *Parser, node: Sexp, then: ?Sexp) std.mem.Allocator.Error!Sexp {
        const at = self.span(node);
        const kw = self.matchesKeyword(node);
        const pattern = ir.get(node, .pattern);
        const pat_at = self.span(pattern);
        const yes = then orelse self.hiddenLeaf(kw + 1, .true_value);
        const arm = try self.base.newNode(.arm, &.{ pattern, .nil, yes }, pat_at);
        const other = try self.base.newNode(.arm, &.{ self.hiddenLeaf(kw, .discard), .nil, self.hiddenLeaf(kw + 2, .false_value) }, pat_at);
        return self.base.newNode(.match, &.{ ir.get(node, .value), arm, other }, at);
    }

    /// Where the `matches` keyword of `node` starts: after its value.
    fn matchesKeyword(self: *Parser, node: Sexp) u32 {
        const src = self.base.source;
        const from = self.span(ir.get(node, .value)).end;
        return @intCast(std.mem.indexOfPos(u8, src, from, "matches") orelse from);
    }

    /// Whether the pattern of a `matches` binds a name: a payload leaf
    /// that names one of the module's constants tests its field
    /// (`rig.matchesBinds`).
    fn bindsNames(self: *const Parser, pattern: Sexp) bool {
        return matchesBinds(self.base.source, pattern, &self.module_consts);
    }

    /// A `matches` whose names nothing can read: one in a `Bool` position
    /// that no `and` follows. Its pattern without the names is the test
    /// it means: a field bound by a name is left out, `r?` is `_?`, and
    /// a field's test of a value stays.
    fn unreadBinding(self: *Parser, node: Sexp) void {
        const src = self.base.source;
        const pattern = ir.get(node, .pattern);
        var names: std.ArrayList(Sexp) = .empty;
        bindingLeaves(src, pattern, &self.module_consts, &names, self.allocator()) catch return;
        if (names.items.len == 0) return;
        const first = self.span(names.items[0]);
        const alts: []const Sexp = if (pattern.isKind(.alt_pattern)) ir.AltPattern.alts(pattern) else (&pattern)[0..1];
        var out: std.ArrayList(u8) = .empty;
        const a = self.allocator();
        if (alts.len > 1) out.append(a, '(') catch return;
        for (alts, 0..) |alt, i| {
            if (i > 0) out.appendSlice(a, ", ") catch return;
            self.unboundText(alt, &out) catch return;
        }
        if (alts.len > 1) out.append(a, ')') catch return;
        self.reject(node, self.format("`{s}` is bound but never read; write `{s}`", .{ src[first.start..first.end], out.items }));
    }

    /// Pattern `alt` as `unreadBinding` writes it, its names gone.
    fn unboundText(self: *Parser, alt: Sexp, out: *std.ArrayList(u8)) std.mem.Allocator.Error!void {
        const src = self.base.source;
        const a = self.allocator();
        const at = self.span(alt);
        if (!alt.isKind(.variant_pattern)) return out.appendSlice(a, src[at.start..at.end]);
        try out.appendSlice(a, src[at.start..self.span(ir.VariantPattern.name(alt)).end]);
        var n: usize = 0;
        for (ir.VariantPattern.bindings(alt)) |b| {
            const keyed = b.isKind(.kwarg);
            const v = if (keyed) ir.Kwarg.value(b) else b;
            const value = v.isKind(.value_pattern) or namesConst(src, b, &self.module_consts);
            if (!value and !v.isKind(.some_pattern) and !v.isKind(.none_pattern)) continue;
            try out.appendSlice(a, if (n == 0) "(" else ", ");
            n += 1;
            if (keyed) try out.print(a, "{s}: ", .{leafText(src, ir.Kwarg.name(b).src)});
            if (value) {
                const at_v = self.span(v);
                try out.appendSlice(a, src[at_v.start..at_v.end]);
            } else try out.appendSlice(a, if (v.isKind(.some_pattern)) "_?" else "none");
        }
        if (n > 0) try out.append(a, ')');
    }

    /// The rules of a `matches` as written: a list holds two or more
    /// alternatives, and none is `none`. (Whether one matches every value
    /// waits for the names: a constant compares.)
    fn checkMatches(self: *Parser, node: Sexp) void {
        const src = self.base.source;
        const pattern = ir.get(node, .pattern);
        self.restOutside(pattern);
        const value = self.span(ir.get(node, .value));
        const alts: []const Sexp = if (pattern.isKind(.alt_pattern)) ir.AltPattern.alts(pattern) else (&pattern)[0..1];
        if (pattern.isKind(.alt_pattern) and alts.len == 1) {
            const one = self.span(alts[0]);
            return self.reject(pattern, self.format("write `{s} matches {s}`: a list holds two or more alternatives", .{ src[value.start..value.end], src[one.start..one.end] }));
        }
        for (alts) |alt| if (alt == .src and std.mem.eql(u8, leafText(src, alt.src), "none")) {
            return self.reject(alt, self.format("write `{s} == none`: an optional is tested against `none` with `==`, and `matches` tests a variant or a value", .{src[value.start..value.end]}));
        };
    }

    /// A slice pattern's elements as written: each a name or `_`, and at
    /// most one rest (`..rest`, or `..` when it binds nothing). A rest
    /// alone, `[..rest]`, `[..]`, or `[.._]`, is the whole subject or
    /// nothing; `.._` is `..`; and `[x ..rest]`, which parses as a range,
    /// is a missing comma.
    fn slicePattern(self: *Parser, node: Sexp) void {
        const src = self.base.source;
        const elems = ir.SlicePattern.elems(node);
        var rest: ?Sexp = null;
        for (elems) |e| {
            if (e.isKind(.rest_pattern)) {
                const name = ir.RestPattern.name(e);
                if (rest != null) return self.reject(e, "a slice pattern takes at most one rest: `..name` or `..` spans the elements the others leave");
                rest = e;
                if (name == .src and std.mem.eql(u8, leafText(src, name.src), "_")) {
                    if (elems.len == 1) return self.reject(node, "`[.._]` matches every value and binds nothing: write `_`");
                    return self.reject(e, "`.._` binds nothing: write `..`");
                }
                continue;
            }
            if (e == .src and isNameWord(leafText(src, e.src))) continue;
            if (e.isKind(.range_pattern) and !isInclusive(e) and ir.RangePattern.lo(e) == .src and ir.RangePattern.hi(e) == .src and isNameWord(leafText(src, ir.RangePattern.lo(e).src)) and isNameWord(leafText(src, ir.RangePattern.hi(e).src))) {
                const lo = leafText(src, ir.RangePattern.lo(e).src);
                const hi = leafText(src, ir.RangePattern.hi(e).src);
                return self.reject(e, self.format("write `[{s}, ..{s}]`: a comma separates a slice pattern's elements", .{ lo, hi }));
            }
            const at = self.span(e);
            return self.reject(e, self.format("an element of a slice pattern is a name or `_`, never `{s}`; test it in a guard: `[x, ..rest] if x == ...`", .{src[at.start..at.end]}));
        }
        if (elems.len == 1) if (rest) |r| {
            const name = ir.RestPattern.name(r);
            if (name == .nil) return self.reject(node, "`[..]` matches every value and binds nothing: write `_`");
            const n = leafText(src, name.src);
            return self.reject(node, self.format("`[..{s}]` is the whole subject: write `{s}`", .{ n, n }));
        };
    }

    /// Whether pattern text is a name, which binds, or `_`: not a
    /// literal (`1`, `"a"`, `true`, `none`).
    fn isNameWord(t: []const u8) bool {
        if (t.len == 0 or !isIdentStart(t[0])) return false;
        for ([_][]const u8{ "true", "false", "none" }) |w| if (std.mem.eql(u8, t, w)) return false;
        return true;
    }

    /// A rest, `..rest`, where a pattern stands alone or among
    /// alternatives: it goes inside a slice pattern.
    fn restOutside(self: *Parser, pattern: Sexp) void {
        const alts: []const Sexp = if (pattern.isKind(.alt_pattern) or pattern.isKind(.paren_alts)) ir.rest(pattern, .alts) else (&pattern)[0..1];
        for (alts) |alt| if (alt.isKind(.rest_pattern)) {
            const name = ir.RestPattern.name(alt);
            const n = if (name == .src) leafText(self.base.source, name.src) else "rest";
            return self.reject(alt, self.format("a rest `..{s}` goes inside a slice pattern: `[first, ..{s}]`", .{ n, n }));
        };
    }

    /// `.ready(none)`: a payload position that holds `none` tests that the
    /// optional field holds none, `(none_pattern none)`, and binds
    /// nothing.
    fn pbindNone(self: *Parser, walked: []Sexp) std.mem.Allocator.Error!void {
        const src = self.base.source;
        for (walked[ir.slot(.variant_pattern, .name) + 1 ..]) |*b| {
            const slot: *Sexp = if (b.isKind(.kwarg)) &@constCast(b.items())[ir.slot(.kwarg, .value)] else b;
            if (slot.* == .src and std.mem.eql(u8, leafText(src, slot.src), "none")) slot.* = try self.base.newNode(.none_pattern, &.{slot.*}, self.span(slot.*));
        }
    }

    /// `if f() as a, b`: each name but `_` is a new binding of the result
    /// in its position, `(set shadow a _ (result_part))`, as a
    /// destructure's target is (`destructureTargets`).
    fn resultNames(self: *Parser, walked: []Sexp) std.mem.Allocator.Error!void {
        const slot = ir.slot(.as_results, .names);
        const group = walked[slot];
        const names = group.items();
        const out = try self.allocator().alloc(Sexp, names.len);
        for (names, out) |n, *o| {
            if (n == .src and std.mem.eql(u8, leafText(self.base.source, n.src), "_")) {
                o.* = n;
                continue;
            }
            const at = self.span(n);
            const part = try self.base.newNode(.result_part, &.{}, at);
            o.* = try self.base.newNode(.set, &.{ .{ .tag = .shadow }, n, .nil, part }, at);
        }
        walked[slot] = .{ .list = parser.List.withId(out, group.list.id) };
    }

    /// A module-level binding is a constant, written with `=`: its
    /// `(set _ ...)` becomes `(set fixed ...)`, the fixed binding every
    /// pass reads.
    fn moduleConsts(module: Sexp) void {
        for (ir.Module.decls(module)) |decl| {
            const set = if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
            if (!set.isKind(.set)) continue;
            if (bindingKindOf(ir.Set.op(set)) == .default) @constCast(set.items())[ir.slot(.set, .op)] = .{ .tag = .fixed };
        }
    }

    /// A function's parameter list is always written, even when empty,
    /// as its calls and its type write theirs: `sub main()`, not `sub
    /// main`. The grammar parses a definition without one so that the
    /// fix-it can show the header with it.
    fn paramList(self: *Parser, def: Sexp) std.mem.Allocator.Error!void {
        if (ir.get(def, .params) != .nil) return;
        const src = self.base.source;
        const name = ir.get(def, .name);
        const start = self.span(def).start;
        if (try self.ctFunShape(def)) return;
        // The list goes after the name and its compile-time parameters.
        const at = self.afterTparams(name);
        var end = at;
        while (end < src.len and src[end] != '\n' and src[end] != '#') end += 1;
        const rest = std.mem.trimEnd(u8, src[at..end], " \t\r");
        const message = self.format("write `{s}(){s}`: a function's parameter list is always written, even when empty", .{ src[start..at], rest });
        if (self.failure == null) return self.reject(name, message);
        const at_name = self.span(name);
        try self.more_failures.append(self.allocator(), .{ .severity = .@"error", .pos = at_name.start, .end = at_name.end, .message = message });
    }

    /// Where a definition's header goes on after its name and its
    /// compile-time parameters, `[...]`.
    fn afterTparams(self: *Parser, name: Sexp) usize {
        const src = self.base.source;
        var at: usize = self.span(name).end;
        var probe = at;
        while (probe < src.len and src[probe] == ' ') probe += 1;
        if (probe < src.len and src[probe] == '[') {
            var depth: u32 = 0;
            while (probe < src.len) : (probe += 1) {
                if (src[probe] == '[') depth += 1;
                if (src[probe] == ']') {
                    depth -= 1;
                    if (depth == 0) break;
                }
            }
            at = @min(probe + 1, src.len);
        }
        return at;
    }

    /// A `fun` with compile-time parameters and no run-time list is a
    /// compile-time function (`isCtFun`), declared at module level, whose
    /// every parameter is a value (`n: Int`) and which gives a value
    /// (`-> T`). True when `def` takes that form: accepted, or rejected
    /// here with why. False when it is a run-time function missing its
    /// list, which the caller's fix-it shows.
    fn ctFunShape(self: *Parser, def: Sexp) std.mem.Allocator.Error!bool {
        if (!def.isKind(.fun) and !def.isKind(.sub)) return false;
        const tparams = ir.get(def, .tparams);
        if (tparams == .nil or tparams.items().len == 0) return false;
        for (tparams.items()) |p| if (!p.isKind(.@":")) return false;
        const src = self.base.source;
        const name = ir.get(def, .name);
        const header = src[self.span(name).start..self.afterTparams(name)];
        if (def.isKind(.sub)) {
            self.reject(name, self.format("a compile-time function gives a value: write `fun {s} -> T`; a `sub` writes its parameter list: `sub {s}()`", .{ header, header }));
            return true;
        }
        if (!def.isKind(.fun)) return false;
        if (self.type_depth > 0 or ir.get(def, .owner) != .nil) {
            self.reject(name, self.format("a compile-time function is declared at module level; a method writes its parameter list: `fun {s}(?@)`", .{header}));
            return true;
        }
        const marker = ir.get(def, .mark);
        if (marker != .nil) {
            self.reject(marker, self.format("`{s}` is a compile-time function, which the checker runs, so no call of it is left to mark `{s}`: drop the `{s}`", .{ header, @tagName(marker.kind().?), @tagName(marker.kind().?) }));
            return true;
        }
        if (ir.Fun.returns(def) == .nil) {
            self.reject(name, self.format("a compile-time function gives a value: write its type, `fun {s} -> T`", .{header}));
            return true;
        }
        if (ir.get(def, .body) == .nil) {
            self.reject(name, self.format("`{s}` runs in the compiler, which runs only Rig: give it a body", .{header}));
            return true;
        }
        if (ir.get(def, .origins) != .nil or ir.get(def, .keeps) != .nil) {
            self.reject(name, self.format("`{s}` gives a value made at compile time, which views nothing: drop its `from` and `keeps`", .{header}));
            return true;
        }
        return true;
    }

    /// The rejections after the first (`diagnostic()`), in source order.
    pub fn moreDiagnostics(self: *const Parser) []const diag.Diagnostic {
        return if (self.failure != null) self.more_failures.items else &.{};
    }

    /// `pub` on a field or method: the member stands in the member list
    /// as itself, as every pass reads it, and its name is in the type's
    /// `pubs` group; a field declared `pub ?name: T` is also in its
    /// `read_only` group (`inNames`).
    fn pubMembers(self: *Parser, node: Sexp) std.mem.Allocator.Error!void {
        const is_enum = node.isKind(.@"enum") or node.isKind(.generic_enum) or node.isKind(.errors);
        var pubs: std.ArrayList(Sexp) = .empty;
        var read_only: std.ArrayList(Sexp) = .empty;
        for (@constCast(ir.rest(node, .members))) |*m| {
            // `?len: Int` alone: `?` says who may read a field, and only a
            // `pub` field is read by anyone but its own module.
            if (readOnlyField(m.*)) |field| {
                self.reject(m.*, "`?` before a field means other modules may read it but not write it, which only a `pub` field allows: write `pub ?name: T`, or drop the `?`");
                m.* = field;
                continue;
            }
            if (!m.isKind(.@"pub")) continue;
            var inner = ir.Pub.decl(m.*);
            // `pub ?len: Int`: public to read, written only by this module.
            if (readOnlyField(inner)) |field| {
                if (is_enum) self.reject(m.*, "an enum has no fields to make read-only");
                try read_only.append(self.allocator(), memberName(field));
                inner = field;
            }
            // A bare name is a variant; in an object, the checker rejects
            // it, and any other member that is not a field or method.
            switch (inner.kind() orelse .variant) {
                .@":", .default, .fun, .sub => {},
                .drop_decl => self.reject(m.*, "a `drop` body is never called by name, so it takes no `pub`"),
                .@"pub" => self.reject(inner, "`pub` is written once"),
                else => if (is_enum) self.reject(m.*, "an enum's variants are always public; remove the `pub`"),
            }
            // `pub origin = Point(x: 0)`: a constant of the object's type.
            // Without `pub`, `count = 0` is a field missing its type,
            // which resolve says.
            if (inner.isKind(.valued) and !is_enum) {
                if (node.isKind(.generic_struct)) {
                    self.reject(m.*, self.format("a generic object declares no constants: `{s}` would be one of every instance; write `pub fun {s}() -> ...`", .{ leafText(self.base.source, ir.Valued.name(inner).src), leafText(self.base.source, ir.Valued.name(inner).src) }));
                } else if (node.isKind(.@"struct")) {
                    self.literalConstant(node, inner);
                    inner = try self.typeConstant(node, inner);
                }
            }
            if (inner == .list) try pubs.append(self.allocator(), memberName(inner));
            m.* = inner;
        }
        try self.memberGroups(node, pubs.items, read_only.items);
    }

    /// `pub count = 0` in `obj Counter`: a literal is never a `Counter`,
    /// so the writer meant a field with a default.
    fn literalConstant(self: *Parser, obj: Sexp, valued: Sexp) void {
        const value = ir.Valued.value(valued);
        const at = self.span(value);
        const text = self.base.source[at.start..at.end];
        if (text.len == 0) return;
        const digits = if (text[0] == '-' and text.len > 1) text[1..] else text;
        const ty: []const u8 = if (std.ascii.isDigit(digits[0]))
            (if (std.mem.indexOfAny(u8, digits, ".eE") != null and !std.mem.startsWith(u8, digits, "0x")) "Float" else "Int")
        else if (text[0] == '"')
            "String"
        else if (text[0] == '\'')
            "Char"
        else if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "false"))
            "Bool"
        else
            return;
        const name = leafText(self.base.source, ir.Valued.name(valued).src);
        const obj_name = leafText(self.base.source, ir.get(obj, .name).src);
        self.reject(valued, self.format("`pub {s} = {s}` declares a constant of `{s}`, which must be a `{s}`; a field with a default is `{s}: {s} = {s}`", .{ name, text, obj_name, obj_name, name, ty, text }));
    }

    /// `name = value` in an object's body, a constant of its type
    /// (`pub max = Duration(s: MAX_S, nano: 999_999_999)`, read
    /// `Duration.max`): a method of no parameter list, which only this
    /// makes, giving `value` (`sema.Field.is_constant`).
    fn typeConstant(self: *Parser, obj: Sexp, valued: Sexp) std.mem.Allocator.Error!Sexp {
        var parts: [14]Sexp = @splat(.nil);
        parts[ir.slot(.fun, .name) - 1] = ir.Valued.name(valued);
        parts[ir.slot(.fun, .returns) - 1] = ir.get(obj, .name);
        parts[ir.slot(.fun, .body) - 1] = try self.base.newNode(.block, &.{ir.Valued.value(valued)}, self.span(ir.Valued.value(valued)));
        return self.base.newNode(.fun, &parts, self.span(valued));
    }

    /// The slot of a type declaration of `kind`'s `pubs` group; its
    /// `read_only` group is the next.
    fn pubsSlot(kind: parser.Tag) usize {
        return switch (kind) {
            .@"struct" => ir.slot(.@"struct", .pubs),
            .@"enum" => ir.slot(.@"enum", .pubs),
            .errors => ir.slot(.errors, .pubs),
            .generic_struct => ir.slot(.generic_struct, .pubs),
            .generic_enum => ir.slot(.generic_enum, .pubs),
            .api => ir.slot(.api, .pubs),
            .api_add => ir.slot(.api_add, .pubs),
            else => unreachable,
        };
    }

    comptime {
        for ([_]parser.Tag{ .@"struct", .@"enum", .errors, .generic_struct, .generic_enum, .api, .api_add }) |k|
            std.debug.assert(ir.slot(k, .read_only) == ir.slot(k, .pubs) + 1);
    }

    /// Sets the type declaration `node`'s `pubs` and `read_only` groups,
    /// each the names given, or `_` where none.
    fn memberGroups(self: *Parser, node: Sexp, pubs: []const Sexp, read_only: []const Sexp) std.mem.Allocator.Error!void {
        const slot = pubsSlot(node.kind().?);
        const items = @constCast(node.items());
        const at = self.span(node);
        if (pubs.len > 0) items[slot] = try self.base.newList(pubs, at);
        if (read_only.len > 0) items[slot + 1] = try self.base.newList(read_only, at);
    }

    /// A method declared outside its type's body is the member it names
    /// (docs/internals/INTERNALS.md, "Methods outside the body"): in a module that
    /// declares `obj T[P]` or `enum T[P]`, `[pub] fun T[P].m(...)` is
    /// `[pub] fun m(...)` appended to `T`'s members, with `T`'s
    /// parameters named exactly as the declaration names them. One that
    /// names no such type is set aside (`detached`).
    fn attachMethods(self: *Parser, module: Sexp) std.mem.Allocator.Error!Sexp {
        const a = self.allocator();
        const decls = ir.Module.decls(module);
        var methods: usize = 0;
        for (decls) |d| methods += @intFromBool(ownerOf(d) != .nil);
        if (methods == 0) return module;
        const src = self.base.source;
        // Each type's members, with the methods it gains appended.
        var added = std.AutoArrayHashMapUnmanaged(usize, std.ArrayList(Sexp)).empty;
        // The names of the `pub` methods each type gains.
        var added_pubs = std.AutoArrayHashMapUnmanaged(usize, std.ArrayList(Sexp)).empty;
        var kept: std.ArrayList(Sexp) = .empty;
        const head = module.items().len - decls.len;
        try kept.appendSlice(a, module.items()[0..head]);
        // The prelude's methods of each built-in type, and the names of
        // its `pub` ones (`builtinOwnerTypes`).
        var builtin: [std.enums.values(BuiltinOwner).len]BuiltinMethods = @splat(.{});
        for (decls) |d| {
            const owner = ownerOf(d);
            if (owner == .nil) {
                try kept.append(a, d);
                continue;
            }
            const method = if (d.isKind(.@"pub")) ir.Pub.decl(d) else d;
            const at = (if (owner == .src) typeDeclNamed(src, decls, leafText(src, owner.src)) else null) orelse {
                if (self.prelude and owner == .src) if (BuiltinOwner.named(leafText(src, owner.src))) |o| {
                    if (try self.builtinOwnerMethod(o, d)) {
                        const into = &builtin[@intFromEnum(o)];
                        if (into.home == null) into.home = owner.src.pos;
                        if (d.isKind(.@"pub")) try into.pubs.append(a, ir.get(method, .name));
                        try into.methods.append(a, method);
                        continue;
                    }
                };
                try self.detached.append(a, d);
                continue;
            };
            if (!sameParams(src, ir.get(method, .owner_params), tparamsOf(unpub(decls[at])))) {
                try self.detached.append(a, d);
                continue;
            }
            // Its type's declaration is now the one that holds what is
            // rewritten in it: a group's uses, a spread.
            if (self.marked(.rewrite, d)) try self.mark(.rewrite, decls[at]);
            const items = @constCast(method.items());
            const fun = method.isKind(.fun);
            items[if (fun) ir.slot(.fun, .owner) else ir.slot(.sub, .owner)] = .nil;
            items[if (fun) ir.slot(.fun, .owner_params) else ir.slot(.sub, .owner_params)] = .nil;
            items[if (fun) ir.slot(.fun, .outside) else ir.slot(.sub, .outside)] = .{ .tag = .outside };
            if (d.isKind(.@"pub")) {
                const pubs = try added_pubs.getOrPut(a, at);
                if (!pubs.found_existing) pubs.value_ptr.* = .empty;
                try pubs.value_ptr.append(a, ir.get(method, .name));
            }
            const entry = try added.getOrPut(a, at);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            try entry.value_ptr.append(a, method);
        }
        const out = kept.items;
        for (out[head..]) |*d| {
            const at = std.mem.indexOfScalar(usize, added.keys(), indexIn(decls, d.*) orelse continue) orelse continue;
            const extra = added.values()[at].items;
            const ty = unpub(d.*);
            const members = try std.mem.concat(a, Sexp, &.{ ty.items(), extra });
            const node: Sexp = .{ .list = parser.List.withId(members, ty.list.id) };
            if (added_pubs.get(indexIn(decls, d.*).?)) |names| {
                const slot = pubsSlot(ty.kind().?);
                const had: []const Sexp = if (members[slot] == .list) members[slot].items() else &.{};
                members[slot] = try self.base.newList(try std.mem.concat(a, Sexp, &.{ had, names.items }), self.span(ty));
            }
            if (d.isKind(.@"pub")) {
                @constCast(d.items())[ir.slot(.@"pub", .decl)] = node;
            } else d.* = node;
        }
        const types = try self.builtinOwnerTypes(&builtin);
        const all = if (types.len == 0) out else try std.mem.concat(a, Sexp, &.{ out, types });
        return .{ .list = parser.List.withId(all, module.list.id) };
    }

    /// The methods the prelude declares on one built-in type
    /// (`attachMethods`): each without its owner, the names of the `pub`
    /// ones, and the position of the first owner, where the hidden
    /// object's name is homed.
    const BuiltinMethods = struct {
        methods: std.ArrayList(Sexp) = .empty,
        pubs: std.ArrayList(Sexp) = .empty,
        home: ?u32 = null,
    };

    /// In the prelude, `[pub] fun String.trim(?@)` is a method of
    /// `String`, which the compiler declares (`BuiltinOwner`): it
    /// becomes a member of the hidden object `__rig_String`, whose
    /// methods' `@` is a `String` (`resolve`'s `builtinSelf`). A List's
    /// names its element type as the List's parameter, `List[T].reverse`
    /// or `List[T: Ord].sort`, which becomes the method's own first
    /// compile-time parameter, with its bounds, so a call infers it from
    /// its self. Returns false, with the method rejected, when the owner
    /// is written otherwise.
    fn builtinOwnerMethod(self: *Parser, o: BuiltinOwner, decl: Sexp) std.mem.Allocator.Error!bool {
        const method = unpub(decl);
        const fun = method.isKind(.fun);
        const owner_params = ir.get(method, .owner_params);
        const n_params: usize = if (owner_params == .list) owner_params.items().len else 0;
        if (o == .list and n_params != 1) {
            self.reject(method, "a method of a List names its element type, as `List[T]` declares it: `fun List[T].name(...)`");
            return false;
        }
        if (o != .list and n_params != 0) {
            self.reject(owner_params, "a method of a built-in type other than List names the type alone: `fun String.name(...)`");
            return false;
        }
        // A call names no type arguments (`x.m[U]()` reads `x.m` as a
        // field), so each of the method's own type parameters is one a
        // parameter's type names, which the call's arguments give.
        const own_params = ir.get(method, .tparams);
        const params = ir.get(method, .params);
        if (own_params == .list) for (own_params.items()) |tp| {
            if (tp != .src or !self.namesLeaf(params, leafText(self.base.source, tp.src))) {
                self.reject(tp, "a method of a built-in type takes no type arguments in brackets, so the type of a parameter after self names each of its type parameters");
                return false;
            }
        };
        const items = @constCast(method.items());
        if (o == .list) {
            // The List's parameter, with its bounds, leads the method's own.
            const a = self.allocator();
            const own = ir.get(method, .tparams);
            const own_items: []const Sexp = if (own == .list) own.items() else &.{};
            items[(if (fun) ir.slot(.fun, .tparams) else ir.slot(.sub, .tparams))] = try self.base.newList(try std.mem.concat(a, Sexp, &.{ owner_params.items(), own_items }), self.span(owner_params));
            var bounds: std.ArrayList(Sexp) = .empty;
            const ob = ir.get(method, .owner_bounds);
            if (ob == .list) for (ob.items()) |e| if (e.isKind(.@":") or e.isKind(.bound)) try bounds.append(a, e);
            const mb = ir.get(method, .bounds);
            if (mb == .list) try bounds.appendSlice(a, mb.items());
            if (bounds.items.len > 0) items[(if (fun) ir.slot(.fun, .bounds) else ir.slot(.sub, .bounds))] = try self.base.newList(bounds.items, self.span(owner_params));
        }
        items[(if (fun) ir.slot(.fun, .owner) else ir.slot(.sub, .owner))] = .nil;
        items[(if (fun) ir.slot(.fun, .owner_params) else ir.slot(.sub, .owner_params))] = .nil;
        items[(if (fun) ir.slot(.fun, .owner_bounds) else ir.slot(.sub, .owner_bounds))] = .nil;
        items[(if (fun) ir.slot(.fun, .outside) else ir.slot(.sub, .outside))] = .{ .tag = .outside };
        return true;
    }

    /// Whether `node` holds a leaf that reads `text`.
    fn namesLeaf(self: *const Parser, node: Sexp, text: []const u8) bool {
        return switch (node) {
            .src => |leaf| !isHiddenLeaf(node) and std.mem.eql(u8, leafText(self.base.source, leaf), text),
            .list => for (node.items()) |c| {
                if (self.namesLeaf(c, text)) break true;
            } else false,
            else => false,
        };
    }

    /// The prelude's hidden objects (`builtinOwnerMethod`): `pub obj
    /// __rig_String` holding the methods it declares on `String`, one
    /// for each built-in type it declares any on.
    fn builtinOwnerTypes(self: *Parser, builtin: []const BuiltinMethods) std.mem.Allocator.Error![]const Sexp {
        const a = self.allocator();
        var out: std.ArrayList(Sexp) = .empty;
        for (builtin, 0..) |b, i| {
            const home = b.home orelse continue;
            const o: BuiltinOwner = @enumFromInt(i);
            const at: parser.Span = .{ .start = home, .end = home + 1 };
            const name = try self.namedLeaf(home, o.hiddenName());
            const pubs: Sexp = if (b.pubs.items.len > 0) try self.base.newList(b.pubs.items, at) else .nil;
            var head: [ir.slot(.@"struct", .read_only)]Sexp = @splat(.nil);
            head[ir.slot(.@"struct", .name) - 1] = name;
            head[ir.slot(.@"struct", .pubs) - 1] = pubs;
            const obj = try self.base.newNode(.@"struct", try std.mem.concat(a, Sexp, &.{ &head, b.methods.items }), at);
            try out.append(a, try self.base.newNode(.@"pub", &.{obj}, at));
        }
        return out.items;
    }

    /// A type declaration's compile-time parameters, or `_`.
    pub fn tparamsOf(ty: Sexp) Sexp {
        return if (ir.has(ty.kind() orelse return .nil, .tparams)) ir.get(ty, .tparams) else .nil;
    }

    /// The owner of a method declared outside a body, or `_`.
    fn ownerOf(decl: Sexp) Sexp {
        const d = unpub(decl);
        return if (d.isKind(.fun) or d.isKind(.sub)) ir.get(d, .owner) else .nil;
    }

    /// The index in `decls` of the `obj` or `enum` named `name`.
    fn typeDeclNamed(src: []const u8, decls: []const Sexp, name: []const u8) ?usize {
        for (decls, 0..) |d, i| {
            const t = unpub(d);
            switch (t.kind() orelse continue) {
                .@"struct", .@"enum", .generic_struct, .generic_enum => {},
                else => continue,
            }
            const n = ir.get(t, .name);
            if (n == .src and std.mem.eql(u8, leafText(src, n.src), name)) return i;
        }
        return null;
    }

    fn indexIn(decls: []const Sexp, d: Sexp) ?usize {
        for (decls, 0..) |e, i| if (e == .list and d == .list and e.list.id == d.list.id) return i;
        return null;
    }

    /// Whether a method's owner names its type's parameters (`[T, n]`)
    /// exactly as the type's declaration does (`[T, n: Int]`): the same
    /// names, bare, in the same order.
    pub fn sameParams(src: []const u8, written: Sexp, declared: Sexp) bool {
        const w = if (written == .nil) &[_]Sexp{} else written.items();
        const d = if (declared == .nil) &[_]Sexp{} else declared.items();
        if (w.len != d.len) return false;
        for (w, d) |x, y| {
            if (x != .src) return false;
            const name = if (y.isKind(.@":")) ir.get(y, .name) else y;
            if (name != .src or !std.mem.eql(u8, leafText(src, x.src), leafText(src, name.src))) return false;
        }
        return true;
    }

    /// The field `?name: T` (or `?name: T = v`) declares, or null: the
    /// grammar reads the `?` as a read sigil around the field.
    fn readOnlyField(m: Sexp) ?Sexp {
        if (!m.isKind(.read)) return null;
        const field = ir.Read.operand(m);
        return if (field.isKind(.@":") or field.isKind(.default)) field else null;
    }

    /// `a ?? b ?? c`: the grammar reads a chain left to right, `(a ?? b)
    /// ?? c`, and every pass reads it nested to the right, `a ?? (b ??
    /// c)`, which gives the same value and lets each fallback have the
    /// payload's type. A parenthesized left side keeps its grouping: it
    /// is a `paren`. A jump fallback is `nearestFallback`'s.
    fn rightNested(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        const right = ir.@"??".right(node);
        if (right.kind()) |k| switch (k) {
            .@"return", .@"break", .@"continue" => return node,
            else => {},
        };
        // A parenthesized left side, `(a ?? b) ?? c`, is a group of its own.
        const left = ir.@"??".left(node);
        if (!left.isKind(.@"??")) return node;
        const middle = ir.@"??".right(left);
        // The new right side starts where `middle` is written; a grouped
        // `middle` is a `paren`, whose span holds its parentheses.
        const inner = try self.rightNested(try self.base.newNode(.@"??", &.{ middle, right }, .{ .start = self.span(middle).start, .end = self.span(node).end }));
        return self.base.newNode(.@"??", &.{ ir.@"??".left(left), inner }, self.span(node));
    }

    /// `a ?? b ?? return v`: the grammar reads a jump fallback after the
    /// whole chain before it, `(a ?? b) ?? return v`; `??` is
    /// right-associative, so the jump goes to the innermost right side,
    /// `a ?? (b ?? return v)`. A parenthesized left side keeps its
    /// grouping: it is a `paren`.
    fn nearestFallback(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        const right = ir.@"??".right(node);
        switch (right.kind() orelse return node) {
            .@"return", .@"break", .@"continue" => {},
            else => return node,
        }
        // A parenthesized left side, `(a ?? b) ?? c`, is a group of its own.
        const left = ir.@"??".left(node);
        if (!left.isKind(.@"??")) return node;
        return self.attachFallback(left, right);
    }

    /// `chain ?? jump`, the jump attached to the last right side of the
    /// `??` chain that is not parenthesized.
    fn attachFallback(self: *Parser, chain: Sexp, jump: Sexp) std.mem.Allocator.Error!Sexp {
        const inner = ir.@"??".right(chain);
        const grouped = !inner.isKind(.@"??");
        const new_right = if (grouped)
            try self.base.newNode(.@"??", &.{ inner, jump }, .{ .start = self.span(inner).start, .end = self.span(jump).end })
        else
            try self.attachFallback(inner, jump);
        return self.base.newNode(.@"??", &.{ ir.@"??".left(chain), new_right }, .{ .start = self.span(chain).start, .end = self.span(jump).end });
    }

    /// `*(T?)`, `~(T?)`, `*(~T?)`: a `?` suffix sits inside parentheses
    /// within a chain of handles, so it belongs to what a handle holds.
    /// In `*T?`, `*~T?`, and `*(T)?` every suffix follows the whole chain:
    /// no `?` is inside a `paren` the handles and suffixes reach.
    fn noteParenSuffix(self: *Parser, node: Sexp) std.mem.Allocator.Error!void {
        var op = ir.get(node, .operand);
        while (true) switch (op.kind() orelse return) {
            .share, .weak, .box => op = ir.get(op, .operand),
            .propagate_none => op = ir.PropagateNone.value(op),
            .paren => {
                // `*(~T?)`: a parenthesized handle with a suffix of its own.
                var inner = ir.Paren.value(op);
                while (inner.isKind(.share) or inner.isKind(.weak) or inner.isKind(.box)) inner = ir.get(inner, .operand);
                if (inner.isKind(.propagate_none)) try self.mark(.paren_suffix, node);
                return;
            },
            else => return,
        };
    }

    /// A type's prefix sigil touches its operand. The lexer checks every
    /// other prefix; a sigil after a type's `]` (`[]*T`) reads to it as a
    /// suffix, which may stand apart.
    fn touchesOperand(self: *Parser, node: Sexp) void {
        const at = self.span(node).start;
        const src = self.base.source;
        // The view inside `^?T` has no sigil of its own: the box's `^?` is
        // checked as one token pair.
        if (at >= src.len or std.mem.findScalar(u8, "<>+-?!*~^", src[at]) == null) return;
        if (!isSpace(if (at + 1 < src.len) src[at + 1] else 0) or self.failure != null) return;
        self.failure = .{ .severity = .@"error", .pos = at, .end = at + 1, .message = self.detachedPrefix(.{ .cat = .err, .pre = 0, .pos = at, .len = 1 }) };
    }

    /// `>t`: the call `<t.wait()` makes, `(call _ (member (move t) wait))`,
    /// with a hidden `wait` (`isWaitCall`). Every node spans the `>t`, so
    /// a message quotes it as written, and the move is a self sigil,
    /// as the one `<t.wait()` writes is.
    fn waitCall(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        const at = self.span(node);
        const moved = try self.base.newNode(.move, &.{ir.get(node, .operand)}, at);
        try self.mark(.self_sigil, moved);
        const member = try self.base.newNode(.member, &.{ moved, self.hiddenLeaf(at.start, .wait) }, at);
        return self.base.newNode(.call, &.{ .nil, member }, at);
    }

    /// A wait takes a name alone, and a `!` or `?` after it applies to
    /// what it gives: `>t!` is `(>t)!`. Anything else after it is written
    /// on the parenthesized wait, so it never reads as the task's own:
    /// `(>t).len`, not `>t.len`.
    fn waitTakesName(self: *Parser, node: Sexp, head: Sexp) void {
        var w = head;
        while (w.isKind(.propagate) or w.isKind(.propagate_none)) w = ir.get(w, .value);
        // `(>t).len`: a parenthesized wait is a `paren`, and no wait call.
        if (!isWaitCall(w) or self.failure != null) return;
        const src = self.base.source;
        const whole = self.span(node);
        const written = diag.textBetween(src, self.span(head).start, self.span(head).end);
        const rest = diag.textBetween(src, self.span(head).end, whole.end);
        // `>f(x)` and `>f(x)&`: a wait takes a task that is held, which a
        // call is not.
        if (node.isKind(.call) and w.list.id == head.list.id) {
            const call = diag.textBetween(src, self.span(head).start + 1, whole.end);
            self.failure = .{
                .severity = .@"error",
                .pos = self.span(head).start,
                .end = whole.end,
                .message = (if (ir.Call.task(node) != .nil)
                    std.fmt.allocPrint(self.allocator(), "`>{s}` starts a task and waits for it at once, which is the call itself: write `{s}`", .{ call, call[0 .. call.len - 1] })
                else
                    std.fmt.allocPrint(self.allocator(), "`>` waits for a task that is held: make the call a task and bind it, `t = {s}&`, then wait for it, `>t`", .{call})) catch "a wait takes a task that is held: `t = f(x)&`, then `>t`",
            };
            return;
        }
        // `>@t` waits for self: its field is `(>@).t`.
        const dot = if (std.mem.endsWith(u8, written, "@") and rest.len > 0 and isIdentStart(rest[0])) "." else "";
        self.failure = .{
            .severity = .@"error",
            .pos = self.span(head).end,
            .end = whole.end,
            .message = std.fmt.allocPrint(self.allocator(), "`{s}` waits for a task, and `{s}` applies to what it gives: write `({s}){s}{s}`; to wait for a task that `{s}{s}` holds, take it out to a name first, then wait for that, `>t`", .{ written, rest, written, dot, rest, written[1..], rest }) catch "a wait takes a name alone: write `(>t).x`",
        };
    }

    /// `?`, `!`, and `<` before a place (a name and the fields and elements
    /// after it) followed by a method call apply to the place; the call
    /// and every postfix after it apply to the viewed or moved place:
    ///   (write (propagate_none (call (member v pop))))
    ///   → (propagate_none (call (member (write v) pop)))
    /// The sigil reaches the self of the chain's first method call.
    /// A `!` reaches one that is a value no name holds too: one a call
    /// that is no method call makes (`!mk().bump()` is
    /// `(!mk()).bump()`), a literal, or a parenthesized expression
    /// (`!(+s).bump()`); a call of a call's value is walked through to
    /// the first call (`!a.b(x)(y).g()` is `(!a).b(x)(y).g()`). Anything
    /// else keeps its
    /// sigil outside: a chain that is all place (`!x.v`), a `?` or `<`
    /// chain whose head is called (`<f(x).g()`), and one whose spine is
    /// parenthesized (`!(v.pop())`): the chain stops at a `paren`, which
    /// links of a chain keep until this rule has read them (`parenSlot`).
    pub fn selfSigil(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        const tag: parser.Tag = node.kind().?;
        // `!` makes a write view of any value, so its chain may start from a
        // value no name holds: a call that is no method call
        // (`!mk().bump()`), a literal (`![a, b][0].bump()`), or a
        // parenthesized expression (`!(+s).bump()`).
        const any_head = tag == .write;
        // The chain from the operand down to its head, outermost first.
        var chain: std.ArrayList(Sexp) = .empty;
        var e = ir.get(node, .operand);
        while (true) {
            if (e.isKind(.paren)) {
                if (!any_head or chain.items.len == 0) return node;
                try chain.append(self.allocator(), e);
                break;
            }
            try chain.append(self.allocator(), e);
            e = switch (e.kind() orelse break) {
                .propagate, .propagate_none => ir.get(e, .value),
                .member, .index, .inst => ir.get(e, .object),
                // A call of a call's value (`a.b(x)(y)`) is walked to
                // the first call, as before.
                .call => if (any_head and !isMethodCallee(ir.Call.callee(e)) and !ir.Call.callee(e).isKind(.call)) break else ir.Call.callee(e),
                else => if (any_head) break else return node,
            };
        }
        const spine = chain.items;
        const n = spine.len;
        // Grow the place up from the head through fields and elements,
        // stopping at the member a call follows, directly or after a
        // bracket list (`!v.put[2](x)`, compile-time arguments): the
        // method.
        var top = n - 1;
        while (top > 0) {
            const up = spine[top - 1];
            if (up.isKind(.member) and top >= 2 and spine[top - 2].isKind(.call)) break;
            if (up.isKind(.member) and top >= 3 and isBracketList(spine[top - 2]) and spine[top - 3].isKind(.call)) break;
            if (!up.isKind(.member) and !up.isKind(.index)) return node;
            top -= 1;
        }
        if (top == 0) return node;
        const place = spine[top];
        var out = try self.base.newNode(tag, &.{place}, .{ .start = self.span(node).start, .end = self.span(place).end });
        try self.mark(.self_sigil, out);
        var i = top;
        while (i > 0) {
            i -= 1;
            const link = spine[i];
            const slot = switch (link.kind().?) {
                .propagate => ir.slot(.propagate, .value),
                .propagate_none => ir.slot(.propagate_none, .value),
                .member => ir.slot(.member, .object),
                .index => ir.slot(.index, .object),
                .inst => ir.slot(.inst, .object),
                .call => ir.slot(.call, .callee),
                else => unreachable,
            };
            const copy = try self.allocator().dupe(Sexp, link.items());
            copy[slot] = out;
            out = .{ .list = parser.List.withId(copy, link.list.id) };
        }
        return out;
    }

    /// `(lambda _ entries _ body)`: sigiled entries are captures, the
    /// rest parameters. Captures come first.
    fn splitBars(self: *Parser, node: Sexp, items: []Sexp) std.mem.Allocator.Error!void {
        const bars = ir.Lambda.params(node);
        var caps: std.ArrayList(Sexp) = .empty;
        var params: std.ArrayList(Sexp) = .empty;
        var paths: std.ArrayList(Sexp) = .empty;
        for (bars.items()) |e| {
            const is_capture = if (e.kind()) |k| switch (k) {
                .cap_clone, .cap_move, .cap_weak, .cap_read, .cap_write => true,
                else => false,
            } else false;
            if (!is_capture) {
                try params.append(self.allocator(), e);
                continue;
            }
            if (params.items.len > 0) self.reject(e, "captures come before parameters in a closure's bar list: `|+v, a| ...`");
            const cap = try self.capturePlace(e);
            if (isPathCapture(ir.get(cap, .name))) try paths.append(self.allocator(), cap);
            try caps.append(self.allocator(), cap);
        }
        // In the body, each captured path names its capture.
        if (paths.items.len > 0) {
            const at = ir.slot(.lambda, .body);
            items[at] = try self.namePaths(items[at], paths.items);
        }
        items[ir.slot(.lambda, .captures)] = if (caps.items.len > 0) try self.base.newNode(.captures, caps.items, .{
            .start = self.span(caps.items[0]).start,
            .end = self.span(caps.items[caps.items.len - 1]).end,
        }) else .nil;
        items[ir.slot(.lambda, .params)] = if (params.items.len > 0) .{ .list = parser.List.withId(params.items, bars.list.id) } else .nil;
    }

    /// A capture as the grammar gives it, `(cap_read _ place)`, as the
    /// passes read it: a name is the capture's name, `(cap_read x)`; a
    /// field path keeps what its sigil makes there as its value, and
    /// a name spanning the path from the sigil, `(cap_read ?p.a (read
    /// (member p a)))`, which the body's paths name (`namePaths`).
    fn capturePlace(self: *Parser, cap: Sexp) std.mem.Allocator.Error!Sexp {
        const kind = cap.kind().?;
        const place = ir.get(cap, .value);
        const out = try self.allocator().alloc(Sexp, 3);
        out[0] = .{ .tag = kind };
        out[ir.slot(.cap_read, .name)] = .nil;
        out[ir.slot(.cap_read, .value)] = .nil;
        const node: Sexp = .{ .list = parser.List.withId(out, cap.list.id) };
        if (place == .src) {
            out[ir.slot(.cap_read, .name)] = place;
            return node;
        }
        const at = self.span(cap);
        const text = self.pathText(place) orelse {
            const shown = diag.textBetween(self.base.source, self.span(place).start, self.span(place).end);
            self.reject(place, if (place.isKind(.index))
                std.fmt.allocPrint(self.allocator(), "a capture names a local or a field of one, not an element: make a view of it first, `x = ?{s}`, and capture `?x`", .{shown}) catch "a capture names a local or a field of one, not an element"
            else
                std.fmt.allocPrint(self.allocator(), "a capture names a local or a field of one: bind `{s}` to a name first, and capture the name", .{shown}) catch "a capture names a local or a field of one");
            return node;
        };
        const sigil: parser.Tag = switch (kind) {
            .cap_clone => .clone,
            .cap_move => .move,
            .cap_weak => .weak,
            .cap_read => .read,
            .cap_write => .write,
            else => unreachable,
        };
        // The name's leaf spans the sigil too, and its `len` stays under
        // 65535, which stands for a long token `leafEnd` scans again.
        if (text.len + 1 >= std.math.maxInt(u16)) {
            self.reject(place, "a captured field path is longer than 65533 bytes; bind it to a shorter name first, and capture the name");
            return node;
        }
        out[ir.slot(.cap_read, .name)] = .{ .src = self.base.newLeaf(at.start, @intCast(text.len + 1), path_capture_id) };
        out[ir.slot(.cap_read, .value)] = try self.base.newNode(sigil, &.{place}, at);
        return node;
    }

    /// The source text of `place` when it is a field path written as one
    /// (`p.a.b`, `@template`): a name, or `@`, then `.field` steps, with
    /// nothing between them. Null for anything else.
    fn pathText(self: *const Parser, place: Sexp) ?[]const u8 {
        if (!place.isKind(.member)) return null;
        var root = place;
        while (root.isKind(.member)) root = ir.Member.object(root);
        if (root != .src) return null;
        const extent = self.span(place);
        const text = diag.textBetween(self.base.source, extent.start, extent.end);
        // The path's own text, spelled from its parts, is the source's.
        var p = place;
        var end = text.len;
        while (p.isKind(.member)) : (p = ir.Member.object(p)) {
            const field = leafText(self.base.source, ir.Member.name(p).src);
            if (end < field.len or !std.mem.eql(u8, text[end - field.len .. end], field)) return null;
            end -= field.len;
            const self_member = ir.Member.object(p) == .src and std.mem.eql(u8, leafText(self.base.source, ir.Member.object(p).src), "@");
            if (!self_member) {
                if (end == 0 or text[end - 1] != '.') return null;
                end -= 1;
            }
        }
        if (!std.mem.eql(u8, text[0..end], leafText(self.base.source, root.src))) return null;
        return text;
    }

    /// Whether member chain `node` names the path `text` (`p.a`,
    /// `@template`) by its parts, however it is spaced.
    fn spellsPath(self: *const Parser, node: Sexp, text: []const u8) bool {
        var rest = text;
        var p = node;
        while (p.isKind(.member)) : (p = ir.Member.object(p)) {
            const field = leafText(self.base.source, ir.Member.name(p).src);
            if (!std.mem.endsWith(u8, rest, field)) return false;
            rest = rest[0 .. rest.len - field.len];
            const at_self = ir.Member.object(p) == .src and std.mem.eql(u8, leafText(self.base.source, ir.Member.object(p).src), "@");
            if (!at_self) {
                if (!std.mem.endsWith(u8, rest, ".")) return false;
                rest = rest[0 .. rest.len - 1];
            }
        }
        return p == .src and std.mem.eql(u8, rest, leafText(self.base.source, p.src));
    }

    /// `body` with each member chain that spells a captured path in
    /// `paths` replaced by a name spanning it, which names the capture.
    fn namePaths(self: *Parser, body: Sexp, paths: []const Sexp) std.mem.Allocator.Error!Sexp {
        return try self.namePathsIn(body, paths) orelse body;
    }

    /// `namePaths`, or null when `node` holds no captured path.
    fn namePathsIn(self: *Parser, node: Sexp, paths: []const Sexp) std.mem.Allocator.Error!?Sexp {
        if (node != .list) return null;
        if (node.isKind(.member)) for (paths) |cap| {
            const path = leafText(self.base.source, ir.get(cap, .name).src);
            if (!self.spellsPath(node, path)) continue;
            const text = self.pathText(node) orelse {
                self.reject(node, std.fmt.allocPrint(self.allocator(), "write `{s}`, the path this closure captures, on one line", .{path}) catch "write the path this closure captures on one line");
                return null;
            };
            return .{ .src = self.base.newLeaf(self.span(node).start, @intCast(text.len), 0) };
        };
        const items = node.items();
        var copy: ?[]Sexp = null;
        for (items, 0..) |child, i| {
            const named = try self.namePathsIn(child, paths) orelse continue;
            if (copy == null) copy = try self.allocator().dupe(Sexp, items);
            copy.?[i] = named;
        }
        return if (copy) |c| .{ .list = parser.List.withId(c, node.list.id) } else null;
    }

    /// A statement `<e` drops what it moves: `(move x)` of a name becomes
    /// `(drop x)`, keeping its node id; `(move e)` of anything else is
    /// held by a new `(drop (move e))`, so that every pass reads the move
    /// as `_ = <e` reads it. `valueTail` undoes it where the value is used.
    fn dropStatement(self: *Parser, slot: *Sexp) std.mem.Allocator.Error!void {
        if (!slot.isKind(.move)) return;
        const operand = ir.Move.operand(slot.*);
        if (operand == .src and isBindingName(self.base.source, operand)) {
            @constCast(slot.items())[0] = .{ .tag = .drop };
            return;
        }
        slot.* = try self.base.newNode(.drop, &.{slot.*}, self.span(slot.*));
    }

    /// A name a binding may have, self, `@`, too: not a literal,
    /// `true`, or `false`.
    fn isBindingName(source: []const u8, leaf: Sexp) bool {
        const text = leafText(source, leaf.src);
        if (std.mem.eql(u8, text, "@")) return true;
        if (text.len == 0 or !isIdentStart(text[0])) return false;
        return keyword(text) == null;
    }

    /// `slot` (already walked, so its lists are freshly allocated) is in
    /// value position: a drop `dropStatement` made of its last statement
    /// is the move again.
    fn valueTail(self: *Parser, slot: *Sexp) std.mem.Allocator.Error!void {
        const kind = slot.kind() orelse return;
        const items = @constCast(slot.items());
        switch (kind) {
            .drop => {
                const target = ir.Drop.target(slot.*);
                if (target == .list) {
                    slot.* = target;
                } else {
                    items[0] = .{ .tag = .move };
                }
            },
            .block => if (items.len > 1) try self.valueTail(&items[items.len - 1]),
            .@"if" => {
                try self.valueTail(&items[ir.slot(.@"if", .then)]);
                try self.valueTail(&items[ir.slot(.@"if", .@"else")]);
            },
            .match => for (ir.Match.arms(slot.*)) |arm| try self.valueTail(&@constCast(arm.items())[ir.slot(.arm, .body)]),
            .@"catch" => try self.valueTail(&items[ir.slot(.@"catch", .handler)]),
            .labeled => try self.valueTail(&items[ir.slot(.labeled, .stmt)]),
            .raw_block => try self.valueTail(&items[ir.slot(.raw_block, .body)]),
            // A sigil before a block form goes on its leaves (`?match`,
            // `+if`), so its leaves are in value position.
            .read, .clone, .move, .write => if (blockForm(items[1])) try self.valueTail(&items[1]),
            else => {},
        }
    }

    /// Whether `e` is a block form that gives a value, as a sigil before
    /// it parses (rig.grammar's `bform`): a block `if`, a `match`, or a
    /// `loop` (a `while` by now, `loopBlock`), labeled or not. A ternary
    /// is an `if` too; `valueTail` passes it by, as nothing in its
    /// branches is a statement.
    fn blockForm(e: Sexp) bool {
        return switch (e.kind() orelse return false) {
            .@"if", .match, .@"while", .labeled => true,
            else => false,
        };
    }

    /// `<` or `!` before a labeled loop, `k = <$out: loop`, rejected as
    /// before any block form: it goes on each `break $out` value. (`?` and
    /// `+` go on each of them, an inner loop's included, as on a `loop`'s
    /// own `break` values: `sema.eachYieldedLeaf`.)
    fn sigilLabeled(self: *Parser, node: Sexp) void {
        const operand = ir.get(node, .operand);
        if (!operand.isKind(.labeled)) return;
        const sigil: []const u8 = switch (node.kind().?) {
            .move => "<",
            .write => "!",
            else => return,
        };
        const label = leafText(self.base.source, ir.Labeled.label(operand).src);
        self.reject(node, self.format("`{s}` before a labeled loop: put the `{s}` on each `break ${s}` value", .{ sigil, sigil, label }));
    }

    /// A closure whose type returns nothing has no value: the last line
    /// of `lambda`'s body `valueTail` kept as a move, and that of each
    /// branch ending it, is a statement `<e` again, which drops
    /// (`dropStatement`). Typecheck elaborates such a closure so where it
    /// learns its type, before any pass reads the body, and it changes
    /// nothing a second time.
    pub fn dropTail(self: *Parser, lambda: Sexp) std.mem.Allocator.Error!void {
        try self.dropTailOf(&@constCast(lambda.items())[ir.slot(.lambda, .body)]);
    }

    /// A closure that declares fewer parameters than the function type it
    /// is checked against is the same closure with `_` for each trailing
    /// parameter it leaves out. Typecheck elaborates a closure literal so
    /// where it learns its type, before any pass reads the parameters; it
    /// changes nothing when the closure already has `count` parameters.
    pub fn padLambda(self: *Parser, lambda: Sexp, count: usize) std.mem.Allocator.Error!void {
        const slot = &@constCast(lambda.items())[ir.slot(.lambda, .params)];
        const have = slot.items();
        if (have.len >= count) return;
        const out = try self.allocator().alloc(Sexp, count);
        @memcpy(out[0..have.len], have);
        const at = self.span(lambda).start;
        for (out[have.len..]) |*p| p.* = self.hiddenLeaf(try self.hiddenPos(at), .discard);
        slot.* = try self.base.newList(out, .{ .start = at, .end = at });
    }

    fn dropTailOf(self: *Parser, slot: *Sexp) std.mem.Allocator.Error!void {
        const kind = slot.kind() orelse return;
        const items = @constCast(slot.items());
        switch (kind) {
            .move => try self.dropStatement(slot),
            .block => if (items.len > 1) try self.dropTailOf(&items[items.len - 1]),
            .@"if" => {
                try self.dropTailOf(&items[ir.slot(.@"if", .then)]);
                try self.dropTailOf(&items[ir.slot(.@"if", .@"else")]);
            },
            .match => for (ir.Match.arms(slot.*)) |arm| try self.dropTailOf(&@constCast(arm.items())[ir.slot(.arm, .body)]),
            .labeled => try self.dropTailOf(&items[ir.slot(.labeled, .stmt)]),
            .raw_block => try self.dropTailOf(&items[ir.slot(.raw_block, .body)]),
            else => {},
        }
    }

    // -------------------------------------------------------------------------
    // Loops over an iterator
    //
    // Typecheck finds the `for` loops whose source is an iterator, since
    // the type of a source is known only there, and rewrites each where
    // it finds it (`elaborateIterLoop`; docs/internals/INTERNALS.md,
    // "Loops over an iterator").
    // The nodes it builds are IR nodes like the parser's: each spans the
    // loop's source, and a name no source text holds (a method's `next`,
    // the hidden binding) is a leaf at a position inside the loop's `for`
    // keyword, which no other leaf has, with the name's text from
    // `leafText`. So every position the checkers order by lies in the loop,
    // as in the loop written by hand.
    // -------------------------------------------------------------------------

    /// Each string literal of `lits` in what `slot` holds as the literal it is
    /// where it stands: where a `U8` goes, the integer leaf of its byte,
    /// spanning the string; where a `[N]U8` goes, the array literal of
    /// its bytes, each a leaf inside the string, so that no two share a
    /// position. Every other node keeps its position and id.
    pub fn byteLiterals(self: *Parser, slot: *const Sexp, lits: []const ByteLiteral) std.mem.Allocator.Error!void {
        if (lits.len == 0) return;
        var at: std.AutoHashMapUnmanaged(u32, usize) = .empty;
        defer at.deinit(self.allocator());
        for (lits, 0..) |l, i| try at.put(self.allocator(), l.pos, i);
        try self.bytesAt(@constCast(slot), lits, &at);
    }

    /// Each call `calls` names, of a method the prelude declares on a
    /// built-in type (`Checker.preludeMethod`), written as the call
    /// through the prelude's hidden object it is, self first as it was
    /// written: `s.trim()` is `__rig_prelude.__rig_String.trim(s)`,
    /// `!xs.sort()` is `__rig_prelude.__rig_List.sort(!xs)`, and of a
    /// write view `s: !String`, `s.trim()` reads it, `trim(?s)`; a function
    /// of the type, `Int.parse(s)`, is `__rig_prelude.__rig_Int.parse(s)`.
    /// Inside the
    /// prelude the object is its own, `__rig_String.trim(s)`. The call
    /// keeps its id, and the new nodes span its callee.
    pub fn preludeCalls(self: *Parser, slot: *const Sexp, calls: []const PreludeCall) std.mem.Allocator.Error!void {
        if (calls.len == 0) return;
        try self.preludeCallsAt(@constCast(slot), calls);
    }

    /// The calls `calls` in `slot`, each written through its self's type,
    /// `List.push(!xs, 3)`, as the method calls they mean, `!xs.push(3)`:
    /// self, with the sigil written on it, and the other arguments are the
    /// same trees, so the call is the dotted one in every way but that it
    /// is the type's own (`Mark.own_call`).
    pub fn ownCalls(self: *Parser, slot: *const Sexp, calls: []const parser.NodeId) std.mem.Allocator.Error!void {
        if (calls.len == 0 or slot.* != .list) return;
        for (slot.items()) |*child| try self.ownCalls(child, calls);
        const old = slot.*;
        const id = old.list.id;
        if (std.mem.findScalar(parser.NodeId, calls, id) == null) return;
        const callee = ir.Call.callee(old);
        const args = ir.Call.args(old);
        const recv = args[0];
        const name = ir.Member.name(calleeMember(callee));
        // At the text written, `List.push`, by which an error names it.
        var method = try self.base.newNode(.member, &.{ recv, name }, self.span(calleeMember(callee)));
        // `List.read[U32, .little](b, 0)`.
        if (isBracketList(callee)) {
            const list = callee.items();
            method = .{ .list = parser.List.withId(try std.mem.concat(self.allocator(), Sexp, &.{ list[0..1], &.{method}, list[2..] }), callee.list.id) };
        }
        const items = try std.mem.concat(self.allocator(), Sexp, &.{ &.{ .{ .tag = .call }, ir.get(old, .task), method }, args[1..] });
        const call: Sexp = .{ .list = parser.List.withId(items, id) };
        // A chain takes its source as `(<xs).filter(f)`; any other sigil
        // stands before the call.
        const word = leafText(self.base.source, name.src);
        if (recv.isKind(.read) or recv.isKind(.write) or (recv.isKind(.move) and !chain_names.has(word))) try self.mark(.self_sigil, recv);
        try self.mark(.own_call, call);
        @constCast(slot).* = call;
    }

    fn preludeCallsAt(self: *Parser, slot: *Sexp, calls: []const PreludeCall) std.mem.Allocator.Error!void {
        if (slot.* != .list) return;
        for (@constCast(slot.items())) |*child| try self.preludeCallsAt(child, calls);
        const id = slot.list.id;
        for (calls) |c| if (c.node == id) {
            const old = slot.*;
            const callee = ir.Call.callee(old);
            const name = ir.Member.name(callee);
            const recv = ir.Member.object(callee);
            const at = self.span(callee);
            const home = name.src.pos;
            const owner = try self.namedLeaf(home, c.owner.hiddenName());
            const ty = if (c.local) owner else try self.base.newNode(.member, &.{ try self.synthLeaf(home, .builtin_module), owner }, at);
            const member = try self.base.newNode(.member, &.{ ty, name }, at);
            // A function of the type, `Int.parse(s)`, takes no self: the
            // type's name goes.
            if (c.static) {
                const items = try std.mem.concat(self.allocator(), Sexp, &.{ &.{ .{ .tag = .call }, ir.get(old, .task), member }, ir.Call.args(old) });
                slot.* = .{ .list = parser.List.withId(items, id) };
                return;
            }
            // Self is now an argument: a sigil before it is the
            // argument's, no self's.
            self.unmark(.self_sigil, recv);
            const arg = if (c.read_self) try self.base.newNode(.read, &.{recv}, self.span(recv)) else recv;
            const items = try std.mem.concat(self.allocator(), Sexp, &.{ &.{ .{ .tag = .call }, ir.get(old, .task), member, arg }, ir.Call.args(old) });
            slot.* = .{ .list = parser.List.withId(items, id) };
            return;
        };
    }

    /// Each string literal at a position of `lits` in what `slot` holds as
    /// the `String` it makes where it stands, `String("…")`: a call of
    /// `String` whose callee is a named leaf homed at the literal and whose
    /// one argument is the literal, the call spanning it. Every other node
    /// keeps its position and id.
    pub fn ownedStrings(self: *Parser, slot: *const Sexp, lits: []const u32) std.mem.Allocator.Error!void {
        if (lits.len == 0) return;
        try self.ownedStringsAt(@constCast(slot), lits);
    }

    fn ownedStringsAt(self: *Parser, slot: *Sexp, lits: []const u32) std.mem.Allocator.Error!void {
        switch (slot.*) {
            .src => |leaf| if (std.mem.findScalar(u32, lits, leaf.pos) != null) {
                const callee = try self.namedLeaf(leaf.pos, "String");
                slot.* = try self.base.newNode(.call, &.{ .nil, callee, slot.* }, .{ .start = leaf.pos, .end = leafEnd(self.base.source, leaf) });
            },
            .list => for (@constCast(slot.items())) |*child| try self.ownedStringsAt(child, lits),
            else => {},
        }
    }

    /// Each call of `calls` written through its type's function
    /// (`MakerCall`): the type call `T(args)` as `T.name(args)`, and the
    /// conversion `Float(a)` as `a.name()`. The call keeps its node.
    pub fn makerCalls(self: *Parser, slot: *const Sexp, calls: []const MakerCall) std.mem.Allocator.Error!void {
        if (calls.len == 0) return;
        try self.makerCallsAt(@constCast(slot), calls);
    }

    fn makerCallsAt(self: *Parser, slot: *Sexp, calls: []const MakerCall) std.mem.Allocator.Error!void {
        if (slot.* != .list) return;
        if (slot.isKind(.share)) {
            const op = ir.Share.operand(slot.*);
            if (op == .list) for (calls) |c| if (c.unshare and c.node == op.list.id) {
                slot.* = op;
                break;
            };
        }
        for (@constCast(slot.items())) |*child| try self.makerCallsAt(child, calls);
        const id = slot.list.id;
        for (calls) |c| if (c.node == id) {
            const old = slot.*;
            const callee = ir.Call.callee(old);
            const args = ir.Call.args(old);
            const recv = if (c.conversion) args[0] else callee;
            // The argument is now a self: the `?` the projection gave it is
            // the self's, as one given a method's self is, so emit and the
            // inlining count read the bare place.
            if (c.conversion and self.marked(.projected, recv)) try self.mark(.self_sigil, recv);
            const at = self.span(callee);
            const name = try self.namedLeaf(at.start, c.name);
            const member = try self.base.newNode(.member, &.{ recv, name }, at);
            const rest: []const Sexp = if (c.conversion) &.{} else args;
            const items = try std.mem.concat(self.allocator(), Sexp, &.{ &.{ .{ .tag = .call }, ir.get(old, .task), member }, rest });
            slot.* = .{ .list = parser.List.withId(items, id) };
            return;
        };
    }

    fn bytesAt(self: *Parser, slot: *Sexp, lits: []const ByteLiteral, at: *const std.AutoHashMapUnmanaged(u32, usize)) std.mem.Allocator.Error!void {
        switch (slot.*) {
            .src => |leaf| if (at.get(leaf.pos)) |i| {
                const lit = lits[i];
                if (!lit.array) {
                    slot.* = self.byteLeaf(leaf.pos, leaf.len, lit.bytes[0]);
                    return;
                }
                const elems = try self.allocator().alloc(Sexp, lit.bytes.len);
                for (lit.bytes, elems, 0..) |b, *e, k| e.* = self.byteLeaf(leaf.pos + 1 + @as(u32, @intCast(k)), 1, b);
                slot.* = try self.base.newNode(.array, elems, .{ .start = leaf.pos, .end = leafEnd(self.base.source, leaf) });
            },
            .list => for (@constCast(slot.items())) |*child| try self.bytesAt(child, lits, at),
            else => {},
        }
    }

    // -------------------------------------------------------------------------
    // Groups and spreads
    //
    // Typecheck finds each group, `..net: Net` in a function's parameters,
    // and each spread, `..v` in a call or constructor, since the fields
    // they stand for are known only from types (docs/design/options.md,
    // section 11): a group is rewritten before any body is checked, its
    // uses and the spreads with the declaration that holds them. A group
    // becomes one name-only parameter per field, typed `(field_of ...)`;
    // a read of a field in the body, `net.timeout`, becomes a leaf that
    // names the field's parameter (`group_targets`), and a body that uses
    // the group whole binds it first, fixed: `net = Net(timeout: timeout, ...)`.
    // A spread becomes, where it stands, the keyword arguments of the
    // fields it gives, `timeout: v.timeout`, each node spanning the spread.
    // Every name it writes is a named leaf (`namedLeaf`) homed in the
    // source; every other node keeps its position and id.
    // -------------------------------------------------------------------------

    const OptionsRewrite = struct {
        uses: []const GroupUse,
        spreads: []const SpreadSite,
        /// Each flattened group, by the position of its name, and whether
        /// the body binds it whole with a field moving in (`bound`): a
        /// field read then reads the binding.
        flat: std.AutoHashMapUnmanaged(u32, struct { group: Flattened, bound: bool }) = .empty,
        /// The group and field each field read reads, by its node id.
        reads: std.AutoHashMapUnmanaged(parser.NodeId, u32) = .empty,

        fn spread(self: *const OptionsRewrite, node: Sexp) ?SpreadSite {
            if (node != .list or !node.isKind(.spread)) return null;
            for (self.spreads) |sp| if (sp.node == node.list.id) return sp;
            return null;
        }

        fn usedWhole(self: *const OptionsRewrite, pos: u32) bool {
            for (self.uses) |u| if (u.group == pos and u.member == 0) return true;
            return false;
        }
    };

    /// A group of a function's declaration made parameters
    /// (`flattenGroups`): the function, the group's site, and the name
    /// leaf of each field's parameter.
    pub const Flattened = struct { def: Sexp, site: GroupSite, params: []const Sexp, ty: Sexp, name: Sexp, at: parser.Span };

    /// The groups `sites` of function `def` as the parameters they mean,
    /// one per field in the order declared, each typed `(field_of type
    /// field group ftype)`, the parameter list keeping its id; each
    /// flattened group appended to `out`. The body is rewritten where
    /// typecheck finds the groups' uses (`elaborateOptions`).
    pub fn flattenGroups(self: *Parser, def: Sexp, sites: []const GroupSite, gpa: std.mem.Allocator, out: *std.ArrayList(Flattened)) std.mem.Allocator.Error!void {
        const a = self.allocator();
        const items = @constCast(def.items());
        const pslot = if (def.isKind(.fun)) ir.slot(.fun, .params) else ir.slot(.sub, .params);
        const params = items[pslot];
        var list: std.ArrayList(Sexp) = .empty;
        for (params.items()) |p| {
            const site = for (sites) |g| {
                if (p.isKind(.group_param) and g.node == p.list.id) break g;
            } else {
                try list.append(a, p);
                continue;
            };
            const at = self.span(p);
            const gname = leafText(self.base.source, ir.GroupParam.name(p).src);
            const ty = ir.GroupParam.type(p);
            const field_params = try a.alloc(Sexp, site.fields.len);
            for (site.fields, field_params, 0..) |f, *leaf, k| {
                leaf.* = try self.namedLeaf(at.start, f);
                const ftype = if (k < site.field_types.len) try self.copyTree(site.field_types[k]) else Sexp.nil;
                const of = try self.base.newNode(.field_of, &.{ try self.copyTree(ty), try self.namedLeaf(at.start, f), try self.namedLeaf(at.start, gname), ftype }, at);
                try list.append(a, try self.base.newNode(.@":", &.{ leaf.*, of }, at));
            }
            try out.append(gpa, .{ .def = def, .site = site, .params = field_params, .ty = ty, .name = ir.GroupParam.name(p), .at = at });
        }
        items[pslot] = .{ .list = parser.List.withId(try list.toOwnedSlice(a), params.list.id) };
    }

    /// In what `slot` holds, each use of a flattened group of `flat` (by
    /// the position of its name) and each spread of `spreads`, as the
    /// group's rewrite means: a function whose group `uses` use whole
    /// binds it first, fixed: `net = Net(timeout: timeout, name: <name, ...)`,
    /// under the group's own name leaf, each field that moves moving into
    /// it, and each such binding is appended to `binds`; each field read
    /// becomes a leaf that names its parameter (`group_targets`), unless
    /// the binding took a field; each spread becomes, where it stands, the
    /// keyword arguments of the fields it gives.
    pub fn elaborateOptions(self: *Parser, slot: *const Sexp, flat: *const std.AutoHashMapUnmanaged(u32, Flattened), uses: []const GroupUse, spreads: []const SpreadSite, gpa: std.mem.Allocator, binds: *std.ArrayList(Flattened)) std.mem.Allocator.Error!void {
        const a = self.allocator();
        var st: OptionsRewrite = .{ .uses = uses, .spreads = spreads };
        for (uses) |u| if (u.member != 0) try st.reads.put(a, u.member, u.group);
        var groups: std.AutoHashMapUnmanaged(u32, void) = .empty;
        for (uses) |u| try groups.put(a, u.group, {});
        for (spreads) |sp| if (sp.group) |g| try groups.put(a, g, {});
        const first = binds.items.len;
        var it = groups.keyIterator();
        while (it.next()) |pos| {
            const f = flat.get(pos.*) orelse continue;
            const whole = st.usedWhole(pos.*);
            const moves = whole and std.mem.indexOfScalar(bool, f.site.moves, true) != null;
            try st.flat.put(a, pos.*, .{ .group = f, .bound = moves });
            if (whole) try binds.append(gpa, f);
        }
        // A function's bindings stand in the order of its groups.
        const bound = binds.items[first..];
        try stable.sort(Flattened, a, bound, {}, struct {
            fn less(_: void, x: Flattened, y: Flattened) bool {
                return x.site.name > y.site.name;
            }
        }.less);
        for (bound) |f| try self.bindGroup(f);
        std.mem.reverse(Flattened, bound);
        try self.optionsIn(@constCast(slot).*, &st);
    }

    /// The fixed `net = Net(timeout: timeout, ...)` at the start of the body of
    /// group `f`'s function, under the group's own name leaf, which no
    /// parameter holds now: each field that moves moves into it.
    fn bindGroup(self: *Parser, f: Flattened) std.mem.Allocator.Error!void {
        const a = self.allocator();
        const site = f.site;
        const at = f.at;
        const args = try a.alloc(Sexp, site.fields.len + 2);
        args[0] = .nil;
        args[1] = try self.copyTree(f.ty);
        for (site.fields, f.params, args[2..], 0..) |field, leaf, *arg, k| {
            const param = try self.fieldParam(at.start, field, leaf);
            const value = if (k < site.moves.len and site.moves[k]) try self.base.newNode(.move, &.{param}, at) else param;
            arg.* = try self.base.newNode(.kwarg, &.{ try self.namedLeaf(at.start, field), value }, at);
        }
        const made = try self.base.newNode(.call, args, at);
        const bind = try self.base.newNode(.set, &.{ .{ .tag = .fixed }, f.name, .nil, made }, at);
        const items = @constCast(f.def.items());
        const bslot = if (f.def.isKind(.fun)) ir.slot(.fun, .body) else ir.slot(.sub, .body);
        const body = items[bslot];
        if (!body.isKind(.block)) return;
        const stmts = try a.alloc(Sexp, body.items().len + 1);
        stmts[0] = body.items()[0];
        stmts[1] = bind;
        @memcpy(stmts[2..], body.items()[1..]);
        items[bslot] = .{ .list = parser.List.withId(stmts, body.list.id) };
    }

    /// A leaf of field `field` that names its parameter, `param`, homed at
    /// `home` (`group_targets`).
    fn fieldParam(self: *Parser, home: u32, field: []const u8, param: Sexp) std.mem.Allocator.Error!Sexp {
        const leaf = try self.namedLeaf(home, field);
        try self.group_targets.put(self.allocator(), leaf.src.pos, param);
        return leaf;
    }

    /// The field's parameter that a field read of a flattened group, or a
    /// spread of one, names: a leaf (`fieldParam`), or null.
    fn readParam(self: *Parser, st: *const OptionsRewrite, group: u32, field: []const u8, home: u32) std.mem.Allocator.Error!?Sexp {
        const flat = st.flat.get(group) orelse return null;
        if (flat.bound) return null;
        for (flat.group.site.fields, flat.group.params) |f, param| if (std.mem.eql(u8, f, field)) return try self.fieldParam(home, field, param);
        return null;
    }

    /// Each field read of a flattened group in `node` as its parameter,
    /// and each spread as its keyword arguments.
    fn optionsIn(self: *Parser, node: Sexp, st: *OptionsRewrite) std.mem.Allocator.Error!void {
        if (node != .list) return;
        const items = @constCast(node.items());
        for (items) |*slot| {
            if (slot.* != .list) continue;
            if (slot.isKind(.member)) if (st.reads.get(slot.list.id)) |group| {
                const field = leafText(self.base.source, ir.Member.name(slot.*).src);
                if (try self.readParam(st, group, field, self.span(slot.*).start)) |leaf| {
                    slot.* = leaf;
                    continue;
                }
            };
            try self.optionsIn(slot.*, st);
            if (slot.isKind(.call)) try self.expandSpreads(slot, st);
        }
    }

    /// Call `slot`'s spreads as the keyword arguments they give, where
    /// each stands, the call keeping its id.
    fn expandSpreads(self: *Parser, slot: *Sexp, st: *const OptionsRewrite) std.mem.Allocator.Error!void {
        const a = self.allocator();
        const call = slot.*;
        var any = false;
        for (call.items()) |c| if (st.spread(c) != null) {
            any = true;
        };
        if (!any) return;
        var out: std.ArrayList(Sexp) = .empty;
        for (call.items()) |c| {
            const sp = st.spread(c) orelse {
                try out.append(a, c);
                continue;
            };
            const at = self.span(c);
            const operand = spreadPlace(ir.Spread.value(c));
            for (sp.fields, 0..) |f, k| {
                const read = if (sp.group) |g|
                    (try self.readParam(st, g, f, at.start)) orelse try self.base.newNode(.member, &.{ try self.copyPlace(operand, st, at), try self.namedLeaf(at.start, f) }, at)
                else
                    try self.base.newNode(.member, &.{ try self.copyPlace(operand, st, at), try self.namedLeaf(at.start, f) }, at);
                // `<v.f` or `+v.f` for a field that moves, by the
                // spread's sigil; a field that copies is copied.
                const moves = k < sp.moves.len and sp.moves[k];
                const value = if (!moves) read else switch (sp.sigil) {
                    .none => read,
                    .move => try self.base.newNode(.move, &.{read}, at),
                    .clone => try self.base.newNode(.clone, &.{read}, at),
                };
                try out.append(a, try self.base.newNode(.kwarg, &.{ try self.namedLeaf(at.start, f), value }, at));
            }
        }
        slot.* = .{ .list = parser.List.withId(try out.toOwnedSlice(a), call.list.id) };
    }

    /// The place a spread's operand names: `v` of `..v`, `..<v`, or
    /// `..+v`.
    pub fn spreadPlace(operand: Sexp) Sexp {
        if (operand.isKind(.move)) return ir.Move.operand(operand);
        if (operand.isKind(.clone)) return ir.Clone.operand(operand);
        return operand;
    }

    /// A copy of a spread's operand, a name or a field path, for one
    /// field it gives, every node and leaf of it at the spread `at`, so a
    /// diagnostic about it is said there once (`copyTree` homes a leaf at
    /// the leaf it copies): a field read of a flattened group in it names
    /// the field's parameter.
    fn copyPlace(self: *Parser, place: Sexp, st: *const OptionsRewrite, at: parser.Span) std.mem.Allocator.Error!Sexp {
        if (place.isKind(.member)) {
            if (st.reads.get(place.list.id)) |group| {
                const field = leafText(self.base.source, ir.Member.name(place).src);
                if (try self.readParam(st, group, field, at.start)) |leaf| return leaf;
            }
            return self.base.newNode(.member, &.{ try self.copyPlace(ir.Member.object(place), st, at), try self.namedLeaf(at.start, leafText(self.base.source, ir.Member.name(place).src)) }, at);
        }
        if (place == .src) return self.namedLeaf(at.start, leafText(self.base.source, place.src));
        return self.copyTree(place);
    }

    /// What a chain was rewritten into (`elaborateChains`): the node that
    /// stands where it stood, the chain's index, and for a `for` over a
    /// chain, the `for` and the block its body's statements now stand in.
    pub const ChainLoop = struct { node: Sexp, chain: usize, loop: Sexp = .nil, body: Sexp = .nil };

    /// Each chain of `chains` in what `slot` holds, rewritten where it
    /// stands into the loop it means (docs/design/iterators.md), each
    /// rewrite appended to `out`: a value that is a `loop` run once, which
    /// holds the source and binds each stage's function, then walks the
    /// source and gives the consumer's result with `break`; a `for` over a
    /// chain is a block of the same holds around its loop. Every name it
    /// binds is hidden, at a position past the source's end whose home is
    /// the chain (`span`), and a type it needs is written `(item_type h)`:
    /// what the hidden binding `h` gives
    /// (`resolve.TypeResolver.chainItemType`). An inner chain, in a stage's
    /// function, is rewritten first.
    pub fn elaborateChains(self: *Parser, slot: *const Sexp, chains: []const Chain, gpa: std.mem.Allocator, out: *std.ArrayList(ChainLoop)) std.mem.Allocator.Error!void {
        const at: *Sexp = @constCast(slot);
        if (at.* != .list) return;
        for (at.items()) |*child| try self.elaborateChains(child, chains, gpa, out);
        const id = at.list.id;
        for (chains, 0..) |c, i| if (c.node == id) {
            const old = at.*;
            at.* = try self.lowerIterChain(old, c);
            try out.append(gpa, .{ .node = at.*, .chain = i, .loop = if (old.isKind(.@"for")) old else .nil, .body = if (old.isKind(.@"for")) self.chain_body else .nil });
            return;
        };
    }

    const ChainStep = struct { name: []const u8, args: []const Sexp, at: u32 };

    /// The rewrite of one chain (`elaborateChains`).
    const ChainLowering = struct {
        p: *Parser,
        home: u32,
        extent: parser.Span,
        source: ChainSource,
        steps: []const ChainStep,
        /// Per stage: the hidden name its function is bound to, if any.
        funs: []?HiddenName,
        /// The type of each stage's item before it runs, by the hidden
        /// binding whose `(item_type ...)` it is; and of the item after
        /// the last stage.
        item_of: []HiddenName,
        /// The second value each stage after `enumerate` or `zip` passes,
        /// and the hidden binding whose `(item_type ...)` is its type,
        /// bound before the loop.
        second_of: []?HiddenName,
        second_ty: []?HiddenName,
        /// Per stage number: whether the second value an `enumerate` or
        /// `zip` there passes is read, by a later stage's or the
        /// consumer's function or a `for`'s index. One no one reads is
        /// not bound.
        pair_read: []bool,
        /// What a `zip`'s second source is (`Chain.zip`).
        zip: ChainSource = .elements,
        zip_copies: bool = true,
        /// The consumer is `count`, which reads no item.
        counts: bool = false,
        /// An element source's elements are plain data (`Chain.copies`).
        copies: bool = true,
        /// A range source includes its end (`a..=b`).
        inclusive: bool = false,
        /// A `for k, v` over a Map's entries (`Chain.entries`).
        entries: bool = false,
        /// The chain begins with `reverse`: the source is walked from its
        /// end, an element source by a cursor, `chain index`, as a range
        /// is by its end.
        reversed: bool = false,

        fn leaf(l: *const ChainLowering, name: HiddenName) std.mem.Allocator.Error!Sexp {
            return l.p.synthLeaf(l.home, name);
        }

        fn node(l: *const ChainLowering, kind: parser.Tag, kids: []const Sexp) std.mem.Allocator.Error!Sexp {
            return l.p.base.newNode(kind, kids, l.extent);
        }

        fn itemType(l: *const ChainLowering, of: HiddenName) std.mem.Allocator.Error!Sexp {
            return l.node(.item_type, &.{try l.leaf(of)});
        }

        fn itemValue(l: *const ChainLowering, of: HiddenName) std.mem.Allocator.Error!Sexp {
            return l.node(.item_value, &.{try l.leaf(of)});
        }

        /// `new name: ty = value`.
        fn bind(l: *const ChainLowering, name: HiddenName, ty: Sexp, value: Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.set, &.{ .{ .tag = .shadow }, try l.leaf(name), ty, value });
        }

        fn assign(l: *const ChainLowering, name: HiddenName, value: Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.set, &.{ .nil, try l.leaf(name), .nil, value });
        }

        fn addTo(l: *const ChainLowering, name: HiddenName, value: Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.set, &.{ .{ .tag = .@"+=" }, try l.leaf(name), .nil, value });
        }

        fn call(l: *const ChainLowering, f: HiddenName, with: []const HiddenName) std.mem.Allocator.Error!Sexp {
            var items: [4]Sexp = undefined;
            items[0] = .nil;
            items[1] = try l.leaf(f);
            for (with, 0..) |a, i| items[2 + i] = try l.leaf(a);
            return l.node(.call, items[0 .. 2 + with.len]);
        }

        /// The element at index binding `at` of the held source: a copy
        /// of plain data, a read view of anything else.
        fn elem(l: *const ChainLowering, at: HiddenName) std.mem.Allocator.Error!Sexp {
            const e = try l.node(.index, &.{ try l.leaf(.chain_source), try l.leaf(at) });
            return if (l.copies) e else l.node(.read, &.{e});
        }

        fn callOn(l: *const ChainLowering, f: HiddenName, arg: Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.call, &.{ .nil, try l.leaf(f), arg });
        }

        /// Whether a consumer that keeps an item keeps its index instead:
        /// an element source no `map` changed, whose loop item is a view
        /// the loop makes (or a copy, read again at the end).
        fn keepsIndex(l: *const ChainLowering) bool {
            if (l.source != .elements) return false;
            for (l.steps) |st| if (eq(st.name, "map")) return false;
            return true;
        }

        fn block(l: *const ChainLowering, stmts: []const Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.block, stmts);
        }

        fn when(l: *const ChainLowering, cond: Sexp, stmts: []const Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.@"if", &.{ cond, try l.block(stmts), .nil });
        }

        fn brk(l: *const ChainLowering, value: Sexp) std.mem.Allocator.Error!Sexp {
            return l.node(.@"break", &.{ value, .nil });
        }

        /// How a stage ends the chain's walk: a `break`.
        fn stop(l: *const ChainLowering) std.mem.Allocator.Error!Sexp {
            return l.brk(.nil);
        }

        fn skip(l: *const ChainLowering) std.mem.Allocator.Error!Sexp {
            return l.node(.@"continue", &.{.nil});
        }

        fn passed(l: *const ChainLowering, i: usize) std.mem.Allocator.Error![]const HiddenName {
            const s = l.second_of[i] orelse return &.{.chain_item};
            return l.p.allocator().dupe(HiddenName, &.{ .chain_item, s });
        }

        /// The statements each stage runs on an item, in order, into
        /// `body`: a filter skips it, a map binds the item again, a count
        /// stops or skips. Written once per loop of the chain.
        fn stages(l: *const ChainLowering, body: *std.ArrayList(Sexp)) std.mem.Allocator.Error!void {
            const a = l.p.allocator();
            for (l.steps, 0..) |st, i| {
                const n = i + 1;
                if (eq(st.name, "filter")) {
                    try body.append(a, try l.when(try l.node(.not, &.{try l.call(l.funs[i].?, try l.passed(i))}), &.{try l.skip()}));
                } else if (eq(st.name, "map")) {
                    const value = try l.call(l.funs[i].?, try l.passed(i));
                    try body.append(a, if (l.readFrom(n)) try l.bind(.chain_item, .nil, value) else try l.assign(.discard, value));
                } else if (eq(st.name, "take")) {
                    // Any source but one a `for` walks stops before its
                    // next item instead (`headWith`).
                    if (l.walksFor()) try body.append(a, try l.when(try l.node(.@">=", &.{ try l.leaf(countName(n)), try l.leaf(limitName(n)) }), &.{try l.stop()}));
                    try body.append(a, try l.addTo(countName(n), try l.leaf(.one_value)));
                } else if (eq(st.name, "skip")) {
                    try body.append(a, try l.when(try l.node(.@"<", &.{ try l.leaf(countName(n)), try l.leaf(limitName(n)) }), &.{ try l.addTo(countName(n), try l.leaf(.one_value)), try l.skip() }));
                } else if (eq(st.name, "enumerate")) {
                    // An index no one reads is not counted.
                    if (l.pair_read[n]) {
                        try body.append(a, try l.bind(limitName(n), .nil, try l.leaf(countName(n))));
                        try body.append(a, try l.addTo(countName(n), try l.leaf(.one_value)));
                    }
                } else if (eq(st.name, "zip")) {
                    // The second source's next item, or the end of both;
                    // the item is bound only when it is read.
                    if (l.zip == .iterator) {
                        const next = try l.node(.member, &.{ try l.node(.write, &.{try l.leaf(stageName(n))}), try l.leaf(.next) });
                        const value = try l.node(.@"??", &.{ try l.node(.call, &.{ .nil, next }), try l.stop() });
                        try body.append(a, if (l.pair_read[n]) try l.bind(limitName(n), .nil, value) else try l.assign(.discard, value));
                    } else {
                        const len = try l.node(.member, &.{ try l.leaf(stageName(n)), try l.leaf(.len_name) });
                        try body.append(a, try l.when(try l.node(.@">=", &.{ try l.leaf(countName(n)), len }), &.{try l.stop()}));
                        if (l.pair_read[n]) {
                            const e = try l.node(.index, &.{ try l.leaf(stageName(n)), try l.leaf(countName(n)) });
                            try body.append(a, try l.bind(limitName(n), .nil, if (l.zip_copies) e else try l.node(.read, &.{e})));
                        }
                        try body.append(a, try l.addTo(countName(n), try l.leaf(.one_value)));
                    }
                }
            }
        }

        /// The head of a loop over the source, `item` its binding: `while
        /// (!h).next() as item` for an iterator, after each `take`'s test,
        /// so none pulls an item it does not need; `for item in h`
        /// otherwise.
        /// A loop's head, made before its body so that the names it binds
        /// stand before their uses.
        /// `pre`: what the loop of a cursor (`range_from`, `range_to`, or
        /// `chain_index`) does first with each step: bind the item, and
        /// move the cursor, in the order the walk needs.
        const Head = struct { item: Sexp, index: Sexp = .nil, src: Sexp, cond: Sexp, pre: [2]Sexp = .{ .nil, .nil } };

        fn head(l: *const ChainLowering) std.mem.Allocator.Error!Head {
            return l.headWith(false, l.readFrom(0));
        }

        /// Whether a stage from `i` on, or the consumer, reads the item:
        /// one no one reads is not bound (`_`).
        fn readFrom(l: *const ChainLowering, i: usize) bool {
            if (!l.counts) return true;
            for (l.steps[i..]) |st| if (eq(st.name, "map") or eq(st.name, "filter")) return true;
            return false;
        }

        /// Whether a stage reads the item (a `filter` or `map`).
        fn stagesRead(l: *const ChainLowering) bool {
            for (l.steps) |st| if (eq(st.name, "map") or eq(st.name, "filter")) return true;
            return false;
        }

        /// A loop's head that also binds each element's index (an element
        /// source alone).
        fn headWith(l: *const ChainLowering, indexed: bool, reads: bool) std.mem.Allocator.Error!Head {
            if (l.reversed) return l.headReversed(reads);
            if (l.source == .range) {
                // A range is walked by a cursor every loop of the chain
                // continues, as an iterator is, so the second loop of a
                // `min` takes up where the first stopped.
                // An inclusive range stops at its end rather than step
                // past it, which overflows at its type's largest value.
                if (l.inclusive) {
                    const open = try l.node(.not, &.{try l.leaf(.chain_done)});
                    const cond = try l.withRooms(try l.node(.@"and", &.{ open, try l.node(.@"<=", &.{ try l.leaf(.range_from), try l.leaf(.range_to) }) }));
                    const item: Sexp = if (reads) try l.bind(.chain_item, .nil, try l.leaf(.range_from)) else .nil;
                    const at_end = try l.node(.@"==", &.{ try l.leaf(.range_from), try l.leaf(.range_to) });
                    const step = try l.node(.@"if", &.{ at_end, try l.block(&.{try l.assign(.chain_done, try l.leaf(.true_value))}), try l.block(&.{try l.addTo(.range_from, try l.leaf(.one_value))}) });
                    return .{ .item = .nil, .src = .nil, .cond = cond, .pre = .{ item, step } };
                }
                const more = try l.node(.@"<", &.{ try l.leaf(.range_from), try l.leaf(.range_to) });
                const cond = try l.withRooms(more);
                const item: Sexp = if (reads) try l.bind(.chain_item, .nil, try l.leaf(.range_from)) else .nil;
                return .{ .item = .nil, .src = .nil, .cond = cond, .pre = .{ item, try l.addTo(.range_from, try l.leaf(.one_value)) } };
            }
            if (l.walksFor()) {
                const src = try l.leaf(.chain_source);
                const item = try l.leaf(if (reads) .chain_item else .discard);
                return .{ .item = item, .index = if (indexed) try l.leaf(.chain_index) else .nil, .src = src, .cond = .nil };
            }
            var rooms: std.ArrayList(Sexp) = .empty;
            for (l.steps, 0..) |st, i| if (eq(st.name, "take")) {
                try rooms.append(l.p.allocator(), try l.node(.@"<", &.{ try l.leaf(countName(i + 1)), try l.leaf(limitName(i + 1)) }));
            };
            const view = try l.node(.write, &.{try l.leaf(.chain_source)});
            const next = try l.node(.member, &.{ view, try l.leaf(.next) });
            var cond = try l.node(.as, &.{ try l.node(.call, &.{ .nil, next }), try l.leaf(if (reads) .chain_item else .discard) });
            var i = rooms.items.len;
            while (i > 0) : (i -= 1) cond = try l.node(.@"and", &.{ rooms.items[i - 1], cond });
            return .{ .item = .nil, .src = .nil, .cond = cond };
        }

        /// The head of a loop from the source's end. A List is walked by the
        /// index after the next item's, `while i > 0` with `i -= 1` first,
        /// and a range by its end; an inclusive one stops at its start
        /// rather than step past it, which overflows at its type's least
        /// value.
        fn headReversed(l: *const ChainLowering, reads: bool) std.mem.Allocator.Error!Head {
            if (l.source == .elements) {
                const cond = try l.withRooms(try l.node(.@">", &.{ try l.leaf(.chain_index), try l.leaf(.zero_value) }));
                const step = try l.takeFrom(.chain_index);
                return .{ .item = .nil, .src = .nil, .cond = cond, .pre = .{ step, if (reads) try l.bind(.chain_item, .nil, try l.elem(.chain_index)) else .nil } };
            }
            const item: Sexp = if (reads) try l.bind(.chain_item, .nil, try l.leaf(.range_to)) else .nil;
            if (!l.inclusive) {
                const cond = try l.withRooms(try l.node(.@"<", &.{ try l.leaf(.range_from), try l.leaf(.range_to) }));
                return .{ .item = .nil, .src = .nil, .cond = cond, .pre = .{ try l.takeFrom(.range_to), item } };
            }
            const open = try l.node(.not, &.{try l.leaf(.chain_done)});
            const cond = try l.withRooms(try l.node(.@"and", &.{ open, try l.node(.@"<=", &.{ try l.leaf(.range_from), try l.leaf(.range_to) }) }));
            const at_start = try l.node(.@"==", &.{ try l.leaf(.range_from), try l.leaf(.range_to) });
            const step = try l.node(.@"if", &.{ at_start, try l.block(&.{try l.assign(.chain_done, try l.leaf(.true_value))}), try l.block(&.{try l.takeFrom(.range_to)}) });
            return .{ .item = .nil, .src = .nil, .cond = cond, .pre = .{ item, step } };
        }

        /// `name -= 1`.
        fn takeFrom(l: *const ChainLowering, name: HiddenName) std.mem.Allocator.Error!Sexp {
            return l.node(.set, &.{ .{ .tag = .@"-=" }, try l.leaf(name), .nil, try l.leaf(.one_value) });
        }

        /// Whether the loop is a `for` over the held source, which each loop
        /// of the chain starts again; any other continues where the last
        /// stopped.
        fn walksFor(l: *const ChainLowering) bool {
            return l.source == .elements and !l.reversed;
        }

        /// `cond` after each `take`'s test, so no loop takes a step it
        /// does not need.
        fn withRooms(l: *const ChainLowering, cond: Sexp) std.mem.Allocator.Error!Sexp {
            var out = cond;
            var i = l.steps.len;
            while (i > 0) : (i -= 1) if (eq(l.steps[i - 1].name, "take")) {
                out = try l.node(.@"and", &.{ try l.node(.@"<", &.{ try l.leaf(countName(i)), try l.leaf(limitName(i)) }), out });
            };
            return out;
        }

        /// The loop of `h` around `body`; the block that is its body is
        /// `Parser.chain_body`.
        fn loop(l: *const ChainLowering, h: Head, body: Sexp) std.mem.Allocator.Error!Sexp {
            l.p.chain_body = body;
            if (l.walksFor()) return l.node(.@"for", &.{ .{ .tag = .iter }, h.item, h.index, h.src, body, .nil, .nil });
            if (h.pre[0] == .nil and h.pre[1] == .nil) return l.node(.@"while", &.{ h.cond, .nil, body, .nil });
            var stmts: std.ArrayList(Sexp) = .empty;
            for (h.pre) |s| if (s != .nil) try stmts.append(l.p.allocator(), s);
            try stmts.appendSlice(l.p.allocator(), ir.rest(body, .stmts));
            l.p.chain_body = try l.block(stmts.items);
            return l.node(.@"while", &.{ h.cond, .nil, l.p.chain_body, .nil });
        }
    };

    fn eq(a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }

    fn countName(n: usize) HiddenName {
        return @enumFromInt(@intFromEnum(stageName(n)) + 1);
    }

    fn limitName(n: usize) HiddenName {
        return @enumFromInt(@intFromEnum(stageName(n)) + 2);
    }

    /// The hidden names of stage `n`, from 1 (`HiddenName.stage_texts`).
    fn stageName(n: usize) HiddenName {
        return @enumFromInt(HiddenName.first_stage + (n - 1) * 3);
    }

    /// A leaf for a name no source text holds, at `pos` inside the `for`
    /// keyword (which holds no leaf); its `id` tells `leafText` which
    /// name. Like every leaf the wrapper makes, it has a leaf id of its
    /// own (`parser.BaseParser.newLeaf`), so a fact about it is about it
    /// alone.
    fn hiddenLeaf(self: *Parser, pos: u32, name: HiddenName) Sexp {
        return .{ .src = self.base.newLeaf(pos, 1, hidden_id_base + @intFromEnum(name)) };
    }

    /// The integer leaf of byte `value`, which spans `len` bytes at `pos`
    /// (a string literal where a `U8` goes, or one byte of one where a
    /// `[N]U8` goes) and reads as its decimal value.
    fn byteLeaf(self: *Parser, pos: u32, len: u16, value: u8) Sexp {
        return .{ .src = self.base.newLeaf(pos, len, byte_id_base + value) };
    }

    /// A leaf of hidden name `name` at a position past the source's end,
    /// which `span` reads as `home`.
    fn synthLeaf(self: *Parser, home: u32, name: HiddenName) std.mem.Allocator.Error!Sexp {
        return self.hiddenLeaf(try self.hiddenPos(home), name);
    }

    /// A leaf whose text is `text`, at a position past the source's end
    /// that `span` reads as `home` (`named_id_base`).
    pub fn namedLeaf(self: *Parser, home: u32, text: []const u8) std.mem.Allocator.Error!Sexp {
        return .{ .src = self.base.newLeaf(try self.hiddenPos(home), 1, try namedId(text)) };
    }

    /// Where a position past the source's end belongs (`hiddenPos`): its
    /// home in the source. A position in the source is its own.
    pub fn homeOf(self: *const Parser, pos: u32) u32 {
        if (pos < self.base.source.len) return pos;
        const k = pos - self.base.source.len;
        if (k >= 1 and k <= self.pad_homes.items.len) return self.pad_homes.items[k - 1];
        return pos;
    }

    /// A copy of `node` whose every leaf is a named leaf of the same text
    /// at its own new position, homed at the leaf it copies, and whose
    /// every list is a new node of the same span: a name in it is looked
    /// up where the original stands, and no fact of the original is
    /// shared.
    pub fn copyTree(self: *Parser, node: Sexp) std.mem.Allocator.Error!Sexp {
        switch (node) {
            .src => |leaf| return self.namedLeaf(self.homeOf(leaf.pos), leafText(self.base.source, leaf)),
            .list => {
                const items = node.items();
                const kind = node.kind();
                const kids = try self.allocator().alloc(Sexp, items.len - @intFromBool(kind != null));
                for (items[@intFromBool(kind != null)..], kids) |c, *k| k.* = try self.copyTree(c);
                const at = self.span(node);
                return if (kind) |t| self.base.newNode(t, kids, at) else self.base.newList(kids, at);
            },
            else => return node,
        }
    }

    /// The next position past the source's end, for a hidden leaf that
    /// `span` reads as `home`. A source holds under 2 GiB
    /// (`modules.max_source_bytes`), so over 2^31 of them fit below
    /// `last_hidden_pos`; past it the room for hidden leaves is used up,
    /// and the parse fails as out of memory.
    fn hiddenPos(self: *Parser, home: u32) std.mem.Allocator.Error!u32 {
        const pos = self.base.source.len + self.padded + 1;
        if (pos > last_hidden_pos) return error.OutOfMemory;
        try self.pad_homes.append(self.allocator(), home);
        self.padded += 1;
        return @intCast(pos);
    }

    /// One chain as its loop (`elaborateChains`).
    fn lowerIterChain(self: *Parser, node: Sexp, c: Chain) std.mem.Allocator.Error!Sexp {
        const source = c.source;
        const a = self.allocator();
        const is_for = node.isKind(.@"for");
        var cur = if (is_for) ir.For.source(node) else node;
        var consumer: ?ChainStep = null;
        if (!is_for) {
            const callee = ir.Call.callee(cur);
            consumer = .{ .name = leafText(self.base.source, ir.Member.name(callee).src), .args = ir.Call.args(cur), .at = ir.Member.name(callee).src.pos };
            cur = ir.Member.object(callee);
        }
        var steps: std.ArrayList(ChainStep) = .empty;
        while (steps.items.len < c.stages) {
            const callee = ir.Call.callee(cur);
            try steps.append(a, .{ .name = leafText(self.base.source, ir.Member.name(callee).src), .args = ir.Call.args(cur), .at = ir.Member.name(callee).src.pos });
            cur = ir.Member.object(callee);
        }
        std.mem.reverse(ChainStep, steps.items);
        const own_stages = steps.items.len;
        // `reverse` is the first stage (`StdFormCheck.reverseStage`), and
        // how the source is walked rather than a step each item takes.
        const reversed = own_stages > 0 and eq(steps.items[0].name, "reverse");
        const reverse_at = if (reversed) steps.orderedRemove(0).at else 0;
        // A `for` with two names counts the items that reach it, as an
        // `enumerate` stage at the chain's end, unless a `zip` gives the
        // second name or the two are a Map entry's key and value.
        const zipped = for (steps.items) |st| {
            if (eq(st.name, "zip")) break true;
        } else false;
        if (is_for and ir.For.index(node) != .nil and !zipped and !c.entries) {
            try steps.append(a, .{ .name = "enumerate", .args = &.{}, .at = if (steps.items.len > 0) steps.items[steps.items.len - 1].at else self.span(ir.For.source(node)).start });
        }
        // Typecheck rejects a longer chain (`max_chain_stages`).
        std.debug.assert(steps.items.len <= max_chain_stages);
        // A `for` over an iterator alone takes it where its mode says
        // so: `for i, x in <it` takes `it`.
        const root = if (is_for and ir.For.mode(node).tag == .move and own_stages == 0) try self.base.newNode(.move, &.{cur}, self.span(cur)) else cur;
        const extent = self.span(node);
        const home = if (consumer) |cs| cs.at else if (steps.items.len > 0) steps.items[steps.items.len - 1].at else if (reversed) reverse_at else extent.start;
        const n = steps.items.len;
        var l: ChainLowering = .{
            .p = self,
            .home = home,
            .extent = extent,
            .source = source,
            .steps = steps.items,
            .funs = try a.alloc(?HiddenName, n + 1),
            .item_of = try a.alloc(HiddenName, n + 1),
            .second_of = try a.alloc(?HiddenName, n + 2),
            .second_ty = try a.alloc(?HiddenName, n + 2),
            .pair_read = try a.alloc(bool, n + 1),
            .copies = c.copies,
            .zip = c.zip,
            .zip_copies = c.zip_copies,
            .entries = c.entries,
            .reversed = reversed,
        };
        // Which second values are read: by a later `map` or `filter`
        // before another pair, or by the consumer's function or the
        // `for`'s index.
        @memset(l.pair_read, false);
        var live: ?usize = null;
        for (steps.items, 0..) |st, i| {
            if (eq(st.name, "enumerate") or eq(st.name, "zip")) {
                live = i + 1;
            } else if (eq(st.name, "map") or eq(st.name, "filter")) {
                if (live) |k| l.pair_read[k] = true;
            }
        }
        if (live) |k| {
            if (is_for) {
                if (ir.For.index(node) != .nil) l.pair_read[k] = true;
            } else {
                const cn = consumer.?.name;
                if (eq(cn, "any") or eq(cn, "all") or eq(cn, "find")) l.pair_read[k] = true;
            }
        }
        var pre: std.ArrayList(Sexp) = .empty;
        // The source, held: a range by its bounds, a read view of a place
        // (of an iterator, a write view), a value made here owned.
        switch (source) {
            .range => {
                l.inclusive = isInclusive(root);
                // A bound that is a number takes the other's type, as in a
                // `for` over the range.
                const from = ir.get(root, .left);
                const to = ir.get(root, .right);
                if (self.isNumber(from) and !self.isNumber(to)) {
                    try pre.append(a, try l.bind(.range_to, .nil, to));
                    try pre.append(a, try l.bind(.range_from, try l.itemType(.range_to), from));
                } else {
                    try pre.append(a, try l.bind(.range_from, .nil, from));
                    try pre.append(a, try l.bind(.range_to, if (self.isNumber(to) and !self.isNumber(from)) try l.itemType(.range_from) else .nil, to));
                }
                if (l.inclusive) try pre.append(a, try l.bind(.chain_done, .nil, try l.leaf(.false_value)));
                l.item_of[0] = .range_from;
            },
            else => {
                // A sigil the program wrote stands; a place is given a read view.
                const made = root.isKind(.call) or root.isKind(.array) or root.isKind(.paren) or root.isKind(.write) or root.isKind(.read) or root.isKind(.move);
                const held = if (made) root else try l.node(if (source == .iterator) .write else .read, &.{root});
                try pre.append(a, try l.bind(.chain_source, .nil, held));
                if (reversed) try pre.append(a, try l.bind(.chain_index, .nil, try l.node(.member, &.{ try l.leaf(.chain_source), try l.leaf(.len_name) })));
                l.item_of[0] = .chain_source;
            },
        }
        // Each stage's function, bound once, its parameters typed by the
        // items it takes; each count's limit, evaluated once.
        l.second_of[0] = null;
        l.second_ty[0] = null;
        for (steps.items, 0..) |st, i| {
            const k = i + 1;
            l.funs[i] = null;
            l.item_of[k] = l.item_of[i];
            l.second_of[k] = l.second_of[i];
            l.second_ty[k] = l.second_ty[i];
            if (eq(st.name, "map") or eq(st.name, "filter")) {
                try pre.append(a, try l.bind(stageName(k), .nil, try self.typedFunction(&l, st.args[0], i)));
                l.funs[i] = stageName(k);
                if (eq(st.name, "map")) l.item_of[k] = stageName(k);
            } else if (eq(st.name, "take") or eq(st.name, "skip")) {
                try pre.append(a, try l.bind(countName(k), .nil, try l.leaf(.zero_value)));
                try pre.append(a, try l.bind(limitName(k), .nil, st.args[0]));
            } else if (eq(st.name, "enumerate")) {
                if (l.pair_read[k]) try pre.append(a, try l.bind(countName(k), .nil, try l.leaf(.zero_value)));
                l.second_of[k] = limitName(k);
                l.second_ty[k] = countName(k);
            } else if (eq(st.name, "zip")) {
                // The second source, held as the first is.
                const ys = st.args[0];
                const made = ys.isKind(.call) or ys.isKind(.array) or ys.isKind(.write) or ys.isKind(.read) or ys.isKind(.move);
                try pre.append(a, try l.bind(stageName(k), .nil, if (made) ys else try l.node(.read, &.{ys})));
                if (c.zip == .elements) try pre.append(a, try l.bind(countName(k), .nil, try l.leaf(.zero_value)));
                l.second_of[k] = limitName(k);
                l.second_ty[k] = stageName(k);
            }
        }
        l.counts = !is_for and eq(consumer.?.name, "count");
        if (is_for) return self.lowerForChain(&l, node, &pre);
        return self.lowerConsumer(&l, consumer.?, &pre);
    }

    /// Whether `bound`, a range's, is written as an integer.
    pub fn isNumber(self: *const Parser, bound: Sexp) bool {
        const leaf = if (bound.isKind(.neg)) ir.Neg.operand(bound) else bound;
        return leaf == .src and std.ascii.isDigit(leafText(self.base.source, leaf.src)[0]);
    }

    /// Stage function `f` for the stage at `i`, as a closure whose
    /// parameters are typed by the items it takes: a closure literal's
    /// untyped parameters gain `(item_type ...)`; any other function is
    /// called by a closure that is.
    fn typedFunction(self: *Parser, l: *const ChainLowering, f: Sexp, i: usize) std.mem.Allocator.Error!Sexp {
        const tys = [2]?HiddenName{ l.item_of[i], l.second_ty[i] };
        if (f.isKind(.lambda)) {
            const params = ir.get(f, .params);
            if (params != .list) return f;
            for (@constCast(params.items()), 0..) |*prm, j| {
                if (prm.* != .src or j >= 2) continue;
                const of = tys[j] orelse continue;
                prm.* = try self.base.newNode(.@":", &.{ prm.*, try l.itemType(of) }, self.span(prm.*));
            }
            return f;
        }
        var ps: std.ArrayList(Sexp) = .empty;
        var cargs: std.ArrayList(Sexp) = .empty;
        try cargs.append(self.allocator(), .nil);
        try cargs.append(self.allocator(), f);
        const names = [2]HiddenName{ .chain_item, .chain_key };
        for (tys, names) |t, nm| if (t) |of| {
            try ps.append(self.allocator(), try l.node(.@":", &.{ try l.leaf(nm), try l.itemType(of) }));
            try cargs.append(self.allocator(), try l.leaf(nm));
        };
        const params = try self.base.newList(ps.items, l.extent);
        const body = try l.block(&.{try l.node(.call, cargs.items)});
        return l.node(.lambda, &.{ .nil, params, body });
    }

    /// The key function of a `min_by` or `max_by`, which takes each item
    /// alone, as `min` compares it, though a pair passes the stages.
    fn keyFunction(self: *Parser, l: *ChainLowering, f: Sexp) std.mem.Allocator.Error!Sexp {
        const last = l.steps.len;
        const saved = l.second_ty[last];
        defer l.second_ty[last] = saved;
        l.second_ty[last] = null;
        return self.typedFunction(l, f, last);
    }

    /// `for x in chain`: a block of the holds and the loop, whose body
    /// runs the stages and then binds the loop's names to the item.
    fn lowerForChain(self: *Parser, l: *const ChainLowering, node: Sexp, pre: *std.ArrayList(Sexp)) std.mem.Allocator.Error!Sexp {
        const a = self.allocator();
        const h = try l.head();
        var body: std.ArrayList(Sexp) = .empty;
        try l.stages(&body);
        const last = l.steps.len;
        const made = last > 0 and eq(l.steps[last - 1].name, "map");
        // A List's element the loop views is viewed again, `?item`; a value a
        // `map` made moves; anything else is the item.
        const item = try l.leaf(.chain_item);
        const views = l.source == .elements and !l.copies and !made;
        const value = if (made) try l.node(.move, &.{item}) else if (views) try l.node(.read, &.{item}) else item;
        // Two names: a Map entry's key and value; a `zip`'s two items,
        // in the order the names are written; or the count of the items
        // and the item.
        const zipped = for (l.steps) |st| {
            if (eq(st.name, "zip")) break true;
        } else false;
        const index = ir.For.index(node);
        var names: [2]Sexp = .{ ir.For.@"var"(node), .nil };
        var values: [2]Sexp = .{ value, .nil };
        if (index != .nil and l.entries) {
            names = .{ index, ir.For.@"var"(node) };
            values = .{ try l.node(.member, &.{ item, try l.leaf(.key_name) }), try l.node(.member, &.{ try l.leaf(.chain_item), try l.leaf(.value_name) }) };
        } else if (index != .nil) if (l.second_of[last]) |s| {
            names = if (zipped) .{ index, ir.For.@"var"(node) } else .{ ir.For.@"var"(node), index };
            values[1] = try l.leaf(s);
        };
        for (names, values) |name, v| if (name != .nil) {
            const bound = try l.node(.set, &.{ .{ .tag = .shadow }, name, .nil, v });
            try body.append(a, bound);
            try self.mark(.loop_name, bound);
        };
        for (ir.rest(ir.For.body(node), .stmts)) |s| try body.append(a, s);
        try pre.append(a, try l.loop(h, try l.block(body.items)));
        return l.block(pre.items);
    }

    /// A chain ended by its consumer: a `loop` value. The state
    /// first, then the loop's head, its stages, and what the consumer does
    /// with each item, then the result: each name stands before its uses.
    fn lowerConsumer(self: *Parser, l: *ChainLowering, c: ChainStep, pre: *std.ArrayList(Sexp)) std.mem.Allocator.Error!Sexp {
        const a = self.allocator();
        const last = l.steps.len;
        const item_ty = l.item_of[last];
        if (eq(c.name, "min") or eq(c.name, "max") or eq(c.name, "min_by") or eq(c.name, "max_by")) return self.lowerPeel(l, c, pre);
        const made = last > 0 and eq(l.steps[last - 1].name, "map");
        // The state.
        if (eq(c.name, "count")) {
            try pre.append(a, try l.bind(.chain_value, .nil, try l.leaf(.zero_value)));
        } else if (eq(c.name, "sum")) {
            try pre.append(a, try l.bind(.chain_value, try l.itemValue(item_ty), try l.leaf(.zero_value)));
        } else if (eq(c.name, "any") or eq(c.name, "all")) {
            try pre.append(a, try l.bind(.chain_key, .nil, try self.typedFunction(l, c.args[0], last)));
            try pre.append(a, try l.bind(.chain_value, .nil, try l.leaf(if (eq(c.name, "any")) .false_value else .true_value)));
        } else if (eq(c.name, "find") and l.keepsIndex()) {
            return self.lowerFindIndex(l, c, pre);
        } else if (eq(c.name, "find")) {
            try pre.append(a, try l.bind(.chain_key, .nil, try self.typedFunction(l, c.args[0], last)));
            try pre.append(a, try l.bind(.chain_value, try l.node(.optional, &.{try l.itemType(item_ty)}), try l.leaf(.none_value)));
        } else if (eq(c.name, "reduce")) {
            try pre.append(a, try l.bind(.chain_value, .nil, c.args[0]));
            // The running value's type, then the item's.
            const saved = l.item_of[last];
            const saved_second = l.second_ty[last];
            l.item_of[last] = .chain_value;
            l.second_ty[last] = saved;
            const f = try self.typedFunction(l, c.args[1], last);
            l.item_of[last] = saved;
            l.second_ty[last] = saved_second;
            try pre.append(a, try l.bind(.chain_key, .nil, f));
        } else if (eq(c.name, "collect")) {
            const ty = try l.node(.generic_inst, &.{ try l.leaf(.list_type), try l.itemType(item_ty) });
            try pre.append(a, try l.bind(.chain_value, ty, try l.node(.call, &.{ .nil, try l.leaf(.list_type) })));
        } else unreachable;
        // The loop.
        const h = try l.head();
        var body: std.ArrayList(Sexp) = .empty;
        try l.stages(&body);
        if (eq(c.name, "count")) {
            try body.append(a, try l.addTo(.chain_value, try l.leaf(.one_value)));
        } else if (eq(c.name, "sum")) {
            try body.append(a, try l.addTo(.chain_value, try l.leaf(.chain_item)));
        } else if (eq(c.name, "any") or eq(c.name, "all")) {
            const any = eq(c.name, "any");
            const test_ = try l.call(.chain_key, try l.passed(last));
            const cond = if (any) test_ else try l.node(.not, &.{test_});
            try body.append(a, try l.when(cond, &.{ try l.assign(.chain_value, try l.leaf(if (any) .true_value else .false_value)), try l.brk(.nil) }));
        } else if (eq(c.name, "find")) {
            try body.append(a, try l.when(try l.call(.chain_key, try l.passed(last)), &.{ try l.assign(.chain_value, try l.leaf(.chain_item)), try l.brk(.nil) }));
        } else if (eq(c.name, "reduce")) {
            try body.append(a, try l.assign(.chain_value, try l.call(.chain_key, &.{ .chain_value, .chain_item })));
        } else if (eq(c.name, "collect")) {
            const push = try l.node(.member, &.{ try l.node(.write, &.{try l.leaf(.chain_value)}), try l.leaf(.push_name) });
            const item = try l.leaf(.chain_item);
            try body.append(a, try l.node(.call, &.{ .nil, push, if (made) try l.node(.move, &.{item}) else item }));
        }
        try pre.append(a, try l.loop(h, try l.block(body.items)));
        try pre.append(a, try l.brk(try l.leaf(.chain_value)));
        return self.onceValue(l, pre.items);
    }

    /// `find` over an element source: the index of the first item `f`
    /// passes, then the element there.
    fn lowerFindIndex(self: *Parser, l: *ChainLowering, c: ChainStep, pre: *std.ArrayList(Sexp)) std.mem.Allocator.Error!Sexp {
        const a = self.allocator();
        const last = l.steps.len;
        try pre.append(a, try l.bind(.chain_key, .nil, try self.typedFunction(l, c.args[0], last)));
        const int_opt = try l.node(.optional, &.{try l.leaf(.int_type)});
        const h = try l.headWith(true, true);
        var body: std.ArrayList(Sexp) = .empty;
        try l.stages(&body);
        try body.append(a, try l.when(try l.call(.chain_key, try l.passed(last)), &.{ try l.assign(.chain_first, try l.leaf(.chain_index)), try l.brk(.nil) }));
        try pre.append(a, try l.bind(.chain_first, int_opt, try l.leaf(.none_value)));
        try pre.append(a, try l.loop(h, try l.block(body.items)));
        return self.indexResult(l, pre);
    }

    /// The end of a consumer that kept an index in `chain first`: none,
    /// or the element there.
    fn indexResult(self: *Parser, l: *ChainLowering, pre: *std.ArrayList(Sexp)) std.mem.Allocator.Error!Sexp {
        const a = self.allocator();
        try pre.append(a, try l.bind(.chain_best, .nil, try l.node(.@"??", &.{ try l.leaf(.chain_first), try l.brk(try l.leaf(.none_value)) })));
        const opt_ty = try l.node(.optional, &.{try l.itemType(.chain_source)});
        try pre.append(a, try l.bind(.chain_next, opt_ty, try l.elem(.chain_best)));
        try pre.append(a, try l.brk(try l.leaf(.chain_next)));
        return self.onceValue(l, pre.items);
    }

    /// `min`, `max`, `min_by`, `max_by` over an element source: the index
    /// of the first item the stages pass, then of the best of the rest,
    /// whose element the result is. A second loop that starts again passes
    /// over each item before the first before any stage runs.
    fn lowerPeelIndex(self: *Parser, l: *ChainLowering, c: ChainStep, pre: *std.ArrayList(Sexp)) std.mem.Allocator.Error!Sexp {
        const a = self.allocator();
        const by = eq(c.name, "min_by") or eq(c.name, "max_by");
        const is_min = eq(c.name, "min") or eq(c.name, "min_by");
        if (by) try pre.append(a, try l.bind(.chain_key, .nil, try self.keyFunction(l, c.args[0])));
        const int_opt = try l.node(.optional, &.{try l.leaf(.int_type)});
        const fh = try l.headWith(true, l.stagesRead());
        var fb: std.ArrayList(Sexp) = .empty;
        try l.stages(&fb);
        try fb.append(a, try l.assign(.chain_first, try l.leaf(.chain_index)));
        try fb.append(a, try l.brk(.nil));
        try pre.append(a, try l.bind(.chain_first, int_opt, try l.leaf(.none_value)));
        try pre.append(a, try l.loop(fh, try l.block(fb.items)));
        try pre.append(a, try l.bind(.chain_best, .nil, try l.node(.@"??", &.{ try l.leaf(.chain_first), try l.brk(try l.leaf(.none_value)) })));
        if (by) try pre.append(a, try l.bind(.chain_value, .nil, try l.callOn(.chain_key, try l.elem(.chain_best))));
        const rh = try l.headWith(true, true);
        var rb: std.ArrayList(Sexp) = .empty;
        if (l.walksFor()) try rb.append(a, try l.when(try l.node(.@"<=", &.{ try l.leaf(.chain_index), try l.leaf(.chain_best) }), &.{try l.skip()}));
        try l.stages(&rb);
        const better: parser.Tag = if (is_min) .@"<" else .@">=";
        if (by) {
            try rb.append(a, try l.bind(.chain_next, .nil, try l.call(.chain_key, &.{.chain_item})));
            try rb.append(a, try l.when(try l.node(better, &.{ try l.leaf(.chain_next), try l.leaf(.chain_value) }), &.{
                try l.assign(.chain_best, try l.leaf(.chain_index)),
                try l.assign(.chain_value, try l.leaf(.chain_next)),
            }));
        } else {
            try rb.append(a, try l.when(try l.node(better, &.{ try l.leaf(.chain_item), try l.elem(.chain_best) }), &.{try l.assign(.chain_best, try l.leaf(.chain_index))}));
        }
        try pre.append(a, try l.loop(rh, try l.block(rb.items)));
        try pre.append(a, try l.assign(.chain_first, try l.leaf(.chain_best)));
        return self.indexResult(l, pre);
    }

    /// `loop` around `stmts`, which end in its `break`: a value.
    fn onceValue(self: *Parser, l: *const ChainLowering, stmts: []const Sexp) std.mem.Allocator.Error!Sexp {
        _ = self;
        return l.node(.@"while", &.{ try l.leaf(.true_value), .nil, try l.block(stmts), .nil });
    }

    /// `min`, `max`, `min_by`, `max_by`: the first item the stages pass,
    /// then the rest of the source against it. `min` keeps the first of
    /// equal items, `max` the last, as Rust's do.
    fn lowerPeel(self: *Parser, l: *ChainLowering, c: ChainStep, pre: *std.ArrayList(Sexp)) std.mem.Allocator.Error!Sexp {
        if (l.keepsIndex()) return self.lowerPeelIndex(l, c, pre);
        const a = self.allocator();
        const last = l.steps.len;
        const item_ty = l.item_of[last];
        const by = eq(c.name, "min_by") or eq(c.name, "max_by");
        const is_min = eq(c.name, "min") or eq(c.name, "min_by");
        if (by) try pre.append(a, try l.bind(.chain_key, .nil, try self.keyFunction(l, c.args[0])));
        // The first item, or none. A List's loop starts again from its
        // first element, so the loop over the rest passes over each
        // element up to the first item's, `chain at`, before any stage
        // runs (any other loop continues where it stopped).
        const indexed = l.walksFor();
        if (indexed) try pre.append(a, try l.bind(.chain_at, .nil, try l.leaf(.zero_value)));
        const opt_ty = try l.node(.optional, &.{try l.itemType(item_ty)});
        const fh = try l.headWith(indexed, l.readFrom(0));
        var fb: std.ArrayList(Sexp) = .empty;
        try l.stages(&fb);
        if (indexed) try fb.append(a, try l.assign(.chain_at, try l.leaf(.chain_index)));
        try fb.append(a, try l.assign(.chain_first, try l.leaf(.chain_item)));
        try fb.append(a, try l.brk(.nil));
        try pre.append(a, try l.bind(.chain_first, opt_ty, try l.leaf(.none_value)));
        try pre.append(a, try l.loop(fh, try l.block(fb.items)));
        // Typed, so a view stays a view rather than reading out the
        // number it views (SPEC "The fallback of `??`").
        try pre.append(a, try l.bind(.chain_best, try l.itemType(item_ty), try l.node(.@"??", &.{ try l.leaf(.chain_first), try l.brk(try l.leaf(.none_value)) })));
        if (by) try pre.append(a, try l.bind(.chain_value, .nil, try l.call(.chain_key, &.{.chain_best})));
        // The rest.
        const rh = try l.headWith(indexed, l.readFrom(0));
        var rb: std.ArrayList(Sexp) = .empty;
        if (indexed) try rb.append(a, try l.when(try l.node(.@"<=", &.{ try l.leaf(.chain_index), try l.leaf(.chain_at) }), &.{try l.skip()}));
        try l.stages(&rb);
        const better: parser.Tag = if (is_min) .@"<" else .@">=";
        if (by) {
            try rb.append(a, try l.bind(.chain_next, .nil, try l.call(.chain_key, &.{.chain_item})));
            try rb.append(a, try l.when(try l.node(better, &.{ try l.leaf(.chain_next), try l.leaf(.chain_value) }), &.{
                try l.assign(.chain_best, try l.leaf(.chain_item)),
                try l.assign(.chain_value, try l.leaf(.chain_next)),
            }));
        } else {
            try rb.append(a, try l.when(try l.node(better, &.{ try l.leaf(.chain_item), try l.leaf(.chain_best) }), &.{try l.assign(.chain_best, try l.leaf(.chain_item))}));
        }
        try pre.append(a, try l.loop(rh, try l.block(rb.items)));
        try pre.append(a, try l.assign(.chain_first, try l.leaf(.chain_best)));
        try pre.append(a, try l.brk(try l.leaf(.chain_first)));
        return self.onceValue(l, pre.items);
    }

    /// The `for` over an iterator `loop`, which walks its source as `how`
    /// says, rewritten where it stands inside `root` into the `while` it
    /// means (`iterWhile`): a loop that holds its source is a block of
    /// the binding and the `while`, around the label when it has one.
    /// Null when `root` holds no such `for` below it.
    pub fn elaborateIterLoop(self: *Parser, root: Sexp, loop: Sexp, how: IterSource) std.mem.Allocator.Error!?IterWhile {
        if (root != .list) return null;
        for (@constCast(root.items())) |*slot| {
            const child = slot.*;
            if (child != .list) continue;
            const labeled = child.isKind(.labeled);
            const stmt_in = if (labeled) ir.Labeled.stmt(child) else child;
            if (!stmt_in.isKind(.@"for") or stmt_in.list.id != loop.list.id) {
                if (try self.elaborateIterLoop(child, loop, how)) |w| return w;
                continue;
            }
            var built = try self.iterWhile(stmt_in, how);
            var stmt = built.loop;
            if (labeled) {
                const copy = try self.allocator().dupe(Sexp, child.items());
                copy[ir.slot(.labeled, .stmt)] = built.loop;
                stmt = .{ .list = parser.List.withId(copy, child.list.id) };
            }
            if (built.hold) |h| stmt = try self.base.newNode(.block, &.{ h, stmt }, self.span(child));
            built.stmt = stmt;
            slot.* = stmt;
            return built;
        }
        return null;
    }

    /// What a `for` over an iterator is rewritten into: the `while`, the
    /// binding of the source it holds, if any, and the statement that
    /// stands where the `for` stood (the `while`, its label, or the block
    /// of both).
    pub const IterWhile = struct { loop: Sexp, hold: ?Sexp, stmt: Sexp = .nil };

    /// `for x in it` as `while (!it).next() as x`; a held source `e` is
    /// bound first, `h = e` (`h = <e` for a place the loop takes), and
    /// walked as `(!h)`.
    fn iterWhile(self: *Parser, loop: Sexp, how: IterSource) std.mem.Allocator.Error!IterWhile {
        const source = ir.For.source(loop);
        const binding = ir.For.@"var"(loop);
        const at = self.span(source);
        const key = self.span(loop).start;
        var hold: ?Sexp = null;
        var iter = source;
        if (how != .place) {
            const value = if (how == .moved) try self.base.newNode(.move, &.{source}, at) else source;
            // `h` is declared before the loop, at the position before
            // its `for`, so the loop does not enclose its declaration:
            // what it holds stays in force through every iteration
            // (`ownership.Checker.liveFrom`).
            hold = try self.base.newNode(.set, &.{ .{ .tag = .shadow }, self.hiddenLeaf(key - 1, .iterator), .nil, value }, at);
            iter = self.hiddenLeaf(key + 2, .iterator);
        }
        const view = try self.base.newNode(.write, &.{iter}, at);
        const member = try self.base.newNode(.member, &.{ view, self.hiddenLeaf(key, .next) }, at);
        const call = try self.base.newNode(.call, &.{ .nil, member }, at);
        const bound = try self.base.newNode(.as, &.{ call, binding }, .{ .start = self.span(binding).start, .end = at.end });
        const out = try self.allocator().alloc(Sexp, 5);
        out[0] = .{ .tag = .@"while" };
        out[ir.slot(.@"while", .cond)] = bound;
        out[ir.slot(.@"while", .step)] = .nil;
        out[ir.slot(.@"while", .body)] = ir.For.body(loop);
        out[ir.slot(.@"while", .@"else")] = .nil;
        return .{ .loop = .{ .list = parser.List.withId(out, loop.list.id) }, .hold = hold };
    }

    /// `for x in m` over a Map or a Set as the loop over the entries or
    /// members its `items()` gives, `for x in ?m.items()`, which the
    /// checker then checks: the source written again where it stands,
    /// its read view a self sigil, and the loop marked (`table_loop`, and
    /// `entries_loop` for a Map). The `items` leaf stands inside the
    /// `for` keyword, where `iterWhile` puts none.
    pub fn tableLoop(self: *Parser, loop: Sexp, entries: bool) std.mem.Allocator.Error!void {
        const items = @constCast(loop.items());
        const slot = ir.slot(.@"for", .source);
        items[slot] = try self.itemsOf(items[slot], self.span(loop).start + 1);
        items[ir.slot(.@"for", .mode)] = .{ .tag = .iter };
        try self.mark(.table_loop, loop);
        if (entries) try self.mark(.entries_loop, loop);
    }

    /// `?table.items()`, the iterator a Map's or a Set's loop or chain
    /// walks, its `items` leaf at `pos`, a position no other hidden leaf
    /// of the code there takes. A `table` written with a read view keeps
    /// it as the self's.
    pub fn itemsOf(self: *Parser, table: Sexp, pos: u32) std.mem.Allocator.Error!Sexp {
        const at = self.span(table);
        const view = if (table.isKind(.read)) table else try self.base.newNode(.read, &.{table}, at);
        try self.mark(.self_sigil, view);
        const member = try self.base.newNode(.member, &.{ view, self.hiddenLeaf(pos, .items_name) }, at);
        return self.base.newNode(.call, &.{ .nil, member }, at);
    }

    /// A bare `for 0..8` is `for _ in 0..8`: the variable the grammar left
    /// out is the discard name, at the `for` keyword. Over any other
    /// source it is an error (`FlowCheck.unnamedLoop`).
    fn bareFor(self: *Parser, loop: Sexp, items: []Sexp) void {
        const slot = ir.slot(.@"for", .@"var");
        if (items[slot] != .nil) return;
        const at = self.span(loop).start;
        items[slot] = self.hiddenLeaf(at, .discard);
    }

    /// Promote the source's `?xs` / `!xs` / `<xs` wrapper into the mode.
    fn normFor(items: []Sexp) void {
        const node = Sexp.listOf(items);
        if (ir.For.mode(node).tag != .iter) return;
        const source = ir.For.source(node);
        const kind = source.kind() orelse return;
        switch (kind) {
            .read, .write, .move => {
                items[ir.slot(.@"for", .mode)] = .{ .tag = kind };
                items[ir.slot(.@"for", .source)] = ir.get(source, .operand);
            },
            else => {},
        }
    }
};

// =============================================================================
// Tests
// =============================================================================

const testing = std.testing;

fn expectCats(source: []const u8, expected: []const TokenCat) !void {
    var lx = Lexer.init(source);
    for (expected) |want| {
        const got = lx.next();
        testing.expectEqual(want, got.cat) catch |e| {
            std.debug.print("source: {s}\n  at `{s}`\n", .{ source, lx.base.text(got) });
            return e;
        };
    }
}

/// The token at `index` reads `want`, and the next one starts after it.
fn expectText(source: []const u8, index: usize, want: []const u8) !void {
    var lx = Lexer.init(source);
    for (0..index) |_| _ = lx.next();
    const got = lx.next();
    try testing.expectEqual(TokenCat.ident, got.cat);
    try testing.expectEqualStrings(want, lx.base.text(got));
    try testing.expectEqual(TokenCat.eof, lx.next().cat);
}

test "a hidden character is found in text and comments; a joiner between visible code points is not one" {
    const H = struct {
        fn at(src: []const u8) ?u32 {
            return if (hiddenIn(src, 0, 0, @intCast(src.len))) |h| h.pos else null;
        }
    };
    try std.testing.expectEqual(@as(?u32, null), H.at("plain ascii, and caf\u{e9}"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{200b}b"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{202e}b"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{ad}b"));
    // An emoji's ZWJ, variation selector, and tags are inside a char.
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{1f468}\u{200d}\u{1f469}"));
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{2764}\u{fe0f}"));
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{1f3f4}\u{e0067}\u{e0062}\u{e007f}"));
    // ZWNJ between letters, a ZWJ after a variation selector, and one
    // Mongolian free variation selector.
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{645}\u{6cc}\u{200c}\u{62e}"));
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{2764}\u{fe0f}\u{200d}\u{1f525}"));
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{1820}\u{180b}"));
    // A joiner with no char before it, or a ZWJ with none after it.
    try std.testing.expectEqual(@as(?u32, 0), H.at("\u{200d}a"));
    try std.testing.expectEqual(@as(?u32, 1), H.at(" \u{fe0f}"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{200d}"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{200d} b"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{200c} b"));
    // A second variation selector; tags anywhere but a flag's one run.
    try std.testing.expectEqual(@as(?u32, 6), H.at("\u{2764}\u{fe0f}\u{fe0f}"));
    try std.testing.expectEqual(@as(?u32, 1), H.at("a\u{e0069}\u{e0067}"));
    try std.testing.expectEqual(@as(?u32, 4), H.at("\u{1f3f4}\u{e0067}\u{e0062}"));
    try std.testing.expectEqual(@as(?u32, 4), H.at("\u{1f3f4}\u{e007f}"));
    try std.testing.expectEqual(@as(?u32, 16), H.at("\u{1f3f4}\u{e0067}\u{e0062}\u{e007f}\u{e0078}\u{e007f}"));
    try std.testing.expectEqual(@as(?u32, 4), H.at("\u{1f3f4}\u{e0047}\u{e007f}"));
    try std.testing.expectEqual(@as(?u32, 4), H.at("\u{1f3f4}\u{e0061}\u{e0062}\u{e0063}\u{e0064}\u{e0065}\u{e0066}\u{e0067}\u{e007f}"));
    try std.testing.expectEqual(@as(?u32, null), H.at("\u{1f3f4}\u{e0067}\u{e0062}\u{e0073}\u{e0063}\u{e0074}\u{e007f}"));
    // A space past ASCII shows, and a Prepended_Concatenation_Mark too.
    try std.testing.expectEqual(@as(?u32, null), H.at("a\u{a0}b\u{600}"));
    // Past 16 bytes of ASCII.
    try std.testing.expectEqual(@as(?u32, 20), H.at("0123456789abcdefghij\u{2060}"));
    // The next character hidden in some text: past visible ones and
    // blanks, at a joiner, at the end when there is none.
    try std.testing.expectEqual(@as(u32, 10), nextMark("a\u{2014}b\u{a0}c\u{e9}\u{fe0f}", 0));
    try std.testing.expectEqual(@as(u32, 5), nextMark("a\u{2014}b", 0));
}

test "a code point's hidden kind is its range's, by every shortcut" {
    var c: u21 = 0x80;
    while (c <= 0x10FFFF) : (c += 1) {
        const want: hidden_tables.Kind = for (hidden_tables.ranges) |r| {
            if (c >= r.first and c <= r.last) break r.kind;
        } else .visible;
        try std.testing.expectEqual(want, hidden_tables.kind(c));
    }
}

test "keywords are reserved; `new` only at statement start" {
    try testing.expectEqual(TokenCat.@"else", keyword("else").?);
    try testing.expect(keyword("fn") == null);
    for ([_][]const u8{ "try", "yield", "drop", "panic", "type", "error" }) |w| {
        try testing.expect(keyword(w) != null);
    }
    for ([_][]const u8{ "var", "trait", "impl", "where", "async", "await", "when", "const", "raw", "test", "zig", "pass" }) |w| {
        try testing.expect(keyword(w) == null);
    }
    // Every keyword category but the contextual ones is a lexer rule.
    for (@intFromEnum(TokenCat.true)..@intFromEnum(TokenCat.yield) + 1) |c| {
        const cat: TokenCat = @enumFromInt(c);
        if (cat == .obj or cat == .api or cat == .add or cat == .open or cat == .@"inline" or cat == .called or cat == .rarely) continue;
        if (cat == .pass or cat == .raw or cat == .@"test" or cat == .zig) continue;
        try testing.expectEqual(cat, keyword(@tagName(cat)).?);
        if (cat != .new) try expectCats(@tagName(cat), &.{cat});
    }
    try expectCats("open error E", &.{ .open, .@"error", .ident });
    try expectCats("pub open error E", &.{ .@"pub", .open, .@"error", .ident });
    try expectCats("open = 1", &.{ .ident, .assign, .integer });
    try expectCats("new x = 1", &.{ .new, .ident, .assign, .integer });
    try expectCats("p = Point.new(1)", &.{ .ident, .assign, .ident, .dot, .ident, .lparen, .integer, .rparen });
    try expectCats("O(new: 1)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
}

test "`raw` and `pass` are keywords only alone on a line, `test` only before a module-level test's name, and `zig` only after `extern` or before inline Zig" {
    try expectCats("raw\n  x = 1", &.{ .raw, .indent, .ident, .assign, .integer, .outdent });
    try expectCats("raw = 1", &.{ .ident, .assign, .integer });
    try expectCats("raw\n  .len", &.{ .ident, .dot, .ident });
    try expectCats("raw\nx = 1", &.{ .ident, .newline, .ident });
    try expectCats("pass if c else d", &.{ .ident, .ternary_if, .ident, .@"else", .ident });
    try expectCats("raw.len", &.{ .ident, .dot, .ident });
    try expectCats("pass", &.{.pass});
    try expectCats("pass(1)", &.{ .ident, .lparen, .integer, .rparen });
    try expectCats("pass if x", &.{ .pass, .post_if, .ident });
    try expectCats("test \"t\"\n  pass", &.{ .@"test", .string_dq, .indent, .pass, .outdent });
    try expectCats("test = 2", &.{ .ident, .assign, .integer });
    try expectCats("extern zig \"a.zig\"", &.{ .@"extern", .zig, .string_dq });
    try expectCats("zig = when + where", &.{ .ident, .assign, .ident, .plus, .ident });
    try parses("sub main()\n  raw = 1\n  test = raw\n  zig = test\n  pass = zig\n  when = pass\n  print(when)\n");
}

test "`obj` is a keyword only where a declaration starts; `struct` is a name" {
    try testing.expect(keyword("obj") == null and keyword("struct") == null);
    try expectCats("obj P", &.{ .obj, .ident });
    try expectCats("pub obj P[T] unique", &.{ .@"pub", .obj, .ident, .lbracket, .ident, .rbracket, .ident });
    try expectCats("obj = 5", &.{ .ident, .assign, .integer });
    try expectCats("obj.x = obj", &.{ .ident, .dot, .ident, .assign, .ident });
    try expectCats("f(obj: 1)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
    try expectCats("x = obj P", &.{ .ident, .assign, .ident, .ident });
    try expectCats("struct P", &.{ .ident, .ident });
    try parses("obj = 5\n");
    try parses("struct = 5\nobj = struct\n");
    try parses("fun f(obj: Int, struct: Int) -> Int\n  obj + struct\n");
    try parses("obj P\n  obj: Int\n  struct: Int\n");
}

test "`inline` and `called` are keywords only before a declaration's `fun` or `sub`, and `rarely` only alone on its line" {
    try testing.expect(keyword("inline") == null and keyword("called") == null and keyword("rarely") == null);
    try expectCats("inline fun f()", &.{ .@"inline", .fun, .ident, .lparen, .rparen });
    try expectCats("called fun f()", &.{ .called, .fun, .ident, .lparen, .rparen });
    try expectCats("called = 1", &.{ .ident, .assign, .integer });
    try expectCats("pub called sub s()", &.{ .@"pub", .called, .sub, .ident, .lparen, .rparen });
    try expectCats("rarely\nx", &.{ .rarely, .newline, .ident });
    try expectCats("rarely  # cold\nx", &.{.rarely});
    // Alone with no statement after it in its block, it is a value.
    try expectCats("rarely", &.{.ident});
    try expectCats("rarely fun f()", &.{ .ident, .fun, .ident, .lparen, .rparen });
    try expectCats("rarely = 2", &.{ .ident, .assign, .integer });
    try expectCats("inline = 5", &.{ .ident, .assign, .integer });
    try expectCats("x = rarely", &.{ .ident, .assign, .ident });
    try expectCats("f(inline: 1)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
    try expectCats("p.inline(rarely)", &.{ .ident, .dot, .ident, .lparen, .ident, .rparen });
    try parses("inline fun f() -> Int\n  1\n");
    try parses("obj P\n  inline: Int\n  rarely: Int\n  called sub m(?@)\n    pass\n  fun inline(?@) -> Int\n    @inline\n");
    try parses("fun f(inline: Int, rarely: Int) -> Int\n  inline + rarely\n");
    try parses("fun f(n: Int) -> Int\n  rarely\n  n\n");
}

test "a deeper line starting with `.` continues a complete statement" {
    // The chain joins the lines: no NEWLINE or INDENT between them.
    try expectCats("b = B()\n  .add(1)\n  .add(2)\nc = 3", &.{
        .ident, .assign, .ident, .lparen, .rparen, .dot, .ident, .lparen, .integer, .rparen,
        .dot,   .ident,  .lparen, .integer, .rparen, .newline, .ident, .assign, .integer,
    });
    // Blank and comment lines do not end it.
    try expectCats("b\n  .x\n\n  # c\n  .y", &.{ .ident, .dot, .ident, .dot, .ident });
    // A line at the statement's own indentation does not continue it.
    try expectCats("b\n.x", &.{ .ident, .newline, .dot, .ident });
    // `.5` is a number, not a member.
    try expectCats("b\n  .5", &.{ .ident, .indent, .real });
    // A line that opens a block is not continued: its block starts.
    try expectCats("match c\n  .red", &.{ .match, .ident, .indent, .dot, .ident });
    try expectCats("fun f() -> Int\n  .x", &.{ .fun, .ident, .lparen, .rparen, .arrow, .ident, .indent, .dot, .ident });
    try expectCats("obj P\n  x: Int\n    .y", &.{ .obj, .ident, .indent, .ident, .colon, .ident, .indent, .dot, .ident });
    // An arm's block below it: the block's first line is not a chain,
    // after the arm's `=>` or, should it be left out, after its pattern.
    try expectCats("match c\n  .red =>\n    .blue", &.{ .match, .ident, .indent, .dot, .ident, .fat_arrow, .indent, .dot, .ident });
    try expectCats("match c\n  .red\n    .blue => 1", &.{ .match, .ident, .indent, .dot, .ident, .indent, .dot, .ident, .fat_arrow, .integer });
}

/// The tree of `source`'s first declaration, past any `pub`.
fn firstDecl(p: *Parser) !Sexp {
    const decl = ir.Module.decls(try p.parseTree())[0];
    return if (decl.isKind(.@"pub")) ir.Pub.decl(decl) else decl;
}

/// Whether `source` declares a unique object first.
fn structUnique(source: []const u8) !bool {
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    return ir.get(try firstDecl(&p), .unique) != .nil;
}

/// The origins of `source`'s first declaration, a function: how many
/// names follow `from`, 0 for `from static`, null for none.
fn originCount(source: []const u8) !?usize {
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const origins = ir.get(try firstDecl(&p), .origins);
    return if (origins == .nil) null else origins.items().len;
}

test "`unique` is a keyword only after an obj header's name or type parameters" {
    try testing.expect(keyword("unique") == null);
    try expectCats("obj R unique", &.{ .obj, .ident, .ident });
    try testing.expect(try structUnique("obj R unique\n  x: Int\n"));
    try testing.expect(try structUnique("pub obj R unique # note\n  x: Int\n"));
    try testing.expect(try structUnique("obj R[T] unique\n  x: T\n"));
    try testing.expect(!try structUnique("obj R[unique]\n  x: Int\n"));
    try testing.expect(!try structUnique("obj unique\n  x: Int\n"));
    try testing.expect(!try structUnique("obj R\n  unique: Bool\n"));
    try testing.expectError(error.ParseError, parses("enum E unique\n  a\n"));
    try parses("unique = x.unique\n");
    try expectCats("f(unique: 1)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
}

/// Whether `source` declares an `exact` object first.
fn structExact(source: []const u8) !bool {
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    return ir.get(try firstDecl(&p), .exact) != .nil;
}

test "`exact` is a keyword only after an obj header's name" {
    try testing.expect(keyword("exact") == null);
    try expectCats("obj R exact", &.{ .obj, .ident, .ident });
    try testing.expect(try structExact("obj R exact\n  x: U32\n"));
    try testing.expect(try structExact("pub obj R exact # note\n  x: U32\n"));
    try testing.expect(try structExact("obj R exact: Eq\n  x: U32\n"));
    try testing.expect(!try structExact("obj exact\n  x: Int\n"));
    try testing.expect(!try structExact("obj R\n  exact: Bool\n"));
    try testing.expectError(error.ParseError, parses("enum E exact\n  a\n"));
    try parses("exact = x.exact\n");
    try expectCats("f(exact: 1)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
}

test "`from` and `static` are keywords only after a function's result type" {
    try testing.expect(keyword("from") == null and keyword("static") == null);
    try testing.expectEqual(@as(?usize, 1), try originCount("fun f(a: ?T) -> ?T from a\n  a\n"));
    try testing.expectEqual(@as(?usize, 0), try originCount("pub fun f() -> ?String from static\n  s\n"));
    try testing.expectEqual(@as(?usize, 2), try originCount("fun f() -> T? from a, b\n  a\n"));
    try testing.expectEqual(@as(?usize, 1), try originCount("extern fun f(s: ?String) -> ?String from s\n"));
    try testing.expectEqual(@as(?usize, null), try originCount("fun span(from: Int) -> Int\n  from\n"));
    try testing.expectEqual(@as(?usize, null), try originCount("fun f() -> Int\n  from\n"));
    try testing.expectEqual(@as(?usize, null), try originCount("fun f(g: fun(Int) -> Int, from: Int) -> Int\n  from\n"));
    try parses("from = static\n");
    try parses("f = |x: Int| x\nfrom = 1\n");
}

/// The `keeps` list of `source`'s first declaration, a function: how
/// many names it lists, null for none.
fn keepsCount(source: []const u8) !?usize {
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const keeps = ir.get(try firstDecl(&p), .keeps);
    return if (keeps == .nil) null else keeps.items().len;
}

test "`keeps` is a keyword only at the end of a function's header" {
    try testing.expectEqual(@as(?usize, 1), try keepsCount("sub f(!@, s: ?String) keeps s\n  pass\n"));
    try testing.expectEqual(@as(?usize, 2), try keepsCount("fun f(o: !T, s: ?T) -> ?T from s keeps s, o\n  s\n"));
    try testing.expectEqual(@as(?usize, 1), try keepsCount("fun f(o: !T, s: ?T) -> Int keeps s\n  1\n"));
    try testing.expectEqual(@as(?usize, 1), try keepsCount("sub f(o: !T, s: ?T)! keeps s\n  pass\n"));
    try testing.expectEqual(@as(?usize, 1), try keepsCount("extern sub f(o: !T, s: ?T) keeps s\n"));
    try testing.expectEqual(@as(?usize, null), try keepsCount("fun keeps(keeps: Int) -> Int\n  keeps\n"));
    try testing.expectEqual(@as(?usize, null), try keepsCount("sub f(g: sub(Int), keeps: Int)\n  g(keeps)\n"));
    try parses("keeps = 1\nf(keeps: keeps)\n");
}

test "a prefix sigil touches its operand; after a value it is infix or a suffix" {
    for ([_][]const u8{ "a < b", "a<b", "a <b", "a< b" }) |src| try expectCats(src, &.{ .ident, .lt, .ident });
    for ([_][]const u8{ "a - 1", "a-1", "a -1" }) |src| try expectCats(src, &.{ .ident, .minus, .integer });
    try expectCats("x = <y", &.{ .ident, .assign, .lt, .ident });
    try expectCats("x = < y", &.{ .ident, .assign, .err });
    try expectCats("x = * y", &.{ .ident, .assign, .err });
    try expectCats("f(! x)", &.{ .ident, .lparen, .err });
    try expectCats("T? x! T ? x !", &.{ .ident, .question, .ident, .not_sym, .ident, .question, .ident, .not_sym });
    try expectCats("a | b | c", &.{ .ident, .bar, .ident, .bar, .ident });
    try expectCats("f = |a, +b| a", &.{ .ident, .assign, .bar_capture, .ident, .comma, .plus, .ident, .bar_capture, .ident });
    try expectCats("f = | +b , a | a", &.{ .ident, .assign, .bar_capture, .plus, .ident, .comma, .ident, .bar_capture, .ident });
}

test "`=!` is no longer Rig: an error, or where it binds and fixes are recorded `=`" {
    const cases = [_]struct { []const u8, Lexer.LexError }{
        .{ "x =! y", .fixed_bind },            .{ "x =!\ty", .fixed_bind },        .{ "new x =! y", .fixed_bind },
        .{ "x: Int =! 1", .fixed_bind },       .{ "q, r =! f()", .fixed_bind },     .{ "x =! !y", .fixed_bind },
        .{ "x =!y", .fixed_touch },            .{ "x=!y", .fixed_touch },           .{ "x =!(y)", .fixed_touch },
        .{ "x =!=y", .fixed_other },           .{ "x =!= y", .fixed_other },        .{ "x =!1", .fixed_other },
        .{ "x =!", .fixed_other },             .{ "x =!\n", .fixed_other },         .{ "x =!# c", .fixed_other },
        .{ "x =!\\\n  1", .fixed_other },     .{ "x=! 3", .fixed_other },          .{ "if x =! y", .fixed_other },
        .{ "while x =! 3", .fixed_other },     .{ "print(x =! 2)", .fixed_other },  .{ "return x =! 2", .fixed_other },
    };
    for (cases) |c| {
        var lx = Lexer.init(c[0]);
        while (true) {
            const t = lx.next();
            if (t.cat == .err or t.cat == .eof) break;
        }
        testing.expectEqual(c[1], lx.err) catch |e| {
            std.debug.print("source: {s}\n", .{c[0]});
            return e;
        };
    }
    try expectCats("x = !y", &.{ .ident, .assign, .not_sym, .ident });
    try expectCats("x != y", &.{ .ident, .ne, .ident });
    var fixes: Lexer.Fixes = .{};
    var lx = Lexer.init("x =! y");
    lx.fixes = &fixes;
    try testing.expectEqual(TokenCat.ident, lx.next().cat);
    try testing.expectEqual(TokenCat.assign, lx.next().cat);
    try testing.expectEqual(Lexer.LexError.fixed_bind, fixes.items()[0].err);
}

/// The spacing kinds the lexer records for `source`, in order.
fn expectLayout(source: []const u8, expected: []const Lexer.Layout.Kind) !void {
    var lx = Lexer.init(source);
    while (true) {
        const t = lx.next();
        if (t.cat == .eof or t.cat == .err) break;
    }
    const got = lx.layouts[0..lx.layout_count];
    testing.expectEqual(expected.len, got.len) catch |e| {
        std.debug.print("source: {s}\n", .{source});
        return e;
    };
    for (expected, got) |want, sp| try testing.expectEqual(want, sp.kind);
}

test "spacing: an infix operator is balanced; a postfix, a member, and an open range touch" {
    for ([_][]const u8{ "a < b", "a<b", "a - 1", "a-1", "x = -1", "x=1", "a ?? b", "0..n", "0 .. n", "f()!", "x?", "w.get()", "c = .red", "xs[..2]", "xs[a..]", "a < -b", "a<-b", "f(\n  a\n  .b())", "[]?T", "[2]*T", "break $a !n", "break $a (n)", "f = |a| a + 1", "while i < n : i += 1" }) |src| {
        try expectLayout(src, &.{});
    }
    try expectLayout("a <b", &.{.infix_before});
    try expectLayout("a< b", &.{.infix_after});
    try expectLayout("x =1", &.{.infix_before});
    try expectLayout("f() !", &.{.postfix});
    try expectLayout("[] ?T", &.{.postfix});
    try expectLayout("w . get()", &.{.member});
    try expectLayout("w .get()", &.{.member});
    try expectLayout("c = . red", &.{.enum_dot});
    try expectLayout("xs[.. 2]", &.{.range_end});
    try expectLayout("xs[a ..]", &.{.range_end});
    try expectLayout("0 ..n", &.{.infix_before});
    // Inside brackets a line break is whitespace, so a line starting
    // `-1` after a value is a subtraction with one side spaced.
    try expectLayout("f(a\n  -1)", &.{.infix_before});
    try expectLayout("a -1 + b *c", &.{ .infix_before, .infix_before });
}

test "`name:` is a keyword argument inside ( ), a name inside [ ]" {
    try expectCats("fun f[n: Int](x: Int)", &.{ .fun, .ident, .lbracket, .ident, .colon, .ident, .rbracket, .lparen, .kwarg_name, .colon, .ident, .rparen });
    try expectCats("pre = 1", &.{ .ident, .assign, .integer });
}

test "a statement label ends no operand" {
    try expectCats("$a: if x", &.{ .label, .ident, .label_colon, .@"if", .ident });
    try expectCats("$a: -x", &.{ .label, .ident, .label_colon, .minus, .ident });
    try expectCats("$a: (x)", &.{ .label, .ident, .label_colon, .lparen, .ident, .rparen });
    try expectCats("$a: $b: for x in y", &.{ .label, .ident, .label_colon, .label, .ident, .label_colon, .@"for", .ident, .in, .ident });
    try expectCats("$a:\n  x", &.{ .label, .ident, .label_colon, .indent, .ident, .outdent });
}

test "a `,` after `as name` outside brackets joins the names `as` binds" {
    try expectCats("if f() as a, b", &.{ .@"if", .ident, .lparen, .rparen, .as, .ident, .as_comma, .ident });
    try expectCats("while g() as a, b, c", &.{ .@"while", .ident, .lparen, .rparen, .as, .ident, .as_comma, .ident, .as_comma, .ident });
    try expectCats("f(x as a, b)", &.{ .ident, .lparen, .ident, .as, .ident, .comma, .ident, .rparen });
    try expectCats("q, r = f()", &.{ .ident, .comma, .ident, .assign, .ident, .lparen, .rparen });
}

test "`$name(` with the `(` touching is a builtin; `$name` alone is a label" {
    try expectCats("$size(T)", &.{ .dollar, .ident, .lparen, .ident, .rparen });
    try expectCats("$type(x)", &.{ .dollar, .ident, .lparen, .ident, .rparen });
    try expectCats("x = $size(T)", &.{ .ident, .assign, .dollar, .ident, .lparen, .ident, .rparen });
    try expectCats("break $size(T)", &.{ .@"break", .dollar, .ident, .lparen, .ident, .rparen });
    try expectCats("$size", &.{.err});
    try expectCats("$ size(T)", &.{.err});
    try expectCats("$size (T)", &.{.err});
    try expectCats("break $a", &.{ .@"break", .label, .ident });
    try expectCats("break $a (x)", &.{ .@"break", .label, .ident, .lparen, .ident, .rparen });
    try expectCats("break $a x if c", &.{ .@"break", .label, .ident, .ident, .post_if, .ident });
    try expectCats("continue $a if c", &.{ .@"continue", .label, .ident, .post_if, .ident });
    try expectCats("break $a -1", &.{ .@"break", .label, .ident, .minus, .integer });
    try expectCats("break $a-1", &.{ .@"break", .label, .ident, .err });
    try expectCats("break $a.red", &.{ .@"break", .label, .ident, .err });
    try expectCats("break $a - 1", &.{ .@"break", .label, .ident, .err });
    try expectCats("break $a |x| x", &.{ .@"break", .label, .ident, .bar_capture, .ident, .bar_capture, .ident });
    try expectCats("break $a, 1", &.{ .@"break", .label, .ident, .comma, .integer });
    try expectCats("break $for", &.{ .@"break", .err });
    try expectCats("$a for x in y", &.{.err});
    try expectCats("$a : for x in y", &.{.err});
    try expectCats("$ a: for x in y", &.{.err});
    try expectCats("$for: for x in y", &.{.err});
    try expectCats("x => $a: for y in z", &.{ .ident, .fat_arrow, .err });
    try expectCats("defer $a: for y in z", &.{ .@"defer", .err });
    try expectCats("x = $a", &.{ .ident, .assign, .err });
    try expectCats("f($a)", &.{ .ident, .lparen, .err });
}

test "`@` is self, and `@name` its member" {
    try expectCats("@", &.{.ident});
    try expectCats("x = @a", &.{ .ident, .assign, .ident, .dot, .ident });
    try expectCats("f(!@)", &.{ .ident, .lparen, .not_sym, .ident, .rparen });
    try expectCats("@type.x", &.{ .ident, .dot, .ident, .dot, .ident });
    try expectCats("@a[0] += 1", &.{ .ident, .dot, .ident, .lbracket, .integer, .rbracket, .plus_assign, .integer });
    try expectCats("!@a.push(1)", &.{ .not_sym, .ident, .dot, .ident, .dot, .ident, .lparen, .integer, .rparen });
    try expectCats("@[0]", &.{ .ident, .lbracket, .integer, .rbracket });
    try expectCats("@.a", &.{.err});
    try expectCats("g = |?@| 1", &.{ .ident, .assign, .bar_capture, .question, .ident, .bar_capture, .integer });
}

test "a `:` touching a name where an operand starts is a symbol" {
    try expectCats("x = :a", &.{ .ident, .assign, .symbol_colon, .ident });
    try expectCats("x = :if", &.{ .ident, .assign, .symbol_colon, .ident });
    try expectCats(":a => 1", &.{ .symbol_colon, .ident, .fat_arrow, .integer });
    try expectCats("break :a", &.{ .@"break", .symbol_colon, .ident });
    try expectCats("x = a ?? break :b", &.{ .ident, .assign, .ident, .nullish_jump, .@"break", .symbol_colon, .ident });
    try expectCats("f(a: :b)", &.{ .ident, .lparen, .kwarg_name, .colon, .symbol_colon, .ident, .rparen });
    try expectCats("f(c or :a)", &.{ .ident, .lparen, .ident, .@"or", .symbol_colon, .ident, .rparen });
    try expectCats("f(not :a)", &.{ .ident, .lparen, .not, .symbol_colon, .ident, .rparen });
    try expectCats("f(not: 1)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
    try expectCats("K(break : 3)", &.{ .ident, .lparen, .kwarg_name, .colon, .integer, .rparen });
    try expectCats("f(x if c else :b)", &.{ .ident, .lparen, .ident, .ternary_if, .ident, .@"else", .symbol_colon, .ident, .rparen });
    try expectCats("[:a, :b]", &.{ .lbracket, .symbol_colon, .ident, .comma, .symbol_colon, .ident, .rbracket });
    try expectCats("while s != :done : s = t", &.{ .@"while", .ident, .ne, .symbol_colon, .ident, .step_colon, .ident, .assign, .ident });
    try expectCats("y = : a", &.{ .ident, .assign, .err });
    try expectCats("y = :1", &.{ .ident, .assign, .err });
}

test "a symbol's name runs on over `-` and `.` before a name character" {
    try expectText("x = :content-type", 3, "content-type");
    try expectText("x = :utf-8", 3, "utf-8");
    try expectText("x = :a.b-c", 3, "a.b-c");
    try expectText("x = :width.text", 3, "width.text");
    try expectCats("x = :a..b", &.{ .ident, .assign, .symbol_colon, .ident, .dotdot, .ident });
    try expectCats("x = :a - b", &.{ .ident, .assign, .symbol_colon, .ident, .minus, .ident });
}

test "a `while` header's first `:` starts its step, and a jump there may name a label" {
    try expectCats("while x : y", &.{ .@"while", .ident, .step_colon, .ident });
    try expectCats("while f(a: 1) : y", &.{ .@"while", .ident, .lparen, .kwarg_name, .colon, .integer, .rparen, .step_colon, .ident });
    try expectCats("while a ?? break : y", &.{ .@"while", .ident, .nullish_jump, .@"break", .step_colon, .ident });
    try expectCats("while a ?? break $b : y", &.{ .@"while", .ident, .nullish_jump, .@"break", .label, .ident, .step_colon, .ident });
    try expectCats("while x : y = a ?? break $b", &.{ .@"while", .ident, .step_colon, .ident, .assign, .ident, .nullish_jump, .@"break", .label, .ident });
    try expectCats("x = a ?? break $b", &.{ .ident, .assign, .ident, .nullish_jump, .@"break", .label, .ident });
}

test "minus: infix or negation, never a drop" {
    try expectCats("a - b", &.{ .ident, .minus, .ident });
    try expectCats("-x", &.{ .minus, .ident });
    try expectCats("- x", &.{.err});
    try expectCats("-x + 1", &.{ .minus, .ident, .plus, .integer });
    try expectCats("y = -x", &.{ .ident, .assign, .minus, .ident });
    try expectCats("defer -x", &.{ .@"defer", .minus, .ident });
}

test "if: block, guard, ternary" {
    try expectCats("if c", &.{ .@"if", .ident });
    try expectCats("return if c", &.{ .@"return", .post_if, .ident });
    try expectCats("return x if c", &.{ .@"return", .ident, .post_if, .ident });
    try expectCats("x = a if c else b", &.{ .ident, .assign, .ident, .ternary_if, .ident, .@"else", .ident });
    try expectCats("x = a if f() as a, b else 0", &.{ .ident, .assign, .ident, .ternary_if, .ident, .lparen, .rparen, .as, .ident, .as_comma, .ident, .@"else", .integer });
    try expectCats("f(a if c, b)", &.{ .ident, .lparen, .ident, .post_if, .ident, .comma, .ident, .rparen });
    try expectCats("[a if g() as a, b if c else 0]", &.{ .lbracket, .ident, .post_if, .ident, .lparen, .rparen, .as, .ident, .comma, .ident, .ternary_if, .ident, .@"else", .integer, .rbracket });
    try expectCats("f(a if g() as a, b else 0, c)", &.{ .ident, .lparen, .ident, .ternary_if, .ident, .lparen, .rparen, .as, .ident, .as_comma, .ident, .@"else", .integer, .comma, .ident, .rparen });
    try expectCats("f(a if c else b)", &.{ .ident, .lparen, .ident, .ternary_if, .ident, .@"else", .ident, .rparen });
}

test "layout: indentation, joined lines, tabs" {
    try expectCats("a\n  b\nc", &.{ .ident, .indent, .ident, .outdent, .newline, .ident, .eof });
    try expectCats("f(1,\n  2)\nx", &.{ .ident, .lparen, .integer, .comma, .integer, .rparen, .newline, .ident });
    try expectCats("a\n\tb", &.{ .ident, .err });
    try expectCats("a\n    b\n  c", &.{ .ident, .indent, .ident, .err });
}

test "closure bar lists: typed parameters, empty bars, owned star" {
    try expectCats("f = |+v, a: Int| a", &.{ .ident, .assign, .bar_capture, .plus, .ident, .comma, .ident, .colon, .ident, .bar_capture, .ident });
    try expectCats("f = |s: ?{A + B}| s", &.{ .ident, .assign, .bar_capture, .ident, .colon, .question, .lbrace, .ident, .plus, .ident, .rbrace, .bar_capture, .ident });
    try expectCats("f = |?v, !w, a| a", &.{ .ident, .assign, .bar_capture, .question, .ident, .comma, .not_sym, .ident, .comma, .ident, .bar_capture, .ident });
    try expectCats("g = || 1", &.{ .ident, .assign, .bar_empty, .integer });
    try expectCats("h = *|a| a", &.{ .ident, .assign, .star, .bar_capture, .ident, .bar_capture, .ident });
    try expectCats("x = a | b", &.{ .ident, .assign, .ident, .bar, .ident });
    try expectCats("x = a * b", &.{ .ident, .assign, .ident, .star, .ident });
    try expectCats("x = a || b", &.{ .ident, .assign, .ident, .err });
}

/// `n` copies of `c`, for building long test strings.
fn chars(comptime c: u8, comptime n: usize) *const [n]u8 {
    const s: [n]u8 = @splat(c);
    return &s;
}

test "tokens over 65534 bytes keep their category and their end" {
    try expectCats("#" ++ chars('c', 70000) ++ "\nx", &.{ .ident, .eof });
    try expectCats("x = 1 # " ++ chars('c', 70000) ++ "\ny", &.{ .ident, .assign, .integer, .newline, .ident, .eof });
    const source = "x = \"" ++ chars('y', 70000) ++ "\" + " ++ chars('z', 65535) ++ "\n";
    var lx = Lexer.init(source);
    _ = lx.next();
    _ = lx.next();
    const str = lx.next();
    try testing.expectEqual(TokenCat.string_dq, str.cat);
    try testing.expectEqual(@as(u32, 4 + 70002), endOf(&lx.base, str));
    try testing.expectEqual(@as(u32, 4 + 70002), lx.prev_end);
    try testing.expectEqual(TokenCat.plus, lx.next().cat);
    const name = lx.next();
    try testing.expectEqual(TokenCat.ident, name.cat);
    try testing.expectEqual(@as(u32, source.len - 1), endOf(&lx.base, name));
    try testing.expectEqual(@as(?TokenCat, null), keyword(chars('a', 70000)));
}

test "leafEnd and leafText: a long leaf's whole text, as the parser kept it" {
    const source = "sub main()\n  s = '" ++ chars('q', 65533) ++ "'\n  print(s)\n";
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const tree = try p.parseProgram();
    _ = tree;
    try testing.expectEqual(@as(usize, 1), p.base.longTokenEnds.items.len);
    const kept = p.base.longTokenEnds.items[0];
    const leaf: parser.Src = .{ .pos = kept.pos, .len = std.math.maxInt(u16), .id = 0 };
    try testing.expectEqual(kept.end, leafEnd(source, leaf));
    try testing.expectEqual(@as(usize, 65535), leafText(source, leaf).len);
    try testing.expectEqualStrings(p.base.leafText(.{ .src = leaf }), leafText(source, leaf));
}

test "hidden leaves take the positions past the source's end, up to `last_hidden_pos`" {
    const source = "sub main()\n  print(1)\n";
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const first = try p.hiddenPos(3);
    try testing.expectEqual(@as(u32, source.len + 1), first);
    try testing.expectEqual(parser.Span{ .start = 3, .end = 3 }, p.span(p.hiddenLeaf(first, .discard)));
    // As many as fit past a source of the most bytes a module holds;
    // the last ends with no overflow, and one more is out of room.
    p.padded = last_hidden_pos - 1 - source.len;
    const last = try p.hiddenPos(5);
    try testing.expectEqual(last_hidden_pos, last);
    try testing.expectEqual(last_hidden_pos + 1, leafEnd(source, p.hiddenLeaf(last, .discard).src));
    try testing.expectError(error.OutOfMemory, p.hiddenPos(5));
}

test "leafSpan: from the first leaf to the end of the last" {
    var inner = [_]Sexp{ .{ .tag = .@"+" }, .{ .src = .{ .pos = 4, .len = 1, .id = 0 } }, .{ .src = .{ .pos = 8, .len = 2, .id = 0 } } };
    const s = leafSpan("0123456789", Sexp.listOf(&inner));
    try testing.expectEqual(@as(u32, 4), s.start);
    try testing.expectEqual(@as(u32, 10), s.end);
}

test "layout: a closure body inside brackets is laid out in blocks" {
    try expectCats("f(*|x|\n  g(x)\n  h)\ny", &.{
        .ident,  .lparen,  .star,   .bar_capture, .ident,  .bar_capture,
        .indent, .ident,   .lparen, .ident,       .rparen, .newline,
        .ident,  .outdent, .rparen, .newline,     .ident,
    });
    // Coming back to the closure's line ends the body.
    try expectCats("f(||\n  g\n, 1)", &.{ .ident, .lparen, .bar_empty, .indent, .ident, .outdent, .comma, .integer, .rparen });
    // The bracket around the body goes on a line of its own, at the
    // indentation of the line that opened it.
    try expectLayout("f(*|x|\n  g(x)\n  h\n)\ny", &.{});
    try expectLayout("  r = (|+n|\n    n\n  )()", &.{});
    try expectLayout("f(*|x|\n  g(x)\n  h)\ny", &.{.closure_hanging});
    try expectLayout("f(||\n  g\n, 1)", &.{.closure_close});
    try expectLayout("f(||\n  g\n  )", &.{.closure_indent});
}

test "writeZigIdent escapes Zig keywords and emitter names" {
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    for ([_][]const u8{ "var", "u8", "rig", "count", "_", "debug", "std_options_cwd", "__rig_x" }) |n| {
        try writeZigIdent(&w, n, .rig);
        try w.writeAll(" ");
    }
    try writeZigIdent(&w, "panic", .exact);
    try testing.expectEqualStrings("@\"var\" @\"u8\" @\"rig'\" count @\"_\" @\"debug'\" @\"std_options_cwd'\" @\"__rig_x'\" panic", w.buffered());
}

test "a condition's guard parts: each part a binding condition joins, or the whole condition" {
    const source =
        \\while a as x and x > 0 and b as y: i += 1
        \\  pass
        \\while i < n and s[i] > 0
        \\  pass
        \\if a as x and (p and q)
        \\  pass
        \\
    ;
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const tree = try p.parseProgram();
    const Parts = struct {
        texts: [4][]const u8 = undefined,
        n: usize = 0,
        parser: *const Parser,
        fn part(self: *@This(), e: Sexp) !void {
            const sp = self.parser.span(e);
            self.texts[self.n] = self.parser.base.source[sp.start..sp.end];
            self.n += 1;
        }
    };
    const decls = ir.Module.decls(tree);
    const want = [_][]const []const u8{
        &.{ "a as x", "x > 0", "b as y" },
        &.{"i < n and s[i] > 0"},
        &.{ "a as x", "p and q" },
    };
    for (decls, want) |d, w| {
        const cond = if (d.isKind(.@"while")) ir.While.cond(d) else ir.If.cond(d);
        var parts: Parts = .{ .parser = &p };
        try eachGuardPart(cond, &parts);
        try testing.expectEqual(w.len, parts.n);
        for (w, parts.texts[0..parts.n]) |a, b| try testing.expectEqualStrings(a, std.mem.trim(u8, b, " "));
    }
}

test "a body's exits are `return`, `!`, and `?`; the jumps are `break` and `continue`" {
    const source =
        \\fun f(o: Int?, r: Int!) -> Int?
        \\  for i in 0..3
        \\    break if i == 1
        \\    continue
        \\  x = o?
        \\  y = r!
        \\  return x + y
        \\
    ;
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const tree = try p.parseProgram();
    const Count = struct {
        exits: usize = 0,
        jumps: usize = 0,
        fn walk(self: *@This(), e: Sexp) void {
            if (leavesBody(e)) self.exits += 1;
            if (isJump(e)) self.jumps += 1;
            std.debug.assert(!(leavesBody(e) and isJump(e)));
            if (e == .list) for (e.items()) |c| self.walk(c);
        }
    };
    var c: Count = .{};
    c.walk(tree);
    try testing.expectEqual(3, c.exits);
    try testing.expectEqual(2, c.jumps);
}

test "parser: for-source sigil moves into the mode slot" {
    var p = Parser.init(testing.allocator, "for x in ?xs\n  print(x)\n");
    defer p.deinit();
    const tree = try p.parseProgram();
    const loop = ir.Module.decls(tree)[0];
    try testing.expectEqual(Tag.read, ir.For.mode(loop).tag);
    try testing.expectEqualStrings("xs", ir.For.source(loop).getText(p.base.source));
}

test "parser: a self sigil moves onto the place before the method" {
    const source = "!x.v[0].push(1)\n(!v).push(2)\n!(v.pop())\n!f(x).g()\n?p.m()\n?(p.m())\n?f(x).g()\n!(+s).g()\n!a.b(x)(y).g()\n";
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const tree = try p.parseProgram();
    const stmts = ir.Module.decls(tree);
    // (call (member (write (index (member x v) 0)) push) 1)
    const recv = ir.Member.object(ir.Call.callee(stmts[0]));
    try testing.expect(recv.isKind(.write) and p.marked(.self_sigil, recv));
    const s = p.span(recv);
    try testing.expectEqualStrings("!x.v[0]", source[s.start..s.end]);
    try testing.expect(ir.Write.operand(recv).isKind(.index));
    // Parentheses keep their meaning, and are not a self sigil.
    const long = ir.Member.object(ir.Call.callee(stmts[1]));
    try testing.expect(long.isKind(.write) and !p.marked(.self_sigil, long));
    try testing.expect(stmts[2].isKind(.write));
    // `!` makes a write view of any value: a called head is self.
    const made = ir.Member.object(ir.Call.callee(stmts[3]));
    try testing.expect(made.isKind(.write) and p.marked(.self_sigil, made));
    try testing.expect(ir.Write.operand(made).isKind(.call));
    // `?` reaches self too, and views a parenthesized call.
    const read = ir.Member.object(ir.Call.callee(stmts[4]));
    try testing.expect(read.isKind(.read) and p.marked(.self_sigil, read));
    try testing.expect(stmts[5].isKind(.read));
    // A `?` before a called head views the result.
    try testing.expect(stmts[6].isKind(.read));
    // A parenthesized self is given a write view by `!`.
    const paren = ir.Member.object(ir.Call.callee(stmts[7]));
    try testing.expect(paren.isKind(.write) and p.marked(.self_sigil, paren));
    try testing.expect(ir.Write.operand(paren).isKind(.clone));
    // A call of a call's value: the first method call's self, `a`.
    var head = stmts[8];
    while (!head.isKind(.write)) head = if (head.isKind(.call)) ir.Call.callee(head) else ir.get(head, .object);
    try testing.expect(p.marked(.self_sigil, head) and ir.Write.operand(head) == .src);
}

/// Each leaf of `node` in `seen`, by leaf id: a leaf with none, or one
/// whose id another leaf holds, fails.
fn expectOwnLeafIds(seen: *std.AutoHashMapUnmanaged(parser.LeafId, parser.Src), node: Sexp) !void {
    switch (node) {
        .src => |leaf| {
            try testing.expect(leaf.leaf != 0);
            const got = try seen.getOrPut(testing.allocator, leaf.leaf);
            if (got.found_existing) try testing.expect(got.value_ptr.pos == leaf.pos and got.value_ptr.len == leaf.len and got.value_ptr.id == leaf.id);
            got.value_ptr.* = leaf;
        },
        .list => for (node.items()) |child| try expectOwnLeafIds(seen, child),
        else => {},
    }
}

test "parser: every leaf the wrapper makes has a leaf id no other leaf holds" {
    // A bare `for`'s `_`, `loop`'s `true`, a chain's hidden names, a
    // byte literal, a captured path, and a closure padded to its type.
    const source =
        \\sub main()
        \\  xs = [1, 2]
        \\  for xs
        \\    print(1)
        \\  loop
        \\    break
        \\  print(xs.map(|x| x + 1).count())
        \\  b: U8 = "a"
        \\  p = P(a: 1)
        \\  g = |?p.a| p.a
        \\  f = |a| a
        \\
    ;
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const tree = try p.parseProgram();
    const body = ir.Sub.body(ir.Module.decls(tree)[0]).items();
    const lambda = ir.Set.value(body[body.len - 1]);
    try p.padLambda(lambda, 3);
    try testing.expectEqual(@as(usize, 3), ir.Lambda.params(lambda).items().len);
    var seen: std.AutoHashMapUnmanaged(parser.LeafId, parser.Src) = .empty;
    defer seen.deinit(testing.allocator);
    try expectOwnLeafIds(&seen, tree);
    var it = seen.keyIterator();
    while (it.next()) |id| try testing.expect(id.* <= p.base.leafCount());
}

test "parser: bar lists split into captures and parameters, all with node ids" {
    const source = "f = |+c, a| a + c\n";
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    const raw = try p.parseTree();
    const tree = try p.rewrite(raw);
    const set = ir.Module.decls(tree)[0];
    try testing.expectEqual(ir.Module.decls(raw)[0].list.id, set.list.id);
    const lambda = ir.Set.value(set);
    const captures = ir.Lambda.captures(lambda);
    try testing.expect(captures.isKind(.captures));
    try testing.expectEqual(@as(usize, 1), ir.Lambda.params(lambda).items().len);
    const s = p.span(lambda);
    try testing.expectEqualStrings("|+c, a| a + c", source[s.start..s.end]);
    // The wrapper's `captures` node gets its own id, spanning its entries.
    try testing.expect(captures.list.id != 0);
    const cs = p.span(captures);
    try testing.expectEqualStrings("+c", source[cs.start..cs.end]);
}

fn parses(source: []const u8) !void {
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    _ = try p.parseProgram();
}

test "parser: every form parses" {
    try parses(
        \\use m
        \\
        \\type Id = U64
        \\
        \\obj Wrap[T]
        \\  value: T
        \\
        \\  fun get(?@) -> T
        \\    @value
        \\
        \\enum Shape
        \\  circle(radius: Int)
        \\  empty()
        \\  dot
        \\
        \\enum Code
        \\  ok = 200
        \\
        \\error Net
        \\  timeout
        \\
        \\obj P
        \\  n: Int
        \\
        \\  drop(!@)
        \\    print(@n)
        \\
        \\obj Random unique
        \\  seed: Int
        \\
        \\pub obj Ring[T] unique
        \\  item: T
        \\
        \\extern fun abs(n: Int) -> Int
        \\extern fun tick(n: Int)
        \\extern sub halt()
        \\extern count: Int
        \\
        \\pub fun f[c: Int](a: Int, b: Int = 2) -> Int!
        \\  a
        \\
        \\test "t"
        \\  print(1)
        \\
        \\sub main()
        \\  x = 1
        \\  y: [2]Int = [1, 2]
        \\  y2 = y
        \\  new x = x + 1
        \\  new x: Int = x + 1
        \\  new y2: [2]Int = y
        \\  x += 1
        \\  x <<= 2
        \\  z = <w
        \\  <z
        \\  if x > 1
        \\    print(x, y)
        \\  else if not (x < 0 and true)
        \\    return
        \\  if m as v
        \\    print(v)
        \\  $outer: while x < 3 : x += 1
        \\    break $outer
        \\  $done:
        \\    break $done if x > 2
        \\    x += 1
        \\  while m as v
        \\    continue
        \\  loop
        \\    break
        \\  for i, a in ?xs
        \\    print(a[i])
        \\  match s
        \\    .circle(r) => print(r)
        \\    1..3 => print(-1)
        \\    _ =>
        \\      print(2)
        \\  g = |+c, <d, ~e, k: Int, j| c + k
        \\  h = *|+c| c.set($size(Int))
        \\  i = || print(1)
        \\  v = f(1, b: 3) catch 0
        \\  u = f(1)!
        \\  t = f(1) catch |err| 0
        \\  q = a ?? b
        \\  o = 1 if c else 2
        \\  defer print(1)
        \\  raw
        \\    print($intCast(x))
        \\  print(+a, <b, ?c, !d, *e, ~f, v.w[0])
        \\  n: fun() -> Int = f
        \\  n2: *sub(Int, ?Wrap[Int]) = h
        \\  n3: sub() = i
        \\  o2: *Wrap[Int]? = none
        \\  p2 = Pair[Int, ?String].make(f[3](1), v[0])
        \\  o3: []~Int = o
        \\  return x
        \\
    );
}

test "parser: a definition writes its parameter list, even when empty" {
    const cases = [_][2][]const u8{
        .{ "sub main\n  pass\n", "write `sub main()`: a function's parameter list is always written, even when empty" },
        .{ "fun answer -> Int  # the answer\n  42\n", "write `fun answer() -> Int`" },
        .{ "fun first[T, n: Int] -> T?\n  none\n", "write `fun first[T, n: Int]() -> T?`" },
        .{ "sub save!\n  pass\n", "write `sub save()!`" },
        .{ "obj S\n  n: Int\n\n  pub fun get -> Int\n    1\n", "write `fun get() -> Int`" },
        .{ "extern fun now -> Int\n", "write `extern fun now() -> Int`" },
        .{ "extern sub halt\n", "write `extern sub halt()`" },
        .{ "extern zig \"z.zig\"\n  pub fun one -> Int\n", "write `fun one() -> Int`" },
    };
    for (cases) |c| {
        var p = Parser.init(testing.allocator, c[0]);
        defer p.deinit();
        try testing.expectError(error.ParseError, p.parseProgram());
        const d = p.diagnostic();
        testing.expect(std.mem.startsWith(u8, d.message, c[1])) catch |e| {
            std.debug.print("source: {s}\n  got: {s}\n", .{ c[0], d.message });
            return e;
        };
    }
}

test "a keyword after `$` names a builtin" {
    try expectCats("$type(x)", &.{ .dollar, .ident, .lparen, .ident, .rparen });
    try expectCats("$size($type(x))", &.{ .dollar, .ident, .lparen, .dollar, .ident, .lparen, .ident, .rparen, .rparen });
}

/// What one parse of `p` gave, as text: the tree with every node's id
/// and span, or the diagnostics, and what the wrapper recorded beside it.
fn parseOutcome(p: *Parser, out: *std.Io.Writer.Allocating) !void {
    const w = &out.writer;
    if (p.parseProgram()) |tree| {
        try p.base.writeFacts(w, tree);
        try tree.write(p.base.source, w);
    } else |err| switch (err) {
        error.ParseError => {
            try w.print("{s}\n", .{p.diagnostic().message});
            for (p.moreDiagnostics()) |d| try w.print("{s}\n", .{d.message});
        },
        else => |e| return e,
    }
    try w.print("\nsigils {d} suffixes {d} detached {d} padded {d} homes {d} depth {d}\n", .{
        p.marks.get(.self_sigil).count(), p.marks.get(.paren_suffix).count(), p.detached.items.len, p.padded, p.pad_homes.items.len, p.type_depth,
    });
}

test "parser: a reset parser parses as a new one" {
    const sources = [_][]const u8{
        // Self sigils, a `?` in parentheses after a sigil, a method
        // outside its type's body.
        "obj Box\n  n: Int\n\nfun Nope.m() -> Int\n  1\n\nsub main()\n  !v.push(1)\n  x: *(Int?) = none\n",
        "use std.text\n\nfun twice(n: Int) -> Int\n  n * 2\n\nsub main()\n  print(twice(21))\n",
        // Rejected after it parses: the failure and the ones after it.
        "sub main\n  pass\n\nfun answer -> Int\n  42\n",
        "",
    };
    for (sources) |first| for (sources) |second| {
        var fresh = Parser.init(testing.allocator, second);
        defer fresh.deinit();
        var want: std.Io.Writer.Allocating = .init(testing.allocator);
        defer want.deinit();
        try parseOutcome(&fresh, &want);

        var p = Parser.init(testing.allocator, first);
        defer p.deinit();
        var ignored: std.Io.Writer.Allocating = .init(testing.allocator);
        defer ignored.deinit();
        try parseOutcome(&p, &ignored);
        p.reset(second);
        var got: std.Io.Writer.Allocating = .init(testing.allocator);
        defer got.deinit();
        try parseOutcome(&p, &got);
        testing.expectEqualStrings(want.written(), got.written()) catch |e| {
            std.debug.print("after: {s}\n", .{first});
            return e;
        };
    };
}

test "parser: a parser reset over many parses keeps no more memory" {
    const source = "fun twice(n: Int) -> Int\n  n * 2\n\nsub main()\n  !v.push(twice(1))\n";
    var p = Parser.init(testing.allocator, source);
    defer p.deinit();
    _ = try p.parseProgram();
    p.reset(source);
    _ = try p.parseProgram();
    const held = p.base.arena.queryCapacity();
    for (0..50) |_| {
        p.reset(source);
        _ = try p.parseProgram();
    }
    try testing.expect(p.base.arena.queryCapacity() <= held);
}
