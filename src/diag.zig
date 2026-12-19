//! Diagnostics shared by the compiler passes.
//!
//! A `Diagnostic` is a severity, a source range of the module (usually
//! the span of the IR node it is about), and a message. Passes collect
//! them and the CLI prints each as `file:line:col: error: message` at the
//! start of the range, followed by the source line with the range
//! underlined (notes are indented and attach to the preceding error or
//! warning). A warning prints as an error does, labelled `warning`, and
//! never fails a check: `hasErrorsIn` counts only errors.
//!
//! Node spans come from the parser (`parser.Parser.span`); `rig.leafSpan`
//! is the fallback for a tree without them. `lineCol` turns a byte
//! offset into a 1-based line and column.

const std = @import("std");
const parser = @import("parser.zig");

/// An error rejects the program; a warning is printed and the program
/// still builds; a note belongs to the error or warning before it.
pub const Severity = enum { @"error", warning, note };

pub const Span = parser.Span;

pub const Diagnostic = struct {
    severity: Severity,
    /// Where the diagnostic points: the start of its range.
    pos: u32,
    /// End of the range (exclusive); at most `pos` for a single point.
    end: u32 = 0,
    message: []const u8,
    /// The module whose source `pos` is in, when it is not the module
    /// that reports the diagnostic: a note about another module's code
    /// (a generic body's operation). 0 for the reporting module.
    module: u32 = 0,
    /// An error no later check depends on (an unread local): the
    /// ownership pass still runs on a module that has only these.
    lint: bool = false,
    /// The fix the error carries, from the fix-it table
    /// (src/fixits.zig): `rig check --fixes=json` prints it.
    fix: ?*const Fix = null,
};

/// An exact fix keeps the meaning, and a script may apply it; a
/// suggestion is explained, and the writer chooses.
pub const FixKind = enum { exact, suggestion };

/// The fix a diagnostic carries: its rule, and the edits that make it.
pub const Fix = struct {
    /// The fix-it table's id of the rule.
    rule: []const u8,
    kind: FixKind,
    /// The checker went on as though the new spelling were written.
    resolved: bool = false,
    /// Empty for a suggestion.
    edits: []const Edit = &.{},
};

/// Replace the bytes `start..end` of the module's source with `text`.
pub const Edit = struct { start: u32, end: u32, text: []const u8 };

/// A source diagnostics point into: one file, or the files of a
/// directory module joined.
pub const File = struct {
    source: []const u8,
    path: []const u8,
    /// A module of several files: where each starts in `source`,
    /// ascending, the first at 0. Empty for a module of one file.
    parts: []const Part = &.{},

    /// The file `pos` is in: its path, and its text, which starts at
    /// `start` in `source`.
    pub fn locate(self: File, pos: u32) Located {
        if (self.parts.len == 0) return .{ .path = self.path, .start = 0, .text = self.source };
        var i: usize = self.parts.len - 1;
        while (i > 0 and self.parts[i].start > pos) i -= 1;
        const start = @min(self.parts[i].start, self.source.len);
        const end = if (i + 1 < self.parts.len) @min(self.parts[i + 1].start, self.source.len) else self.source.len;
        return .{ .path = self.parts[i].path, .start = @intCast(start), .text = self.source[start..end] };
    }
};

/// One file of a directory module: where its text starts in the
/// module's source, and its path.
pub const Part = struct { start: u32, path: []const u8 };

pub const Located = struct { path: []const u8, start: u32, text: []const u8 };

/// Whether `items` holds an error other than a lint: the module is not
/// lowered, nor checked for ownership.
pub fn hasTypeErrorsIn(items: []const Diagnostic) bool {
    for (items) |d| if (d.severity == .@"error" and !d.lint) return true;
    return false;
}

pub fn hasErrorsIn(items: []const Diagnostic) bool {
    for (items) |d| {
        if (d.severity == .@"error") return true;
    }
    return false;
}

/// The most errors the CLI prints for one program; it counts the rest.
pub const max_errors = 100;

/// Print `items` as `path:line:col: error: message`. Never fails on
/// odd input: an empty path, an empty source, or a position past the
/// end of the source all still print something readable.
pub fn write(items: []const Diagnostic, source: []const u8, file_path: []const u8, w: anytype) !void {
    var budget: u32 = std.math.maxInt(u32);
    _ = try writeSome(items, .{ .source = source, .path = file_path }, &.{}, w, &budget);
}

