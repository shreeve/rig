//! The fix-it table: every old spelling the compiler knows a new one
//! for, kept by hand as data, one row each.
//!
//! A row is found by its key, the site whose lookup failed and the
//! spelling it looked up: (site, module, owner, old). Its `says` ends the
//! error the site reports, and its fix rides on that error
//! (`diag.Fix`), which `rig check --fixes=json` prints. An `exact` row
//! keeps the meaning: its fix renames the old spelling to `new`, and a
//! script may apply it. A `suggestion` row explains, and the writer
//! chooses; it carries no edit. Each row's id is stable and never
//! reused: test/cli/fixits.ids lists every id shipped, and
//! test/rig/fixits.rig.test holds one `fix` case for each.
//!
//! `says` may name what the site fills in: `{alias}`, the name a program
//! gives the module (`use std.file as f`); `{self}`, the text of a
//! method's self; `{old}` and `{new}`, the row's spellings. Which a row
//! may name its site decides (`fills`): a site that prints `says` as it
//! is fills in none.
//!
//! An exact row's `shape` says how its fix is made: it renames the old
//! spelling (`rename`), writes the node again from a template
//! (`rewrite`), adds the `use` of a module (`insert_use`), deletes the
//! line the error is on (`delete_line`), writes the character the
//! error is at as its escape (`escape`), or, for a computed row, takes
//! the edit its site writes (`edit`), or writes a call to a gone
//! formatting function as a template slot with its format spec
//! (`spec`), or writes the bounds of the type parameter the error is at
//! in its brackets (`bounds`).

const std = @import("std");
const diag = @import("diag.zig");

pub const Kind = diag.FixKind;

/// Which lookup failed: the first part of a row's key.
pub const Site = enum {
    /// A member a standard library module does not declare (`owner` is
    /// ""), or one its type `owner` does not: a method, a field, a
    /// variant, a member reached through the type, or a module's member
    /// or type.
    member,
    /// A method of a type the compiler implements: `owner` names a
    /// `Receiver`, the set of types the row is for.
    method,
    /// A member of a type the compiler implements, read with no call
    /// (`n.to_s`): `owner` names a `Receiver`.
    field,
    /// A type name no one declares, written as a type or as a value.
    type,
    /// A value name not bound.
    name,
    /// A name in an API's place, a task bound.
    api,
    /// Another language's operator: the lexer's error (`old` is its
    /// text, `says` the whole message). An exact row's operator the lexer
    /// reads as `new` and goes on (`rig.Lexer.fixes`).
    token,
    /// A rule with no old spelling to look up: the checker decides where
    /// it fires and fills in its text.
    computed,
};

pub const Row = struct {
    /// The stable rule id: `Map.put_new`, `math.PI`, `name.nil`.
    id: []const u8,
    kind: Kind,
    site: Site,
    /// The standard library module of the key (`std.prelude` for the
    /// built-in Map and Set); for a `type` row, the module the type moved
    /// to.
    module: []const u8 = "",
    /// The type whose member `old` was, or "" for a module's member.
    owner: []const u8 = "",
    /// The spelling looked up.
    old: []const u8 = "",
    /// An exact row's new spelling, which replaces `old`; for a `type`
    /// row, the name the type goes by in `module`. For a `rewrite`, the
    /// template the node is written again from (`Rewrite`); for an
    /// `insert_use`, the module the `use` names.
    new: []const u8 = "",
    /// How an exact row's fix is made.
    shape: Shape = .rename,
    /// For a `rewrite`, how tightly its template binds, so the fix
    /// parenthesizes it where the code around would read it otherwise.
    binds: Binds = .postfix,
    /// The first argument is an index, which the other language counts
    /// from the end when it is negative (Ruby's `xs.delete_at(-1)`):
    /// with a negative constant there, the fix is a suggestion.
    index: bool = false,
    /// The new spelling gives another result, so the fix keeps the
    /// meaning only where the call's value is not used: a statement, or
    /// `_ = ...`. Elsewhere it is a suggestion.
    discarded: bool = false,
    /// The end of the error's message.
    says: []const u8,
};

pub const Shape = enum {
    /// `old`, written as a word where the error is, becomes `new`.
    rename,
    /// The node the error is about is written again from `new`, a
    /// template of the site's text: `{self}`, the self as written, sigil
    /// and all; `{args}`, the arguments; `{arg0}` and `{arg1}`, each
    /// one; `{not0}`, the first negated (`Fill.not0`);
    /// one. A template that starts `{self}.` keeps the self where it
    /// stands and writes only what follows its `.`; the self is read once,
    /// and the same way, either way.
    rewrite,
    /// A `use` of module `new` is added after the file's last `use`.
    insert_use,
    /// The line the error is on is deleted, its line ending with it: a
    /// computed row's, whose site finds the line.
    delete_line,
    /// The character the error is at, in text that takes escapes, is
    /// written as its escape, `\u{200b}`: a computed row's, whose site
    /// finds the character.
    escape,
    /// The checker writes the edit itself, from the code it meets: a
    /// computed row's only exact shape.
    edit,
    /// The call the error is about, `text.format_int(n, base: 16)`, is
    /// written as a template whose one slot holds its first argument
    /// with the format spec its others give, `` `{n:x}` ``: a member
    /// row's, whose site makes the slot.
    spec,
    /// The bracket entry of the type parameter the error is at, `T` or
    /// `T: Eq`, is written again with the bounds its body needs, `T: Ord`:
    /// a computed row's, whose site finds the entry and the bounds.
    bounds,
};

/// How tightly a rewrite's template binds, from the grammar's levels:
/// a call or a member (`postfix`) binds as tightly as the node it
/// replaces; `x ?? y` (`fallback`) and `x == y` (`compare`) bind more
/// loosely, and are parenthesized unless what is around them takes any
/// value; `+x` (`prefix`), a copy, is its self alone where the copy is
/// only read, by a member, an index, or a conversion, `a.pow(3)`,
/// `Float(a)` (`sema.onlyRead`), and is parenthesized where a call
/// follows it (`sema.needsParens`).
pub const Binds = enum { postfix, fallback, compare, prefix };

/// The built-in types a `method` or `field` row's `owner` names: each a set the
/// checker sorts a self's type into (`check/calls.zig`, `builtinRow`),
/// asked in this order, so a row of a narrower set comes first.
pub const Receiver = enum {
    /// A `List[T]`.
    List,
    /// An owned `String`, or a view of one: text a write view changes.
    String,
    /// Any text: a `String`, a view of one, or a literal.
    Text,
    /// An optional, `T?`.
    Optional,
    /// What a call that can fail gives, `T!`, before `!` or `catch`.
    Fallible,
    /// A float of any width.
    Float,
    /// An integer of any width.
    Int,
    /// A value `String(x)` writes as text: a number, a `Bool`, or text.
    Shown,
    /// A `Bool`.
    Bool,
    /// A vector, `Simd[T, n]`: of integer lanes, or a mask's.
    Simd,
    /// A List, an array, or a slice: what has elements to copy into.
    Elems,
    /// A value of a type that may provide `Ord`, whose smaller and larger
    /// are the built-in `min` and `max`: any but a container, an optional,
    /// or a function.
    Ordered,
    /// A value whose length is the field `len`: a List, text, an array,
    /// or a slice.
    Sized,
};

/// The placeholders a row's `says` may name where its site reports
/// it. A member of a std type (owner not ""), a name, an API, and an
/// operator print `says` as it is; a module's member fills in the
/// module's name; a method of a built-in type fills in its self and the
/// spelling; a type fills in nothing but where it was imported
/// (`moved_through_alias`, not `says`); a computed rule's site fills in
/// what it names.
pub fn fills(site: Site, owner: []const u8) []const []const u8 {
    return switch (site) {
        .member => if (owner.len == 0) &.{"alias"} else &.{},
        .method, .field => &.{ "self", "old" },
        .computed => &.{ "self", "old" },
        .type, .name, .api, .token => &.{},
    };
}

/// The end of a `type` row's error where the program imports the row's
/// module: the type is named through the module's name there.
pub const moved_through_alias = "; it is {module}'s: write `{alias}.{new}`";

/// The row for a member not found: `member` of std module `module`, or
/// of its type `owner` when that is not "".
pub fn member(module: []const u8, owner: []const u8, old: []const u8) ?*const Row {
    return find(.member, module, owner, old);
}

/// The row whose key is (site, module, owner, old), if there is one.
/// Only a site whose lookup failed asks, so a clean check never does. A
/// lookup reads only its site's rows (`site_rows`).
pub fn find(site: Site, module: []const u8, owner: []const u8, old: []const u8) ?*const Row {
    switch (site) {
        inline else => |s| for (site_rows.get(s)) |i| {
            const r = &rows[i];
            if (!std.mem.eql(u8, r.old, old) or !std.mem.eql(u8, r.owner, owner)) continue;
            if (s == .member and !std.mem.eql(u8, r.module, module)) continue;
            return r;
        },
    }
    return null;
}

/// The indices of each site's rows in `rows`, in the table's order.
const site_rows = blk: {
    @setEvalBranchQuota(100_000);
    var out: std.EnumArray(Site, []const u16) = .initFill(&.{});
    for (std.enums.values(Site)) |s| {
        var n: usize = 0;
        for (rows) |r| n += @intFromBool(r.site == s);
        var list: [n]u16 = undefined;
        var k: usize = 0;
        for (rows, 0..) |r, i| if (r.site == s) {
            list[k] = i;
            k += 1;
        };
        const final = list;
        out.set(s, &final);
    }
    break :blk out;
};

/// The row with id `id`, which must exist.
pub fn byId(comptime id: []const u8) *const Row {
    comptime {
        @setEvalBranchQuota(100_000);
        for (&rows) |*r| if (std.mem.eql(u8, r.id, id)) return r;
        @compileError("no fix-it row `" ++ id ++ "`");
    }
}

/// What a site fills into a row's `says`.
pub const Fill = struct {
    alias: []const u8 = "",
    self: []const u8 = "",
    /// The old spelling, for a computed row, which has none of its own.
    old: []const u8 = "",
    /// A rewrite's arguments: all of them as written, and each.
    args: []const u8 = "",
    arg0: []const u8 = "",
    arg1: []const u8 = "",
    /// Each argument where a Float goes: as written when it is a
    /// number literal, negated or not, or a `Float(...)`, and in
    /// `Float(...)` otherwise.
    float0: []const u8 = "",
    float1: []const u8 = "",
    /// The first argument negated: `not x` of an argument that binds as
    /// tightly as a call, `not (a or b)` of any other, and `a` of
    /// `not a`.
    not0: []const u8 = "",
};

/// `row.says` with its placeholders filled in.
pub fn says(a: std.mem.Allocator, row: *const Row, fill: Fill) std.mem.Allocator.Error![]const u8 {
    return render(a, row.says, row, fill);
}

/// `template` with `{alias}`, `{self}`, `{old}`, `{new}`, and `{module}`
/// filled in from `fill` and `row`; any other brace is kept as written.
pub fn render(a: std.mem.Allocator, template: []const u8, row: *const Row, fill: Fill) std.mem.Allocator.Error![]const u8 {
    if (std.mem.findScalar(u8, template, '{') == null) return template;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < template.len) {
        if (template[i] == '{') if (std.mem.findScalarPos(u8, template, i, '}')) |close| {
            const name = template[i + 1 .. close];
            const value: ?[]const u8 = if (std.mem.eql(u8, name, "alias")) fill.alias else if (std.mem.eql(u8, name, "self")) fill.self else if (std.mem.eql(u8, name, "old")) (if (fill.old.len > 0) fill.old else row.old) else if (std.mem.eql(u8, name, "new")) row.new else if (std.mem.eql(u8, name, "module")) row.module else if (std.mem.eql(u8, name, "args")) fill.args else if (std.mem.eql(u8, name, "arg0")) fill.arg0 else if (std.mem.eql(u8, name, "arg1")) fill.arg1 else if (std.mem.eql(u8, name, "float0")) fill.float0 else if (std.mem.eql(u8, name, "float1")) fill.float1 else if (std.mem.eql(u8, name, "not0")) fill.not0 else null;
            if (value) |v| {
                // `String({self})` of a self written in parentheses,
                // `(<q)`, takes it without them: `String(<q)`.
                const enclosed = i > 0 and template[i - 1] == '(' and close + 1 < template.len and template[close + 1] == ')';
                try out.appendSlice(a, if (enclosed) withoutParens(v) else v);
                i = close + 1;
                continue;
            }
        };
        try out.append(a, template[i]);
        i += 1;
    }
    return out.toOwnedSlice(a);
}

/// `text` without the parentheses around the whole of it, if it is so
/// written (`(<q)`, not `(a)(b)`); else `text`.
pub fn withoutParens(text: []const u8) []const u8 {
    if (text.len < 2 or text[0] != '(' or text[text.len - 1] != ')') return text;
    var depth: usize = 0;
    var quote: u8 = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (quote != 0) {
            if (c == '\\') i += 1 else if (c == quote) quote = 0;
            continue;
        }
        switch (c) {
            '"', '\'' => quote = c,
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if (depth == 0 and i + 1 < text.len) return text;
            },
            else => {},
        }
    }
    return text[1 .. text.len - 1];
}

/// How many arguments a rewrite's template takes: `{arg1}` or
/// `{float1}` two, `{arg0}`, `{float0}`, or `{not0}` one, `{args}` one or more, and
/// none of them none. A site whose call has another count gives the
/// row's fix as a suggestion.
pub fn arity(template: []const u8) struct { min: usize, max: usize } {
    if (std.mem.find(u8, template, "{arg1}") != null or std.mem.find(u8, template, "{float1}") != null) return .{ .min = 2, .max = 2 };
    if (std.mem.find(u8, template, "{arg0}") != null or std.mem.find(u8, template, "{float0}") != null or std.mem.find(u8, template, "{not0}") != null) return .{ .min = 1, .max = 1 };
    if (std.mem.find(u8, template, "{args}") != null) return .{ .min = 1, .max = std.math.maxInt(usize) };
    return .{ .min = 0, .max = 0 };
}

/// The template of a rewrite that keeps its self where it stands: what
/// follows `{self}.`, written over the member's name and its call. Null
/// for one written over the whole node.
pub fn tail(template: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, template, "{self}.")) template["{self}.".len..] else null;
}

/// The first placeholder `text` names, `{word}`, that is not one of
/// `allowed`; null when there is none.
fn strayPlaceholder(text: []const u8, allowed: []const []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, text, i, '{')) |open| {
        const close = std.mem.findScalarPos(u8, text, open, '}') orelse return null;
        const name = text[open + 1 .. close];
        i = close + 1;
        if (!isIdent(name)) continue;
        for (allowed) |ok| {
            if (std.mem.eql(u8, name, ok)) break;
        } else return name;
    }
    return null;
}

// The table's checks, run as it compiles: ids are unique; keys are
// unique; an exact rename is to an identifier (a token's, to a token),
// a rewrite's template names only what a rewrite fills in, and an added
// `use` names a std module, for a name; a computed row has no key, and
// is exact only by a shape its site computes; a method row's owner
// is a `Receiver`; and no row's `says` names a placeholder its site
// does not fill in (`fills`), so none is printed as written.
comptime {
    @setEvalBranchQuota(1_000_000);
    for (rows, 0..) |r, i| {
        if (r.id.len == 0 or r.says.len == 0) @compileError("a fix-it row needs an id and says: " ++ r.id);
        if (r.kind == .exact) switch (r.shape) {
            .rename => if (r.site != .token and !isIdent(r.new)) @compileError("exact fix-it row `" ++ r.id ++ "` renames to no identifier"),
            .rewrite => {
                if (r.new.len == 0) @compileError("rewrite fix-it row `" ++ r.id ++ "` has no template");
                if (strayPlaceholder(r.new, &.{ "self", "args", "arg0", "arg1", "float0", "float1", "not0" })) |name| @compileError("rewrite fix-it row `" ++ r.id ++ "` names `{" ++ name ++ "}`, which no rewrite fills in");
                if (tail(r.new) != null and r.binds != .postfix) @compileError("rewrite fix-it row `" ++ r.id ++ "` keeps its self, so its template is a member's and binds as one");
            },
            .insert_use => if (r.site != .name or !std.mem.startsWith(u8, r.new, "std.")) @compileError("fix-it row `" ++ r.id ++ "` adds the `use` of no std module, or not for a name"),
            .delete_line, .escape, .edit, .bounds => if (r.site != .computed) @compileError("fix-it row `" ++ r.id ++ "` computes its edit, so its site is `computed`"),
            .spec => if (r.site != .member) @compileError("fix-it row `" ++ r.id ++ "` writes a call as a template slot, so its site is `member`"),
        };
        if (r.kind == .suggestion and r.shape != .rename) @compileError("suggestion fix-it row `" ++ r.id ++ "` has a shape: a suggestion makes no edit");
        if ((r.site == .method or r.site == .field) and std.meta.stringToEnum(Receiver, r.owner) == null) @compileError("fix-it row `" ++ r.id ++ "` of a built-in type names no Receiver as its owner");
        if (strayPlaceholder(r.says, fills(r.site, r.owner))) |name| @compileError("fix-it row `" ++ r.id ++ "` says `{" ++ name ++ "}`, which its site prints as written");
        if (r.site == .computed and (r.old.len > 0 or (r.kind == .exact and r.shape != .delete_line and r.shape != .escape and r.shape != .edit and r.shape != .bounds))) @compileError("computed fix-it row `" ++ r.id ++ "` has a key, or is exact with no edit its site computes");
        if (r.site != .computed and r.old.len == 0) @compileError("fix-it row `" ++ r.id ++ "` has no old spelling");
        if (r.site == .member and !std.mem.startsWith(u8, r.module, "std.")) @compileError("member fix-it row `" ++ r.id ++ "` names no std module");
        for (rows[0..i]) |q| {
            if (std.mem.eql(u8, q.id, r.id)) @compileError("two fix-it rows have id `" ++ r.id ++ "`");
            if (r.site != .computed and q.site == r.site and std.mem.eql(u8, q.old, r.old) and std.mem.eql(u8, q.owner, r.owner) and (r.site != .member or std.mem.eql(u8, q.module, r.module)))
                @compileError("fix-it rows `" ++ q.id ++ "` and `" ++ r.id ++ "` have one key");
        }
    }
}