/// `write` while `budget` lasts: each error takes one from it, and its
/// notes print with it; a warning, with its notes, always prints, and
/// takes none. Returns how many errors were not printed. A
/// diagnostic about another module's code (`Diagnostic.module`, 1-based)
/// points into `modules[module - 1]`.
pub fn writeSome(items: []const Diagnostic, home: File, modules: []const File, w: anytype, budget: *u32) !u32 {
    var file = home;
    var at_module: u32 = 0;
    var at_start: ?u32 = null;
    var lines: Lines = .{ .source = home.source };
    var hidden: u32 = 0;
    var showing = true;
    for (items) |d| {
        switch (d.severity) {
            .@"error" => {
                showing = budget.* > 0;
                if (showing) budget.* -= 1 else hidden += 1;
            },
            .warning => showing = true,
            .note => {},
        }
        if (!showing) continue;
        const tag = switch (d.severity) {
            .@"error" => "error",
            .warning => "warning",
            .note => "  note",
        };
        const msg = if (d.message.len == 0) "(no message)" else d.message;
        const module = if (d.module <= modules.len) d.module else 0;
        if (module != at_module) {
            at_module = module;
            file = if (module == 0) home else modules[module - 1];
            at_start = null;
        }
        const source = file.source;
        const in = file.locate(d.pos);
        if (at_start != in.start) {
            at_start = in.start;
            lines = .{ .source = in.text };
        }
        const path = if (in.path.len == 0) "<unknown>" else in.path;
        if (source.len == 0) {
            try w.print("{s}: {s}: {s}\n", .{ path, tag, msg });
        } else {
            const lc = lines.at(d.pos -| in.start);
            try w.print("{s}:{d}:{d}: {s}: {s}\n", .{ path, lc.line, lc.col, tag, msg });
            try writeExcerpt(source, d.pos, d.end, w);
        }
    }
    return hidden;
}

/// The widest excerpt printed: a longer line is cut to the part around
/// the position, with `...` marking each cut.
const max_excerpt = 120;

/// The source line holding `pos`, then a line underlining the range
/// `pos..end` on it (`^` at `pos`, `~` for the rest of the range, which
/// stops at the end of the line). Tabs are copied into the underline so
/// it stays aligned; each UTF-8 character is one column.
pub fn writeExcerpt(source: []const u8, pos: u32, end: u32, w: anytype) !void {
    const at: usize = @min(pos, source.len);
    var start = at;
    while (start > 0 and source[start - 1] != '\n') start -= 1;
    if (start == 0 and at >= bom.len and std.mem.startsWith(u8, source, bom)) start = bom.len;
    var stop = at;
    while (stop < source.len and source[stop] != '\n' and source[stop] != '\r') stop += 1;
    var cut_start = false;
    if (stop - start > max_excerpt and at - start > max_excerpt / 2) {
        start = at - max_excerpt / 2;
        while (start < at and isContinuation(source[start])) start += 1;
        cut_start = true;
    }
    var cut_stop = false;
    if (stop - start > max_excerpt) {
        stop = start + max_excerpt;
        while (stop > at and isContinuation(source[stop])) stop -= 1;
        cut_stop = true;
    }
    const lead = if (cut_start) "..." else "";
    try w.print("{s}{s}{s}\n", .{ lead, source[start..stop], if (cut_stop) "..." else "" });
    try w.writeAll(if (cut_start) "   " else "");
    for (source[start..at]) |c| {
        if (c == '\t') try w.writeByte('\t') else if (!isContinuation(c)) try w.writeByte(' ');
    }
    try w.writeByte('^');
    const last = @min(@as(usize, @max(end, pos)), stop);
    if (last > at + 1) for (source[at + 1 .. last]) |c| {
        if (!isContinuation(c)) try w.writeByte('~');
    };
    try w.writeByte('\n');
}

/// A UTF-8 byte order mark, which the lexer skips; it takes no column.
const bom = "\xEF\xBB\xBF";

fn isContinuation(c: u8) bool {
    return c & 0xC0 == 0x80;
}

pub const LineCol = struct { line: u32, col: u32 };

/// 1-based line and column of byte offset `pos`. A tab counts as one
/// column, and so does each UTF-8 character. Positions past the end
/// clamp to the end of the source.
pub fn lineCol(source: []const u8, pos: u32) LineCol {
    var lines: Lines = .{ .source = source };
    return lines.at(pos);
}

/// `lineCol` for many positions of one source: each lookup continues
/// from the previous one, so ascending positions cost one pass in all.
pub const Lines = struct {
    source: []const u8,
    pos: usize = 0,
    lc: LineCol = .{ .line = 1, .col = 1 },

    pub fn at(self: *Lines, pos: u32) LineCol {
        const end = @min(pos, self.source.len);
        if (end < self.pos) self.* = .{ .source = self.source };
        if (self.pos == 0 and end >= bom.len and std.mem.startsWith(u8, self.source, bom)) self.pos = bom.len;
        for (self.source[self.pos..end]) |c| {
            if (c == '\n') {
                self.lc.line += 1;
                self.lc.col = 1;
            } else if (!isContinuation(c)) self.lc.col += 1;
        }
        self.pos = end;
        return self.lc;
    }
};