fn isIdent(s: []const u8) bool {
    if (s.len == 0 or !(std.ascii.isAlphabetic(s[0]) or s[0] == '_')) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    return true;
}

/// Shorthands for the table: an exact rename and a suggestion of each
/// site.
fn exact(id: []const u8, site: Site, module: []const u8, owner: []const u8, old: []const u8, new: []const u8, text: []const u8) Row {
    return .{ .id = id, .kind = .exact, .site = site, .module = module, .owner = owner, .old = old, .new = new, .says = text };
}

fn suggest(id: []const u8, site: Site, module: []const u8, owner: []const u8, old: []const u8, text: []const u8) Row {
    return .{ .id = id, .kind = .suggestion, .site = site, .module = module, .owner = owner, .old = old, .says = text };
}

/// `row`, exact only where the call's value is not used (`Row.discarded`).
fn discarded(row: Row) Row {
    var r = row;
    r.discarded = true;
    return r;
}

/// `row`, whose first argument is an index (`Row.index`).
fn indexed(row: Row) Row {
    var r = row;
    r.index = true;
    return r;
}

/// An exact row whose fix writes the node again from `template`.
fn rewrite(id: []const u8, site: Site, module: []const u8, owner: []const u8, old: []const u8, template: []const u8, binds: Binds, text: []const u8) Row {
    return .{ .id = id, .kind = .exact, .site = site, .module = module, .owner = owner, .old = old, .new = template, .shape = .rewrite, .binds = binds, .says = text };
}

/// A std type that moved into a module, named bare: `type` rows.
fn moved(old: []const u8, module: []const u8, new: []const u8, text: []const u8) Row {
    return .{ .id = "type." ++ old, .kind = .suggestion, .site = .type, .module = module, .old = old, .new = new, .says = text };
}

pub const rows = [_]Row{
    // std.random
    exact("random.Rng", .member, "std.random", "", "Rng", "Random", "; its generator is `Random`"),
    exact("random.Random.seeded", .member, "std.random", "Random", "seeded", "new", "; a generator fixed by a seed is `Random.new(seed)`"),
    // std.http
    exact("http.ok", .member, "std.http", "", "ok", "text", "; a 200 response of plain text is `http.text(body)`"),
    exact("http.Type", .member, "std.http", "", "Type", "ContentType", "; a response's content type is an `http.ContentType`"),
    // std.crypto
    exact("crypto.ChaCha", .member, "std.crypto", "", "ChaCha", "ChaCha20Poly1305", "; it is `crypto.ChaCha20Poly1305`, made by `crypto.ChaCha20Poly1305.new(key)`"),
    exact("crypto.XChaCha", .member, "std.crypto", "", "XChaCha", "XChaCha20Poly1305", "; it is `crypto.XChaCha20Poly1305`, made by `crypto.XChaCha20Poly1305.new(key)`"),
    exact("crypto.ChaCha20Poly1305.of", .member, "std.crypto", "ChaCha20Poly1305", "of", "new", "; write `ChaCha20Poly1305.new(key)`"),
    exact("crypto.XChaCha20Poly1305.of", .member, "std.crypto", "XChaCha20Poly1305", "of", "new", "; write `XChaCha20Poly1305.new(key)`"),
    exact("crypto.random", .member, "std.crypto", "", "random", "fill_random", "; the operating system's entropy fills `b` with `crypto.fill_random(!b)`"),
    exact("x25519.Secret.of", .member, "std.crypto.x25519", "Secret", "of", "new", "; a secret from bytes is `Secret.new(key)`"),
    suggest("bigint.parse", .member, "std.bigint", "", "parse", "; it is `bigint.BigInt.parse(s)`, in base 10 unless `base:` gives another; `base: 0` reads a prefix (`0x`, `0o`, `0b`)"),
    // std.task and std.target
    exact("task.workers", .member, "std.task", "", "workers", "set_worker_count", "; it is `task.set_worker_count(n)`"),
    exact("target.debug", .member, "std.target", "", "debug", "is_debug", "; it is `target.is_debug`"),
    exact("target.has", .member, "std.target", "", "has", "has_feature", "; it is `target.has_feature(f)`"),
    // The error sets std renamed `Error`, named through the module.
    exact("file.FileError", .member, "std.file", "", "FileError", "Error", "; it is `{alias}.Error`"),
    exact("net.NetError", .member, "std.net", "", "NetError", "Error", "; it is `{alias}.Error`"),
    exact("json.JsonError", .member, "std.json", "", "JsonError", "Error", "; it is `{alias}.Error`"),
    exact("task.Stop", .member, "std.task", "", "Stop", "Error", "; it is `{alias}.Error`"),
    exact("time.TimeError", .member, "std.time", "", "TimeError", "Error", "; it is `{alias}.Error`"),
    exact("datetime.DateTimeError", .member, "std.datetime", "", "DateTimeError", "Error", "; it is `{alias}.Error`"),
    // std.datetime
    exact("datetime.Instant", .member, "std.datetime", "", "Instant", "Timestamp", "; an exact moment is a `{alias}.Timestamp`"),
    suggest("datetime.now", .member, "std.datetime", "", "now", "; the wall clock is `{alias}.Timestamp.now()`"),
    suggest("datetime.today", .member, "std.datetime", "", "today", "; the date in a zone now is `{alias}.Date.today(tz)`"),
    exact("datetime.ZonedDateTime.instant", .member, "std.datetime", "ZonedDateTime", "instant", "timestamp", "; it is `timestamp()`, the exact moment"),
    suggest("datetime.Date.checked_add", .member, "std.datetime", "Date", "checked_add", "; it is `add(...)!`, which fails past the range"),
    suggest("datetime.DateTime.checked_add", .member, "std.datetime", "DateTime", "checked_add", "; it is `add(...)!`, which fails past the range"),
    suggest("datetime.Timestamp.checked_add", .member, "std.datetime", "Timestamp", "checked_add", "; it is `add(...)!`, which fails past the range"),
    suggest("datetime.Time.checked_add", .member, "std.datetime", "Time", "checked_add", "; a `Time`'s `add` wraps past midnight and does not fail, and a sum that must not pass midnight is a `DateTime`'s, `d.at(t).add(...)!`"),
    // std.time
    suggest("time.monotonic", .member, "std.time", "", "monotonic", "; a stopwatch on the monotonic clock is `{alias}.Stopwatch.start()`, and `sw.elapsed()` the time since"),
    suggest("time.Monotonic", .member, "std.time", "", "Monotonic", "; a reading of the monotonic clock is a `{alias}.Stopwatch`, from `{alias}.Stopwatch.start()`"),
    suggest("time.Instant", .member, "std.time", "", "Instant", "; a reading of the monotonic clock is a `{alias}.Stopwatch`, from `{alias}.Stopwatch.start()` or `{alias}.Stopwatch.at(d)`"),
    suggest("time.now", .member, "std.time", "", "now", "; for timing, `{alias}.Stopwatch.start()` reads the monotonic clock, and `sw.elapsed()` gives a `{alias}.Duration`; for the date and time, `datetime.Timestamp.now()` reads the wall clock"),
    suggest("time.unix_ns", .member, "std.time", "", "unix_ns", "; the wall clock is std.datetime's: `datetime.Timestamp.now()` reads it, and `datetime.Timestamp.now().unix().ns()` gives its nanoseconds since 1970"),
    suggest("time.NS", .member, "std.time", "", "NS", "; a length of time is a `time.Duration`: `time.duration(ns: 1)`, or `ns: 1` where a duration is taken"),
    suggest("time.US", .member, "std.time", "", "US", "; a length of time is a `time.Duration`: `time.duration(us: 1)`, or `us: 1` where a duration is taken"),
    suggest("time.MS", .member, "std.time", "", "MS", "; a length of time is a `time.Duration`: `time.duration(ms: 1)`, or `ms: 1` where a duration is taken"),
    suggest("time.SECOND", .member, "std.time", "", "SECOND", "; a length of time is a `time.Duration`: `time.duration(1)`, or a bare number of seconds where a duration is taken"),
    suggest("time.MINUTE", .member, "std.time", "", "MINUTE", "; a length of time is a `time.Duration`: `time.duration(minutes: 1)`, or `minutes: 1` where a duration is taken"),
    suggest("time.Duration.checked_add", .member, "std.time", "Duration", "checked_add", "; it is `add(...)!`, which fails past the range"),
    suggest("time.Duration.checked_sub", .member, "std.time", "Duration", "checked_sub", "; it is `sub(...)!`, which fails past the range"),
    suggest("time.Duration.checked_times", .member, "std.time", "Duration", "checked_times", "; it is `mul(...)!`, which fails past the range"),
    // std.json
    suggest("json.new_doc", .member, "std.json", "", "new_doc", "; an empty Doc is `json.Doc()`, and `json.parse(?src)!` parses into a new one"),
    suggest("json.error_name", .member, "std.json", "", "error_name", "; a `json.Error` names its reason and where: `print(e)`, or `match e` with `.eof(:at) => ...`"),
    suggest("json.Doc.size", .member, "std.json", "Doc", "size", "; the number of tape entries is the field `doc.len`"),
    exact("json.Doc.get_int", .member, "std.json", "Doc", "get_int", "int", "; write `doc.int(i)`"),
    exact("json.Doc.get_str", .member, "std.json", "Doc", "get_str", "string", "; write `doc.string(i)`"),
    exact("json.Doc.get_bool", .member, "std.json", "Doc", "get_bool", "bool", "; write `doc.bool(i)`"),
    exact("json.Doc.get_float", .member, "std.json", "Doc", "get_float", "float", "; write `doc.float(i)`"),
    suggest("json.Doc.parse", .member, "std.json", "Doc", "parse", "; `json.parse(?src)!` makes a Doc, and `(!doc).load(?src)!` fills one again, each failing with a `json.Error`"),
    suggest("json.Doc.error", .member, "std.json", "Doc", "error", "; `json.parse` and `load` fail with a `json.Error` that carries the offset, line, and column, `json.Error.eof(at: 5, line: 1, column: 6)`"),
    suggest("json.Doc.error_pos", .member, "std.json", "Doc", "error_pos", "; `json.parse` and `load` fail with a `json.Error` that carries the offset, line, and column, `json.Error.eof(at: 5, line: 1, column: 6)`"),
    suggest("json.Error.bad", .member, "std.json", "Error", "bad", "; each reason is a member of its own with its offset, line, and column: `.eof(:at)`, `json.Error.unexpected(at: 3, line: 1, column: 4)`"),
    // std.text: functions that are methods of the text now
    suggest("text.compare", .member, "std.text", "", "compare", "; order two texts with `a.order(?b)`, which gives `.less`, `.equal`, or `.greater`"),
    suggest("text.contains", .member, "std.text", "", "contains", "; it is a method of the text, with no `use`: `s.contains(x)`"),
    suggest("text.starts_with", .member, "std.text", "", "starts_with", "; it is a method of the text, with no `use`: `s.starts_with(prefix)`"),
    suggest("text.ends_with", .member, "std.text", "", "ends_with", "; it is a method of the text, with no `use`: `s.ends_with(suffix)`"),
    suggest("text.trim", .member, "std.text", "", "trim", "; it is a method of the text, with no `use`: `s.trim()`"),
    suggest("text.trim_start", .member, "std.text", "", "trim_start", "; it is a method of the text, with no `use`: `s.trim_start()`"),
    suggest("text.trim_end", .member, "std.text", "", "trim_end", "; it is a method of the text, with no `use`: `s.trim_end()`"),
    suggest("text.split", .member, "std.text", "", "split", "; it is a method of the text, with no `use`: `s.split(sep)`"),
    suggest("text.lines", .member, "std.text", "", "lines", "; it is a method of the text, with no `use`: `s.lines()`"),
    suggest("text.words", .member, "std.text", "", "words", "; it is a method of the text, with no `use`: `s.words()`"),
    suggest("text.chars", .member, "std.text", "", "chars", "; it is a method of the text, with no `use`: `s.chars()`"),
    suggest("text.char_count", .member, "std.text", "", "char_count", "; it is a method of the text, with no `use`: `s.char_count()`"),
    suggest("text.replace", .member, "std.text", "", "replace", "; it is a method of the text, with no `use`: `s.replace(old, new)`"),
    suggest("text.replace_first", .member, "std.text", "", "replace_first", "; it is a method of the text, with no `use`: `s.replace_first(old, new)`"),
    suggest("text.Split", .member, "std.text", "", "Split", "; it is what `s.split(sep)` gives, which a program walks with `for` and does not name"),
    suggest("text.Lines", .member, "std.text", "", "Lines", "; it is what `s.lines()` gives, which a program walks with `for` and does not name"),
    suggest("text.Words", .member, "std.text", "", "Words", "; it is what `s.words()` gives, which a program walks with `for` and does not name"),
    suggest("text.Chars", .member, "std.text", "", "Chars", "; it is what `s.chars()` gives, which a program walks with `for` and does not name"),
    suggest("text.find", .member, "std.text", "", "find", "; it is a method of the text, with no `use`: `s.index_of(x)`"),
    suggest("text.find_last", .member, "std.text", "", "find_last", "; it is a method of the text, with no `use`: `s.last_index_of(x)`"),
    suggest("text.upper_case", .member, "std.text", "", "upper_case", "; it is a method of the text, with no `use`: `s.ascii_upper()`"),
    suggest("text.lower_case", .member, "std.text", "", "lower_case", "; it is a method of the text, with no `use`: `s.ascii_lower()`"),
    suggest("text.join", .member, "std.text", "", "join", "; it is a method of the List of parts, with no `use`: `parts.join(sep)`"),
    suggest("text.to_upper", .member, "std.text", "", "to_upper", "; it is a method of the byte, with no `use`: `b.ascii_upper()`"),
    suggest("text.to_lower", .member, "std.text", "", "to_lower", "; it is a method of the byte, with no `use`: `b.ascii_lower()`"),
    suggest("text.is_digit", .member, "std.text", "", "is_digit", "; it is a method of the byte, with no `use`: `b.is_ascii_digit()`"),
    suggest("text.is_alpha", .member, "std.text", "", "is_alpha", "; it is a method of the byte, with no `use`: `b.is_ascii_alpha()`"),
    suggest("text.is_space", .member, "std.text", "", "is_space", "; it is a method of the byte, with no `use`: `b.is_ascii_space()`"),
    // std.utf8, std.utf16, std.unicode
    suggest("utf8.push_rune", .member, "std.utf8", "", "push_rune", "; it is a method of the String, with no `use`: `!s.append_rune(r)`"),
    suggest("utf8.runes", .member, "std.utf8", "", "runes", "; it is a method of the text, with no `use`: `s.runes()`"),
    suggest("utf8.Runes", .member, "std.utf8", "", "Runes", "; it is what `s.runes()` gives, which a program walks with `for` and does not name"),
    exact("utf8.rune_after", .member, "std.utf8", "", "rune_after", "rune_at", "; it is `utf8.rune_at(s, i)`"),
    exact("utf8.size", .member, "std.utf8", "", "size", "len", "; it is `utf8.len(r)`"),
    exact("utf8.REPLACEMENT", .member, "std.utf8", "", "REPLACEMENT", "replacement", "; it is `utf8.replacement`"),
    suggest("utf8.RUNE_SELF", .member, "std.utf8", "", "RUNE_SELF", "; a byte below `0x80` is a whole rune: `b < 0x80`"),
    exact("utf16.size", .member, "std.utf16", "", "size", "len", "; it is `utf16.len(r)`"),
    exact("utf16.rune_from_pair", .member, "std.utf16", "", "rune_from_pair", "decode_rune", "; it is `utf16.decode_rune(hi, lo)`"),
    exact("utf16.pair_from_rune", .member, "std.utf16", "", "pair_from_rune", "encode_rune", "; it is `utf16.encode_rune(r)`"),
    exact("unicode.VERSION", .member, "std.unicode", "", "VERSION", "version", "; it is `unicode.version`"),
    exact("unicode.ID_VERSION", .member, "std.unicode", "", "ID_VERSION", "id_version", "; it is `unicode.id_version`"),
    // std.sort
    suggest("sort.sort", .member, "std.sort", "", "sort", "; it is a method of the List, with no `use`: `!xs.sort()`"),
    suggest("sort.sort_by", .member, "std.sort", "", "sort_by", "; it is a method of the List, with no `use`: `!xs.sort_with(less)` sorts by a comparator, and `!xs.sort_by(key)` by a key"),
    suggest("sort.sort_by_key", .member, "std.sort", "", "sort_by_key", "; it is a method of the List, with no `use`: `!xs.sort_by(key)`"),
    // The built-in tables
    exact("Map.put_new", .member, "std.prelude", "Map", "put_new", "put_if_absent", "; it is `put_if_absent(k, v)`"),
    exact("HashMap.put_new", .member, "std.prelude", "HashMap", "put_new", "put_if_absent", "; it is `put_if_absent(k, v)`"),
    exact("shared.Map.put_new", .member, "std.shared", "Map", "put_new", "put_if_absent", "; it is `put_if_absent(k, v)`"),
    // std.math
    // `powf` took two Floats, as `pow` does: a literal stays as written,
    // and any other argument, a Float already, is made one visibly.
    rewrite("math.powf", .member, "std.math", "", "powf", "{self}.pow({float0}, {float1})", .postfix, "; it is `{alias}.pow(x, y)`, which takes Floats"),
    suggest("math.max", .member, "std.math", "", "max", "; `max` is built in, with no `use`: `max(a, b)`"),
    suggest("math.min", .member, "std.math", "", "min", "; `min` is built in, with no `use`: `min(a, b)`"),
    suggest("math.clamp", .member, "std.math", "", "clamp", "; `clamp` is built in, with no `use`: `clamp(x, lo, hi)`"),
    exact("math.PI", .member, "std.math", "", "PI", "pi", "; it is `math.pi`"),
    exact("math.E", .member, "std.math", "", "E", "e", "; it is `math.e`"),
    suggest("math.abs", .member, "std.math", "", "abs", "; it is a method of the number, with no `use`: `x.abs()`"),
    suggest("math.floor", .member, "std.math", "", "floor", "; it is a method of the float, with no `use`: `x.floor()`"),
    suggest("math.ceil", .member, "std.math", "", "ceil", "; it is a method of the float, with no `use`: `x.ceil()`"),
    suggest("math.trunc", .member, "std.math", "", "trunc", "; it is a method of the float, with no `use`: `x.trunc()`"),
    exact("math.ln", .member, "std.math", "", "ln", "log", "; it is `math.log(x)`"),
    // `math.pow` takes Floats, and an Int or an `F32` is not one unseen
    // (`StdFormCheck.mathPowInts`); an integer's `pow` of a negative
    // constant has no integer answer (`StdFormCheck.powCall`).
    .{ .id = "math.pow.int", .kind = .suggestion, .site = .computed, .says = "; an integer's exact power is `n.pow(k)`, and a Float power `math.pow(Float(n), Float(k))`" },
    .{ .id = "int.pow.negative", .kind = .suggestion, .site = .computed, .says = "; a negative power gives a fraction, a Float: `math.pow(Float(n), -1)`" },
    .{ .id = "math.pow.float", .kind = .suggestion, .site = .computed, .says = "; `math.pow` takes Floats, and an `F32` is made one as written: `math.pow(Float(x), y)`" },
    // std.bigint
    suggest("bigint.BigInt.compare", .member, "std.bigint", "BigInt", "compare", "; compare with `<` and its kin, or write `a.order(?b)`, which gives `.less`, `.equal`, or `.greater`"),
    suggest("bigint.BigInt.equals", .member, "std.bigint", "BigInt", "equals", "; a BigInt compares with `==`"),
    rewrite("bigint.BigInt.to_f64", .member, "std.bigint", "BigInt", "to_f64", "Float({self})", .postfix, "; write `Float(a)`"),

    // The built-in Map's and HashMap's methods in other languages.
    exact("Map.insert", .member, "std.prelude", "Map", "insert", "put", "; it is `put(k, v)`, which replaces the value of a key already there"),
    exact("HashMap.insert", .member, "std.prelude", "HashMap", "insert", "put", "; it is `put(k, v)`, which replaces the value of a key already there"),
    exact("Map.contains_key", .member, "std.prelude", "Map", "contains_key", "contains", "; it is `contains(k)`"),
    exact("HashMap.contains_key", .member, "std.prelude", "HashMap", "contains_key", "contains", "; it is `contains(k)`"),
    suggest("Map.setdefault", .member, "std.prelude", "Map", "setdefault", "; `ensure(k, v)` puts `v` under `k` when the key is absent and gives a write view of the value: `!m.ensure(k, v)`"),
    suggest("HashMap.setdefault", .member, "std.prelude", "HashMap", "setdefault", "; `ensure(k, v)` puts `v` under `k` when the key is absent and gives a write view of the value: `!m.ensure(k, v)`"),
    suggest("Map.entry", .member, "std.prelude", "Map", "entry", "; `ensure(k, v)` puts `v` under `k` when the key is absent and gives a write view of the value: `!m.ensure(k, v)`"),
    suggest("HashMap.entry", .member, "std.prelude", "HashMap", "entry", "; `ensure(k, v)` puts `v` under `k` when the key is absent and gives a write view of the value: `!m.ensure(k, v)`"),

    // Methods of the types the compiler implements, by their receivers
    // (`Receiver`), among them other languages' names for Rig's.
    exact("List.swap_remove", .method, "", "List", "swap_remove", "swap_remove_at", "; it is `swap_remove_at(i)`"),
    suggest("List.length", .method, "", "List", "length", "; its length is `.len`, as for an array: `v.len`"),
    exact("habit.append", .method, "", "List", "append", "push", "; it is `push(x)`"),
    exact("habit.prepend", .method, "", "List", "prepend", "unshift", "; it is `unshift(x)`"),
    indexed(exact("habit.delete_at", .method, "", "List", "delete_at", "remove_at", "; it is `remove_at(i)`, which gives the element; an index counts from the start, so the last is `{self}.len - 1`")),
    exact("habit.push_str", .method, "", "String", "push_str", "append", "; it is `append(x)`"),
    exact("habit.strip", .method, "", "Text", "strip", "trim", "; it is `trim()`"),
    exact("habit.startswith", .method, "", "Text", "startswith", "starts_with", "; it is `starts_with(x)`"),
    exact("habit.endswith", .method, "", "Text", "endswith", "ends_with", "; it is `ends_with(x)`"),
    suggest("habit.upper", .method, "", "Text", "upper", "; it is `{self}.ascii_upper()`, which changes only ASCII letters"),
    suggest("habit.lower", .method, "", "Text", "lower", "; it is `{self}.ascii_lower()`, which changes only ASCII letters"),
    suggest("habit.chomp", .method, "", "Text", "chomp", "; Rig has no `chomp`: `{self}.trim_suffix(\"\\n\")` drops one newline at the end, and `{self}.lines()` gives each line without its ending"),
    suggest("habit.chop", .method, "", "Text", "chop", "; Rig has no `chop`: a slice drops the end, `{self}[0..n]`"),
    rewrite("habit.unwrap", .method, "", "Optional", "unwrap", "{self} ?? panic(\"unwrap\")", .fallback, "; take the value out with `??`: `{self} ?? panic(\"unwrap\")`"),
    rewrite("habit.expect", .method, "", "Optional", "expect", "{self} ?? panic({arg0})", .fallback, "; take the value out with `??`: `{self} ?? panic(\"...\")`"),
    rewrite("habit.unwrap_or", .method, "", "Optional", "unwrap_or", "{self} ?? {arg0}", .fallback, "; a fallback is given with `??`: `{self} ?? d`, which reads `d` only when `{self}` is `none`"),
    rewrite("habit.is_some", .method, "", "Optional", "is_some", "{self} != none", .compare, "; compare with `none`: `{self} != none`"),
    rewrite("habit.is_none", .method, "", "Optional", "is_none", "{self} == none", .compare, "; compare with `none`: `{self} == none`"),
    suggest("habit.map", .method, "", "Optional", "map", "; take the value out with `if {self} as v`, or give a fallback with `{self} ?? d`"),
    suggest("habit.and_then", .method, "", "Optional", "and_then", "; take the value out with `if {self} as v`, or give a fallback with `{self} ?? d`"),
    suggest("habit.ok", .method, "", "Fallible", "ok", "; a failure is made `none` with `catch`: `{self} catch none`, where an optional goes"),
    suggest("habit.is_ok", .method, "", "Fallible", "is_ok", "; a failure is handled where it happens: `{self}!` passes it on, and `{self} catch ...` handles it"),
    suggest("habit.map_err", .method, "", "Fallible", "map_err", "; `catch` takes the failure: `{self} catch |e| ...`"),
    exact("Float.to_bits", .method, "", "Float", "to_bits", "bits", "; it is `bits()`"),
    rewrite("habit.to_float", .method, "", "Int", "to_float", "Float({self})", .postfix, "; `Float(n)` makes a Float of a number: `Float({self})`"),
    rewrite("habit.to_string", .method, "", "Shown", "to_string", "String({self})", .postfix, "; `String(x)` makes the text of a value: `String({self})`"),
    rewrite("habit.to_s", .field, "", "Shown", "to_s", "String({self})", .postfix, "; `String(x)` makes the text of a value: `String({self})`"),
    rewrite("habit.len_call", .method, "", "Sized", "len", "{self}.len", .postfix, "; `len` is a field: write `{self}.len`"),

    // Types another language names, or std once declared bare.
    suggest("type.Text", .type, "", "", "Text", "; owned text is `String`, and its read view is `?String`"),
    suggest("type.Vec", .type, "", "", "Vec", "; a growable array is `List[T]`"),
    suggest("type.Box", .type, "", "", "Box", "; a box is written `^T` as a type and `^value` as an expression"),
    moved("Arch", "std.target", "Arch", "; it is std.target's: write `use std.target`, then `target.Arch`"),
    moved("Os", "std.target", "Os", "; it is std.target's: write `use std.target`, then `target.Os`"),
    moved("Feature", "std.target", "Feature", "; it is std.target's: write `use std.target`, then `target.Feature`"),
    moved("FileError", "std.file", "Error", "; it is std.file's: write `use std.file`, then `file.Error`"),
    moved("NetError", "std.net", "Error", "; it is std.net's: write `use std.net`, then `net.Error`"),
    moved("JsonError", "std.json", "Error", "; it is std.json's: write `use std.json`, then `json.Error`"),
    moved("TimeError", "std.time", "Error", "; it is std.time's: write `use std.time`, then `time.Error`"),
    moved("DateTimeError", "std.datetime", "Error", "; it is std.datetime's: write `use std.datetime`, then `datetime.Error`"),

    // Other languages' names for Rig's values.
    exact("name.null", .name, "", "", "null", "none", "; Rig's absent value is `none`"),
    exact("name.nil", .name, "", "", "nil", "none", "; Rig's absent value is `none`"),
    exact("name.None", .name, "", "", "None", "none", "; Rig's absent value is `none`"),
    exact("name.NULL", .name, "", "", "NULL", "none", "; Rig's absent value is `none`"),
    .{ .id = "name.text", .kind = .exact, .site = .name, .old = "text", .new = "std.text", .shape = .insert_use, .says = "; it is std.text's: write `use std.text`" },
    exact("name.True", .name, "", "", "True", "true", "; Rig writes `true`"),
    exact("name.False", .name, "", "", "False", "false", "; Rig writes `false`"),
    suggest("name.this", .name, "", "", "this", "; a method's self is `@`, declared as `(?@)`, `(!@)`, or `(<@)`"),
    suggest("name.@", .name, "", "", "@", "; `@` is the self of a method that declares it: `(?@)`, `(!@)`, or `(<@)`"),
    suggest("name.len", .name, "", "", "len", "; a length is a member: `x.len`"),
    exact("name.println", .name, "", "", "println", "print", "; Rig prints a line with `print(...)`"),
    exact("name.puts", .name, "", "", "puts", "print", "; Rig prints a line with `print(...)`"),
    suggest("name.printf", .name, "", "", "printf", "; Rig prints a line with `print(...)`"),
    suggest("name.range", .name, "", "", "range", "; Rig writes a range `0..3`, or `a..b` for `range(a, b)`"),
    suggest("name.enumerate", .name, "", "", "enumerate", "; write `for i, x in xs`: a `for` with two names counts any source's items"),

    // The task bounds' old names.
    exact("api.Moves", .api, "", "", "Moves", "Sends", ": a type that may go to another task"),
    exact("api.Shares", .api, "", "", "Shares", "Syncs", ": a type several tasks may read at once"),

    // Other languages' operators, which the lexer meets.
    exact("token.&&", .token, "", "", "&&", "and", "`&&` is not a Rig operator; use `and`"),
    exact("token.||", .token, "", "", "||", "or", "`||` is not a Rig operator; use `or`, or `??` for an optional's fallback"),
    .{ .id = "token.||.fallback", .kind = .suggestion, .site = .computed, .says = "`||` is not a Rig operator; a fallback value for an optional is written with `??`: `x ?? 0`" },
    suggest("token.**", .token, "", "", "**", "`**` is not a Rig operator; an integer's exact power is `n.pow(k)`, and a Float's `math.pow(x, y)`"),
    suggest("token.++", .token, "", "", "++", "Rig has no `++`; write `x += 1`"),
    suggest("token.--", .token, "", "", "--", "Rig has no `--`; write `x -= 1`"),
    suggest("token.//", .token, "", "", "//", "comments start with `#`; Rig has no `//` or `/* */` comments"),
    exact("token.=!", .token, "", "", "=!", "=", "Rig has no `=!`; a binding is `x = e`"),
    .{ .id = "token.=!.other", .kind = .suggestion, .site = .computed, .says = "Rig has no `=!`; a binding is `x = e`, and not equal is `!=`" },

    // A `use` whose module the file never names.
    .{ .id = "use.unused", .kind = .exact, .site = .computed, .shape = .delete_line, .says = "; delete `{self}`" },

    // A character that shows nothing, or reorders the text around it: in
    // text that takes escapes it is written as one; in single-quoted
    // text, a comment, or code, the writer chooses.
    .{ .id = "hidden.text", .kind = .exact, .site = .computed, .shape = .escape, .says = "; write it as an escape, `{self}`" },
    .{ .id = "hidden.raw", .kind = .suggestion, .site = .computed, .says = "; single-quoted text takes no escape: write the text in double quotes, with the escape `{self}`" },
    .{ .id = "hidden.comment", .kind = .suggestion, .site = .computed, .says = "; delete it from the comment, or write it as `{self}`" },
    .{ .id = "hidden.code", .kind = .suggestion, .site = .computed, .says = "; delete it" },

    // Another language's forms the checker meets: a key read from a Map
    // as an index, an index counted from the end, and a part of a tuple.
    .{ .id = "habit.map_index", .kind = .suggestion, .site = .computed, .says = "; a key may be absent: `m.get(k)` reads its value, `!m.put(k, v)` puts one" },
    .{ .id = "habit.negative_index", .kind = .suggestion, .site = .computed, .says = "; an index counts from the start, so the last element is `{self}[{self}.len - 1]`" },
    .{ .id = "habit.tuple_index", .kind = .suggestion, .site = .computed, .says = "; Rig has no tuples: name the parts in an `obj`, and read each by its name" },

    // A byte's method called on text or an `Int` (`' '.is_ascii_space()`,
    // `55.is_ascii_digit()`): `' '` alone is text and `55` an `Int`.
    .{ .id = "habit.byte_method", .kind = .suggestion, .site = .computed, .says = "; it is a method of a byte, a `U8`: write `U8({self}).{old}()`" },

    // Loops: two names are the key first, then the value, and a `for`
    // walks a Map, a Set, or any iterator itself, counting its items with
    // two names. Exact where the loop then means what it meant.
    .{ .id = "loop.enumerate", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a `for` with two names counts any source's items: `for i, x in xs`" },
    .{ .id = "loop.items", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a `for` walks a Map or a Set itself" },
    .{ .id = "loop.unnamed", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a `for` over anything but a range written there names its variable" },
    .{ .id = "loop.made_part", .kind = .exact, .site = .computed, .shape = .edit, .says = ": remove the `?`" },
    // A view kept is written: `r = head(?v)`, `return ?@name`.
    .{ .id = "view.kept", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a view a call's result keeps is written `?`" },
    .{ .id = "view.returned", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a view a function returns is written `?`" },
    // `reverse` is a chain's first stage, which walks a source from its
    // end, and, marked, the List's method that writes it.
    .{ .id = "chain.reverse_unused", .kind = .exact, .site = .computed, .shape = .edit, .says = "; to reverse it in place, mark the write: `!{self}.reverse()`" },
    .{ .id = "chain.reverse_range", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a range is reversed in parentheses" },
    // An integer written as text in a base is a template's format spec.
    .{ .id = "text.format_int", .kind = .exact, .site = .member, .module = "std.text", .old = "format_int", .shape = .spec, .says = "; a template writes an integer in a base by a format spec in its slot: `` `{n:x}` `` for base 16 (`X` upper case), `o` for 8, `b` for 2, and no spec for 10" },
    // 0.7: std's error members renamed, and crypto's two sets folded into
    // one, `crypto.Error` (0.6 decision 6).
    exact("text.ParseError.overflow", .member, "std.prelude", "ParseError", "overflow", "range", "; it is `range`: the value is beyond the type's range"),
    exact("file.Error.exists", .member, "std.file", "Error", "exists", "already_exists", "; it is `already_exists`"),
    exact("net.Error.address", .member, "std.net", "Error", "address", "invalid", "; it is `invalid`: the address does not parse"),
    exact("crypto.Forged", .member, "std.crypto", "", "Forged", "Error", "; it is `{alias}.Error`, whose member `forged` a message that fails to open gives"),
    exact("crypto.Error.tag", .member, "std.crypto", "Error", "tag", "forged", "; a message that fails to open is `forged`"),
    // A constant of a type, called as a function: `Float.nan()`, read
    // `Float.nan` (0.6 decision 9). Its fix deletes the parentheses.
    .{ .id = "constant.call", .kind = .exact, .site = .computed, .shape = .edit, .says = "; it is read with no call: `{self}.{old}`" },
    suggest("x25519.KeyError", .member, "std.crypto.x25519", "", "KeyError", "; it is std.crypto's `Error`: a peer's key of low order is `crypto.Error.low_order`, with `use std.crypto`"),

    // The loop-order warnings, through 0.9 (check/flow.zig,
    // `loopOrderWarnings`): delete these two rows at 1.0.
    .{ .id = "loop.indexes_source", .kind = .suggestion, .site = .computed, .says = "; if the loop was written element first, swap its names" },
    .{ .id = "loop.index_name", .kind = .exact, .site = .computed, .shape = .edit, .says = "; if the loop was written element first, swap its names" },
    // `a ?? return 1` as a statement drops the value it takes out.
    .{ .id = "stmt.unwrap", .kind = .exact, .site = .computed, .shape = .edit, .says = "; to go on with the value, bind it" },
    // 0.7.2: a call of a function declared `-> Never`, as `os.exit` is,
    // ends its block: the fix deletes what followed it, which never ran.
    .{ .id = "never.after", .kind = .exact, .site = .computed, .shape = .edit, .says = "; delete it" },
    .{ .id = "never.set", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a function that cannot fail names no set" },
    .{ .id = "never.fails", .kind = .suggestion, .site = .computed, .says = "; a function that can fail does return" },
    // A generic whose body does with a type parameter what its bounds do
    // not give (0.7: every generic states its bounds): the bounds the
    // body needs are written in its brackets. A method called on a `T`
    // with no bound needs an API that declares it, which the writer
    // chooses, and every instance's type then provides.
    .{ .id = "bounds.write", .kind = .exact, .site = .computed, .shape = .bounds, .says = ": write `{self}`" },
    .{ .id = "bounds.method", .kind = .suggestion, .site = .computed, .says = ": {self}" },
    // 0.7: the names Rig 0.6 kept for one more release (stdlib-api.md,
    // Appendix A), each found by the type of what it is called on.
    // The tables: `contains`, `remove`, and `entry_at`, as a List's.
    exact("Map.has", .member, "std.prelude", "Map", "has", "contains", "; it is `contains(k)`"),
    exact("Set.has", .member, "std.prelude", "Set", "has", "contains", "; it is `contains(k)`"),
    exact("HashMap.has", .member, "std.prelude", "HashMap", "has", "contains", "; it is `contains(k)`"),
    exact("HashSet.has", .member, "std.prelude", "HashSet", "has", "contains", "; it is `contains(k)`"),
    exact("shared.Map.has", .member, "std.shared", "Map", "has", "contains", "; it is `contains(k)`"),
    exact("Map.take", .member, "std.prelude", "Map", "take", "remove", "; it is `remove(k)`, which hands back the value, or `none`"),
    exact("HashMap.take", .member, "std.prelude", "HashMap", "take", "remove", "; it is `remove(k)`, which hands back the value, or `none`"),
    discarded(exact("Set.take", .member, "std.prelude", "Set", "take", "remove", "; it is `remove(k)`, which drops the key and says whether it was there: `if !s.remove(k)`")),
    discarded(exact("HashSet.take", .member, "std.prelude", "HashSet", "take", "remove", "; it is `remove(k)`, which drops the key and says whether it was there: `if !s.remove(k)`")),
    exact("Map.at", .member, "std.prelude", "Map", "at", "entry_at", "; it is `entry_at(i)`"),
    // A List's.
    exact("List.insert", .method, "", "List", "insert", "insert_at", "; it is `insert_at(i, x)`"),
    exact("List.remove", .method, "", "List", "remove", "remove_at", "; it is `remove_at(i)`, which hands back the element"),
    exact("List.keep", .method, "", "List", "keep", "truncate", "; it is `truncate(n)`"),
    exact("List.fit", .method, "", "List", "fit", "shrink_to_fit", "; it is `shrink_to_fit()`"),
    exact("elems.copy", .method, "", "Elems", "copy", "copy_from", "; it is `copy_from(src)`"),
    // A String's.
    exact("String.add", .method, "", "String", "add", "append", "; it is `append(x)`"),
    // Numbers and Bools: `max`, `min`, and `clamp` are functions, `not`
    // is an operator, and an integer's complement is `bit_not`.
    rewrite("Ordered.max", .method, "", "Ordered", "max", "max({self}, {args})", .postfix, "; it is the built-in function: `max({self}, b)`"),
    rewrite("Ordered.min", .method, "", "Ordered", "min", "min({self}, {args})", .postfix, "; it is the built-in function: `min({self}, b)`"),
    rewrite("Ordered.clamp", .method, "", "Ordered", "clamp", "clamp({self}, {args})", .postfix, "; it is the built-in function: `clamp({self}, lo, hi)`"),
    rewrite("Bool.not", .method, "", "Bool", "not", "not {self}", .compare, "; it is the operator: `not {self}`"),
    exact("Int.not", .method, "", "Int", "not", "bit_not", "; it is `bit_not()`, every bit flipped"),
    exact("Simd.not", .method, "", "Simd", "not", "bit_not", "; it is `bit_not()`, each lane's bits flipped"),
    // The rest of std.
    exact("utf8.Decoded.size", .member, "std.utf8", "Decoded", "size", "len", "; it is `len`"),
    exact("file.Stat.link", .member, "std.file", "Stat", "link", "is_link", "; it is `is_link`"),
    exact("file.Entry.link", .member, "std.file", "Entry", "link", "is_link", "; it is `is_link`"),
    exact("http.Response.type", .member, "std.http", "Response", "type", "content_type", "; it is `content_type`"),
    exact("json.Doc.next", .member, "std.json", "Doc", "next", "after", "; it is `after(i)`, the entry after the value at `i`"),
    exact("random.Random.next", .member, "std.random", "Random", "next", "u64", "; it is `u64()`, the next 64 random bits"),
    exact("time.Duration.times", .member, "std.time", "Duration", "times", "mul", "; it is `mul(n)`"),
    exact("blake2s.Hasher.add", .member, "std.crypto.blake2s", "Hasher", "add", "update", "; it is `update(data)`"),
    exact("blake2s.Hasher.done", .member, "std.crypto.blake2s", "Hasher", "done", "finalize", "; it is `finalize()`"),
    // Numbers from text are made by their types, failing with the
    // prelude's `ParseError`.
    rewrite("text.parse_int", .member, "std.text", "", "parse_int", "Int.parse({args})", .postfix, "; it is `Int.parse(s)`, which fails with the prelude's `ParseError`"),
    rewrite("text.parse_float", .member, "std.text", "", "parse_float", "Float.parse({args})", .postfix, "; it is `Float.parse(s)`, which fails with the prelude's `ParseError`"),
    suggest("text.ParseError", .member, "std.text", "", "ParseError", "; it is the prelude's `ParseError`, named with no module: `ParseError.invalid`"),
    suggest("bigint.ParseError", .member, "std.bigint", "", "ParseError", "; it is the prelude's `ParseError`, named with no module: `ParseError.invalid`"),
    // `text.cut`'s two parts are two results.
    suggest("text.cut", .member, "std.text", "", "cut", "; it is a method of the text, which gives the two parts as two results: `if s.split_once(sep) as before, after`"),
    suggest("text.Cut", .member, "std.text", "", "Cut", "; `s.split_once(sep)` gives the two parts as two results, `if s.split_once(sep) as before, after`, and no `Cut`"),
    // 0.7, part 2 (item 16b): the rows part 1 left.
    rewrite("text.parse_bool", .member, "std.text", "", "parse_bool", "Bool.parse({args})", .postfix, "; it is `Bool.parse(s)`, which fails with the prelude's `ParseError`"),
    // Not exact: `rune_at(s, i).len` is 1 for a bad byte and 0 at the
    // end, where `rune_size` gave `none`.
    suggest("utf8.rune_size", .member, "std.utf8", "", "rune_size", "; `{alias}.rune_at(s, i).len` is the length of the rune at `i`, but 1 for a bad byte and 0 at the end, where `rune_size` gave `none`"),
    rewrite("net.Stream.batch", .member, "std.net", "Stream", "batch", "{self}.set_no_delay({not0})", .postfix, "; it is `set_no_delay(on)`, the inverse: `set_no_delay(not on)`"),
    // `l.port()` is a `U16`; where an `Int` is expected it is widened.
    .{ .id = "net.Listener.port", .kind = .exact, .site = .computed, .shape = .edit, .says = "; `l.port()` is a `U16`: `Int(l.port())` where an `Int` is expected" },
    rewrite("bigint.BigInt.text", .member, "std.bigint", "BigInt", "text", "String({self})", .postfix, "; a BigInt provides `Print`: `String(a)` gives its digits"),
    rewrite("bigint.BigInt.clone", .member, "std.bigint", "BigInt", "clone", "+{self}", .prefix, "; `+a` copies it"),
    // A type call std writes through a function of the type, and a
    // BigInt's conversion to Float: the edit is computed (`CallCheck.makerSpelled`).
    .{ .id = "Map.new", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a Map is made by a type call: `Map[K, V]()`, `Map[K, V](capacity: n)`" },
    .{ .id = "Set.new", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a Set is made by a type call: `Set[K]()`, `Set[K](capacity: n)`" },
    .{ .id = "shared.Map.new", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a shared map is made by a type call under `*`: `*shared.Map[K, V](capacity: n)`" },
    .{ .id = "bigint.BigInt.from_int", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a BigInt is made by a type call: `BigInt(n)`" },
    .{ .id = "bigint.BigInt.to_float", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a BigInt converts as a number does: `Float(a)`" },
    rewrite("bigint.from_int", .member, "std.bigint", "", "from_int", "{self}.BigInt({args})", .postfix, "; a BigInt is made by a type call: `bigint.BigInt(n)`"),
    rewrite("net.Writer.batch", .member, "std.net", "Writer", "batch", "{self}.set_no_delay({not0})", .postfix, "; it is `set_no_delay(on)`, the inverse: `set_no_delay(not on)`"),

    // Text is UTF-8 (0.7 item 17): what would put other bytes in it is
    // rejected. A byte escape past `\x7f` whose run is UTF-8 is written
    // as its runes; a byte pushed is written as the text it is; a `for`
    // walks chars or runes, or a `[]U8` view for bytes.
    .{ .id = "utf8.escape", .kind = .exact, .site = .computed, .shape = .edit, .says = "; write its runes" },
    .{ .id = "utf8.push", .kind = .exact, .site = .computed, .shape = .edit, .says = "; a String is text" },
    .{ .id = "utf8.extern", .kind = .suggestion, .site = .computed, .says = ", and text from C would be bytes no one checked: a String is made of bytes only by `String.from_utf8`" },
    .{ .id = "utf8.loop", .kind = .exact, .site = .computed, .shape = .edit, .says = "; walk its chars, `for c in {self}.chars()`, or its runes, `for r in {self}.runes()`; for its bytes, give it where a `[]U8` goes, or index it, `{self}[i]`" },

    // 0.7: std's error sets are open, so a `match` on one ends with `_`
    // and a member's field is bound by name; and a member is tested with
    // `matches`, which never compares fields.
    .{ .id = "match.open", .kind = .suggestion, .site = .computed, .says = "; add `_ =>` for the members it may gain" },
    .{ .id = "match.open.pass", .kind = .exact, .site = .computed, .shape = .edit, .says = "; add `_ => pass`" },
    .{ .id = "pattern.open_by_name", .kind = .exact, .site = .computed, .shape = .edit, .says = "; bind its field by name" },
    .{ .id = "error.matches", .kind = .exact, .site = .computed, .shape = .edit, .says = "; test the member with `matches`" },
    .{ .id = "error.open_by_name", .kind = .exact, .site = .computed, .shape = .edit, .says = "; build it naming its field" },
    .{ .id = "error.fields", .kind = .suggestion, .site = .computed, .says = "; a member with fields is built naming each (0.7: std's errors carry them)" },
    .{ .id = "error.moves", .kind = .suggestion, .site = .computed, .says = "; an error with fields owns them and moves (0.7): `<e` where nothing reads `e` after, `+e` where something does" },
};

test "a row's text is filled in from its site and its own spellings" {
    const a = std.testing.allocator;
    const set = member("std.file", "", "FileError").?;
    const s = try says(a, set, .{ .alias = "f" });
    defer a.free(s);
    try std.testing.expectEqualStrings("; it is `f.Error`", s);
    const byte = comptime byId("habit.byte_method");
    const b = try says(a, byte, .{ .self = "' '", .old = "is_ascii_space" });
    defer a.free(b);
    try std.testing.expectEqualStrings("; it is a method of a byte, a `U8`: write `U8(' ').is_ascii_space()`", b);
    const os = find(.type, "", "", "Os").?;
    const t = try render(a, moved_through_alias, os, .{ .alias = "tg" });
    defer a.free(t);
    try std.testing.expectEqualStrings("; it is std.target's: write `tg.Os`", t);
    // Text with no placeholder is the row's own, and an unknown brace stays.
    try std.testing.expectEqual(member("std.math", "", "PI").?.says.ptr, (try says(a, member("std.math", "", "PI").?, .{})).ptr);
    const odd = try render(a, "{x} {self}", set, .{ .self = "s" });
    defer a.free(odd);
    try std.testing.expectEqualStrings("{x} s", odd);
}

test "a rewrite's template is filled in from the node it writes again" {
    const a = std.testing.allocator;
    const unwrap = comptime byId("habit.unwrap");
    const u = try render(a, unwrap.new, unwrap, .{ .self = "(<x)" });
    defer a.free(u);
    try std.testing.expectEqualStrings("(<x) ?? panic(\"unwrap\")", u);
    try std.testing.expect(tail(unwrap.new) == null);
    try std.testing.expectEqual(0, arity(unwrap.new).max);
    const powf = member("std.math", "", "powf").?;
    try std.testing.expectEqual(.rewrite, powf.shape);
    try std.testing.expectEqual(2, arity(powf.new).min);
    const p = try render(a, tail(powf.new).?, powf, .{ .float0 = "Float(x)", .float1 = "-1" });
    defer a.free(p);
    try std.testing.expectEqualStrings("pow(Float(x), -1)", p);
    const most = comptime byId("Ordered.max");
    try std.testing.expectEqual(1, arity(most.new).min);
    try std.testing.expectEqual(std.math.maxInt(usize), arity(most.new).max);
}

test "a self in parentheses goes into a template's parentheses without its own" {
    const a = std.testing.allocator;
    const row = comptime byId("habit.to_string");
    const t = try render(a, row.new, row, .{ .self = "(<q)" });
    defer a.free(t);
    try std.testing.expectEqualStrings("String(<q)", t);
    try std.testing.expectEqualStrings("a", withoutParens("(a)"));
    try std.testing.expectEqualStrings("(a)(b)", withoutParens("(a)(b)"));
    try std.testing.expectEqualStrings("\")(\"", withoutParens("(\")(\")"));
}

test "a built-in type's row is found by its receiver set and its site" {
    try std.testing.expect(find(.method, "", "Optional", "unwrap") != null);
    try std.testing.expect(find(.method, "", "List", "unwrap") == null);
    try std.testing.expect(find(.field, "", "Shown", "to_s") != null);
    try std.testing.expect(find(.method, "", "Shown", "to_s") == null);
    try std.testing.expect(find(.method, "", "Shown", "to_string") != null);
    try std.testing.expectEqual(null, strayPlaceholder("`{self}.len` {x y}", &.{"self"}));
    try std.testing.expectEqualStrings("alias", strayPlaceholder("`{alias}.Error`", &.{"self"}).?);
}

test "a member's row is found by its module and owner, not its name alone" {
    try std.testing.expect(member("std.prelude", "Map", "put_new") != null);
    try std.testing.expect(member("std.prelude", "Set", "put_new") == null);
    try std.testing.expect(member("std.math", "", "put_new") == null);
    try std.testing.expectEqualStrings("shared.Map.put_new", member("std.shared", "Map", "put_new").?.id);
    try std.testing.expect(find(.name, "", "", "Text") == null);
    try std.testing.expect(find(.type, "", "", "Text") != null);
}