/// The range from the first to the end of the last source token in
/// The source between `start` and `end`, clamped to the source. A
/// synthetic span, which a rewrite builds past the end of the source (the
/// hidden `_` of a closure's omitted parameter), or an empty one, yields
/// the empty string. Every pass that slices source text by a node's
/// span reads it through this or `textOf`.
pub fn textBetween(source: []const u8, start: usize, end: usize) []const u8 {
    const from = @min(start, source.len);
    return source[from..@min(@max(end, from), source.len)];
}

/// The source `span` covers (see `textBetween`).
pub fn textOf(source: []const u8, span: Span) []const u8 {
    return textBetween(source, span.start, span.end);
}

test "lineCol: counts lines and columns from 1" {
    const src = "ab\ncd\n";
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 1 }, lineCol(src, 0));
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 2 }, lineCol(src, 1));
    try std.testing.expectEqual(LineCol{ .line = 2, .col = 1 }, lineCol(src, 3));
    try std.testing.expectEqual(LineCol{ .line = 3, .col = 1 }, lineCol(src, 999));
    // A UTF-8 character is one column.
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 4 }, lineCol("\"é\"x", 4));
    // A byte order mark is not.
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 1 }, lineCol("\xEF\xBB\xBFx", 3));
    try std.testing.expectEqual(LineCol{ .line = 1, .col = 2 }, lineCol("\xEF\xBB\xBFxy", 4));
}

test "write: position, message, and the range underlined on its line" {
    const src = "sub main()\n  x = foo(1, 2)\n  y\n";
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    const at: u32 = 17; // `foo`
    try write(&.{
        .{ .severity = .@"error", .pos = at, .end = at + 9, .message = "bad call" },
        .{ .severity = .note, .pos = 0, .message = "here" },
    }, src, "m.rig", &w);
    try std.testing.expectEqualStrings(
        \\m.rig:2:7: error: bad call
        \\  x = foo(1, 2)
        \\      ^~~~~~~~~
        \\m.rig:1:1:   note: here
        \\sub main()
        \\^
        \\
    , w.buffered());
}

test "writeSome: stops at the budget and counts the rest" {
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    var budget: u32 = 1;
    const hidden = try writeSome(&.{
        .{ .severity = .@"error", .pos = 0, .message = "one" },
        .{ .severity = .note, .pos = 0, .message = "its note" },
        .{ .severity = .@"error", .pos = 1, .message = "two" },
        .{ .severity = .note, .pos = 1, .message = "not shown" },
    }, .{ .source = "ab", .path = "m.rig" }, &.{}, &w, &budget);
    try std.testing.expectEqual(@as(u32, 1), hidden);
    try std.testing.expectEqualStrings(
        \\m.rig:1:1: error: one
        \\ab
        \\^
        \\m.rig:1:1:   note: its note
        \\ab
        \\^
        \\
    , w.buffered());
}

test "writeSome: a note in another module's file" {
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    var budget: u32 = 10;
    const lib: File = .{ .source = "x\ny + 1\n", .path = "lib.rig" };
    _ = try writeSome(&.{
        .{ .severity = .@"error", .pos = 4, .end = 7, .message = "bad instance" },
        .{ .severity = .note, .pos = 4, .message = "used here", .module = 2 },
        .{ .severity = .note, .pos = 0, .message = "back home" },
    }, .{ .source = "sub main()\n  f(1)\n", .path = "main.rig" }, &.{ .{ .source = "", .path = "" }, lib }, &w, &budget);
    try std.testing.expectEqualStrings(
        \\main.rig:1:5: error: bad instance
        \\sub main()
        \\    ^~~
        \\lib.rig:2:3:   note: used here
        \\y + 1
        \\  ^
        \\main.rig:1:1:   note: back home
        \\sub main()
        \\^
        \\
    , w.buffered());
}

test "writeSome: a warning always prints, takes no budget, and is no error" {
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    var budget: u32 = 1;
    const items: []const Diagnostic = &.{
        .{ .severity = .warning, .pos = 0, .message = "odd" },
        .{ .severity = .note, .pos = 1, .message = "its note" },
        .{ .severity = .@"error", .pos = 1, .message = "one" },
        .{ .severity = .@"error", .pos = 1, .message = "past the budget" },
        .{ .severity = .warning, .pos = 0, .message = "still shown" },
    };
    const hidden = try writeSome(items, .{ .source = "ab", .path = "m.rig" }, &.{}, &w, &budget);
    try std.testing.expectEqual(@as(u32, 1), hidden);
    try std.testing.expectEqualStrings(
        \\m.rig:1:1: warning: odd
        \\ab
        \\^
        \\m.rig:1:2:   note: its note
        \\ab
        \\ ^
        \\m.rig:1:2: error: one
        \\ab
        \\ ^
        \\m.rig:1:1: warning: still shown
        \\ab
        \\^
        \\
    , w.buffered());
    try std.testing.expect(hasErrorsIn(items));
    try std.testing.expect(!hasErrorsIn(items[0..2]));
    try std.testing.expect(!hasTypeErrorsIn(items[0..2]));
}

/// `n` copies of `c`, for building long test strings.
fn chars(comptime c: u8, comptime n: usize) *const [n]u8 {
    const s: [n]u8 = @splat(c);
    return &s;
}

test "writeSome: a directory module's diagnostic names its file" {
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    var budget: u32 = 10;
    const source = "fun a() -> Int\n  1\nfun b() -> Int\n  x\n";
    _ = try writeSome(&.{
        .{ .severity = .@"error", .pos = 36, .end = 37, .message = "unbound" },
        .{ .severity = .note, .pos = 4, .message = "here" },
    }, .{ .source = source, .path = "m/", .parts = &.{ .{ .start = 0, .path = "m/a.rig" }, .{ .start = 19, .path = "m/b.rig" } } }, &.{}, &w, &budget);
    try std.testing.expectEqualStrings(
        \\m/b.rig:2:3: error: unbound
        \\  x
        \\  ^
        \\m/a.rig:1:5:   note: here
        \\fun a() -> Int
        \\    ^
        \\
    , w.buffered());
}

test "writeExcerpt: a long line is cut around the position" {
    const line = chars('x', 100) ++ "é" ++ chars('y', 100);
    var buf: [512]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try writeExcerpt(line, 102, 105, &w);
    const out = w.buffered();
    const first = out[0..std.mem.findScalar(u8, out, '\n').?];
    try std.testing.expectEqualStrings("..." ++ chars('x', 58) ++ "é" ++ chars('y', 60) ++ "...", first);
    try std.testing.expectEqualStrings(chars(' ', 62) ++ "^~~\n", out[first.len + 1 ..]);
}

/// A temporary a fix binds to a name first: where it is written, its
/// text, and how the name in its place is marked (`?` for a view, `!`
/// for a write view, `<` to take it) where nothing is written on it.
pub const Bind = struct { pos: u32, text: []const u8, sigil: u8 = '?', ty: []const u8 = "" };

/// The fix that binds the temporary `temp`, written at `pos`, to a name
/// first, for a message to end with: ": `t = TEMP`, then `LINE`", LINE
/// its statement's line with the name in its place (`boundEach`).
pub fn boundFirst(a: std.mem.Allocator, source: []const u8, pos: u32, temp: []const u8, sigil: u8) ![]const u8 {
    return boundEach(a, source, &.{.{ .pos = pos, .text = temp, .sigil = sigil }});
}

/// The fix that binds each of `binds` to a name first: the first is the
/// temporary its statement's line holds, each next one a temporary
/// written inside the one before it, which is bound first (`t1 =
/// String("a")`, `t = mk(?t1)`, then `print(?t)`). Each name is one
/// `source` does not use (`t`, `t1`, ...); code holding a backtick (a
/// template) is quoted between double backticks. "" where a temporary
/// is not written at its place on one line, is not inside the one
/// before it, or is a bare variant (`.a(n: 1)`).
pub fn boundEach(a: std.mem.Allocator, source: []const u8, binds: []const Bind) ![]const u8 {
    if (binds.len == 0 or binds.len > 4) return "";
    var at: [4]usize = undefined;
    var names: [4][]const u8 = undefined;
    for (binds, 0..) |b, i| {
        var p: usize = b.pos;
        // A view's position may be its sigil's, or a group's `(`.
        if (p < source.len and (isSigil(source[p]) or source[p] == '(') and std.mem.startsWith(u8, source[p + 1 ..], b.text)) p += 1;
        if (p >= source.len or b.text.len == 0 or !std.mem.startsWith(u8, source[p..], b.text) or std.mem.findScalar(u8, b.text, '\n') != null) return "";
        // A bare variant takes its type from where it is written: bound
        // alone, it is given its type.
        if (b.text[0] == '.' and b.ty.len == 0) return "";
        if (i > 0 and (p < at[i - 1] or p + b.text.len > at[i - 1] + binds[i - 1].text.len)) return "";
        at[i] = p;
        names[i] = freshName(source, names[0..i]) orelse return "";
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, ":");
    var i = binds.len;
    while (i > 0) {
        i -= 1;
        // The temporary, the one inside it (bound before it) named.
        const code = if (i + 1 < binds.len) try named(a, source, at[i], at[i] + binds[i].text.len, at[i + 1], binds[i + 1], names[i + 1]) else binds[i].text;
        const typed = if (binds[i].text[0] == '.') try std.fmt.allocPrint(a, ": {s}", .{binds[i].ty}) else "";
        try out.print(a, " {s},", .{try quoted(a, try std.fmt.allocPrint(a, "{s}{s} = {s}", .{ names[i], typed, code }))});
    }
    const start = if (std.mem.findScalarLast(u8, source[0..at[0]], '\n')) |n| n + 1 else 0;
    const end = std.mem.findScalarPos(u8, source, at[0], '\n') orelse source.len;
    const line = try named(a, source, start, end, at[0], binds[0], names[0]);
    try out.print(a, " then {s}", .{try quoted(a, std.mem.trim(u8, line, " "))});
    return out.items;
}

/// `source[start..end]` with the temporary `b`, written at `at`, replaced
/// by `name`, marked with its sigil where nothing is written on it. A
/// group around it goes with it: `(a if c else b).n` is `?t.n`.
fn named(a: std.mem.Allocator, source: []const u8, start: usize, end: usize, at: usize, b: Bind, name: []const u8) ![]const u8 {
    var from = at;
    var to = at + b.text.len;
    if (from > start and to < end and source[from - 1] == '(' and source[to] == ')' and
        (from - 1 == start or !(isWordByte(source[from - 2]) or source[from - 2] == ')' or source[from - 2] == ']')))
    {
        from -= 1;
        to += 1;
    }
    const mark: []const u8 = if (from > 0 and isSigil(source[from - 1])) "" else &.{b.sigil};
    // A space where no sigil is written (`f( mk())`) is where the mark
    // goes: `f(?t)`, as when the `?` is written.
    var before = source[start..from];
    if (mark.len > 0 and before.len >= 2 and before[before.len - 1] == ' ' and std.mem.findScalar(u8, " ([", before[before.len - 2]) != null) before = before[0 .. before.len - 1];
    return std.fmt.allocPrint(a, "{s}{s}{s}{s}", .{ before, mark, name, source[to..end] });
}

/// `code` between backticks, or between double backticks (with a space
/// inside each) when it holds one.
fn quoted(a: std.mem.Allocator, code: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, code, '`') != null) return std.fmt.allocPrint(a, "`` {s} ``", .{code});
    return std.fmt.allocPrint(a, "`{s}`", .{code});
}

/// The first of `t`, `t1` ... `t9` that `source` does not use as a name
/// (outside its strings and comments) and is not one of `taken`.
fn freshName(source: []const u8, taken: []const []const u8) ?[]const u8 {
    const names = [_][]const u8{ "t", "t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9" };
    next: for (names) |n| {
        for (taken) |t| if (std.mem.eql(u8, t, n)) continue :next;
        if (!namesWord(source, n)) return n;
    }
    return null;
}

/// Whether `source` holds `w` as a word outside its strings and comments.
fn namesWord(source: []const u8, w: []const u8) bool {
    var i: usize = 0;
    while (i < source.len) {
        switch (source[i]) {
            '"' => {
                i += 1;
                while (i < source.len and source[i] != '"' and source[i] != '\n') : (i += 1) {
                    if (source[i] == '\\') i += 1;
                }
                i += 1;
            },
            '#' => i = std.mem.findScalarPos(u8, source, i, '\n') orelse source.len,
            else => {
                if (std.mem.startsWith(u8, source[i..], w) and (i == 0 or !isWordByte(source[i - 1])) and
                    (i + w.len >= source.len or !isWordByte(source[i + w.len]))) return true;
                i += 1;
            },
        }
    }
    return false;
}

/// Whether `source` holds `w` as a word.
pub fn usesWord(source: []const u8, w: []const u8) bool {
    var i: usize = 0;
    while (std.mem.findPos(u8, source, i, w)) |j| : (i = j + 1) {
        const left = j == 0 or !isWordByte(source[j - 1]);
        const right = j + w.len >= source.len or !isWordByte(source[j + w.len]);
        if (left and right) return true;
    }
    return false;
}

fn isSigil(c: u8) bool {
    return c == '?' or c == '!' or c == '<';
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
